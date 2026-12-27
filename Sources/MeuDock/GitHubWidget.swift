import AppKit
import Security
import SwiftUI

// GitHub in the dock (F5.2): the contribution grid for the last year and the GitHub Actions runs
// of chosen repositories. Without a token, contributions come from the public profile page and only
// public repositories show runs (60 requests per hour); with a token (stored in the Keychain),
// contributions come from the GraphQL API and private repositories also appear.

// MARK: Token in the Keychain

enum GitHubKeychain {
    static let service = "com.lucasruon.MeuDock.github"
    private static let account = "token"

    static func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let token = String(data: data, encoding: .utf8), !token.isEmpty else { return nil }
        return token
    }

    @discardableResult
    static func save(_ token: String) -> Bool {
        delete()
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: "MeuDock — GitHub token",
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: Data(token.utf8),
        ]
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: Data

/// A day in the grid: date "yyyy-mm-dd" (in GitHub's time zone), contribution count and shade (0 to 4).
struct GitHubDay: Codable, Equatable, Hashable {
    var date: String
    var count: Int
    var level: Int
}

struct GitHubContributions: Codable, Equatable {
    var user: String
    var fetched: Date
    var days: [GitHubDay]
    /// Came from the API with a token (counts private ones, if the profile allows) or from the public page.
    var viaAPI: Bool

    var total: Int { days.reduce(0) { $0 + $1.count } }
    var today: GitHubDay? { days.last }

    /// Columns from Sunday to Saturday; the first may start in the middle of the week.
    var weeks: [[GitHubDay?]] {
        var result: [[GitHubDay?]] = []
        var week: [GitHubDay?] = []
        for day in days {
            let weekday = GitHubDate.weekday(day.date)
            if weekday == 0 && !week.isEmpty {
                result.append(week + Array(repeating: nil, count: max(0, 7 - week.count)))
                week = []
            }
            if week.isEmpty && weekday > 0 { week = Array(repeating: nil, count: weekday) }
            week.append(day)
        }
        if !week.isEmpty { result.append(week + Array(repeating: nil, count: max(0, 7 - week.count))) }
        return result
    }

    /// Consecutive days with contributions up to today (nothing yet today does not break the streak).
    var currentStreak: Int {
        var list = days[...]
        if list.last?.count == 0 { list = list.dropLast() }
        var streak = 0
        for day in list.reversed() {
            guard day.count > 0 else { break }
            streak += 1
        }
        return streak
    }

    var longestStreak: Int {
        var best = 0, run = 0
        for day in days {
            run = day.count > 0 ? run + 1 : 0
            best = max(best, run)
        }
        return best
    }

    var bestDay: GitHubDay? { days.max { $0.count < $1.count }.flatMap { $0.count > 0 ? $0 : nil } }
    var activeDays: Int { days.filter { $0.count > 0 }.count }
}

enum GitHubDate {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private static let parser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func date(_ text: String) -> Date? { parser.date(from: text) }
    static func text(_ date: Date) -> String { parser.string(from: date) }
    /// 0 = Sunday.
    static func weekday(_ text: String) -> Int {
        guard let date = date(text) else { return 0 }
        return calendar.component(.weekday, from: date) - 1
    }
    static func month(_ text: String) -> Int {
        guard let date = date(text) else { return 0 }
        return calendar.component(.month, from: date)
    }
    static func day(_ text: String) -> Int {
        guard let date = date(text) else { return 0 }
        return calendar.component(.day, from: date)
    }

    static func long(_ text: String) -> String {
        guard let date = date(text) else { return text }
        var style = Date.FormatStyle(date: .long, time: .omitted)
        style.timeZone = calendar.timeZone
        return date.formatted(style.locale(L10n.locale))
    }

    static func monthName(_ month: Int) -> String {
        var local = calendar
        local.locale = L10n.locale
        return local.shortStandaloneMonthSymbols[(month - 1 + 12) % 12].lowercased().replacingOccurrences(of: ".", with: "")
    }
}

/// One Actions workflow run.
struct GitHubRun: Codable, Equatable, Identifiable {
    var id: Int
    var repo: String
    var number: Int
    var workflow: String
    var title: String
    var branch: String
    var event: String
    var status: String
    var conclusion: String?
    var actor: String
    var created: Date
    var updated: Date
    var started: Date?
    var url: String

    enum State { case success, failure, cancelled, skipped, running, queued, approval, other }

    var state: State {
        switch status {
        case "completed":
            switch conclusion {
            case "success": return .success
            case "failure", "timed_out", "startup_failure": return .failure
            case "cancelled": return .cancelled
            case "skipped", "neutral", "stale": return .skipped
            case "action_required": return .approval
            default: return .other
            }
        case "in_progress": return .running
        case "queued", "waiting", "pending", "requested": return .queued
        default: return .other
        }
    }

    var isActive: Bool { state == .running || state == .queued }

    /// How long it took (finished) or how long it has been running.
    func duration(now: Date = Date()) -> TimeInterval {
        let start = started ?? created
        return max(0, (isActive ? now : updated).timeIntervalSince(start))
    }
}

extension GitHubRun.State {
    var symbol: String {
        switch self {
        case .success: return "checkmark.circle.fill"
        case .failure: return "xmark.circle.fill"
        case .cancelled: return "slash.circle.fill"
        case .skipped: return "minus.circle.fill"
        case .running: return "arrow.triangle.2.circlepath.circle.fill"
        case .queued: return "clock.fill"
        case .approval: return "hand.raised.circle.fill"
        case .other: return "questionmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .success: return .green
        case .failure: return .red
        case .running, .queued: return .orange
        case .approval: return .yellow
        case .cancelled, .skipped, .other: return .secondary
        }
    }

    var title: String {
        switch self {
        case .success: return String(localized: "Passed")
        case .failure: return String(localized: "Failed")
        case .cancelled: return String(localized: "Cancelled")
        case .skipped: return String(localized: "Skipped")
        case .running: return String(localized: "Running")
        case .queued: return String(localized: "Queued")
        case .approval: return String(localized: "Needs approval")
        case .other: return "—"
        }
    }

