import AppKit
import SwiftUI
import Testing
@testable import MeuDock

/// F13, S1: the panel sprouts from the dock as in the approved mock.
@Suite struct PanelOpeningTests {
    /// The moments in the criterion 2 table: instant, width and height.
    private let table: [(Double, CGFloat, CGFloat)] = [
        (0, 0.30, 0), (0.17, 0.34, 0.22), (0.33, 0.40, 0.35), (0.50, 0.52, 0.51),
        (0.67, 0.68, 0.65), (0.83, 0.90, 0.86), (1, 1, 1),
    ]

    private func shape(_ opening: PanelOpening = .liquid, edge: DockEdge = .bottom, width: CGFloat = 400, height: CGFloat = 260,
                       joined: Bool = true, radius: CGFloat = 22) -> PanelShape {
        let size = edge.isVertical ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        return PanelShape(opening: opening, edge: edge, size: size, joined: joined, radius: radius)
    }

    private func close(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.001) -> Bool { abs(a - b) <= tolerance }

    private func elements(_ path: CGPath) -> [(type: CGPathElementType, points: [CGPoint])] {
        var list: [(type: CGPathElementType, points: [CGPoint])] = []
        path.applyWithBlock { pointer in
            let element = pointer.pointee
            let count: Int
            switch element.type {
            case .moveToPoint, .addLineToPoint: count = 1
            case .addQuadCurveToPoint: count = 2
            case .addCurveToPoint: count = 3
            default: count = 0
            }
            list.append((element.type, (0..<count).map { element.points[$0] }))
        }
        return list
    }

    /// The joined panel reaches 1 pt into the bar, so the bar can't drop more than that under its feet.
    @Test(arguments: [32, 38, 48, 64, 96] as [CGFloat])
    func feetStayOnTheBar(icon: CGFloat) {
        let bar = CGRect(x: 0, y: 0, width: 600, height: icon + DockMetrics.padding * 2)
        let path = RoundedRectangle(cornerRadius: bar.height * 0.3, style: .continuous).path(in: bar)
        let corner = PanelShape.barCorner(bar)
        #expect(path.contains(CGPoint(x: bar.minX + corner, y: bar.minY + 1)))
        #expect(path.contains(CGPoint(x: bar.maxX - corner, y: bar.minY + 1)))
    }

    /// The outline of a panel with its two layers, without a screen.
    private func layers(_ panel: PanelShape) -> (contour: PanelContour, mask: CAShapeLayer, line: CAShapeLayer) {
        let mask = CAShapeLayer(), line = CAShapeLayer()
        return (PanelContour(shape: panel, mask: mask, line: line), mask, line)
    }

    private func close(_ a: PanelPose?, _ b: PanelPose) -> Bool {
        guard let a else { return false }
        return close(a.center, b.center) && close(a.outline.half, b.outline.half) && close(a.outline.height, b.outline.height)
            && close(a.outline.radius, b.outline.radius) && close(a.outline.foot, b.outline.foot)
    }

    @Test func liquidLastsSeventyFiveHundredths() {
        #expect(PanelOpening.liquid.duration == 0.75)
        #expect(PanelOpening.liquid.timing(reduceMotion: false).contour == 0.75)
        // The outline moves until 0.75 s after the start, and not one frame more.
        let panel = shape()
        let (contour, mask, _) = layers(panel)
        contour.open(at: 100)
        #expect(contour.tick(at: 100.74))
        #expect(mask.path != panel.path(panel.pose(at: 1)))
        #expect(!contour.tick(at: 100.7501))
        #expect(mask.path == panel.path(panel.pose(at: 1)))
    }

