import AppKit
import Combine
import SwiftUI

// Animated theme scenes (F8.2): decorations that move on the dock bar, behind the icons.
// Everything is drawn in layers and animated by Core Animation, with no per-frame timer in the app.
// The classic themes have no scene.

/// How the dock shows the scene.
enum SceneMode: Equatable {
    case off
    /// "Reduce motion": the decorations appear still.
    case still
    case animated
}

/// How long the Christmas snow takes to fill the top of the bar.
enum SnowPace: String, CaseIterable, Identifiable {
    case off, slow, normal, fast

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return String(localized: "Doesn't pile up")
        case .slow: return String(localized: "Slowly (4 hours)")
        case .normal: return String(localized: "Normal (1 hour)")
        case .fast: return String(localized: "Fast (10 minutes)")
        }
    }

    /// Seconds until the drift is full.
    var fullAfter: TimeInterval? {
        switch self {
        case .off: return nil
        case .slow: return 4 * 3600
        case .normal: return 3600
        case .fast: return 600
        }
    }

    static let steps = 40
}

/// Says when the scenes may move: they stop with the Mac idle, the display off or Low Power.
final class SceneActivity: ObservableObject {
    static let shared = SceneActivity()

    /// Seconds without keyboard or mouse input to consider the Mac idle.
    private let idleAfter: TimeInterval
    @Published private(set) var paused = false
    @Published private(set) var reduceMotion = false
    /// Hour of the day, for the Costa sky.
    @Published private(set) var hour = 12
    /// Height of the snow drift, from 0 to `SnowPace.steps`; counts since the last clearing.
    @Published private(set) var snow = 0
    /// Neon Rain city without power.
    @Published private(set) var blackout = false

    private var snowSince = Date()
    private var powerBack: DispatchWorkItem?
    private var asleep = false
    private var timer: Timer?
    private let environment = ProcessInfo.processInfo.environment

    private init() {
        let debug = ProcessInfo.processInfo.environment["MEUDOCK_DEBUG"] != nil
        idleAfter = (debug ? ProcessInfo.processInfo.environment["MEUDOCK_SCENE_IDLE"].flatMap(TimeInterval.init) : nil) ?? 60
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.asleep = true; self?.check() }
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.asleep = false; self?.check() }
        }
        center.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.check()
        }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.check() }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        check()
    }

    private func check() {
        let debug = environment["MEUDOCK_DEBUG"] != nil
        let anyInput = CGEventType(rawValue: ~0)!
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput) >= idleAfter
        let pause = asleep || idle || ProcessInfo.processInfo.isLowPowerModeEnabled
        if pause != paused {
            paused = pause
            if debug { NSLog("MeuDock scene: \(pause ? "paused" : "running")") }
        }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            || (debug && environment["MEUDOCK_DEBUG_REDUCE_MOTION"] != nil)
        if reduce != reduceMotion { reduceMotion = reduce }
        let now = (debug ? environment["MEUDOCK_DEBUG_HOUR"].flatMap(Int.init) : nil)
            ?? Calendar.current.component(.hour, from: Date())
        if now != hour { hour = now }
        updateSnow()
    }

    func updateSnow() {
        let full = DockSettings.shared.snowPace.fullAfter
        let level = full.map { min(Int(Date().timeIntervalSince(snowSince) / $0 * Double(SnowPace.steps)), SnowPace.steps) } ?? 0
        if level != snow { snow = level }
    }

    func clearSnow() {
        snowSince = Date()
        updateSnow()
    }

    /// For testing only: pretends the snow has been falling long enough to reach `percent`.
    func debugSnow(_ percent: Double) {
        guard let full = DockSettings.shared.snowPace.fullAfter else { return }
        snowSince = Date().addingTimeInterval(-full * percent / 100)
        updateSnow()
    }

    /// Turns off the city lights for a few seconds.
    func blackoutCity() {
        let settings = DockSettings.shared
        guard settings.theme == .neonRain, settings.themeScenes else { return }
        blackout = true
        powerBack?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.blackout = false }
        powerBack = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    /// Click on an empty part of the bar: clears the snow or cuts the power, depending on the theme.
    func barClicked() {
        let settings = DockSettings.shared
        guard settings.themeScenes else { return }
        if settings.theme == .christmas { clearSnow() } else { blackoutCity() }
    }
}

/// Bar background: the theme surface and, on top of it, the scene.
struct DockBarBackground: View {
    let cornerRadius: CGFloat
    let vertical: Bool
    /// Bar thickness (height at the bottom, width on the sides).
    let thickness: CGFloat
    /// With the dock hidden, the scene stops and the decorations outside the bar disappear.
    let revealed: Bool
    /// Pointer along the bar, from its middle; nil when it is outside the dock.
    var pointer: CGFloat? = nil
    /// Stretch of the edge covered by a panel; nil in the Settings preview.
    var seam: BarSeam? = nil
    @ObservedObject private var settings = DockSettings.shared
    @ObservedObject private var activity = SceneActivity.shared

    /// Room around the bar for the decorations that go past the edge (sign, mug).
    static let headroom: CGFloat = 22

    private var mode: SceneMode {
        guard settings.themeScenes, settings.theme.hasScene else { return .off }
        return activity.reduceMotion ? .still : .animated
    }