    /// Order for the face: what needs attention first.
    var urgency: Int {
        switch self {
        case .failure: return 5
        case .running: return 4
        case .queued, .approval: return 3
        case .success: return 2
        case .cancelled, .skipped: return 1
        case .other: return 0
        }
    }
}

struct GitHubRepoRuns: Codable, Equatable {
    var repo: String
    var runs: [GitHubRun]
    var fetched: Date?
    var error: String?
    var etag: String?
}

// MARK: API

enum GitHubAPI {
    enum Failure: Error, Equatable {
        case notFound, unauthorized, rateLimited(Date?), network, unreadable

        var message: String {
            switch self {
            case .notFound: return String(localized: "Not found. If it's private, a token is needed.")
            case .unauthorized: return String(localized: "The token was rejected (expired or without permission).")
            case .rateLimited(let reset):
                if let reset { return String(localized: "GitHub rate limit; back at ") + reset.formatted(.dateTime.hour().minute()) + "." }
                return String(localized: "GitHub rate limit. Try again shortly.")
            case .network: return String(localized: "Can't reach GitHub.")
            case .unreadable: return String(localized: "Couldn't read GitHub's response.")
            }
        }
    }

    /// "@someone", "github.com/someone" or "https://github.com/someone/" become "someone".
    static func normalizedUsername(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "www.", "github.com/", "@"] where value.lowercased().hasPrefix(prefix) {
            value = String(value.dropFirst(prefix.count))
        }
        value = value.split(separator: "/").first.map(String.init) ?? ""
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
        guard !value.isEmpty, value.count <= 39, value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return "" }
        return value
    }

    /// "owner/repo", the repository URL or the git address become "owner/repo".
    static func normalizedRepo(_ text: String) -> String? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("git@github.com:") { value = String(value.dropFirst("git@github.com:".count)) }
        for prefix in ["https://", "http://", "www.", "github.com/"] where value.lowercased().hasPrefix(prefix) {
            value = String(value.dropFirst(prefix.count))
        }
        if value.hasSuffix(".git") { value = String(value.dropLast(4)) }
        let parts = value.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let owner = parts[0], name = parts[1]
        guard !owner.isEmpty, !name.isEmpty, ![owner, name].contains(where: { $0 == "." || $0 == ".." }),
              (owner + name).unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return owner + "/" + name
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    private static func request(_ url: URL, token: String?) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("MeuDock", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        return request
    }

    private static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch { throw Failure.network }
        guard let http = response as? HTTPURLResponse else { throw Failure.unreadable }
        switch http.statusCode {
        case 200 ..< 300, 304: return (data, http)
        case 401: throw Failure.unauthorized
        case 404: throw Failure.notFound
        case 403, 429:
            if http.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0" || http.statusCode == 429 {
                let reset = http.value(forHTTPHeaderField: "x-ratelimit-reset").flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) }
                throw Failure.rateLimited(reset)
            }
            throw request.value(forHTTPHeaderField: "Authorization") == nil ? Failure.notFound : Failure.unauthorized
        default: throw Failure.unreadable
        }
    }

    /// Login of the token's account (used to check the token and fill in the user).
    static func viewer(token: String) async throws -> String {
        struct User: Decodable { let login: String }
        let (data, _) = try await send(request(URL(string: "https://api.github.com/user")!, token: token))
        guard let user = try? JSONDecoder().decode(User.self, from: data) else { throw Failure.unreadable }
        return user.login
    }

    /// Contributions for the last year: from the API with a token, otherwise from the public profile page.
    static func contributions(user: String, token: String?) async throws -> GitHubContributions {
        if let token {
            do {
                let days = try await contributionsAPI(user: user, token: token)
                return GitHubContributions(user: user, fetched: Date(), days: days, viaAPI: true)
            } catch Failure.notFound {
                throw Failure.notFound
            } catch {
                NSLog("MeuDock: GitHub GraphQL failed (\(error)); trying the public page")
            }
        }
        let days = try await contributionsPage(user: user)
        return GitHubContributions(user: user, fetched: Date(), days: days, viaAPI: false)
    }

    private static func contributionsAPI(user: String, token: String) async throws -> [GitHubDay] {
        struct Response: Decodable {
            struct DataPart: Decodable { let user: UserPart? }
            struct UserPart: Decodable { let contributionsCollection: Collection }
            struct Collection: Decodable { let contributionCalendar: Calendar }
            struct Calendar: Decodable { let weeks: [Week] }
            struct Week: Decodable { let contributionDays: [Day] }
            struct Day: Decodable { let date: String; let contributionCount: Int; let contributionLevel: String }
            let data: DataPart?
        }
        let query = """
        query($login: String!) { user(login: $login) { contributionsCollection { contributionCalendar {
          weeks { contributionDays { date contributionCount contributionLevel } } } } } }
        """
        var request = request(URL(string: "https://api.github.com/graphql")!, token: token)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": ["login": user]])
        let (data, _) = try await send(request)
        guard let response = try? JSONDecoder().decode(Response.self, from: data), let part = response.data else {
            throw Failure.unreadable
        }
        guard let found = part.user else { throw Failure.notFound }
        let levels = ["NONE": 0, "FIRST_QUARTILE": 1, "SECOND_QUARTILE": 2, "THIRD_QUARTILE": 3, "FOURTH_QUARTILE": 4]
        let days = found.contributionsCollection.contributionCalendar.weeks.flatMap(\.contributionDays).map {
            GitHubDay(date: $0.date, count: $0.contributionCount, level: levels[$0.contributionLevel] ?? 0)
        }
        guard !days.isEmpty else { throw Failure.unreadable }
        return days.sorted { $0.date < $1.date }
    }

    /// Reads the grid from the public page: each day is a cell with date, shade and an id; the number of
    /// contributions is in the text of the tooltip tied to that id.
    private static func contributionsPage(user: String) async throws -> [GitHubDay] {
        guard let url = URL(string: "https://github.com/users/\(user)/contributions") else { throw Failure.notFound }
        var request = URLRequest(url: url)
        request.setValue("MeuDock", forHTTPHeaderField: "User-Agent")
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        let (data, _) = try await send(request)
        guard let html = String(data: data, encoding: .utf8) else { throw Failure.unreadable }
        let days = parsePage(html)
        guard !days.isEmpty else { throw Failure.unreadable }
        return days
    }

    static func parsePage(_ html: String) -> [GitHubDay] {
        func attribute(_ name: String, in tag: Substring) -> String? {
            guard let range = tag.range(of: " \(name)=\"") else { return nil }
            let rest = tag[range.upperBound...]
            guard let end = rest.firstIndex(of: "\"") else { return nil }
            return String(rest[..<end])
        }
        // Tooltips: for="id" → text.
        var counts: [String: Int] = [:]
        var cursor = html.startIndex
        while let open = html.range(of: "<tool-tip", range: cursor ..< html.endIndex) {
            guard let close = html.range(of: ">", range: open.upperBound ..< html.endIndex),
                  let end = html.range(of: "</tool-tip>", range: close.upperBound ..< html.endIndex) else { break }
            let tag = html[open.lowerBound ..< close.upperBound]
            let text = html[close.upperBound ..< end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if let target = attribute("for", in: tag) {
                let digits = text.prefix { $0.isNumber || $0 == "," || $0 == "." }.filter(\.isNumber)
                counts[target] = Int(digits) ?? 0
            }
            cursor = end.upperBound
        }
        var days: [GitHubDay] = []
        cursor = html.startIndex
        while let open = html.range(of: "<td", range: cursor ..< html.endIndex) {
            guard let close = html.range(of: ">", range: open.upperBound ..< html.endIndex) else { break }
            let tag = html[open.lowerBound ..< close.upperBound]
            cursor = close.upperBound
            guard tag.contains("ContributionCalendar-day"), let date = attribute("data-date", in: tag) else { continue }
            let level = attribute("data-level", in: tag).flatMap(Int.init) ?? 0
            let count = attribute("id", in: tag).flatMap { counts[$0] } ?? (level > 0 ? 1 : 0)
            days.append(GitHubDay(date: date, count: count, level: min(max(level, 0), 4)))
        }
        return days.sorted { $0.date < $1.date }
    }

    /// Latest runs of a repository. With the same `etag`, returns nil (nothing changed and the request
    /// does not count against GitHub's limit).
    static func runs(repo: String, token: String?, etag: String?) async throws -> (runs: [GitHubRun]?, etag: String?) {
        struct Response: Decodable {
            struct Run: Decodable {
                struct Actor: Decodable { let login: String }
                let id: Int
                let name: String?
                let display_title: String?
                let run_number: Int
                let head_branch: String?
                let event: String
                let status: String?
                let conclusion: String?
                let created_at: Date
                let updated_at: Date
                let run_started_at: Date?
                let html_url: String
                let actor: Actor?
            }
            let workflow_runs: [Run]
        }
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/actions/runs?per_page=10") else { throw Failure.notFound }
        var request = request(url, token: token)
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (data, http) = try await send(request)
        let newTag = http.value(forHTTPHeaderField: "ETag")
        if http.statusCode == 304 { return (nil, etag) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let response = try? decoder.decode(Response.self, from: data) else { throw Failure.unreadable }
        let runs = response.workflow_runs.map { run in
            GitHubRun(id: run.id, repo: repo, number: run.run_number, workflow: run.name ?? "Workflow",
                      title: run.display_title ?? run.name ?? "", branch: run.head_branch ?? "", event: run.event,
                      status: run.status ?? "", conclusion: run.conclusion, actor: run.actor?.login ?? "",
                      created: run.created_at, updated: run.updated_at, started: run.run_started_at, url: run.html_url)
        }
        return (runs, newTag)
    }
}

// MARK: State

@MainActor
final class GitHubStore: ObservableObject {
    static let shared = GitHubStore()
    /// With `MEUDOCK_DEBUG_SAMPLE`, sample data and nothing goes to the network.
    static let sample = ProcessInfo.processInfo.environment["MEUDOCK_DEBUG_SAMPLE"] != nil
    static let maxRepos = 8

    @Published private(set) var username: String
    @Published private(set) var repos: [String]
    @Published private(set) var hasToken = false
    @Published private(set) var tokenLogin: String?
    @Published private(set) var contributions: GitHubContributions?
    @Published private(set) var contributionsError: String?
    @Published private(set) var loadingContributions = false
    @Published private(set) var runs: [String: GitHubRepoRuns] = [:]
    @Published private(set) var loadingRuns = false
    @Published var tokenMessage: String?
    @Published var notifyFinished: Bool {
        didSet { UserDefaults.standard.set(notifyFinished, forKey: "githubNotifyFinished") }
    }

    private var token: String?
    private var viewers = 0
    private var panelOpen = false
    private var timer: Timer?
    private var lastRunsFetch = Date.distantPast
    /// Runs seen still running: when they finish, the alert goes out.
    private var watching: Set<Int> = []
    private var started = false

    private init() {
        let defaults = UserDefaults.standard
        username = defaults.string(forKey: "githubUser") ?? ""
        repos = defaults.stringArray(forKey: "githubRepos") ?? []
        notifyFinished = defaults.object(forKey: "githubNotifyFinished") as? Bool ?? true
        if let data = defaults.data(forKey: "githubContributions") {
            contributions = try? JSONDecoder().decode(GitHubContributions.self, from: data)
        }
        if contributions?.user.lowercased() != username.lowercased() { contributions = nil }
        if Self.sample { loadSample() }
    }

    func loadToken() {
        guard !started else { return }
        started = true
        guard !Self.sample else { return }
        token = GitHubKeychain.read()
        hasToken = token != nil
        tokenLogin = UserDefaults.standard.string(forKey: "githubTokenLogin")
    }

    // MARK: Who is watching

    /// Faces and panel report when they appear; with nobody watching, nothing goes to the network.
    func attach(panel: Bool = false) {
        loadToken()
        viewers += 1
        if panel { panelOpen = true }
        if timer == nil {
            let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        tick(force: panel)
    }

    func detach(panel: Bool = false) {
        viewers = max(0, viewers - 1)
        if panel { panelOpen = false }
        if viewers == 0 { timer?.invalidate(); timer = nil }
    }

    /// Run polling interval: shorter with something running or with the panel open; without a token,
    /// longer because of the limit of 60 requests per hour.
    private var runsInterval: TimeInterval {
        let active = runs.values.contains { $0.runs.contains(where: \.isActive) }
        if !hasToken { return active || panelOpen ? 120 : 300 }
        if active { return 15 }
        return panelOpen ? 30 : 60
    }

    private func tick(force: Bool = false) {
        guard !Self.sample else { return }
        if !username.isEmpty {
            let stale = contributions.map { Date().timeIntervalSince($0.fetched) > 30 * 60 } ?? true
            if stale || (force && contributionsError != nil) { refreshContributions() }
        }
        if !repos.isEmpty, force || Date().timeIntervalSince(lastRunsFetch) >= runsInterval * Double(panelOpen ? 1 : PowerSaver.factor) { refreshRuns() }
    }

    func refreshAll() {
        guard !Self.sample else { return }
        refreshContributions()
        refreshRuns()
    }

    // MARK: Contributions

    func refreshContributions() {
        guard !username.isEmpty, !loadingContributions, !Self.sample else { return }
        loadingContributions = true
        let user = username, token = token
        Task {
            do {
                let result = try await GitHubAPI.contributions(user: user, token: token)
                guard user == username else { loadingContributions = false; refreshContributions(); return }
                contributions = result
                contributionsError = nil
                UserDefaults.standard.set(try? JSONEncoder().encode(result), forKey: "githubContributions")
            } catch {
                contributionsError = (error as? GitHubAPI.Failure)?.message ?? GitHubAPI.Failure.network.message
                NSLog("MeuDock: GitHub contributions failed: \(error)")
            }
            loadingContributions = false
        }
    }

    func setUsername(_ text: String) {
        let value = GitHubAPI.normalizedUsername(text)
        guard value != username else { return }
        username = value
        contributions = nil
        contributionsError = nil
        UserDefaults.standard.set(value, forKey: "githubUser")
        UserDefaults.standard.removeObject(forKey: "githubContributions")
        refreshContributions()
    }

    // MARK: Runs

    func refreshRuns() {
        guard !repos.isEmpty, !loadingRuns, !Self.sample else { return }
        loadingRuns = true
        lastRunsFetch = Date()
        let list = repos, token = token
        let current = runs
        Task {
            let results = await withTaskGroup(of: GitHubRepoRuns.self) { group -> [GitHubRepoRuns] in
                for repo in list {
                    let previous = current[repo]
                    group.addTask {
                        var entry = previous ?? GitHubRepoRuns(repo: repo, runs: [])
                        do {
                            let result = try await GitHubAPI.runs(repo: repo, token: token, etag: previous?.error == nil ? previous?.etag : nil)
                            if let fresh = result.runs { entry.runs = fresh }
                            entry.etag = result.etag
                            entry.error = nil
                            entry.fetched = Date()
                        } catch {
                            entry.error = (error as? GitHubAPI.Failure)?.message ?? GitHubAPI.Failure.network.message
                        }
                        return entry
                    }
                }
                var collected: [GitHubRepoRuns] = []
                for await entry in group { collected.append(entry) }
                return collected
            }
            // Starts from the current state: a repository added during the fetch must not lose its entry.
            var next = runs.filter { repos.contains($0.key) }
            for entry in results where repos.contains(entry.repo) { next[entry.repo] = entry }
            apply(next)
            loadingRuns = false
        }
    }

    /// Replaces the runs and alerts for those that were running and finished.
    private func apply(_ next: [String: GitHubRepoRuns]) {
        let all = next.values.flatMap(\.runs)
        for run in all where watching.contains(run.id) && !run.isActive {
            watching.remove(run.id)
            announce(run)
        }
        // Only alerts for runs this app saw running (no alerts for old things on launch).
        for run in all where run.isActive { watching.insert(run.id) }
        runs = next
    }

    func announce(_ run: GitHubRun) {
        guard notifyFinished else { return }
        let state = run.state
        let title = "\(run.workflow) \(state == .success ? String(localized: "passed") : state == .failure ? String(localized: "failed") : String(localized: "finished"))"
        let message = "\(run.repo) · \(run.branch) · \(GitHubFormat.duration(run.duration()))"
        DockToast.shared.show(id: "github-run", kind: .githubActions, symbol: state.symbol,
                              tint: state == .success ? .green : state == .failure ? .red : .gray,
                              title: title, message: message,
                              actions: [
                                DockToastAction(title: String(localized: "Open")) { GitHubStore.open(run.url) },
                                DockToastAction(title: "OK", primary: true) {},
                              ], duration: 12)
        DockNotifier.shared.post(id: "github-run-\(run.id)", title: title, body: message)
    }

    /// What the Actions face shows: the latest run of each repository.
    var latestRuns: [GitHubRun] {
        repos.compactMap { runs[$0]?.runs.first }
    }

    @discardableResult
    func addRepo(_ text: String) -> Bool {
        guard let repo = GitHubAPI.normalizedRepo(text) else { return false }
        guard !repos.contains(where: { $0.lowercased() == repo.lowercased() }), repos.count < Self.maxRepos else { return false }
        repos.append(repo)
        saveRepos()
        if Self.sample { return true }
        refreshRepo(repo)
        return true
    }

    private func refreshRepo(_ repo: String) {
        let token = token
        Task {
            var entry = GitHubRepoRuns(repo: repo, runs: [])
            do {
                let result = try await GitHubAPI.runs(repo: repo, token: token, etag: nil)
                entry.runs = result.runs ?? []
                entry.etag = result.etag
                entry.fetched = Date()
            } catch {
                entry.error = (error as? GitHubAPI.Failure)?.message ?? GitHubAPI.Failure.network.message
            }
            guard repos.contains(repo) else { return }
            var next = runs
            next[repo] = entry
            apply(next)
        }
    }

    func removeRepo(_ repo: String) {
        repos.removeAll { $0 == repo }
        runs[repo] = nil
        saveRepos()
    }

    func moveRepo(_ repo: String, by offset: Int) {
        guard let index = repos.firstIndex(of: repo) else { return }
        let target = min(max(index + offset, 0), repos.count - 1)
        repos.remove(at: index)
        repos.insert(repo, at: target)
        saveRepos()
    }

    private func saveRepos() {
        UserDefaults.standard.set(repos, forKey: "githubRepos")
    }

    // MARK: Token

    /// Checks the token against the API and stores it in the Keychain. With no user chosen, uses the token's.
    func saveToken(_ text: String) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !Self.sample else { return }
        loadToken()
        tokenMessage = String(localized: "Checking the token…")
        Task {
            do {
                let login = try await GitHubAPI.viewer(token: value)
                guard GitHubKeychain.save(value) else { tokenMessage = String(localized: "Couldn't save to the Keychain."); return }
                token = value
                hasToken = true
                tokenLogin = login
                UserDefaults.standard.set(login, forKey: "githubTokenLogin")
                tokenMessage = String(localized: "Token for account \(login) saved in the Keychain.")
                if username.isEmpty { setUsername(login) }
                for key in runs.keys { runs[key]?.etag = nil }
                refreshAll()
            } catch {
                tokenMessage = (error as? GitHubAPI.Failure)?.message ?? String(localized: "Couldn't check the token.")
            }
        }
    }

    /// Takes the token of the account the GitHub CLI (`gh auth login`) is signed in to.
    func importFromGitHubCLI() {
        guard let path = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            tokenMessage = String(localized: "The GitHub CLI isn't installed (brew install gh).")
            return
        }
        tokenMessage = String(localized: "Asking the GitHub CLI for the token…")
        Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = ["auth", "token"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = Pipe()
            var output = ""
            do {
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                if process.terminationStatus == 0 { output = String(decoding: data, as: UTF8.self) }
            } catch {}
            let token = output.trimmingCharacters(in: .whitespacesAndNewlines)
            await MainActor.run {
                if token.isEmpty {
                    GitHubStore.shared.tokenMessage = String(localized: "The GitHub CLI has no signed-in account (run gh auth login).")
                } else {
                    GitHubStore.shared.saveToken(token)
                }
            }
        }
    }

    func removeToken() {
        GitHubKeychain.delete()
        token = nil
        hasToken = false
        tokenLogin = nil
        UserDefaults.standard.removeObject(forKey: "githubTokenLogin")
        tokenMessage = String(localized: "Token deleted from the Keychain.")
        for key in runs.keys { runs[key]?.etag = nil }
        refreshAll()
    }

    static func open(_ address: String) {
        guard let url = URL(string: address) else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Test

    /// Test notification ("github-run-done"): pretends the latest run of the first repository finished.
    func debugFinish() {
        let fallback = GitHubRun(id: 1, repo: repos.first ?? String(localized: "owner/repo"), number: 42, workflow: "CI", title: String(localized: "Test"),
                                 branch: "main", event: "push", status: "completed", conclusion: "failure", actor: "",
                                 created: Date().addingTimeInterval(-185), updated: Date(), started: nil,
                                 url: "https://github.com/\(repos.first ?? "")/actions")
        var run = latestRuns.first ?? fallback
        run.status = "completed"
        if run.conclusion == nil { run.conclusion = "success" }
        let saved = notifyFinished
        notifyFinished = true
        announce(run)
        notifyFinished = saved
    }

    private func loadSample() {
        let data = Self.sampleData()
        username = data.user
        hasToken = true
        tokenLogin = data.user
        contributions = data.contributions
        repos = data.repos
        runs = data.runs
    }

    static func sampleData(bundle: Bundle = .main) -> (user: String, contributions: GitHubContributions,
                                                       repos: [String], runs: [String: GitHubRepoRuns]) {
        let user = String(localized: "example", bundle: bundle)
        var days: [GitHubDay] = []
        let today = Date()
        var seed: UInt64 = 7
        for offset in stride(from: 364, through: 0, by: -1) {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let roll = Int((seed >> 33) % 100)
            let date = Calendar.current.date(byAdding: .day, value: -offset, to: today)!
            let weekend = [1, 7].contains(Calendar.current.component(.weekday, from: date))
            let count = roll < (weekend ? 60 : 25) ? 0 : (roll % 13)
            days.append(GitHubDay(date: GitHubDate.text(date), count: count, level: count == 0 ? 0 : min(4, 1 + count / 4)))
        }
        let contributions = GitHubContributions(user: user, fetched: today, days: days, viaAPI: true)
        let app = "\(user)/app", site = "\(user)/site", api = "\(user)/api"
        func run(_ id: Int, _ repo: String, _ workflow: String, _ title: String, _ status: String, _ conclusion: String?, ago: TimeInterval, took: TimeInterval) -> GitHubRun {
            let created = today.addingTimeInterval(-ago)
            return GitHubRun(id: id, repo: repo, number: id % 300, workflow: workflow, title: title, branch: id % 2 == 0 ? "main" : String(localized: "new-phase", bundle: bundle),
                             event: "push", status: status, conclusion: conclusion, actor: user, created: created,
                             updated: created.addingTimeInterval(took), started: created, url: "https://github.com/\(repo)")
        }
        let tests = String(localized: "Tests", bundle: bundle)
        let runs = [
            app: GitHubRepoRuns(repo: app, runs: [
                run(1204, app, "CI", String(localized: "Fix email sign-in", bundle: bundle), "in_progress", nil, ago: 95, took: 95),
                run(1203, app, "CI", String(localized: "New settings screen", bundle: bundle), "completed", "success", ago: 3600, took: 312),
                run(1202, app, "Release", "v2.4.0", "completed", "success", ago: 86_000, took: 640),
            ], fetched: today),
            site: GitHubRepoRuns(repo: site, runs: [
                run(881, site, "Deploy", String(localized: "Update the pricing page", bundle: bundle), "completed", "failure", ago: 1500, took: 74),
                run(880, site, "Deploy", String(localized: "New photos", bundle: bundle), "completed", "success", ago: 7200, took: 81),
            ], fetched: today),
            api: GitHubRepoRuns(repo: api, runs: [
                run(452, api, tests, String(localized: "Query cache", bundle: bundle), "completed", "success", ago: 20_000, took: 205),
                run(451, api, tests, String(localized: "Per-client limit", bundle: bundle), "completed", "cancelled", ago: 40_000, took: 30),
            ], fetched: today),
        ]
        return (user, contributions, [app, site, api], runs)
    }
}

enum GitHubFormat {
    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) s" }
        if total < 3600 { return "\(total / 60) min \(total % 60) s" }
        return "\(total / 3600) h \(total % 3600 / 60) min"
    }

    static func ago(_ date: Date, now: Date = Date()) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 60 { return String(localized: "now") }
        if seconds < 3600 { return String(localized: "\(seconds / 60) min ago") }
        if seconds < 86_400 { return String(localized: "\(seconds / 3600) h ago") }
        let days = seconds / 86_400
        return days == 1 ? String(localized: "yesterday") : String(localized: "\(days) days ago")
    }

    static func number(_ value: Int) -> String {
        value.formatted(.number.locale(L10n.locale))
    }
}

