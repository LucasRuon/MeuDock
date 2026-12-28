import AppKit
import Combine
import SwiftUI
import Testing
@testable import MeuDock

// The icons are at rest while a panel of the dock is open, and the panel anchors where the item sits at rest.
// Nothing here uses DockStore or DockSettings: the entries are made up and the settings are arguments.

/// 52 pt icons that magnify to 84 pt, 4 pt apart.
private let maxScale: CGFloat = 84.0 / 52.0

private func app(_ name: String) -> DockEntry {
    let item = DockAppItem(url: URL(fileURLWithPath: "/does-not-exist/\(name).app"), name: name, pinned: true,
                           pid: nil, isActive: false, isHidden: false)
    return DockEntry(id: name, kind: .app(item))
}

private func widget(_ widget: DockWidget) -> DockEntry { DockEntry(id: widget.entryID, kind: .widget(widget)) }

private let folder = DockEntry(id: "folder", kind: .folder(URL(fileURLWithPath: "/does-not-exist/folder")))
private let group = DockEntry(id: "group", kind: .group(URL(fileURLWithPath: "/does-not-exist/group"),
                                                        DockGroup(name: "Group"), running: false))
private let separator = DockEntry(id: "separator", kind: .separator)
private let airDrop = widget(DockWidget(.airDrop))
private let trash = DockEntry(id: "trash", kind: .trash)

/// One of each thing that can be on the bar. Every slot is 52 pt but the separator's, which is 14 pt: 406 pt in
/// all.
private let mixed = [app("a"), app("b"), app("c"), folder, group, separator, airDrop, trash]
/// The center of each, from the middle of the bar.
private let centers: [CGFloat] = [-177, -121, -65, -9, 47, 84, 121, 177]

/// A bar with its middle at x 500, the pointer at `along` from there.
private func dock(pointerAt along: CGFloat) -> DockLayoutModel {
    let layout = DockLayoutModel()
    layout.iconSize = 52
    layout.barFrame = CGRect(x: 289, y: 126, width: 422, height: 68)
    layout.pointer = CGPoint(x: 500 + along, y: 160)
    return layout
}

private func scales(_ layout: DockLayoutModel, setting: Bool = true) -> [CGFloat] {
    layout.scales(of: mixed, setting: setting, maxScale: maxScale, vertical: false)
}

private let atRest = [CGFloat](repeating: 1, count: 8)

/// Three items with these lengths along the bar, 4 pt apart, centered on 500; `across` is the other axis.
private func line(_ lengths: [CGFloat], vertical: Bool = false, across: CGFloat = 134) -> [CGRect] {
    var start = 500 - (lengths.reduce(0, +) + 4 * CGFloat(lengths.count - 1)) / 2
    return lengths.map { length in
        defer { start += length + 4 }
        return vertical ? CGRect(x: across, y: start, width: 52, height: length)
            : CGRect(x: start, y: across, width: length, height: 52)
    }
}

/// A dock that has published these frames, in the order given.
private func dock(showing entries: [DockEntry], at frames: [CGRect]) -> DockLayoutModel {
    let layout = DockLayoutModel()
    layout.iconSize = 52
    layout.frames = Dictionary(uniqueKeysWithValues: zip(entries.map(\.id), frames))
    return layout
}

/// The bar of the mounted dock: the real item view, scales and animation, without the stores of `DockRootView`.
private struct Bar: View {
    @ObservedObject var layout: DockLayoutModel
    let entries: [DockEntry]

    var body: some View {
        let scales = layout.scales(of: entries, setting: true, maxScale: maxScale, vertical: false)
        HStack(alignment: .bottom, spacing: DockMetrics.spacing) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                // The drop highlight covers the whole icon: it is what gets measured in the pixels.
                DockEntryView(entry: entry, scale: scales[index], baseSize: layout.iconSize, edge: .bottom,
                              hovered: false, launching: false, dragging: false, dropTarget: true, trashFull: false,
                              iconRevision: 0, showIndicator: false, indicatorStyle: .theme, indicatorColor: nil,
                              windowCount: 1, badge: nil)
            }
        }
        .modifier(DockMagnificationAnimation(active: layout.magnifies(true)))
        .background(GeometryReader { geo in
            Color.clear.preference(key: DockFramesKey.self, value: [DockRootView.barKey: geo.frame(in: .named("dock"))])
        })
    }
}

