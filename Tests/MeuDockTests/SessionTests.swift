import Foundation
import Testing
@testable import MeuDock

private let session = "11111111-2222-3333-4444-555555555555"

private func stamp(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

private func claudeLine(_ id: String, at date: Date, output: Int) -> String {
    #"{"type":"assistant","timestamp":"\#(stamp(date))","requestId":"r-\#(id)","message":{"id":"\#(id)","model":"test-model","usage":{"input_tokens":100,"cache_read_input_tokens":10,"output_tokens":\#(output)}}}"#
}

private func codexLine(at date: Date, total: Int, output: Int, last: Int) -> String {
    #"{"timestamp":"\#(stamp(date))","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(total),"input_tokens":\#(total - output),"output_tokens":\#(output)},"last_token_usage":{"input_tokens":\#(last - 10),"cached_input_tokens":5,"output_tokens":10,"total_tokens":\#(last)}}}}"#
}

@Suite struct SessionTests {
    @Test func codexRollout() {
        var parser = CodexRolloutParser(id: "codex-1")
        for line in [
            #"{"timestamp":"2027-01-15T08:00:00Z","type":"session_meta","payload":{"cwd":"/tmp/project"}}"#,
            #"{"timestamp":"2027-01-15T08:00:01Z","type":"event_msg","payload":{"type":"task_started"}}"#,
            ##"{"timestamp":"2027-01-15T08:00:02Z","type":"event_msg","payload":{"type":"user_message","message":"# Run the tests\ndetails"}}"##,
            #"{"timestamp":"2027-01-15T08:00:03Z","type":"event_msg","payload":{"type":"exec_command_begin","command":["/bin/zsh","-lc","swift test"]}}"#,
        ] { parser.feed(line: line[...]) }
        #expect(parser.session.state == .working)
        #expect(parser.session.cwd == "/tmp/project")
        #expect(parser.session.prompt == "Run the tests")
        #expect(parser.session.detail == "swift test")
        #expect(parser.session.toolCount == 1)

        parser.feed(line: #"{"timestamp":"2027-01-15T08:00:31Z","type":"event_msg","payload":{"type":"task_complete","last_agent_message":"done"}}"#[...])
        #expect(parser.session.state == .done)
        #expect(parser.session.detail == "done")
        #expect(parser.session.finishedTurn == 30)

        parser.feed(line: "junk that is not JSON"[...])
        #expect(parser.session.state == .done)
    }

    @Test func eventsFromOtherAgents() throws {
        let cursor = try #require(AgentHookEvents.normalize(agent: "cursor", object(
            #"{"hook_event_name":"preToolUse","conversation_id":"c1","workspace_roots":["/tmp/p"],"tool_name":"Shell","tool_input":{"command":"ls"}}"#)))
        #expect(cursor["hook_event_name"] as? String == "PreToolUse")
        #expect(cursor["session_id"] as? String == "cursor-c1")
        #expect(cursor["cwd"] as? String == "/tmp/p")
        #expect(cursor["tool_name"] as? String == "Bash")

        let gemini = try #require(AgentHookEvents.normalize(agent: "gemini", object(
            #"{"hook_event_name":"AfterAgent","session_id":"g1","prompt_response":"ready"}"#)))
        #expect(gemini["hook_event_name"] as? String == "Stop")
        #expect(gemini["last_assistant_message"] as? String == "ready")

        // Cursor also runs Claude's hooks: the session is Cursor's.
        #expect(AgentHookEvents.normalize(agent: "claude", ["cursor_version": "1"]) == nil)
        // Without a session id there is nothing to track.
        #expect(AgentHookEvents.normalize(agent: "gemini", ["hook_event_name": "SessionStart"]) == nil)

        let patch = AgentHookEvents.tool("apply_patch", ["input": "*** Update File: a.swift\n*** Add File: b.swift"])
        #expect(patch.0 == "Edit")
        #expect(patch.1["file_path"] as? String == "a.swift (and 1 more)")
    }

    @Test func historyCountsEachResponseOnce() throws {
        let home = TestFolder()
        let now = Date()
        // The same response in two lines: the one with the larger output counts.
        home.write([claudeLine("m1", at: now, output: 1), claudeLine("m1", at: now, output: 50),
                    claudeLine("stale", at: now.addingTimeInterval(-40 * 86400), output: 999)],
                   to: ".claude/projects/p/\(session).jsonl")
        // Codex repeats the event with the same running total.
        let codex = codexLine(at: now, total: 200, output: 20, last: 50)
        home.write([codex, codex], to: ".codex/sessions/2027/01/15/rollout-x-\(session).jsonl")

        let first = AIHistoryScanner.scan(now: now, home: home.url) { _ in }
        let today = try #require(first.days.last)
        #expect(first.days.count == 30)
        #expect(today.amounts[.claude]?.tokens == 160)
        #expect(today.amounts[.codex]?.tokens == 50)
        #expect(first.sessions[session]?.tokens == 160)
        #expect(first.sessions["codex-" + session]?.tokens == 50)
        #expect(FileManager.default.fileExists(atPath: home.url.appendingPathComponent("ai-history.plist").path))
        // Again, through the cache, gives the same.
        let second = AIHistoryScanner.scan(now: now, home: home.url) { _ in }
        #expect(second.days == first.days)
    }

    @Test func todaysTokensOnlyAddWhatCameIn() {
        let home = TestFolder()
        let now = Date()
        let yesterday = Calendar.current.startOfDay(for: now).addingTimeInterval(-3600)
        let claude = home.write([claudeLine("m1", at: now, output: 50), claudeLine("m1", at: now, output: 50)],
                                to: ".claude/projects/p/s.jsonl")
        home.write([codexLine(at: yesterday, total: 1000, output: 100, last: 50),
                    codexLine(at: now, total: 1500, output: 160, last: 50)],
                   to: ".codex/sessions/2027/01/15/rollout.jsonl")
        let tokens = AILocalTokens(home: home.url)
        tokens.update()
        #expect(tokens.claude == AITokenCount(total: 160, output: 50, messages: 1))
        #expect(tokens.codex == AITokenCount(total: 500, output: 60, messages: 1))

        let handle = try! FileHandle(forWritingTo: claude)
        handle.seekToEndOfFile()
        handle.write(Data((claudeLine("m2", at: now, output: 5) + "\n").utf8))
        try! handle.close()
        tokens.update()
        #expect(tokens.claude == AITokenCount(total: 275, output: 55, messages: 2))
    }
}
