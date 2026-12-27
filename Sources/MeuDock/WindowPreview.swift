import AppKit
import ScreenCaptureKit
import SwiftUI

/// Captures the image of a window with ScreenCaptureKit (needs Screen Recording).
final class WindowCapture {
    static let shared = WindowCapture()

    private var content: SCShareableContent?
    private var contentDate = Date.distantPast
    /// Last image of each window, for the thumbnail when it is minimized.
    private var recent: [CGWindowID: NSImage] = [:]
    private var recentOrder: [CGWindowID] = []

    func lastImage(windowID: CGWindowID) -> NSImage? { recent[windowID] }

    private func remember(_ image: NSImage, for windowID: CGWindowID) {
        if recent.updateValue(image, forKey: windowID) == nil { recentOrder.append(windowID) }
        while recentOrder.count > 60 { recent[recentOrder.removeFirst()] = nil }
    }

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }
    static func requestPermission() { _ = CGRequestScreenCaptureAccess() }

    /// ScreenCaptureKit's list of windows and screens, reused for 2 s.
    @MainActor
    private func shareable(containing windowID: CGWindowID) async -> SCShareableContent? {
        if content == nil || Date().timeIntervalSince(contentDate) > 2
            || content?.windows.contains(where: { $0.windowID == windowID }) == false {
            content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            contentDate = Date()
        }
        return content
    }

    /// With `offscreen` (window on another Space), the image comes straight from the WindowServer,
    /// because ScreenCaptureKit only photographs what is on screen.
    @MainActor
    func image(windowID: CGWindowID, maxSize: CGSize, offscreen: Bool = false) async -> NSImage? {
        guard windowID != 0, Self.hasPermission else { return nil }
        let window = await shareable(containing: windowID)?.windows.first(where: { $0.windowID == windowID })
        if offscreen, window?.isOnScreen != true {
            // Many apps (Metal ones, like Ghostty) don't draw while out of view: the last image from
            // when the window was showing is worth more than an empty frame.
            if let cached = recent[windowID] { return cached }
            guard let cgImage = SkyLight.capture(windowID), cgImage.width > 1, cgImage.height > 1 else { return nil }
            let fit = min(maxSize.width / CGFloat(cgImage.width), maxSize.height / CGFloat(cgImage.height), 1)
            let image = NSImage(cgImage: cgImage, size: NSSize(width: CGFloat(cgImage.width) * fit, height: CGFloat(cgImage.height) * fit))
            remember(image, for: windowID)
            return image
        }
        guard let window, window.frame.width > 1, window.frame.height > 1 else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let fit = min(maxSize.width / window.frame.width, maxSize.height / window.frame.height, 1)
        let scale = CGFloat(filter.pointPixelScale)
        config.width = max(Int(window.frame.width * fit * scale), 1)
        config.height = max(Int(window.frame.height * fit * scale), 1)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        guard let cgImage = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: window.frame.width * fit, height: window.frame.height * fit))
        remember(image, for: windowID)
        return image
    }

    /// The whole window at screen resolution, for the minimize effects.
    @MainActor
    func fullImage(windowID: CGWindowID) async -> CGImage? {
        guard windowID != 0, Self.hasPermission,
              let window = await shareable(containing: windowID)?.windows.first(where: { $0.windowID == windowID }),
              window.frame.width > 1, window.frame.height > 1 else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int(window.frame.width * scale)
        config.height = Int(window.frame.height * scale)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// What appears in a section of the screen (AppKit coordinates) without the given window and without
    /// MeuDock's.
    @MainActor
    func region(_ rect: NSRect?, excluding windowID: CGWindowID) async -> CGImage? {
        guard let rect, Self.hasPermission, let primary = NSScreen.screens.first,
              let content = await shareable(containing: windowID) else { return nil }
        // Global coordinates with the origin at the top, like ScreenCaptureKit's.
        let top = CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        guard let display = content.displays.first(where: { $0.frame.contains(CGPoint(x: top.midX, y: top.midY)) }) else { return nil }
        let me = getpid()
        let excluded = content.windows.filter { $0.windowID == windowID || $0.owningApplication?.processID == me }
        let filter = SCContentFilter(display: display, excludingWindows: excluded)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.sourceRect = top.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        config.width = Int(rect.width * scale)
        config.height = Int(rect.height * scale)
        config.showsCursor = false
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}

struct PreviewItem: Identifiable {
    let window: DockWindow
    var image: NSImage?
    var id: String { window.id }
}

final class WindowPreviewModel: ObservableObject {
    @Published var items: [PreviewItem] = []
    @Published var appName = ""
    @Published var icon = NSImage()
    @Published var vertical = false
    @Published var thumb = CGSize(width: 200, height: 125)

    var onFocus: (DockWindow) -> Void = { _ in }
    var onMinimize: (DockWindow) -> Void = { _ in }
    var onClose: (DockWindow) -> Void = { _ in }
}

struct WindowPreviewView: View {
    @ObservedObject var model: WindowPreviewModel

    var body: some View {
        let stack = model.vertical
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        stack {
            ForEach(model.items) { item in
                WindowPreviewCell(item: item, model: model)
            }
        }
        .padding(12)
        .dockThemed()
        .background(DockGlass(cornerRadius: 18))
        .fixedSize()
    }
}

struct WindowPreviewCell: View {
    let item: PreviewItem
    @ObservedObject var model: WindowPreviewModel
    @State private var hovering = false

    var body: some View {
        let size = model.thumb
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
                if let image = item.image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .padding(4)
                } else {
                    VStack(spacing: 6) {
                        Image(nsImage: model.icon)
                            .resizable()
                            .frame(width: min(56, size.height * 0.45), height: min(56, size.height * 0.45))
                        if item.window.isMinimized {
                            Text("Minimized").font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(hovering ? Color.dockAccent : Color.clear, lineWidth: 2)
            )
            .overlay(alignment: .bottomTrailing) {
                if let label = item.window.spaceLabel { SpaceBadge(label: label).padding(6) }
            }
            .overlay(alignment: .topLeading) {
                if hovering {
                    HStack(spacing: 6) {
                        glyph("xmark", help: String(localized: "Close")) { model.onClose(item.window) }
                        // Minimizing on another Space would animate on the wrong screen; only closing remains.
                        if !item.window.isMinimized && !item.window.isOnOtherSpace {
                            glyph("minus", help: String(localized: "Minimize")) { model.onMinimize(item.window) }
                        }
                    }
                    .padding(8)
                }
            }
            Text(item.window.title.isEmpty ? model.appName : item.window.title)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: size.width)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { model.onFocus(item.window) }
    }

    private func glyph(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.black.opacity(0.6)))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Space label of a window that is out of view ("Desktop 2", "Full screen").
struct SpaceBadge: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.black.opacity(0.55)))
    }
}

