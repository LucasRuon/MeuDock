import Foundation

// Codex in the dock (F6.3.1): reads the sessions that Codex (CLI, extension or the app) writes to
// ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl, without installing or changing anything. Each file is one
// session; only what came in since the previous read is read. Codex doesn't write approval requests,
// so only "working", "finished" and "interrupted" come out of here.

/// A Codex session as the watcher sees it.
struct CodexSessionSnapshot: Equatable {
    var id: String
    var cwd = ""
    var state: AgentState = .ready
    var prompt: String?
    var tool: String?
    var detail: String?
    var toolCount = 0
    var started: Date?
    var turnStarted: Date?
    var updated = Date.distantPast
    /// Date of the last `task_complete` (to notify only about what finished with MeuDock open).
    var finishedAt: Date?
    var finishedTurn: TimeInterval = 0
    /// Rollout of a subagent or internal reviewer: the main session already counts what it does.
    var isSubagent = false
}

/// Interprets the lines of a Codex rollout. No global state: it can be tested with assembled text.
struct CodexRolloutParser {
    var session: CodexSessionSnapshot
    /// Unanswered asynchronous question: Codex keeps working, and the answer arrives as a user message.
    private var openQuestion = false

    init(id: String) { session = CodexSessionSnapshot(id: id) }

