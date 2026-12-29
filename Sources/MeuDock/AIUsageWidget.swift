import AppKit
import Security
import SQLite3
import SwiftUI

// AI usage (F6.1 and F10.10.1): how much has been spent of the limits of Claude, Codex (ChatGPT), Cursor,
// Copilot, Grok, Cline, Z.ai, OpenCode and Antigravity, read from the APIs the apps themselves query,
// with the credentials they already keep on this Mac. The new providers are in `AIProviders.swift`.
// Plus the day's Claude Code and Codex tokens, summed from the local logs (`~/.claude/projects`
// and `~/.codex/sessions`).

enum AIProvider: String, CaseIterable, Identifiable, Codable {
    case claude, codex, cursor, copilot, grok, cline, zai, opencode, antigravity

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .cursor: return "Cursor"
        case .copilot: return "Copilot"
        case .grok: return "Grok"
        case .cline: return "Cline"
        case .zai: return "Z.ai"
        case .opencode: return "OpenCode"
        case .antigravity: return "Antigravity"
        }
    }

    var symbol: String {
        switch self {
        case .claude: return "sparkle"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .cursor: return "cursorarrow.rays"
        case .copilot: return "airplane"
        case .grok: return "bolt"
        case .cline: return "terminal"
        case .zai: return "z.square"
        case .opencode: return "curlybraces"
        case .antigravity: return "arrow.up.circle"
        }
    }

    var color: Color {
        switch self {
        case .claude: return Color(red: 0.85, green: 0.47, blue: 0.34)
        case .codex: return Color(red: 0.2, green: 0.65, blue: 0.55)
        case .cursor: return Color(red: 0.45, green: 0.5, blue: 0.62)
        case .copilot: return Color(red: 0.55, green: 0.4, blue: 0.85)
        case .grok: return Color(red: 0.6, green: 0.6, blue: 0.62)
        case .cline: return Color(red: 0.3, green: 0.55, blue: 0.9)
        case .zai: return Color(red: 0.25, green: 0.7, blue: 0.82)
        case .opencode: return Color(red: 0.8, green: 0.66, blue: 0.3)
        case .antigravity: return Color(red: 0.9, green: 0.4, blue: 0.62)
        }
    }

    /// Where the credential comes from, so the panel can explain what is missing.
    var signInHint: String {
        switch self {
        case .claude: return String(localized: "Sign in to Claude Code (claude) with your Claude account.")
        case .codex: return String(localized: "Sign in to Codex (codex login) with your ChatGPT account.")
        case .cursor: return String(localized: "Sign in to your account in the Cursor app.")
        case .copilot: return String(localized: "Save a GitHub token in Settings (GitHub pane) or sign in to the GitHub CLI (gh auth login).")
        case .grok: return String(localized: "Sign in to Grok CLI (grok login).")
        case .cline: return String(localized: "Sign in to Cline CLI (cline auth) with your ClinePass account.")
        case .zai: return String(localized: "Save your Z.ai key in Settings, Agents pane.")
        case .opencode: return String(localized: "Sign in to OpenCode (opencode auth login) with OpenCode Go.")
        case .antigravity: return String(localized: "Install Antigravity CLI (agy) and sign in.")
        }
    }
}

struct AIUsageWindow: Identifiable, Equatable, Codable {
    var id: String
    var label: String
    /// Percentage used, from 0 to 100 (can go over 100 with extra usage).
    var used: Double
    var resetsAt: Date?
    var detail: String?
}

struct AIProviderUsage: Equatable, Codable {
    var provider: AIProvider
    var plan: String?
    var windows: [AIUsageWindow]
    var fetched: Date
    /// When the number didn't come from the API just now (e.g. the last snapshot written by Codex).
    var note: String?

    /// The tightest window: it is the one the face shows.
    var tightest: AIUsageWindow? { windows.max { $0.used < $1.used } }
}

enum AIUsageError: Error {
    case noCredentials
    case expired
    case denied
    case notAvailable(String)
    case http(Int)
    case badResponse
    case network

    var message: String {
        switch self {
        case .noCredentials: return String(localized: "Not signed in on this Mac.")
        case .expired: return String(localized: "The sign-in expired; open the app to renew it.")
        case .denied: return String(localized: "Access to the credential was denied.")
        case .notAvailable(let text): return text
        case .http(429): return String(localized: "Too many requests; trying again in a few minutes.")
        case .http(let code): return String(localized: "The service returned \(code).")
        case .badResponse: return String(localized: "MeuDock couldn't understand the response.")
        case .network: return String(localized: "Can't reach the service.")
        }
    }
}

// MARK: Readers

enum AIUsageAPI {
    static let home = FileManager.default.homeDirectoryForCurrentUser

    static func get(_ url: URL, headers: [String: String], session: URLSession = .shared) async throws -> Any {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch { throw AIUsageError.network }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 { throw AIUsageError.expired }
        guard (200..<300).contains(status) else { throw AIUsageError.http(status) }
        guard let json = try? JSONSerialization.jsonObject(with: data) else { throw AIUsageError.badResponse }
        return json
    }

    static func date(_ value: Any?) -> Date? {
        if let number = value as? Double { return Date(timeIntervalSince1970: number > 1e12 ? number / 1000 : number) }
        if let number = value as? Int { return Date(timeIntervalSince1970: Double(number)) }
        guard let text = value as? String, !text.isEmpty else { return nil }
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = full.date(from: text) { return date }
        if let date = ISO8601DateFormatter().date(from: text) { return date }
        // "2026-01-01": the day only.
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        return day.date(from: String(text.prefix(10)))
    }

