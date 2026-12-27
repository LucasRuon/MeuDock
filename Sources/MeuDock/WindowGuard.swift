import AppKit
import ApplicationServices

/// The dock panel doesn't reserve screen space like Apple's Dock. The window guard follows the windows
/// (Accessibility) and shortens the maximized or half-screen ones, so they don't end up underneath it.
final class WindowGuard {
    static let shared = WindowGuard()

    /// A screen with a dock, in AppKit coordinates (origin at the bottom).
    struct Zone: Equatable {
        let screen: CGRect
        let visible: CGRect
        /// How much the dock occupies from the screen edge.
        let reserve: CGFloat
        /// The edge where this screen's dock sits.
        let edge: DockEdge
    }

    private struct Config: Equatable {
        var zones: [Zone]
        /// To convert between AppKit and Accessibility (origin at the top of the main screen).
        var primaryMaxY: CGFloat
    }

    /// Nil with the guard stopped.
    private var config: Config?
    private var observers: [pid_t: AXObserver] = [:]
    private var pending: [pid_t: DispatchWorkItem] = [:]
    private var workspaceObservers: [NSObjectProtocol] = []
    private var permissionObserver: NSObjectProtocol?
    private let queue = DispatchQueue(label: "MeuDock.windowGuard", qos: .userInitiated)
    /// Recent adjustments per window, only on `queue`: an app that insists on its own frame doesn't loop.
    private var recent: [CGWindowID: [Date]] = [:]
    /// Frame we left each window in, only on `queue`: still in it, it is readjusted if the dock grows.
    private var applied: [CGWindowID: CGRect] = [:]

    /// Debugging: `MEUDOCK_DEBUG_GUARD_PID` limits the guard to one app, so the test doesn't touch the
    /// other windows on the Mac.
    private let onlyPID = ProcessInfo.processInfo.environment["MEUDOCK_DEBUG_GUARD_PID"].flatMap { pid_t($0) }
    private let debug = ProcessInfo.processInfo.environment["MEUDOCK_DEBUG"] != nil

    private init() {}

    // MARK: Turning on and off

    /// Called when the settings, the screens or the permission change; with no change, does nothing.
    func refresh() {
        watchPermission()
        let next = currentConfig()
        guard next != config else { return }
        config = next
        guard next != nil else { stop(); return }
        startWorkspaceObservers()
        syncObservers()
        observers.keys.forEach { schedule($0) }
    }

    private func currentConfig() -> Config? {
        let settings = DockSettings.shared
        // With the dock auto-hiding, the window can use the whole screen.
        guard settings.keepWindowsClear, !settings.autohide, WindowRegistry.isTrusted,
              let primary = NSScreen.screens.first else { return nil }
        let zones = settings.dockScreens.map { screen -> Zone in
            let reserve = DockFit.iconSize(entries: DockStore.shared.entries(of: settings.fixedWorkspaceID(for: screen)), screen: screen)
                + DockMetrics.padding * 2 + DockMetrics.margin * 2
            return Zone(screen: screen.frame, visible: screen.visibleFrame, reserve: reserve, edge: settings.edge(for: screen))
        }
        return Config(zones: zones, primaryMaxY: primary.frame.maxY)
    }

    private func stop() {
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers = []
        observers.keys.forEach { removeObserver($0) }
        pending.values.forEach { $0.cancel() }
        pending = [:]
    }

