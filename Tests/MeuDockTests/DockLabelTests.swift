import AppKit
import CoreText
import SwiftUI
import Testing
@testable import MeuDock

// Item name in a bubble. Positions and widths are measured on the frames of the mounted view: the defect
// that motivated this was SwiftUI ignoring a correct calculation. Nothing here uses DockStore or
// DockSettings: the item is a group with no apps (free title, no icon read from disk) and the widget is
// the AirDrop one.

private let edges: [DockEdge] = [.bottom, .left, .right]

/// (icon, magnified): magnified to the maximum, without magnification and halfway.
private let iconSizes: [(base: CGFloat, big: CGFloat)] = [(38, 136), (52, 52), (38, 87)]

private func group(_ title: String) -> DockEntry {
    let token = URL(fileURLWithPath: "/does-not-exist/group")
    return DockEntry(id: "item", kind: .group(token, DockGroup(name: title), running: false))
}

private func item(_ title: String = "Zed", base: CGFloat = 52, big: CGFloat = 52, edge: DockEdge = .bottom,
                  hovered: Bool = true, launching: Bool = false) -> DockEntryView {
    DockEntryView(entry: group(title), scale: big / base, baseSize: base, edge: edge, hovered: hovered,
                  launching: launching, dragging: false, dropTarget: false, trashFull: false, iconRevision: 0,
                  showIndicator: false, indicatorStyle: .theme, indicatorColor: nil, windowCount: 1, badge: nil)
}

private func widgetItem(edge: DockEdge) -> DockWidgetEntryView {
    let widget = DockWidget(.airDrop)
    return DockWidgetEntryView(entryID: "item", widget: widget, span: widget.span(vertical: edge.isVertical),
                               baseSize: 52, edge: edge, hovered: true, dragging: false)
}

/// The view in an off-screen window, which is never shown, with the frames it publishes.
@MainActor private final class Mounted {
    private final class Box { var frames: [String: CGRect] = [:] }
    private let box = Box()
    private let window: NSWindow
    private let host: NSHostingView<AnyView>
    var frames: [String: CGRect] { box.frames }

    init(_ view: some View) async {
        let box = box
        let root = view
            .frame(width: 800, height: 800)
            .coordinateSpace(name: "dock")
            .onPreferenceChange(DockFramesKey.self) { box.frames = $0 }
            .environment(\.colorScheme, .light)
        host = NSHostingView(rootView: AnyView(root))
        host.frame = NSRect(x: 0, y: 0, width: 800, height: 800)
        window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 800, height: 800),
                          styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        await settle()
    }

    func settle() async {
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    /// The pixels drawn inside a rectangle of the view (SwiftUI coordinates), in sRGB.
    func pixels(in rect: CGRect) -> [(r: Int, g: Int, b: Int)] {
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        var result: [(Int, Int, Int)] = []
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                let color = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                result.append((Int(color.redComponent * 255), Int(color.greenComponent * 255), Int(color.blueComponent * 255)))
            }
        }
        return result
    }
}

/// The item with the name layer, as in the bar.
@MainActor private func mount(_ view: some View, edge: DockEdge, theme: DockTheme = .glass) async -> Mounted {
    await Mounted(view.modifier(DockTopLayers(edge: edge) { EmptyView() }).environment(\.dockTheme, theme))
}

/// The icon's frame: the item takes up the base size outward from the edge, and the magnified icon grows
/// from it.
private func iconFrame(_ entry: CGRect, big: CGFloat, edge: DockEdge) -> CGRect {
    switch edge {
    case .bottom: return CGRect(x: entry.minX, y: entry.maxY - big, width: big, height: big)
    case .left: return CGRect(x: entry.minX, y: entry.minY, width: big, height: big)
    case .right: return CGRect(x: entry.maxX - big, y: entry.minY, width: big, height: big)
    }
}

/// Distance and alignment of the name relative to the frame, at the dock's edge.
private func expectName(_ name: CGRect, beside icon: CGRect, edge: DockEdge, _ note: String) {
    switch edge {
    case .bottom:
        #expect(abs((icon.minY - name.maxY) - 8) <= 0.5, "\(note): gap \(icon.minY - name.maxY)")
        #expect(abs(name.midX - icon.midX) <= 0.5, "\(note): centers \(name.midX) and \(icon.midX)")
    case .left:
        #expect(abs((name.minX - icon.maxX) - 8) <= 0.5, "\(note): gap \(name.minX - icon.maxX)")
        #expect(abs(name.midY - icon.midY) <= 0.5, "\(note): centers \(name.midY) and \(icon.midY)")
    case .right:
        #expect(abs((icon.minX - name.maxX) - 8) <= 0.5, "\(note): gap \(icon.minX - name.maxX)")
        #expect(abs(name.midY - icon.midY) <= 0.5, "\(note): centers \(name.midY) and \(icon.midY)")
    }
}

