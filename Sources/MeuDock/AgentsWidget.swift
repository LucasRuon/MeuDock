import AppKit
import Combine
import SwiftUI

// Agent sessions in the dock (F6.2; Codex, Cursor, Copilot, Gemini and Antigravity in F6.3.2): what each
// session is doing, the approval requests and the questions (AskUserQuestion), which can be answered
// from the dock for a while before the terminal asks.

enum AgentState: Equatable {
    case ready, working, waiting, asking, done, failed, interrupted

    var title: String {
        switch self {
        case .ready: return String(localized: "Ready")
        case .working: return String(localized: "Working")
        case .waiting: return String(localized: "Needs approval")
        case .asking: return String(localized: "Has a question")
        case .done: return String(localized: "Done (agent finished)", defaultValue: "Done")
        case .failed: return String(localized: "Stopped with an error")
        case .interrupted: return String(localized: "Interrupted")
        }
    }

    /// On the dock face, when the title doesn't fit next to the project name.
    var shortTitle: String {
        switch self {
        case .ready, .done: return String(localized: "ok", comment: "Short state of a session that is ready")
        case .working: return String(localized: "busy", comment: "Short state of a session that is working")
        case .waiting: return "!"
        case .asking: return "?"
        case .failed: return String(localized: "error", comment: "Short state")
        case .interrupted: return String(localized: "halted", comment: "Short state")
        }
    }

    var color: Color {
        switch self {
        case .ready: return .secondary
        case .working: return .green
        case .waiting: return .orange
        case .asking: return .blue
        case .done: return .teal
        case .failed: return .red
        case .interrupted: return .gray
        }
    }

    var needsYou: Bool { self == .waiting || self == .asking }
}

struct AgentSession: Identifiable, Equatable {
    let id: String
    var agent: String
    var cwd: String
    var state: AgentState = .ready
    var prompt: String?
    var tool: String?
    var detail: String?
    var toolCount = 0
    var started = Date()
    var turnStarted: Date?
    var updated = Date()
    var agentPid: pid_t?
    var terminalPid: pid_t?

    var project: String {
        let name = URL(fileURLWithPath: cwd).lastPathComponent
        return name.isEmpty ? "~" : name
    }
}

/// A request that needs the user: a tool approval or a question.
struct AgentPrompt: Identifiable {
    enum Kind { case approval, question }
    struct Question: Identifiable {
        let id = UUID()
        let text: String
        let header: String
        let options: [(label: String, description: String)]
        let multiSelect: Bool
    }

    let id = UUID()
    let sessionID: String
    let kind: Kind
    let tool: String
    let summary: String
    /// The whole request, uncut: it is what the approval allows.
    let full: String
    let created = Date()
    /// Until when the dock can answer (nil = it only informs; the answer is given in the terminal).
    var deadline: Date?
    var questions: [Question] = []
    var hasSuggestions = false
    /// What "Always for this session" would allow.
    var grants = ""
    /// Claude Code's suggestion turns on accept-edits mode, not just a rule.
    var suggestsMode = false
}

@MainActor
final class AgentStore: ObservableObject {
    static let shared = AgentStore()

    @Published private(set) var sessions: [AgentSession] = []
    @Published private(set) var prompts: [AgentPrompt] = []
    @Published private(set) var hookStatus: ClaudeHookInstaller.Status = .notInstalled
    @Published private(set) var hookError: String?
    /// The other agents, each with its own hooks file.
    @Published private(set) var agentStatus: [HookAgent: HookAgent.Status] = [:]
    @Published private(set) var agentErrors: [HookAgent: String] = [:]

    /// Answer approvals and questions from the dock (with the terminal not in front).
    @Published var answerInDock: Bool {
        didSet { UserDefaults.standard.set(answerInDock, forKey: "agentsAnswerInDock") }
    }
    /// How long the dock holds the request before the terminal asks.
    @Published var waitSeconds: Int {
        didSet { UserDefaults.standard.set(waitSeconds, forKey: "agentsWaitSeconds") }
    }
    /// Private mode, for screen sharing: prompts, commands, paths and messages disappear.
    @Published var privateMode: Bool {
        didSet {
            UserDefaults.standard.set(privateMode, forKey: "agentsPrivate")
            // Alerts already on screen show the content: they are removed.
            guard privateMode else { return }
            for prompt in prompts { DockToast.shared.close(id: "agent-\(prompt.id)") }
            for session in sessions { DockToast.shared.close(id: "agent-done-\(session.id)") }
            DockNotifier.shared.remove(prefix: "agent-")
        }
    }
    @Published var alertOnFinish: Bool {
        didSet { UserDefaults.standard.set(alertOnFinish, forKey: "agentsAlertFinish") }
    }
    @Published var alertOnRequest: Bool {
        didSet { UserDefaults.standard.set(alertOnRequest, forKey: "agentsAlertRequest") }
    }
    /// Follow Codex through the sessions it writes to ~/.codex/sessions (read only).
    @Published var followCodex: Bool {
        didSet {
            UserDefaults.standard.set(followCodex, forKey: "agentsFollowCodex")
            followCodex ? startCodex() : stopCodex()
        }
    }

    static let waitOptions = [30, 60, 120, 300, 600]
    /// Turns shorter than this don't alert when they finish.
    static let finishAlertMinimum: TimeInterval = 20

    private var replies: [UUID: (Data?) -> Void] = [:]
    private var payloads: [UUID: [String: Any]] = [:]
    private var timeouts: [UUID: DispatchWorkItem] = [:]
    private var pruneTimer: Timer?
    /// Sessions that already sent SessionEnd: late async hooks don't recreate them.
    private var endedSessions: [String] = []

    /// Tests make their own store over a temporary suite; the app only uses `shared`.
    init(defaults: UserDefaults = .standard) {
        answerInDock = defaults.object(forKey: "agentsAnswerInDock") as? Bool ?? true
        let wait = defaults.integer(forKey: "agentsWaitSeconds")
        waitSeconds = Self.waitOptions.contains(wait) ? wait : 30
        privateMode = defaults.bool(forKey: "agentsPrivate")
        alertOnFinish = defaults.object(forKey: "agentsAlertFinish") as? Bool ?? true
        alertOnRequest = defaults.object(forKey: "agentsAlertRequest") as? Bool ?? true
        followCodex = defaults.object(forKey: "agentsFollowCodex") as? Bool ?? true
    }

    // MARK: Lifecycle

    /// Stands in for the sound, toast and notification of a request; nil raises them.
    var requestAlert: ((AgentPrompt, AgentSession) -> Void)?
    /// On while the demo loads at launch.
    private var silent = false

    /// The demo (`MEUDOCK_DEBUG_SAMPLE`) shows sample sessions and starts no real integration.
    /// Tests pass `integrations` to stand in for the real ones.
    func start(environment: [String: String] = ProcessInfo.processInfo.environment, integrations: (() -> Void)? = nil) {
        if environment["MEUDOCK_DEBUG_SAMPLE"] != nil {
            // Shown at every launch, so it must not sound or notify.
            debugSample(alerting: false)
        } else {
            (integrations ?? startIntegrations)()
        }
    }

    private func startIntegrations() {
        AgentHookServer.shared.handler = { [weak self] request, reply, onGone in
            MainActor.assumeIsolated { self?.handle(request, reply: reply, onGone: onGone) }
        }
        AgentHookServer.shared.start()
        refreshStatus()
        // Hooks from a build somewhere else: point them to this one.
        if hookStatus == .outdated { connect() }
        for agent in HookAgent.allCases where agentStatus[agent]?.install == .outdated { connect(agent) }
        let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.prune() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pruneTimer = timer
        if followCodex { startCodex() }
    }

