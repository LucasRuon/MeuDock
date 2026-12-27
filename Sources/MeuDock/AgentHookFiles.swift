import AppKit
import CryptoKit
import Foundation

// MeuDock hooks in the other agents (F6.3.2). Each agent has its own file and format:
//
// - Codex: ~/.codex/hooks.json, same events and format as Claude Code. It only runs a hook the user
//   marked as trusted (`/hooks` in Codex), and trust is stored by position in the list.
// - Cursor: ~/.cursor/hooks.json, a list of commands per event.
// - Copilot CLI: a file belonging only to MeuDock in ~/.copilot/hooks/.
// - Gemini CLI: ~/.gemini/settings.json, a format similar to Claude Code's.
// - Antigravity (Gemini CLI's successor): ~/.gemini/config/hooks.json, one named block per owner.

/// Reads, changes and writes someone else's config file: backup first, key order and permissions
/// preserved, invalid JSON is left untouched.
struct HookFile {
    let url: URL
    /// Backup folder, inside MeuDock's Application Support.
    let backupFolder: String

    enum FileError: LocalizedError {
        case invalidJSON(String), write(String, String)
        var errorDescription: String? {
            switch self {
            case .invalidJSON(let file): return String(localized: "\(file) isn't a simple, valid JSON file, so it was left as it was.")
            case .write(let file, let reason): return String(localized: "Couldn't write \(file): \(reason)")
            }
        }
    }

    var backupDirectory: URL { AgentHookPaths.supportDirectory.appendingPathComponent(backupFolder, isDirectory: true) }
    private var displayPath: String { (url.path as NSString).abbreviatingWithTildeInPath }

    /// nil = the file doesn't exist (or is empty).
    func read() throws -> OrderedJSON? {
        guard let data = try? Data(contentsOf: url.resolvingSymlinksInPath()), !Self.isBlank(data) else { return nil }
        guard let json = try? OrderedJSON.parse(data), case .object = json else { throw FileError.invalidJSON(displayPath) }
        return json
    }

    private static func isBlank(_ data: Data) -> Bool { data.allSatisfy { [0x20, 0x0A, 0x0D, 0x09].contains($0) } }

    /// `change` returns false to delete the file (nothing is left in it).
    func edit(_ change: (inout OrderedJSON) -> Bool) throws {
        let target = url.resolvingSymlinksInPath()
        let original = try? Data(contentsOf: target)
        // Exists but couldn't be read (permission): don't write over it.
        if original == nil, FileManager.default.fileExists(atPath: target.path) {
            throw FileError.write(displayPath, String(localized: "no permission to read"))
        }
        let parsed = try read()
        var json = parsed ?? .fields([])
        let keep = change(&json)
        if keep, json == (parsed ?? .fields([])) { return }
        if !keep, original == nil { return }
        if let original { backup(original) }
        do {
            guard keep else {
                try FileManager.default.removeItem(at: target)
                return
            }
            var text = json.serialized()
            if original.map({ $0.last == 0x0A }) ?? true { text += "\n" }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let permissions = (try? FileManager.default.attributesOfItem(atPath: target.path))?[.posixPermissions]
            try Data(text.utf8).write(to: target, options: .atomic)
            if let permissions { try? FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.path) }
        } catch {
            throw FileError.write(displayPath, error.localizedDescription)
        }
    }

    /// Backup of the file before each change; keeps the ten most recent.
    private func backup(_ data: Data) {
        let directory = backupDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let copy = directory.appendingPathComponent("settings-\(formatter.string(from: Date())).json")
        FileManager.default.createFile(atPath: copy.path, contents: data, attributes: [.posixPermissions: 0o600])
        let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("settings-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in files.dropFirst(10) { try? FileManager.default.removeItem(at: old) }
    }
}

/// The command each agent runs: MeuDock's own binary.
enum HookCommand {
    static var executable: String {
        Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? CommandLine.arguments[0]
    }

    static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func isOurs(_ command: String, agent: String) -> Bool {
        command.contains("--agent-hook \(agent)") && command.contains("MeuDock")
    }
}

enum HookAgent: String, CaseIterable, Identifiable {
    case codex, cursor, copilot, gemini, antigravity

    var id: String { rawValue }
    var name: String { AgentStore.agentName(rawValue) }

    enum Install: Equatable { case notInstalled, installed, outdated, invalidFile }

    /// Hook trust in Codex (`hooks.state` in config.toml).
    enum Trust: Equatable { case trusted, missing, disabled }

    struct Status: Equatable {
        var install: Install = .notInstalled
        /// The agent was found on this Mac.
        var available = false
        /// Codex only, with the hooks installed.
        var trust: Trust?
    }

    // MARK: Where