    var body: some View {
        DockGlass(cornerRadius: cornerRadius, scene: mode, edgeLine: true, seam: seam)
            .overlay {
                if mode != .off {
                    ThemeSceneView(
                        config: SceneConfig(theme: settings.theme, animated: mode == .animated, vertical: vertical,
                                            thickness: thickness, radius: settings.theme.cornerRadius(cornerRadius),
                                            hour: settings.theme == .costa ? activity.hour : 0),
                        paused: activity.paused || !revealed,
                        revealed: revealed,
                        snow: settings.theme == .christmas ? CGFloat(activity.snow) / CGFloat(SnowPace.steps) : 0,
                        blackout: activity.blackout,
                        pointer: settings.theme == .costa && settings.reflectionFollows && mode == .animated ? pointer : nil
                    )
                    .padding(-Self.headroom)
                    .allowsHitTesting(false)
                }
            }
    }
}

/// Everything that, when changed, forces the scene to be rebuilt. The bar length is left out:
/// magnification changes it every frame, and the layers are only repositioned.
struct SceneConfig: Equatable {
    let theme: DockTheme
    let animated: Bool
    let vertical: Bool
    let thickness: CGFloat
    let radius: CGFloat
    let hour: Int
}

private struct ThemeSceneView: NSViewRepresentable {
    let config: SceneConfig
    let paused: Bool
    let revealed: Bool
    let snow: CGFloat
    let blackout: Bool
    let pointer: CGFloat?

    func makeNSView(context: Context) -> SceneLayerView { SceneLayerView() }

    func updateNSView(_ view: SceneLayerView, context: Context) {
        view.update(config: config, paused: paused, revealed: revealed, snow: snow, blackout: blackout)
        view.follow(pointer)
    }
}

/// Layers of a scene. Coordinates have their origin at the top left of the bar.
private final class SceneLayerView: NSView {
    private let root = CALayer()
    /// Inside the bar, clipped to its shape.
    private var inside = CALayer()
    /// Goes past the edge of the bar.
    private var outside = CALayer()
    /// Repositions what depends on the bar length.
    private var placers: [(CGSize) -> Void] = []
    private var config: SceneConfig?
    private var needsBuild = false
    private var paused = false
    private var hiddenByWindow = false
    private var occlusion: NSObjectProtocol?
    /// Snow drift (Christmas) and everything the power cut turns off (Neon Rain).
    private var drift: CAShapeLayer?
    private var lamps: [CALayer] = []
    private var snow: CGFloat = 0
    private var blackout = false
    /// Sun reflection on the varnish (Costa), its place without the mouse (fraction of the bar) and the pointer.
    private var reflection: CALayer?
    private var reflectionRest: CGFloat = 0.5
    private var pointer: CGFloat?

