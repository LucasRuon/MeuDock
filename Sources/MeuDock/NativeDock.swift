import Foundation

/// Hides and restores the Apple Dock. The backup is kept in a file to survive crashes:
/// while it exists, the Apple Dock is changed by us.
enum NativeDock {
    final class Controller {
        private var previous: Bool?

        func update(wanted: Bool, edge: DockEdge?, system: System = .live) {
            NativeDock.update(wanted: wanted, previous: previous, edge: edge, system: system)
            previous = wanted
        }
    }

    private struct Backup: Codable {
        var autohide: Bool?
        var autohideDelay: Double?
        var tilesize: Double?
        var magnification: Bool?
        var orientation: String?
        var savedKeys: [String]?

        var keys: [String] { savedKeys == nil ? ["autohide", "autohide-delay"] : NativeDock.keys }
        func value(_ key: String) -> Any? {
            switch key {
            case "autohide": return autohide
            case "autohide-delay": return autohideDelay
            case "tilesize": return tilesize
            case "magnification": return magnification
            case "orientation": return orientation
            default: return nil
            }
        }
    }

    /// What the swap touches: the files folder, the Dock settings and the commands. The tests pass
    /// a fake one.
    struct System {
        var directory: URL
        var read: (String) -> Any?
        var run: (_ path: String, _ args: [String]) -> Void

        static let live = System(
            directory: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/MeuDock", isDirectory: true),
            read: { key in
                CFPreferencesAppSynchronize("com.apple.dock" as CFString)
                // Only the Dock domain: the per-app lookup also looks at the process arguments, and opening
                // MeuDock with `-autohide` wrote its setting into the Apple Dock backup.
                return CFPreferencesCopyValue(key as CFString, "com.apple.dock" as CFString,
                                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            },
            run: { path, args in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = args
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                // Waiting must not pump the main run loop and interleave another settings change.
                let finished = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in finished.signal() }
                do { try process.run() } catch { return }
                finished.wait()
            })

        fileprivate func file(_ name: String) -> URL {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return directory.appendingPathComponent(name)
        }

        fileprivate var backupURL: URL { file("native-dock-backup.json") }
        /// PID of the MeuDock that holds the Apple Dock: the watchdog of an old run doesn't touch the new one's.
        fileprivate var ownerURL: URL { file("native-dock-owner") }

        fileprivate func defaults(_ args: [String]) { run("/usr/bin/defaults", args) }
    }

    static var isHidden: Bool { isHidden(.live) }
    static func isHidden(_ system: System) -> Bool { FileManager.default.fileExists(atPath: system.backupURL.path) }

    /// The write end of the watcher's input. It is never written to nor closed while MeuDock lives.
    private nonisolated(unsafe) static var watchPipe: Pipe?

    /// If MeuDock dies without going through the normal exits (crash, Force Quit), a separate `sh`
    /// waits for its input to close and runs `--restore-orphaned-dock`. After a normal exit there is no
    /// backup and the restore does nothing.
    static func watch() {
        guard let binary = Bundle.main.executablePath else { return }
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        try? Data(pid.utf8).write(to: System.live.ownerURL, options: .atomic)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // `read` sleeps until the kernel closes the pipe, which happens on any death: no polling.
        process.arguments = ["-c", "read -r _; exec \"$0\" --restore-orphaned-dock \"$1\"", binary, pid]
        let pipe = Pipe()
        // No other child (the terminal widget forks) may hold the write end open after MeuDock is gone.
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        watchPipe = pipe
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    /// True if no other MeuDock took over the Dock after process `pid`.
    static func isOwner(_ pid: String, _ system: System = .live) -> Bool {
        (try? String(contentsOf: system.ownerURL, encoding: .utf8)) == pid
    }

    private static let keys = ["autohide", "autohide-delay", "tilesize", "magnification", "orientation"]

    private static func backup(_ system: System) -> Backup? {
        guard let data = try? Data(contentsOf: system.backupURL) else { return nil }
        guard let saved = try? JSONDecoder().decode(Backup.self, from: data) else { return nil }
        // Incomplete inventories are damaged; extra keys never grant access to other preferences.
        if let inventory = saved.savedKeys, !Set(keys).isSubset(of: Set(inventory)) { return nil }
        return saved
    }

    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        guard let text = value as? String else { return nil }
        return Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func boolean(_ value: Any?) -> Bool? {
        if let number = value as? NSNumber { return number.boolValue }
        guard let text = value as? String else { return nil }
        switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "yes", "true", "y", "t": return true
        case "no", "false", "n", "f": return false
        default: return number(text).map { $0 != 0 }
        }
    }

