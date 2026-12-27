import AppKit
import SwiftUI

/// How a widget's panel comes out of the dock.
enum PanelOpening: String, CaseIterable, Identifiable {
    case standard, liquid, popover
    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return String(localized: "Default")
        case .liquid: return String(localized: "Liquid")
        case .popover: return "Popover"
        }
    }

    var detail: String {
        switch self {
        case .standard: return String(localized: "Comes out of the dock and stays joined to it.")
        case .liquid: return String(localized: "Wells up from the dock like a drop and opens into the panel.")
        case .popover: return String(localized: "A separate card, just above the dock.")
        }
    }

    /// A panel joined to the dock by a seam, with its feet spreading over the bar.
    var isFused: Bool { self != .popover }

    var duration: TimeInterval {
        switch self {
        case .standard: return 0.14
        case .liquid: return 0.75
        case .popover: return 0.12
        }
    }

    /// Fraction of the opening at which the content starts to appear.
    var contentDelay: Double {
        switch self {
        case .standard: return 0.55
        case .liquid: return 0.6
        case .popover: return 0.4
        }
    }

    /// Opening keyframes: instant (0 to 1), width and height as a fraction of the finished panel.
    var keyframes: [(time: Double, width: CGFloat, height: CGFloat)] {
        switch self {
        case .standard: return [(0, 0.7, 0.08), (0.4, 0.9, 0.62), (0.7, 0.98, 0.9), (1, 1, 1)]
        // Measured on a reference video: it rises without overshooting.
        case .liquid: return [(0, 0.3, 0), (0.17, 0.34, 0.22), (0.33, 0.4, 0.35), (0.5, 0.52, 0.51),
                              (0.67, 0.68, 0.65), (0.83, 0.9, 0.86), (1, 1, 1)]
        case .popover: return [(0, 0.6, 0.6), (0.5, 0.9, 0.9), (1, 1, 1)]
        }
    }

    /// Width and height at instant `t`, between the keyframes.
    func size(at t: Double) -> (width: CGFloat, height: CGFloat) {
        let frames = keyframes
        guard let next = frames.firstIndex(where: { $0.time >= t }), next > 0 else {
            let edge = t <= 0 ? frames[0] : frames[frames.count - 1]
            return (edge.width, edge.height)
        }
        let a = frames[next - 1], b = frames[next]
        let f = CGFloat((t - a.time) / (b.time - a.time))
        return (a.width + (b.width - a.width) * f, a.height + (b.height - a.height) * f)
    }

    /// Top radius at instant `t`. In Liquid the top is a dome until 65% of the time and from there closes,
    /// in a straight line, to the theme's radius.
    func topRadius(at t: Double, half: CGFloat, height: CGFloat, foot: CGFloat, theme: CGFloat) -> CGFloat {
        guard self == .liquid else { return theme }
        let dome = max(min(half, height - foot), 0)
        let flat = CGFloat(min(max((t - 0.65) / 0.35, 0), 1))
        return dome + (theme - dome) * flat
    }

    /// Timings of the real opening, in seconds.
    func timing(reduceMotion: Bool) -> PanelTiming {
        if reduceMotion { return PanelTiming(contour: 0, fade: 0.12, contentDelay: 0, contentFade: 0) }
        return PanelTiming(contour: duration, fade: self == .popover ? duration : 0.05,
                           contentDelay: duration * contentDelay,
                           // In Liquid the content comes in from 60% to 85%.
                           contentFade: self == .liquid ? duration * 0.25 : 0.1)
    }

    /// Sample duration in Settings: Liquid in real time, the short ones three times slower.
    var sampleDuration: TimeInterval { self == .liquid ? duration : duration * 3 }
}

struct PanelTiming: Equatable {
    /// Outline duration; zero doesn't animate it.
    var contour: TimeInterval
    /// Window fade.
    var fade: TimeInterval
    /// When the content starts to appear and how long it takes.
    var contentDelay: TimeInterval
    var contentFade: TimeInterval
}