    /// Length generated all at once for what repeats along the bar (the excess is clipped).
    private var span: CGFloat { max(window?.screen?.frame.width ?? 0, window?.screen?.frame.height ?? 0, 2000) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        // Layers hosted by us; `isFlipped` puts the origin at the top.
        layer = root
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    deinit {
        if let occlusion { NotificationCenter.default.removeObserver(occlusion) }
    }

    /// Clicks and drags belong to the dock.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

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

    func update(config: SceneConfig, paused: Bool, revealed: Bool, snow: CGFloat, blackout: Bool) {
        self.paused = paused
        let cleared = snow == 0 && self.snow > 0 && config == self.config
        if snow != self.snow {
            self.snow = snow
            // With the scene frozen the shovel would stop halfway: then the drift disappears at once.
            if cleared, config.animated, !paused, !hiddenByWindow { sweepSnow() } else { layoutSnow(inside.bounds.width) }
        }
        if blackout != self.blackout {
            self.blackout = blackout
            applyBlackout()
        }
        if config != self.config {
            self.config = config
            needsBuild = true
            needsLayout = true
        }
        // No implicit animation: the layer stops right after and the opacity would keep the old value.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outside.opacity = revealed ? 1 : 0
        CATransaction.commit()
        applyPause()
    }

    override func layout() {
        super.layout()
        guard let config else { return }
        let headroom = DockBarBackground.headroom
        let size = CGSize(width: bounds.width - headroom * 2, height: bounds.height - headroom * 2)
        guard size.width > 1, size.height > 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Only the configuration rebuilds; length is handled by the `placers` (magnification changes it).
        if needsBuild {
            needsBuild = false
            build(config)
        }
        inside.frame = CGRect(origin: CGPoint(x: headroom, y: headroom), size: size)
        outside.frame = inside.frame
        (inside.mask as? CAShapeLayer)?.path = pixelMask(size)
        placers.forEach { $0(size) }
        layoutSnow(size.width)
        applyBlackout()
        CATransaction.commit()
    }

    // MARK: Accumulated snow and blackout

    /// Drift over the top edge, taller the longer it goes without clearing.
    private func layoutSnow(_ width: CGFloat) {
        guard let drift, let config else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let start = config.radius * 0.45, end = width - start
        guard snow > 0, end > start else { drift.path = nil; return }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: start, y: 2))
        var x = start
        while x < end {
            // Fixed undulation: the drift grows without changing its pattern. It thins at the ends.
            let bumps = 0.72 + 0.18 * sin(x / 17) + 0.1 * sin(x / 6.3 + 1.7)
            let taper = min(1, (x - start) / 12, (end - x) / 12)
            path.addLine(to: CGPoint(x: x, y: 2 - (2 + 9 * snow) * bumps * taper))
            x += 4
        }
        path.addLine(to: CGPoint(x: end, y: 2))
        path.closeSubpath()
        drift.path = path
    }

    /// A shovel passes from left to right, taking the drift with it.
    private func sweepSnow() {
        guard let drift, let path = drift.path else { return }
        let width = inside.bounds.width
        let mask = CALayer()
        mask.backgroundColor = cg(0xFFFFFF)
        mask.anchorPoint = CGPoint(x: 1, y: 0)
        mask.frame = CGRect(x: 0, y: -20, width: width, height: 30)
        let old = shape(path, fill: 0xF4F8FF)
        old.mask = mask
        outside.addSublayer(old)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        drift.path = nil
        CATransaction.setCompletionBlock { old.removeFromSuperlayer() }
        mask.bounds.size.width = 0
        let wipe = CABasicAnimation(keyPath: "bounds.size.width")
        wipe.fromValue = width
        wipe.toValue = 0
        wipe.duration = 0.9
        add(wipe, to: mask, key: "wipe")
        CATransaction.commit()
    }

    /// `isHidden` applies even over the blinking animations.
    private func applyBlackout() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lamps.forEach { $0.isHidden = blackout }
        CATransaction.commit()
    }

    // MARK: Pause

    private func applyPause() {
        root.setFrozen(paused || hiddenByWindow)
    }

    // MARK: Assembly

    private func build(_ config: SceneConfig) {
        inside.removeFromSuperlayer()
        outside.removeFromSuperlayer()
        let opacity = outside.opacity
        inside = CALayer()
        outside = CALayer()
        outside.opacity = opacity
        placers = []
        drift = nil
        lamps = []
        reflection = nil
        if config.theme.isPixel {
            inside.mask = CAShapeLayer()
        } else {
            inside.cornerRadius = config.radius
            inside.cornerCurve = .continuous
            inside.masksToBounds = true
        }
        root.addSublayer(inside)
        root.addSublayer(outside)
        var random = SystemRandomNumberGenerator()
        switch config.theme {
        case .glass, .clearGlass, .frosted, .black, .lumno, .bento, .thickSlab, .vivid: break
        case .pixelMeadow: meadow(config, &random)
        case .cafe: cafe(config, &random)
        case .christmas: christmas(config, &random)
        case .costa: costa(config, &random)
        case .neonRain: neonRain(config, &random)
        case .pixel: pixel(config, &random)
        }
    }

    private func pixelMask(_ size: CGSize) -> CGPath? {
        PixelShape(inset: 4).path(in: CGRect(origin: .zero, size: size)).cgPath
    }

    // MARK: Café: string of bulbs and a steaming mug

    private func cafe(_ config: SceneConfig, _ random: inout SystemRandomNumberGenerator) {
        garland(config, colors: [0xFFC453, 0xFF9E3D], wire: 0x4A2A14, gap: 40, &random)

        let mug = CALayer()
        let cup = shape(CGPath(roundedRect: CGRect(x: 0, y: 12, width: 17, height: 13), cornerWidth: 4, cornerHeight: 4, transform: nil), fill: 0x8C4A2F)
        let handle = shape(CGPath(ellipseIn: CGRect(x: 13.5, y: 14, width: 8, height: 8), transform: nil), stroke: 0x8C4A2F, width: 2.2)
        let coffee = shape(CGPath(ellipseIn: CGRect(x: 1.5, y: 11, width: 14, height: 3.5), transform: nil), fill: 0x3A1F10)
        [handle, cup, coffee].forEach(mug.addSublayer)
        for index in 0..<3 {
            let path = CGMutablePath()
            let x = 4 + CGFloat(index) * 4.5
            path.move(to: CGPoint(x: x, y: 10))
            path.addCurve(to: CGPoint(x: x, y: -2), control1: CGPoint(x: x + 4, y: 6), control2: CGPoint(x: x - 4, y: 2))
            let steam = shape(path, stroke: 0x8A6A50, width: 1.4)
            steam.lineCap = .round
            steam.opacity = config.animated ? 0 : 0.6
            mug.addSublayer(steam)
            if config.animated {
                loop(steam, "opacity", [0, 0.75, 0], duration: 2.6, offset: Double(index) * 0.85)
                loop(steam, "transform.translation.y", [4, -5], duration: 2.6, offset: Double(index) * 0.85)
            }
        }
        outside.addSublayer(mug)
        placers.append { size in mug.frame = CGRect(x: size.width - 46, y: config.vertical ? -23 : -21, width: 22, height: 26) }
    }

    /// String hanging from the top edge (or from the side, upright), with bulbs of varying brightness.
    private func garland(_ config: SceneConfig, colors: [UInt32], wire: UInt32, gap: CGFloat,
                         top: CGFloat = 1, _ random: inout SystemRandomNumberGenerator) {
        let point = { (along: CGFloat, across: CGFloat) in
            config.vertical ? CGPoint(x: across, y: along) : CGPoint(x: along, y: across)
        }
        let path = CGMutablePath()
        path.move(to: point(0, top))
        var along: CGFloat = 0
        var index = 0
        while along < span {
            path.addQuadCurve(to: point(along + gap, top), control: point(along + gap / 2, top + 9))
            let color = colors[index % colors.count]
            let bulb = CALayer()
            bulb.bounds = CGRect(x: 0, y: 0, width: 5, height: 5.5)
            bulb.position = point(along + gap / 2, top + 6.5)
            bulb.cornerRadius = 2.5
            bulb.backgroundColor = cg(color)
            bulb.shadowColor = cg(color)
            bulb.shadowOpacity = 1
            bulb.shadowRadius = 4
            bulb.shadowOffset = .zero
            bulb.shadowPath = CGPath(ellipseIn: bulb.bounds.insetBy(dx: -1.5, dy: -1.5), transform: nil)
            inside.addSublayer(bulb)
            if config.animated {
                loop(bulb, "opacity", [1, 0.45, 1], duration: .random(in: 1.8...3.6, using: &random),
                     offset: .random(in: 0...3, using: &random))
            }
            along += gap
            index += 1
        }
        let line = shape(path, stroke: wire, width: 1)
        line.opacity = 0.7
        inside.insertSublayer(line, at: 0)
    }

    // MARK: Christmas: lights and falling snow

    private func christmas(_ config: SceneConfig, _ random: inout SystemRandomNumberGenerator) {
        garland(config, colors: [0xFF4D4D, 0xFFD166, 0x5AA9FF, 0x6BE07A], wire: 0x0B1F16, gap: 30, top: config.vertical ? 4 : 5, &random)
        // The drift accumulates only with the dock at the bottom: upright, the top of the bar is too narrow.
        if !config.vertical {
            let pile = shape(CGMutablePath(), fill: 0xF4F8FF)
            pile.shadowColor = cg(0x5B7A99)
            pile.shadowOpacity = 0.5
            pile.shadowRadius = 1
            pile.shadowOffset = CGSize(width: 0, height: 1)
            outside.addSublayer(pile)
            drift = pile
        }
        guard config.animated else { return }
        // Two layers of flakes, the back one smaller and slower.
        for (count, radius, alpha, duration) in [(16, CGFloat(1.1), CGFloat(0.55), 13.0), (11, 1.7, 0.9, 8.5)] {
            let tile = CGSize(width: 160, height: 160)
            let flakes = SceneArt.flakes(tile: tile, count: count, radius: radius, alpha: alpha, using: &random)
            fall(flakes, tile: tile, drift: 0, duration: duration)
        }
    }

    private func fall(_ image: CGImage?, tile: CGSize, drift: CGFloat, duration: Double) {
        let rain = SceneArt.falling(image, tile: tile, drift: drift, duration: duration)
        inside.addSublayer(rain.layer)
        placers.append(rain.resize)
    }

    // MARK: Costa: sun or moon depending on the hour, sea and seagull

    private func costa(_ config: SceneConfig, _ random: inout SystemRandomNumberGenerator) {
        let hour = config.hour
        let night = hour < 6 || hour >= 18
        // The sky changes color in the late afternoon, at night and before dawn, without darkening
        // the letters too much.
        let tint: (UInt32, CGFloat)? = switch hour {
        case 16, 17: (0xFF9A3D, 0.24)
        case 18, 19: (0xFF5F8A, 0.24)
        case 20...23: (0x4B5FC4, 0.24)
        case 0..<6: (0x1B2A6B, 0.27)
        default: nil
        }
        if let tint {
            let sky = CALayer()
            sky.backgroundColor = cg(tint.0, tint.1)
            inside.addSublayer(sky)
            placers.append { sky.frame = CGRect(origin: .zero, size: $0) }
        }

        let orb = CALayer()
        orb.bounds = CGRect(x: 0, y: 0, width: 13, height: 13)
        if night {
            let moon = CGMutablePath()
            moon.addArc(center: CGPoint(x: 6.5, y: 6.5), radius: 6, startAngle: .pi * 0.35, endAngle: .pi * 1.65, clockwise: false)
            moon.addQuadCurve(to: CGPoint(x: 6.5 + 6 * cos(.pi * 0.35), y: 6.5 + 6 * sin(.pi * 0.35)), control: CGPoint(x: 5, y: 6.5))
            moon.closeSubpath()
            orb.addSublayer(shape(moon, fill: 0xFFFDF0))
        } else {
            orb.cornerRadius = 6.5
            orb.backgroundColor = cg(0xFFC43D)
            orb.shadowColor = cg(0xFFB020)
            orb.shadowOpacity = 1
            orb.shadowRadius = 6
            orb.shadowOffset = .zero
            if config.animated { loop(orb, "shadowRadius", [4, 9, 4], duration: 5) }
        }
        inside.addSublayer(orb)
        // Crosses the bar from sunrise (6 am) to sunset (6 pm); the moon does the same at night.
        let progress = CGFloat((hour + (night ? 6 : -6)) % 24 % 12) / 11
        placers.append { size in
            let height = min(size.height, config.thickness)
            orb.position = CGPoint(x: 14 + (size.width - 28) * progress, y: 6 + height * 0.2 * abs(progress - 0.5) * 2)
        }

        // Sea: three rows of sliding waves, each at its own pace.
        let sea = CALayer()
        inside.addSublayer(sea)
        for (line, depth) in [CGFloat(0.5), 0.36, 0.2].enumerated() {
            let length: CGFloat = 52 + CGFloat(line) * 14
            let path = CGMutablePath()
            var x: CGFloat = -length
            path.move(to: CGPoint(x: x, y: 0))
            while x < span {
                path.addQuadCurve(to: CGPoint(x: x + length / 2, y: 0), control: CGPoint(x: x + length / 4, y: -4.5))
                path.addQuadCurve(to: CGPoint(x: x + length, y: 0), control: CGPoint(x: x + length * 0.75, y: 4.5))
                x += length
            }
            let wave = shape(path, stroke: line == 0 ? 0x4FB6C4 : 0xFFFFFF, width: line == 0 ? 1.6 : 1.3)
            wave.opacity = 0.85
            wave.position = CGPoint(x: 0, y: config.thickness * (0.5 - depth))
            sea.addSublayer(wave)
            if config.animated {
                slide(wave, "transform.translation.x", from: 0, to: line == 1 ? -length : length, duration: 3.5 + Double(line) * 1.3)
            }
        }
        placers.append { sea.position = CGPoint(x: 0, y: $0.height - config.thickness * 0.5) }

        sunReflection(config, rest: progress)

        let gull = CAShapeLayer()
        let wings = { (lift: CGFloat) -> CGPath in
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: -lift))
            path.addQuadCurve(to: CGPoint(x: 6, y: 1), control: CGPoint(x: 3, y: -lift - 2))
            path.addQuadCurve(to: CGPoint(x: 12, y: -lift), control: CGPoint(x: 9, y: -lift - 2))
            return path
        }
        gull.path = wings(3)
        gull.fillColor = nil
        gull.strokeColor = cg(night ? 0xFFFFFF : 0x2E4C5C)
        gull.lineWidth = 1.3
        gull.lineCap = .round
        gull.position = CGPoint(x: -20, y: 9)
        inside.addSublayer(gull)
        guard config.animated else {
            placers.append { gull.position = CGPoint(x: $0.width * 0.3, y: 9) }
            return
        }
        loop(gull, "path", [wings(3), wings(-1), wings(3)], duration: 0.8)
        var builtWidth = -CGFloat.infinity
        placers.append { [weak self] size in
            guard abs(size.width - builtWidth) > 100 else { return }
            builtWidth = size.width
            self?.crossing(gull, from: -20, to: size.width + 20, travel: Double(size.width) / 45, every: Double(size.width) / 45 + 7)
        }
    }

    /// Spot of the sun (or moon) on the bar varnish, with a thin glint on the top edge (on the
    /// left one, on the sides). Without the mouse it sits below the sun or moon (on the sides, it goes down
    /// the bar at its pace); with the mouse on the dock, it goes to where the mouse is.
    private func sunReflection(_ config: SceneConfig, rest: CGFloat) {
        let color: UInt32 = switch config.hour {
        case 16, 17: 0xFF8A2A
        case 18, 19: 0xFF4F82
        case 6..<16: 0xFFA826
        case 20...23: 0x7A62D8
        default: 0x3F5BC4
        }
        let length: CGFloat = 170, across = config.thickness
        let glow = { (along: CGFloat, across: CGFloat, colors: [CGColor]) -> CAGradientLayer in
            let layer = CAGradientLayer()
            layer.type = .radial
            layer.colors = colors
            layer.startPoint = CGPoint(x: 0.5, y: 0.5)
            layer.endPoint = CGPoint(x: 1, y: 1)
            layer.bounds = CGRect(x: 0, y: 0, width: config.vertical ? across : along, height: config.vertical ? along : across)
            return layer
        }
        let spot = CALayer()
        let stain = glow(length, across * 1.5, [cg(color, 0.85), cg(color, 0.35), cg(color, 0)])
        stain.locations = [0, 0.5, 1]
        let glint = glow(length * 0.75, 5, [cg(0xFFFFFF), cg(0xFFFFFF, 0)])
        // The spot's origin is the middle of the bar, in the crosswise direction.
        stain.position = config.vertical ? CGPoint(x: -across * 0.1, y: 0) : CGPoint(x: 0, y: across * 0.1)
        glint.position = config.vertical ? CGPoint(x: 1.5 - across / 2, y: 0) : CGPoint(x: 0, y: 1.5 - across / 2)
        spot.addSublayer(stain)
        spot.addSublayer(glint)
        inside.addSublayer(spot)
        reflection = spot
        reflectionRest = rest
        placers.append { [weak self] _ in self?.placeReflection() }
    }

    private func placeReflection() {
        guard let reflection, let config else { return }
        let size = inside.bounds.size
        let length = config.vertical ? size.height : size.width
        let along = pointer.map { length / 2 + $0 } ?? 14 + (length - 28) * reflectionRest
        reflection.position = config.vertical ? CGPoint(x: size.width / 2, y: along) : CGPoint(x: along, y: size.height / 2)
    }

    /// The reflection follows the mouse with a slight delay and returns slowly when it leaves.
    func follow(_ pointer: CGFloat?) {
        guard pointer != self.pointer else { return }
        self.pointer = pointer
        CATransaction.begin()
        // With the scene stopped the animation would be stuck at the start.
        if root.speed == 0 { CATransaction.setDisableActions(true) }
        CATransaction.setAnimationDuration(pointer == nil ? 0.8 : 0.2)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        placeReflection()
        CATransaction.commit()
    }

    // MARK: Neon Rain: city, cars, rain and sign

    private func neonRain(_ config: SceneConfig, _ random: inout SystemRandomNumberGenerator) {
        // Buildings at the base, with windows that light up and go dark.
        let city = CALayer()
        inside.addSublayer(city)
        let skyline = CGMutablePath()
        var x: CGFloat = 0
        var windows: [(CGRect, UInt32)] = []
        while x < span {
            let width = CGFloat.random(in: 16...34, using: &random)
            let height = config.thickness * .random(in: 0.22...0.62, using: &random)
            skyline.addRect(CGRect(x: x, y: -height, width: width, height: height))
            var row = -height + 4
            while row < -5 {
                var column = x + 3
                while column < x + width - 4 {
                    if Int.random(in: 0..<4, using: &random) == 0 {
                        windows.append((CGRect(x: column, y: row, width: 2.5, height: 3),
                                        [0x00E5FF, 0xFF2E97, 0xFFD866].randomElement(using: &random)!))
                    }
                    column += 6
                }
                row += 7
            }
            x += width + .random(in: 1...4, using: &random)
        }
        city.addSublayer(shape(skyline, fill: 0x2A1A5E))
        let glow = CALayer()
        city.addSublayer(glow)
        lamps.append(glow)
        for (index, window) in windows.enumerated() {
            let light = CALayer()
            light.frame = window.0
            light.backgroundColor = cg(window.1, 0.85)
            glow.addSublayer(light)
            // Only one in five blinks, so it doesn't turn into a string of flashing lights.
            if config.animated, index % 5 == 0 {
                loop(light, "opacity", [1, 1, 0.1, 1], duration: .random(in: 4...11, using: &random),
                     offset: .random(in: 0...8, using: &random))
            }
        }
        placers.append { city.position = CGPoint(x: 0, y: $0.height) }

        if config.animated {
            // Headlights going back and forth along the street, behind the icons.
            let cars: [(UInt32, CGFloat, Bool)] = [(0xFFF3C4, 7, true), (0xFF3B5C, 3, false)]
            let lights = cars.map { color, _, forward -> CAGradientLayer in
                let car = CAGradientLayer()
                car.bounds = CGRect(x: 0, y: 0, width: 22, height: 2)
                car.startPoint = CGPoint(x: forward ? 0 : 1, y: 0.5)
                car.endPoint = CGPoint(x: forward ? 1 : 0, y: 0.5)
                car.colors = [cg(color, 0), cg(color)]
                car.position = CGPoint(x: -30, y: 0)
                inside.addSublayer(car)
                return car
            }
            var builtWidth = -CGFloat.infinity
            placers.append { [weak self] size in
                for (index, car) in lights.enumerated() { car.position.y = size.height - cars[index].1 }
                guard abs(size.width - builtWidth) > 100 else { return }
                builtWidth = size.width
                for (index, car) in lights.enumerated() {
                    let forward = cars[index].2
                    let travel = Double(size.width) / (index == 0 ? 170 : 120)
                    self?.crossing(car, from: forward ? -30 : size.width + 30, to: forward ? size.width + 30 : -30,
                                   travel: travel, every: travel + (index == 0 ? 4 : 6))
                }
            }

            // Upright, the column is narrow: the rain falls straight. Lying flat, slanted.
            let tile = CGSize(width: 128, height: 512)
            let slant = config.vertical ? 0 : tile.width / tile.height
            let rain = SceneArt.image(tile: tile) { context in
                context.setLineCap(.round)
                context.setLineWidth(1)
                for _ in 0..<110 {
                    let x = CGFloat.random(in: 0..<tile.width, using: &random)
                    let y = CGFloat.random(in: 0..<tile.height, using: &random)
                    let length = CGFloat.random(in: 6...13, using: &random)
                    context.setStrokeColor(CGColor(srgbRed: 0.62, green: 0.85, blue: 1, alpha: .random(in: 0.25...0.65, using: &random)))
                    // The context has its origin at the bottom: the top of the drop is the larger y.
                    SceneArt.wrapped(tile) { dx, dy in
                        context.move(to: CGPoint(x: x + dx + length * slant, y: y + dy + length))
                        context.addLine(to: CGPoint(x: x + dx, y: y + dy))
                        context.strokePath()
                    }
                }
            }
            fall(rain, tile: tile, drift: config.vertical ? 0 : -tile.width, duration: 3)
        }

        let sign = CALayer()
        sign.bounds = CGRect(x: 0, y: 0, width: 36, height: 17)
        sign.backgroundColor = cg(0x140A2E)
        sign.cornerRadius = 4
        sign.borderWidth = 1.5
        sign.borderColor = cg(0xFF2E97)
        sign.shadowColor = cg(0xFF2E97)
        sign.shadowOpacity = 0.95
        sign.shadowRadius = 6
        sign.shadowOffset = .zero
        let text = CATextLayer()
        text.string = "24H"
        text.font = NSFont(name: "ChakraPetch-Medium", size: 11) ?? NSFont.monospacedSystemFont(ofSize: 11, weight: .bold)
        text.fontSize = 11
        text.alignmentMode = .center
        text.foregroundColor = cg(0x7DF4FF)
        text.contentsScale = window?.backingScaleFactor ?? 2
        text.frame = CGRect(x: 0, y: 1.5, width: 36, height: 14)
        sign.addSublayer(text)
        outside.addSublayer(sign)
        // During the blackout the sign stays, unlit: the text and the outline disappear.
        let dark = shape(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 36, height: 17), cornerWidth: 4, cornerHeight: 4, transform: nil),
                         fill: 0x140A2E, stroke: 0x4A2B5C, width: 1.5)
        dark.position = .zero
        outside.addSublayer(dark)
        dark.zPosition = -1
        lamps.append(sign)
        // The sign flickers out now and then.
        if config.animated {
            let flicker = CAKeyframeAnimation(keyPath: "opacity")
            flicker.values = [1, 0.25, 1, 0.4, 1, 1]
            flicker.keyTimes = [0, 0.03, 0.06, 0.08, 0.11, 1]
            flicker.duration = 6
            flicker.repeatCount = .infinity
            add(flicker, to: sign, key: "flicker")
        }
        placers.append { _ in
            sign.position = CGPoint(x: 44, y: -5)
            dark.position = CGPoint(x: 26, y: -13.5)
        }
    }

    // MARK: Pixel: stars, cloud and shooting star, all in jumps

    private func pixel(_ config: SceneConfig, _ random: inout SystemRandomNumberGenerator) {
        var along: CGFloat = 10
        while along < span {
            let star = CALayer()
            let side: CGFloat = Bool.random(using: &random) ? 2 : 3
            let across = CGFloat.random(in: 6...max(config.thickness * 0.6, 8), using: &random).rounded()
            // Along the bar: horizontal or upright.
            star.frame = CGRect(x: config.vertical ? across : along, y: config.vertical ? along : across, width: side, height: side)
            star.backgroundColor = cg([0xFFFFFF, 0xFFE27A, 0x9FD8FF].randomElement(using: &random)!)
            inside.addSublayer(star)
            if config.animated {
                loop(star, "opacity", [1, 1, 0.15, 1], duration: .random(in: 2...5, using: &random),
                     offset: .random(in: 0...4, using: &random), steps: true)
            }
            along += .random(in: 14...30, using: &random)
        }

        let clouds = pixelClouds(fill: 0x8E93C4, opacity: 0.55)
        let meteor = CALayer()
        meteor.bounds = CGRect(x: 0, y: 0, width: 4, height: 4)
        meteor.backgroundColor = cg(0xFFFFFF)
        for tail in 1...3 {
            let dot = CALayer()
            dot.frame = CGRect(x: -CGFloat(tail) * 5, y: -CGFloat(tail) * 2, width: 3, height: 3)
            dot.backgroundColor = cg(0xFFE27A, 1 - CGFloat(tail) * 0.27)
            meteor.addSublayer(dot)
        }
        meteor.position = CGPoint(x: -40, y: 0)
        if config.animated { inside.addSublayer(meteor) }
        var builtWidth = -CGFloat.infinity
        placers.append { [weak self] size in
            guard abs(size.width - builtWidth) > 100 else { return }
            builtWidth = size.width
            self?.drift(clouds, across: size.width, animated: config.animated)
            if config.animated {
                self?.crossing(meteor, from: size.width * 0.15, to: size.width * 0.15 + 120, travel: 0.7, every: 9,
                               y: (2, 40))
            }
        }
    }

    // MARK: Pixel meadow: white clouds passing by

    private func meadow(_ config: SceneConfig, _ random: inout SystemRandomNumberGenerator) {
        let clouds = pixelClouds(fill: 0xFFFFFF, opacity: 0.9)
        var builtWidth = -CGFloat.infinity
        placers.append { [weak self] size in
            guard abs(size.width - builtWidth) > 100 else { return }
            builtWidth = size.width
            self?.drift(clouds, across: size.width, animated: config.animated)
        }
    }

    private func pixelClouds(fill: UInt32, opacity: Float) -> [CAShapeLayer] {
        let cloud = CGMutablePath()
        for block in [CGRect(x: 8, y: 0, width: 12, height: 4), CGRect(x: 4, y: 4, width: 24, height: 4), CGRect(x: 0, y: 8, width: 36, height: 4)] {
            cloud.addRect(block)
        }
        return (0..<2).map { _ in
            let layer = shape(cloud, fill: fill)
            layer.opacity = opacity
            inside.addSublayer(layer)
            return layer
        }
    }

    private func drift(_ clouds: [CAShapeLayer], across width: CGFloat, animated: Bool) {
        for (index, layer) in clouds.enumerated() {
            let y = CGFloat(8 + index * 20)
            layer.position = CGPoint(x: width * (index == 0 ? 0.18 : 0.66), y: y)
            guard animated else { continue }
            // In 4-point jumps, like a game background.
            let steps = Array(stride(from: -40 - layer.position.x, through: width - layer.position.x + 4, by: 4))
            let drift = CAKeyframeAnimation(keyPath: "transform.translation.x")
            drift.values = steps
            drift.calculationMode = .discrete
            drift.duration = Double(width + 40) / (index == 0 ? 14 : 9)
            drift.repeatCount = .infinity
            drift.timeOffset = drift.duration * Double((layer.position.x + 40) / (width + 40))
            add(drift, to: layer, key: "drift")
        }
    }

    // MARK: Pieces

    private func cg(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    private func shape(_ path: CGPath, fill: UInt32? = nil, stroke: UInt32? = nil, width: CGFloat = 1) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.path = path
        layer.fillColor = fill.map { cg($0) }
        layer.strokeColor = stroke.map { cg($0) }
        layer.lineWidth = width
        layer.contentsScale = window?.backingScaleFactor ?? 2
        return layer
    }

    private func loop(_ layer: CALayer, _ keyPath: String, _ values: [Any], duration: Double,
                      offset: Double = 0, steps: Bool = false) {
        SceneArt.loop(layer, keyPath, values, duration: duration, offset: offset, steps: steps)
    }

    private func slide(_ layer: CALayer, _ keyPath: String, from: CGFloat, to: CGFloat, duration: Double) {
        SceneArt.slide(layer, keyPath, from: from, to: to, duration: duration)
    }

    private func add(_ animation: CAAnimation, to layer: CALayer, key: String) {
        SceneArt.add(animation, to: layer, key: key)
    }

    /// Crosses the bar in `travel` seconds, every `every`; otherwise it stays at the origin position,
    /// which is outside the clip.
    private func crossing(_ layer: CALayer, from: CGFloat, to: CGFloat, travel: Double, every: Double,
                          y: (CGFloat, CGFloat)? = nil) {
        let x = CABasicAnimation(keyPath: "position.x")
        x.fromValue = from
        x.toValue = to
        var animations: [CAAnimation] = [x]
        if let y {
            let down = CABasicAnimation(keyPath: "position.y")
            down.fromValue = y.0
            down.toValue = y.1
            animations.append(down)
        }
        animations.forEach { $0.duration = travel }
        // Disappears between one pass and the next, even if the origin is inside the bar.
        let visible = CABasicAnimation(keyPath: "opacity")
        visible.fromValue = 1
        visible.toValue = 1
        visible.duration = travel
        animations.append(visible)
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = every
        group.repeatCount = .infinity
        layer.opacity = 0
        add(group, to: layer, key: "crossing")
    }
}