@MainActor private func checkPosition(_ edge: DockEdge) async throws {
    for (base, big) in iconSizes {
        let view = await mount(item(base: base, big: big, edge: edge), edge: edge)
        let entry = try #require(view.frames["item"])
        let name = try #require(view.frames["__label"])
        // The item's frame has the size the icon calculation assumes.
        #expect(abs((edge.isVertical ? entry.height : entry.width) - big) <= 0.5)
        #expect(abs((edge.isVertical ? entry.width : entry.height) - base) <= 0.5)
        expectName(name, beside: iconFrame(entry, big: big, edge: edge), edge: edge, "\(base) to \(big)")
    }
}

/// A text's natural size, to compare with the bubble's.
@MainActor private func naturalSize(_ view: some View) -> CGSize {
    NSHostingView(rootView: view.fixedSize()).fittingSize
}

/// The app's OFL fonts, which in the test don't come through Info.plist.
private let registerFonts: Void = {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    for file in ["Jersey15-Regular.ttf", "SpaceGrotesk-Variable.ttf"] {
        CTFontManagerRegisterFontsForURL(root.appendingPathComponent("Resources/Fonts/\(file)") as CFURL, .process, nil)
    }
}()

private final class ThemeChoice: ObservableObject { @Published var theme = DockTheme.glass }

private struct Themed: View {
    @ObservedObject var choice: ThemeChoice
    var body: some View {
        item("1111111111111111").modifier(DockTopLayers(edge: .bottom) { EmptyView() })
            .environment(\.dockTheme, choice.theme)
    }
}

/// The view drawn at 2x, in sRGB bytes.
@MainActor private func render(_ view: some View) -> (width: Int, height: Int, bytes: [Int]) {
    let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light))
    renderer.scale = 2
    let image = renderer.cgImage!
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return (image.width, image.height, bytes.map(Int.init))
}

private func difference(_ a: [Int], _ b: [Int]) -> Int {
    a.count == b.count ? zip(a, b).map { abs($0 - $1) }.max() ?? 0 : 255
}

/// S1: the name stands clear of the icon, on all three edges.
@Suite @MainActor struct DockLabelPositionTests {
    @Test func nameOnBottomSitsEightPointsAbove() async throws { try await checkPosition(.bottom) }

    @Test func nameOnLeftSitsEightPointsBeside() async throws { try await checkPosition(.left) }

    @Test func nameOnRightSitsEightPointsBeside() async throws { try await checkPosition(.right) }

