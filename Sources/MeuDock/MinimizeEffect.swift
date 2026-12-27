import AppKit
import ApplicationServices
import Combine
import CoreImage
import QuartzCore

/// Minimize effect. `system` lets macOS animate; the others animate an image of the window
/// (they need Screen Recording).
enum MinimizeEffect: String, CaseIterable, Identifiable {
    case system, genie, softGenie, funnel, scale
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return String(localized: "System (minimize effect)", defaultValue: "System")
        case .genie: return String(localized: "Genie")
        case .softGenie: return String(localized: "Soft genie")
        case .funnel: return String(localized: "Funnel")
        case .scale: return String(localized: "Scale")
        }
    }
    var duration: CFTimeInterval {
        switch self {
        case .funnel: return 0.7
        case .scale: return 0.3
        default: return 0.6
        }
    }
}

// MARK: - Event tap

/// Intercepts the click on the yellow button and Cmd+M. Runs on its own thread, so clicks and
/// keys never wait for the dock; the real work goes to the main thread.
final class MinimizeTap {
    static let shared = MinimizeTap()

    private let lock = NSLock()
    private var tap: CFMachPort?
    private var thread: Thread?
    private var _enabled = false
    /// Only touched on the tap thread: the release of a swallowed click is swallowed too.
    private var swallowUp = false

    private var enabled: Bool {
        lock.lock(); defer { lock.unlock() }
        return _enabled
    }

    func setEnabled(_ on: Bool) {
        lock.lock()
        _enabled = on
        let tap = self.tap
        lock.unlock()
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: on)
        } else if on, thread == nil {
            let thread = Thread { [weak self] in self?.run() }
            thread.name = "MeuDock.minimizeTap"
            thread.qualityOfService = .userInteractive
            self.thread = thread
            thread.start()
        }
    }

    private func run() {
        let mask = (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            return Unmanaged<MinimizeTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
        }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(mask), callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            NSLog("MeuDock: could not watch the minimize button (event tap refused)")
            DispatchQueue.main.async { self.thread = nil }
            return
        }
        lock.lock()
        tap = port
        let on = _enabled
        lock.unlock()
        CGEvent.tapEnable(tap: port, enable: on)
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
        CFRunLoopRun()
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            lock.lock(); let tap = self.tap; let on = _enabled; lock.unlock()
            if on, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        case .leftMouseDown:
            guard enabled, let target = Self.minimizeButton(at: event.location) else { return pass }
            swallowUp = true
            send(target)
            return nil
        case .leftMouseUp:
            if swallowUp { swallowUp = false; return nil }
            return pass
        case .keyDown:
            let flags = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
            guard enabled, flags == .maskCommand,
                  event.getIntegerValueField(.keyboardEventKeycode) == 46,  // kVK_ANSI_M
                  event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
                  let target = Self.focusedWindow() else { return pass }
            send(target)
            return nil
        default:
            return pass
        }
    }

    private func send(_ target: (AXUIElement, pid_t)) {
        DispatchQueue.main.async { WindowMinimizer.shared.minimize(element: target.0, pid: target.1) }
    }

    /// The window whose minimize button is under the point (global coordinates, origin at the top).
    /// Before Accessibility, filters by the window list: only clicks near the top-left corner
    /// of an ordinary window get as far as asking the app.
    private static func minimizeButton(at point: CGPoint) -> (AXUIElement, pid_t)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in list {
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict), bounds.contains(point) else { continue }
            // Layers above ordinary windows that cover the whole screen are effects that let the click
            // through (Notification Center, rain on the screen); the others keep the click.
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            if layer != 0 {
                let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
                let overlay = alpha == 0 || NSScreen.screens.contains { screen in
                    bounds.width >= screen.frame.width && bounds.height >= screen.frame.height
                }
                if overlay { continue }
                return nil
            }
            // The frontmost ordinary window under the point decides.
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  point.y - bounds.minY < 64, point.x - bounds.minX < 140 else { return nil }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.05)
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success, let hit else { return nil }
            AXUIElementSetMessagingTimeout(hit, 0.05)
            guard (WindowRegistry.value(hit, kAXSubroleAttribute) as String?) == kAXMinimizeButtonSubrole,
                  (WindowRegistry.value(hit, kAXEnabledAttribute) as NSNumber?)?.boolValue != false,
                  let window: AXUIElement = WindowRegistry.value(hit, kAXWindowAttribute) else { return nil }
            return (window, pid)
        }
        return nil
    }

    /// The focused window of the front app, if it can be minimized.
    private static func focusedWindow() -> (AXUIElement, pid_t)? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != getpid() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        guard let window: AXUIElement = WindowRegistry.value(app, kAXFocusedWindowAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(window, 0.05)
        guard let button: AXUIElement = WindowRegistry.value(window, kAXMinimizeButtonAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(button, 0.05)
        guard (WindowRegistry.value(button, kAXEnabledAttribute) as NSNumber?)?.boolValue != false else { return nil }
        return (window, pid)
    }
}