    private static let isoFull: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain = ISO8601DateFormatter()

    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        return isoFull.date(from: text) ?? isoPlain.date(from: text)
    }

    mutating func feed(line: Substring) {
        guard line.first == "{", let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        feed(object)
    }

    mutating func feed(_ object: [String: Any]) {
        let type = object["type"] as? String ?? ""
        let payload = object["payload"] as? [String: Any] ?? [:]
        let time = Self.date(object["timestamp"] as? String) ?? session.updated
        if time > session.updated { session.updated = time }

        switch type {
        case "session_meta":
            if let cwd = payload["cwd"] as? String { session.cwd = cwd }
            // A rollout forked from another repeats the original's session_meta: the first one counts.
            if session.started == nil {
                session.isSubagent = (payload["source"] as? [String: Any])?["subagent"] != nil
                    || payload["thread_source"] as? String == "subagent"
            }
            if session.started == nil { session.started = Self.date(payload["timestamp"] as? String) ?? time }
        case "turn_context":
            if let cwd = payload["cwd"] as? String, !cwd.isEmpty { session.cwd = cwd }
        case "response_item":
            responseItem(payload, time: time)
        case "event_msg":
            event(payload, time: time)
        default:
            break
        }
    }

    private mutating func startTurn(_ time: Date) {
        session.state = .working
        session.turnStarted = time
        session.tool = nil
        session.detail = nil
        openQuestion = false
    }

    /// The user wrote in the middle of the turn: the open question was answered.
    private mutating func answered() {
        openQuestion = false
        guard session.state.needsYou else { return }
        session.state = .working
        session.tool = nil
        session.detail = nil
    }

    /// Read started in the middle of a long turn: there is activity without the `task_started` in view.
    private mutating func assumeTurn() {
        if session.state == .ready { session.state = .working }
    }

    private mutating func event(_ payload: [String: Any], time: Date) {
        switch payload["type"] as? String ?? "" {
        case "task_started", "turn_started":
            startTurn(time)
        case "user_message":
            answered()
            if let text = payload["message"] as? String, let line = Self.promptLine(text) { session.prompt = line }
            if session.state != .working { startTurn(time) }
        case "item_completed", "item_started":
            guard let item = payload["item"] as? [String: Any] else { return }
            assumeTurn()
            switch item["type"] as? String ?? "" {
            case "UserMessage":
                answered()
                let parts = (item["content"] as? [[String: Any]]) ?? []
                let text = parts.compactMap { $0["text"] as? String }.joined(separator: " ")
                if let line = Self.promptLine(text) { session.prompt = line }
            case "CommandExecution":
                guard session.state == .working else { return }
                session.tool = String(localized: "Command")
                session.detail = Self.command(item["command"])
                if payload["type"] as? String == "item_completed" { session.toolCount += 1 }
            case "FileChange":
                guard session.state == .working else { return }
                session.tool = String(localized: "Edit")
                session.detail = nil
                session.toolCount += 1
            case "AgentMessage":
                // Message in the middle of the turn: shows it as detail until another tool comes.
                guard session.state == .working else { return }
                let parts = (item["content"] as? [[String: Any]]) ?? []
                let text = parts.compactMap { $0["text"] as? String }.joined(separator: " ")
                if !text.isEmpty { session.tool = nil; session.detail = AgentStore.oneLine(text, limit: 140) }
            default:
                break
            }
        case "exec_command_begin":
            guard session.state == .working else { return }
            session.tool = String(localized: "Command")
            session.detail = Self.command(payload["command"])
            session.toolCount += 1
        case "patch_apply_begin":
            guard session.state == .working else { return }
            session.tool = String(localized: "Edit")
            session.detail = (payload["changes"] as? [String: Any])?.keys.sorted().first
                .map { URL(fileURLWithPath: $0).lastPathComponent }
            session.toolCount += 1
        case "exec_approval_request", "apply_patch_approval_request", "request_permissions":
            session.state = .waiting
        case "request_user_input":
            session.state = .asking
        case "task_complete", "turn_complete":
            session.finishedTurn = session.turnStarted.map { time.timeIntervalSince($0) }
                ?? ((payload["duration_ms"] as? NSNumber)?.doubleValue ?? 0) / 1000
            session.state = .done
            session.tool = nil
            session.detail = (payload["last_agent_message"] as? String).map { AgentStore.oneLine($0, limit: 200) }
            session.turnStarted = nil
            if let error = payload["error"], !(error is NSNull) {
                session.state = .failed
                let message = (error as? [String: Any])?["message"] as? String ?? error as? String
                session.detail = message.map { AgentStore.oneLine($0, limit: 200) } ?? String(localized: "Codex stopped with an error.")
                return
            }
            session.finishedAt = time
        case "turn_aborted":
            session.state = .interrupted
            session.tool = nil
            session.turnStarted = nil
        case "error", "stream_error":
            if session.state == .working, let message = payload["message"] as? String {
                session.detail = AgentStore.oneLine(message, limit: 140)
            }
        default:
            break
        }
    }

    private mutating func responseItem(_ payload: [String: Any], time: Date) {
        let kind = payload["type"] as? String ?? ""
        if kind.hasSuffix("_call") { assumeTurn() }
        guard session.state == .working || session.state.needsYou else { return }
        guard ["function_call", "custom_tool_call", "local_shell_call"].contains(kind) else {
            if kind == "function_call_output" || kind == "custom_tool_call_output", session.state.needsYou, !openQuestion {
                session.state = .working
            }
            return
        }
        let name = payload["name"] as? String ?? (kind == "local_shell_call" ? "shell" : "")
        if openQuestion && !name.hasPrefix("request_user_input") { return }
        switch name {
        case "exec", "exec_command", "shell", "container.exec", "local_shell":
            // The new "exec" runs JavaScript that calls the tools; the commands come in the CommandExecution items.
            if name != "exec" {
                session.tool = String(localized: "Command")
                let args = Self.arguments(payload)
                session.detail = Self.command(args["cmd"] ?? args["command"] ?? (payload["action"] as? [String: Any])?["command"])
            }
        case "apply_patch":
            session.tool = String(localized: "Edit")
            session.detail = nil
        case "request_user_input", "request_user_input_async":
            session.state = .asking
            openQuestion = name.hasSuffix("_async")
            let questions = Self.arguments(payload)["questions"] as? [[String: Any]]
            session.tool = String(localized: "Question")
            session.detail = (questions?.first?["title"] as? String ?? questions?.first?["question"] as? String)
                .map { AgentStore.oneLine($0, limit: 140) }
        case "sleep", "update_plan", "view_image":
            break
        default:
            session.tool = AgentStore.toolTitle(name)
            session.detail = nil
        }
    }

    private static func arguments(_ payload: [String: Any]) -> [String: Any] {
        if let text = payload["arguments"] as? String, let data = text.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { return object }
        return payload["arguments"] as? [String: Any] ?? [:]
    }

    /// Readable command: ["/bin/zsh", "-lc", "npm test"] becomes "npm test".
    static func command(_ value: Any?) -> String? {
        var text: String?
        if let parts = value as? [String] {
            if parts.count >= 3, ["-lc", "-c"].contains(parts[parts.count - 2]) { text = parts.last }
            else { text = parts.joined(separator: " ") }
        } else if let string = value as? String {
            text = string
        }
        return text.flatMap { $0.isEmpty ? nil : AgentStore.oneLine($0, limit: 140) }
    }

    /// First useful line of the prompt (without markdown headers or blocks that Codex injects).
    static func promptLine(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix("<") { return nil }
        let first = trimmed.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        let clean = first.drop { $0 == "#" || $0 == " " }
        return clean.isEmpty ? nil : AgentStore.oneLine(String(clean), limit: 160)
    }
}