    static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text) }
        return nil
    }

    // MARK: Claude

    struct ClaudeCredentials { var token: String; var plan: String?; var expires: Date? }

    /// Claude Code keeps the login in the Keychain ("Claude Code-credentials") or, on older
    /// installs, in `~/.claude/.credentials.json`. macOS asks once whether MeuDock may read the
    /// Keychain item ("Always Allow" holds for later builds, which have the same signature).
    static func claudeCredentials() throws -> ClaudeCredentials {
        var sawDenied = false
        var candidates: [Data] = []
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Claude Code-credentials",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data { candidates.append(data) }
        if status == errSecAuthFailed || status == errSecUserCanceled || status == errSecInteractionNotAllowed { sawDenied = true }
        if let data = try? Data(contentsOf: home.appendingPathComponent(".claude/.credentials.json")) { candidates.append(data) }
        for data in candidates {
            if let credentials = claudeCredentials(from: data) { return credentials }
        }
        throw sawDenied ? AIUsageError.denied : AIUsageError.noCredentials
    }

    static func claudeCredentials(from data: Data) -> ClaudeCredentials? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else { return nil }
        var plan = (oauth["subscriptionType"] as? String).map(AIFormat.planName)
        if let tier = oauth["rateLimitTier"] as? String, let range = tier.range(of: #"\d+x"#, options: .regularExpression) {
            plan = [plan, String(tier[range])].compactMap { $0 }.joined(separator: " ")
        }
        return ClaudeCredentials(token: token, plan: plan, expires: date(oauth["expiresAt"]))
    }

    static func claude(_ credentials: ClaudeCredentials) async throws -> AIProviderUsage {
        if let expires = credentials.expires, expires < Date() { throw AIUsageError.expired }
        let json = try await get(URL(string: "https://api.anthropic.com/api/oauth/usage")!, headers: [
            "Authorization": "Bearer \(credentials.token)",
            "anthropic-beta": "oauth-2025-04-20",
            "User-Agent": "MeuDock",
        ])
        return try claudeUsage(json, plan: credentials.plan)
    }

    static func claudeUsage(_ json: Any, plan: String?) throws -> AIProviderUsage {
        guard let root = json as? [String: Any] else { throw AIUsageError.badResponse }
        let known: [(String, String)] = [
            ("five_hour", String(localized: "5 h session")),
            ("seven_day", String(localized: "Week")),
            ("seven_day_opus", String(localized: "Week · Opus")),
            ("seven_day_sonnet", String(localized: "Week · Sonnet")),
            ("seven_day_oauth_apps", String(localized: "Week · apps")),
        ]
        var windows: [AIUsageWindow] = []
        for (key, label) in known {
            guard let entry = root[key] as? [String: Any], let used = number(entry["utilization"]) else { continue }
            windows.append(AIUsageWindow(id: key, label: label, used: used, resetsAt: date(entry["resets_at"])))
        }
        if let extra = root["extra_usage"] as? [String: Any], extra["is_enabled"] as? Bool == true,
           let limit = number(extra["monthly_limit"]), limit > 0 {
            let spent = number(extra["used_credits"]) ?? 0
            windows.append(AIUsageWindow(id: "extra_usage", label: String(localized: "Extra usage this month"), used: spent / limit * 100,
                                         detail: String(localized: "\(AIFormat.money(spent / 100)) of \(AIFormat.money(limit / 100))")))
        }
        guard !windows.isEmpty else { throw AIUsageError.notAvailable(String(localized: "The account reported no limits.")) }
        return AIProviderUsage(provider: .claude, plan: plan, windows: windows, fetched: Date())
    }

    // MARK: Codex

    static func codex() async throws -> AIProviderUsage {
        let url = home.appendingPathComponent(".codex/auth.json")
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = json["tokens"] as? [String: Any],
              let token = tokens["access_token"] as? String, !token.isEmpty else { throw AIUsageError.noCredentials }
        var headers = ["Authorization": "Bearer \(token)", "User-Agent": "codex_cli_rs"]
        if let account = tokens["account_id"] as? String { headers["ChatGPT-Account-Id"] = account }
        return try codexUsage(await get(URL(string: "https://chatgpt.com/backend-api/wham/usage")!, headers: headers))
    }

    static func codexUsage(_ response: Any) throws -> AIProviderUsage {
        guard let root = response as? [String: Any] else { throw AIUsageError.badResponse }
        let limits = root["rate_limit"] as? [String: Any] ?? [:]
        var windows: [AIUsageWindow] = []
        for key in ["primary_window", "secondary_window"] {
            guard let window = limits[key] as? [String: Any], let used = number(window["used_percent"]) else { continue }
            let seconds = number(window["limit_window_seconds"])
            var resets = date(window["reset_at"])
            if resets == nil, let after = number(window["reset_after_seconds"]) { resets = Date().addingTimeInterval(after) }
            windows.append(AIUsageWindow(id: key, label: AIFormat.windowLabel(seconds: seconds), used: used, resetsAt: resets))
        }
        if let credits = root["credits"] as? [String: Any], credits["has_credits"] as? Bool == true,
           let balance = number(credits["balance"]), balance > 0 {
            windows.append(AIUsageWindow(id: "credits", label: String(localized: "Credits"), used: 0, detail: String(localized: "\(AIFormat.decimal(balance)) credits")))
        }
        guard !windows.isEmpty else { throw AIUsageError.notAvailable(String(localized: "The account reported no limits.")) }
        return AIProviderUsage(provider: .codex, plan: (root["plan_type"] as? String).map(AIFormat.planName),
                               windows: windows, fetched: Date())
    }

    /// With every response, Codex writes a snapshot of the limits into the session (`rate_limits` of the
    /// `token_count` events). Useful when the API doesn't respond: reads the end of the newest sessions.
    static func codexLocalSnapshot(home: URL = AIUsageAPI.home) -> AIProviderUsage? {
        let files = AILocalTokens.codexFiles(days: 7, home: home).sorted { $0.modified > $1.modified }.prefix(6)
        var best: (date: Date, limits: [String: Any])?
        for file in files {
            guard let handle = try? FileHandle(forReadingFrom: file.url) else { continue }
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            try? handle.seek(toOffset: size > 512_000 ? size - 512_000 : 0)
            guard let data = try? handle.readToEnd() else { continue }
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n").reversed()
            where line.contains("\"rate_limits\"") {
                guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let stamp = date(json["timestamp"]),
                      let payload = json["payload"] as? [String: Any],
                      let limits = payload["rate_limits"] as? [String: Any], limits["primary"] is [String: Any] else { continue }
                if best == nil || stamp > best!.date { best = (stamp, limits) }
                break
            }
            if best != nil { break }
        }
        guard let best else { return nil }
        var windows: [AIUsageWindow] = []
        for key in ["primary", "secondary"] {
            guard let window = best.limits[key] as? [String: Any], let used = number(window["used_percent"]) else { continue }
            let minutes = number(window["window_minutes"])
            var resets = date(window["resets_at"])
            var value = used
            // The window has already rolled over since the snapshot: start from zero.
            if let date = resets, date < Date() { value = 0; resets = nil }
            windows.append(AIUsageWindow(id: key + "_window", label: AIFormat.windowLabel(seconds: minutes.map { $0 * 60 }),
                                         used: value, resetsAt: resets))
        }
        guard !windows.isEmpty else { return nil }
        return AIProviderUsage(provider: .codex, plan: (best.limits["plan_type"] as? String).map(AIFormat.planName),
                               windows: windows, fetched: best.date,
                               note: String(localized: "From the last Codex use, \(AIFormat.ago(best.date))."))
    }

    // MARK: Cursor

    static func cursorToken() throws -> (token: String, user: String) {
        let path = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb").path
        guard FileManager.default.fileExists(atPath: path) else { throw AIUsageError.noCredentials }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw AIUsageError.notAvailable(String(localized: "Couldn't read the Cursor database."))
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2000)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value FROM ItemTable WHERE key = 'cursorAuth/accessToken'", -1, &statement, nil) == SQLITE_OK else {
            throw AIUsageError.notAvailable(String(localized: "Couldn't read the Cursor database."))
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { throw AIUsageError.noCredentials }
        return try cursorClaims(String(cString: text))
    }

    static func cursorClaims(_ stored: String) throws -> (token: String, user: String) {
        let token = stored.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        guard !token.isEmpty else { throw AIUsageError.noCredentials }
        // The user comes from the JWT's `sub` ("auth0|user_…").
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { throw AIUsageError.badResponse }
        var body = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while body.count % 4 != 0 { body += "=" }
        guard let data = Data(base64Encoded: body),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sub = claims["sub"] as? String else { throw AIUsageError.badResponse }
        if let exp = number(claims["exp"]), Date(timeIntervalSince1970: exp) < Date() { throw AIUsageError.expired }
        return (token, sub.split(separator: "|").last.map(String.init) ?? sub)
    }

    static func cursor() async throws -> AIProviderUsage {
        let credentials = try cursorToken()
        let json = try await get(URL(string: "https://cursor.com/api/usage-summary")!, headers: [
            "Cookie": "WorkosCursorSessionToken=\(credentials.user)%3A%3A\(credentials.token)",
            "User-Agent": "MeuDock",
        ])
        return try cursorUsage(json)
    }

    static func cursorUsage(_ json: Any) throws -> AIProviderUsage {
        guard let root = json as? [String: Any] else { throw AIUsageError.badResponse }
        let resets = date(root["billingCycleEnd"])
        let usage = root["individualUsage"] as? [String: Any] ?? [:]
        var windows: [AIUsageWindow] = []
        if let plan = usage["plan"] as? [String: Any] {
            let used = number(plan["used"]) ?? 0
            let limit = number(plan["limit"]) ?? 0
            let percent = number(plan["totalPercentUsed"]) ?? (limit > 0 ? used / limit * 100 : 0)
            windows.append(AIUsageWindow(id: "plan", label: String(localized: "Monthly plan"), used: percent, resetsAt: resets,
                                         detail: limit > 0 ? String(localized: "\(AIFormat.money(used / 100)) of \(AIFormat.money(limit / 100))") : nil))
        }
        if let demand = usage["onDemand"] as? [String: Any], demand["enabled"] as? Bool == true,
           let limit = number(demand["limit"]), limit > 0 {
            let used = number(demand["used"]) ?? 0
            windows.append(AIUsageWindow(id: "onDemand", label: String(localized: "On demand"), used: used / limit * 100, resetsAt: resets,
                                         detail: String(localized: "\(AIFormat.money(used / 100)) of \(AIFormat.money(limit / 100))")))
        }
        guard !windows.isEmpty else { throw AIUsageError.notAvailable(String(localized: "The account reported no limits.")) }
        return AIProviderUsage(provider: .cursor, plan: (root["membershipType"] as? String).map(AIFormat.planName),
                               windows: windows, fetched: Date())
    }

    // MARK: Copilot

    /// GitHub token: the one in MeuDock's Keychain (GitHub section), or the GitHub CLI's.
    static func githubToken() -> String? {
        if let token = GitHubKeychain.read() { return token }
        guard let path = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["auth", "token"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let token = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return process.terminationStatus == 0 && !token.isEmpty ? token : nil
    }

    static func copilot(token: String) async throws -> AIProviderUsage {
        let json: Any
        do {
            json = try await get(URL(string: "https://api.github.com/copilot_internal/user")!, headers: [
                "Authorization": "token \(token)",
                "Editor-Version": "vscode/1.96.2",
                "Editor-Plugin-Version": "copilot-chat/0.26.7",
                "User-Agent": "GitHubCopilotChat/0.26.7",
                "X-Github-Api-Version": "2025-04-01",
            ])
        } catch AIUsageError.http(404) {
            throw AIUsageError.notAvailable(String(localized: "This GitHub account doesn't have Copilot."))
        }
        return try copilotUsage(json)
    }

    static func copilotUsage(_ json: Any) throws -> AIProviderUsage {
        guard let root = json as? [String: Any] else { throw AIUsageError.badResponse }
        let names: [(String, String)] = [("premium_interactions", String(localized: "Premium requests")), ("chat", "Chat"), ("completions", String(localized: "Completions"))]
        var windows: [AIUsageWindow] = []
        let resets = date(root["quota_reset_date"] ?? root["limited_user_reset_date"])
        if let snapshots = root["quota_snapshots"] as? [String: Any] {
            for (key, label) in names {
                guard let quota = snapshots[key] as? [String: Any], quota["unlimited"] as? Bool != true,
                      let entitlement = number(quota["entitlement"]), entitlement > 0 else { continue }
                let remaining = number(quota["remaining"]) ?? entitlement
                let percentLeft = number(quota["percent_remaining"]) ?? remaining / entitlement * 100
                windows.append(AIUsageWindow(id: key, label: label, used: max(0, 100 - percentLeft), resetsAt: resets,
                                             detail: String(localized: "\(Int(max(0, entitlement - remaining))) of \(Int(entitlement))")))
            }
        } else if let monthly = root["monthly_quotas"] as? [String: Any], let left = root["limited_user_quotas"] as? [String: Any] {
            // Free plan: the month's quota and how much is left.
            for (key, label) in names {
                guard let total = number(monthly[key]), total > 0 else { continue }
                let remaining = number(left[key]) ?? total
                windows.append(AIUsageWindow(id: key, label: label, used: (total - remaining) / total * 100, resetsAt: resets,
                                             detail: String(localized: "\(Int(total - remaining)) of \(Int(total))")))
            }
        }
        let plan = (root["copilot_plan"] as? String).map(AIFormat.planName)
        if windows.isEmpty {
            // All quotas unlimited, or GitHub sent no quota at all for this token: just the plan.
            let unlimited = (root["quota_snapshots"] as? [String: Any]).map { !$0.isEmpty } ?? false
            return AIProviderUsage(provider: .copilot, plan: plan, windows: [], fetched: Date(),
                                   note: unlimited ? String(localized: "No usage limit on this plan.") : String(localized: "GitHub didn't report the quotas for this account."))
        }
        return AIProviderUsage(provider: .copilot, plan: plan, windows: windows, fetched: Date())
    }
}