/// The panel outline. In dock coordinates: `u` along the bar, `v` away from it.
struct PanelOutline: Equatable {
    /// Half width of the body and its height.
    var half: CGFloat
    var height: CGFloat
    var radius: CGFloat
    /// Foot on each side: negative flares outward (joined to the bar), positive rounds the corner (detached).
    var foot: CGFloat

    private var fittedFoot: CGFloat {
        let half = max(half, 1)
        let height = max(height, 2)
        return max(min(foot, half, height / 2), -height / 2)
    }

    /// How far the foot actually rises on a body of this size.
    var rise: CGFloat { abs(fittedFoot) }

    /// Where the outline touches the bar, from one foot tip to the other, with the center at `center`.
    func base(center: CGFloat) -> ClosedRange<CGFloat> {
        let reach = max(half, 1) - fittedFoot
        return center - reach ... center + reach
    }

    /// `point` maps (u, v) to the drawer's coordinates. When open, the bar side is not stroked.
    func path(center: CGFloat, closed: Bool = true, _ point: (CGFloat, CGFloat) -> CGPoint) -> CGPath {
        let half = max(half, 1)
        let height = max(height, 2)
        let foot = fittedFoot
        let rise = self.rise
        let radius = max(min(radius, half, height - rise), 0)
        let left = center - half, right = center + half
        let path = CGMutablePath()
        path.move(to: point(left + foot, 0))
        path.addQuadCurve(to: point(left, rise), control: point(left, 0))
        path.addLine(to: point(left, height - radius))
        path.addQuadCurve(to: point(left + radius, height), control: point(left, height))
        path.addLine(to: point(right - radius, height))
        path.addQuadCurve(to: point(right, height - radius), control: point(right, height))
        path.addLine(to: point(right, rise))
        path.addQuadCurve(to: point(right - foot, 0), control: point(right, 0))
        if closed { path.closeSubpath() }
        return path
    }
}

/// The outline at one instant: the shape and where its center sits along the bar, in the window.
struct PanelPose: Equatable {
    var outline: PanelOutline
    var center: CGFloat

    /// The midpoint between two: `f` from 0 (`a`) to 1 (`b`).
    static func mix(_ a: PanelPose, _ b: PanelPose, _ f: CGFloat) -> PanelPose {
        func lerp(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * f }
        return PanelPose(outline: PanelOutline(half: lerp(a.outline.half, b.outline.half),
                                               height: lerp(a.outline.height, b.outline.height),
                                               radius: lerp(a.outline.radius, b.outline.radius),
                                               foot: lerp(a.outline.foot, b.outline.foot)),
                         center: lerp(a.center, b.center))
    }
}

/// Clips the panel to the outline and tells its shape at each instant.
struct PanelShape: Equatable {
    /// Room on each side for the foot, in themes outside the mock; mock themes use their own (`panelFoot`).
    static let footSize: CGFloat = 14
    static let closingDuration: TimeInterval = 0.09
    /// Overlap of the joined panel into the bar: the glass shines 1 px where the window ends, and the clip
    /// hides it.
    static let lip: CGFloat = 2

    let opening: PanelOpening
    let edge: DockEdge
    let size: CGSize
    /// There is enough straight bar under the panel for the feet; without it, the bottom corners round off.
    var joined: Bool
    let radius: CGFloat
    /// Room on each side, added to the content of the joined panel: the foot measures this or the radius,
    /// whichever is smaller.
    var foot: CGFloat = PanelShape.footSize

    private var length: CGFloat { edge.isVertical ? size.height : size.width }
    private var overlap: CGFloat { opening.isFused ? Self.lip : 0 }
    private var depth: CGFloat { (edge.isVertical ? size.width : size.height) - overlap }