/// Watches ~/.codex/sessions and sends what changed to `AgentStore`.
final class CodexSessionWatcher {
    static let shared = CodexSessionWatcher()

    private struct Tracked {
        var parser: CodexRolloutParser
        var offset: UInt64
        var modified: Date
    }

    /// Files without writes for longer than this leave the list.
    static let forgetAfter: TimeInterval = 30 * 60
    /// Turn with no writes for longer than this: Codex was closed midway.
    static let staleTurn: TimeInterval = 15 * 60
    /// On the first read of a large file, only the end matters.
    private static let tailBytes: UInt64 = 768 * 1024

    private let queue = DispatchQueue(label: "MeuDock.codex-sessions", qos: .utility)
    private var tracked: [String: Tracked] = [:]
    private var timer: DispatchSourceTimer?
    private var firstScan = true
    /// Folders from old days with a recently written file (old session resumed).
    private var olderDays: [URL] = []
    private var lastSweep = Date.distantPast
    private var root: URL {
        if let custom = ProcessInfo.processInfo.environment["MEUDOCK_CODEX_HOME"] {
            return URL(fileURLWithPath: custom).appendingPathComponent("sessions")
        }
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex")
        return home.appendingPathComponent("sessions")
    }

    /// Receives the live sessions and those that finished since the last read (with MeuDock open).
    var onUpdate: ((_ sessions: [CodexSessionSnapshot], _ finished: [CodexSessionSnapshot]) -> Void)?