final class PreviewHostingView: NSHostingView<WindowPreviewView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Bubble with an app's windows, opened above (or beside) the icon.
final class WindowPreviewController {
    let panel: DockPanel
    private let model = WindowPreviewModel()
    private let host: PreviewHostingView
    private(set) var entryID: String?
    private var pid: pid_t = 0
    /// Browser profile icon: the bubble only shows that profile's windows.
    private var profile: BrowserPin?
    private var anchor: (point: CGPoint, edge: DockEdge, screen: NSScreen)?
    private var refreshTimer: Timer?
    private var generation = 0

    var isVisible: Bool { panel.isVisible }
    var frame: NSRect { panel.frame }

    init() {
        panel = DockPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        host = PreviewHostingView(rootView: WindowPreviewView(model: model))
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        host.clipToTheme(radius: 18)
        panel.contentView = host

        model.onFocus = { [weak self] window in
            self?.hide()
            WindowMinimizer.shared.bringBack(window)
        }
        model.onMinimize = { [weak self] window in
            WindowMinimizer.shared.minimize(window)
            self?.reload(after: 0.7)
        }
        model.onClose = { [weak self] window in
            WindowRegistry.close(window)
            self?.reload(after: 0.4)
        }
    }

    /// `point` is the point on the bar's edge, in screen coordinates, where the bubble comes from.
    /// Returns false when the app has no window to show.
    @discardableResult
    func show(entryID: String, app: DockAppItem, at point: CGPoint, edge: DockEdge, screen: NSScreen) -> Bool {
        guard let pid = app.pid else { hide(); return false }
        self.entryID = entryID
        self.pid = pid
        profile = BrowserPin(app.url)
        anchor = (point, edge, screen)
        model.appName = app.name
        model.icon = IconCache.shared.icon(for: app.url)
        model.vertical = edge.isVertical
        guard reload() else { hide(); return false }
        panel.orderFrontRegardless()
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.reload() }
        return true
    }

    func hide() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        entryID = nil
        generation += 1
        if panel.isVisible { panel.orderOut(nil) }
    }

    private func reload(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.entryID != nil else { return }
            if !self.reload() { self.hide() }
        }
    }

    /// Rereads the windows, adjusts size and position and requests the images. False if there are no windows.
    @discardableResult
    private func reload() -> Bool {
        guard let anchor else { return false }
        var windows = WindowRegistry.windows(pid: pid, others: OtherSpacesSnapshot.read())
        if let profile { windows = BrowserProfiles.filter(windows, pin: profile) }
        guard !windows.isEmpty else { return false }
        let old = Dictionary(model.items.map { ($0.id, $0.image) }, uniquingKeysWith: { a, _ in a })
        model.items = windows.map { PreviewItem(window: $0, image: old[$0.id] ?? nil) }
        model.thumb = thumbSize(count: windows.count, edge: anchor.edge, screen: anchor.screen)
        layoutPanel()

        generation += 1
        let current = generation
        let maxSize = CGSize(width: model.thumb.width - 8, height: model.thumb.height - 8)
        for window in windows where !window.isMinimized && window.windowID != 0 {
            Task { @MainActor [weak self] in
                let image = await WindowCapture.shared.image(windowID: window.windowID, maxSize: maxSize, offscreen: window.isOnOtherSpace)
                guard let self, self.generation == current, let image,
                      let index = self.model.items.firstIndex(where: { $0.id == window.id }) else { return }
                self.model.items[index].image = image
            }
        }
        return true
    }

    private func thumbSize(count: Int, edge: DockEdge, screen: NSScreen) -> CGSize {
        let base = CGSize(width: 200, height: 125)
        let available = edge.isVertical ? screen.visibleFrame.height - 60 : screen.visibleFrame.width - 60
        let per = edge.isVertical ? base.height + 6 + 15 + 10 : base.width + 10
        let needed = per * CGFloat(count) + 24
        let factor = min(1, max(0.4, available / needed))
        return CGSize(width: (base.width * factor).rounded(), height: (base.height * factor).rounded())
    }

    private func layoutPanel() {
        guard let anchor else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let visible = anchor.screen.frame.insetBy(dx: 8, dy: 8)
        var origin: CGPoint
        switch anchor.edge {
        case .bottom: origin = CGPoint(x: anchor.point.x - size.width / 2, y: anchor.point.y)
        case .left: origin = CGPoint(x: anchor.point.x, y: anchor.point.y - size.height / 2)
        case .right: origin = CGPoint(x: anchor.point.x - size.width, y: anchor.point.y - size.height / 2)
        }
        origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
        origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }
}