// MARK: Today's tokens, from the local logs

struct AITokenCount: Equatable {
    var total = 0
    var output = 0
    var messages = 0
}

/// Sums today's tokens, reading only what was added to the logs since the last read.
final class AILocalTokens: @unchecked Sendable {
    // Only used on `AIUsageStore`'s own queue.
    struct FileState { var offset: UInt64 = 0; var before: Int?; var latest: Int?; var latestOutput = 0; var beforeOutput = 0 }

    private var day = ""
    private var claudeFiles: [String: UInt64] = [:]
    private var claudeSeen = Set<String>()
    private(set) var claude = AITokenCount()
    private var codexFiles: [String: FileState] = [:]
    private let home: URL

    init(home: URL = AIUsageAPI.home) { self.home = home }

    var codex: AITokenCount {
        var count = AITokenCount()
        for state in codexFiles.values {
            guard let latest = state.latest else { continue }
            count.total += max(0, latest - (state.before ?? 0))
            count.output += max(0, state.latestOutput - state.beforeOutput)
            count.messages += 1
        }
        return count
    }

    struct LogFile { var url: URL; var modified: Date; var size: UInt64 }

    static func files(under root: URL, modifiedAfter start: Date) -> [LogFile] {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                                                              options: [.skipsHiddenFiles]) else { return [] }
        var list: [LogFile] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let modified = values.contentModificationDate, modified >= start else { continue }
            list.append(LogFile(url: url, modified: modified, size: UInt64(values.fileSize ?? 0)))
        }
        return list
    }

    /// Codex sessions from the last `days` days (YYYY/MM/DD folders) plus those modified in that time.
    static func codexFiles(days: Int, home: URL = AIUsageAPI.home) -> [LogFile] {
        let start = Calendar.current.date(byAdding: .day, value: -days, to: Calendar.current.startOfDay(for: Date()))!
        return files(under: home.appendingPathComponent(".codex/sessions"), modifiedAfter: start)
    }

    /// Reads the new (complete) lines of a file starting at `offset`.
    private static func newLines(_ file: LogFile, from offset: UInt64, _ body: (Data) -> Void) -> UInt64 {
        guard file.size > offset, let handle = try? FileHandle(forReadingFrom: file.url) else { return min(offset, file.size) }
        defer { try? handle.close() }
        try? handle.seek(toOffset: offset)
        var position = offset
        var pending = Data()
        while true {
            guard let chunk = try? handle.read(upToCount: 4 << 20), !chunk.isEmpty else { break }
            pending.append(chunk)
            var start = pending.startIndex
            while let newline = pending[start...].firstIndex(of: 0x0A) {
                body(pending[start..<newline])
                start = pending.index(after: newline)
            }
            position += UInt64(start - pending.startIndex)
            pending = Data(pending[start...])
        }
        return position
    }

    private static let usageNeedle = Data("\"usage\"".utf8)
    private static let tokenCountNeedle = Data("\"token_count\"".utf8)

    func update() {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        let key = ISO8601DateFormatter.string(from: start, timeZone: .current, formatOptions: [.withFullDate])
        if key != day {
            day = key
            claudeFiles = [:]; claudeSeen = []; claude = AITokenCount(); codexFiles = [:]
        }

        // Claude Code: each assistant response carries `message.usage`; the same response appears
        // on several lines (one per block), so it counts once per message and request.
        for file in Self.files(under: home.appendingPathComponent(".claude/projects"), modifiedAfter: start) {
            let path = file.url.path
            var offset = claudeFiles[path] ?? 0
            if file.size < offset { offset = 0 }
            claudeFiles[path] = Self.newLines(file, from: offset) { line in
                guard line.range(of: Self.usageNeedle) != nil,
                      let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      json["type"] as? String == "assistant",
                      let stamp = AIUsageAPI.date(json["timestamp"]), stamp >= start,
                      let message = json["message"] as? [String: Any],
                      let usage = message["usage"] as? [String: Any] else { return }
                let id = "\(message["id"] as? String ?? UUID().uuidString)|\(json["requestId"] as? String ?? "")"
                guard claudeSeen.insert(id).inserted else { return }
                let input = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]
                    .reduce(0) { $0 + Int(AIUsageAPI.number(usage[$1]) ?? 0) }
                let output = Int(AIUsageAPI.number(usage["output_tokens"]) ?? 0)
                claude.total += input + output
                claude.output += output
                claude.messages += 1
            }
        }

        // Codex: `token_count` events carry the session's running total; today's is the last total
        // minus the last one from before today (a session that went past midnight).
        let codexRoot = home.appendingPathComponent(".codex/sessions")
        for file in Self.files(under: codexRoot, modifiedAfter: start) {
            let path = file.url.path
            var state = codexFiles[path] ?? FileState()
            if file.size < state.offset { state = FileState() }
            state.offset = Self.newLines(file, from: state.offset) { line in
                guard line.range(of: Self.tokenCountNeedle) != nil,
                      let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let stamp = AIUsageAPI.date(json["timestamp"]),
                      let payload = json["payload"] as? [String: Any],
                      let info = payload["info"] as? [String: Any],
                      let usage = info["total_token_usage"] as? [String: Any],
                      let total = AIUsageAPI.number(usage["total_tokens"]) else { return }
                let output = Int(AIUsageAPI.number(usage["output_tokens"]) ?? 0)
                if stamp < start {
                    state.before = Int(total); state.beforeOutput = output
                } else {
                    state.latest = Int(total); state.latestOutput = output
                }
            }
            codexFiles[path] = state
        }
    }
}