/// Pieces used by the dock scene and by the snow over the desktop. Coordinates have the origin at the top.
enum SceneArt {
    /// Flake tile, at 2x.
    static func flakes(tile: CGSize, count: Int, radius: CGFloat, alpha: CGFloat,
                       using random: inout SystemRandomNumberGenerator) -> CGImage? {
        image(tile: tile) { context in
            context.setFillColor(CGColor(gray: 1, alpha: alpha))
            for _ in 0..<count {
                let center = CGPoint(x: .random(in: 0..<tile.width, using: &random), y: .random(in: 0..<tile.height, using: &random))
                let r = radius * .random(in: 0.7...1.2, using: &random)
                wrapped(tile) { dx, dy in
                    context.fillEllipse(in: CGRect(x: center.x - r + dx, y: center.y - r + dy, width: r * 2, height: r * 2))
                }
            }
        }
    }

    /// Image of a tile, at 2x.
    static func image(tile: CGSize, draw: (CGContext) -> Void) -> CGImage? {
        guard let context = CGContext(data: nil, width: Int(tile.width * 2), height: Int(tile.height * 2),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: 2, y: 2)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        draw(context)
        return context.makeImage()
    }

    /// Draws in the neighboring copies too, so what crosses the tile edge shows up on the other side.
    static func wrapped(_ tile: CGSize, _ draw: (CGFloat, CGFloat) -> Void) {
        for dx in [-tile.width, 0, tile.width] {
            for dy in [-tile.height, 0, tile.height] { draw(dx, dy) }
        }
    }