    func shutdown() {
        CodexSessionWatcher.shared.stop()
        for (id, reply) in replies { reply(nil); timeouts[id]?.cancel() }
        replies.removeAll()
        AgentHookServer.shared.stop()
    }

    func refreshStatus() {
        hookStatus = ClaudeHookInstaller.status()
        var next: [HookAgent: HookAgent.Status] = [:]
        for agent in HookAgent.allCases { next[agent] = agent.status() }
        if next != agentStatus { agentStatus = next }
    }

    /// Agents connected through hooks, for the panel.
    var connectedNames: [String] {
        (hookStatus == .installed ? [Self.agentName("claude")] : [])
            + HookAgent.allCases.filter { agentStatus[$0]?.install == .installed }.map(\.name)
    }

    func connect(_ agent: HookAgent) { change(agent) { try agent.install() } }

    func disconnect(_ agent: HookAgent) {
        change(agent) { try agent.uninstall() }
        guard agentStatus[agent]?.install == .notInstalled else { return }
        // Sessions that came from the hooks would get no more news (Codex ones carry on through the logs).
        for session in sessions where session.agent == agent.rawValue {
            clearPrompts(for: session.id)
            if !(agent == .codex && followCodex) { dismiss(session.id) }
        }
    }

    private func change(_ agent: HookAgent, _ body: () throws -> Void) {
        do {
            try body()
            agentErrors[agent] = nil
        } catch {
            agentErrors[agent] = error.localizedDescription
        }
        refreshStatus()
    }

    func connect() {
        do {
            try ClaudeHookInstaller.install()
            hookError = nil
        } catch {
            hookError = error.localizedDescription
        }
        refreshStatus()
    }

    func disconnect() {
        do {
            try ClaudeHookInstaller.uninstall()
            hookError = nil
        } catch {
            hookError = error.localizedDescription
        }
        refreshStatus()
    }

    // MARK: Codex

    /// Codex sessions removed from the list by hand, with the date of the last write seen (they come back
    /// if they write again).
    private var dismissedCodex: [String: Date] = [:]

    private func startCodex() {
        // The settings toggle must not read ~/.codex in the demo either.
        guard !EventHub.sample else { return }
        let watcher = CodexSessionWatcher.shared
        watcher.onUpdate = { [weak self] snapshots, finished in
            MainActor.assumeIsolated { self?.applyCodex(snapshots, finished: finished) }
        }
        watcher.start()
    }

    private func stopCodex() {
        CodexSessionWatcher.shared.stop()
        sessions.removeAll { $0.agent == "codex" }
    }

    func applyCodex(_ snapshots: [CodexSessionSnapshot], finished: [CodexSessionSnapshot]) {
        guard followCodex else { return }
        var visible: [AgentSession] = []
        for snapshot in snapshots {
            if let dismissed = dismissedCodex[snapshot.id] {
                if snapshot.updated <= dismissed { continue }
                dismissedCodex[snapshot.id] = nil
            }
            // A session open and idle, with no request at all: not of interest.
            if snapshot.state == .ready && snapshot.prompt == nil { continue }
            var session = sessions.first { $0.id == snapshot.id }
                ?? AgentSession(id: snapshot.id, agent: "codex", cwd: snapshot.cwd)
            session.cwd = snapshot.cwd
            session.state = snapshot.state
            session.prompt = snapshot.prompt
            session.tool = snapshot.tool
            session.detail = snapshot.detail
            session.toolCount = snapshot.toolCount
            session.started = snapshot.started ?? session.started
            session.turnStarted = snapshot.turnStarted
            session.updated = snapshot.updated
            // The log doesn't carry approval requests: the hook is what knows about them.
            if let prompt = prompts.last(where: { $0.sessionID == snapshot.id }) {
                if snapshot.state == .working || snapshot.state.needsYou {
                    session.state = prompt.kind == .approval ? .waiting : .asking
                } else if snapshot.updated > prompt.created {
                    clearPrompts(for: snapshot.id)
                }
            }
            visible.append(session)
        }
        let ids = Set(visible.map(\.id))
        // A request can arrive through the hook before the session log is read.
        let asked = Set(prompts.map(\.sessionID))
        var next = sessions.filter { $0.agent != "codex" || ids.contains($0.id) || asked.contains($0.id) }
        for session in visible {
            if let index = next.firstIndex(where: { $0.id == session.id }) {
                if next[index] != session { next[index] = session }
            } else {
                next.append(session)
            }
        }
        if next != sessions { sessions = next }
        for snapshot in finished where snapshot.finishedTurn >= Self.finishAlertMinimum {
            guard let session = sessions.first(where: { $0.id == snapshot.id }) else { continue }
            announceFinish(session, turn: snapshot.finishedTurn)
        }
    }

    var needsYouCount: Int { prompts.count }

    /// Sessions that show on the face: first the ones asking for something, then the ones working.
    var faceSessions: [AgentSession] {
        sessions.sorted { a, b in
            func rank(_ s: AgentSession) -> Int {
                if s.state.needsYou { return 0 }
                if s.state == .working { return 1 }
                return 2
            }
            return rank(a) != rank(b) ? rank(a) < rank(b) : a.updated > b.updated
        }
    }

    // MARK: Events