// MARK: Store

@MainActor
final class AIUsageStore: ObservableObject {
    static let shared = AIUsageStore()
    nonisolated static let sample = ProcessInfo.processInfo.environment["MEUDOCK_DEBUG_SAMPLE"] != nil

    @Published private(set) var usage: [AIProvider: AIProviderUsage] = [:]
    @Published private(set) var problems: [AIProvider: String] = [:]
    /// Providers with no login on this Mac (not an error: they just don't appear on the face).
    @Published private(set) var signedOut: Set<AIProvider> = []
    @Published private(set) var loading = false
    @Published private(set) var updated: Date?
    @Published private(set) var claudeTokens = AITokenCount()
    @Published private(set) var codexTokens = AITokenCount()
    @Published private(set) var tokensLoaded = false

    @Published var enabled: [AIProvider] {
        didSet { Self.save(enabled) }
    }
    @Published var interval: Int {
        didSet { UserDefaults.standard.set(interval, forKey: "aiRefreshMinutes") }
    }
    /// Warn when a window goes past this percentage (0 = don't warn).
    @Published var alertPercent: Int {
        didSet { UserDefaults.standard.set(alertPercent, forKey: "aiAlertPercent") }
    }
    @Published var showTokens: Bool {
        didSet { UserDefaults.standard.set(showTokens, forKey: "aiShowTokens") }
    }

    /// Provider for the limit widgets; empty means the tightest one.
    @Published var widgetProvider: AIProvider? {
        didSet { UserDefaults.standard.set(widgetProvider?.rawValue ?? "", forKey: "aiWidgetProvider") }
    }
    /// The ring's window: "session" (5 h) or "week".
    @Published var widgetPeriod: String {
        didSet { UserDefaults.standard.set(widgetPeriod, forKey: "aiWidgetPeriod") }
    }

    var widgetUsage: AIProviderUsage? {
        if let widgetProvider { return usage[widgetProvider].flatMap { $0.limitWindows.isEmpty ? nil : $0 } }
        return enabled.compactMap { usage[$0] }.filter { !$0.limitWindows.isEmpty }
            .max { ($0.tightest?.used ?? 0) < ($1.tightest?.used ?? 0) }
    }

    /// The chosen window; a provider that doesn't have it shows the tightest one.
    func widgetWindow(in usage: AIProviderUsage) -> AIUsageWindow? {
        let label = AIFormat.windowLabel(seconds: widgetPeriod == "week" ? 7 * 86400 : 5 * 3600)
        return usage.limitWindows.first { $0.label == label } ?? usage.limitWindows.max { $0.used < $1.used }
    }