/// Grid shades: gray for an empty day and four greens, or the theme color at four opacities.
enum GitHubPalette {
    static func color(_ level: Int, theme: DockTheme = .current) -> Color {
        if (1...4).contains(level), let hex = theme.contributionHex {
            return Color(hex: hex, opacity: [0.4, 0.6, 0.8, 1][level - 1])
        }
        switch level {
        case 1: return Color(red: 0.55, green: 0.85, blue: 0.55)
        case 2: return Color(red: 0.25, green: 0.72, blue: 0.38)
        case 3: return Color(red: 0.12, green: 0.56, blue: 0.27)
        case 4: return Color(red: 0.05, green: 0.40, blue: 0.18)
        default: return Color.primary.opacity(0.09)
        }
    }
}

// MARK: Grid

/// The contribution grid: columns of weeks, the most recent on the right.
struct ContributionGrid: View {
    let weeks: [[GitHubDay?]]
    let cell: CGFloat
    let gap: CGFloat
    var highlighted: String? = nil
    var onHover: ((GitHubDay?) -> Void)? = nil
    /// From the environment: the grid redraws when the theme changes without the data changing.
    @Environment(\.dockTheme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: gap) {
            ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                VStack(spacing: gap) {
                    ForEach(0 ..< 7, id: \.self) { row in
                        let day = row < week.count ? week[row] : nil
                        RoundedRectangle(cornerRadius: cell * 0.25, style: .continuous)
                            .fill(day.map { GitHubPalette.color($0.level, theme: theme) } ?? .clear)
                            .overlay(
                                RoundedRectangle(cornerRadius: cell * 0.25, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(day != nil && day?.date == highlighted ? 0.8 : 0), lineWidth: 1)
                            )
                            .frame(width: cell, height: cell)
                            .onHover { inside in
                                guard let onHover, let day else { return }
                                onHover(inside ? day : nil)
                            }
                    }
                }
            }
        }
    }
}

