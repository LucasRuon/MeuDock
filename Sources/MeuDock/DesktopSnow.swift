import AppKit
import Combine

// Christmas snow over the desktop (F10.11.2): one window per display, just above the wallpaper and the
// desktop icons and below all windows, which receives no clicks.

final class DesktopSnow {
    static let shared = DesktopSnow()

    private var windows: [NSPanel] = []
    private var cancellables: Set<AnyCancellable> = []

    func start() {
        let center = NotificationCenter.default
        DockSettings.shared.objectWillChange
            .merge(with: SceneActivity.shared.objectWillChange)
            .merge(with: center.publisher(for: PowerSaver.changed).map { _ in () })
            // `objectWillChange` fires before the change: read on the next turn.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.update() }
            .store(in: &cancellables)
        center.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.close()
                self?.update()
            }
            .store(in: &cancellables)
        update()
    }

    private func update() {
        let settings = DockSettings.shared, activity = SceneActivity.shared
        guard settings.theme == .christmas, settings.themeScenes, settings.snowOnDesktop,
              !activity.reduceMotion, !PowerSaver.active else {
            close()
            return
        }
        if windows.isEmpty {
            windows = NSScreen.screens.map(window)
            if ProcessInfo.processInfo.environment["MEUDOCK_DEBUG"] != nil {
                NSLog("MeuDock snow over the desktop on \(windows.count) screen(s)")
            }
        }
        windows.forEach { ($0.contentView as? DesktopSnowView)?.paused = activity.paused }
    }

    private func close() {
        windows.forEach { $0.orderOut(nil) }
        windows = []
    }

    private func window(on screen: NSScreen) -> NSPanel {
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.contentView = DesktopSnowView(size: screen.frame.size)
        panel.setFrame(screen.frame, display: false)
        panel.orderFrontRegardless()
        return panel
    }
}

/// Loose flakes, one small layer each, with no pattern repeating across the screen.
private final class DesktopSnowView: NSView {
    private let root = CALayer()
    private var occlusion: NSObjectProtocol?
    private var hiddenByWindow = false
    var paused = false { didSet { applyPause() } }

    init(size: CGSize) {
        super.init(frame: CGRect(origin: .zero, size: size))
        layer = root
        wantsLayer = true
        var random = SystemRandomNumberGenerator()
        let flake = Self.flake()
        for _ in 0..<Int(size.width * size.height / 9000) {
            // One in three is near: bigger, more opaque and faster.
            let near = Int.random(in: 0..<3, using: &random) == 0
            let side = CGFloat.random(in: near ? 7...9 : 4.5...6, using: &random)
            let piece = CALayer()
            piece.contents = flake
            piece.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            piece.opacity = near ? 0.95 : 0.7
            let x = CGFloat.random(in: 0..<size.width, using: &random)
            let sway = CGFloat.random(in: near ? 10...22 : 5...12, using: &random) * (Bool.random(using: &random) ? 1 : -1)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: x, y: -side))
            // Three swings from the top to the bottom of the screen.
            let step = (size.height + side * 2) / 3
            for part in 0..<3 {
                let y = -side + CGFloat(part) * step
                path.addCurve(to: CGPoint(x: x, y: y + step), control1: CGPoint(x: x + sway, y: y + step / 3),
                              control2: CGPoint(x: x - sway, y: y + step * 2 / 3))
            }
            let fall = CAKeyframeAnimation(keyPath: "position")
            fall.path = path
            fall.calculationMode = .paced
            fall.duration = Double(size.height) / .random(in: near ? 38...52 : 20...30, using: &random)
            fall.timeOffset = .random(in: 0..<fall.duration, using: &random)
            fall.repeatCount = .infinity
            SceneArt.add(fall, to: piece, key: "fall")
            root.addSublayer(piece)
        }
    }

    /// A round flake with a bluish outline, so it also shows over a light background.
    private static func flake() -> CGImage? {
        SceneArt.image(tile: CGSize(width: 10, height: 10)) { context in
            context.setShadow(offset: .zero, blur: 3, color: CGColor(srgbRed: 0.23, green: 0.35, blue: 0.5, alpha: 0.6))
            context.fillEllipse(in: CGRect(x: 2, y: 2, width: 6, height: 6))
        }
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    deinit {
        if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
    }

    /// With windows covering the whole desktop, there is nothing to animate.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
        occlusion = nil
        guard let window else { return }
        occlusion = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self, weak window] _ in
            guard let self, let window else { return }
            self.hiddenByWindow = !window.occlusionState.contains(.visible)
            self.applyPause()
        }
    }

    private func applyPause() { root.setFrozen(paused || hiddenByWindow) }
}