/// `Bar` in an off-screen window, which is never shown.
@MainActor private final class MountedBar {
    let layout = DockLayoutModel()
    private let window: NSWindow
    private let host: NSHostingView<AnyView>

    init(_ entries: [DockEntry]) {
        let layout = layout
        layout.iconSize = 52
        let root = Bar(layout: layout, entries: entries)
            .frame(width: 400, height: 200)
            .coordinateSpace(name: "dock")
            .onPreferenceChange(DockFramesKey.self) { frames in
                var items = frames
                layout.barFrame = items.removeValue(forKey: DockRootView.barKey) ?? layout.barFrame
                layout.frames = items
            }
        host = NSHostingView(rootView: AnyView(root))
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 400, height: 200),
                          styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        run(0.1)
    }

    /// Lets the view draw for a while. On the run loop, so no other test gets in between and delays a sample.
    func run(_ seconds: TimeInterval) {
        let end = Date(timeIntervalSinceNow: seconds)
        repeat {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        } while Date() < end
    }

    /// The width of each icon as drawn now, which follows the animation; the published frames don't.
    func drawnWidths() -> [CGFloat] {
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        // A row that crosses every icon, at rest or magnified, clear of the rounded corners.
        let y = Int((layout.barFrame.maxY - 26) * scale)
        var widths: [CGFloat] = []
        var length = 0
        for x in 0...bitmap.pixelsWide {
            if x < bitmap.pixelsWide, bitmap.colorAt(x: x, y: y)!.alphaComponent > 0.1 {
                length += 1
            } else if length > 0 {
                widths.append(CGFloat(length) / scale)
                length = 0
            }
        }
        return widths
    }
}

private func close(_ a: [CGFloat], _ b: [CGFloat], _ tolerance: CGFloat) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= tolerance }
}

@Suite @MainActor struct DockMagnificationTests {
    @Test func openPanelKeepsEveryIconAtRest() {
        // App and Trash menus, folder, group and widget: any item's panel, the pointer anywhere along the bar.
        let panels = ["a", "trash", "folder", "group", airDrop.id]
        for along in centers {
            let layout = dock(pointerAt: along)
            #expect(layout.magnifies(true))
            #expect(scales(layout).contains { $0 > 1 }, "no panel, pointer at \(along)")
            for id in panels {
                layout.openWidgetID = id
                #expect(!layout.magnifies(true))
                #expect(scales(layout) == atRest, "\(id), pointer at \(along)")
            }
        }
        // Without a panel: the icon under the pointer at full size and its neighbors part of the way.
        let open = scales(dock(pointerAt: -121))
        #expect(abs(open[1] - maxScale) < 1e-9)
        #expect(open[0] > 1.3 && open[0] < maxScale && abs(open[0] - open[2]) < 1e-9, "\(open)")
        // The other reasons to be at rest still hold.
        let layout = dock(pointerAt: -121)
        #expect(scales(layout, setting: false) == atRest)
        layout.editing = true
        #expect(scales(layout) == atRest)
        layout.editing = false
        layout.pointer = nil
        #expect(scales(layout) == atRest)
    }

    @Test func iconsShrinkWithinThreeTenthsOfASecond() {
        let groups = ["left", "middle", "right"].map {
            DockEntry(id: $0, kind: .group(URL(fileURLWithPath: "/does-not-exist/\($0)"), DockGroup(name: $0), running: false))
        }
        let bar = MountedBar(groups)
        let rest: [CGFloat] = [52, 52, 52]
        #expect(close(bar.drawnWidths(), rest, 0.5), "\(bar.drawnWidths())")
        bar.layout.pointer = CGPoint(x: bar.layout.barFrame.midX, y: bar.layout.barFrame.midY)
        bar.run(0.4)
        // 84 pt under the pointer, and the neighbors, 56 pt away, at 70.6 pt.
        #expect(close(bar.drawnWidths(), [70.6, 84, 70.6], 0.75), "\(bar.drawnWidths())")

        let opened = Date()
        bar.layout.openWidgetID = "middle"
        var samples: [(time: TimeInterval, widths: [CGFloat])] = []
        repeat {
            bar.run(0.02)
            samples.append((Date().timeIntervalSince(opened), bar.drawnWidths()))
        } while samples.last!.time < 0.45
        let shrunk = samples.firstIndex { close($0.widths, rest, 0.5) }
        #expect(shrunk.map { samples[$0].time <= 0.3 } == true, "\(samples)")
        #expect(samples[(shrunk ?? 0)...].allSatisfy { close($0.widths, rest, 0.5) }, "\(samples)")
        #expect(close(groups.map { bar.layout.frames[$0.id]?.width ?? 0 }, rest, 0.5))

        // The pointer goes on moving over the bar, and over where the panel is.
        let middle = bar.layout.barFrame.midX
        for (x, y) in [(-56, 0), (0, 0), (30, -40), (56, 0)] as [(CGFloat, CGFloat)] {
            bar.layout.pointer = CGPoint(x: middle + x, y: bar.layout.barFrame.midY + y)
            bar.run(0.05)
            #expect(close(bar.drawnWidths(), rest, 0.5), "pointer at \(x), \(y): \(bar.drawnWidths())")
        }
    }

