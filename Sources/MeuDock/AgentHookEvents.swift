import Foundation

// Translates the hook events of Codex, Cursor, Copilot, Gemini and Antigravity into the
// Claude Code format, the only one `AgentStore` understands. Stateless: one event goes in, one
// event comes out (or nil, when it is of no interest).

enum AgentHookEvents {
    /// MeuDock's own events, for what Claude Code doesn't have.
    static let message = "MeuDockMessage"
    static let activity = "MeuDockActivity"
    /// Free error text in `StopFailure` (Claude Code sends only a code).
    static let errorDetail = "meudock_error"

    static func normalize(agent: String, _ payload: [String: Any]) -> [String: Any]? {
        var event: [String: Any]?
        switch agent {
        case "claude":
            // Cursor also runs the hooks in ~/.claude/settings.json: the session is its own, not Claude's.
            return payload["cursor_version"] == nil ? payload : nil
        case "codex": event = codex(payload)
        case "cursor": event = cursor(payload)
        case "copilot": event = copilot(payload)
        case "gemini": event = gemini(payload)
        case "antigravity": event = antigravity(payload)
        default: return nil
        }
        guard var event, let id = event["session_id"] as? String, !id.isEmpty else { return nil }
        event["session_id"] = "\(agent)-\(id)"
        if let name = event["tool_name"] as? String {
            let (tool, input) = Self.tool(name, event["tool_input"])
            event["tool_name"] = tool
            event["tool_input"] = input
        }
        return event
    }

    private static func make(_ name: String, session: Any?, cwd: Any?, _ extra: [String: Any?] = [:]) -> [String: Any] {
        var event: [String: Any] = ["hook_event_name": name]
        event["session_id"] = session as? String
        event["cwd"] = cwd as? String
        for (key, value) in extra { if let value { event[key] = value } }
        return event
    }

    // MARK: Agents

    private static func codex(_ p: [String: Any]) -> [String: Any]? {
        let name = p["hook_event_name"] as? String ?? ""
        // Subagents use the main session's session_id: only the tools and the requests matter.
        if p["agent_id"] is String, !["PermissionRequest", "PreToolUse", "PostToolUse"].contains(name) { return nil }
        var event = p
        if let prompt = p["prompt"] as? String { event["prompt"] = CodexRolloutParser.promptLine(prompt) }
        return event
    }

    private static func cursor(_ p: [String: Any]) -> [String: Any]? {
        let session = p["conversation_id"] ?? p["session_id"]
        let roots = p["workspace_roots"] as? [String]
        func event(_ name: String, _ extra: [String: Any?] = [:]) -> [String: Any] {
            // The event's cwd is the tool's; the project is the open folder.
            make(name, session: session, cwd: roots?.first ?? p["cwd"], extra)
        }
        let tool: [String: Any?] = ["tool_name": p["tool_name"], "tool_input": p["tool_input"]]
        switch p["hook_event_name"] as? String {
        case "sessionStart": return event("SessionStart")
        case "sessionEnd": return event("SessionEnd")
        case "beforeSubmitPrompt": return event("UserPromptSubmit", ["prompt": p["prompt"]])
        case "preToolUse": return event("PreToolUse", tool)
        case "postToolUse": return event("PostToolUse", tool)
        case "postToolUseFailure": return event("PostToolUseFailure", tool)
        case "afterAgentResponse": return event(message, ["text": p["text"]])
        case "stop":
            switch p["status"] as? String {
            case "aborted": return event("Interrupt")
            case "error": return event("StopFailure", [errorDetail: String(localized: "Cursor stopped with an error.")])
            default: return event("Stop")
            }
        default: return nil
        }
    }

    private static func copilot(_ p: [String: Any]) -> [String: Any]? {
        var p = p
        if p["session_id"] == nil { p["session_id"] = p["sessionId"] }
        switch (p["hook_event_name"] as? String ?? "").lowercased() {
        case "erroroccurred":
            if p["recoverable"] as? Bool == true { return nil }
            let text = (p["error"] as? [String: Any])?["message"] as? String ?? p["error"] as? String
            return make("StopFailure", session: p["session_id"], cwd: p["cwd"], [errorDetail: text ?? String(localized: "Copilot stopped with an error.")])
        case "notification":
            p["hook_event_name"] = "Notification"
            return p
        case "":
            return nil
        default:
            return p
        }
    }

