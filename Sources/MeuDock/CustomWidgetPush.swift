import AppKit

// Data sent by scripts (F10.8): the `meudock` command writes one file per widget next to the widgets
// folder, and the app reads the file when it changes. No server or port: the user's own file permissions
// are what count, and what was sent with MeuDock closed appears when it opens.

enum WidgetDataStore {
    static let limit = 256 * 1024

    static var directory: URL {
        CustomWidgetLibrary.directory.deletingLastPathComponent().appendingPathComponent("WidgetData", isDirectory: true)
    }

    static func file(_ id: String) -> URL { directory.appendingPathComponent(id + ".json") }
    private static func refreshMark(_ id: String) -> URL { directory.appendingPathComponent(id + ".refresh") }

    static func date(_ id: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file(id).path))?[.modificationDate] as? Date
    }

    static func read(_ id: String) -> [String: Any]? {
        guard let handle = try? FileHandle(forReadingFrom: file(id)) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func write(_ json: [String: Any], id: String) throws {
        let data = try JSONSerialization.data(withJSONObject: json)
        guard data.count <= limit else { throw CLIError(String(localized: "The data is larger than 256 KB.")) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: file(id), options: .atomic)
    }

    static func remove(_ id: String) {
        try? FileManager.default.removeItem(at: file(id))
    }

    static func askRefresh(_ id: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data().write(to: refreshMark(id))
    }

    static func takeRefresh(_ id: String) -> Bool {
        (try? FileManager.default.removeItem(at: refreshMark(id))) != nil
    }
}

struct CLIError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// `meudock widget …`, run by the binary itself with `--cli`.
enum MeuDockCLI {
    static var usage: String {
        String(localized: "Usage:") + "\n" + """
          meudock widget set <id> [--text T] [--subtitle S] [--status success|failure|running|warning|neutral]
                                  [--icon SF.Symbol] [--progress 0..1] [--url https://…] [--field Name=Value]
          meudock widget set <id> --json '{"text":"…"}'   (--json - reads from stdin)
          meudock widget clear <id>
          meudock widget refresh <id>
        """ + "\n" + String(localized: "<id> has lowercase letters, digits and hyphens. A new id is added to the gallery.")
    }

    static func run(_ arguments: [String]) -> Never {
        do {
            try perform(arguments)
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("meudock: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func perform(_ arguments: [String]) throws {
        if arguments.isEmpty || ["help", "--help", "-h"].contains(arguments[0]) { print(usage); return }
        guard arguments.count >= 3, arguments[0] == "widget" else { throw CLIError(usage) }
        let verb = arguments[1], id = arguments[2]
        guard CustomWidgetManifest.isValidID(id) else {
            throw CLIError(String(localized: "The id \u{201C}\(id)\u{201D} can only have lowercase letters, numbers and hyphens."))
        }
        let rest = Array(arguments.dropFirst(3))
        switch verb {
        case "set":
            let json = try data(from: rest)
            try ensureWidget(id)
            try WidgetDataStore.write(json, id: id)
        case "clear", "refresh":
            guard rest.isEmpty else { throw CLIError(usage) }
            guard CustomWidgetLibrary.widget(id) != nil else { throw CLIError(String(localized: "There’s no widget with the id \u{201C}\(id)\u{201D}.")) }
            if verb == "clear" {
                WidgetDataStore.remove(id)
            } else {
                guard isRunning else { throw CLIError(String(localized: "MeuDock isn’t running.")) }
                try WidgetDataStore.askRefresh(id)
            }
        default:
            throw CLIError(usage)
        }
    }

    private static var isRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.lucasruon.MeuDock")
            .contains { $0.processIdentifier != getpid() }
    }

    private static func data(from arguments: [String]) throws -> [String: Any] {
        var json: [String: Any] = [:]
        var fields: [[String: String]] = []
        var index = 0
        func value(_ option: String) throws -> String {
            index += 1
            guard index < arguments.count else { throw CLIError(String(localized: "Missing value for \(option).")) }
            return arguments[index]
        }
        while index < arguments.count {
            let option = arguments[index]
            switch option {
            case "--json":
                guard arguments.count == 2 else { throw CLIError(String(localized: "--json can’t be combined with other options.")) }
                let text = try value(option)
                var bytes = Data(text.utf8)
                if text == "-" { bytes = try FileHandle.standardInput.read(upToCount: WidgetDataStore.limit + 1) ?? Data() }
                guard let object = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] else {
                    throw CLIError(String(localized: "--json needs a JSON object of up to 256 KB."))
                }
                return object
            case "--text", "--subtitle", "--icon", "--url":
                json[String(option.dropFirst(2))] = try value(option)
            case "--status":
                let status = try value(option)
                guard CustomWidgetCardData.Status(rawValue: status) != nil else {
                    throw CLIError(String(localized: "--status is success, failure, running, warning or neutral."))
                }
                json["status"] = status
            case "--progress":
                guard let number = Double(try value(option)), (0...1).contains(number) else {
                    throw CLIError(String(localized: "--progress goes from 0 to 1."))
                }
                json["progress"] = number
            case "--field":
                let pair = try value(option).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                guard pair.count == 2, !pair[0].isEmpty else { throw CLIError(String(localized: "--field is Name=Value.")) }
                fields.append(["label": pair[0], "value": pair[1]])
            default:
                throw CLIError(usage)
            }
            index += 1
        }
        if !fields.isEmpty { json["fields"] = fields }
        guard !json.isEmpty else { throw CLIError(usage) }
        return json
    }

