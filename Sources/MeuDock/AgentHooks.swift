import AppKit
import Foundation
import Network
import Security

// Local server for agent hooks (F6.2) and installation of the hooks in ~/.claude/settings.json.
// The server listens only on 127.0.0.1, on a port chosen by the system, and only accepts requests with
// the key stored (mode 600) in ~/Library/Application Support/MeuDock/agent-hook.json.

struct AgentHookRequest {
    let agent: String
    let payload: [String: Any]
    let ancestors: [pid_t]
    /// Came from an async hook: only informs, never waits for a reply.
    let observe: Bool
}

final class AgentHookServer {
    static let shared = AgentHookServer()

    /// Receives each event on the main thread; `reply` returns the response body (nil = nothing to decide).
    /// `gone` is called if the hook gives up (Claude Code quit or the hook's time ran out).
    var handler: ((AgentHookRequest, _ reply: @escaping (Data?) -> Void, _ onGone: @escaping (@escaping () -> Void) -> Void) -> Void)?

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "MeuDock.agent-hooks")
    private let token: String = {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }()
    private(set) var port: UInt16?
    static let maxBody = 8 * 1024 * 1024

    func start() {
        guard listener == nil else { return }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.acceptLocalOnly = true
        guard let listener = try? NWListener(using: parameters) else {
            NSLog("MeuDock: hook server did not open")
            return
        }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self else { return }
            switch state {
            case .ready:
                if let port = listener?.port?.rawValue {
                    self.port = port
                    self.writeEndpoint(port: port)
                    NSLog("MeuDock: agent hooks on 127.0.0.1:\(port)")
                }
            case .failed(let error):
                NSLog("MeuDock: hook server failed: \(error)")
                listener?.cancel()
                DispatchQueue.main.async {
                    guard self.listener === listener else { return }
                    self.stop()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.start() }
                }
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
        port = nil
        removeEndpoint()
    }

    // MARK: File with port and key

    private func writeEndpoint(port: UInt16) {
        let directory = AgentHookPaths.supportDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let endpoint = AgentHookEndpoint(port: port, token: token, pid: getpid())
        guard let data = try? JSONEncoder().encode(endpoint) else { return }
        let url = AgentHookPaths.endpointFile
        // Creates it empty with 600 before putting the key in.
        FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        try? data.write(to: url)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Deletes the file only if it still belongs to this process.
    func removeEndpoint() {
        let url = AgentHookPaths.endpointFile
        if let data = try? Data(contentsOf: url),
           let endpoint = try? JSONDecoder().decode(AgentHookEndpoint.self, from: data),
           endpoint.pid != getpid() { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Minimal HTTP

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        // Whoever connects and does not send the whole request is not left hanging.
        let deadline = DispatchWorkItem { connection.cancel() }
        queue.asyncAfter(deadline: .now() + 10, execute: deadline)
        receive(connection, buffer: Data(), deadline: deadline)
    }

    private func receive(_ connection: NWConnection, buffer: Data, deadline: DispatchWorkItem) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if buffer.count > Self.maxBody + 16 * 1024 || error != nil {
                deadline.cancel(); connection.cancel(); return
            }
            switch Self.parse(buffer) {
            case .incomplete:
                if complete { deadline.cancel(); connection.cancel() } else { self.receive(connection, buffer: buffer, deadline: deadline) }
            case .invalid(let status):
                deadline.cancel()
                self.respond(connection, status: status, body: nil)
            case .request(let headers, let path, let body):
                deadline.cancel()
                self.handle(connection, headers: headers, path: path, body: body)
            }
        }
    }

    private enum Parsed {
        case incomplete
        case invalid(Int)
        case request(headers: [String: String], path: String, body: Data)
    }

    private static func parse(_ buffer: Data) -> Parsed {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            return buffer.count > 16 * 1024 ? .invalid(431) : .incomplete
        }
        guard let head = String(data: buffer[buffer.startIndex..<end.lowerBound], encoding: .utf8) else { return .invalid(400) }
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ")
        guard start.count >= 2, start[0] == "POST" else { return .invalid(405) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let length = Int(headers["content-length"] ?? ""), length >= 0, length <= maxBody else { return .invalid(411) }
        let bodyStart = end.upperBound
        guard buffer.count - (bodyStart - buffer.startIndex) >= length else { return .incomplete }
        return .request(headers: headers, path: String(start[1]), body: buffer[bodyStart..<bodyStart + length])
    }

    private func handle(_ connection: NWConnection, headers: [String: String], path: String, body: Data) {
        let expected = Data("Bearer \(token)".utf8)
        let given = Data((headers["authorization"] ?? "").utf8)
        // Constant-time comparison.
        var diff = UInt8(expected.count == given.count ? 0 : 1)
        for (a, b) in zip(expected, given) { diff |= a ^ b }
        guard diff == 0 else { respond(connection, status: 401, body: nil); return }
        guard path.hasPrefix("/hook/"),
              let payload = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            respond(connection, status: 400, body: nil); return
        }
        let agent = String(path.dropFirst("/hook/".count))
        let ancestors = (headers["x-meudock-ancestors"] ?? "").split(separator: ",").compactMap { pid_t($0) }
        let request = AgentHookRequest(agent: agent, payload: payload, ancestors: ancestors,
                                       observe: headers["x-meudock-mode"] == "observe")
        var answered = false
        let reply: (Data?) -> Void = { [weak self] data in
            self?.queue.async {
                guard !answered else { return }
                answered = true
                self?.respond(connection, status: 200, body: data)
            }
        }
        // The hook gave up (end of the connection on the other side) before the reply.
        let onGone: (@escaping () -> Void) -> Void = { [weak self] callback in
            self?.queue.async {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, complete, error in
                    guard complete || error != nil else { return }
                    self?.queue.async {
                        guard !answered else { return }
                        answered = true
                        connection.cancel()
                        DispatchQueue.main.async(execute: callback)
                    }
                }
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let handler = self?.handler else { reply(nil); return }
            handler(request, reply, onGone)
        }
    }

    private func respond(_ connection: NWConnection, status: Int, body: Data?) {
        let body = body ?? Data()
        let reason = status == 200 ? "OK" : "Error"
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if !body.isEmpty { head += "Content-Type: application/json\r\n" }
        head += "\r\n"
        var data = Data(head.utf8)
        data.append(body)
        connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
    }
}