    private static func gemini(_ p: [String: Any]) -> [String: Any]? {
        func event(_ name: String, _ extra: [String: Any?] = [:]) -> [String: Any] {
            make(name, session: p["session_id"], cwd: p["cwd"], extra)
        }
        let tool: [String: Any?] = ["tool_name": p["tool_name"], "tool_input": p["tool_input"]]
        switch p["hook_event_name"] as? String {
        case "SessionStart": return event("SessionStart")
        // /clear ends one session and starts another with a new id.
        case "SessionEnd": return event("SessionEnd")
        case "BeforeAgent": return event("UserPromptSubmit", ["prompt": p["prompt"]])
        case "AfterAgent": return event("Stop", ["last_assistant_message": p["prompt_response"]])
        case "BeforeTool": return event("PreToolUse", tool)
        case "AfterTool": return event("PostToolUse", tool)
        case "Notification":
            guard p["notification_type"] as? String == "ToolPermission" else { return nil }
            let details = p["details"] as? [String: Any] ?? [:]
            var extra: [String: Any?] = ["notification_type": "permission_prompt", "message": p["message"]]
            switch details["type"] as? String {
            case "exec":
                extra["tool_name"] = "run_shell_command"
                extra["tool_input"] = ["command": details["command"] as? String ?? ""]
            case "edit":
                extra["tool_name"] = "replace"
                extra["tool_input"] = ["file_path": (details["filePath"] ?? details["fileName"]) as? String ?? ""]
            case "mcp":
                extra["tool_name"] = "mcp__\(details["serverName"] as? String ?? "")__\(details["toolName"] as? String ?? "")"
            case "ask_user":
                extra["notification_type"] = "elicitation_dialog"
                extra["message"] = details["title"]
            default: break
            }
            return event("Notification", extra)
        default: return nil
        }
    }

    private static func antigravity(_ p: [String: Any]) -> [String: Any]? {
        let id = p["conversationId"] as? String
        // Subagent: the main conversation already counts what it does.
        if let root = p["rootConversationId"] as? String, !root.isEmpty, root != id { return nil }
        let folder = (p["workspacePaths"] as? [String])?.first ?? p["cwd"] as? String
        func event(_ name: String, _ extra: [String: Any?] = [:]) -> [String: Any] { make(name, session: id, cwd: folder, extra) }
        switch p["hookEventName"] as? String {
        case "SessionStart": return event("SessionStart")
        case "PreInvocation":
            // Fires before each model call; only the first (0, omitted in the JSON) is a new prompt.
            let number = (p["invocationNum"] as? NSNumber)?.intValue ?? Int(p["invocationNum"] as? String ?? "") ?? 0
            return number == 0 ? event("UserPromptSubmit", ["prompt": p["lastUserInput"]]) : event(activity)
        case "PostToolUse":
            let call = p["toolCall"] as? [String: Any]
            return event(activity, ["tool_name": call?["name"], "tool_input": call?["args"]])
        case "Stop":
            switch p["terminationReason"] as? String {
            case "USER_CANCELED": return event("Interrupt")
            case "ERROR":
                let text = p["error"] as? String ?? ""
                return event("StopFailure", [errorDetail: text.isEmpty ? String(localized: "Antigravity stopped with an error.") : text])
            default: return event("Stop")
            }
        default: return nil
        }
    }

    // MARK: Tools

    private static let toolNames: [String: String] = [
        // Cursor
        "Shell": "Bash", "Fetch": "WebFetch",
        // Gemini
        "run_shell_command": "Bash", "replace": "Edit", "write_file": "Write", "read_file": "Read", "read_many_files": "Read",
        "glob": "Glob", "grep_search": "Grep", "search_file_content": "Grep", "google_web_search": "WebSearch",
        "web_fetch": "WebFetch", "ask_user": "AskUserQuestion", "write_todos": "TodoWrite", "exit_plan_mode": "ExitPlanMode",
        "list_directory": "LS",
        // Antigravity
        "run_command": "Bash", "view_file": "Read", "edit_file": "Edit", "write_to_file": "Write",
        "replace_file_content": "Edit", "multi_replace_file_content": "Edit", "search_web": "WebSearch",
        "read_url_content": "WebFetch", "list_dir": "LS", "ask_question": "AskUserQuestion",
        // Copilot
        "bash": "Bash", "view": "Read", "edit": "Edit", "create": "Write", "task": "Agent",
    ]

    /// Tool name and arguments as Claude Code would give them.
    static func tool(_ name: String, _ rawInput: Any?) -> (String, [String: Any]) {
        var input = rawInput as? [String: Any] ?? [:]
        // Some agents send the arguments as JSON text.
        if let text = rawInput as? String, let data = text.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { input = object }
        func first(_ keys: String...) -> String? {
            keys.lazy.compactMap { input[$0] as? String }.first { !$0.isEmpty }
        }
        if name == "apply_patch" {
            // *** Update File: path
            let patch = first("command", "input", "patch") ?? ""
            let files = patch.split(whereSeparator: \.isNewline)
                .filter { $0.hasPrefix("*** ") }
                .compactMap { line in line.range(of: " File: ").map { String(line[$0.upperBound...]) } }
            // Whoever approves needs to know the patch touches more than one file.
            let more = files.count > 1 ? String(localized: " (and \(files.count - 1) more)") : ""
            return ("Edit", ["file_path": (files.first ?? "") + more, "patch": patch])
        }
        if let command = first("command", "CommandLine", "cmd") { input["command"] = command }
        if let path = first("file_path", "path", "AbsolutePath", "TargetFile", "dir_path", "DirectoryPath") { input["file_path"] = path }
        if let query = first("query", "Query") { input["query"] = query }
        if let pattern = first("pattern", "Pattern", "query", "Query") { input["pattern"] = pattern }
        if let url = first("url", "Url") { input["url"] = url }
        if name.hasPrefix("MCP:") { return ("\(name.dropFirst(4)) (MCP)", input) }
        return (toolNames[name] ?? name, input)
    }
}
