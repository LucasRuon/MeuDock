import Testing
@testable import MeuDock

@MainActor @Suite struct ApprovalTextTests {
    @Test func theDestinationComesBeforeTheContent() {
        let full = AgentStore.fullRequest("Write", ["content": "long text", "file_path": "/tmp/a"])
        #expect(full.hasPrefix("/tmp/a\n\n{"))
    }

    @Test func alwaysSaysWhatItAllows() {
        let grants = AgentStore.grants([
            ["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "swift build:*"], ["toolName": "Read"]]],
            ["type": "addDirectories", "directories": ["/tmp/a"]],
            ["type": "setMode", "mode": "acceptEdits"],
        ])
        #expect(grants == "Bash(swift build:*), Read, /tmp/a, acceptEdits")
    }
}