    private func handle(_ request: AgentHookRequest, reply: @escaping (Data?) -> Void, onGone: @escaping (@escaping () -> Void) -> Void) {
        guard let payload = AgentHookEvents.normalize(agent: request.agent, request.payload) else { reply(nil); return }
        guard let sessionID = payload["session_id"] as? String, let event = payload["hook_event_name"] as? String else {
            reply(nil); return
        }
        // Cursor resumes an ended conversation without sending another SessionStart: a new request reopens it.
        // (In Claude Code and Codex the hooks are async, and a late request proves nothing.)
        if event == "SessionStart" || (event == "UserPromptSubmit" && Self.onlyNotices(request.agent)) {
            endedSessions.removeAll { $0 == sessionID }
        }
        if endedSessions.contains(sessionID) { reply(nil); return }
        if request.agent == "codex" {
            // A hook arrived: the user has already trusted them in Codex.
            if event == "SessionStart", agentStatus[.codex]?.trust != .trusted { refreshStatus() }
            if followCodex, event != "PermissionRequest" {
                besideRollout(event, sessionID: sessionID, payload: payload, ancestors: request.ancestors)
                reply(nil)
                return
            }
        }
        let cwd = payload["cwd"] as? String ?? ""
        var session = sessions.first { $0.id == sessionID } ?? AgentSession(id: sessionID, agent: request.agent, cwd: cwd)
        if !cwd.isEmpty { session.cwd = cwd }
        session.updated = Date()
        if Self.needsLocating(session) { locate(&session, ancestors: request.ancestors) }
        let toolName = payload["tool_name"] as? String ?? ""
        let input = payload["tool_input"] as? [String: Any] ?? [:]
        var held = false

        switch event {
        case "SessionStart":
            session.state = .ready
        case "UserPromptSubmit":
            session.state = .working
            clearPrompts(for: sessionID)
            session.prompt = (payload["prompt"] as? String).map { Self.oneLine($0, limit: 160) }
            session.turnStarted = Date()
            session.tool = nil
            session.detail = nil
        case "PreToolUse" where request.observe:
            session.state = toolName == "AskUserQuestion" ? .asking : .working
            session.tool = Self.toolTitle(toolName)
            session.detail = Self.toolSummary(toolName, input)
            session.toolCount += 1
            if session.turnStarted == nil { session.turnStarted = Date() }
            // With no end of request in the hook (denied in the terminal), the next tool shows that it ended.
            if Self.onlyNotices(request.agent) { clearPrompts(for: sessionID) }
        case AgentHookEvents.activity:
            session.state = .working
            if session.turnStarted == nil { session.turnStarted = Date() }
            if !toolName.isEmpty {
                session.tool = Self.toolTitle(toolName)
                session.detail = Self.toolSummary(toolName, input)
                session.toolCount += 1
            }
        case AgentHookEvents.message:
            session.tool = nil
            session.detail = (payload["text"] as? String).map { Self.oneLine($0, limit: 200) }
        case "PreToolUse":
            // A hook that waits: only the question (AskUserQuestion).
            session.state = .asking
            held = addPrompt(kind: .question, session: session, payload: payload, reply: reply, onGone: onGone)
        case "PermissionRequest":
            if toolName == "AskUserQuestion" { break }
            session.state = .waiting
            held = addPrompt(kind: .approval, session: session, payload: payload, reply: reply, onGone: onGone)
        case "PostToolUse", "PostToolUseFailure":
            // A late async hook doesn't reopen a turn that already ended.
            if session.state != .done && session.state != .interrupted && session.state != .failed { session.state = .working }
            // Subagents and parallel tools share the session_id: only this tool's card goes away.
            let title = Self.toolTitle(toolName), summary = Self.toolSummary(toolName, input) ?? ""
            let any = Self.onlyNotices(request.agent)
            clearPrompts(for: sessionID) { any || ($0.tool == title && $0.summary == summary) }
        case "Notification":
            let type = payload["notification_type"] as? String ?? ""
            if type == "permission_prompt" && session.state != .asking { session.state = .waiting }
            if type == "elicitation_dialog" { session.state = .asking }
            if Self.onlyNotices(request.agent), type == "permission_prompt" || type == "elicitation_dialog" {
                let text = (payload["message"] as? String).map { Self.oneLine($0, limit: 140) }
                notice(session.state == .asking ? .question : .approval, session: session,
                       tool: toolName.isEmpty ? session.tool ?? "" : Self.toolTitle(toolName),
                       summary: (toolName.isEmpty ? session.detail : Self.toolSummary(toolName, input)) ?? text ?? "")
            }
        case "Stop":
            let turn = session.turnStarted.map { Date().timeIntervalSince($0) } ?? 0
            session.state = .done
            // Cursor sends the reply in a separate event, before this one.
            session.detail = (payload["last_assistant_message"] as? String).map { Self.oneLine($0, limit: 200) }
                ?? (session.tool == nil ? session.detail : nil)
            session.tool = nil
            session.turnStarted = nil
            clearPrompts(for: sessionID)
            if turn >= Self.finishAlertMinimum { announceFinish(session, turn: turn) }
        case "StopFailure":
            session.state = .failed
            session.detail = (payload[AgentHookEvents.errorDetail] as? String).map { Self.oneLine($0, limit: 200) }
                ?? Self.errorText(payload["error"] as? String)
            session.tool = nil
            session.turnStarted = nil
            clearPrompts(for: sessionID)
        case "Interrupt":
            session.state = .interrupted
            session.tool = nil
            session.turnStarted = nil
            clearPrompts(for: sessionID)
        case "SessionEnd":
            clearPrompts(for: sessionID)
            sessions.removeAll { $0.id == sessionID }
            endedSessions.append(sessionID)
            if endedSessions.count > 50 { endedSessions.removeFirst(endedSessions.count - 50) }
            reply(nil)
            return
        default:
            break
        }
        if let index = sessions.firstIndex(where: { $0.id == sessionID }) {
            sessions[index] = session
        } else {
            sessions.append(session)
        }
        if !held { reply(nil) }
    }

    /// Agents that only announce the request: the answer is always given in their terminal.
    private static func onlyNotices(_ agent: String) -> Bool { !["claude", "codex"].contains(agent) }

    /// Codex with the session log on: the state and the finish alert come from it. The hooks only
    /// add the session's terminal and the time a request stopped being valid.
    private func besideRollout(_ event: String, sessionID: String, payload: [String: Any], ancestors: [pid_t]) {
        if let index = sessions.firstIndex(where: { $0.id == sessionID }), Self.needsLocating(sessions[index]) {
            locate(&sessions[index], ancestors: ancestors)
        }
        switch event {
        case "PostToolUse":
            let name = payload["tool_name"] as? String ?? ""
            let title = Self.toolTitle(name), summary = Self.toolSummary(name, payload["tool_input"] as? [String: Any] ?? [:]) ?? ""
            clearPrompts(for: sessionID) { $0.tool == title && $0.summary == summary }
        case "UserPromptSubmit", "Stop", "Interrupt":
            clearPrompts(for: sessionID)
        case "SessionEnd":
            clearPrompts(for: sessionID)
            dismissedCodex[sessionID] = Date()
            sessions.removeAll { $0.id == sessionID }
        default:
            break
        }
    }

    /// A request that can only be answered in the terminal: card and alert, without holding the agent.
    private func notice(_ kind: AgentPrompt.Kind, session: AgentSession, tool: String, summary: String) {
        clearPrompts(for: session.id)
        let prompt = AgentPrompt(sessionID: session.id, kind: kind, tool: tool, summary: summary, full: summary)
        prompts.append(prompt)
        announce(prompt, session: session)
    }

    /// The process or the terminal is missing, or the session was resumed in another process.
    private static func needsLocating(_ session: AgentSession) -> Bool {
        guard let pid = session.agentPid, session.terminalPid != nil else { return true }
        return !ProcessTree.isAlive(pid)
    }

