import AppKit
import ApplicationServices
import Combine

/// A minimized window shown in the section after the separator.
struct MinimizedItem: Equatable {
    let key: String          // same as `DockWindow.id`
    let windowID: CGWindowID
    let pid: pid_t
    let title: String
    let appURL: URL
    let appName: String
}

/// Tracks the minimized windows of all apps. Observes Accessibility's minimize and restore
/// notifications (immediate response) and rereads everything every 2 s, so nothing is missed.
final class MinimizedWindowStore: ObservableObject {
    static let shared = MinimizedWindowStore()

    /// In the order they were minimized (the most recent last, as in Apple's Dock).
    @Published private(set) var items: [MinimizedItem] = []
    /// `MinimizedItem.key` → window thumbnail.
    @Published private(set) var thumbnails: [String: NSImage] = [:]
    /// Items that don't show while the minimize effect animates the window into or out of them.
    @Published private(set) var hiddenTiles: Set<String> = []

    /// Windows minimized by our own effect that Accessibility hasn't reported as minimized yet.
    private var pendingSince: [String: (MinimizedItem, Date)] = [:]
    /// Full image of each window minimized by the effect, for the way back.
    private var fullImages: [String: CGImage] = [:]

    private var windows: [String: DockWindow] = [:]
    private var observers: [pid_t: AXObserver] = [:]
    private var workspaceObservers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var pending = false
    private var scanning = false
    private let queue = DispatchQueue(label: "MeuDock.minimized", qos: .userInitiated)

    private init() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.syncObservers()
                self?.scheduleScan(after: 0.3)
            })
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.scan() }
        syncObservers()
        scan()
    }

    func window(for key: String) -> DockWindow? { windows[key] }

    func restore(_ key: String) {
        guard let window = windows[key] else { return }
        WindowMinimizer.shared.restore(window, item: items.first { $0.key == key })
        scheduleScan(after: 0.35)
    }

    // MARK: Minimize effect

    /// Puts the item in the dock before the system finishes minimizing, hidden until the animation arrives.
    func willMinimize(_ item: MinimizedItem, image: CGImage, size: NSSize) {
        pendingSince[item.key] = (item, Date())
        fullImages[item.key] = image
        if fullImages.count > 8, let old = fullImages.keys.first(where: { key in !items.contains { $0.key == key } && key != item.key }) {
            fullImages[old] = nil
        }
        thumbnails[item.key] = NSImage(cgImage: image, size: size)
        attempted.insert(item.key)
        hiddenTiles.insert(item.key)
        if !items.contains(where: { $0.key == item.key }) { items.append(item) }
        scheduleScan(after: 0.3)
    }

    func didArrive(_ key: String) {
        hiddenTiles.remove(key)
    }

    func hideTile(_ key: String) {
        hiddenTiles.insert(key)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.hiddenTiles.remove(key) }
    }

    func fullImage(for key: String) -> CGImage? { fullImages[key] }

    func close(_ key: String) {
        guard let window = windows[key] else { return }
        WindowRegistry.close(window)
        scheduleScan(after: 0.35)
    }

    private static func regularApps() -> [NSRunningApplication] {
        let me = getpid()
        return NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != me && $0.bundleURL != nil
        }
    }

    // MARK: Accessibility notifications

    private func syncObservers() {
        guard WindowRegistry.isTrusted else { return }
        let pids = Set(Self.regularApps().map(\.processIdentifier))
        for (pid, observer) in observers where !pids.contains(pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
            observers[pid] = nil
        }
        for pid in pids where observers[pid] == nil {
            var observer: AXObserver?
            let callback: AXObserverCallback = { _, _, _, refcon in
                guard let refcon else { return }
                Unmanaged<MinimizedWindowStore>.fromOpaque(refcon).takeUnretainedValue().scheduleScan(after: 0.05)
            }
            guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { continue }
            let app = AXUIElementCreateApplication(pid)
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            for name in [kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
                         kAXWindowCreatedNotification, kAXUIElementDestroyedNotification] {
                AXObserverAddNotification(observer, app, name as CFString, refcon)
            }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
            observers[pid] = observer
        }
    }

    // MARK: Reading

    private func scheduleScan(after delay: TimeInterval) {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.pending = false
            self?.scan()
        }
    }

    func scan() {
        guard WindowRegistry.isTrusted else {
            if !items.isEmpty { items = []; windows = [:] }
            return
        }
        guard !scanning else { scheduleScan(after: 0.2); return }
        scanning = true
        let apps = Self.regularApps().map { ($0.processIdentifier, $0.bundleURL!, $0.localizedName ?? "") }
        queue.async { [weak self] in
            var found: [(DockWindow, URL, String)] = []
            for (pid, url, name) in apps {
                for window in WindowRegistry.windows(pid: pid) where window.isMinimized {
                    found.append((window, url, name))
                }
            }
            DispatchQueue.main.async { self?.apply(found) }
        }
    }

    private func apply(_ found: [(DockWindow, URL, String)]) {
        scanning = false
        if observers.count != Self.regularApps().count { syncObservers() }
        var next: [String: DockWindow] = [:]
        var fresh: [String: MinimizedItem] = [:]
        for (window, url, name) in found {
            next[window.id] = window
            fresh[window.id] = MinimizedItem(
                key: window.id, windowID: window.windowID, pid: window.pid,
                title: window.title, appURL: url, appName: name
            )
        }
        windows = next
        // Ones just minimized by the effect stay for up to 2 s even without Accessibility confirming.
        let now = Date()
        pendingSince = pendingSince.filter { key, value in fresh[key] == nil && now.timeIntervalSince(value.1) < 2 }
        for (key, value) in pendingSince { fresh[key] = value.0 }
        // Keeps the order of those already there; new ones go at the end.
        var result = items.compactMap { fresh[$0.key] }
        let known = Set(result.map(\.key))
        result += found.map(\.0.id).filter { !known.contains($0) }.compactMap { fresh[$0] }
        result += pendingSince.keys.filter { key in !result.contains { $0.key == key } }.compactMap { fresh[$0] }
        if result != items { items = result }

        let keys = Set(result.map(\.key))
        if thumbnails.keys.contains(where: { !keys.contains($0) }) {
            thumbnails = thumbnails.filter { keys.contains($0.key) }
        }
        attempted.formIntersection(keys)
        fullImages = fullImages.filter { keys.contains($0.key) }
        for item in result where thumbnails[item.key] == nil { captureThumbnail(item) }
    }

    /// Windows whose capture was already attempted (only once; with no image, the app icon stays).
    private var attempted: Set<String> = []

    private func captureThumbnail(_ item: MinimizedItem) {
        guard !attempted.contains(item.key) else { return }
        attempted.insert(item.key)
        if let cached = WindowCapture.shared.lastImage(windowID: item.windowID) {
            thumbnails[item.key] = cached
        }
        guard item.windowID != 0, WindowCapture.hasPermission else { return }
        Task { @MainActor [weak self] in
            let image = await WindowCapture.shared.image(windowID: item.windowID, maxSize: CGSize(width: 256, height: 256))
            guard let self else { return }
            if let image, self.items.contains(where: { $0.key == item.key }) { self.thumbnails[item.key] = image }
        }
    }
}
