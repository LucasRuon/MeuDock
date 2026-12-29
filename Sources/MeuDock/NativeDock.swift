import Foundation

/// Hides and restores the Apple Dock. The backup is kept in a file to survive crashes:
/// while it exists, the Apple Dock is changed by us.
enum NativeDock {
    private struct Backup: Codable {
        var autohide: Bool?
        var autohideDelay: Double?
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
                try? process.run()
                process.waitUntilExit()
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

    /// If MeuDock dies without going through the normal exits (crash, Force Quit), a separate `sh`
    /// waits for the process to vanish and runs `--restore-orphaned-dock`. After a normal exit there is no
    /// backup and the restore does nothing.
    static func watch() {
        guard let binary = Bundle.main.executablePath else { return }
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        try? Data(pid.utf8).write(to: System.live.ownerURL, options: .atomic)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 1; done; exec \"$0\" --restore-orphaned-dock \"$1\"",
                             binary, pid]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    /// True if no other MeuDock took over the Dock after process `pid`.
    static func isOwner(_ pid: String, _ system: System = .live) -> Bool {
        (try? String(contentsOf: system.ownerURL, encoding: .utf8)) == pid
    }

    static func hide(_ system: System = .live) {
        if !isHidden(system) {
            var backup = Backup(
                autohide: (system.read("autohide") as? NSNumber)?.boolValue,
                autohideDelay: (system.read("autohide-delay") as? NSNumber)?.doubleValue
            )
            // Our own delay with no backup (it was deleted while hidden) is not what the person had:
            // restoring goes back to Apple's defaults instead of hiding the Dock for good.
            if (backup.autohideDelay ?? 0) >= 1000 { backup = Backup(autohide: nil, autohideDelay: nil) }
            // Without the backup on disk there is no way back: the Apple Dock stays as it is.
            guard let data = try? JSONEncoder().encode(backup),
                  (try? data.write(to: system.backupURL, options: .atomic)) != nil else { return }
        }
        system.defaults(["write", "com.apple.dock", "autohide", "-bool", "true"])
        system.defaults(["write", "com.apple.dock", "autohide-delay", "-float", "1000"])
        system.run("/usr/bin/killall", ["Dock"])
    }

    static func restore(_ system: System = .live) {
        guard let data = try? Data(contentsOf: system.backupURL) else { return }
        // A damaged backup still says the Dock is hidden: Apple's defaults bring it back.
        let backup = (try? JSONDecoder().decode(Backup.self, from: data)) ?? Backup(autohide: nil, autohideDelay: nil)
        if let value = backup.autohide {
            system.defaults(["write", "com.apple.dock", "autohide", "-bool", value ? "true" : "false"])
        } else {
            system.defaults(["delete", "com.apple.dock", "autohide"])
        }
        if let value = backup.autohideDelay {
            system.defaults(["write", "com.apple.dock", "autohide-delay", "-float", String(value)])
        } else {
            system.defaults(["delete", "com.apple.dock", "autohide-delay"])
        }
        try? FileManager.default.removeItem(at: system.backupURL)
        system.run("/usr/bin/killall", ["Dock"])
    }
}