// MARK: - Coordination

/// Minimizes and restores windows with the chosen effect. To hide the macOS animation (which
/// deforms the window itself at the ordinary window level), puts over it a frozen image of
/// what is behind it and animates the window image in a panel above the dock.
final class WindowMinimizer {
    static let shared = WindowMinimizer()

    private let settings = DockSettings.shared
    private var busy: Set<String> = []
    private var cancellable: AnyCancellable?
    private var timer: Timer?
    /// Margin for the system animation to finish underneath the frozen image.
    private let systemAnimation: TimeInterval = 0.62

    private init() {
        cancellable = settings.$minimizeEffect.sink { [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }
        // Permissions may arrive with the app open.
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.refresh() }
    }

    var effect: MinimizeEffect { settings.minimizeEffect }
    var isActive: Bool { effect != .system && WindowRegistry.isTrusted && WindowCapture.hasPermission }

    /// Reading Cmd+M from other apps requires "Input Monitoring"; the click only needs Accessibility.
    static var canReadKeys: Bool { CGPreflightListenEventAccess() }
    static func requestKeys() { _ = CGRequestListenEventAccess() }

    func refresh() {
        let on = effect != .system && WindowRegistry.isTrusted
        if on, !Self.canReadKeys, OnboardingWindow.isCompleted, !UserDefaults.standard.bool(forKey: "askedListenEvent") {
            UserDefaults.standard.set(true, forKey: "askedListenEvent")
            Self.requestKeys()
        }
        MinimizeTap.shared.setEnabled(on)
    }

    func minimize(element: AXUIElement, pid: pid_t) {
        minimize(WindowRegistry.window(element, pid: pid))
    }