    /// Width and height as a fraction of the finished panel.
    func pose(width: CGFloat, height: CGFloat, at t: Double = 1) -> PanelPose {
        let inset = opening.isFused ? foot : 0
        var outline = PanelOutline(half: (length / 2 - inset) * width, height: depth * height, radius: radius,
                                   foot: opening.isFused && joined ? -min(inset, radius) : radius)
        outline.radius = opening.topRadius(at: t, half: outline.half, height: outline.height,
                                           foot: outline.rise, theme: radius)
        return PanelPose(outline: outline, center: length / 2)
    }

    /// The shape at instant `t` of the opening.
    func pose(at t: Double) -> PanelPose {
        let size = opening.size(at: t)
        return pose(width: size.width, height: size.height, at: t)
    }

    /// Layer with its origin at the bottom left. `v` counts from the base of the outline, after the overlap.
    private func point(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
        let v = v + overlap
        switch edge {
        case .bottom: return CGPoint(x: u, y: v)
        case .left: return CGPoint(x: v, y: u)
        case .right: return CGPoint(x: size.width - v, y: u)
        }
    }

    func path(_ pose: PanelPose) -> CGPath {
        pose.outline.path(center: pose.center) { point($0, $1) }
    }

    /// The border line: the dome, the sides and the feet, half a point inward so it fits whole in the window.
    func borderPath(_ pose: PanelPose) -> CGPath {
        lineOutline(pose).path(center: pose.center, closed: false) { point($0, $1 + 0.5) }
    }

    private func lineOutline(_ pose: PanelPose) -> PanelOutline {
        var outline = pose.outline
        outline.half -= 0.5
        outline.height -= 1
        outline.radius -= 0.5
        return outline
    }

    /// How far from each end of the bar the feet must stay: the whole corner radius. Closer than that the
    /// continuous corner has dropped more than the joined panel reaches into the bar.
    static func barCorner(_ bar: CGRect) -> CGFloat { min(bar.width, bar.height) * 0.3 }

    /// Window corner on screen, before fitting to the straight stretch of the bar. Joined, the outline goes
    /// one point into the bar, with no gap; detached, a space is left. The visible area keeps the outline
    /// 8 pt from its edge.
    static func origin(size: CGSize, item: CGRect, bar: CGRect, edge: DockEdge, visible: CGRect, fused: Bool) -> CGPoint {
        let lip = fused ? Self.lip : 0
        let gap: CGFloat = fused ? -1 - lip : 10
        var area = visible.insetBy(dx: 8, dy: 8)
        var origin: CGPoint
        // On the dock side the limit drops by the overlap, which isn't seen.
        switch edge {
        case .bottom:
            origin = CGPoint(x: item.midX - size.width / 2, y: bar.maxY + gap)
            area.origin.y -= lip
            area.size.height += lip
        case .left:
            origin = CGPoint(x: bar.maxX + gap, y: item.midY - size.height / 2)
            area.origin.x -= lip
            area.size.width += lip
        case .right:
            origin = CGPoint(x: bar.minX - gap - size.width, y: item.midY - size.height / 2)
            area.size.width += lip
        }
        origin.x = min(max(origin.x, area.minX), area.maxX - size.width)
        origin.y = min(max(origin.y, area.minY), area.maxY - size.height)
        return origin
    }

    /// Stretch of the bar between the tips of the foot line, counted from the bar's start (the left, or the
    /// top on a side dock). `panel` and `bar` come from the screen, with y up; nil if the panel doesn't reach
    /// the bar.
    func seam(_ pose: PanelPose, panel: CGRect, bar: CGRect) -> ClosedRange<CGFloat>? {
        // Where the line starts, not the outline, which passes half a point from it: the bar ends there.
        let base = lineOutline(pose).base(center: pose.center)
        let start = edge.isVertical ? bar.maxY - panel.minY - base.upperBound : panel.minX + base.lowerBound - bar.minX
        let from = max(start, 0)
        let to = min(start + base.upperBound - base.lowerBound, edge.isVertical ? bar.height : bar.width)
        return from < to ? from ... to : nil
    }