    private static func current(_ system: System) -> Backup {
        Backup(autohide: boolean(system.read("autohide")),
               autohideDelay: number(system.read("autohide-delay")),
               tilesize: number(system.read("tilesize")),
               magnification: boolean(system.read("magnification")),
               orientation: system.read("orientation") as? String, savedKeys: keys)
    }

    private static func write(_ value: Any?, key: String, system: System) {
        guard let value else {
            system.defaults(["delete", "com.apple.dock", key])
            return
        }
        let type: String
        let text: String
        switch key {
        case "autohide", "magnification":
            type = "-bool"
            text = (value as! Bool) ? "true" : "false"
        case "orientation":
            type = "-string"
            text = value as! String
        default:
            type = "-float"
            text = String(value as! Double)
        }
        system.defaults(["write", "com.apple.dock", key, type, text])
    }

    private static func matches(_ expected: Any?, _ actual: Any?, key: String) -> Bool {
        guard let expected else { return actual == nil }
        switch key {
        case "orientation": return expected as? String == actual as? String
        case "autohide", "magnification":
            return boolean(expected) == boolean(actual)
        default:
            // defaults -float stores single precision, even when the original read was a Double.
            return number(expected).map { Float($0) } == number(actual).map { Float($0) }
        }
    }

    static func hide(_ system: System = .live, edge: DockEdge? = .bottom) {
        var saved = backup(system)
        if saved?.savedKeys == nil {
            var next = current(system)
            if let old = saved {
                next.autohide = old.autohide
                next.autohideDelay = old.autohideDelay
            } else if (next.autohideDelay ?? 0) >= 1000 {
                next = Backup(savedKeys: keys)
            }
            // Completing an old backup must succeed before changing any preferences.
            guard let data = try? JSONEncoder().encode(next),
                  (try? data.write(to: system.backupURL, options: .atomic)) != nil else { return }
            saved = next
        }
        system.defaults(["write", "com.apple.dock", "autohide", "-bool", "true"])
        system.defaults(["write", "com.apple.dock", "autohide-delay", "-float", "1000"])
        system.defaults(["write", "com.apple.dock", "tilesize", "-int", "6"])
        system.defaults(["write", "com.apple.dock", "magnification", "-bool", "false"])
        write(edge?.rawValue ?? saved?.orientation, key: "orientation", system: system)
        system.run("/usr/bin/killall", ["Dock"])
    }

    /// The previous wanted state prevents a failed restore from repeating during slider drags.
    static func update(wanted: Bool, previous: Bool?, edge: DockEdge?, system: System = .live) {
        guard wanted else {
            if previous != false { restore(system) }
            return
        }
        guard previous == true, let saved = backup(system), saved.savedKeys != nil else {
            hide(system, edge: edge)
            return
        }
        let target = edge?.rawValue ?? saved.orientation
        let before = system.read("orientation") as? String
        if before != target { write(target, key: "orientation", system: system) }
        let after = system.read("orientation") as? String
        if (before ?? "bottom") != (after ?? "bottom") {
            system.run("/usr/bin/killall", ["Dock"])
        }
    }

    static func restore(_ system: System = .live) {
        // Nothing there, or a folder in its place, which must not be removed.
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: system.backupURL.path, isDirectory: &isFolder), !isFolder.boolValue else { return }
        let saved = backup(system) ?? Backup(savedKeys: keys)
        for key in saved.keys { write(saved.value(key), key: key, system: system) }
        if saved.keys.allSatisfy({ matches(saved.value($0), system.read($0), key: $0) }) {
            try? FileManager.default.removeItem(at: system.backupURL)
        }
        system.run("/usr/bin/killall", ["Dock"])
    }
}