    func minimize(_ window: DockWindow) {
        guard isActive, window.windowID != 0, !busy.contains(window.id),
              let frame = WindowRegistry.frame(window.element),
              let app = NSRunningApplication(processIdentifier: window.pid), let appURL = app.bundleURL else {
            WindowRegistry.minimize(window)
            return
        }
        busy.insert(window.id)
        let effect = self.effect
        let backgroundRect = Self.backgroundRect(for: frame)
        Task { @MainActor [self] in
            async let shot = WindowCapture.shared.fullImage(windowID: window.windowID)
            async let behind = WindowCapture.shared.region(backgroundRect, excluding: window.windowID)
            let (image, background) = await (shot, behind)
            guard let image else {
                WindowRegistry.minimize(window)
                self.busy.remove(window.id)
                return
            }
            let item = MinimizedItem(key: window.id, windowID: window.windowID, pid: window.pid,
                                     title: window.title, appURL: appURL, appName: app.localizedName ?? "")
            MinimizedWindowStore.shared.willMinimize(item, image: image, size: frame.size)
            let edge = self.settings.edge(toward: AppDelegate.shared?.minimizeTarget(for: item))
            let overlay = MinimizeOverlay(image: image, window: frame, effect: effect, edge: edge,
                                          background: background.flatMap { image in backgroundRect.map { (image, $0) } })
            overlay.target = { AppDelegate.shared?.minimizeTarget(for: item) }
            WindowRegistry.minimize(window)
            let started = Date()
            overlay.run(reverse: false) { [weak self] in
                overlay.hideAnimation()
                MinimizedWindowStore.shared.didArrive(item.key)
                let wait = max(0, (self?.systemAnimation ?? 0.6) - Date().timeIntervalSince(started))
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                    overlay.dismiss()
                    self?.busy.remove(item.key)
                }
            }
        }
    }

    /// Focuses the window; if it is minimized, restores it with the effect.
    func bringBack(_ window: DockWindow) {
        guard window.isMinimized else { WindowRegistry.focus(window); return }
        restore(window, item: MinimizedWindowStore.shared.items.first { $0.key == window.id })
    }

    /// Restores a minimized window, making the way back from the item in the dock.
    func restore(_ window: DockWindow, item: MinimizedItem?) {
        let key = window.id
        guard isActive, !busy.contains(key), let frame = WindowRegistry.frame(window.element) else {
            WindowRegistry.focus(window)
            return
        }
        let start = item.flatMap { AppDelegate.shared?.minimizeTarget(for: $0) }
        busy.insert(key)
        let effect = self.effect
        let backgroundRect = Self.backgroundRect(for: frame)
        Task { @MainActor [self] in
            var image = MinimizedWindowStore.shared.fullImage(for: key)
            if image == nil { image = await WindowCapture.shared.fullImage(windowID: window.windowID) }
            let background = await WindowCapture.shared.region(backgroundRect, excluding: window.windowID)
            guard let image, let start else {
                WindowRegistry.focus(window)
                self.busy.remove(key)
                return
            }
            MinimizedWindowStore.shared.hideTile(key)
            let overlay = MinimizeOverlay(image: image, window: frame, effect: effect, edge: self.settings.edge(toward: start),
                                          background: background.flatMap { image in backgroundRect.map { (image, $0) } })
            overlay.target = { start }
            WindowRegistry.focus(window)
            let started = Date()
            overlay.run(reverse: true) { [weak self] in
                let wait = max(0, (self?.systemAnimation ?? 0.6) - Date().timeIntervalSince(started))
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                    overlay.dismiss()
                    self?.busy.remove(key)
                }
            }
        }
    }

    /// Region the macOS animation travels through: from the window to the edge of the (hidden)
    /// Apple Dock. Limited to the window's screen.
    private static func backgroundRect(for frame: NSRect) -> NSRect? {
        guard let main = NSScreen.screens.first else { return nil }
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: frame.midX, y: frame.midY)) } ?? main
        CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        let orientation = CFPreferencesCopyAppValue("orientation" as CFString, "com.apple.dock" as CFString) as? String
        // The macOS destination is the place the window would have in the Apple Dock, anywhere on the edge.
        let f = main.frame
        let edge: NSRect
        switch orientation {
        case "left": edge = NSRect(x: f.minX, y: f.minY, width: 1, height: f.height)
        case "right": edge = NSRect(x: f.maxX - 1, y: f.minY, width: 1, height: f.height)
        default: edge = NSRect(x: f.minX, y: f.minY, width: f.width, height: 1)
        }
        let rect = frame.union(edge)
            .insetBy(dx: -8, dy: -8)
            .intersection(screen.frame)
        return rect.isEmpty ? nil : rect.integral
    }
}

// MARK: - Animation

/// Two panels: the frozen background image (just below the dock, covers the system animation)
/// and the window image in slices (just above the dock), deformed every frame.
final class MinimizeOverlay: NSObject {
    var target: () -> NSRect? = { nil }

    private let image: CGImage
    private let window: NSRect
    private let effect: MinimizeEffect
    private let edge: DockEdge
    private let backgroundPanel: NSPanel?
    private let animationPanel: NSPanel
    private var strips: [CALayer] = []
    private var link: CADisplayLink?
    private var startTime: CFTimeInterval = 0
    private var reverse = false
    private var completion: (() -> Void)?
    private var lastTarget: NSRect?