    @Test func liquidFollowsTheTableWithoutSteppingBack() {
        for (time, width, height) in table {
            let size = PanelOpening.liquid.size(at: time)
            #expect(close(size.width, width), "width at \(time)")
            #expect(close(size.height, height), "height at \(time)")
        }
        var last = PanelOpening.liquid.size(at: 0)
        for step in 0...100 {
            let size = PanelOpening.liquid.size(at: Double(step) / 100)
            #expect(size.width >= last.width && size.height >= last.height, "stepped back at \(step)%")
            #expect(size.width <= 1 && size.height <= 1, "overshot at \(step)%")
            last = size
        }
        // What goes into the clip passes through the table moments and the dome at 65%, without going back.
        let panel = shape()
        let full = panel.pose(at: 1).outline
        let (moments, _, _) = layers(panel)
        moments.open(at: 0)
        for (time, width, height) in table {
            moments.tick(at: time * 0.75)
            let outline = moments.applied!.outline
            #expect(close(outline.half, full.half * width), "cutout width at \(time)")
            #expect(close(outline.height, full.height * height), "cutout height at \(time)")
        }
        let (contour, _, _) = layers(panel)
        contour.open(at: 0)
        var shown = contour.applied!.outline
        for step in 1...100 {
            contour.tick(at: Double(step) / 100 * 0.75)
            let outline = contour.applied!.outline
            #expect(outline.half >= shown.half && outline.height >= shown.height, "the cutout stepped back at \(step)%")
            #expect(outline.half <= full.half && outline.height <= full.height, "the cutout overshot at \(step)%")
            if step == 65 { #expect(close(outline.radius, min(outline.half, outline.height - outline.rise))) }
            shown = outline
        }
    }

    @Test func liquidDomeWithAndWithoutFeet() {
        // Half widths 100 and 40: the first is limited by height, the second by width.
        for (half, height, foot) in [(CGFloat(150), CGFloat(120), CGFloat(14)), (40, 200, 14)] {
            let dome = min(half, height - foot)
            for time in [0, 0.17, 0.4, 0.65] {
                let radius = PanelOpening.liquid.topRadius(at: time, half: half, height: height, foot: foot, theme: 22)
                #expect(close(radius, dome), "dome at \(time)")
            }
            // From there to 100%, in a straight line to the theme radius.
            for part in [0.25, 0.5, 0.75, 1] {
                let radius = PanelOpening.liquid.topRadius(at: 0.65 + 0.35 * part, half: half, height: height, foot: foot, theme: 22)
                #expect(close(radius, dome + (22 - dome) * CGFloat(part)), "straight line at \(part)")
            }
        }
        for joined in [true, false] {
            let panel = shape(joined: joined, radius: 12)
            let final = panel.pose(at: 1).outline
            #expect(close(final.radius, 12))
            // The foot always uses the theme radius: flared outward on the bar, rounded without it.
            #expect(final.foot == (joined ? -12 : 12))
            for time in [0.33, 0.5, 0.65] {
                let outline = panel.pose(at: time).outline
                #expect(outline.foot == final.foot, "the foot does not become a dome at \(time)")
                #expect(close(outline.radius, min(outline.half, outline.height - outline.rise)), "dome at \(time)")
                #expect(close(outline.rise, 12))
                #expect(outline.radius > 12)
            }
        }
        for opening in [PanelOpening.standard, .popover] {
            #expect(shape(opening).pose(at: 0.3).outline.radius == 22)
        }
    }

    @Test func contentEntersBetweenSixtyAndEightyFive() {
        let timing = PanelOpening.liquid.timing(reduceMotion: false)
        #expect(abs(timing.contentDelay - 0.60 * 0.75) < 0.0001)
        #expect(abs(timing.contentDelay + timing.contentFade - 0.85 * 0.75) < 0.0001)
    }

    @Test func defaultAndPopoverDoNotChange() {
        #expect(PanelOpening.standard.duration == 0.14)
        #expect(PanelOpening.popover.duration == 0.12)
        let today: [(PanelOpening, [(Double, CGFloat, CGFloat)], Double)] = [
            (.standard, [(0, 0.7, 0.08), (0.4, 0.9, 0.62), (0.7, 0.98, 0.9), (1, 1, 1)], 0.55),
            (.popover, [(0, 0.6, 0.6), (0.5, 0.9, 0.9), (1, 1, 1)], 0.4),
        ]
        for (opening, frames, delay) in today {
            #expect(opening.keyframes.map(\.time) == frames.map(\.0))
            #expect(opening.keyframes.map(\.width) == frames.map(\.1))
            #expect(opening.keyframes.map(\.height) == frames.map(\.2))
            #expect(opening.contentDelay == delay)
            let panel = shape(opening)
            let full = panel.pose(at: 1).outline
            let (contour, _, _) = layers(panel)
            contour.open(at: 0)
            for (time, width, height) in frames {
                contour.tick(at: time * opening.duration)
                let outline = contour.applied!.outline
                #expect(close(outline.half, full.half * width), "cutout width at \(time)")
                #expect(close(outline.height, full.height * height), "cutout height at \(time)")
            }
            let (timed, _, _) = layers(panel)
            timed.open(at: 0)
            #expect(timed.tick(at: opening.duration - 0.001))
            #expect(!timed.tick(at: opening.duration))
            #expect(opening.timing(reduceMotion: false).contentFade == 0.1)
        }
        #expect(PanelOpening.standard.timing(reduceMotion: false).fade == 0.05)
        #expect(PanelOpening.popover.timing(reduceMotion: false).fade == 0.12)
    }

    @Test func borderColorOfTheSixThemes() {
        #expect(DockTheme.glass.panelEdge == ThemeEdge(hex: 0xFFFFFF, opacity: 0.40))
        #expect(DockTheme.clearGlass.panelEdge == ThemeEdge(hex: 0xFFFFFF, opacity: 0.60))
        #expect(DockTheme.frosted.panelEdge == ThemeEdge(hex: 0xFFFFFF, opacity: 0.22))
        #expect(DockTheme.black.panelEdge == ThemeEdge(hex: 0xFFFFFF, opacity: 0.13))
        #expect(DockTheme.lumno.panelEdge == ThemeEdge(hex: 0xD99A2B, opacity: 0.47))
        #expect(DockTheme.bento.panelEdge == ThemeEdge(hex: 0xFFFFFF, opacity: 0.10))
        // The stored names (door 1).
        #expect(DockTheme.clearGlass.rawValue == "clearGlass")
        #expect(DockTheme.frosted.rawValue == "frosted")
        // Without capture, the surface edge remains.
        for theme in [DockTheme.thickSlab, .vivid, .cafe, .christmas, .costa, .neonRain, .pixel, .pixelMeadow] {
            #expect(theme.panelEdge == nil)
        }
    }

    @Test func borderStaysOpenOnTheBarSide() {
        for (edge, joined) in [DockEdge.bottom, .left, .right].flatMap({ edge in [(edge, true), (edge, false)] }) {
            let panel = shape(edge: edge, joined: joined)
            // Along the bar and away from the outline base, whatever the dock side.
            func place(_ point: CGPoint) -> (u: CGFloat, v: CGFloat) {
                switch edge {
                case .bottom: return (point.x, point.y - PanelShape.lip)
                case .left: return (point.y, point.x - PanelShape.lip)
                case .right: return (point.y, panel.size.width - point.x - PanelShape.lip)
                }
            }
            for time in [0.33, 0.65, 1] {
                let pose = panel.pose(at: time)
                let line = elements(panel.borderPath(pose))
                let fill = elements(panel.path(pose))
                // The same segments as the clip (feet, sides and top), without what closes on the bar side.
                #expect(fill.last?.type == .closeSubpath)
                #expect(line.map(\.type) == fill.dropLast().map(\.type))
                for (a, b) in zip(line, fill) {
                    for (p, q) in zip(a.points, b.points) {
                        #expect(abs(p.x - q.x) <= 1 && abs(p.y - q.y) <= 1, "the line left the contour at \(time)")
                    }
                }
                let ends = [line.first!.points.last!, line.last!.points.last!].map(place)
                // Starts and ends touching the bar, one tip on each side.
                for end in ends { #expect(close(end.v, 0.5)) }
                #expect(ends[0].u < pose.center && ends[1].u > pose.center)
                // No segment runs along the bar.
                var previous = ends[0]
                for element in line.dropFirst() {
                    let next = place(element.points.last!)
                    #expect(!(previous.v < 1 && next.v < 1), "stroke between the panel and the bar")
                    previous = next
                }
                let points = line.flatMap(\.points).map(place)
                #expect(close(points.map(\.v).max()!, max(pose.outline.height, 2) - 0.5))
                #expect(close(points.map(\.u).min()!, pose.center - pose.outline.half + 0.5 + min(pose.outline.foot, 0), 0.51))
                #expect(close(points.map(\.u).max()!, pose.center + pose.outline.half - 0.5 - min(pose.outline.foot, 0), 0.51))
            }
            // The line moves with the clip: both from the same instant, the line always open.
            let (contour, mask, line) = layers(panel)
            contour.open(at: 0)
            for step in 0...45 {
                contour.tick(at: Double(step) / 60)
                let pose = contour.applied!
                #expect(mask.path == panel.path(pose), "\(step)")
                #expect(line.path == panel.borderPath(pose), "\(step)")
                #expect(!elements(line.path!).contains { $0.type == .closeSubpath })
            }
        }
    }

    @Test func openingSamplesOverTime() {
        #expect(abs(PanelOpening.liquid.sampleDuration - 0.75) < 0.0001)
        #expect(abs(PanelOpening.standard.sampleDuration - 0.42) < 0.0001)
        #expect(abs(PanelOpening.popover.sampleDuration - 0.36) < 0.0001)
    }

    @Test func liquidText() {
        #expect(PanelOpening.liquid.detail == "Wells up from the dock like a drop and opens into the panel.")
    }

    @Test func reduceMotionOnlyFades() {
        for opening in PanelOpening.allCases {
            #expect(opening.timing(reduceMotion: true) == PanelTiming(contour: 0, fade: 0.12, contentDelay: 0, contentFade: 0))
        }
        // Without motion, the finished outline comes in at once, with no loop, and resizing goes straight
        // to the new one.
        let panel = shape(), bigger = shape(width: 460, height: 300)
        let (contour, mask, line) = layers(panel)
        contour.open(at: nil)
        #expect(mask.path == panel.path(panel.pose(at: 1)))
        #expect(line.path == panel.borderPath(panel.pose(at: 1)))
        #expect(!contour.tick(at: 1))
        contour.reshape(bigger, shift: 30, at: 2)
        #expect(mask.path == bigger.path(bigger.pose(at: 1)))
        #expect(line.path == bigger.borderPath(bigger.pose(at: 1)))
    }

    @Test func resizingMidwayContinuesFromThatInstant() {
        for edge in [DockEdge.bottom, .left, .right] { resizeMidway(edge) }
    }

    private func resizeMidway(_ edge: DockEdge) {
        let start = 0.4
        let first = PanelCourse(shape: shape(edge: edge, width: 300, height: 200))
        let bigger = shape(edge: edge, width: 360, height: 280)
        // The window grew 60 pt on both sides: the previous center moved 30 in the new coordinates.
        let next = first.redirected(to: bigger, at: start, shift: 30)

        // Starts exactly from where it was on screen.
        var now = first.pose(at: start)
        now.center += 30
        #expect(next.pose(at: start) == now)
        // Without jumping to the end.
        let soon = next.pose(at: start + 0.01).outline
        #expect(abs(soon.height - now.outline.height) < 10)
        #expect(abs(soon.half - now.outline.half) < 10)
        // And arrives at the new size.
        #expect(next.pose(at: 1) == bigger.pose(at: 1))
        var last = next.pose(at: start).outline
        for step in 1...50 {
            let outline = next.pose(at: start + (1 - start) * Double(step) / 50).outline
            #expect(outline.height >= last.height - 0.001 && outline.half >= last.half - 0.001)
            last = outline
        }

        // Changed again before the end: starts from where the second one was.
        let third = next.redirected(to: first.shape, at: 0.7, shift: -30)
        var there = next.pose(at: 0.7)
        there.center -= 30
        #expect(third.pose(at: 0.7) == there)

        // In the clip, without restarting: moves only what is left and ends 0.75 s after the start.
        let (contour, mask, line) = layers(first.shape)
        contour.open(at: 0)
        contour.tick(at: start * 0.75)
        contour.reshape(bigger, shift: 30, at: start * 0.75)
        #expect(close(contour.applied, now))
        #expect(mask.path == bigger.path(contour.applied!))
        #expect(line.path == bigger.borderPath(contour.applied!))
        #expect(contour.tick(at: 0.74))
        #expect(!contour.tick(at: 0.75))
        #expect(mask.path == bigger.path(bigger.pose(at: 1)))
        #expect(line.path == bigger.borderPath(bigger.pose(at: 1)))

        // Two changes before the end: the same arrival time.
        let (twice, twiceMask, _) = layers(first.shape)
        twice.open(at: 0)
        twice.reshape(bigger, shift: 30, at: start * 0.75)
        twice.reshape(first.shape, shift: -30, at: 0.7 * 0.75)
        #expect(close(twice.applied, there))
        #expect(twice.tick(at: 0.74))
        #expect(!twice.tick(at: 0.75))
        #expect(twiceMask.path == first.shape.path(first.shape.pose(at: 1)))
    }

    @Test func closingMidwayOnlyShrinks() {
        #expect(PanelShape.closingDuration == 0.09)
        let panel = shape()
        let course = PanelCourse(shape: panel)
        let full = panel.pose(at: 1).outline
        for time in [0, 0.17, 0.5, 0.65, 0.83, 1] {
            let now = course.pose(at: time)
            let end = PanelShape.closed(now)
            #expect(end.outline.half <= now.outline.half, "width grew at \(time)")
            #expect(end.outline.height <= now.outline.height, "height grew at \(time)")
            let box = panel.path(now).boundingBoxOfPath.insetBy(dx: -0.001, dy: -0.001)
            #expect(box.contains(panel.path(end).boundingBoxOfPath), "the contour left where it was at \(time)")
            let (contour, mask, line) = layers(panel)
            contour.open(at: 0)
            contour.tick(at: time * 0.75)
            let from = contour.applied!
            #expect(close(from, now))
            #expect(contour.close(at: 10))
            #expect(contour.tick(at: 10))
            // Starts from what is in the clip, not from the finished panel.
            #expect(mask.path == panel.path(from))
            #expect(line.path == panel.borderPath(from))
            var shown = from.outline
            for step in 1...5 {
                #expect(contour.tick(at: 10 + 0.09 * Double(step) / 6))
                let outline = contour.applied!.outline
                #expect(outline.half <= shown.half && outline.height <= shown.height, "grew while closing at \(time)")
                #expect(mask.path == panel.path(contour.applied!))
                #expect(line.path == panel.borderPath(contour.applied!))
                shown = outline
            }
            // Lasts 0.09 s and ends at the closed outline.
            #expect(!contour.tick(at: 10.0901))
            #expect(mask.path == panel.path(PanelShape.closed(from)))
            #expect(line.path == panel.borderPath(PanelShape.closed(from)))
        }
        // At 17% (0.34 × 0.22) it only shrinks.
        let early = course.pose(at: 0.17).outline
        #expect(close(early.half, full.half * 0.34))
        #expect(close(early.height, full.height * 0.22))
        #expect(PanelShape.closed(course.pose(at: 0.17)).outline.height < early.height)
        // Open, ends at 0.9 × 0.6, as before.
        #expect(panel.path(PanelShape.closed(course.pose(at: 1))) == panel.path(panel.pose(width: 0.9, height: 0.6)))
    }

    @Test func panelRadiusAndFootByTheme() {
        // (theme, panel radius, foot): the six from the mock and those that stay as they were (AC 3).
        let expected: [(DockTheme, CGFloat, CGFloat)] = [
            (.glass, 24, 16), (.clearGlass, 24, 16), (.frosted, 24, 16), (.black, 24, 16), (.lumno, 24, 16), (.bento, 20, 16),
            (.thickSlab, 22, 14), (.vivid, 22, 14), (.cafe, 22, 14), (.christmas, 22, 14), (.costa, 22, 14),
            (.neonRain, 22, 14), (.pixel, 4, 4), (.pixelMeadow, 4, 4),
        ]
        #expect(expected.count == DockTheme.allCases.count)
        for (theme, radius, foot) in expected {
            #expect(theme.panelRadius == radius, "\(theme.rawValue)")
            // The surface asks for the radius before the theme adjustment, and arrives at the same value.
            #expect(theme.cornerRadius(theme.panelRadiusBase) == radius, "\(theme.rawValue)")
            let panel = PanelShape(opening: .liquid, edge: .bottom, size: CGSize(width: 400, height: 260), joined: true,
                                   radius: theme.panelRadius, foot: theme.panelFoot)
            let outline = panel.pose(at: 1).outline
            #expect(outline.radius == radius, "\(theme.rawValue)")
            #expect(outline.rise == foot, "\(theme.rawValue)")
            // The inset on each side is the same the view reserves for the feet.
            #expect(outline.half == 200 - theme.panelFoot, "\(theme.rawValue)")
        }
    }

    /// The bar and the window of a 400 × 260 panel on it, on screen, with y pointing up.
    private func screen(_ edge: DockEdge) -> (bar: CGRect, frame: CGRect) {
        switch edge {
        case .bottom: return (CGRect(x: 100, y: 6, width: 900, height: 80), CGRect(x: 300, y: 85, width: 400, height: 260))
        case .left: return (CGRect(x: 6, y: 100, width: 80, height: 900), CGRect(x: 85, y: 400, width: 260, height: 400))
        case .right: return (CGRect(x: 1700, y: 100, width: 80, height: 900), CGRect(x: 1441, y: 400, width: 260, height: 400))
        }
    }

    @Test func barBorderOpensBetweenTheFeet() {
        // Screen with y pointing up; the panel goes one point into the bar, as in the app (AC 7).
        for edge in [DockEdge.bottom, .left, .right] {
            let (bar, frame) = screen(edge)
            let panel = shape(edge: edge, width: 400, height: 260, radius: 24)
            // Start of the panel along the bar, counted from its left (or top).
            let start: CGFloat = edge.isVertical ? bar.maxY - frame.maxY : frame.minX - bar.minX
            // Open, from one tip of the foot line to the other, half a point inward on each side.
            #expect(panel.seam(panel.pose(at: 1), panel: frame, bar: bar) == (start + 0.5) ... (start + 399.5), "\(edge)")
            // While opening it follows the width, always around the middle.
            var last: CGFloat = 0
            for step in 0...20 {
                let pose = panel.pose(at: Double(step) / 20)
                let gap = panel.seam(pose, panel: frame, bar: bar)!
                let width = gap.upperBound - gap.lowerBound
                let tips = lineTips(panel, pose)
                #expect(close(width, tips.upperBound - tips.lowerBound), "\(edge) \(step)")
                #expect(close(gap.lowerBound + width / 2, start + 200), "\(edge) \(step)")
                #expect(width >= last)
                last = width
            }
            // Without feet (short bar), goes from one round corner to the other.
            let loose = shape(edge: edge, width: 400, height: 260, joined: false, radius: 24)
            let gap = loose.seam(loose.pose(at: 1), panel: frame, bar: bar)!
            #expect(gap == (start + 14 + 24.5) ... (start + 400 - 14 - 24.5), "\(edge)")
            // Never goes past the ends of the bar.
            let narrow = CGRect(x: bar.minX, y: bar.minY, width: edge.isVertical ? 80 : 350, height: edge.isVertical ? 350 : 80)
            if let clipped = panel.seam(panel.pose(at: 1), panel: frame, bar: narrow) {
                #expect(clipped.lowerBound >= 0 && clipped.upperBound <= 350)
            }
        }
    }

    /// Where the line of the feet starts and ends, along the bar, in the panel window's coordinates.
    private func lineTips(_ panel: PanelShape, _ pose: PanelPose) -> ClosedRange<CGFloat> {
        let line = elements(panel.borderPath(pose))
        let ends = [line.first!.points.last!, line.last!.points.last!].map { panel.edge.isVertical ? $0.y : $0.x }
        return ends.min()! ... ends.max()!
    }

    @Test func barCutoutNeverGoesPastTheFeet() {
        for edge in [DockEdge.bottom, .left, .right] {
            let (bar, frame) = screen(edge)
            let panel = shape(edge: edge, width: 400, height: 260, radius: 24)
            let (contour, _, line) = layers(panel)
            /// The tips of the line that is in the layer, counted like the stretch.
            func tips() -> ClosedRange<CGFloat> {
                let list = elements(line.path!)
                let ends = [list.first!.points.last!, list.last!.points.last!].map { edge.isVertical ? $0.y : $0.x }
                // On a side dock the stretch counts from the top of the bar, and the window counts from the bottom.
                if edge.isVertical { return (bar.maxY - frame.minY - ends.max()!) ... (bar.maxY - frame.minY - ends.min()!) }
                return (frame.minX - bar.minX + ends.min()!) ... (frame.minX - bar.minX + ends.max()!)
            }
            // Nothing put in the clip, the edge stays whole.
            #expect(contour.seam(panel: frame, bar: bar) == nil, "\(edge)")
            contour.open(at: 0)
            var last: CGFloat = 0
            for step in 0...89 {
                contour.tick(at: Double(step) / 120)
                let gap = contour.seam(panel: frame, bar: bar)!
                // The stretch is that of the line drawn in this frame, never wider than it.
                #expect(close(gap.lowerBound, tips().lowerBound) && close(gap.upperBound, tips().upperBound), "\(edge) \(step)")
                // It only grows: the bar, drawn one frame later, doesn't go past the line either.
                #expect(gap.upperBound - gap.lowerBound >= last, "\(edge) \(step)")
                last = gap.upperBound - gap.lowerBound
            }
            // Open, zero gap: the bar line ends where the foot line begins.
            contour.tick(at: 0.75)
            #expect(contour.seam(panel: frame, bar: bar) == tips(), "\(edge)")
            #expect(contour.seam(panel: frame, bar: bar) == panel.seam(panel.pose(at: 1), panel: frame, bar: bar), "\(edge)")
        }
    }

    /// From where to where the path goes, counted from the window edge on the dock side.
    private func reach(_ path: CGPath, _ panel: PanelShape) -> ClosedRange<CGFloat> {
        let box = path.boundingBoxOfPath
        switch panel.edge {
        case .bottom: return box.minY ... box.maxY
        case .left: return box.minX ... box.maxX
        case .right: return (panel.size.width - box.maxX) ... (panel.size.width - box.minX)
        }
    }

    /// F13.8: the glass shines where the window ends; joined, it goes past the outline on the dock side.
    @Test func joinedContourStartsAfterTheOverlap() {
        #expect(PanelShape.lip == 2)
        for opening in PanelOpening.allCases {
            for edge in [DockEdge.bottom, .left, .right] {
                for joined in [true, false] {
                    let panel = shape(opening, edge: edge, joined: joined)
                    let window = edge.isVertical ? panel.size.width : panel.size.height
                    let start: CGFloat = opening.isFused ? 2 : 0
                    for time in [0, 0.33, 0.65, 1] {
                        let fill = reach(panel.path(panel.pose(at: time)), panel)
                        #expect(close(fill.lowerBound, start), "\(opening) \(edge) \(joined) \(time)")
                        let line = reach(panel.borderPath(panel.pose(at: time)), panel)
                        #expect(close(line.lowerBound, start + 0.5), "\(opening) \(edge) \(joined) \(time)")
                    }
                    // Open, the top touches the opposite edge of the window.
                    #expect(close(reach(panel.path(panel.pose(at: 1)), panel).upperBound, window), "\(opening) \(edge)")
                    #expect(close(reach(panel.borderPath(panel.pose(at: 1)), panel).upperBound, window - 0.5), "\(opening) \(edge)")
                }
            }
        }
    }

    @Test func joinedContourStaysWhereItWasOnScreen() {
        for edge in [DockEdge.bottom, .left, .right] {
            let bar = screen(edge).bar
            let item = CGRect(x: bar.midX - 20, y: bar.midY - 20, width: 40, height: 40)
            /// From the inner edge of the bar to the outline base; negative, the panel goes into it.
            func distance(_ opening: PanelOpening, visible: CGRect) -> CGFloat {
                let size = edge.isVertical ? CGSize(width: 262, height: 400) : CGSize(width: 400, height: 262)
                let panel = PanelShape(opening: opening, edge: edge, size: size, joined: true, radius: 24)
                let origin = PanelShape.origin(size: size, item: item, bar: bar, edge: edge, visible: visible,
                                               fused: opening.isFused)
                let box = panel.path(panel.pose(at: 1)).boundingBoxOfPath.offsetBy(dx: origin.x, dy: origin.y)
                switch edge {
                case .bottom: return box.minY - bar.maxY
                case .left: return box.minX - bar.maxX
                case .right: return bar.minX - box.maxX
                }
            }
            let open = CGRect(x: 0, y: 0, width: 1800, height: 1100)
            // The visible area starts where the bar ends: the 8 pt limit catches the panel.
            let tight: CGRect
            switch edge {
            case .bottom: tight = CGRect(x: 0, y: bar.maxY, width: 1800, height: 1000)
            case .left: tight = CGRect(x: bar.maxX, y: 0, width: 1600, height: 1100)
            case .right: tight = CGRect(x: 0, y: 0, width: bar.minX, height: 1100)
            }
            for opening in [PanelOpening.liquid, .standard] {
                #expect(distance(opening, visible: open) == -1, "\(opening) \(edge)")
                // As before the overhang: what stops 8 pt from the edge is the outline, not the window.
                #expect(distance(opening, visible: tight) == 8, "\(opening) \(edge)")
            }
            #expect(distance(.popover, visible: open) == 10, "\(edge)")
            #expect(distance(.popover, visible: tight) == 10, "\(edge)")
        }
    }

    @Test @MainActor func contentGetsTheOverlapOnTheDockSide() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MeuDockTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for edge in [DockEdge.bottom, .left, .right] {
            func size(_ opening: PanelOpening) -> CGSize {
                NSHostingView(rootView: WidgetPanelRoot(content: .folder(folder), opening: opening, edge: edge, theme: .lumno,
                                                        reveal: PanelReveal())).fittingSize
            }
            let loose = size(.popover)
            for opening in [PanelOpening.liquid, .standard] {
                let fused = size(opening)
                let depth = edge.isVertical ? fused.width - loose.width : fused.height - loose.height
                let length = edge.isVertical ? fused.height - loose.height : fused.width - loose.width
                // Away from the bar only the overhang, which the clip hides; along it, the two feet.
                #expect(depth == PanelShape.lip, "\(opening) \(edge)")
                #expect(length == 2 * DockTheme.lumno.panelFoot, "\(opening) \(edge)")
            }
        }
    }

    @Test func barBorderVanishesOnlyAlongTheSpan() {
        // View coordinates (y pointing down) on a 300 × 80 (or 80 × 300) bar.
        for edge in [DockEdge.bottom, .left, .right] {
            let size = edge.isVertical ? CGSize(width: 80, height: 300) : CGSize(width: 300, height: 80)
            let mask = SeamMask(gap: 100...200, dock: edge).path(in: CGRect(origin: .zero, size: size))
            /// A point on the edge, at `u` from the start, on the side the panel touches or on the other.
            func rim(_ u: CGFloat, far: Bool = false) -> CGPoint {
                switch edge {
                case .bottom: return CGPoint(x: u, y: far ? 79.5 : 0.5)
                case .left: return CGPoint(x: far ? 0.5 : 79.5, y: u)
                case .right: return CGPoint(x: far ? 79.5 : 0.5, y: u)
                }
            }
            #expect(!mask.contains(rim(101), eoFill: true) && !mask.contains(rim(199), eoFill: true), "\(edge)")
            #expect(mask.contains(rim(99), eoFill: true) && mask.contains(rim(201), eoFill: true), "\(edge)")
            // The edge on the other side stays whole.
            #expect(mask.contains(rim(150, far: true), eoFill: true), "\(edge)")
            // With the panel closed, the edge is whole again.
            let whole = SeamMask(gap: nil, dock: edge).path(in: CGRect(origin: .zero, size: size))
            #expect(whole.contains(rim(150), eoFill: true), "\(edge)")
        }
    }

    @Test func animationStartsAtTheOpeningInstant() {
        let panel = shape()
        let (contour, mask, line) = layers(panel)
        contour.open(at: 100)
        // The first frame comes in right away, in the clip and in the line: no full panel before it.
        #expect(mask.path == panel.path(panel.pose(at: 0)))
        #expect(line.path == panel.borderPath(panel.pose(at: 0)))
        // Time counts from the instant of opening, not from the first tick.
        contour.tick(at: 100.3)
        #expect(close(contour.applied, panel.pose(at: 0.4)))
        #expect(mask.path == panel.path(contour.applied!))
        #expect(line.path == panel.borderPath(contour.applied!))
        // Redirected midway, both continue on the same clock.
        let bigger = shape(width: 460, height: 300)
        contour.reshape(bigger, shift: 30, at: 100.3)
        var from = panel.pose(at: 0.4)
        from.center += 30
        #expect(close(contour.applied, from))
        #expect(mask.path == bigger.path(contour.applied!))
        #expect(line.path == bigger.borderPath(contour.applied!))
    }

    /// F13.7: in an opaque theme nothing recomposes the window without a commit; each frame must reach
    /// the layers.
    @Test @MainActor func eachTickMovesTheCutoutAndTheLine() {
        for opening in PanelOpening.allCases {
            for edge in [DockEdge.bottom, .left, .right] {
                let (bar, frame) = screen(edge)
                let panel = shape(opening, edge: edge)
                let (contour, mask, line) = layers(panel)
                #expect(mask.path == nil && line.path == nil && contour.applied == nil)
                contour.open(at: 0)
                contour.follow(NSView())
                #expect(contour.isRunning)
                var ticks = 0
                var moving = true
                while moving && ticks < 100 {
                    let before = (mask: mask.path, line: line.path)
                    ticks += 1
                    moving = contour.tick(at: Double(ticks) / 60)
                    #expect(mask.path != before.mask, "\(opening) \(edge): the cutout stopped at tick \(ticks)")
                    #expect(line.path != before.line, "\(opening) \(edge): the line stopped at tick \(ticks)")
                }
                // Ends at the opening time, with the final outline, and the loop stops.
                #expect(ticks == Int((opening.duration * 60).rounded(.up)), "\(opening)")
                #expect(!contour.isRunning)
                #expect(mask.path == panel.path(panel.pose(at: 1)))
                #expect(line.path == panel.borderPath(panel.pose(at: 1)))
                #expect(mask.animationKeys() == nil && line.animationKeys() == nil)
                // Only the joined panel opens the bar edge.
                #expect((contour.seam(panel: frame, bar: bar) != nil) == opening.isFused)
            }
        }
    }

    @Test @MainActor func closingOnePanelLeavesTheOtherAlone() {
        let (old, oldMask, _) = layers(shape())
        old.open(at: 0)
        old.tick(at: 0.5)
        let from = old.applied!
        old.follow(NSView())
        old.stop()
        #expect(!old.isRunning)
        #expect(old.close(at: 0.5))
        // Another panel opens while the first one closes.
        let (new, newMask, _) = layers(shape(width: 300, height: 200))
        new.open(at: 0.52)
        let first = newMask.path
        old.tick(at: 0.56)
        #expect(newMask.path == first)
        let closing = oldMask.path
        new.tick(at: 0.7)
        #expect(oldMask.path == closing)
        #expect(!old.tick(at: 1))
        #expect(old.applied == PanelShape.closed(from))
        // Closed before there is anything in the clip, there is nothing to move.
        let (unseen, unseenMask, _) = layers(shape())
        #expect(!unseen.close(at: 0))
        #expect(unseenMask.path == nil)
    }

    @Test func closingAcceleratesLikeEaseIn() {
        var first: [Float] = [0, 0], second: [Float] = [0, 0]
        let curve = CAMediaTimingFunction(name: .easeIn)
        curve.getControlPoint(at: 1, values: &first)
        curve.getControlPoint(at: 2, values: &second)
        for step in 0...20 {
            let s = Double(step) / 20
            func bezier(_ a: Float, _ b: Float) -> Double {
                let u = 1 - s
                return 3 * u * u * s * Double(a) + 3 * u * s * s * Double(b) + s * s * s
            }
            #expect(abs(PanelShape.easeIn(bezier(first[0], second[0])) - bezier(first[1], second[1])) < 0.0001, "\(step)")
        }
        // And closing moves along it: at half the time, the outline has covered less than a third of the way.
        let panel = shape()
        let (contour, _, _) = layers(panel)
        contour.open(at: nil)
        contour.close(at: 0)
        contour.tick(at: 0.045)
        let full = panel.pose(at: 1)
        #expect(close(contour.applied, .mix(full, PanelShape.closed(full), CGFloat(PanelShape.easeIn(0.5)))))
        #expect(PanelShape.easeIn(0.5) < 1.0 / 3)
    }

    @Test @MainActor func contentDoesNotAppearAfterClosing() async throws {
        let open = PanelReveal()
        open.show(after: 0.05, fade: 0.1)
        let closed = PanelReveal()
        closed.show(after: 0.05, fade: 0.1)
        closed.cancel()
        try await Task.sleep(for: .milliseconds(300))
        // What stayed open shows the content: the wait was enough.
        #expect(open.content)
        #expect(!closed.content)
    }
}