    private static var home: URL {
        if let custom = ProcessInfo.processInfo.environment["MEUDOCK_AGENTS_HOME"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
        }
        return URL(fileURLWithPath: NSHomeDirectory())
    }

    var file: HookFile {
        let path: String
        switch self {
        case .codex: path = ".codex/hooks.json"
        case .cursor: path = ".cursor/hooks.json"
        case .copilot: path = ".copilot/hooks/meudock.json"
        case .gemini: path = ".gemini/settings.json"
        case .antigravity: path = ".gemini/config/hooks.json"
        }
        return HookFile(url: Self.home.appendingPathComponent(path), backupFolder: "\(rawValue)-hooks-backups")
    }

    var displayPath: String {
        "~/" + file.url.path.dropFirst(Self.home.path.count + 1)
    }

    /// What MeuDock can know about this agent.
    var note: String {
        switch self {
        case .codex: return String(localized: "Approvals from the dock. Codex only runs hooks you mark as trusted in it, with /hooks.")
        case .cursor: return String(localized: "Sessions and tools. Cursor doesn't say when it's asking for approval.")
        case .copilot, .gemini: return String(localized: "Sessions, tools and approval alerts, which you answer in the terminal.")
        case .antigravity: return String(localized: "Sessions and tools already used. Antigravity doesn't say when it's asking for approval.")
        }
    }

    private var isAvailable: Bool {
        if ProcessInfo.processInfo.environment["MEUDOCK_AGENTS_HOME"] != nil { return true }
        let (binaries, bundles): ([String], [String])
        switch self {
        case .codex: (binaries, bundles) = (["codex"], ["com.openai.codex"])
        case .cursor: (binaries, bundles) = (["cursor-agent"], ["com.todesktop.230313mzl4w4u92"])
        case .copilot: (binaries, bundles) = (["copilot"], [])
        case .gemini: (binaries, bundles) = (["gemini"], [])
        case .antigravity: (binaries, bundles) = (["agy"], ["com.google.antigravity"])
        }
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var folders = ["/opt/homebrew/bin", "/usr/local/bin"]
            + [".local/bin", ".bun/bin", ".volta/bin", ".npm-global/bin", ".cargo/bin"].map { home + "/" + $0 }
        let nvm = home + "/.nvm/versions/node"
        folders += ((try? fm.contentsOfDirectory(atPath: nvm)) ?? []).map { "\(nvm)/\($0)/bin" }
        return binaries.contains { name in folders.contains { fm.isExecutableFile(atPath: "\($0)/\(name)") } }
            || bundles.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
    }

    // MARK: What to install