    static let intervals = [2, 5, 10, 15]
    static let alertOptions = [0, 75, 90, 100]

    private var viewers = 0
    private var panelOpen = false
    private var timer: Timer?
    private var lastAttempt: Date?
    private var lastTokens: Date?
    private var claudeCredentials: AIUsageAPI.ClaudeCredentials?
    /// The user denied the Keychain: don't ask again until they request it.
    private var claudeDenied = false
    private var githubToken: String?
    private let tokenQueue = DispatchQueue(label: "MeuDock.ai-tokens", qos: .utility)
    private let tokens = AILocalTokens()
    private var tokensRunning = false
    /// In write order, to prune the oldest ones.
    private var alerted: [String]

    private static func save(_ enabled: [AIProvider]) {
        UserDefaults.standard.set(enabled.map(\.rawValue), forKey: "aiProviders")
    }

    /// Reading a provider means reading its sign-in on this Mac, so only the ones the person picked.
    nonisolated static func enabledProviders(saved: [String]?) -> [AIProvider] {
        AIProvider.allCases.filter { saved?.contains($0.rawValue) == true }
    }

    private init() {
        let defaults = UserDefaults.standard
        enabled = Self.sample ? AIProvider.allCases
            : Self.enabledProviders(saved: defaults.stringArray(forKey: "aiProviders"))
        let minutes = defaults.integer(forKey: "aiRefreshMinutes")
        interval = Self.intervals.contains(minutes) ? minutes : 5
        alertPercent = defaults.object(forKey: "aiAlertPercent") as? Int ?? 90
        showTokens = defaults.object(forKey: "aiShowTokens") as? Bool ?? true
        alerted = defaults.stringArray(forKey: "aiAlerted") ?? []
        widgetProvider = defaults.string(forKey: "aiWidgetProvider").flatMap(AIProvider.init(rawValue:))
        widgetPeriod = defaults.string(forKey: "aiWidgetPeriod") ?? "session"
        if Self.sample {
            loadSample()
        } else if let data = defaults.data(forKey: "aiUsageCache"),
                  let cached = try? JSONDecoder().decode([AIProviderUsage].self, from: data) {
            // The last snapshot appears right at launch; the new query comes next.
            for entry in cached { usage[entry.provider] = entry }
        }
    }

    // MARK: Who is looking