    @Test func otherDockStillMagnifies() {
        // The pointer is at the center of the second icon on both monitors; the panel is open on one.
        let withPanel = dock(pointerAt: -121), other = dock(pointerAt: -121)
        // A step of each monitor's mouse loop: only the first one's zone and icons are at rest.
        #expect(!withPanel.follow(openPanel: "b", clickPending: false, overPreview: true))
        #expect(other.follow(openPanel: nil, clickPending: false, overPreview: false))
        #expect(scales(withPanel) == atRest)
        #expect(other.magnifies(true))
        #expect(abs(scales(other)[1] - 84.0 / 52.0) < 1e-9, "\(scales(other))")
    }

    @Test func magnificationReturnsWhenThePanelCloses() {
        let layout = dock(pointerAt: -121)
        let pointer = layout.pointer
        layout.openWidgetID = "b"
        #expect(scales(layout) == atRest)
        layout.openWidgetID = nil
        #expect(layout.pointer == pointer)
        #expect(abs(scales(layout)[1] - maxScale) < 1e-9, "\(scales(layout))")
        // Over the separator or the widget, that item stays as it is; the icons around it magnify.
        for (index, along) in [(5, CGFloat(84)), (6, 121)] {
            let layout = dock(pointerAt: along)
            layout.openWidgetID = airDrop.id
            layout.openWidgetID = nil
            let result = scales(layout)
            #expect(result[index] == 1, "\(mixed[index].id): \(result)")
            #expect(result[4] > 1 && result[7] > 1, "\(result)")
        }

        // Step by step, as the mouse loop goes: the step that sees the panel closed magnifies, with the pointer
        // never leaving.
        let still = dock(pointerAt: -121)
        #expect(!still.follow(openPanel: "b", clickPending: false, overPreview: false))
        still.track(pointer, frozen: false)
        #expect(scales(still) == atRest)
        // The zone of that step is the bar alone; from the next one it takes the overflow again.
        #expect(!still.follow(openPanel: nil, clickPending: false, overPreview: false))
        #expect(abs(scales(still)[1] - maxScale) < 1e-9, "\(scales(still))")
        #expect(still.follow(openPanel: nil, clickPending: false, overPreview: false))
        // After a menu, which kept the pointer where it was, the same step also takes the new position.
        #expect(!still.follow(openPanel: "a", clickPending: false, overPreview: false))
        still.track(CGPoint(x: 435, y: 160), frozen: true)
        #expect(still.pointer == pointer)
        _ = still.follow(openPanel: nil, clickPending: false, overPreview: false)
        still.track(CGPoint(x: 435, y: 160), frozen: false)
        #expect(abs(scales(still)[2] - maxScale) < 1e-9, "\(scales(still))")

        // A click that closes the panel and opens nothing: at rest until it is handled, then magnified again.
        let click = dock(pointerAt: -121)
        _ = click.follow(openPanel: "b", clickPending: false, overPreview: false)
        click.heldAtRest = true
        for _ in 0..<3 {
            #expect(!click.follow(openPanel: nil, clickPending: true, overPreview: true))
            #expect(scales(click) == atRest)
        }
        #expect(!click.follow(openPanel: nil, clickPending: false, overPreview: false))
        #expect(abs(scales(click)[1] - maxScale) < 1e-9, "\(scales(click))")
        #expect(click.follow(openPanel: nil, clickPending: false, overPreview: false))
    }

    /// A step of the mouse loop with the mouse here: inside the zone, the pointer is where the mouse is.
    private func step(_ layout: DockLayoutModel, mouse: CGPoint, openPanel: String? = nil, clickPending: Bool = false,
                      menu: Bool = false) {
        let magnified = layout.follow(openPanel: openPanel, clickPending: clickPending, overPreview: false)
        let zone = DockLabelLayout.activeRect(bar: layout.barFrame, overflow: magnified ? 32 : 0,
                                              panel: CGSize(width: 1000, height: 200), edge: .bottom)
        layout.track(zone.contains(mouse) ? mouse : nil, frozen: menu)
    }

