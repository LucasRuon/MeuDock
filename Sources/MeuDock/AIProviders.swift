import AppKit
import Security
import SwiftUI

// Grok, Cline, Z.ai, OpenCode and Antigravity (F10.10.1). Each reader uses the credential the app already
// keeps on this Mac, only sends it to that credential's own service and renews no token.
//
// Testing without an account: with `MEUDOCK_DEBUG`, `MEUDOCK_AI_HOME=/folder` replaces the user folder
// where the credentials are (and ignores the Keychain and environment variables),
// `MEUDOCK_AI_SERVER=http://127.0.0.1:<port>` sends requests to a local server and `MEUDOCK_AGY=/script`
// replaces `agy`.

/// Doesn't follow redirects: the request carries the user's key.
private final class AINoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension AIUsageAPI {
    private static let strictSession = URLSession(configuration: .ephemeral, delegate: AINoRedirect(), delegateQueue: nil)

    private static func debugValue(_ name: String) -> String? {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MEUDOCK_DEBUG"] != nil else { return nil }
        return environment[name].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// User folder for the new providers' credentials.
    private static var credentialHome: URL { debugValue("MEUDOCK_AI_HOME").map { URL(fileURLWithPath: $0) } ?? home }

    /// In the test folder, the real environment and Keychain are left out.
    private static func environment(_ names: String...) -> String? {
        guard debugValue("MEUDOCK_AI_HOME") == nil else { return nil }
        for name in names {
            if let value = ProcessInfo.processInfo.environment[name]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty { return value }
        }
        return nil
    }

    private static func object(_ path: String) -> [String: Any]? {
        guard let data = try? Data(contentsOf: credentialHome.appendingPathComponent(path)) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func text(_ value: Any?) -> String? {
        guard let value = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func fetch(_ address: String, key: String, extra: [String: String] = [:]) async throws -> [String: Any] {
        var url = URL(string: address)!
        if let server = debugValue("MEUDOCK_AI_SERVER"), let local = URL(string: server), local.host == "127.0.0.1",
           var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.scheme = local.scheme; parts.host = local.host; parts.port = local.port
            url = parts.url!
        }
        var headers = ["Authorization": "Bearer \(key)", "User-Agent": "MeuDock"]
        for (name, value) in extra { headers[name] = value }
        guard let root = try await get(url, headers: headers, session: strictSession) as? [String: Any] else { throw AIUsageError.badResponse }
        return root
    }

    /// Someone using a key has no "expired login": what the service refused was the key.
    private static let keyRejected = String(localized: "The service rejected the key.")

    private static func snapshot(_ provider: AIProvider, plan: String? = nil, windows: [AIUsageWindow]) throws -> AIProviderUsage {
        guard !windows.isEmpty else { throw AIUsageError.notAvailable(String(localized: "The account reported no limits.")) }
        return AIProviderUsage(provider: provider, plan: plan, windows: windows, fetched: Date())
    }

    private static func clamp(_ value: Double) -> Double { value.isFinite ? min(100, max(0, value)) : 0 }

    // MARK: Grok

    static func grok() async throws -> AIProviderUsage {
        let path = environment("GROK_HOME").map { URL(fileURLWithPath: $0).appendingPathComponent("auth.json") }
            ?? credentialHome.appendingPathComponent(".grok/auth.json")
        guard let data = try? Data(contentsOf: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AIUsageError.noCredentials }
        // One entry per issuer; the one not yet expired counts.
        let entries = json.keys.sorted().compactMap { json[$0] as? [String: Any] }.filter { text($0["key"]) != nil }
        guard !entries.isEmpty else { throw AIUsageError.noCredentials }
        guard let token = entries.first(where: { date($0["expires_at"]).map { $0 > Date() } ?? true }).flatMap({ text($0["key"]) })
        else { throw AIUsageError.expired }
        let root = try await fetch("https://cli-chat-proxy.grok.com/v1/billing?format=credits", key: token,
                                   extra: ["x-xai-token-auth": "xai-grok-cli"])
        return try grokUsage(root)
    }

    static func grokUsage(_ root: [String: Any]) throws -> AIProviderUsage {
        guard let config = root["config"] as? [String: Any] else { throw AIUsageError.badResponse }
        var used = number(config["creditUsagePercent"])
        if used == nil, let cap = number((config["onDemandCap"] as? [String: Any])?["val"]), cap > 0,
           let spent = number((config["onDemandUsed"] as? [String: Any])?["val"]) {
            used = spent / cap * 100
        }
        let plan = text(config["subscriptionTier"] ?? root["subscriptionTier"])
        // No number isn't 0%: it just says it didn't come.
        guard let used else {
            return AIProviderUsage(provider: .grok, plan: plan, windows: [], fetched: Date(),
                                   note: String(localized: "Grok didn’t report usage for this period."))
        }
        let period = config["currentPeriod"] as? [String: Any]
        let start = date(period?["start"] ?? config["billingPeriodStart"])
        let end = date(period?["end"] ?? config["billingPeriodEnd"])
        let length = start.flatMap { start in end.map { $0.timeIntervalSince(start) } }
        return try snapshot(.grok, plan: plan, windows: [
            AIUsageWindow(id: "credits_period", label: AIFormat.windowLabel(seconds: length), used: clamp(used), resetsAt: end),
        ])
    }

    // MARK: Cline (ClinePass)

    static func cline() async throws -> AIProviderUsage {
        var key = environment("CLINE_API_KEY", "CLINEPASS_API_KEY")
        if key == nil {
            let settings = ((object(".cline/data/settings/providers.json")?["providers"] as? [String: Any])?["cline"]
                            as? [String: Any])?["settings"] as? [String: Any]
            let auth = settings?["auth"] as? [String: Any]
            if let access = text(auth?["accessToken"]) {
                key = access.hasPrefix("workos:") ? access : "workos:\(access)"
            } else {
                key = text(settings?["apiKey"]) ?? text(auth?["apiKey"])
            }
        }
        guard let key else { throw AIUsageError.noCredentials }
        return try clineUsage(await fetch("https://api.cline.bot/api/v1/users/me/plan/usage-limits", key: key))
    }

    static func clineUsage(_ root: [String: Any]) throws -> AIProviderUsage {
        guard root["success"] as? Bool == true, let data = root["data"] as? [String: Any],
              let limits = data["limits"] as? [[String: Any]] else { throw AIUsageError.badResponse }
        let names = [("five_hour", String(localized: "5 h session")), ("weekly", String(localized: "Week")), ("monthly", String(localized: "Month"))]
        let windows: [AIUsageWindow] = names.compactMap { type, label in
            guard let limit = limits.first(where: { $0["type"] as? String == type }), let used = number(limit["percentUsed"]) else { return nil }
            return AIUsageWindow(id: type, label: label, used: clamp(used), resetsAt: date(limit["resetsAt"]))
        }
        return try snapshot(.cline, plan: "ClinePass", windows: windows)
    }

    // MARK: Z.ai

    /// Key and address: the one in MeuDock's Keychain, the environment's or the one OpenCode keeps. Each
    /// one only goes to its own service (Z.ai or BigModel, from China).
    private static func zaiCredential() -> (key: String, host: String)? {
        let global = "https://api.z.ai", china = "https://open.bigmodel.cn"
        if debugValue("MEUDOCK_AI_HOME") == nil, let key = ZaiKeychain.read() { return (key, global) }
        if let key = environment("Z_AI_API_KEY", "ZAI_API_KEY") { return (key, global) }
        if let key = environment("BIGMODEL_API_KEY", "ZHIPUAI_API_KEY") { return (key, china) }
        let auth = object(".local/share/opencode/auth.json")
        for (name, host) in [("zai-coding-plan", global), ("zai", global), ("zhipuai-coding-plan", china), ("zhipuai", china)] {
            if let key = text((auth?[name] as? [String: Any])?["key"]) { return (key, host) }
        }
        return nil
    }

    static func zai() async throws -> AIProviderUsage {
        guard let credential = zaiCredential() else { throw AIUsageError.noCredentials }
        let root: [String: Any]
        do {
            root = try await fetch(credential.host + "/api/monitor/usage/quota/limit", key: credential.key)
        } catch AIUsageError.expired {
            throw AIUsageError.notAvailable(keyRejected)
        }
        return try zaiUsage(root)
    }

    static func zaiUsage(_ root: [String: Any]) throws -> AIProviderUsage {
        guard root["success"] as? Bool == true, let data = root["data"] as? [String: Any],
              let limits = data["limits"] as? [[String: Any]] else {
            // Z.ai responds 200 with the error inside.
            if number(root["code"]) == 401 { throw AIUsageError.notAvailable(keyRejected) }
            throw AIUsageError.badResponse
        }
        // Window unit: 1 day, 3 hour, 5 minute, 6 week.
        let units: [Int: Double] = [1: 86400, 3: 3600, 5: 60, 6: 604_800]
        var windows: [AIUsageWindow] = []
        for limit in limits {
            guard let type = limit["type"] as? String, ["TOKENS_LIMIT", "CREDIT_LIMIT", "TIME_LIMIT"].contains(type) else { continue }
            let total = number(limit["usage"]) ?? 0
            let current = number(limit["currentValue"])
            let remaining = number(limit["remaining"])
            var spent: Double?
            if total > 0 { spent = remaining.map { max(total - $0, current ?? 0) } ?? current }
            guard let used = spent.map({ $0 / total * 100 }) ?? number(limit["percentage"]) else { continue }
            let unit = number(limit["unit"]).flatMap { units[Int(exactly: $0) ?? 0] }
            let seconds = unit.flatMap { unit in number(limit["number"]).map { $0 * unit } }
            let tools = type == "TIME_LIMIT"
            var id = "\(type)-\(windows.count)"
            if let seconds { id = "\(type)-\(seconds)" }
            guard !windows.contains(where: { $0.id == id }) else { continue }
            var detail: String?
            if tools, total > 0, let spent, let spentInt = Int(exactly: spent.rounded()), let totalInt = Int(exactly: total.rounded()) {
                detail = String(localized: "\(spentInt) of \(totalInt)")
            }
            windows.append(AIUsageWindow(id: id, label: tools ? String(localized: "Tools (MCP)") : AIFormat.windowLabel(seconds: seconds),
                                         used: clamp(used), resetsAt: date(limit["nextResetTime"]), detail: detail))
        }
        let plan = ["planName", "plan", "plan_type", "packageName", "level"].lazy.compactMap { text(data[$0]) }.first
        return try snapshot(.zai, plan: plan.map(AIFormat.planName), windows: windows)
    }

    // MARK: OpenCode (Go subscription)

    static func openCode() async throws -> AIProviderUsage {
        let auth = object(".local/share/opencode/auth.json")
        let saved = ["opencode-go", "opencode"].lazy.compactMap { text((auth?[$0] as? [String: Any])?["key"]) }.first
        guard let key = environment("OPENCODE_GO_API_KEY", "OPENCODE_API_KEY") ?? saved else { throw AIUsageError.noCredentials }
        let root: [String: Any]
        do {
            root = try await fetch("https://opencode.ai/zen/go/v1/usage", key: key)
        } catch AIUsageError.expired {
            throw AIUsageError.notAvailable(keyRejected)
        } catch AIUsageError.http(404) {
            throw AIUsageError.notAvailable(String(localized: "This account doesn’t have OpenCode Go."))
        }
        return try openCodeUsage(root)
    }

    static func openCodeUsage(_ root: [String: Any]) throws -> AIProviderUsage {
        guard let usage = root["usage"] as? [String: Any] else { throw AIUsageError.badResponse }
        let names = [("rolling", String(localized: "5 h session")), ("weekly", String(localized: "Week")), ("monthly", String(localized: "Month"))]
        let windows: [AIUsageWindow] = names.compactMap { name, label in
            guard let window = usage[name] as? [String: Any],
                  let used = ["percent", "usagePercent", "usage_percent", "percentUsed", "used_percent"].lazy.compactMap({ number(window[$0]) }).first
            else { return nil }
            let after = ["resetInSec", "resetInSeconds", "reset_in_sec"].lazy.compactMap { number(window[$0]) }.first
            let resets = after.map { Date().addingTimeInterval($0) } ?? date(window["resetsAt"] ?? window["resetAt"])
            return AIUsageWindow(id: name, label: label, used: clamp(used), resetsAt: resets)
        }
        return try snapshot(.opencode, plan: "Go", windows: windows)
    }

    // MARK: Antigravity

    /// `agy usage --json` is the path Google documents: agy itself reads its login, without
    /// MeuDock touching any credential or internal server.
    static func antigravity() async throws -> AIProviderUsage {
        let candidates = debugValue("MEUDOCK_AGY").map { [$0] }
            ?? [home.appendingPathComponent(".local/bin/agy").path, "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
        guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { throw AIUsageError.noCredentials }
        return try antigravityUsage(await runAgy(path))
    }

    static func antigravityUsage(_ output: Data) throws -> AIProviderUsage {
        guard let root = try? JSONSerialization.jsonObject(with: output) as? [String: Any] else { throw AIUsageError.badResponse }
        let data = (root["command"] as? [String: Any])?["data"] as? [String: Any] ?? root
        guard let groups = data["groups"] as? [[String: Any]] else {
            throw AIUsageError.notAvailable(String(localized: "agy didn’t report usage; open agy and sign in."))
        }
        var windows: [AIUsageWindow] = []
        for group in groups {
            let name = shortGroup(text(group["name"] ?? group["displayName"]) ?? "")
            for bucket in group["buckets"] as? [[String: Any]] ?? [] {
                // Turned off (e.g. the 5 h window with the week used up) or with no number isn't 0%.
                guard bucket["disabled"] as? Bool != true,
                      let left = number(bucket["remaining_fraction"] ?? bucket["remainingFraction"]) else { continue }
                let window = text(bucket["window"]) ?? ""
                let label = window == "weekly" ? String(localized: "Week") : window == "5h" ? String(localized: "5 h session")
                    : text(bucket["name"]) ?? window
                let resets = date(bucket["reset_time"] ?? bucket["resetTime"]).flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
                windows.append(AIUsageWindow(id: text(bucket["id"] ?? bucket["bucketId"]) ?? "\(name)-\(window)",
                                             label: [name, label].filter { !$0.isEmpty }.joined(separator: " · "),
                                             used: clamp((1 - left) * 100), resetsAt: resets))
            }
        }
        return try snapshot(.antigravity, windows: windows)
    }

    /// "Gemini Models" → "Gemini"; "Claude and GPT models" → "Claude and GPT".
    private static func shortGroup(_ name: String) -> String {
        name.replacingOccurrences(of: " models", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: " and ", with: String(localized: " and "))
    }

    /// One run at a time: they all use the same folder and the same output file.
    private static let agyQueue = DispatchQueue(label: "MeuDock.agy", qos: .utility)

    private static func runAgy(_ path: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            agyQueue.async {
                continuation.resume(with: Result { try agyOutput(path) })
            }
        }
    }

    /// Blocks the caller's queue. No input, no automatic update, no opening a browser, and
    /// with a time limit; the output goes to a file, which a grandchild process can't keep held open.
    private static func agyOutput(_ path: String) throws -> Data {
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent("MeuDock-agy-\(ProcessInfo.processInfo.processIdentifier)")
        try files.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // With no login, agy could call `open`: this one opens nothing.
        let guardOpen = work.appendingPathComponent("open")
        if !files.fileExists(atPath: guardOpen.path) { try files.createSymbolicLink(atPath: guardOpen.path, withDestinationPath: "/usr/bin/false") }
        let output = work.appendingPathComponent("usage.json")
        _ = files.createFile(atPath: output.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close(); try? files.removeItem(at: output) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["usage", "--json"]
        process.currentDirectoryURL = work
        var environment = ProcessInfo.processInfo.environment
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        environment["BROWSER"] = "/usr/bin/false"
        environment["PATH"] = "\(work.path):/usr/bin:/bin"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        if done.wait(timeout: .now() + 45) == .timedOut {
            process.terminate()
            if done.wait(timeout: .now() + 3) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            throw AIUsageError.notAvailable(String(localized: "agy took too long to answer."))
        }
        let reader = try FileHandle(forReadingFrom: output)
        defer { try? reader.close() }
        let data = (try reader.read(upToCount: 1 << 20)) ?? Data()
        guard !data.isEmpty else { throw AIUsageError.notAvailable(String(localized: "agy didn’t report usage; open agy and sign in.")) }
        return data
    }
}

// MARK: Z.ai key

/// Z.ai has no app that keeps the login: the key is pasted into Settings and stays in the Keychain.
enum ZaiKeychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.lucasruon.MeuDock.zai",
        kSecAttrAccount as String: "apiKey",
    ]

    static var exists: Bool { SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess }

    static func read() -> String? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    static func save(_ key: String) -> Bool {
        delete()
        var item = query
        item[kSecAttrLabel as String] = "MeuDock — Z.ai key"
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        item[kSecValueData as String] = Data(key.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete() { SecItemDelete(query as CFDictionary) }
}

struct ZaiKeyRow: View {
    @State private var draft = ""
    @State private var saved = ZaiKeychain.exists
    @State private var failed = false

    var body: some View {
        LabeledContent("Z.ai key") {
            if saved {
                Text("In the Keychain").foregroundStyle(.secondary)
                Button("Delete") {
                    ZaiKeychain.delete()
                    saved = ZaiKeychain.exists
                    AIUsageStore.shared.retry()
                }
            } else {
                SecureField("Z.ai key", text: $draft, prompt: Text("Paste the key"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .onSubmit(save)
                Button(String(localized: "Save (secret)", defaultValue: "Save"), action: save)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        if failed {
            Text("Couldn't save to the Keychain.").font(.caption).foregroundStyle(.red)
        }
    }

    private func save() {
        let key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        failed = !ZaiKeychain.save(key)
        saved = !failed
        if saved { draft = ""; AIUsageStore.shared.retry() }
    }
}