    @Test func widgetNameSitsEightPointsFromTheFace() async throws {
        for edge in edges {
            let view = await mount(widgetItem(edge: edge), edge: edge)
            let face = try #require(view.frames["item"])
            #expect(face.width == 52 && face.height == 52)
            expectName(try #require(view.frames["__label"]), beside: face, edge: edge, "widget \(edge)")
        }
    }

    @Test func longNameStopsAt240() async throws {
        let long = String(repeating: "Quarterly ", count: 20)
        #expect(long.count == 200)
        let text = naturalSize(Text("Zed").font(.system(size: 13, weight: .medium)))
        for edge in edges {
            let short = await mount(item("Zed", edge: edge), edge: edge)
            let shortName = try #require(short.frames["__label"])
            #expect(abs(shortName.width - (text.width + 20)) <= 1, "Zed: \(shortName.width), text \(text.width)")
            let view = await mount(item(long, edge: edge), edge: edge)
            let name = try #require(view.frames["__label"])
            #expect(name.width <= 240.5 && name.width > 220, "\(name.width)")
            #expect(abs(name.height - shortName.height) <= 0.5, "\(name.height) and \(shortName.height)")
        }
    }

    @Test func sidePanelFitsTheBubble() {
        for iconSize in [CGFloat(38), 52, 96, 140] {
            for edge in [DockEdge.left, .right] {
                let thickness = DockLabelLayout.thickness(iconSize: iconSize, maxIconSize: 140, edge: edge)
                // Margin to the edge, bar edge, magnified icon, gap and bubble.
                let needed: CGFloat = 6 + 8 + 140 + 8 + 240
                #expect(thickness >= needed, "\(iconSize) \(edge): \(thickness)")
            }
            // At the bottom: bar (icon + 16), margin 6, magnification overflow and 44.
            let bottom: CGFloat = 140 + 16 + 6 + 44
            #expect(DockLabelLayout.thickness(iconSize: iconSize, maxIconSize: 140, edge: .bottom) == bottom)
        }
        #expect(DockLabelLayout.reserve(edge: .bottom) == 44)
    }

    @Test func nameStaysInFrontOfNeighborsAndPet() async throws {
        let long = String(repeating: "W", count: 40)
        /// A red neighbor drawn after the item, occupying the name's place.
        func neighbor(hovered: Bool) -> some View {
            HStack(alignment: .bottom, spacing: 0) {
                item(long, hovered: hovered)
                Color(.sRGB, red: 1, green: 0, blue: 0).frame(width: 300, height: 140).padding(.leading, -176)
            }
            .modifier(DockTopLayers(edge: .bottom) { EmptyView() })
        }
        /// A red pet on top of everything above the item.
        func mascot(hovered: Bool) -> some View {
            item(long, hovered: hovered)
                .modifier(DockTopLayers(edge: .bottom) {
                    Color(.sRGB, red: 1, green: 0, blue: 0).frame(width: 300, height: 100).offset(y: -100)
                })
        }
        for (note, shown, hidden) in [("neighbor", AnyView(neighbor(hovered: true)), AnyView(neighbor(hovered: false))),
                                      ("mascot", AnyView(mascot(hovered: true)), AnyView(mascot(hovered: false)))] {
            let view = await Mounted(shown.environment(\.dockTheme, .glass))
            let name = try #require(view.frames["__label"])
            let inside = name.insetBy(dx: 12, dy: 4)
            // Black text on the red: without the name in front, no dark pixel is left.
            #expect(view.pixels(in: inside).filter { $0.r < 110 && $0.g < 60 }.count > 50, "\(note)")
            let without = await Mounted(hidden.environment(\.dockTheme, .glass))
            #expect(without.frames["__label"] == nil)
            #expect(without.pixels(in: inside).allSatisfy { $0.r > 200 && $0.g < 90 && $0.b < 70 }, "\(note) does not cover the spot")
        }
    }

    @Test func nameHidesDuringTheBounce() async throws {
        func shows(hovered: String?, preview: String? = nil, launching: Set<String>) -> Bool {
            DockLabelLayout.showsName(id: "item", hovered: hovered, dragging: nil, preview: preview,
                                      openWidget: nil, launching: launching)
        }
        #expect(!shows(hovered: "item", launching: ["item"]))
        // The bounce ends with the pointer still on the item and no preview.
        #expect(shows(hovered: "item", launching: []))
        // Another item bouncing, or none, doesn't hide it.
        #expect(shows(hovered: "item", launching: ["other"]))
        #expect(!shows(hovered: nil, launching: []))
        for launching in [true, false] {
            let visible = shows(hovered: "item", launching: launching ? ["item"] : [])
            let view = await mount(item(hovered: visible, launching: launching), edge: .bottom)
            #expect((view.frames["__label"] == nil) == launching)
        }
    }

    @Test func mouseAreaDoesNotGrow() {
        let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        for (iconSize, maxSize) in [(CGFloat(38), CGFloat(136)), (52, 52), (96, 140)] {
            let overflow = maxSize - iconSize
            for edge in [DockEdge.left, .right] {
                /// The area in screen coordinates, with the panel at one thickness.
                func area(thickness: CGFloat) -> CGRect {
                    let width = iconSize + 16
                    let bar = CGRect(x: edge == .left ? 6 : thickness - 6 - width, y: 300, width: width, height: 500)
                    let local = DockLabelLayout.activeRect(bar: bar, overflow: overflow,
                                                           panel: CGSize(width: thickness, height: screen.height), edge: edge)
                    let origin = edge == .left ? screen.minX : screen.maxX - thickness
                    return local.offsetBy(dx: origin, dy: 0)
                }
                let old = area(thickness: maxSize + 66)
                let new = area(thickness: DockLabelLayout.thickness(iconSize: iconSize, maxIconSize: maxSize, edge: edge))
                #expect(old == new, "\(iconSize) \(edge): \(old) and \(new)")
                // From the screen edge to the bar and the magnification overflow.
                #expect(new.width == 6 + iconSize + 16 + overflow)
                let barInner = edge == .left ? 6 + iconSize + 16 : screen.maxX - 6 - iconSize - 16
                let away = CGPoint(x: edge == .left ? barInner + 150 : barInner - 150, y: 500)
                #expect(!new.contains(away), "\(iconSize) \(edge)")
            }
        }
    }

    @Test func dropOnlyWithinThePreviousBand() {
        let (iconSize, maxSize) = (CGFloat(38), CGFloat(136))
        let limit = maxSize + 66
        for edge in [DockEdge.left, .right] {
            let panel = CGSize(width: DockLabelLayout.thickness(iconSize: iconSize, maxIconSize: maxSize, edge: edge), height: 1000)
            /// Accepts the drop at a distance from the screen edge.
            func accepts(_ distance: CGFloat) -> Bool {
                DockLabelLayout.acceptsDrop(at: CGPoint(x: edge == .left ? distance : panel.width - distance, y: 500),
                                            panel: panel, iconSize: iconSize, maxIconSize: maxSize, edge: edge)
            }
            let barInner = 6 + iconSize + 16
            #expect(!accepts(barInner + 150), "\(edge)")
            #expect(accepts(6 + (iconSize + 16) / 2), "\(edge)")
            #expect(accepts(limit), "\(edge)")
            #expect(!accepts(limit + 1), "\(edge)")
        }
        let panel = CGSize(width: 1728, height: limit)
        for y in [CGFloat(0), 1, limit / 2, limit] {
            for x in [CGFloat(0), 864, 1728] {
                #expect(DockLabelLayout.acceptsDrop(at: CGPoint(x: x, y: y), panel: panel, iconSize: iconSize,
                                                    maxIconSize: maxSize, edge: .bottom), "\(x), \(y)")
            }
        }
    }

    @Test func nameHidesWithPreviewPanelOrDrag() {
        func shows(dragging: String? = nil, preview: String? = nil, openWidget: String? = nil,
                   launching: Set<String> = []) -> Bool {
            DockLabelLayout.showsName(id: "item", hovered: "item", dragging: dragging, preview: preview,
                                      openWidget: openWidget, launching: launching)
        }
        #expect(shows())
        #expect(!shows(preview: "item"))
        // The item's menu and panel open in the same place: both arrive as the open item.
        #expect(!shows(openWidget: "item"))
        #expect(!shows(dragging: "item"))
        #expect(!shows(dragging: "other"))
        // The bounce ends with the preview already open.
        #expect(!shows(preview: "item", launching: ["item"]))
        #expect(!shows(preview: "item", launching: []))
        #expect(shows(preview: "other"))
        // The dock state reaches the rule: each field, on its own, hides the name.
        let layout = DockLayoutModel()
        #expect(!layout.showsName("item", launching: []))
        layout.hoveredID = "item"
        #expect(layout.showsName("item", launching: []))
        #expect(!layout.showsName("item", launching: ["item"]))
        for field in [\DockLayoutModel.draggingID, \.previewID, \.openWidgetID] {
            layout[keyPath: field] = "item"
            #expect(!layout.showsName("item", launching: []))
            layout[keyPath: field] = nil
        }
        #expect(layout.showsName("item", launching: []))
    }
}

