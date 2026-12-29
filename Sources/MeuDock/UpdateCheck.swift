import AppKit

/// Once a day, asks GitHub which release is the latest, the way `install.sh` does. Nothing about this Mac
/// is sent, and nothing is downloaded: the person updates from the release page.
@MainActor
final class UpdateCheck: ObservableObject {
    static let shared = UpdateCheck()
    static let page = URL(string: "https://github.com/LucasRuon/MeuDock/releases/latest")!

    /// The published version, when it is newer than this one.
    @Published private(set) var newer: String?
    @Published var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "updateCheck")
            if enabled { checkedAt = nil; check() } else { newer = nil }
        }
    }
    private var checkedAt: Date?
    private var timer: Timer?

    private init() {
        enabled = UserDefaults.standard.object(forKey: "updateCheck") as? Bool ?? true
    }

    func start() {
        guard timer == nil else { return }
        // Hourly, so that a Mac that sleeps through the day still checks soon after waking.
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        timer.tolerance = 600
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        check()
    }

    func check() {
        guard enabled, checkedAt.map({ Date().timeIntervalSince($0) >= 86400 }) ?? true else { return }
        var request = URLRequest(url: Self.page)
        request.httpMethod = "HEAD"
        let session = URLSession(configuration: .ephemeral)
        session.dataTask(with: request) { [weak self] _, response, _ in
            // `/releases/latest` leads to `/releases/tag/vX.Y.Z`. Offline, it is tried again in an hour.
            let version = response?.url.flatMap(Self.version(from:))
            Task { @MainActor in
                guard let self, self.enabled, let version else { return }
                self.checkedAt = Date()
                let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
                self.newer = Self.isNewer(version, than: current) ? version : nil
            }
        }.resume()
        session.finishTasksAndInvalidate()
    }

    nonisolated static func version(from url: URL) -> String? {
        let tag = url.lastPathComponent
        guard url.deletingLastPathComponent().lastPathComponent == "tag",
              tag.range(of: #"^v[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil else { return nil }
        return String(tag.dropFirst())
    }

    nonisolated static func isNewer(_ version: String, than current: String) -> Bool {
        !current.isEmpty && version.compare(current, options: .numeric) == .orderedDescending
    }
}