    func start() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 3, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in self?.scan() }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
        queue.async { [weak self] in
            self?.tracked.removeAll()
            self?.firstScan = true
        }
    }

    private func scan() {
        let now = Date()
        var finished: [CodexSessionSnapshot] = []
        let files = recentFiles(now: now)
        var seen = Set<String>()
        for (path, modified, size) in files {
            seen.insert(path)
            if var entry = tracked[path] {
                guard size != entry.offset else { continue }
                let before = entry.parser.session.finishedAt
                if size < entry.offset { entry = fresh(path: path, size: size, modified: modified) }
                else { read(&entry, path: path, to: size) }
                entry.modified = modified
                if let done = entry.parser.session.finishedAt, done != before, !firstScan { finished.append(entry.parser.session) }
                tracked[path] = entry
            } else {
                let entry = fresh(path: path, size: size, modified: modified)
                // File that appeared with MeuDock open and already finished a turn: notify too.
                if !firstScan, let done = entry.parser.session.finishedAt, now.timeIntervalSince(done) < 10 {
                    finished.append(entry.parser.session)
                }
                tracked[path] = entry
            }
        }
        for path in tracked.keys where !seen.contains(path) { tracked[path] = nil }
        firstScan = false

        var sessions: [CodexSessionSnapshot] = []
        for entry in tracked.values where !entry.parser.session.isSubagent {
            var session = entry.parser.session
            // Turn without writes for a long time: Codex was closed without finishing.
            if session.state == .working || session.state.needsYou,
               now.timeIntervalSince(entry.modified) > Self.staleTurn {
                session.state = .interrupted
                session.turnStarted = nil
                session.tool = nil
            }
            sessions.append(session)
        }
        finished.removeAll { $0.isSubagent }
        let callback = onUpdate
        DispatchQueue.main.async { callback?(sessions, finished) }
    }

    /// Rollouts from today and yesterday written in the last 30 min.
    private func recentFiles(now: Date) -> [(String, Date, UInt64)] {
        let fm = FileManager.default
        let calendar = Calendar.current
        var result: [(String, Date, UInt64)] = []
        var days = [0, -1].compactMap { calendar.date(byAdding: .day, value: $0, to: now) }.map { day -> URL in
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            return root.appendingPathComponent(String(format: "%04d/%02d/%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0))
        }
        // Resuming a session writes to the file of the day it was born: one full scan per minute.
        if now.timeIntervalSince(lastSweep) > 60 {
            lastSweep = now
            olderDays = activeOlderDays(now: now, except: Set(days.map(\.path)))
        }
        days += olderDays.filter { !days.map(\.path).contains($0.path) }
        for dir in days {
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            for name in names where name.hasPrefix("rollout-") && name.hasSuffix(".jsonl") {
                let path = dir.appendingPathComponent(name).path
                guard let attributes = try? fm.attributesOfItem(atPath: path),
                      let modified = attributes[.modificationDate] as? Date,
                      now.timeIntervalSince(modified) < Self.forgetAfter else { continue }
                result.append((path, modified, (attributes[.size] as? NSNumber)?.uint64Value ?? 0))
            }
        }
        return result
    }

    private func activeOlderDays(now: Date, except recent: Set<String>) -> [URL] {
        guard let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        var found: [String: URL] = [:]
        for case let file as URL in all where file.pathExtension == "jsonl" {
            let dir = root.appendingPathComponent(file.pathComponents.suffix(4).dropLast().joined(separator: "/"))
            guard !recent.contains(dir.path),
                  let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(modified) < Self.forgetAfter else { continue }
            found[dir.path] = dir
        }
        return Array(found.values)
    }

    private func fresh(path: String, size: UInt64, modified: Date) -> Tracked {
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        // rollout-2026-12-20T10-44-30-<uuid>: the id is what comes after the date.
        let id = name.count > 28 ? String(name.dropFirst(28)) : name
        var entry = Tracked(parser: CodexRolloutParser(id: "codex-" + id), offset: 0, modified: modified)
        guard let handle = FileHandle(forReadingAtPath: path) else { return entry }
        defer { try? handle.close() }
        // The first line (session_meta) carries the folder; it can be large because of the instructions.
        var head = Data()
        while head.count < 4 * 1024 * 1024, let chunk = try? handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            head.append(chunk)
            if chunk.contains(0x0A) { break }
        }
        if let newline = head.firstIndex(of: 0x0A), let line = String(data: head[..<newline], encoding: .utf8) {
            entry.parser.feed(line: Substring(line))
        }
        let start = size > Self.tailBytes ? size - Self.tailBytes : 0
        entry.offset = start
        read(&entry, path: path, to: size, handle: handle, skipPartialFirstLine: start > 0)
        return entry
    }

    private func read(_ entry: inout Tracked, path: String, to size: UInt64, handle existing: FileHandle? = nil,
                      skipPartialFirstLine: Bool = false) {
        let handle = existing ?? FileHandle(forReadingAtPath: path)
        guard let handle else { return }
        defer { if existing == nil { try? handle.close() } }
        do {
            try handle.seek(toOffset: entry.offset)
            guard let data = try handle.read(upToCount: Int(size - entry.offset)), !data.isEmpty else { return }
            // Whole lines only: the rest is left for the next read.
            guard let lastNewline = data.lastIndex(of: 0x0A) else { return }
            var body = data[data.startIndex...lastNewline]
            if skipPartialFirstLine, let first = body.firstIndex(of: 0x0A) { body = body[body.index(after: first)...] }
            entry.offset += UInt64(lastNewline - data.startIndex + 1)
            guard let text = String(data: body, encoding: .utf8) else { return }
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                entry.parser.feed(line: line)
            }
        } catch {
            return
        }
    }
}
