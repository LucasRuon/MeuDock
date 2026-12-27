import Foundation
import Testing
@testable import MeuDock

/// Parsing of the providers' responses, with made-up responses (nothing goes to the network).
@Suite struct AIProviderTests {
    @Test func dates() {
        let expected = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(AIUsageAPI.date(1_800_000_000) == expected)
        #expect(AIUsageAPI.date(1_800_000_000_000.0) == expected)
        #expect(AIUsageAPI.date("2027-01-15T08:00:00Z") == expected)
        #expect(AIUsageAPI.date("2027-01-15T08:00:00.000Z") == expected)
        #expect(AIUsageAPI.date("") == nil)
        #expect(AIUsageAPI.date(nil) == nil)
    }

    @Test func claudeCredential() throws {
        let data = Data(#"{"claudeAiOauth":{"accessToken":"fake","subscriptionType":"max","rateLimitTier":"default_20x","expiresAt":1800000000000}}"#.utf8)
        let credentials = try #require(AIUsageAPI.claudeCredentials(from: data))
        #expect(credentials.token == "fake")
        #expect(credentials.plan?.hasSuffix("20x") == true)
        #expect(credentials.expires == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(AIUsageAPI.claudeCredentials(from: Data(#"{"claudeAiOauth":{"accessToken":""}}"#.utf8)) == nil)
    }

    @Test func claude() throws {
        let usage = try AIUsageAPI.claudeUsage(object("""
        {"five_hour":{"utilization":42,"resets_at":"2027-01-15T08:00:00Z"},"seven_day":{"utilization":7.5},
         "seven_day_opus":null,"extra_usage":{"is_enabled":true,"monthly_limit":5000,"used_credits":1250}}
        """), plan: "Max")
        #expect(usage.windows.map(\.id) == ["five_hour", "seven_day", "extra_usage"])
        #expect(usage.windows.map(\.used) == [42, 7.5, 25])
        #expect(usage.windows[0].resetsAt == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(usage.plan == "Max")
        #expect(throws: AIUsageError.self) { try AIUsageAPI.claudeUsage(object("{}"), plan: nil) }
    }

    @Test func codex() throws {
        let usage = try AIUsageAPI.codexUsage(object("""
        {"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":30,"limit_window_seconds":18000},
         "secondary_window":{"used_percent":"80","limit_window_seconds":604800}},
         "credits":{"has_credits":true,"balance":"12.5"}}
        """))
        #expect(usage.windows.map(\.id) == ["primary_window", "secondary_window", "credits"])
        #expect(usage.windows.map(\.label).prefix(2) == ["5 h session", "Week"])
        #expect(usage.windows[1].used == 80)
    }

    @Test func codexLocalSnapshotZeroesAWindowThatAlreadyReset() throws {
        let home = TestFolder()
        home.write([#"{"timestamp":"2026-01-01T10:00:00Z","payload":{"rate_limits":{"plan_type":"plus","primary":{"used_percent":90,"window_minutes":300,"resets_at":1000},"secondary":{"used_percent":15,"window_minutes":10080}}}}"#],
                   to: ".codex/sessions/2026/01/01/rollout-test.jsonl")
        let usage = try #require(AIUsageAPI.codexLocalSnapshot(home: home.url))
        #expect(usage.windows.map(\.used) == [0, 15])
        #expect(usage.windows[0].resetsAt == nil)
    }

    @Test func cursorToken() throws {
        let body = Data(#"{"sub":"auth0|user_1","exp":4000000000}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let claims = try AIUsageAPI.cursorClaims("\"a.\(body).c\"")
        #expect(claims.user == "user_1")
        #expect(claims.token == "a.\(body).c")
        #expect(throws: AIUsageError.self) { try AIUsageAPI.cursorClaims("no-dots") }
    }

    @Test func cursor() throws {
        let usage = try AIUsageAPI.cursorUsage(object("""
        {"membershipType":"pro","individualUsage":{"plan":{"used":500,"limit":2000},"onDemand":{"enabled":true,"limit":1000,"used":100}}}
        """))
        #expect(usage.windows.map(\.id) == ["plan", "onDemand"])
        #expect(usage.windows.map(\.used) == [25, 10])
    }

    @Test func copilot() throws {
        let paid = try AIUsageAPI.copilotUsage(object("""
        {"copilot_plan":"individual","quota_snapshots":{"premium_interactions":{"entitlement":300,"remaining":225,"percent_remaining":75},
         "chat":{"unlimited":true}}}
        """))
        #expect(paid.windows.map(\.used) == [25])
        let free = try AIUsageAPI.copilotUsage(object(#"{"monthly_quotas":{"chat":50},"limited_user_quotas":{"chat":10}}"#))
        #expect(free.windows.map(\.used) == [80])
        let unlimited = try AIUsageAPI.copilotUsage(object(#"{"quota_snapshots":{"chat":{"unlimited":true}}}"#))
        #expect(unlimited.windows.isEmpty && unlimited.note != nil)
    }

    @Test func grok() throws {
        let usage = try AIUsageAPI.grokUsage(object("""
        {"config":{"creditUsagePercent":130,"currentPeriod":{"start":"2027-01-01T00:00:00Z","end":"2027-01-08T00:00:00Z"}}}
        """))
        #expect(usage.windows.map(\.used) == [100])
        #expect(usage.windows[0].label == "Week")
        let silent = try AIUsageAPI.grokUsage(object(#"{"config":{}}"#))
        #expect(silent.windows.isEmpty && silent.note != nil)
    }

    @Test func cline() throws {
        let usage = try AIUsageAPI.clineUsage(object("""
        {"success":true,"data":{"limits":[{"type":"weekly","percentUsed":20},{"type":"five_hour","percentUsed":5}]}}
        """))
        #expect(usage.windows.map(\.id) == ["five_hour", "weekly"])
        #expect(throws: AIUsageError.self) { try AIUsageAPI.clineUsage(object(#"{"success":false}"#)) }
    }

    @Test func zai() throws {
        let usage = try AIUsageAPI.zaiUsage(object("""
        {"success":true,"data":{"level":"pro","limits":[{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":40},
         {"type":"TIME_LIMIT","usage":1000,"currentValue":100,"remaining":900},{"type":"OTHER","percentage":1}]}}
        """))
        #expect(usage.windows.map(\.used) == [40, 10])
        #expect(usage.windows[0].label == "5 h session")
        #expect(usage.windows[1].detail?.hasPrefix("100 of ") == true)
        #expect(throws: AIUsageError.self) { try AIUsageAPI.zaiUsage(object(#"{"code":401}"#)) }
    }

    @Test func openCode() throws {
        let usage = try AIUsageAPI.openCodeUsage(object(#"{"usage":{"weekly":{"usagePercent":33},"rolling":{"percent":12}}}"#))
        #expect(usage.windows.map(\.id) == ["rolling", "weekly"])
        #expect(usage.windows.map(\.used) == [12, 33])
    }

    @Test func antigravity() throws {
        let usage = try AIUsageAPI.antigravityUsage(Data("""
        {"groups":[{"name":"Gemini Models","buckets":[{"id":"a","window":"weekly","remaining_fraction":0.75},
         {"id":"b","window":"5h","disabled":true,"remaining_fraction":0}]}]}
        """.utf8))
        #expect(usage.windows.map(\.used) == [25])
        #expect(usage.windows[0].label == "Gemini · Week")
        #expect(throws: AIUsageError.self) { try AIUsageAPI.antigravityUsage(Data("x".utf8)) }
    }
}