    /// Rain or snow: a tile repeated over the whole area, moving down one tile per cycle
    /// (`drift` moves sideways and must be a multiple of the width, so the cycle doesn't jump).
    /// `resize` covers an area of that size.
    static func falling(_ image: CGImage?, tile: CGSize, drift: CGFloat, duration: Double)
        -> (layer: CALayer, resize: (CGSize) -> Void) {
        let piece = CALayer()
        piece.contents = image
        piece.frame = CGRect(x: -tile.width, y: -tile.height, width: tile.width, height: tile.height)
        let column = CAReplicatorLayer()
        column.addSublayer(piece)
        column.instanceTransform = CATransform3DMakeTranslation(0, tile.height, 0)
        let grid = CAReplicatorLayer()
        grid.addSublayer(column)
        grid.instanceTransform = CATransform3DMakeTranslation(tile.width, 0, 0)
        slide(grid, "transform.translation.y", from: 0, to: tile.height, duration: duration)
        if drift != 0 { slide(grid, "transform.translation.x", from: 0, to: drift, duration: duration) }
        return (grid, { size in
            column.instanceCount = Int(size.height / tile.height) + 3
            grid.instanceCount = Int((size.width + abs(drift)) / tile.width) + 3
        })
    }

    /// Looping animation between the values.
    static func loop(_ layer: CALayer, _ keyPath: String, _ values: [Any], duration: Double,
                     offset: Double = 0, steps: Bool = false) {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = values
        animation.duration = duration
        animation.timeOffset = offset
        animation.repeatCount = .infinity
        if steps { animation.calculationMode = .discrete }
        add(animation, to: layer, key: keyPath)
    }

    static func slide(_ layer: CALayer, _ keyPath: String, from: CGFloat, to: CGFloat, duration: Double) {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.repeatCount = .infinity
        add(animation, to: layer, key: keyPath)
    }

    /// A background decoration doesn't need 120 frames: at 30 the WindowServer composites much less.
    static func add(_ animation: CAAnimation, to layer: CALayer, key: String) {
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
        layer.add(animation, forKey: key)
    }
}

extension CALayer {
    /// Freezes this tree's animations where they are, or resumes from there.
    func setFrozen(_ frozen: Bool) {
        if frozen, speed != 0 {
            timeOffset = convertTime(CACurrentMediaTime(), from: nil)
            speed = 0
        } else if !frozen, speed == 0 {
            let pausedAt = timeOffset
            speed = 1
            timeOffset = 0
            beginTime = 0
            beginTime = convertTime(CACurrentMediaTime(), from: nil) - pausedAt
        }
    }
}