    private var specs: [(event: String, waits: Bool)] {
        switch self {
        case .codex:
            return ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop", "Interrupt", "SessionEnd"]
                .map { ($0, false) } + [("PermissionRequest", true)]
        case .cursor:
            return ["sessionStart", "beforeSubmitPrompt", "preToolUse", "postToolUse", "postToolUseFailure",
                    "afterAgentResponse", "stop", "sessionEnd"].map { ($0, false) }
        case .copilot:
            // With PascalCase, Copilot sends the event in Claude Code's format.
            return ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure",
                    "Stop", "ErrorOccurred", "SessionEnd", "notification"].map { ($0, false) }
        case .gemini:
            return ["SessionStart", "BeforeAgent", "BeforeTool", "AfterTool", "Notification", "AfterAgent", "SessionEnd"]
                .map { ($0, false) }
        case .antigravity:
            // No PreToolUse: there the hook's response decides the permission, and "{}" counts as "allow".
            return ["SessionStart", "PreInvocation", "PostToolUse", "Stop"].map { ($0, false) }
        }
    }

    private func command(waits: Bool) -> String {
        let exe = HookCommand.quoted(HookCommand.executable)
        let run = "\(exe) --agent-hook \(rawValue)" + (waits ? "" : " --observe")
        switch self {
        // Antigravity expects a JSON object in every response.
        case .antigravity: return "test -x \(exe) || { echo '{}'; exit 0; }; \(run)"
        // In Copilot, a PreToolUse that exits with an error denies the tool.
        case .copilot: return "test -x \(exe) || exit 0; \(run) || exit 0"
        // Cursor appends a heredoc to the end of the command: MeuDock has to be last.
        default: return "test -x \(exe) || exit 0; \(run)"
        }
    }

    /// A hook in the agent's format.
    private func entry(_ event: String, waits: Bool) -> OrderedJSON {
        let command = OrderedJSON.string(command(waits: waits))
        switch self {
        case .codex:
            var fields: [(String, OrderedJSON)] = [("type", .string("command")), ("command", command)]
            if waits {
                // Fixed in both languages: it is part of the install comparison and of Codex trust.
                fields += [("timeout", .number(ClaudeHookInstaller.waitingTimeout)), ("statusMessage", .string("Esperando a resposta no dock"))]
            } else if event == "SessionEnd" || event == "Interrupt" {
                // Codex limits these two to 3 s and doesn't run them in the background.
                fields.append(("timeout", .number(3)))
            } else {
                fields += [("timeout", .number(10)), ("async", .bool(true))]
            }
            return .fields(fields)
        case .cursor:
            var fields: [(String, OrderedJSON)] = [("command", command), ("timeout", .number(5))]
            // Without this, Cursor stops calling the hook after five consecutive continuations.
            if event == "stop" { fields.append(("loop_limit", .null)) }
            return .fields(fields)
        case .copilot:
            return .fields([("type", .string("command")), ("bash", command), ("timeoutSec", .number(5))])
        case .gemini:
            return .fields([("name", .string("meudock")), ("type", .string("command")), ("command", command), ("timeout", .number(5000))])
        case .antigravity:
            return .fields([("type", .string("command")), ("command", command), ("timeout", .number(5))])
        }
    }

    // MARK: Install and remove

    private static let emptyGroup = OrderedJSON.fields([("hooks", .array([]))])
    private static let antigravityKey = "meudock"

    func install() throws {
        try file.edit { json in
            switch self {
            case .copilot:
                var hooks = OrderedJSON.fields([])
                for spec in specs { hooks.set(spec.event, .array([entry(spec.event, waits: spec.waits)])) }
                json = .fields([("version", .number(1)), ("hooks", hooks)])
            case .antigravity:
                var block = OrderedJSON.fields([])
                for spec in specs {
                    let one = OrderedJSON.array([entry(spec.event, waits: spec.waits)])
                    block.set(spec.event, spec.event == "PostToolUse"
                              ? .array([.fields([("matcher", .string("*")), ("hooks", one)])]) : one)
                }
                json.set(Self.antigravityKey, block)
            case .codex, .cursor, .gemini:
                removeOurs(&json, trimming: false)
                if self == .cursor, json["version"] == nil { json.set("version", .number(1)) }
                var hooks = json["hooks"] ?? .fields([])
                if case .object = hooks {} else { hooks = .fields([]) }
                for spec in specs {
                    let one = entry(spec.event, waits: spec.waits)
                    var list = hooks[spec.event]?.arrayValue ?? []
                    if self == .cursor {
                        list.append(one)
                    } else {
                        let group = OrderedJSON.fields([("hooks", .array([one]))])
                        // The spot that was MeuDock's becomes its own again (see removeOurs).
                        if let index = list.firstIndex(of: Self.emptyGroup) { list[index] = group } else { list.append(group) }
                    }
                    hooks.set(spec.event, .array(list))
                }
                json.set("hooks", hooks)
            }
            return true
        }
    }

    func uninstall() throws {
        try file.edit { json in
            switch self {
            case .copilot:
                return false
            case .antigravity:
                json.set(Self.antigravityKey, nil)
                return json != .fields([])
            case .codex, .cursor, .gemini:
                removeOurs(&json, trimming: true)
                let hooksEmpty = json["hooks"] == nil || json["hooks"] == .fields([])
                guard self != .gemini, hooksEmpty, case let .object(pairs) = json,
                      pairs.allSatisfy({ ["version", "hooks"].contains($0.key) }) else {
                    // Cursor rejects a hooks.json without the "hooks" key.
                    if hooksEmpty { json.set("hooks", self == .cursor ? .fields([]) : nil) }
                    return true
                }
                return false
            }
        }
    }

    /// Removes only MeuDock's hooks. In Codex, trust for the other hooks is stored by their position
    /// in the list: if there are groups after ours, an empty group stays in its place.
    private func removeOurs(_ json: inout OrderedJSON, trimming: Bool) {
        guard var hooks = json["hooks"], case let .object(events) = hooks else { return }
        for event in events {
            guard let groups = event.value.arrayValue else { continue }
            var kept: [OrderedJSON] = []
            var changed = false
            for group in groups {
                if self == .cursor {
                    if isOurs(group) { changed = true } else { kept.append(group) }
                    continue
                }
                guard let list = group["hooks"]?.arrayValue, list.contains(where: isOurs) else { kept.append(group); continue }
                changed = true
                let rest = list.filter { !isOurs($0) }
                if !rest.isEmpty {
                    var copy = group
                    copy.set("hooks", .array(rest))
                    kept.append(copy)
                } else if self == .codex {
                    kept.append(Self.emptyGroup)
                }
            }
            guard changed else { continue }
            if trimming, self == .codex { while kept.last == Self.emptyGroup { kept.removeLast() } }
            hooks.set(event.key, kept.isEmpty ? nil : .array(kept))
        }
        json.set("hooks", hooks)
    }

    private func isOurs(_ hook: OrderedJSON) -> Bool {
        HookCommand.isOurs((hook["command"] ?? hook["bash"])?.stringValue ?? "", agent: rawValue)
    }

    // MARK: State

    func status() -> Status {
        var status = Status(available: isAvailable)
        let json: OrderedJSON?
        do { json = try file.read() } catch {
            status.install = .invalidFile
            return status
        }
        guard let json else { return status }
        let found = ourHooks(in: json)
        if found.isEmpty { return status }
        let complete = found.count == specs.count && specs.allSatisfy { spec in
            found.contains { $0.event == spec.event && $0.hook == entry(spec.event, waits: spec.waits) }
        }
        status.install = complete ? .installed : .outdated
        status.available = true
        if self == .codex, complete { status.trust = codexTrust(found) }
        return status
    }

    private struct Found {
        let event: String
        let group: Int
        let index: Int
        let hook: OrderedJSON
    }

    private func ourHooks(in json: OrderedJSON) -> [Found] {
        guard case let .object(events)? = self == .antigravity ? json[Self.antigravityKey] : json["hooks"] else { return [] }
        var found: [Found] = []
        for event in events {
            for (groupIndex, group) in (event.value.arrayValue ?? []).enumerated() {
                for (index, hook) in (group["hooks"]?.arrayValue ?? [group]).enumerated() where isOurs(hook) {
                    found.append(Found(event: event.key, group: groupIndex, index: index, hook: hook))
                }
            }
        }
        return found
    }

    // MARK: Codex trust

    /// Compares what the user approved in Codex with MeuDock's hooks. Read only: marking as
    /// trusted is the user's security decision, made in Codex itself.
    private func codexTrust(_ found: [Found]) -> Trust {
        let url = file.url
        let config = (try? String(contentsOf: url.deletingLastPathComponent().appendingPathComponent("config.toml"), encoding: .utf8)) ?? ""
        let states = Self.hookStates(config)
        // The key uses the real path of the Codex folder (no symbolic links).
        let folder = realpath(url.deletingLastPathComponent().path, nil).map { pointer -> String in
            defer { free(pointer) }
            return String(cString: pointer)
        } ?? url.deletingLastPathComponent().path
        var result = Trust.trusted
        for item in found {
            let label = Self.snakeCase(item.event)
            let state = states["\(folder)/hooks.json:\(label):\(item.group):\(item.index)"]
            if state?.enabled == false { return .disabled }
            if state?.hash != Self.codexHash(label: label, hook: item.hook) { result = .missing }
        }
        return result
    }

    static func hookStates(_ toml: String) -> [String: (hash: String?, enabled: Bool?)] {
        var states: [String: (hash: String?, enabled: Bool?)] = [:]
        var current: String?
        for raw in toml.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                current = nil
                for quote in ["\"", "'"] where line.hasPrefix("[hooks.state.\(quote)") && line.hasSuffix("\(quote)]") {
                    let key = String(line.dropFirst("[hooks.state.".count + 1).dropLast(2))
                    current = key
                    states[key] = (nil, nil)
                }
                continue
            }
            guard let current, let equals = line.firstIndex(of: "=") else { continue }
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            switch line[..<equals].trimmingCharacters(in: .whitespaces) {
            case "trusted_hash": states[current]?.hash = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            case "enabled": states[current]?.enabled = value.hasPrefix("true")
            default: break
            }
        }
        return states
    }

    private static func snakeCase(_ event: String) -> String {
        event.reduce(into: "") { text, letter in
            if letter.isUppercase, !text.isEmpty { text += "_" }
            text += letter.lowercased()
        }
    }

    /// The same digest Codex computes for a command hook without a matcher: SHA-256 of the compact
    /// JSON, with keys in alphabetical order.
    static func codexHash(label: String, hook: OrderedJSON) -> String {
        func quoted(_ text: String) -> String { "\"" + OrderedJSON.escape(text) + "\"" }
        var isAsync = false
        if case .bool(true)? = hook["async"] { isAsync = true }
        var timeout = "600"
        if case let .number(raw)? = hook["timeout"] { timeout = raw }
        var fields = ["\"async\":\(isAsync)", "\"command\":\(quoted(hook["command"]?.stringValue ?? ""))"]
        if let message = hook["statusMessage"]?.stringValue { fields.append("\"statusMessage\":\(quoted(message))") }
        fields += ["\"timeout\":\(timeout)", "\"type\":\"command\""]
        let text = "{\"event_name\":\(quoted(label)),\"hooks\":[{\(fields.joined(separator: ","))}]}"
        return "sha256:" + SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