    func attach(panel: Bool = false) {
        viewers += 1
        if panel { panelOpen = true }
        if timer == nil {
            let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        tick()
    }

    func detach(panel: Bool = false) {
        viewers = max(0, viewers - 1)
        if panel { panelOpen = false }
        if viewers == 0 { timer?.invalidate(); timer = nil }
    }

    private func tick() {
        guard !Self.sample else { return }
        let age = lastAttempt.map { Date().timeIntervalSince($0) } ?? .infinity
        // With the panel open, one minute is enough for the numbers not to look stale.
        if age >= (panelOpen ? 60 : Double(interval * 60)) { refresh() }
        let tokenAge = lastTokens.map { Date().timeIntervalSince($0) } ?? .infinity
        if showTokens, tokenAge >= (panelOpen ? 30 : Double(interval * 60)) { refreshTokens() }
    }

    // MARK: Query

    func refresh() {
        guard !Self.sample, !loading else { return }
        loading = true
        lastAttempt = Date()
        let providers = enabled
        let cachedClaude = claudeCredentials
        let askKeychain = !claudeDenied
        let cachedGitHub = githubToken
        Task.detached(priority: .utility) {
            var results: [AIProvider: Result<AIProviderUsage, AIUsageError>] = [:]
            var claude = cachedClaude
            var github = cachedGitHub
            if providers.contains(.claude), claude == nil || (claude?.expires.map { $0 < Date() } ?? false) {
                if askKeychain {
                    do { claude = try AIUsageAPI.claudeCredentials() } catch {
                        claude = nil
                        results[.claude] = .failure(error as? AIUsageError ?? .noCredentials)
                    }
                } else {
                    results[.claude] = .failure(.denied)
                }
            }
            if providers.contains(.copilot), github == nil { github = AIUsageAPI.githubToken() }
            let claudeNow = claude, githubNow = github
            let pending = providers.filter { results[$0] == nil }
            let fetched = await withTaskGroup(of: (AIProvider, Result<AIProviderUsage, AIUsageError>)?.self) { group -> [(AIProvider, Result<AIProviderUsage, AIUsageError>)] in
                for provider in pending {
                    group.addTask {
                        do {
                            switch provider {
                            case .claude:
                                guard let claudeNow else { return (provider, .failure(.noCredentials)) }
                                return (provider, .success(try await AIUsageAPI.claude(claudeNow)))
                            case .codex:
                                do {
                                    // Testing the no-network path: MEUDOCK_DEBUG_AI_LOCAL=1.
                                    if ProcessInfo.processInfo.environment["MEUDOCK_DEBUG_AI_LOCAL"] != nil { throw AIUsageError.network }
                                    return (provider, .success(try await AIUsageAPI.codex()))
                                } catch {
                                    // Without the API, the last snapshot written by Codex itself.
                                    if let local = AIUsageAPI.codexLocalSnapshot() { return (provider, .success(local)) }
                                    throw error
                                }
                            case .cursor:
                                return (provider, .success(try await AIUsageAPI.cursor()))
                            case .copilot:
                                guard let githubNow else { return (provider, .failure(.noCredentials)) }
                                return (provider, .success(try await AIUsageAPI.copilot(token: githubNow)))
                            case .grok: return (provider, .success(try await AIUsageAPI.grok()))
                            case .cline: return (provider, .success(try await AIUsageAPI.cline()))
                            case .zai: return (provider, .success(try await AIUsageAPI.zai()))
                            case .opencode: return (provider, .success(try await AIUsageAPI.openCode()))
                            case .antigravity: return (provider, .success(try await AIUsageAPI.antigravity()))
                            }
                        } catch {
                            return (provider, .failure(error as? AIUsageError ?? .network))
                        }
                    }
                }
                var items: [(AIProvider, Result<AIProviderUsage, AIUsageError>)] = []
                for await item in group { if let item { items.append(item) } }
                return items
            }
            for (provider, result) in fetched { results[provider] = result }
            let finalResults = results
            await MainActor.run {
                self.claudeCredentials = claudeNow
                self.githubToken = githubNow
                self.apply(finalResults)
            }
        }
    }

    /// The user asked to try again: worth asking the Keychain once more.
    func retry() {
        claudeDenied = false
        claudeCredentials = nil
        githubToken = nil
        loading = false
        refresh()
    }

    private func apply(_ results: [AIProvider: Result<AIProviderUsage, AIUsageError>]) {
        loading = false
        for (provider, result) in results where enabled.contains(provider) {
            switch result {
            case .success(let value):
                checkAlerts(old: usage[provider], new: value)
                usage[provider] = value
                problems[provider] = nil
                signedOut.remove(provider)
            case .failure(let error):
                // A failure that isn't a missing login: the provider gets a card again, with the problem.
                signedOut.remove(provider)
                switch error {
                case .noCredentials:
                    signedOut.insert(provider)
                    usage[provider] = nil
                    problems[provider] = nil
                case .expired:
                    // Old token: the next query reads the credential again (the app may have renewed it).
                    if provider == .claude { claudeCredentials = nil }
                    if provider == .copilot { githubToken = nil }
                    problems[provider] = error.message
                case .denied:
                    claudeDenied = true
                    problems[provider] = String(localized: "MeuDock couldn't read the Claude Code login from the Keychain.")
                default:
                    // Keeps the last number and says what happened.
                    problems[provider] = error.message
                }
            }
        }
        updated = Date()
        let cache = enabled.compactMap { usage[$0] }
        UserDefaults.standard.set(try? JSONEncoder().encode(cache), forKey: "aiUsageCache")
    }

    func refreshTokens() {
        guard !Self.sample, !tokensRunning else { return }
        tokensRunning = true
        lastTokens = Date()
        let reader = tokens
        tokenQueue.async {
            reader.update()
            let claude = reader.claude, codex = reader.codex
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.claudeTokens = claude
                    self.codexTokens = codex
                    self.tokensLoaded = true
                    self.tokensRunning = false
                }
            }
        }
    }

    // MARK: Settings

    func setEnabled(_ provider: AIProvider, _ on: Bool) {
        if on, !enabled.contains(provider) {
            enabled = AIProvider.allCases.filter { enabled.contains($0) || $0 == provider }
            lastAttempt = nil
            if viewers > 0 { refresh() }
        } else if !on {
            enabled.removeAll { $0 == provider }
            usage[provider] = nil
            problems[provider] = nil
        }
    }

    /// Providers on the face: the enabled ones that have a number. When they don't all fit, the tightest ones
    /// stay, always in list order.
    func faceEntries(limit: Int) -> [AIProviderUsage] {
        let all = enabled.compactMap { usage[$0] }.filter { !$0.windows.isEmpty }
        guard all.count > limit else { return all }
        let kept = Set(all.enumerated()
            .sorted { ($0.element.tightest?.used ?? 0, $1.offset) > ($1.element.tightest?.used ?? 0, $0.offset) }
            .prefix(limit).map(\.element.provider))
        return all.filter { kept.contains($0.provider) }
    }

    // MARK: Warning

    private func checkAlerts(old: AIProviderUsage?, new: AIProviderUsage) {
        guard alertPercent > 0, new.note == nil else { return }
        let parts = Calendar.current.dateComponents([.year, .month], from: Date())
        let month = (parts.year ?? 0) * 12 + (parts.month ?? 0)
        for window in new.windows where window.id != "credits" && window.used >= Double(alertPercent) {
            // The renewal falls on the hour and may vary by milliseconds between reads: round
            // to the nearest hour. With no renewal (the month's extra usage), the current month counts.
            let period = window.resetsAt.map { Int(($0.timeIntervalSince1970 / 3600).rounded()) }
                ?? month
            let key = "\(new.provider.rawValue)|\(window.id)|\(period)"
            guard !alerted.contains(key) else { continue }
            alerted.append(key)
            // On the first read after the app opens it only records: warns when the limit is really crossed.
            if old != nil { announce(new.provider, window) }
        }
        if alerted.count > 60 { alerted = Array(alerted.suffix(40)) }
        UserDefaults.standard.set(alerted, forKey: "aiAlerted")
    }

    func announce(_ provider: AIProvider, _ window: AIUsageWindow) {
        let full = window.used >= 100
        let title = full ? String(localized: "\(provider.title): limit reached") : String(localized: "\(provider.title): \(Int(window.used.rounded()))% used")
        let message = [window.label, window.resetsAt.map { AIFormat.reset($0) }].compactMap { $0 }.joined(separator: " · ")
        DockToast.shared.show(id: "ai-usage", kind: .aiUsage, symbol: full ? "exclamationmark.octagon.fill" : "gauge.with.dots.needle.67percent",
                              tint: full ? .red : .orange, title: title, message: message,
                              actions: [DockToastAction(title: "OK", primary: true) {}], duration: 15)
        DockNotifier.shared.post(id: "ai-usage-\(provider.rawValue)-\(window.id)", title: title, body: message)
    }

    func debugAlert() {
        let window = usage[.claude]?.windows.first ?? AIUsageWindow(id: "five_hour", label: String(localized: "5 h session"), used: 92,
                                                                     resetsAt: Date().addingTimeInterval(5400))
        announce(.claude, window)
    }

    // MARK: Sample

    private func loadSample() {
        let now = Date()
        usage = Self.sampleUsage(now: now)
        claudeTokens = AITokenCount(total: 48_300_000, output: 412_000, messages: 1_240)
        codexTokens = AITokenCount(total: 6_150_000, output: 38_000, messages: 4)
        tokensLoaded = true
        updated = now
    }

    static func sampleUsage(bundle: Bundle = .main, now: Date) -> [AIProvider: AIProviderUsage] {
        let week = String(localized: "Week", bundle: bundle)
        return [
            .claude: AIProviderUsage(provider: .claude, plan: "Max 5x", windows: [
                AIUsageWindow(id: "five_hour", label: String(localized: "5 h session", bundle: bundle), used: 62, resetsAt: now.addingTimeInterval(2 * 3600 + 600)),
                AIUsageWindow(id: "seven_day", label: week, used: 41, resetsAt: now.addingTimeInterval(3 * 86400)),
                AIUsageWindow(id: "seven_day_opus", label: String(localized: "Week · Opus", bundle: bundle), used: 18, resetsAt: now.addingTimeInterval(3 * 86400)),
            ], fetched: now),
            .codex: AIProviderUsage(provider: .codex, plan: "Pro Lite", windows: [
                AIUsageWindow(id: "primary_window", label: week, used: 93, resetsAt: now.addingTimeInterval(4 * 86400 + 7200)),
            ], fetched: now.addingTimeInterval(-1800), note: String(localized: "From the last Codex use, 30 min ago.", bundle: bundle)),
            .cursor: AIProviderUsage(provider: .cursor, plan: "Pro", windows: [
                AIUsageWindow(id: "plan", label: String(localized: "Monthly plan", bundle: bundle), used: 27, resetsAt: now.addingTimeInterval(12 * 86400),
                              detail: String(localized: "US$ 5.40 of US$ 20.00", bundle: bundle)),
            ], fetched: now),
            .copilot: AIProviderUsage(provider: .copilot, plan: "Pro", windows: [
                AIUsageWindow(id: "premium_interactions", label: String(localized: "Premium requests", bundle: bundle), used: 8,
                              resetsAt: now.addingTimeInterval(9 * 86400), detail: String(localized: "24 of 300", bundle: bundle)),
            ], fetched: now),
        ]
    }
}