    @Test func closingAboveTheBarDoesNotMagnify() {
        // The bar goes from 126 down; the magnified icons reach 32 pt above it.
        let above = CGPoint(x: 379, y: 110), over = CGPoint(x: 379, y: 160)
        // A menu keeps the pointer where it opened; a widget's panel lets it follow. A click closes either one.
        for (panel, menu) in [("a", true), (airDrop.id, false)] {
            for held in [false, true] {
                let layout = dock(pointerAt: -121)
                step(layout, mouse: over, openPanel: panel, menu: menu)
                layout.heldAtRest = held
                if held { step(layout, mouse: above, clickPending: true) }
                // Closed with the mouse in the overflow: it has not touched the resting bar.
                step(layout, mouse: above)
                #expect(layout.pointer == nil, "\(panel) \(held)")
                #expect(scales(layout) == atRest)
                step(layout, mouse: above)
                #expect(scales(layout) == atRest)
                // On the bar it magnifies, and then the overflow counts again.
                step(layout, mouse: over)
                step(layout, mouse: above)
                #expect(layout.pointer == above)
                #expect(scales(layout)[1] > 1.3, "\(scales(layout))")
            }
        }
    }

    @Test func systemMenuAfterAPanelKeepsTheIconsAtRest() {
        let mouse = CGPoint(x: 379, y: 160)
        // The click closes the panel and opens a system menu: the loop goes on while the menu is up.
        let layout = dock(pointerAt: -121)
        step(layout, mouse: mouse, openPanel: "folder")
        layout.heldAtRest = true
        for _ in 0..<3 {
            step(layout, mouse: CGPoint(x: 600, y: 40), clickPending: true, menu: true)
            #expect(layout.heldAtRest)
            #expect(scales(layout) == atRest)
        }
        // The menu is gone: with the mouse on the bar, the same step magnifies.
        step(layout, mouse: mouse)
        #expect(!layout.heldAtRest)
        #expect(abs(scales(layout)[1] - maxScale) < 1e-9, "\(scales(layout))")

        // With no panel before it, the icons stay magnified under the menu, as they were.
        let plain = dock(pointerAt: -121)
        step(plain, mouse: mouse)
        for _ in 0..<3 { step(plain, mouse: CGPoint(x: 600, y: 40), clickPending: true, menu: true) }
        #expect(abs(scales(plain)[1] - maxScale) < 1e-9, "\(scales(plain))")
    }

    @Test func clickThatSwitchesPanelsKeepsItsItem() {
        // An app, a 104 pt clock, a separator and the Trash, at rest from 383: the clock goes from 439 to 543.
        let clock = widget(DockWidget(.timeAndDay))
        let entries = [app("a"), clock, separator, trash]
        /// The bar as these scales lay it out: centered on 500, 4 pt between items.
        func frames(_ layout: DockLayoutModel) -> [CGRect] {
            let scales = layout.scales(of: entries, setting: true, maxScale: maxScale, vertical: false)
            return line(zip([52, 104, 14, 52] as [CGFloat], scales).map { $0 * $1 })
        }
        /// What a click at the pointer hits: the item whose column it is in, never the separator.
        func clicked(_ layout: DockLayoutModel) -> String? {
            zip(entries, frames(layout)).first { entry, frame in
                entry.kind != .separator && (frame.minX...frame.maxX).contains(layout.pointer!.x)
            }?.0.id
        }
        // 5 pt inside each edge of the clock.
        for x in [CGFloat(444), 538] {
            let layout = dock(pointerAt: x - 500)
            let pointer = layout.pointer
            // The Trash menu is open.
            _ = layout.follow(openPanel: trash.id, clickPending: false, overPreview: false)
            #expect(clicked(layout) == clock.id)
            var flashed: [Bool] = []
            let watching = layout.$heldAtRest.dropFirst().sink { held in
                flashed.append(!held && layout.openWidgetID == nil)
            }
            // Mouse down closes it, and the loop goes around while the button is down.
            layout.heldAtRest = true
            for _ in 0..<3 {
                #expect(!layout.follow(openPanel: nil, clickPending: true, overPreview: false))
                layout.track(pointer, frozen: false)
            }
            // At mouse up the same item is under the pointer, at the same place.
            #expect(clicked(layout) == clock.id, "at \(x)")
            #expect(frames(layout)[1].minX == 439)
            // Without the hold, the magnified bar would have slid the clock from under the pointer.
            layout.heldAtRest = false
            #expect(clicked(layout) != clock.id, "at \(x): \(frames(layout)[1])")
            layout.heldAtRest = true
            flashed = []
            // The click opened the clock's panel: the hold goes, and the icons never magnify in between.
            #expect(!layout.follow(openPanel: clock.id, clickPending: false, overPreview: false))
            #expect(!layout.heldAtRest)
            #expect(flashed == [false])
            #expect(!layout.magnifies(true))
            watching.cancel()
        }
    }