    init(image: CGImage, window: NSRect, effect: MinimizeEffect, edge: DockEdge, background: (CGImage, NSRect)?) {
        self.image = image
        self.window = window
        self.effect = effect
        self.edge = edge
        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
        if let (picture, rect) = background {
            let panel = Self.makePanel(frame: rect, level: dockLevel - 1)
            panel.contentView?.layer?.contents = picture
            panel.contentView?.layer?.contentsGravity = .resize
            backgroundPanel = panel
        } else {
            backgroundPanel = nil
        }
        // One panel for one screen only: with "Displays have separate Spaces", macOS moves a panel
        // that spans several to another screen.
        let center = NSPoint(x: window.midX, y: window.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.screens.first
        animationPanel = Self.makePanel(frame: screen?.frame ?? window, level: dockLevel + 1)
        super.init()
        guard let root = animationPanel.contentView?.layer else { return }
        let count = effect == .scale ? 1 : 64
        for index in 0..<count {
            let strip = CALayer()
            strip.contents = image
            strip.contentsGravity = .resize
            strip.contentsRect = Self.contentsRect(index: index, count: count, edge: edge)
            strip.actions = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "opacity": NSNull()]
            root.addSublayer(strip)
            strips.append(strip)
        }
        // The smooth Genie also blurs: the filter applies to the whole window, not to each slice.
        if effect == .softGenie, let blur = CIFilter(name: "CIGaussianBlur") {
            blur.name = "blur"
            blur.setValue(0, forKey: kCIInputRadiusKey)
            animationPanel.contentView?.layerUsesCoreImageFilters = true
            root.filters = [blur]
        }
    }