// MARK: Formatting

enum AIFormat {
    static func planName(_ raw: String) -> String {
        let known = ["prolite": "Pro Lite", "pro": "Pro", "plus": "Plus", "max": "Max", "team": "Team", "free": String(localized: "Free"),
                     "enterprise": "Enterprise", "business": "Business", "individual": "Pro", "individual_pro": "Pro+",
                     "free_limited_copilot": String(localized: "Free"), "edu": "Edu"]
        if let name = known[raw.lowercased()] { return name }
        return raw.replacingOccurrences(of: "_", with: " ").capitalized
    }

    static func windowLabel(seconds: Double?) -> String {
        guard let seconds, seconds > 0 else { return String(localized: "Limit") }
        let hours = seconds / 3600
        if abs(hours - 5) < 0.1 { return String(localized: "5 h session") }
        if abs(hours - 168) < 1 { return String(localized: "Week") }
        if hours < 24 { return String(localized: "\(Int(hours.rounded())) h window") }
        return String(localized: "\(Int((hours / 24).rounded()))-day window")
    }

    static func reset(_ date: Date, now: Date = Date()) -> String {
        let seconds = date.timeIntervalSince(now)
        if seconds <= 60 { return String(localized: "resets now") }
        if seconds < 3600 { return String(localized: "resets in \(Int(seconds / 60)) min") }
        if seconds < 24 * 3600 {
            let hours = Int(seconds / 3600), minutes = Int(seconds.truncatingRemainder(dividingBy: 3600) / 60)
            return minutes > 0 ? String(localized: "resets in \(hours) h \(minutes) min") : String(localized: "resets in \(hours) h")
        }
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.dateFormat = seconds < 6 * 86400 ? String(localized: "EEE, HH:mm") : String(localized: "MMM d")
        return String(localized: "resets ") + formatter.string(from: date).replacingOccurrences(of: ".", with: "")
    }

    static func ago(_ date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return String(localized: "just now") }
        if seconds < 3600 { return String(localized: "\(Int(seconds / 60)) min ago") }
        if seconds < 86400 { return String(localized: "\(Int(seconds / 3600)) h ago") }
        return String(localized: "\(Int(seconds / 86400)) days ago")
    }

    static func tokens(_ value: Int) -> String {
        let number = Double(value)
        if number >= 1e9 { return decimal(number / 1e9) + " bi" }
        if number >= 1e6 { return decimal(number / 1e6) + " mi" }
        if number >= 1e3 { return String(localized: "\(Int((number / 1e3).rounded())) K") }
        return "\(value)"
    }

    static func decimal(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(value < 10 ? 1 : 0)).locale(L10n.locale))
    }

    static func money(_ dollars: Double) -> String {
        "US$ " + dollars.formatted(.number.precision(.fractionLength(2)).locale(L10n.locale))
    }

    static func percent(_ used: Double) -> String { "\(Int(used.rounded()))%" }

    static func tint(_ used: Double) -> Color {
        used >= 90 ? .red : used >= 75 ? .orange : .primary
    }
}

// MARK: Face

/// Up to three providers (two on the side dock), each with its tightest window.
struct AIUsageFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = AIUsageStore.shared

    var body: some View {
        WidgetCard(size: size) {
            let entries = store.faceEntries(limit: vertical ? min(4, Int(2 * size / 18))
                                            : min(3, FaceText.lines(size)))
            Group {
                if entries.isEmpty {
                    VStack(spacing: size * 0.04) {
                        Image(systemName: "gauge.with.dots.needle.33percent")
                            .font(.system(size: size * 0.3))
                            .foregroundStyle(.secondary)
                        Text(store.loading ? "…" : "AI")
                            .faceFont(size * 0.15, weight: .medium, design: .rounded)
                            .foregroundStyle(.secondary)
                    }
                } else if vertical {
                    VStack(spacing: size * 0.08) {
                        ForEach(entries, id: \.provider) { entry in verticalRow(entry) }
                    }
                } else {
                    VStack(alignment: .leading, spacing: size * 0.06) {
                        ForEach(entries, id: \.provider) { entry in row(entry) }
                    }
                    .padding(.horizontal, size * 0.12)
                }
            }
            .frame(width: vertical ? size : size * DockWidgetKind.aiUsage.span, height: vertical ? size * 2 : size)
        }
        .faceService(start: { store.attach() }, stop: { store.detach() })
    }

    private func row(_ entry: AIProviderUsage) -> some View {
        let window = entry.tightest
        let used = window?.used ?? 0
        return HStack(spacing: size * 0.06) {
            Image(systemName: entry.provider.symbol)
                .font(.system(size: size * 0.13, weight: .semibold))
                .foregroundStyle(entry.provider.color)
                .frame(width: size * 0.16)
            AIUsageBar(used: used, tint: entry.provider.color, height: size * 0.07)
            Text(AIFormat.percent(used))
                .faceFont(size * 0.15, weight: .semibold, design: .rounded)
                .monospacedDigit()
                .foregroundStyle(AIFormat.tint(used))
                .frame(width: max(size * 0.42, 27), alignment: .trailing)
                .lineLimit(1)
        }
        .opacity(entry.note == nil ? 1 : 0.75)
    }

    private func verticalRow(_ entry: AIProviderUsage) -> some View {
        let used = entry.tightest?.used ?? 0
        return VStack(spacing: size * 0.03) {
            HStack(spacing: size * 0.04) {
                Image(systemName: entry.provider.symbol)
                    .font(.system(size: size * 0.12, weight: .semibold))
                    .foregroundStyle(entry.provider.color)
                Text(AIFormat.percent(used))
                    .faceFont(size * 0.15, weight: .semibold, design: .rounded)
                    .monospacedDigit()
                    .foregroundStyle(AIFormat.tint(used))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            AIUsageBar(used: used, tint: entry.provider.color, height: size * 0.06)
                .padding(.horizontal, size * 0.14)
        }
    }
}

struct AIUsageBar: View {
    let used: Double
    let tint: Color
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(used >= 90 ? Color.red : used >= 75 ? Color.orange : tint)
                    .frame(width: max(used > 0 ? height : 0, geo.size.width * min(used, 100) / 100))
            }
        }
        .frame(height: height)
    }
}

// MARK: Panel