    @Test func anchorIsTheRestingCenter() {
        let apps = [app("a"), app("b"), app("c")]
        // At rest: 164 pt from 418, centers at 444, 500 and 556.
        let rest = line([52, 52, 52])
        #expect(rest.map(\.midX) == [444, 500, 556])
        // Uneven widths, with the item at the right end magnified or not.
        for widths in [[62, 84, 52], [52, 62, 84], [84, 62, 52]] as [[CGFloat]] {
            let layout = dock(showing: apps, at: line(widths))
            for (index, entry) in apps.enumerated() {
                let frame = layout.restingFrame(of: entry.id, in: apps, setting: true, vertical: false)
                #expect(frame == rest[index], "\(widths) \(entry.id): \(String(describing: frame))")
            }
        }
    }

    @Test func widgetWidthIsNotStretch() {
        let clock = widget(DockWidget(.timeAndDay))
        let entries = [app("a"), clock, separator, app("b")]
        // At rest: 52, 104, 14 and 52 pt, 234 pt from 383.
        let rest = line([52, 104, 14, 52])
        let still = dock(showing: entries, at: rest)
        #expect(still.stretch(of: entries, vertical: false) == 0)
        for (index, entry) in entries.enumerated() {
            #expect(still.restingFrame(of: entry.id, in: entries, setting: true, vertical: false) == rest[index])
        }
        // Magnified icons beside them: only theirs counts.
        for widths in [[52, 104, 14, 84], [84, 104, 14, 62]] as [[CGFloat]] {
            let layout = dock(showing: entries, at: line(widths))
            #expect(layout.stretch(of: entries, vertical: false) == widths[0] + widths[3] - 104)
            for (index, entry) in entries.enumerated() {
                let frame = layout.restingFrame(of: entry.id, in: entries, setting: true, vertical: false)
                #expect(frame == rest[index], "\(widths) \(entry.id): \(String(describing: frame))")
            }
        }
    }

    @Test func sideDocksUseTheVerticalAxis() {
        let apps = [app("a"), app("b"), app("c")]
        let rest: [CGFloat] = [444, 500, 556]
        // The left dock, and the right one with the list from the top down or from the bottom up.
        for (edge, reversed, across) in [(DockEdge.left, false, CGFloat(14)), (.right, false, 134), (.right, true, 134)] {
            #expect(edge.isVertical)
            for heights in [[62, 84, 52], [52, 62, 84]] as [[CGFloat]] {
                // From the top of the screen down.
                let frames = line(heights, vertical: true, across: across)
                let shown = reversed ? apps.reversed() : apps
                let layout = dock(showing: shown, at: frames)
                for (index, entry) in shown.enumerated() {
                    let frame = layout.restingFrame(of: entry.id, in: apps, setting: true, vertical: edge.isVertical)
                    let expected = CGRect(x: across, y: rest[index] - 26, width: 52, height: 52)
                    #expect(frame == expected, "\(edge) \(reversed) \(heights) \(entry.id): \(String(describing: frame))")
                }
                #expect(layout.stretch(of: apps, vertical: true) == 42)
            }
        }
    }