// MARK: Faces

/// Contributions in the dock: the year's total and the last weeks of the grid.
struct GitHubContributionsFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = GitHubStore.shared
    @Environment(\.dockTheme) private var theme

    var body: some View {
        WidgetCard(size: size) {
            Group {
                if let data = store.contributions, !store.username.isEmpty {
                    content(data)
                } else {
                    VStack(spacing: size * 0.05) {
                        Image(systemName: "square.grid.3x3.fill")
                            .font(.system(size: size * 0.32))
                            .foregroundStyle(GitHubPalette.color(2, theme: theme))
                        Text(store.username.isEmpty ? "GitHub" : store.username)
                            .faceFont(size * 0.15, weight: .medium)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                }
            }
            .frame(width: vertical ? size : size * DockWidgetKind.githubContributions.span, height: vertical ? size * 2 : size)
        }
        .onAppear { store.attach() }
        .onDisappear { store.detach() }
    }

    private func content(_ data: GitHubContributions) -> some View {
        let height = vertical ? size * 2 : size
        let width = vertical ? size : size * DockWidgetKind.githubContributions.span
        let pad = size * 0.12
        let label = max(size * 0.17, FaceText.minimum)
        // Horizontal and small, the header would take over the grid: only the grid stays.
        let header = vertical || !FaceText.isCompact(size)
        let gridHeight = vertical ? (height - pad * 2 - label * 2.4) : (height - pad * 2 - (header ? label * 1.25 : 0))
        let gap = max(1, gridHeight / 7 * 0.18)
        let cell = (gridHeight - gap * 6) / 7
        let columns = max(1, Int((width - pad * 2 + gap) / (cell + gap)))
        let weeks = Array(data.weeks.suffix(columns))
        return VStack(alignment: .leading, spacing: size * 0.04) {
            if vertical {
                FaceFit(GitHubFormat.number(data.total), data.total.formatted(.number.notation(.compactName).locale(L10n.locale)),
                        data.total < 1000 ? "\(data.total)" : "\(data.total / 1000)k")
                    .faceFont(label * 1.15, weight: .semibold, design: .rounded)
                    .monospacedDigit()
                FaceFit(String(localized: "this year"), String(localized: "year"))
                    .faceFont(label * 0.8).foregroundStyle(.secondary)
            } else if header {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(GitHubFormat.number(data.total))
                        .faceFont(label, weight: .semibold, design: .rounded)
                        .monospacedDigit()
                    Text("this year").faceFont(label * 0.8).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if let today = data.today, today.count > 0 {
                        FaceFit(String(localized: "+\(today.count) today"), "+\(today.count)")
                            .faceFont(label * 0.8, weight: .medium)
                            .foregroundStyle(GitHubPalette.color(2, theme: theme))
                    }
                }
                .lineLimit(1)
            }
            ContributionGrid(weeks: weeks, cell: cell, gap: gap)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(pad)
    }
}