// MARK: Hooks in Claude Code's settings.json

enum ClaudeHookInstaller {
    enum Status: Equatable {
        case notInstalled
        case installed
        /// Installed with the path of another MeuDock build.
        case outdated
        case invalidFile
    }

    static var settingsURL: URL {
        if let custom = ProcessInfo.processInfo.environment["MEUDOCK_CLAUDE_SETTINGS"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
        }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/settings.json")
    }

    private static var file: HookFile { HookFile(url: settingsURL, backupFolder: "claude-settings-backups") }
    static var backupDirectory: URL { file.backupDirectory }

    /// The command of each hook: without MeuDock in place, ends silently.
    static func command(observe: Bool) -> String {
        let exe = HookCommand.quoted(HookCommand.executable)
        return "test -x \(exe) || exit 0; \(exe) --agent-hook claude" + (observe ? " --observe" : "")
    }

    static func isOurs(_ command: String) -> Bool {
        HookCommand.isOurs(command, agent: "claude")
    }

    /// (event, matcher, waits for a reply?)
    static let specs: [(event: String, matcher: String?, waits: Bool)] = [
        ("SessionStart", nil, false),
        ("UserPromptSubmit", nil, false),
        ("PreToolUse", "*", false),
        ("PostToolUse", "*", false),
        ("PostToolUseFailure", "*", false),
        ("Notification", nil, false),
        ("Stop", nil, false),
        ("StopFailure", nil, false),
        ("Interrupt", nil, false),
        ("SessionEnd", nil, false),
        ("PermissionRequest", "*", true),
        ("PreToolUse", "AskUserQuestion", true),
    ]

    /// Maximum time (s) Claude Code waits for a hook that is awaiting the reply from the dock.
    static let waitingTimeout = 900

    static func status() -> Status {
        guard let data = try? Data(contentsOf: settingsURL) else { return .notInstalled }
        guard let json = try? OrderedJSON.parse(data) else { return .invalidFile }
        let commands = ourCommands(in: json)
        if commands.isEmpty { return .notInstalled }
        let expected = Set([command(observe: true), command(observe: false)])
        let complete = commands.count == specs.count && Set(commands).isSubset(of: expected)
        return complete ? .installed : .outdated
    }

    private static func ourCommands(in json: OrderedJSON) -> [String] {
        guard case let .object(events)? = json["hooks"] else { return [] }
        var found: [String] = []
        for event in events {
            for group in event.value.arrayValue ?? [] {
                for hook in group["hooks"]?.arrayValue ?? [] {
                    if let command = hook["command"]?.stringValue, isOurs(command) { found.append(command) }
                }
            }
        }
        return found
    }

    /// Adds MeuDock's hooks, alongside the existing ones, after saving a copy.
    static func install() throws {
        try file.edit { json in
            json = removingOurs(json)
            var hooks = json["hooks"] ?? .fields([])
            if case .object = hooks {} else { hooks = .fields([]) }
            for spec in specs {
                var entry: [(String, OrderedJSON)] = [
                    ("type", .string("command")),
                    ("command", .string(command(observe: !spec.waits))),
                    ("timeout", .number(spec.waits ? waitingTimeout : 10)),
                ]
                if !spec.waits { entry.append(("async", .bool(true))) }
                var group: [(String, OrderedJSON)] = []
                if let matcher = spec.matcher { group.append(("matcher", .string(matcher))) }
                group.append(("hooks", .array([.fields(entry)])))
                var list = hooks[spec.event]?.arrayValue ?? []
                list.append(.fields(group))
                hooks.set(spec.event, .array(list))
            }
            json.set("hooks", hooks)
            return true
        }
    }

    /// Removes only MeuDock's hooks; the others stay as they were.
    static func uninstall() throws {
        try file.edit { json in
            json = removingOurs(json)
            return true
        }
    }

    private static func removingOurs(_ json: OrderedJSON) -> OrderedJSON {
        guard case let .object(events)? = json["hooks"] else { return json }
        var result = json
        var hooks = OrderedJSON.fields([])
        if case .object = json["hooks"]! { hooks = json["hooks"]! }
        for event in events {
            guard case let .array(groups) = event.value else { continue }
            var kept: [OrderedJSON] = []
            var changed = false
            for group in groups {
                guard case let .array(list)? = group["hooks"] else { kept.append(group); continue }
                let filtered = list.filter { !isOurs($0["command"]?.stringValue ?? "") }
                if filtered.count == list.count { kept.append(group); continue }
                changed = true
                if filtered.isEmpty { continue }
                var copy = group
                copy.set("hooks", .array(filtered))
                kept.append(copy)
            }
            guard changed else { continue }
            hooks.set(event.key, kept.isEmpty ? nil : .array(kept))
        }
        if case let .object(pairs) = hooks, pairs.isEmpty {
            result.set("hooks", nil)
        } else {
            result.set("hooks", hooks)
        }
        return result
    }
}