    @Test func everyOpeningStyleUsesTheRestingCenter() throws {
        let apps = (0..<7).map { app("\($0)") }
        // The second and third magnified. At rest the second one's center is at 388 along the bar; now at 372.
        let lengths: [CGFloat] = [52, 62, 84, 52, 52, 52, 52]
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        for edge in [DockEdge.bottom, .left, .right] {
            let vertical = edge.isVertical
            /// The dock's window on screen.
            let window: CGRect
            switch edge {
            case .bottom: window = CGRect(x: 0, y: 0, width: 1000, height: 200)
            case .left: window = CGRect(x: 0, y: 0, width: 200, height: 1000)
            case .right: window = CGRect(x: 800, y: 0, width: 200, height: 1000)
            }
            func screen(_ rect: CGRect) -> CGRect {
                CGRect(x: window.minX + rect.minX, y: window.maxY - rect.maxY, width: rect.width, height: rect.height)
            }
            let across: CGFloat = edge == .left ? 14 : 134
            let layout = dock(showing: apps, at: line(lengths, vertical: vertical, across: across))
            #expect((vertical ? layout.frames["1"]!.midY : layout.frames["1"]!.midX) == 372)
            let resting = try #require(layout.restingFrame(of: "1", in: apps, setting: true, vertical: vertical))
            let item = screen(resting)
            // The bar at rest: 388 pt of icons and 8 pt on each side.
            let bar = screen(vertical ? CGRect(x: across - 8, y: 298, width: 68, height: 404)
                                      : CGRect(x: 298, y: across - 8, width: 404, height: 68))
            let size = vertical ? CGSize(width: 200, height: 120) : CGSize(width: 120, height: 200)
            for opening in PanelOpening.allCases {
                let origin = PanelShape.origin(size: size, item: item, bar: bar, edge: edge, visible: visible,
                                               fused: opening.isFused)
                // Screen coordinates go up: 388 from the top of a side dock is 612 from the bottom.
                let center = vertical ? origin.y + size.height / 2 : origin.x + size.width / 2
                #expect(abs(center - (vertical ? 612 : 388)) <= 1, "\(edge) \(opening): \(center)")
                // And the panel is clear of the bar's corners, where a joined one would be moved.
                let corner = PanelShape.barCorner(bar)
                if vertical {
                    #expect(origin.y >= bar.minY + corner && origin.y + size.height <= bar.maxY - corner)
                } else {
                    #expect(origin.x >= bar.minX + corner && origin.x + size.width <= bar.maxX - corner)
                }
            }
        }
    }

    @Test func magnificationOffKeepsTheCurrentFrame() {
        let apps = [app("a"), app("b"), app("c")]
        for vertical in [false, true] {
            // Uneven lengths, which with magnification on would move every one of these.
            let frames = line([62.5, 84, 52], vertical: vertical)
            let layout = dock(showing: apps, at: frames)
            for (index, entry) in apps.enumerated() {
                #expect(layout.restingFrame(of: entry.id, in: apps, setting: false, vertical: vertical) == frames[index])
                #expect(layout.restingFrame(of: entry.id, in: apps, setting: true, vertical: vertical) != frames[index])
            }
        }
    }

    @Test func openPanelLeavesThePointerForTheTheme() {
        let layout = dock(pointerAt: -121)
        var seen: [CGPoint?] = []
        let watching = layout.$pointer.sink { seen.append($0) }
        for id in ["folder", "group", airDrop.id] {
            layout.openWidgetID = id
            #expect(!layout.magnifies(true))
            #expect(scales(layout) == atRest)
            #expect(layout.pointer == CGPoint(x: 379, y: 160))
        }
        layout.pointer = CGPoint(x: 600, y: 160)
        #expect(!layout.magnifies(true))
        #expect(layout.pointer == CGPoint(x: 600, y: 160))
        layout.openWidgetID = nil
        #expect(layout.pointer == CGPoint(x: 600, y: 160))
        // Nothing but the two positions of the mouse ever reached whoever follows the pointer.
        #expect(seen == [CGPoint(x: 379, y: 160), CGPoint(x: 600, y: 160)])
        watching.cancel()

        // Through the mouse loop: with a folder, group or widget open the pointer goes on following the mouse.
        for (step, id) in ["folder", "group", airDrop.id].enumerated() {
            let found = CGPoint(x: 420 + CGFloat(step) * 30, y: 160)
            _ = layout.follow(openPanel: id, clickPending: false, overPreview: false)
            layout.track(found, frozen: false)
            #expect(layout.pointer == found)
            #expect(scales(layout) == atRest)
        }
        // With a menu open it stays where it was.
        _ = layout.follow(openPanel: "a", clickPending: false, overPreview: false)
        layout.track(CGPoint(x: 700, y: 160), frozen: true)
        #expect(layout.pointer == CGPoint(x: 480, y: 160))
        layout.track(nil, frozen: true)
        #expect(layout.pointer == CGPoint(x: 480, y: 160))
    }
}