    /// Closing only shrinks the outline from where it is; when open, it ends at 0.9 × 0.6.
    static func closed(_ pose: PanelPose) -> PanelPose {
        var pose = pose
        pose.outline.half *= 0.9
        pose.outline.height *= 0.6
        return pose
    }

    /// Core Animation's `easeIn` curve, Bezier (0.42; 0) (1; 1): how far it got at fraction `x` of the time.
    static func easeIn(_ x: Double) -> Double {
        // `x` grows with parameter `s`: finds `s` by bisection and returns its `y`.
        var low = 0.0, high = 1.0
        for _ in 0..<30 {
            let s = (low + high) / 2, u = 1 - s
            if 3 * u * u * s * 0.42 + 3 * u * s * s + s * s * s < x { low = s } else { high = s }
        }
        let s = (low + high) / 2
        return s * s * (3 - 2 * s)
    }
}

/// What the outline does in the opening: from the start or, if the panel changed size midway, from where
/// it was.
struct PanelCourse {
    let shape: PanelShape
    private(set) var start: Double = 0
    private var origin: PanelPose?

    init(shape: PanelShape) { self.shape = shape }

    func pose(at t: Double) -> PanelPose {
        let target = shape.pose(at: t)
        // At the end it is the new outline, with no rounding leftover from the blend.
        guard let origin, t < 1, start < 1 else { return target }
        return .mix(origin, target, CGFloat(min(max((t - start) / (1 - start), 0), 1)))
    }

    /// New size at instant `t`. `shift` is how far the old center moved in the new window's coordinates.
    func redirected(to shape: PanelShape, at t: Double, shift: CGFloat) -> PanelCourse {
        var from = pose(at: t)
        from.center += shift
        var course = PanelCourse(shape: shape)
        course.start = t
        course.origin = from
        return course
    }

}

/// A panel's clip and line, placed frame by frame: on opening and on closing. It is not a Core Animation
/// animation: in an opaque theme the window is only recomposited when the process commits, and the panel
/// would stall.
final class PanelContour: NSObject {
    private var course: PanelCourse
    private let mask: CAShapeLayer
    private let line: CAShapeLayer?
    /// The last pose set on the clip; nil before the first. It is the one the bar and the pet follow.
    private(set) var applied: PanelPose?
    /// Clock time the opening started; nil outside it.
    private var openedAt: CFTimeInterval?
    private var closing: (from: PanelPose, at: CFTimeInterval)?
    private var link: CADisplayLink?
    /// Called on every frame of the loop.
    var onFrame: (() -> Void)?

    init(shape: PanelShape, mask: CAShapeLayer, line: CAShapeLayer?) {
        course = PanelCourse(shape: shape)
        self.mask = mask
        self.line = line
    }

    var shape: PanelShape { course.shape }
    var isRunning: Bool { link != nil }
    /// The outline currently in the clip, in window coordinates.
    var path: CGPath? { applied.map(shape.path) }

    /// Stretch of the bar covered by the outline in the clip; nil leaves the whole border.
    func seam(panel: CGRect, bar: CGRect) -> ClosedRange<CGFloat>? {
        guard shape.opening.isFused, let applied else { return nil }
        return shape.seam(applied, panel: panel, bar: bar)
    }

    /// Starts the opening at `now`, already on the first frame; with no motion (nil), sets the finished
    /// outline.
    func open(at now: CFTimeInterval?) {
        openedAt = now
        apply(course.pose(at: now == nil ? 1 : 0))
    }