/// Actions in the dock: the state that most needs attention
/// among the latest runs, and a dot per repository.
struct GitHubActionsFace: View {
    let size: CGFloat
    @ObservedObject private var store = GitHubStore.shared

    var body: some View {
        let latest = store.latestRuns
        let worst = latest.max { $0.state.urgency < $1.state.urgency }
        WidgetCard(size: size) {
            VStack(spacing: size * 0.06) {
                icon(worst?.state)
                if latest.count > 1 {
                    HStack(spacing: size * 0.05) {
                        ForEach(latest.prefix(5)) { run in
                            Circle().fill(run.state.color).frame(width: size * 0.09, height: size * 0.09)
                        }
                    }
                } else {
                    Text(caption(worst))
                        .faceFont(size * 0.14, weight: .medium)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            .padding(size * 0.08)
            .frame(width: size, height: size)
        }
        .onAppear { store.attach() }
        .onDisappear { store.detach() }
    }

    @ViewBuilder
    private func icon(_ state: GitHubRun.State?) -> some View {
        let image = Image(systemName: state?.symbol ?? "gearshape.2")
            .font(.system(size: size * 0.42))
            .foregroundStyle(state?.color ?? .secondary)
        if state == .running, #available(macOS 15, *) {
            image.symbolEffect(.rotate, options: .repeating)
        } else {
            image
        }
    }

    private func caption(_ run: GitHubRun?) -> String {
        guard let run else { return store.repos.isEmpty ? "Actions" : "…" }
        return run.repo.split(separator: "/").last.map(String.init) ?? run.repo
    }
}

// MARK: Panel

enum GitHubTab: String, CaseIterable, Identifiable {
    case contributions, actions
    var id: String { rawValue }
    var title: String { self == .contributions ? String(localized: "Contributions") : "Actions" }
}

struct GitHubPanel: View {
    @State var tab: GitHubTab
    @ObservedObject private var store = GitHubStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("", selection: $tab) {
                    ForEach(GitHubTab.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
                Spacer()
                Button {
                    store.refreshAll()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh")
                .disabled(store.loadingContributions || store.loadingRuns)
            }
            switch tab {
            case .contributions: GitHubContributionsPane()
            case .actions: GitHubActionsPane()
            }
        }
        .frame(width: 400)
        .onAppear { store.attach(panel: true) }
        .onDisappear { store.detach(panel: true) }
    }
}

struct GitHubContributionsPane: View {
    /// Data passed in from outside, so tests can draw the panel without the network.
    var fixed: GitHubContributions? = nil
    @ObservedObject private var store = GitHubStore.shared
    @Environment(\.dockTheme) private var theme
    @State private var userText = ""
    @State private var hovered: GitHubDay?