    /// On but without the permission, the guard tries again when the user switches apps
    /// (which is what happens when coming back from System Settings).
    private func watchPermission() {
        let waiting = DockSettings.shared.keepWindowsClear && !WindowRegistry.isTrusted
        let center = NSWorkspace.shared.notificationCenter
        if waiting, permissionObserver == nil {
            permissionObserver = center.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] _ in
                if WindowRegistry.isTrusted { self?.refresh() }
            }
        } else if !waiting, let observer = permissionObserver {
            center.removeObserver(observer)
            permissionObserver = nil
        }
    }

    private func startWorkspaceObservers() {
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        let center = NSWorkspace.shared.notificationCenter
        let names = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.didUnhideApplicationNotification]
        workspaceObservers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                let pid = app.processIdentifier
                if name == NSWorkspace.didTerminateApplicationNotification {
                    self.removeObserver(pid)
                    self.pending.removeValue(forKey: pid)?.cancel()
                    return
                }
                self.addObserver(app)
                self.schedule(pid)
                // A just-launched app may not respond to Accessibility yet.
                if name == NSWorkspace.didLaunchApplicationNotification {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                        guard let self, self.config != nil, !app.isTerminated else { return }
                        self.addObserver(app)
                        self.schedule(pid)
                    }
                }
            }
        }
    }

    // MARK: Accessibility notifications

    private func syncObservers() {
        NSWorkspace.shared.runningApplications.forEach { addObserver($0) }
    }

    private func addObserver(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard config != nil, observers[pid] == nil, app.activationPolicy == .regular, pid != getpid(),
              onlyPID == nil || pid == onlyPID else { return }
        var observer: AXObserver?
        let callback: AXObserverCallback = { _, element, _, refcon in
            var pid: pid_t = 0
            guard let refcon, AXUIElementGetPid(element, &pid) == .success else { return }
            Unmanaged<WindowGuard>.fromOpaque(refcon).takeUnretainedValue().schedule(pid)
        }
        guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { return }
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.4)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in [kAXWindowResizedNotification, kAXWindowMovedNotification,
                     kAXWindowCreatedNotification, kAXWindowDeminiaturizedNotification] {
            // Failed the first time: the app isn't responding now; the next activation tries again.
            guard AXObserverAddNotification(observer, element, name as CFString, refcon) == .success else { return }
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
    }

    private func removeObserver(_ pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    // MARK: Adjustment

    /// Waits for the window to settle (the maximize animation produces a burst of notifications) and, if
    /// The user is dragging, waits for them to let go.
    private func schedule(_ pid: pid_t, after delay: TimeInterval = 0.3) {
        guard config != nil, pid != getpid(), onlyPID == nil || pid == onlyPID else { return }
        pending[pid]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            // Read on the spot: the visible area changes without notice when Apple's Dock hides or returns.
            guard let self, self.config != nil, let config = self.currentConfig() else { return }
            self.pending[pid] = nil
            if CGEventSource.buttonState(.combinedSessionState, button: .left) {
                self.schedule(pid, after: 0.2)
                return
            }
            self.queue.async { self.fit(pid, config) }
        }
        pending[pid] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func fit(_ pid: pid_t, _ config: Config) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        let windows: [AXUIElement] = WindowRegistry.value(app, kAXWindowsAttribute) ?? []
        for window in windows {
            let subrole: String? = WindowRegistry.value(window, kAXSubroleAttribute)
            var id: CGWindowID = 0
            _ = _AXUIElementGetWindow(window, &id)
            guard subrole == kAXStandardWindowSubrole,
                  (WindowRegistry.value(window, kAXMinimizedAttribute) as NSNumber?)?.boolValue != true,
                  (WindowRegistry.value(window, "AXFullScreen") as NSNumber?)?.boolValue != true,
                  let frame = Self.frame(window, primaryMaxY: config.primaryMaxY),
                  let zone = Self.zone(for: frame, in: config.zones),
                  let fitted = Self.fitted(frame, in: zone, edge: zone.edge, ours: applied[id] == frame),
                  Self.isSettable(window, kAXSizeAttribute), allow(id) else { continue }
            // Size before position: that way the window never goes off screen midway.
            var size = fitted.size
            if let value = AXValueCreate(.cgSize, &size) {
                AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
            }
            // In AppKit the origin is at the bottom; in Accessibility, the corner is the top one.
            if fitted.minX != frame.minX {
                // An app with a minimum size shrinks less than requested: the opposite edge must not move.
                let width = Self.frame(window, primaryMaxY: config.primaryMaxY)?.width ?? fitted.width
                var origin = CGPoint(x: min(fitted.minX, frame.maxX - width), y: config.primaryMaxY - fitted.maxY)
                if origin.x > frame.minX, let value = AXValueCreate(.cgPoint, &origin) {
                    AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
                }
            }
            if applied.count > 200 { applied = [:] }
            if id != 0 { applied[id] = Self.frame(window, primaryMaxY: config.primaryMaxY) }
            if debug { NSLog("MeuDock window guard: pid=\(pid) \(frame) -> \(fitted)") }
        }
    }

    private func allow(_ id: CGWindowID) -> Bool {
        let now = Date()
        let times = (recent[id] ?? []).filter { now.timeIntervalSince($0) < 10 }
        guard times.count < 4 else { return false }
        if recent.count > 200 { recent = [:] }
        recent[id] = times + [now]
        return true
    }

    private static func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }

    private static func frame(_ window: AXUIElement, primaryMaxY: CGFloat) -> CGRect? {
        guard let posValue: AXValue = WindowRegistry.value(window, kAXPositionAttribute),
              let sizeValue: AXValue = WindowRegistry.value(window, kAXSizeAttribute) else { return nil }
        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posValue, .cgPoint, &pos), AXValueGetValue(sizeValue, .cgSize, &size),
              size.width > 1, size.height > 1 else { return nil }
        return CGRect(x: pos.x, y: primaryMaxY - pos.y - size.height, width: size.width, height: size.height)
    }

    /// The screen holding most of the window, if it has a dock.
    static func zone(for frame: CGRect, in zones: [Zone]) -> Zone? {
        func area(_ zone: Zone) -> CGFloat {
            let common = frame.intersection(zone.screen)
            return common.isNull ? 0 : common.width * common.height
        }
        guard let best = zones.max(by: { area($0) < area($1) }), area(best) > frame.width * frame.height / 2 else { return nil }
        return best
    }

    /// Where the window should be, or nil if it shouldn't be touched. Only touches a window against the
    /// dock edge that reaches the opposite edge (maximized, side half) or that is half the screen (tiling),
    /// and a window that is still as we left it (`ours`).
    static func fitted(_ frame: CGRect, in zone: Zone, edge: DockEdge, ours: Bool = false) -> CGRect? {
        let visible = zone.visible
        // Slack for the margins of macOS tiling.
        func flush(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= 12 }
        func isHalf(_ length: CGFloat, _ total: CGFloat) -> Bool { length >= total * 0.45 && length <= total * 0.55 }
        var result = frame
        switch edge {
        case .bottom:
            let limit = zone.screen.minY + zone.reserve
            let tile = isHalf(frame.height, visible.height) && (flush(frame.minX, visible.minX) || flush(frame.maxX, visible.maxX))
            guard frame.minY < limit - 1, ours
                    || flush(frame.minY, visible.minY) && (flush(frame.maxY, visible.maxY) || tile) else { return nil }
            result.origin.y = limit
            result.size.height = frame.maxY - limit
        case .left:
            let limit = zone.screen.minX + zone.reserve
            let tile = isHalf(frame.width, visible.width)
                && (flush(frame.minY, visible.minY) || flush(frame.maxY, visible.maxY))
            guard frame.minX < limit - 1, ours
                    || flush(frame.minX, visible.minX) && (flush(frame.maxX, visible.maxX) || tile) else { return nil }
            result.origin.x = limit
            result.size.width = frame.maxX - limit
        case .right:
            let limit = zone.screen.maxX - zone.reserve
            let tile = isHalf(frame.width, visible.width)
                && (flush(frame.minY, visible.minY) || flush(frame.maxY, visible.maxY))
            guard frame.maxX > limit + 1, ours
                    || flush(frame.maxX, visible.maxX) && (flush(frame.minX, visible.minX) || tile) else { return nil }
            result.size.width = limit - frame.minX
        }
        guard result.width > 100, result.height > 100 else { return nil }
        return result
    }
}