    /// New size: midway through the opening it carries on from where it is and ends at the same time; after
    /// it, it goes straight there. `shift` is how far the old center moved in the new window's coordinates.
    func reshape(_ shape: PanelShape, shift: CGFloat, at now: CFTimeInterval) {
        guard shape != self.shape else { return }
        let t = openedAt.map { instant(since: $0, at: now) } ?? 1
        if t < 1 {
            course = course.redirected(to: shape, at: t, shift: shift)
        } else {
            course = PanelCourse(shape: shape)
            // Before the first frame, only the shape changes.
            if applied == nil { return }
        }
        apply(course.pose(at: t))
    }

    /// Closes from what is in the clip; false if nothing had been set.
    func close(at now: CFTimeInterval) -> Bool {
        openedAt = nil
        guard let applied else { return false }
        closing = (applied, now)
        return true
    }

    /// Sets the frame for instant `now`; false, and the loop stops, when there is nothing left to move.
    @discardableResult
    func tick(at now: CFTimeInterval) -> Bool {
        if let closing {
            let t = min((now - closing.at) / PanelShape.closingDuration, 1)
            apply(.mix(closing.from, PanelShape.closed(closing.from), CGFloat(PanelShape.easeIn(t))))
            if t < 1 { return true }
            self.closing = nil
        } else if let openedAt {
            let t = instant(since: openedAt, at: now)
            apply(course.pose(at: t))
            if t < 1 { return true }
            self.openedAt = nil
        }
        stop()
        return false
    }

    /// Calls `tick` on every frame of `view`'s screen, until it finishes or until `stop`.
    func follow(_ view: NSView) {
        stop()
        let link = view.displayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func step() {
        tick(at: CACurrentMediaTime())
        onFrame?()
    }

    private func instant(since start: CFTimeInterval, at now: CFTimeInterval) -> Double {
        min(max((now - start) / shape.opening.duration, 0), 1)
    }

    private func apply(_ pose: PanelPose) {
        applied = pose
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.path = shape.path(pose)
        line?.path = shape.borderPath(pose)
        CATransaction.commit()
    }
}

/// The panel content appears after the outline has grown.
final class PanelReveal: ObservableObject {
    @Published var content = false
    private var pending: DispatchWorkItem?

    func show(after delay: TimeInterval, fade: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in
            if fade > 0 {
                withAnimation(.easeOut(duration: fade)) { self?.content = true }
            } else {
                self?.content = true
            }
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Panel closed early: the content no longer appears.
    func cancel() { pending?.cancel() }
}

// MARK: Sample in Settings

/// Card with a drawing of the opening; hovering shows the motion.
struct PanelOpeningCard: View {
    let opening: PanelOpening
    let selected: Bool
    let select: () -> Void
    @State private var progress = 1.0

    var body: some View {
        Button(action: select) {
            VStack(spacing: 6) {
                ZStack(alignment: .bottom) {
                    Capsule().fill(Color.primary.opacity(0.18)).frame(width: 96, height: 14)
                    PanelOpeningSample(opening: opening, progress: progress)
                        .fill(Color.accentColor.opacity(0.75))
                        .frame(width: 60, height: 40)
                        .padding(.bottom, opening.isFused ? 13 : 18)
                        .offset(x: 14)
                }
                .frame(height: 64, alignment: .bottom)
                Text(opening.title).font(.callout.weight(.medium))
                Text(opening.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { inside in
            guard inside else { return }
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { progress = 0 }
            DispatchQueue.main.async {
                withAnimation(.linear(duration: opening.sampleDuration)) { progress = 1 }
            }
        }
    }
}

private struct PanelOpeningSample: Shape {
    let opening: PanelOpening
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let size = opening.size(at: progress)
        var outline = PanelOutline(half: (rect.width / 2 - 8) * size.width, height: rect.height * size.height, radius: 8,
                                   foot: opening.isFused ? -8 : 8)
        outline.radius = opening.topRadius(at: progress, half: outline.half, height: outline.height,
                                           foot: outline.rise, theme: 8)
        return Path(outline.path(center: rect.midX) { CGPoint(x: $0, y: rect.maxY - $1) })
    }
}