/// S2: the name appears in a bubble.
@Suite @MainActor struct DockLabelBubbleTests {
    @Test func oldCapsuleIsTheSameInEveryTheme() {
        _ = registerFonts
        for theme in DockTheme.allCases {
            /// The capsule as the criterion describes it.
            func expected(border: CGFloat) -> some View {
                Text(" ").font(theme.labelFont(size: 13)).fontDesign(nil).foregroundStyle(.primary)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .frame(minWidth: 60)
                    .background(Capsule().fill(.regularMaterial))
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: border))
            }
            // With a title of only spaces, what gets compared is the background and the border.
            let drawn = render(DockNameLabel(title: String(repeating: " ", count: 20), liquidGlass: false)
                .environment(\.dockTheme, theme))
            let reference = render(Text(String(repeating: " ", count: 20)).font(theme.labelFont(size: 13)).fontDesign(nil)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Capsule().fill(.regularMaterial))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)))
            #expect((drawn.width, drawn.height) == (reference.width, reference.height), "\(theme.rawValue)")
            #expect(difference(drawn.bytes, reference.bytes) <= 2, "\(theme.rawValue)")
            // The comparison tells the border apart: without it, or at 2 pt, the image changes.
            #expect(difference(render(expected(border: 1)).bytes, render(expected(border: 0)).bytes) > 8)
            #expect(difference(render(expected(border: 1)).bytes, render(expected(border: 2)).bytes) > 8)
        }
    }

    @Test func veilOnlyInDarkMode() async {
        #expect(DockNameMaterial.veil(.dark) == 0.25)
        #expect(DockNameMaterial.veil(.light) == 0)
        // The old capsule, in dark mode: the material with the veil on top, and not just the material.
        func capsule(veil: Double) -> some View {
            Text(String(repeating: " ", count: 20)).font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Capsule().fill(.black.opacity(veil)))
                .background(Capsule().fill(.regularMaterial))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
        }
        func dark(_ view: some View) -> [Int] {
            let renderer = ImageRenderer(content: view.environment(\.dockTheme, .glass).environment(\.colorScheme, .dark).background(Color.white))
            let image = NSBitmapImageRep(cgImage: renderer.cgImage!)
            let color = image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)!
            return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        let old = dark(DockNameLabel(title: String(repeating: " ", count: 20), liquidGlass: false))
        #expect(difference(old, dark(capsule(veil: 0.25))) <= 2)
        #expect(difference(old, dark(capsule(veil: 0))) > 10)
        guard #available(macOS 26.0, *) else { return }
        // The veil on the mounted bubble, over white: off screen the glass doesn't darken the background, only the
        // veil.
        func middle(_ view: some View) async -> Int {
            let mounted = await Mounted(view.frame(width: 800, height: 800).background(Color.white))
            return mounted.pixels(in: CGRect(x: 399, y: 399, width: 2, height: 2))[0].r
        }
        func bubble(_ scheme: ColorScheme) -> some View {
            DockNameLabel(title: String(repeating: " ", count: 20), liquidGlass: true)
                .environment(\.dockTheme, .lumno).environment(\.colorScheme, scheme)
        }
        // The same opacities drawn separately, by the same path down to the pixel.
        func plain(_ opacity: Double) -> some View { Capsule().fill(.black.opacity(opacity)).frame(width: 80, height: 24) }
        let dark = await middle(bubble(.dark)), light = await middle(bubble(.light))
        let quarter = await middle(plain(0.25)), none = await middle(plain(0))
        #expect(none - quarter > 30)
        #expect(abs(dark - quarter) <= 3, "dark: \(dark), 25% veil: \(quarter)")
        #expect(abs(light - none) <= 3, "light: \(light), no veil: \(none)")
    }

    @Test func nameFontFollowsTheTheme() async throws {
        _ = registerFonts
        #expect(NSFont(name: "Jersey15-Regular", size: 13) != nil)
        #expect(NSFont(name: "SpaceGrotesk-Regular", size: 13) != nil || NSFont(name: "Space Grotesk", size: 13) != nil)
        let title = "1111111111111111"
        func bubble(_ font: Font) -> CGSize {
            naturalSize(Text(title).font(font).padding(.horizontal, 10).padding(.vertical, 4))
        }
        let system = bubble(.system(size: 13, weight: .medium))
        let expected: [(DockTheme, CGSize)] = [
            (.bento, bubble(.custom("Space Grotesk", fixedSize: 13).weight(.medium))),
            (.pixel, bubble(.custom("Jersey15-Regular", fixedSize: 16.9))),
            (.pixelMeadow, bubble(.custom("Jersey15-Regular", fixedSize: 16.9))),
        ]
        let choice = ThemeChoice()
        let view = await Mounted(Themed(choice: choice))
        let first = try #require(view.frames["__label"])
        #expect(abs(first.width - system.width) <= 1)
        for (theme, size) in expected {
            #expect(abs(size.width - system.width) > 4, "\(theme.rawValue): the font cannot be told apart by width")
            choice.theme = theme
            await view.settle()
            let name = try #require(view.frames["__label"])
            #expect(abs(name.width - size.width) <= 1, "\(theme.rawValue): \(name.width) and \(size.width)")
            #expect(abs(name.height - size.height) <= 1, "\(theme.rawValue): \(name.height) and \(size.height)")
        }
    }
}