    /// Finds the session's process (the first one above the hook's shell) and the terminal app.
    private func locate(_ session: inout AgentSession, ancestors: [pid_t]) {
        let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "env", "timeout", "login"]
        if let pid = session.agentPid, !ProcessTree.isAlive(pid) {
            session.agentPid = nil
            session.terminalPid = nil
        }
        if session.agentPid == nil {
            session.agentPid = ancestors.first { !shells.contains(ProcessTree.name(of: $0)) }
        }
        if session.terminalPid == nil {
            session.terminalPid = ancestors.first { pid in
                guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
                return app.activationPolicy == .regular
            }
        }
    }

    /// Keeps the request; returns true if the dock is going to hold the answer.
    private func addPrompt(kind: AgentPrompt.Kind, session: AgentSession, payload: [String: Any],
                           reply: @escaping (Data?) -> Void, onGone: @escaping (@escaping () -> Void) -> Void) -> Bool {
        let toolName = payload["tool_name"] as? String ?? ""
        let input = payload["tool_input"] as? [String: Any] ?? [:]
        var prompt = AgentPrompt(sessionID: session.id, kind: kind, tool: Self.toolTitle(toolName),
                                 summary: Self.toolSummary(toolName, input) ?? "", full: Self.fullRequest(toolName, input))
        if kind == .question {
            prompt.questions = Self.questions(input)
            if prompt.questions.isEmpty { return false }
        }
        let suggestions = Self.sessionSuggestions(payload)
        prompt.hasSuggestions = !suggestions.isEmpty
        prompt.grants = Self.grants(suggestions)
        prompt.suggestsMode = suggestions.contains { $0["type"] as? String == "setMode" }
        // With the session's terminal in front, the user is already looking: the terminal asks right away.
        let terminalInFront = session.terminalPid != nil
            && NSWorkspace.shared.frontmostApplication?.processIdentifier == session.terminalPid
        let hold = answerInDock && !terminalInFront
        clearPrompts(for: session.id)
        if hold {
            prompt.deadline = Date().addingTimeInterval(TimeInterval(waitSeconds))
            replies[prompt.id] = reply
            payloads[prompt.id] = payload
            let id = prompt.id
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.release(id) }
            }
            timeouts[id] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + TimeInterval(waitSeconds), execute: work)
            onGone { [weak self] in MainActor.assumeIsolated { self?.dropped(id) } }
        }
        prompts.append(prompt)
        if !terminalInFront && !silent { (requestAlert ?? announce)(prompt, session) }
        return hold
    }

    /// The dock's time is up: the terminal asks. The request stays visible until the session moves on.
    private func release(_ id: UUID) {
        timeouts[id]?.cancel()
        timeouts[id] = nil
        replies.removeValue(forKey: id)?(nil)
        payloads[id] = nil
        if let index = prompts.firstIndex(where: { $0.id == id }) { prompts[index].deadline = nil }
        DockToast.shared.close(id: "agent-\(id)")
    }

    /// The hook gave up (session closed in the middle of the request).
    private func dropped(_ id: UUID) {
        timeouts[id]?.cancel()
        timeouts[id] = nil
        replies[id] = nil
        payloads[id] = nil
        if let prompt = prompts.first(where: { $0.id == id }),
           let index = sessions.firstIndex(where: { $0.id == prompt.sessionID }), sessions[index].state.needsYou {
            sessions[index].state = .interrupted
        }
        prompts.removeAll { $0.id == id }
        DockToast.shared.close(id: "agent-\(id)")
    }

    private func clearPrompts(for sessionID: String, where matches: (AgentPrompt) -> Bool = { _ in true }) {
        let cleared = prompts.filter { $0.sessionID == sessionID && matches($0) }
        for prompt in cleared {
            timeouts[prompt.id]?.cancel()
            timeouts[prompt.id] = nil
            replies.removeValue(forKey: prompt.id)?(nil)
            payloads[prompt.id] = nil
            DockToast.shared.close(id: "agent-\(prompt.id)")
        }
        let ids = Set(cleared.map(\.id))
        prompts.removeAll { ids.contains($0.id) }
    }

    private func finish(_ id: UUID, response: [String: Any]?) {
        guard let reply = replies.removeValue(forKey: id) else { return }
        timeouts[id]?.cancel()
        timeouts[id] = nil
        payloads[id] = nil
        reply(response.flatMap { try? JSONSerialization.data(withJSONObject: $0) })
        if let prompt = prompts.first(where: { $0.id == id }),
           let index = sessions.firstIndex(where: { $0.id == prompt.sessionID }) {
            sessions[index].state = .working
        }
        prompts.removeAll { $0.id == id }
        DockToast.shared.close(id: "agent-\(id)")
    }

    // MARK: Answers from the dock

    func canAnswer(_ prompt: AgentPrompt) -> Bool { replies[prompt.id] != nil }

    func approve(_ prompt: AgentPrompt, always: Bool = false) {
        var decision: [String: Any] = ["behavior": "allow"]
        if always, let payload = payloads[prompt.id] {
            decision["updatedPermissions"] = Self.sessionSuggestions(payload)
        }
        finish(prompt.id, response: ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]])
    }

    func deny(_ prompt: AgentPrompt) {
        finish(prompt.id, response: ["hookSpecificOutput": [
            "hookEventName": "PermissionRequest",
            "decision": ["behavior": "deny", "message": String(localized: "Denied in MeuDock.")],
        ]])
    }

    /// Answers the question with the chosen label (several, comma separated, for multiple choice ones).
    func answer(_ prompt: AgentPrompt, with answers: [String: String]) {
        guard var input = payloads[prompt.id]?["tool_input"] as? [String: Any] else { return }
        input["answers"] = answers
        finish(prompt.id, response: ["hookSpecificOutput": [
            "hookEventName": "PreToolUse",
            "permissionDecision": "allow",
            "updatedInput": input,
        ]])
    }

    /// Releases the request to the terminal now.
    func answerInTerminal(_ prompt: AgentPrompt) {
        release(prompt.id)
        focusTerminal(sessionID: prompt.sessionID)
    }

    func focusTerminal(sessionID: String) {
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        var app = session.terminalPid.flatMap { NSRunningApplication(processIdentifier: $0) }
        // Codex: the process doesn't go through MeuDock; opens the Codex app, if it is open.
        if app == nil, session.agent == "codex" {
            app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").first
        }
        guard let app else { return }
        WidgetPanelController.shared.close()
        app.activate()
    }

    func canFocus(_ session: AgentSession) -> Bool {
        if session.terminalPid != nil { return true }
        return session.agent == "codex" && !NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").isEmpty
    }

    func session(_ id: String) -> AgentSession? { sessions.first { $0.id == id } }

    func dismiss(_ sessionID: String) {
        if let session = sessions.first(where: { $0.id == sessionID }), session.agent == "codex" {
            dismissedCodex[sessionID] = session.updated
        }
        clearPrompts(for: sessionID)
        sessions.removeAll { $0.id == sessionID }
    }

    // MARK: Alerts

    private func announce(_ prompt: AgentPrompt, session: AgentSession) {
        guard alertOnRequest else { return }
        let title = prompt.kind == .approval ? String(localized: "\(session.project): needs approval") : String(localized: "\(session.project): has a question")
        let content = prompt.kind == .approval
            ? [prompt.tool, prompt.summary].filter { !$0.isEmpty }.joined(separator: " · ")
            : (prompt.questions.first?.text ?? prompt.summary)
        let message = privateMode ? String(localized: "Content hidden") : content
        var actions: [DockToastAction] = []
        if canAnswer(prompt) && prompt.kind == .approval {
            // Approve straight from the alert only what the alert shows in full; the rest is read in the panel.
            if !privateMode && message.count <= 90 && prompt.full == prompt.summary {
                actions.append(DockToastAction(title: String(localized: "Allow"), primary: true) { [weak self] in self?.approve(prompt) })
            } else {
                actions.append(DockToastAction(title: String(localized: "See request"), primary: true) { [weak self] in self?.openPanel() })
            }
            actions.append(DockToastAction(title: String(localized: "Deny")) { [weak self] in self?.deny(prompt) })
        } else if canAnswer(prompt) {
            actions.append(DockToastAction(title: String(localized: "Answer"), primary: true) { [weak self] in self?.openPanel() })
        } else {
            actions.append(DockToastAction(title: String(localized: "Go to terminal"), primary: true) { [weak self] in
                self?.focusTerminal(sessionID: prompt.sessionID)
            })
        }
        AlertSound.ping.play()
        DockToast.shared.show(id: "agent-\(prompt.id)", kind: .agents,
                              symbol: prompt.kind == .approval ? "hand.raised.fill" : "questionmark.bubble.fill",
                              tint: prompt.kind == .approval ? .orange : .blue,
                              title: title, message: Self.oneLine(message, limit: 90), actions: actions,
                              duration: canAnswer(prompt) ? nil : 12)
        DockNotifier.shared.post(id: "agent-\(prompt.id)", title: title, body: message)
    }

    private func announceFinish(_ session: AgentSession, turn: TimeInterval) {
        guard alertOnFinish else { return }
        // With the session's terminal in front, the user has already seen it.
        if let pid = session.terminalPid, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { return }
        if session.agent == "codex", NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.openai.codex" { return }
        let title = String(localized: "\(session.project): finished")
        let message = (privateMode ? nil : session.detail).map { Self.oneLine($0, limit: 90) } ?? String(localized: "After \(Self.duration(turn)).")
        DockToast.shared.show(id: "agent-done-\(session.id)", kind: .agents, symbol: "checkmark.circle.fill", tint: .teal,
                              title: title, message: message,
                              actions: canFocus(session) ? [DockToastAction(title: session.terminalPid == nil ? String(localized: "Open Codex") : String(localized: "Go to terminal"), primary: true) { [weak self] in
                                  self?.focusTerminal(sessionID: session.id)
                              }] : [],
                              duration: 10)
        AlertSound.glass.play()
        DockNotifier.shared.post(id: "agent-done-\(session.id)", title: title, body: message)
    }

    private func openPanel() {
        AppDelegate.shared?.openWidgetFromShortcut(.agents)
    }

    /// Sessions whose process ended without SessionEnd (terminal closed, crash).
    private func prune() {
        // The user may be approving the hooks in Codex right now.
        if agentStatus[.codex]?.trust == .missing { refreshStatus() }
        // Codex closed with a request showing: the log stops changing and no hook says anything.
        if followCodex {
            for session in sessions where session.agent == "codex" && prompts.contains(where: { $0.sessionID == session.id }) {
                if let pid = session.agentPid, !ProcessTree.isAlive(pid) { clearPrompts(for: session.id) }
            }
        }
        let gone = sessions.filter { session in
            if session.agent == "codex" && followCodex { return false }
            let idle = Date().timeIntervalSince(session.updated)
            // Outside Claude Code the process may be an app that stays open, and not all of them report the end.
            if session.agent != "claude", session.state != .working, !session.state.needsYou, idle > 30 * 60 { return true }
            if let pid = session.agentPid, !ProcessTree.isAlive(pid) { return true }
            if session.agent == "claude", session.agentPid != nil { return false }
            return idle > 2 * 3600
        }
        for session in gone { dismiss(session.id) }
    }

    // MARK: Text

    nonisolated static func agentName(_ agent: String) -> String {
        switch agent {
        case "claude": return "Claude Code"
        case "codex": return "Codex"
        case "cursor": return "Cursor"
        case "copilot": return "Copilot"
        case "gemini": return "Gemini"
        case "antigravity": return "Antigravity"
        default: return agent.capitalized
        }
    }

    nonisolated static func oneLine(_ text: String, limit: Int) -> String {
        let flat = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
    }

    nonisolated static func toolTitle(_ name: String) -> String {
        switch name {
        case "Bash": return String(localized: "Command")
        case "Edit", "MultiEdit": return String(localized: "Edit")
        case "Write": return String(localized: "agente.gravar", defaultValue: "Write")
        case "Read": return String(localized: "Read")
        case "Grep", "Glob": return String(localized: "Search")
        case "WebFetch": return String(localized: "Open page")
        case "WebSearch": return String(localized: "Search the web")
        case "Task", "Agent": return String(localized: "Subagent")
        case "AskUserQuestion": return String(localized: "Question")
        case "ExitPlanMode": return String(localized: "Plan ready")
        case "NotebookEdit": return String(localized: "Edit notebook")
        case "TodoWrite": return String(localized: "Tasks")
        case "LS": return String(localized: "List folder")
        case "Delete": return String(localized: "Delete")
        default:
            if name.hasPrefix("mcp__") {
                let parts = name.components(separatedBy: "__")
                return parts.count >= 3 ? "\(parts.dropFirst(2).joined(separator: "__")) (\(parts[1]))" : name
            }
            return name
        }
    }

    /// The command, if that is all there is; otherwise, everything the tool is going to receive.
    static func fullRequest(_ name: String, _ input: [String: Any]) -> String {
        if name == "Bash", let command = input["command"] as? String,
           Set(input.keys).isSubset(of: ["command", "description", "timeout"]) { return command }
        // Codex patch: the text itself already carries the files and the changes.
        if let patch = input["patch"] as? String, !patch.isEmpty { return patch }
        guard !input.isEmpty, let data = try? JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "" }
        let text = String(decoding: data, as: UTF8.self)
        // Sorted keys put `content` before `file_path`: the destination goes first, where it is seen.
        guard let path = (input["file_path"] ?? input["notebook_path"]) as? String, !path.isEmpty else { return text }
        return path + "\n\n" + text
    }

    /// Rules, folders and mode of the suggestions, as Claude Code writes them.
    nonisolated static func grants(_ suggestions: [[String: Any]]) -> String {
        suggestions.flatMap { item -> [String] in
            let rules = (item["rules"] as? [[String: Any]] ?? []).compactMap { rule -> String? in
                guard let tool = rule["toolName"] as? String else { return nil }
                return (rule["ruleContent"] as? String).map { "\(tool)(\($0))" } ?? tool
            }
            let folders = item["directories"] as? [String] ?? []
            let mode = (item["mode"] as? String).map { [$0] } ?? []
            return rules + folders + mode
        }.joined(separator: ", ")
    }

    /// The permissions Claude Code suggests, valid for the session only (it tends to suggest
    /// `localSettings`, which would write a permanent rule into the project).
    static func sessionSuggestions(_ payload: [String: Any]) -> [[String: Any]] {
        ((payload["permission_suggestions"] as? [[String: Any]]) ?? []).map { item in
            var item = item
            item["destination"] = "session"
            return item
        }
    }

    static func toolSummary(_ name: String, _ input: [String: Any]) -> String? {
        func string(_ key: String) -> String? { (input[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let text: String?
        switch name {
        case "Bash": text = string("command")
        case "Edit", "MultiEdit", "Write", "Read", "NotebookEdit", "LS", "Delete":
            text = (string("file_path") ?? string("notebook_path")).map { URL(fileURLWithPath: $0).lastPathComponent }
        case "Grep", "Glob": text = string("pattern")
        case "WebFetch": text = string("url").flatMap { URL(string: $0)?.host }
        case "WebSearch": text = string("query")
        case "Task", "Agent": text = string("description")
        case "AskUserQuestion": text = (input["questions"] as? [[String: Any]])?.first?["question"] as? String
        default: text = string("description") ?? string("command") ?? string("path") ?? string("query")
        }
        return text.map { oneLine($0, limit: 140) }
    }

    static func questions(_ input: [String: Any]) -> [AgentPrompt.Question] {
        ((input["questions"] as? [[String: Any]]) ?? []).compactMap { item in
            guard let text = item["question"] as? String else { return nil }
            let options = ((item["options"] as? [[String: Any]]) ?? []).compactMap { option -> (String, String)? in
                guard let label = option["label"] as? String else { return nil }
                return (label, option["description"] as? String ?? "")
            }
            guard !options.isEmpty else { return nil }
            return AgentPrompt.Question(text: text, header: item["header"] as? String ?? "",
                                        options: options.map { (label: $0.0, description: $0.1) },
                                        multiSelect: item["multiSelect"] as? Bool ?? false)
        }
    }

    static func errorText(_ code: String?) -> String {
        switch code {
        case "rate_limit": return String(localized: "Usage limit reached.")
        case "authentication_failed": return String(localized: "Sign-in failed.")
        case "billing_error": return String(localized: "Billing problem.")
        case "server_error": return String(localized: "Anthropic server error.")
        case "max_output_tokens": return String(localized: "The reply exceeded the maximum length.")
        default: return String(localized: "API error.")
        }
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        if total < 60 { return "\(total) s" }
        if total < 3600 { return "\(total / 60) min" }
        return "\(total / 3600) h \(total % 3600 / 60) min"
    }

    // MARK: Test

    /// Answers the first pending request: `allow`, `always`, `deny`, `answer` (first option) or `terminal`.
    func debugReply(_ how: String) {
        guard let prompt = prompts.first(where: canAnswer) ?? prompts.first else { NSLog("MeuDock: no pending request"); return }
        switch how {
        case "allow": approve(prompt)
        case "always": approve(prompt, always: true)
        case "deny": deny(prompt)
        case "terminal": answerInTerminal(prompt)
        case "answer":
            var answers: [String: String] = [:]
            for question in prompt.questions { answers[question.text] = question.options.first?.label ?? "" }
            answer(prompt, with: answers)
        default: break
        }
    }

    /// Sample sessions, an approval and a question holding the answer (test notification `agents-sample`).
    func debugSample(alerting: Bool = true) {
        silent = !alerting
        defer { silent = false }
        let sample = Self.sampleData()
        sessions = sample.sessions
        let log: (Data?) -> Void = { data in
            NSLog("MeuDock: test response: \(data.flatMap { String(data: $0, encoding: .utf8) } ?? "nothing")")
        }
        for request in sample.requests { handle(request, reply: log, onGone: { _ in }) }
    }

    /// The demo sessions, then the approval and the question that hold an answer.
    static func sampleData(bundle: Bundle = .main, now: Date = Date()) -> (sessions: [AgentSession], requests: [AgentHookRequest]) {
        var a = AgentSession(id: "sample-a", agent: "claude", cwd: NSHomeDirectory() + "/Developer/MeuDock")
        a.state = .working; a.prompt = String(localized: "Add a search field to the sidebar", bundle: bundle); a.tool = String(localized: "Command", bundle: bundle)
        a.detail = "./scripts/build-app.sh"; a.toolCount = 42; a.turnStarted = now.addingTimeInterval(-754)
        var b = AgentSession(id: "sample-b", agent: "claude", cwd: NSHomeDirectory() + "/Developer/site")
        b.state = .done; b.prompt = String(localized: "Fix the footer", bundle: bundle); b.detail = String(localized: "Done: the footer now sits flush at the bottom.", bundle: bundle)
        var c = AgentSession(id: "sample-c", agent: "claude", cwd: NSHomeDirectory() + "/Developer/api")
        c.state = .ready
        let approval = AgentHookRequest(agent: "claude", payload: [
            "session_id": "sample-c", "hook_event_name": "PermissionRequest", "cwd": c.cwd,
            "tool_name": "Bash", "tool_input": ["command": "rm -rf build && swift build -c release"],
            "permission_suggestions": [["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "swift build:*"]],
                                        "behavior": "allow", "destination": "session"]],
        ], ancestors: [], observe: false)
        let question = AgentHookRequest(agent: "claude", payload: [
            "session_id": "sample-b", "hook_event_name": "PreToolUse", "cwd": b.cwd, "tool_name": "AskUserQuestion",
            "tool_input": ["questions": [[
                "question": String(localized: "Which color for the main button?", bundle: bundle), "header": String(localized: "Color", bundle: bundle), "multiSelect": false,
                "options": [["label": String(localized: "Blue", bundle: bundle), "description": String(localized: "The system accent color", bundle: bundle)],
                            ["label": String(localized: "Green", bundle: bundle), "description": String(localized: "Matches the logo", bundle: bundle)]],
            ]]],
        ], ancestors: [], observe: false)
        return ([a, b, c], [approval, question])
    }
}

// MARK: Face

struct AgentsFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = AgentStore.shared

    var body: some View {
        WidgetCard(size: size) {
            let sessions = Array(store.faceSessions.prefix(vertical ? min(4, Int(2 * size / 20))
                                                             : min(3, FaceText.lines(size))))
            Group {
                if sessions.isEmpty {
                    VStack(spacing: size * 0.05) {
                        Image(systemName: "sparkles")
                            .font(.system(size: size * 0.28))
                            .foregroundStyle(.secondary)
                        FaceFit(!store.connectedNames.isEmpty ? String(localized: "No sessions") : String(localized: "Connect"))
                            .faceFont(size * 0.13, weight: .medium, design: .rounded)
                            .foregroundStyle(.secondary)
                    }
                } else if vertical {
                    VStack(spacing: size * 0.1) {
                        ForEach(sessions) { session in
                            VStack(spacing: size * 0.02) {
                                AgentDot(state: session.state, size: size * 0.13)
                                Text(session.project)
                                    .faceFont(size * 0.12, weight: .medium)
                                    .lineLimit(1)
                                    .padding(.horizontal, size * 0.06)
                            }
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: size * 0.05) {
                        ForEach(sessions) { session in row(session) }
                    }
                    .padding(.horizontal, size * 0.12)
                    // On a small icon the pending counter covers the state of the first row.
                    .padding(.trailing, FaceText.isCompact(size) && store.needsYouCount > 0 ? size * 0.18 : 0)
                }
            }
            .frame(width: vertical ? size : size * DockWidgetKind.agents.span, height: vertical ? size * 2 : size)
        }
        .overlay(alignment: .topTrailing) {
            if store.needsYouCount > 0 {
                Text("\(store.needsYouCount)")
                    .faceFont(size * 0.16, weight: .bold, design: .rounded)
                    .foregroundStyle(.white)
                    .padding(.horizontal, size * 0.06)
                    .frame(minWidth: size * 0.26, minHeight: size * 0.26)
                    .background(Capsule().fill(Color.orange))
                    .offset(x: size * 0.06, y: -size * 0.06)
            }
        }
    }

    /// The state is spelled out, abbreviated or shown only as the dot color, depending on the room left next
    /// to the name.
    private func row(_ session: AgentSession) -> some View {
        let full = session.state.needsYou ? (session.state == .waiting ? String(localized: "approve") : String(localized: "question"))
                                          : session.state.title.lowercased()
        return ViewThatFits(in: .horizontal) {
            row(session, state: full)
            row(session, state: session.state.shortTitle)
            row(session, state: nil)
        }
    }

    private func row(_ session: AgentSession, state: String?) -> some View {
        let name = max(size * 0.14, FaceText.minimum)
        return HStack(spacing: size * 0.07) {
            AgentDot(state: session.state, size: size * 0.12)
            Text(session.project)
                .faceFont(size * 0.14, weight: .semibold)
                .lineLimit(1)
                // The width the name needs for the state to sit beside it: about six letters.
                .frame(minWidth: 0, idealWidth: name * 3.6, maxWidth: .infinity, alignment: .leading)
            if let state {
                Text(state)
                    .faceFont(size * 0.12, weight: .medium)
                    .foregroundStyle(session.state.needsYou ? session.state.color : .secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }
}

/// State dot; pulses while the session is working or waiting for the user.
struct AgentDot: View {
    let state: AgentState
    let size: CGFloat

    var body: some View {
        Circle()
            .fill(state.color)
            .frame(width: size, height: size)
            .overlay {
                if state == .working || state.needsYou {
                    LoopingArt(art: .ring(lineWidth: size * 0.25, growth: 1.9), tint: state.color)
                }
            }
    }
}

// MARK: Panel

/// Turns private mode on and off, in the panel headers.
struct AgentsPrivacyButton: View {
    @ObservedObject private var store = AgentStore.shared

    var body: some View {
        Button { store.privateMode.toggle() } label: { Image(systemName: store.privateMode ? "eye.slash" : "eye") }
            .buttonStyle(.borderless)
            .foregroundStyle(store.privateMode ? Color.orange : .secondary)
            .help(store.privateMode ? String(localized: "Private mode on: show prompts and paths")
                  : String(localized: "Hide prompts and paths for screen sharing"))
    }
}

/// The Agents widget opens the simple panel, or the advanced one if that mode is on.
struct AgentsEntryPanel: View {
    @AppStorage("agentsAdvanced") private var advanced = false

    var body: some View {
        if advanced { AgentsAdvancedPanel() } else { AgentsPanel() }
    }
}

struct AgentsPanel: View {
    @ObservedObject private var store = AgentStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "sparkles").foregroundStyle(Color.dockAccent)
                Text("Agents").dockFont(.headline)
                Spacer()
                statusPill
                AgentsPrivacyButton()
            }
            if store.connectedNames.isEmpty {
                connectCard
            }
            ForEach(store.prompts) { prompt in
                AgentPromptCard(prompt: prompt, session: store.session(prompt.sessionID))
            }
            if store.sessions.isEmpty {
                if !store.connectedNames.isEmpty {
                    Text("No open sessions. Sessions show up here from their next event (opening, sending a prompt, using a tool).")
                        .dockFont(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                VStack(spacing: 6) {
                    ForEach(store.faceSessions) { session in AgentSessionRow(session: session) }
                }
            }
            Divider()
            HStack {
                Button("Settings…") {
                    WidgetPanelController.shared.close()
                    AppDelegate.shared?.showSettings(.agents)
                }
                Spacer()
                if store.answerInDock {
                    Text("Answers from the dock for \(AgentStore.duration(TimeInterval(store.waitSeconds)))")
                        .dockFont(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 380)
        .onAppear { store.refreshStatus() }
    }

    private var statusPill: some View {
        let names = store.connectedNames
        let text = names.isEmpty ? String(localized: "None connected") : names.count == 1 ? String(localized: "\(names[0]) connected") : String(localized: "\(names.count) connected")
        return Text(text)
            .dockFont(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill((names.isEmpty ? Color.secondary : Color.green).opacity(0.18)))
            .help(names.joined(separator: ", "))
    }

    private var connectCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(store.hookStatus == .invalidFile
                 ? "~/.claude/settings.json isn't valid JSON; MeuDock won't change it like that."
                 : "To see sessions, MeuDock adds hooks to ~/.claude/settings.json, next to the existing ones, and saves a copy of the file first.")
                .dockFont(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if let error = store.hookError {
                Label(error, systemImage: "exclamationmark.triangle").dockFont(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Connect to Claude Code") { store.connect() }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.hookStatus == .invalidFile)
                Button("Other agents…") {
                    WidgetPanelController.shared.close()
                    AppDelegate.shared?.showSettings(.agents)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

struct AgentSessionRow: View {
    let session: AgentSession
    /// Session tokens and cost over the last 30 days (advanced mode).
    var tokens: AIHistoryAmount?
    @ObservedObject private var store = AgentStore.shared

    var body: some View {
        Button { store.focusTerminal(sessionID: session.id) } label: {
            HStack(alignment: .top, spacing: 10) {
                AgentDot(state: session.state, size: 9).padding(.top, 5)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(session.project).dockFont(.callout.weight(.semibold)).lineLimit(1)
                        if session.agent != "claude" {
                            Text(AgentStore.agentName(session.agent))
                                .dockFont(.caption2.weight(.medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.primary.opacity(0.08)))
                        }
                        Text(session.state.title).dockFont(.caption).foregroundStyle(session.state.color)
                        Spacer()
                        if let started = session.turnStarted, session.state == .working || session.state.needsYou {
                            Text(started, style: .timer).dockFont(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    if !store.privateMode, let prompt = session.prompt {
                        Text(prompt).dockFont(.caption).lineLimit(1).foregroundStyle(.primary.opacity(0.85))
                    }
                    if let line = [session.tool, store.privateMode ? nil : session.detail].compactMap({ $0 }).joined(separator: " · ").nilIfEmpty {
                        Text(line).dockFont(.caption.monospaced()).lineLimit(1).foregroundStyle(.secondary)
                    }
                    if let tokens, tokens.tokens > 0 {
                        Text("\(AIFormat.tokens(tokens.tokens)) tokens · \(AIFormat.money(tokens.cost))")
                            .dockFont(.caption2).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(session.terminalPid != nil ? String(localized: "Go to this session's terminal") : store.privateMode ? "" : session.cwd)
        .contextMenu {
            Button(session.agent == "codex" && session.terminalPid == nil ? "Open Codex" : "Go to terminal") {
                store.focusTerminal(sessionID: session.id)
            }
            .disabled(!store.canFocus(session))
            Button("Show folder in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: session.cwd)]) }
            Divider()
            Button("Remove from list") { store.dismiss(session.id) }
        }
    }
}

struct AgentPromptCard: View {
    let prompt: AgentPrompt
    let session: AgentSession?
    @ObservedObject private var store = AgentStore.shared
    @State private var picks: [UUID: Set<String>] = [:]
    /// In private mode, "Show this request" opens only this card.
    @State private var revealed = false
    /// The end of the request has been on screen: only then can it be allowed.
    @State private var seenEnd = false

    private var hidden: Bool { store.privateMode && !revealed }

    var body: some View {
        let tint: Color = prompt.kind == .approval ? .orange : .blue
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: prompt.kind == .approval ? "hand.raised.fill" : "questionmark.bubble.fill").foregroundStyle(tint)
                Text(session?.project ?? String(localized: "Session")).dockFont(.callout.weight(.semibold))
                Text(prompt.kind == .approval ? "needs approval" : "question").dockFont(.caption).foregroundStyle(.secondary)
                Spacer()
                if let deadline = prompt.deadline {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let left = max(0, Int(deadline.timeIntervalSince(context.date)))
                        Text("terminal in \(left) s").dockFont(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            if hidden {
                HStack {
                    Label("Content hidden", systemImage: "eye.slash").dockFont(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Show this request") { revealed = true }.controlSize(.small)
                }
            }
            if prompt.kind == .approval {
                Text(prompt.tool).dockFont(.caption.weight(.medium))
                if !hidden, !prompt.full.isEmpty {
                    ViewThatFits(in: .vertical) {
                        requestText.onAppear { seenEnd = true }
                        ScrollView {
                            requestText.onGeometryChange(for: Bool.self) { proxy in
                                proxy.bounds(of: .scrollView).map { $0.maxY >= proxy.size.height - 2 } ?? false
                            } action: { atEnd in
                                if atEnd { seenEnd = true }
                            }
                        }
                    }
                        .frame(maxHeight: 160)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                }
                let unread = hidden || (!prompt.full.isEmpty && !seenEnd)
                if store.canAnswer(prompt) {
                    if unread, !hidden {
                        Label("Scroll to the end of the request to allow it.", systemImage: "arrow.down")
                            .dockFont(.caption).foregroundStyle(.orange)
                    }
                    if prompt.hasSuggestions, !prompt.grants.isEmpty, !hidden {
                        Text("Always allows: \(prompt.grants)")
                            .dockFont(.caption2).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Button("Allow") { store.approve(prompt) }.buttonStyle(.borderedProminent).disabled(unread)
                        if prompt.hasSuggestions {
                            Button(prompt.suggestsMode ? "Accept edits for this session" : "Always for this session") { store.approve(prompt, always: true) }
                                .disabled(unread)
                        }
                        Button("Deny") { store.deny(prompt) }
                        Spacer()
                        terminalButton
                    }
                    .controlSize(.small)
                } else {
                    answerInTerminalNote
                }
            } else {
                if !hidden {
                    if prompt.questions.isEmpty, !prompt.summary.isEmpty { Text(prompt.summary).dockFont(.callout) }
                    ForEach(prompt.questions) { question in questionView(question) }
                }
                if store.canAnswer(prompt) {
                    HStack {
                        Button("Answer") { store.answer(prompt, with: answers) }
                            .buttonStyle(.borderedProminent)
                            .disabled(hidden || prompt.questions.contains { (picks[$0.id] ?? []).isEmpty })
                        Spacer()
                        terminalButton
                    }
                    .controlSize(.small)
                } else {
                    answerInTerminalNote
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint.opacity(0.35), lineWidth: 0.5))
        .onChange(of: store.privateMode) { _, _ in revealed = false }
    }

    private var requestText: some View {
        Text(prompt.full)
            .dockFont(.caption.monospaced())
            .fixedSize(horizontal: false, vertical: true)
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var answers: [String: String] {
        var result: [String: String] = [:]
        for question in prompt.questions {
            let chosen = question.options.map(\.label).filter { (picks[question.id] ?? []).contains($0) }
            result[question.text] = chosen.joined(separator: ", ")
        }
        return result
    }

    private func questionView(_ question: AgentPrompt.Question) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(question.text).dockFont(.callout).fixedSize(horizontal: false, vertical: true)
            ForEach(question.options, id: \.label) { option in
                let selected = (picks[question.id] ?? []).contains(option.label)
                Button {
                    var set = picks[question.id] ?? []
                    if question.multiSelect {
                        if selected { set.remove(option.label) } else { set.insert(option.label) }
                    } else {
                        set = [option.label]
                    }
                    picks[question.id] = set
                } label: {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: question.multiSelect
                              ? (selected ? "checkmark.square.fill" : "square")
                              : (selected ? "largecircle.fill.circle" : "circle"))
                            .foregroundStyle(selected ? Color.dockAccent : .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(option.label).dockFont(.callout.weight(.medium))
                            if !option.description.isEmpty {
                                Text(option.description).dockFont(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!store.canAnswer(prompt))
            }
        }
    }

    private var terminalButton: some View {
        Button("In the terminal") { store.answerInTerminal(prompt) }
            .help("Let the terminal ask now")
    }

    private var answerInTerminalNote: some View {
        HStack {
            Text("Answer in the terminal.").dockFont(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Go to terminal") { store.focusTerminal(sessionID: prompt.sessionID) }
                .controlSize(.small)
                .disabled(session?.terminalPid == nil)
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: Settings

struct AgentsSettingsSection: View {
    @ObservedObject private var store = AgentStore.shared
    @ObservedObject private var resets = CodexResetStore.shared
    @AppStorage("agentsAdvanced") private var advanced = false

    var body: some View {
        Section("Agents") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Claude Code")
                    Text(statusText).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if store.hookStatus == .installed {
                    Button("Disconnect") { store.disconnect() }
                } else {
                    Button("Connect") { store.connect() }.disabled(store.hookStatus == .invalidFile)
                }
            }
            if let error = store.hookError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            ForEach(HookAgent.allCases) { agent in AgentHookRow(agent: agent) }
            Toggle("Advanced mode: a panel with overview, sessions, usage and limits", isOn: $advanced)
            Toggle("Private mode: hide prompts, commands, paths and messages for screen sharing", isOn: $store.privateMode)
            Toggle("Allow using a Codex reset credit (advanced mode, Limits tab)", isOn: $resets.allowed)
            Text("Each reset uses one credit from your account, can't be undone and always asks first. When off, MeuDock neither checks nor uses credits.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Answer approvals and questions from the dock", isOn: $store.answerInDock)
            Picker("Before the terminal asks, wait", selection: $store.waitSeconds) {
                ForEach(AgentStore.waitOptions, id: \.self) { Text(AgentStore.duration(TimeInterval($0))).tag($0) }
            }
            .disabled(!store.answerInDock)
            Toggle("Alert when a session needs approval or asks something", isOn: $store.alertOnRequest)
            Toggle("Alert when a session finishes (turns of 20 s or more)", isOn: $store.alertOnFinish)
            Toggle("Follow Codex (reads ~/.codex/sessions, changes nothing)", isOn: $store.followCodex)
            Text("Connecting adds hooks to the agent's file, next to the existing ones, with a copy before every change; disconnecting removes only MeuDock's. Sessions already open may need to be reopened. Events stay on this Mac (127.0.0.1). Only Claude Code and Codex can be answered from the dock; with the session's terminal in front, or with MeuDock closed, the terminal asks as usual.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Show the file copies") {
                let directory = AgentHookPaths.supportDirectory
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                NSWorkspace.shared.open(directory)
            }
        }
        .onAppear { store.refreshStatus() }
    }

    private var statusText: String {
        switch store.hookStatus {
        case .installed: return String(localized: "Connected. Approvals and questions from the dock.")
        case .outdated: return String(localized: "Hooks from another MeuDock build")
        case .invalidFile: return String(localized: "~/.claude/settings.json isn't valid JSON")
        case .notInstalled: return String(localized: "Disconnected")
        }
    }
}

private struct AgentHookRow: View {
    let agent: HookAgent
    @ObservedObject private var store = AgentStore.shared

    var body: some View {
        let status = store.agentStatus[agent] ?? HookAgent.Status()
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.name)
                Text(text(status)).font(.caption).foregroundStyle(needsTrust(status) ? Color.orange : .secondary)
                if let error = store.agentErrors[agent] { Text(error).font(.caption).foregroundStyle(.red) }
            }
            Spacer()
            if status.install == .installed {
                Button("Disconnect") { store.disconnect(agent) }
            } else {
                Button("Connect") { store.connect(agent) }
                    .disabled(!status.available || status.install == .invalidFile)
            }
        }
        .help(agent.displayPath)
    }

    private func needsTrust(_ status: HookAgent.Status) -> Bool {
        status.install == .installed && status.trust != nil && status.trust != .trusted
    }

    private func text(_ status: HookAgent.Status) -> String {
        switch status.install {
        case .installed:
            switch status.trust {
            case .missing: return String(localized: "Not trusted yet: open Codex, type /hooks and approve MeuDock's.")
            case .disabled: return String(localized: "Connected, but turned off in Codex's /hooks.")
            default: return String(localized: "Connected. \(agent.note)")
            }
        case .outdated: return String(localized: "Hooks from another MeuDock build")
        case .invalidFile: return String(localized: "\(agent.displayPath) isn't a simple JSON file; MeuDock won't touch it.")
        case .notInstalled: return status.available ? agent.note : String(localized: "Not found on this Mac")
        }
    }
}