    /// A new id becomes a data widget in the gallery.
    private static func ensureWidget(_ id: String) throws {
        if CustomWidgetLibrary.widget(id) != nil { return }
        let folder = CustomWidgetLibrary.directory.appendingPathComponent(id, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: folder.path) else {
            throw CLIError(String(localized: "The folder \u{201C}\(id)\u{201D} already holds another widget."))
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var draft = WidgetDraft(.data)
        draft.name = id
        let json = try JSONSerialization.data(withJSONObject: draft.manifest(id: id), options: [.prettyPrinted, .sortedKeys])
        try json.write(to: folder.appendingPathComponent("widget.json"), options: .atomic)
    }
}

/// Puts `meudock` into and removes it from a PATH folder, only when the user clicks.
enum MeuDockCommand {
    private static let marker = "# meudock (MeuDock)"

    enum State: Equatable { case absent, installed(URL), outdated(URL), foreign(URL) }

    /// Both folders are in the factory PATH of a Mac with Homebrew; the first, in that of any Mac.
    private static var directories: [URL] {
        if let path = ProcessInfo.processInfo.environment["MEUDOCK_CLI_DIR"] { return [URL(fileURLWithPath: path, isDirectory: true)] }
        return ["/usr/local/bin", "/opt/homebrew/bin"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private static var script: String {
        "#!/bin/sh\n\(marker)\nexec \(HookCommand.quoted(HookCommand.executable)) --cli \"$@\"\n"
    }

    static var state: State {
        for directory in directories {
            let target = directory.appendingPathComponent("meudock")
            // attributesOfItem doesn't follow symlinks: it also catches a broken symlink.
            guard (try? FileManager.default.attributesOfItem(atPath: target.path)) != nil else { continue }
            guard let text = try? String(contentsOf: target, encoding: .utf8), text.contains(marker) else { return .foreign(target) }
            return text == script ? .installed(target) : .outdated(target)
        }
        return .absent
    }

    /// nil = no folder accepts writing; use `manualCommand()`.
    static func install() -> URL? {
        var targets = directories.map { $0.appendingPathComponent("meudock") }
        switch state {
        case .foreign: return nil
        case .installed(let url), .outdated(let url): targets = [url]
        case .absent: break
        }
        for target in targets where FileManager.default.isWritableFile(atPath: target.deletingLastPathComponent().path) {
            guard (try? Data(script.utf8).write(to: target, options: .atomic)) != nil,
                  (try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)) != nil else { continue }
            return target
        }
        return nil
    }

    /// To run in Terminal when the folders require administrator: the script stays in Application Support
    /// and the command only creates the symlink.
    static func manualCommand() -> String? {
        let source = AgentHookPaths.supportDirectory.appendingPathComponent("meudock")
        try? FileManager.default.createDirectory(at: AgentHookPaths.supportDirectory, withIntermediateDirectories: true)
        guard (try? Data(script.utf8).write(to: source, options: .atomic)) != nil,
              (try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: source.path)) != nil,
              let directory = directories.first else { return nil }
        let target = directory.appendingPathComponent("meudock").path
        return "sudo mkdir -p \(HookCommand.quoted(directory.path)) && sudo ln -sf \(HookCommand.quoted(source.path)) \(HookCommand.quoted(target))"
    }

    /// false = needs Terminal (`sudo rm`).
    static func uninstall(_ target: URL) -> Bool {
        (try? FileManager.default.removeItem(at: target)) != nil
    }
}