    var body: some View {
        if let fixed {
            content(fixed)
        } else if store.username.isEmpty {
            setup
        } else if let data = store.contributions {
            content(data)
        } else if let error = store.contributionsError {
            VStack(alignment: .leading, spacing: 8) {
                Text(error).dockFont(.callout).foregroundStyle(.secondary)
                userField
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, minHeight: 120)
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your GitHub username").dockFont(.headline)
            Text("With the username, the grid shows public contributions. With a token (in Settings), private ones are included too, if your profile shows them.")
                .dockFont(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            userField
        }
    }

    private var userField: some View {
        HStack {
            TextField("username or github.com/username", text: $userText)
                .textFieldStyle(.roundedBorder)
                .onSubmit { store.setUsername(userText) }
            Button("Use") { store.setUsername(userText) }
                .disabled(GitHubAPI.normalizedUsername(userText).isEmpty)
        }
    }

    private func content(_ data: GitHubContributions) -> some View {
        let weeks = data.weeks
        let cell: CGFloat = 5.4
        let gap: CGFloat = 1.6
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(GitHubFormat.number(data.total) + (data.total == 1 ? String(localized: " contribution") : String(localized: " contributions")))
                        .dockFont(.title3.weight(.semibold))
                    Text("in the last year · @\(data.user)")
                        .dockFont(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    GitHubStore.open("https://github.com/\(data.user)")
                } label: {
                    Label("Profile", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(.borderless)
                .dockFont(.callout)
            }
            VStack(alignment: .leading, spacing: 3) {
                monthLabels(weeks, step: cell + gap)
                ContributionGrid(weeks: weeks, cell: cell, gap: gap, highlighted: hovered?.date) { day in
                    hovered = day
                }
            }
            HStack {
                Text(hoverText(data))
                    .dockFont(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Text("less").dockFont(.caption2).foregroundStyle(.tertiary)
                ForEach(0 ..< 5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2, style: .continuous).fill(GitHubPalette.color(level, theme: theme)).frame(width: 9, height: 9)
                }
                Text("more").dockFont(.caption2).foregroundStyle(.tertiary)
            }
            Divider()
            HStack(spacing: theme.widgetPlateHex == nil ? 0 : 6) {
                stat(String(localized: "Today"), data.today.map { GitHubFormat.number($0.count) } ?? "–")
                stat(String(localized: "Streak"), days(data.currentStreak))
                stat(String(localized: "Longest"), days(data.longestStreak))
                stat(String(localized: "Active days"), GitHubFormat.number(data.activeDays))
            }
            if let best = data.bestDay {
                Text("Best day: \(GitHubDate.long(best.date)), with \(GitHubFormat.number(best.count)).")
                    .dockFont(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text(data.viaAPI ? "From the API, with token" : "Public only (no token)")
                if let error = store.contributionsError { Text("· \(error)").foregroundStyle(.orange).lineLimit(1) }
                Spacer()
                Text(String(localized: "Updated \(GitHubFormat.ago(data.fetched))"))
            }
            .dockFont(.caption2)
            .foregroundStyle(.tertiary)
        }
    }

    private func hoverText(_ data: GitHubContributions) -> String {
        guard let day = hovered else { return String(localized: "Hover over a day") }
        let count = day.count == 0 ? String(localized: "No contributions") : day.count == 1 ? String(localized: "1 contribution") : String(localized: "\(GitHubFormat.number(day.count)) contributions")
        return String(localized: "\(count) on \(GitHubDate.long(day.date))")
    }

    private func days(_ value: Int) -> String { value == 1 ? String(localized: "1 day") : String(localized: "\(value) days") }

    private func stat(_ title: String, _ value: String) -> some View {
        let plate = theme.widgetPlateHex.map { Color(hex: $0) }
        return VStack(spacing: 2) {
            Text(value).dockFont(.callout.weight(.semibold)).monospacedDigit()
            Text(title).dockFont(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, plate == nil ? 0 : 6)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(plate ?? .clear))
    }

    /// Month name above the first week in which it starts.
    private func monthLabels(_ weeks: [[GitHubDay?]], step: CGFloat) -> some View {
        var labels: [(index: Int, month: Int)] = []
        var last = 0
        for (index, week) in weeks.enumerated() {
            guard let first = week.compactMap({ $0 }).first(where: { GitHubDate.day($0.date) <= 7 }) ?? (index == 0 ? week.compactMap({ $0 }).first : nil) else { continue }
            let month = GitHubDate.month(first.date)
            if month != last {
                // The first column only gets a name if there is room before the next one.
                labels.append((index, month))
                last = month
            }
        }
        if labels.count > 1, labels[1].index - labels[0].index < 3 { labels.removeFirst() }
        return ZStack(alignment: .topLeading) {
            Color.clear.frame(width: CGFloat(weeks.count) * step, height: 11)
            ForEach(labels, id: \.index) { label in
                Text(GitHubDate.monthName(label.month))
                    .dockFont(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .offset(x: CGFloat(label.index) * step)
            }
        }
    }
}

private struct GitHubActionsPane: View {
    @ObservedObject private var store = GitHubStore.shared
    @State private var repoText = ""
    @State private var addError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.repos.isEmpty {
                Text("Choose the repositories whose GitHub Actions runs you want to follow. Private repositories need a token (in Settings).")
                    .dockFont(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(store.repos, id: \.self) { repo in
                            repoSection(repo)
                        }
                    }
                }
                .frame(maxHeight: 380)
                .fixedSize(horizontal: false, vertical: true)
            }
            if store.repos.count < GitHubStore.maxRepos {
                HStack {
                    TextField("owner/repository or URL", text: $repoText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(GitHubAPI.normalizedRepo(repoText) == nil)
                }
                if addError {
                    Text("That repository is already on the list.").dockFont(.caption).foregroundStyle(.orange)
                }
            }
            if !store.hasToken {
                Text("No token: public repositories only, refreshed every 5 min.")
                    .dockFont(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func add() {
        guard GitHubAPI.normalizedRepo(repoText) != nil else { return }
        addError = !store.addRepo(repoText)
        if !addError { repoText = "" }
    }

    private func repoSection(_ repo: String) -> some View {
        let entry = store.runs[repo]
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "book.closed").font(.caption).foregroundStyle(.secondary)
                Button(repo) { GitHubStore.open("https://github.com/\(repo)/actions") }
                    .buttonStyle(.plain)
                    .dockFont(.callout.weight(.semibold))
                Spacer()
                Menu {
                    Button("Open Actions in browser") { GitHubStore.open("https://github.com/\(repo)/actions") }
                    Button("Move up") { store.moveRepo(repo, by: -1) }.disabled(store.repos.first == repo)
                    Button("Move down") { store.moveRepo(repo, by: 1) }.disabled(store.repos.last == repo)
                    Divider()
                    Button("Remove from list") { store.removeRepo(repo) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            if let error = entry?.error {
                Text(error).dockFont(.caption).foregroundStyle(.orange)
            }
            if let entry, !entry.runs.isEmpty {
                ForEach(entry.runs.prefix(4)) { run in
                    GitHubRunRow(run: run)
                }
            } else if entry == nil {
                ProgressView().controlSize(.small)
            } else if entry?.error == nil {
                Text("No runs yet.").dockFont(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

private struct GitHubRunRow: View {
    let run: GitHubRun
    @State private var hover = false

    var body: some View {
        Button {
            GitHubStore.open(run.url)
        } label: {
            HStack(spacing: 8) {
                icon
                    .font(.system(size: 15))
                    .foregroundStyle(run.state.color)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(run.title.isEmpty ? run.workflow : run.title)
                        .dockFont(.callout)
                        .lineLimit(1)
                    TimelineView(.periodic(from: .now, by: run.isActive ? 1 : 30)) { context in
                        Text("\(run.workflow) #\(run.number) · \(run.branch) · " + detail(now: context.date))
                            .dockFont(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .monospacedDigit()
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hover ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("\(run.state.title) · open on GitHub")
    }

    @ViewBuilder
    private var icon: some View {
        let image = Image(systemName: run.state.symbol)
        if run.state == .running, #available(macOS 15, *) {
            image.symbolEffect(.rotate, options: .repeating)
        } else {
            image
        }
    }

    private func detail(now: Date) -> String {
        if run.isActive {
            return run.state == .queued ? String(localized: "queued ") + GitHubFormat.ago(run.created, now: now) : String(localized: "running for ") + GitHubFormat.duration(run.duration(now: now))
        }
        if run.state == .approval { return String(localized: "needs approval · ") + GitHubFormat.ago(run.created, now: now) }
        return GitHubFormat.ago(run.updated, now: now) + " · " + GitHubFormat.duration(run.duration(now: now))
    }
}

// MARK: Settings

struct GitHubSettingsSection: View {
    @ObservedObject private var store = GitHubStore.shared
    @State private var userText = GitHubStore.shared.username
    @State private var tokenText = ""

    var body: some View {
        Section("GitHub") {
            LabeledContent("User") {
                HStack {
                    TextField("", text: $userText, prompt: Text("username"))
                        .labelsHidden()
                        .onSubmit { store.setUsername(userText) }
                    Button("Use") { store.setUsername(userText) }
                        .disabled(GitHubAPI.normalizedUsername(userText) == store.username)
                }
            }
            LabeledContent("Token") {
                if store.hasToken {
                    HStack {
                        Text(store.tokenLogin.map { "Account \($0), in the Keychain" } ?? "Saved in the Keychain")
                            .foregroundStyle(.secondary)
                        Button("Delete") { store.removeToken() }
                    }
                } else {
                    HStack {
                        SecureField("", text: $tokenText, prompt: Text("ghp_… or github_pat_…"))
                            .labelsHidden()
                            .onSubmit(save)
                        Button(String(localized: "Save (secret)", defaultValue: "Save"), action: save).disabled(tokenText.isEmpty)
                    }
                }
            }
            if !store.hasToken {
                Button("Use the GitHub CLI token (gh)") { store.importFromGitHubCLI() }
            }
            if let message = store.tokenMessage {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Alert when an Actions run finishes", isOn: $store.notifyFinished)
            Text("The token stays only in the Mac's Keychain. Read access is enough: a fine-grained token with \"Actions: read\" on the chosen repositories, or a classic one with the repo scope for private ones. Without a token, the grid shows public contributions and Actions only public repositories. Repositories are chosen in the widget's panel.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: store.username) { _, value in userText = value }
        .onAppear { store.loadToken() }
    }

    private func save() {
        store.saveToken(tokenText)
        tokenText = ""
    }
}