    private static func makePanel(frame: NSRect, level: Int) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = NSWindow.Level(rawValue: level)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        panel.contentView = view
        panel.setFrame(frame, display: false)
        return panel
    }

    /// Part of each slice's image. Slice 0 is the side of the window nearest the dock.
    private static func contentsRect(index: Int, count: Int, edge: DockEdge) -> CGRect {
        let f0 = CGFloat(index) / CGFloat(count)
        let df = 1 / CGFloat(count)
        switch edge {
        case .bottom: return CGRect(x: 0, y: f0, width: 1, height: df)
        case .left: return CGRect(x: f0, y: 0, width: df, height: 1)
        case .right: return CGRect(x: 1 - f0 - df, y: 0, width: df, height: 1)
        }
    }

    func run(reverse: Bool, completion: @escaping () -> Void) {
        self.reverse = reverse
        self.completion = completion
        layout(progress: reverse ? 1 : 0)
        backgroundPanel?.orderFrontRegardless()
        animationPanel.orderFrontRegardless()
        startTime = CACurrentMediaTime()
        let link = animationPanel.contentView!.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step(_ link: CADisplayLink) {
        let t = min((CACurrentMediaTime() - startTime) / effect.duration, 1)
        layout(progress: reverse ? 1 - t : t)
        guard t >= 1 else { return }
        link.invalidate()
        self.link = nil
        let done = completion
        completion = nil
        done?()
    }

    func hideAnimation() {
        animationPanel.orderOut(nil)
    }

    func dismiss() {
        link?.invalidate()
        link = nil
        animationPanel.orderOut(nil)
        guard let panel = backgroundPanel else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.08
            panel.animator().alphaValue = 0
        }, completionHandler: { panel.orderOut(nil) })
    }

    // MARK: Geometry

    /// Maps into a space where the dock is at the bottom (small y = near the dock).
    private func toDock(_ r: CGRect) -> CGRect {
        switch edge {
        case .bottom: return r
        case .left: return CGRect(x: r.minY, y: r.minX, width: r.height, height: r.width)
        case .right: return CGRect(x: r.minY, y: -r.maxX, width: r.height, height: r.width)
        }
    }

    private func fromDock(_ r: CGRect) -> CGRect {
        switch edge {
        case .bottom: return r
        case .left: return CGRect(x: r.minY, y: r.minX, width: r.height, height: r.width)
        case .right: return CGRect(x: -r.maxY, y: r.minX, width: r.height, height: r.width)
        }
    }

    /// Destination: the thumbnail fits in the dock item keeping the window's aspect ratio.
    private func targetRect() -> NSRect {
        if let tile = target() { lastTarget = tile }
        let tile = lastTarget ?? fallbackTarget()
        let fit = min(tile.width / window.width, tile.height / window.height)
        let size = NSSize(width: window.width * fit, height: window.height * fit)
        return NSRect(x: tile.midX - size.width / 2, y: tile.midY - size.height / 2, width: size.width, height: size.height)
    }

    private func fallbackTarget() -> NSRect {
        let f = (NSScreen.screens.first?.frame ?? window)
        let s: CGFloat = 48
        switch edge {
        case .bottom: return NSRect(x: f.midX - s / 2, y: f.minY, width: s, height: s)
        case .left: return NSRect(x: f.minX, y: f.midY - s / 2, width: s, height: s)
        case .right: return NSRect(x: f.maxX - s, y: f.midY - s / 2, width: s, height: s)
        }
    }

    private static func clamp(_ x: CGFloat) -> CGFloat { min(max(x, 0), 1) }
    private static func ease(_ x: CGFloat) -> CGFloat { x * x * (3 - 2 * x) }
    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    /// `progress` 0 = window in place, 1 = inside the dock item.
    private func layout(progress p: CGFloat) {
        let origin = animationPanel.frame.origin
        let s = toDock(window.offsetBy(dx: -origin.x, dy: -origin.y))
        let t = toDock(targetRect().offsetBy(dx: -origin.x, dy: -origin.y))
        let slide: CGFloat
        let squeeze: CGFloat
        if effect == .scale {
            slide = Self.ease(p)
            squeeze = slide
        } else if effect == .funnel {
            // Funnel: the spout forms early and the image takes longer draining through it.
            slide = Self.ease(Self.clamp((p - 0.18) / 0.82))
            squeeze = Self.ease(Self.clamp(p / 0.38))
        } else {
            // Genie: first the sides taper toward the item, then the image slides in.
            slide = Self.ease(Self.clamp((p - 0.28) / 0.72))
            squeeze = Self.ease(Self.clamp(p / 0.55))
        }
        let count = CGFloat(strips.count)
        let span = max(s.maxY - t.maxY, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, strip) in strips.enumerated() {
            let f0 = CGFloat(index) / count
            let f1 = CGFloat(index + 1) / count
            let y0 = Self.lerp(s.minY + f0 * s.height, t.minY + f0 * t.height, slide)
            let y1 = Self.lerp(s.minY + f1 * s.height, t.minY + f1 * t.height, slide)
            let w: CGFloat
            if effect == .scale {
                w = squeeze
            } else {
                let h = Self.clamp(((y0 + y1) / 2 - t.maxY) / span)
                // In the funnel, the neck is longer: only the top of the image stays wide.
                let neck = effect == .funnel ? Self.ease(Self.clamp(h * 1.8 - 0.5)) : Self.ease(h)
                w = squeeze * (1 - neck)
            }
            let x0 = Self.lerp(s.minX, t.minX, w)
            let x1 = Self.lerp(s.maxX, t.maxX, w)
            // Half a point extra on each slice avoids gaps between them.
            strip.frame = fromDock(CGRect(x: x0, y: y0, width: max(x1 - x0, 0.5), height: max(y1 - y0, 0) + 0.5))
            strip.opacity = Float(effect == .softGenie ? 1 - 0.9 * slide : 1)
        }
        if effect == .softGenie {
            animationPanel.contentView?.layer?.setValue(12 * slide, forKeyPath: "filters.blur.inputRadius")
        }
        CATransaction.commit()
    }
}