struct AIUsagePanel: View {
    @ObservedObject private var store = AIUsageStore.shared
    @ObservedObject private var history = AIHistoryStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "gauge.with.dots.needle.67percent").foregroundStyle(Color.dockAccent)
                Text("AI usage").dockFont(.headline)
                Spacer()
                if store.loading { ProgressView().controlSize(.small) }
                Button {
                    if history.showingHistory { history.refresh(force: true) } else { store.retry(); store.refreshTokens() }
                } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Refresh")
                    .disabled(history.showingHistory ? history.scanning : store.loading)
            }
            Picker("Show", selection: $history.showingHistory) {
                Text("Limits").tag(false)
                Text("History").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if history.showingHistory {
                AIHistoryView()
            } else {
                limits
            }
            Divider()
            HStack {
                Button("Settings…") {
                    WidgetPanelController.shared.close()
                    (NSApp.delegate as? AppDelegate)?.showSettings(.agents)
                }
                Spacer()
                if !history.showingHistory, let updated = store.updated {
                    Text("Read at \(updated.formatted(date: .omitted, time: .shortened))")
                        .dockFont(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 360)
        .onAppear { store.attach(panel: true) }
        .onDisappear { store.detach(panel: true) }
    }

    @ViewBuilder
    private var limits: some View {
        if store.enabled.isEmpty { AIProviderChooser() }
        // With many providers the cards go past the screen: then they scroll.
        ViewThatFits(in: .vertical) {
            cards
            ScrollView { cards }
        }
        .frame(maxHeight: cardsHeight)
        .fixedSize(horizontal: false, vertical: true)
        let missing = store.enabled.filter { store.signedOut.contains($0) }
        if !missing.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text("Not signed in on this Mac").dockFont(.caption).foregroundStyle(.secondary)
                if missing.count <= 2 {
                    ForEach(missing) { provider in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: provider.symbol).foregroundStyle(provider.color).frame(width: 14)
                            Text(provider.title).dockFont(.callout.weight(.medium))
                            Text(provider.signInHint).dockFont(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                } else {
                    // Many: just the names, and what remains to be done appears on mouse hover.
                    Text(missing.map(\.title).joined(separator: ", "))
                        .dockFont(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(missing.map { "\($0.title): \($0.signInHint)" }.joined(separator: "\n"))
                }
            }
        }
        if store.showTokens {
            Divider()
            tokens
        }
    }

    private var cards: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(store.enabled.filter { !store.signedOut.contains($0) }) { provider in
                AIProviderCard(provider: provider, usage: store.usage[provider], problem: store.problems[provider])
            }
        }
    }

    /// Height left for the cards on the screen the panel came from (the rest of the panel and the dock take
    /// about 420 pt).
    private var cardsHeight: CGFloat {
        let screen = WidgetPanelController.shared.screen ?? NSScreen.main
        return max(220, (screen?.visibleFrame.height ?? 900) - 420)
    }

    private var tokens: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Today's tokens on this Mac").dockFont(.caption).foregroundStyle(.secondary)
            if store.tokensLoaded {
                tokenRow(.claude, "Claude Code", store.claudeTokens, unit: String(localized: "replies"))
                tokenRow(.codex, "Codex", store.codexTokens, unit: String(localized: "sessions"))
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }

    private func tokenRow(_ provider: AIProvider, _ title: String, _ count: AITokenCount, unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: provider.symbol).foregroundStyle(provider.color).frame(width: 14)
            Text(title).dockFont(.callout)
            Spacer()
            if count.total == 0 {
                Text("nothing today").dockFont(.callout).foregroundStyle(.secondary)
            } else {
                Text("\(count.messages) \(unit) · output \(AIFormat.tokens(count.output))")
                    .dockFont(.caption)
                    .foregroundStyle(.secondary)
                Text(AIFormat.tokens(count.total))
                    .dockFont(.callout.weight(.semibold))
                    .monospacedDigit()
            }
        }
    }
}

private struct AIProviderCard: View {
    let provider: AIProvider
    let usage: AIProviderUsage?
    let problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: provider.symbol).foregroundStyle(provider.color)
                Text(provider.title).dockFont(.callout.weight(.semibold))
                if let plan = usage?.plan {
                    Text(plan)
                        .dockFont(.caption2.weight(.medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(provider.color.opacity(0.18)))
                }
                Spacer()
            }
            if let usage {
                ForEach(usage.windows) { window in windowRow(window) }
                if let note = usage.note {
                    Text(note).dockFont(.caption).foregroundStyle(.secondary)
                }
            } else if problem == nil {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .dockFont(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private func windowRow(_ window: AIUsageWindow) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label).dockFont(.callout)
                Spacer()
                if window.id == "credits" {
                    Text(window.detail ?? "").dockFont(.callout.weight(.semibold))
                } else {
                    Text(AIFormat.percent(window.used))
                        .dockFont(.callout.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(AIFormat.tint(window.used))
                }
            }
            if window.id != "credits" {
                AIUsageBar(used: window.used, tint: provider.color, height: 6)
                let details = [window.detail, window.resetsAt.map { AIFormat.reset($0) }].compactMap { $0 }
                if !details.isEmpty {
                    Text(details.joined(separator: " · ")).dockFont(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// The first use: nothing is read until a provider is picked here or in Settings.
struct AIProviderChooser: View {
    @ObservedObject private var store = AIUsageStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Pick what to follow. MeuDock then reads that tool's sign-in on this Mac and asks its service for your limits.")
                .dockFont(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                      alignment: .leading, spacing: 4) {
                ForEach(AIProvider.allCases) { provider in
                    Button { store.setEnabled(provider, true) } label: {
                        Label(provider.title, systemImage: provider.symbol)
                    }
                    .controlSize(.small)
                }
            }
        }
    }
}

// MARK: Settings

struct AIUsageSettingsSection: View {
    @ObservedObject private var store = AIUsageStore.shared

    var body: some View {
        Section("AI usage") {
            ForEach(AIProvider.allCases) { provider in
                Toggle(isOn: Binding(get: { store.enabled.contains(provider) }, set: { store.setEnabled(provider, $0) })) {
                    Label(provider.title, systemImage: provider.symbol)
                }
            }
            ZaiKeyRow()
            Picker("Provider for the limit widgets", selection: $store.widgetProvider) {
                Text("Automatic (the tightest)").tag(AIProvider?.none)
                ForEach(AIProvider.allCases) { Text($0.title).tag(AIProvider?.some($0)) }
            }
            Picker("Ring limit", selection: $store.widgetPeriod) {
                Text("5 h session").tag("session")
                Text("Week").tag("week")
            }
            Picker("Refresh every", selection: $store.interval) {
                ForEach(AIUsageStore.intervals, id: \.self) { Text("\($0) min").tag($0) }
            }
            Picker("Alert above", selection: $store.alertPercent) {
                ForEach(AIUsageStore.alertOptions, id: \.self) { value in
                    Text(value == 0 ? "Don't alert" : "\(value)%").tag(value)
                }
            }
            Toggle("Show today's tokens (Claude Code and Codex logs)", isOn: $store.showTokens)
            Text("The numbers come from the same requests the apps make, with the sign-in they already keep on this Mac: Claude Code (Keychain; macOS asks once), Codex (`~/.codex/auth.json`), Cursor (the app’s database), Copilot (the GitHub pane token or gh), Grok (`~/.grok/auth.json`), Cline (`~/.cline`), OpenCode (its auth.json) and Antigravity (agy itself, via `agy usage`). MeuDock only stores the Z.ai key, in the Keychain, if you paste one here. Offline, Codex shows the last snapshot saved in its sessions.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
