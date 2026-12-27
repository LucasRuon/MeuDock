import AppKit
import SwiftUI

// Dock themes (F8.1). Each theme picks light or dark, accent color, font, indicator and the
// surface of the dock, panels and capsules. Everything is drawn here, with no images.

enum DockTheme: String, CaseIterable, Identifiable {
    // The order is the one in the gallery, the tour and the menu: the classics, then the immersive ones.
    case glass, clearGlass, frosted, black, lumno, bento, thickSlab, vivid
    case cafe, christmas, costa, neonRain, pixel, pixelMeadow

    var id: String { rawValue }

    static var current: DockTheme { DockSettings.shared.theme }

    /// The gallery's two sections: without a scene and with a scene.
    static let classics = allCases.filter { !$0.hasScene }
    static let immersives = allCases.filter(\.hasScene)

    /// Stepped corners and an 8-bit font.
    var isPixel: Bool { self == .pixel || self == .pixelMeadow }

    /// The classics have no animated scene.
    var hasScene: Bool {
        switch self {
        case .glass, .clearGlass, .frosted, .black, .lumno, .bento, .thickSlab, .vivid: return false
        case .cafe, .christmas, .costa, .neonRain, .pixel, .pixelMeadow: return true
        }
    }

    var title: String {
        switch self {
        case .glass: return String(localized: "Glass")
        case .clearGlass: return String(localized: "Clear glass")
        case .frosted: return String(localized: "Frosted")
        case .black: return String(localized: "Black")
        case .lumno: return "Lumno"
        case .thickSlab: return String(localized: "Thick slab")
        case .vivid: return String(localized: "Vivid")
        case .pixelMeadow: return String(localized: "Pixel meadow")
        case .cafe: return String(localized: "Café")
        case .christmas: return String(localized: "Christmas")
        case .costa: return String(localized: "Coast")
        case .neonRain: return "Neon Rain"
        case .pixel: return "Pixel"
        case .bento: return "Bento"
        }
    }

    var detail: String {
        switch self {
        case .glass: return String(localized: "The macOS glass, light or dark like the system.")
        case .clearGlass: return String(localized: "Glass with almost no color, with the background in plain view.")
        case .frosted: return String(localized: "A milky glass that hides what is behind it.")
        case .black: return String(localized: "Solid black, no shine or transparency.")
        case .lumno: return String(localized: "Graphite with a thread of amber light on the edge.")
        case .thickSlab: return String(localized: "A thick dark slab with beveled edges.")
        case .vivid: return String(localized: "Violet, magenta and orange in full color.")
        case .pixelMeadow: return String(localized: "Sky and grass from an 8-bit game.")
        case .cafe: return String(localized: "Kraft paper, stitching and brown ink.")
        case .christmas: return String(localized: "Pine green, snow on the edge and a gold trim.")
        case .costa: return String(localized: "Sky, sea and sand.")
        case .neonRain: return String(localized: "Rainy night with a neon sign.")
        case .pixel: return String(localized: "Stepped corners and 8-bit lettering.")
        case .bento: return String(localized: "Dark tray, with open apps marked in red.")
        }
    }

    /// nil follows the system.
    var appearance: NSAppearance? {
        switch self {
        case .glass: return nil
        case .cafe, .costa, .pixelMeadow: return NSAppearance(named: .aqua)
        case .clearGlass, .frosted, .black, .lumno, .bento, .thickSlab, .vivid, .christmas, .neonRain, .pixel:
            return NSAppearance(named: .darkAqua)
        }
    }

    var accentHex: UInt32? {
        switch self {
        case .glass, .clearGlass, .frosted, .black, .thickSlab: return nil
        case .lumno: return 0xD99A2B
        case .vivid: return 0xFF5CA8
        case .pixelMeadow: return 0x2F7D3A
        case .cafe: return 0xA4552D
        case .christmas: return 0xC8303A
        case .costa: return 0x0E7C86
        case .neonRain: return 0x00C8E0
        case .pixel: return 0x3E9E4A
        case .bento: return 0xF4512F
        }
    }

    /// Color of the contribution grid; nil keeps the usual greens.
    var contributionHex: UInt32? {
        switch self {
        case .glass, .clearGlass, .frosted, .black: return 0x36C463
        case .lumno: return 0xE8A838
        case .bento: return 0xF4512F
        case .thickSlab, .vivid, .cafe, .christmas, .costa, .neonRain, .pixel, .pixelMeadow: return nil
        }
    }

    /// Block behind the widget faces and the panel numbers; nil is the subtle dark tint over the surface.
    var widgetPlateHex: UInt32? { self == .bento ? 0x2A2A2A : nil }

    /// Glass style in the themes that are glass; the finish only applies to Glass.
    func glassLook(style: GlassStyle) -> GlassLook? {
        switch self {
        case .glass: return style == .smoky ? .smoky : .system
        case .clearGlass: return .clear
        case .frosted: return .frosted
        case .black, .lumno, .bento, .thickSlab, .vivid, .cafe, .christmas, .costa, .neonRain, .pixel, .pixelMeadow: return nil
        }
    }

    /// Widget face font: the system one, except in Bento.
    func faceFont(size: CGFloat, weight: Font.Weight, design: Font.Design?) -> Font {
        // In Space Grotesk semibold looks the same as medium: it uses Bold.
        self == .bento ? .custom("Space Grotesk", fixedSize: size).weight(weight == .semibold ? .bold : weight)
            : .system(size: size, weight: weight, design: design)
    }

    var accent: Color? { accentHex.map { Color(hex: $0) } }

    var fontDesign: Font.Design? {
        switch self {
        case .glass, .clearGlass, .frosted, .black, .lumno, .thickSlab, .bento: return nil
        case .cafe: return .serif
        case .christmas, .costa, .vivid: return .rounded
        case .neonRain, .pixel, .pixelMeadow: return .monospaced
        }
    }

    /// Font of the item name in the dock. The OFL fonts are in Resources/Fonts.
    func labelFont(size: CGFloat) -> Font {
        switch self {
        case .costa: return .custom("ZenKakuGothicNew-Medium", fixedSize: size)
        case .neonRain: return .custom("ChakraPetch-Medium", fixedSize: size)
        case .pixel, .pixelMeadow: return .custom("Jersey15-Regular", fixedSize: size * 1.3)
        case .bento: return .custom("Space Grotesk", fixedSize: size).weight(.medium)
        default: return .system(size: size, weight: .medium, design: fontDesign ?? .default)
        }
    }

    /// Font stack for the custom widget pages (WebKit doesn't see the app's fonts).
    var cssFont: String {
        switch self {
        case .cafe: return "ui-serif, Georgia, serif"
        case .christmas, .costa, .vivid: return "ui-rounded, -apple-system, sans-serif"
        case .neonRain, .pixel, .pixelMeadow: return "ui-monospace, Menlo, monospace"
        case .bento: return "'Space Grotesk', -apple-system, system-ui, sans-serif"
        case .glass, .clearGlass, .frosted, .black, .lumno, .thickSlab: return "-apple-system, system-ui, sans-serif"
        }
    }

    func cornerRadius(_ base: CGFloat) -> CGFloat {
        switch self {
        case .pixel, .pixelMeadow: return 4
        case .bento: return base * 5 / 6
        default: return base
        }
    }

    /// Panel radius before the theme's adjustment (`cornerRadius`): 24 in the six from the mock (20 in Bento),
    /// 22 in the others.
    var panelRadiusBase: CGFloat { panelEdge == nil ? 22 : 24 }

    var panelRadius: CGFloat { cornerRadius(panelRadiusBase) }

    /// Clearance on each side of the joined panel for the feet: 16 in the six from the mock.
    var panelFoot: CGFloat { panelEdge == nil ? PanelShape.footSize : 16 }

    /// Line that outlines the joined panel; nil keeps the surface's border.
    var panelEdge: ThemeEdge? {
        switch self {
        case .glass: return ThemeEdge(hex: 0xFFFFFF, opacity: 0.4)
        case .clearGlass: return ThemeEdge(hex: 0xFFFFFF, opacity: 0.6)
        case .frosted: return ThemeEdge(hex: 0xFFFFFF, opacity: 0.22)
        case .black: return ThemeEdge(hex: 0xFFFFFF, opacity: 0.13)
        case .lumno: return ThemeEdge(hex: 0xD99A2B, opacity: 0.47)
        case .bento: return ThemeEdge(hex: 0xFFFFFF, opacity: 0.1)
        case .thickSlab, .vivid, .cafe, .christmas, .costa, .neonRain, .pixel, .pixelMeadow: return nil
        }
    }
}

struct ThemeEdge: Equatable {
    let hex: UInt32
    let opacity: Double

    var color: Color { Color(hex: hex, opacity: opacity) }

    var cgColor: CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: opacity)
    }
}

/// Glass style: the finishes of the Glass theme, clear Glass and Frosted.
enum GlassLook: Equatable {
    case system, smoky, clear, frosted

    /// Strength of the dark tint at the seam between panel and bar, measured in captures over a dark
    /// background. The smoked one is already dark and gets none.
    var seamVeil: Double {
        switch self {
        case .system, .clear: return 0.25
        case .frosted: return 0.12
        case .smoky: return 0
        }
    }

    /// Before macOS 26 there is no Liquid Glass: the material, at each style's opacity and with its dark tint.
    var fallback: GlassFallback {
        switch self {
        case .system: return GlassFallback()
        case .smoky: return GlassFallback(veil: 0x000000, veilOpacity: 0.35)
        case .clear: return GlassFallback(material: 0.6)
        case .frosted: return GlassFallback(veil: 0x3A363E, veilOpacity: 0.62)
        }
    }
}

struct GlassFallback: Equatable {
    var material = 1.0
    var veil: UInt32 = 0
    var veilOpacity = 0.0

    var veilColor: Color { Color(hex: veil, opacity: veilOpacity) }
}

/// Finish of the Glass theme.
enum GlassStyle: String, CaseIterable, Identifiable {
    case system, smoky

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return String(localized: "Default")
        case .smoky: return String(localized: "Smoked")
        }
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }

    /// Theme accent color (in Glass, the system's).
    static var dockAccent: Color { DockTheme.current.accent ?? .accentColor }
}

extension NSView {
    /// Clips a panel's content to the theme's corner: without this the window shadow comes out as a
    /// rectangle behind the glass.
    func clipToTheme(radius: CGFloat) {
        wantsLayer = true
        layer?.cornerRadius = DockTheme.current.cornerRadius(radius)
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }
}

extension View {
    /// Theme font and accent color across the whole view tree.
    func dockThemed() -> some View { modifier(DockThemedModifier()) }
}

private struct DockThemeKey: EnvironmentKey {
    static var defaultValue: DockTheme { DockTheme.current }
}

extension EnvironmentValues {
    /// The theme of the widget faces: changes along with the setting, without each face observing it.
    var dockTheme: DockTheme {
        get { self[DockThemeKey.self] }
        set { self[DockThemeKey.self] = newValue }
    }
}

private struct DockThemedModifier: ViewModifier {
    @ObservedObject private var settings = DockSettings.shared

    func body(content: Content) -> some View {
        content
            .fontDesign(settings.theme.fontDesign)
            .tint(settings.theme.accent)
            .environment(\.dockTheme, settings.theme)
    }
}

// MARK: Surface

/// Background of the bar, panels and capsules, in the chosen theme.
struct DockGlass: View {
    let cornerRadius: CGFloat
    /// Only for the Settings samples; nil uses the current theme.
    var theme: DockTheme? = nil
    /// With the scene (only on the dock bar), what it draws in motion leaves the still background.
    var scene: SceneMode = .off
    /// In the joined panel the line follows the outline: the surface of themes that have it doesn't draw theirs.
    var contour = false
    /// In the gallery and tour: the material samples the card's background, not what is behind the window.
    var sample = false
    /// On the bar and panels: the theme's line in place of each surface's border.
    var edgeLine = false
    /// Only on the dock bar: the stretch of the line that opens under the panel.
    var seam: BarSeam? = nil
    @ObservedObject private var settings = DockSettings.shared

    var body: some View {
        let theme = theme ?? settings.theme
        let radius = theme.cornerRadius(cornerRadius)
        // The gallery takes a snapshot of the bar.
        let line = !contour && (edgeLine || sample) ? theme.panelEdge : nil
        // Alerts, window switcher and capsules keep each surface's border.
        let ownRim = !contour && !edgeLine && !sample
        surface(theme, radius, ownRim: ownRim)
            .overlay {
                if let line {
                    let stroke = RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(line.color, lineWidth: 1)
                    if let seam {
                        SeamedLine(line: stroke, seam: seam, dock: settings.edge)
                    } else {
                        stroke
                    }
                }
            }
    }

    @ViewBuilder private func surface(_ theme: DockTheme, _ radius: CGFloat, ownRim: Bool) -> some View {
        switch theme {
        case .glass, .clearGlass, .frosted:
            GlassSurface(radius: radius, look: theme.glassLook(style: settings.glassStyle) ?? .system, ownRim: ownRim, sample: sample)
        case .black: BlackSurface(radius: radius, ownRim: ownRim)
        case .lumno: LumnoSurface(radius: radius, ownRim: ownRim, joined: contour, dock: sample ? .bottom : settings.edge)
        case .thickSlab: ThickSlabSurface(radius: radius, sample: sample)
        case .vivid: VividSurface(radius: radius)
        case .pixelMeadow: PixelMeadowSurface()
        case .cafe: CafeSurface(radius: radius)
        case .christmas: ChristmasSurface(radius: radius, flakes: scene != .animated)
        case .costa: CostaSurface(radius: radius, waves: scene == .off)
        case .neonRain: NeonRainSurface(radius: radius, rain: scene != .animated)
        case .pixel: PixelSurface()
        case .bento: BentoSurface(radius: radius, ownRim: ownRim)
        }
    }
}

// MARK: Border under the panel

/// The stretch of the bar border that a joined panel covers, counted from its start; nil, the whole border.
final class BarSeam: ObservableObject {
    @Published var gap: ClosedRange<CGFloat>?
}

/// Mask of the bar line: everything but the covered stretch, on the side where the panel touches.
struct SeamMask: Shape {
    let gap: ClosedRange<CGFloat>?
    let dock: DockEdge

    /// With even-odd fill, the second rectangle is a hole.
    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        guard let gap else { return path }
        let length = gap.upperBound - gap.lowerBound
        switch dock {
        case .bottom: path.addRect(CGRect(x: rect.minX + gap.lowerBound, y: rect.minY, width: length, height: 2))
        case .left: path.addRect(CGRect(x: rect.maxX - 2, y: rect.minY + gap.lowerBound, width: 2, height: length))
        case .right: path.addRect(CGRect(x: rect.minX, y: rect.minY + gap.lowerBound, width: 2, height: length))
        }
        return path
    }
}

/// Only the line observes the stretch: the bar doesn't redraw on every frame of the opening.
private struct SeamedLine<Line: View>: View {
    let line: Line
    @ObservedObject var seam: BarSeam
    let dock: DockEdge

    var body: some View {
        line.mask { SeamMask(gap: seam.gap, dock: dock).fill(style: FillStyle(eoFill: true)) }
    }
}

/// Liquid Glass on macOS 26+, translucent material before that.
private struct GlassSurface: View {
    let radius: CGFloat
    let look: GlassLook
    let ownRim: Bool
    let sample: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if #available(macOS 26.0, *) {
                switch look {
                case .system: Color.clear.glassEffect(.regular, in: shape)
                case .smoky: Color.clear.glassEffect(.regular.tint(.black.opacity(0.55)), in: shape)
                case .clear: Color.clear.glassEffect(.clear, in: shape).overlay(shape.fill(Color.white.opacity(0.07)))
                case .frosted: Color.clear.glassEffect(.regular, in: shape).overlay(shape.fill(look.fallback.veilColor))
                }
            } else {
                Backdrop(sample: sample)
                    .opacity(look.fallback.material)
                    .clipShape(shape)
                    .overlay(shape.fill(look.fallback.veilColor))
                    .overlay(shape.strokeBorder(Color.white.opacity(ownRim ? 0.18 : 0), lineWidth: 0.5))
            }
        }
    }
}

/// The backing material: in the dock and panels, what is behind the window; in the sample, what is in it.
private struct Backdrop: View {
    let sample: Bool

    var body: some View {
        if sample { Rectangle().fill(.ultraThinMaterial) } else { VisualEffect() }
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Repeatable randomness: the same drawing every time the surface is redrawn.
private struct Scatter: RandomNumberGenerator {
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

private struct CafeSurface: View {
    let radius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [Color(hex: 0xF1E3C8), Color(hex: 0xDCC29A)], startPoint: .top, endPoint: .bottom))
            Canvas { context, size in
                var random = Scatter()
                for _ in 0..<min(Int(size.width * size.height / 140), 1500) {
                    let dot = CGRect(x: .random(in: 0..<size.width, using: &random), y: .random(in: 0..<size.height, using: &random),
                                     width: 1, height: 1)
                    context.fill(Path(dot), with: .color(Color(hex: 0x6B4423, opacity: .random(in: 0.08...0.3, using: &random))))
                }
            }
            .clipShape(shape)
            RoundedRectangle(cornerRadius: max(radius - 3, 2), style: .continuous)
                .strokeBorder(Color(hex: 0x6B4423, opacity: 0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .padding(3)
            shape.strokeBorder(Color(hex: 0x6B4423, opacity: 0.55), lineWidth: 1)
        }
    }
}

private struct ChristmasSurface: View {
    let radius: CGFloat
    let flakes: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [Color(hex: 0x1F4D3A), Color(hex: 0x0C2A20)], startPoint: .top, endPoint: .bottom))
            Canvas { context, size in
                var random = Scatter()
                for _ in 0..<(flakes ? min(Int(size.width * size.height / 900), 250) : 0) {
                    let side = CGFloat.random(in: 1...2.5, using: &random)
                    let flake = CGRect(x: .random(in: 0..<size.width, using: &random), y: .random(in: 0..<size.height, using: &random),
                                       width: side, height: side)
                    context.fill(Path(ellipseIn: flake), with: .color(.white.opacity(.random(in: 0.12...0.4, using: &random))))
                }
                // Snow piled on the top edge, with an irregular belly.
                var snow = Path()
                snow.move(to: .zero)
                snow.addLine(to: CGPoint(x: size.width, y: 0))
                var x = size.width
                var y: CGFloat = 4
                snow.addLine(to: CGPoint(x: x, y: y))
                while x > 0 {
                    let next = max(x - .random(in: 9...22, using: &random), 0)
                    let end = CGFloat.random(in: 2.5...4.5, using: &random)
                    snow.addQuadCurve(to: CGPoint(x: next, y: end),
                                      control: CGPoint(x: (x + next) / 2, y: max(y, end) + .random(in: 1...5, using: &random)))
                    x = next
                    y = end
                }
                snow.closeSubpath()
                context.fill(snow, with: .color(Color(hex: 0xF4F8FB)))
            }
            .clipShape(shape)
            shape.strokeBorder(Color(hex: 0xD9B45A, opacity: 0.8), lineWidth: 1.5)
        }
    }
}

private struct CostaSurface: View {
    let radius: CGFloat
    let waves: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(stops: [.init(color: Color(hex: 0xCDEBF5), location: 0),
                                              .init(color: Color(hex: 0xA8DDE4), location: 0.55),
                                              .init(color: Color(hex: 0xF3E2BC), location: 1)],
                                      startPoint: .top, endPoint: .bottom))
            Canvas { context, size in
                for (line, height) in (waves ? [0.5, 0.64, 0.78] : []).enumerated() {
                    var wave = Path()
                    let base: CGFloat = size.height * CGFloat(height)
                    var x: CGFloat = 0
                    let start: CGFloat = base + sin(CGFloat(line) * 2) * 2.5
                    wave.move(to: CGPoint(x: 0, y: start))
                    while x < size.width {
                        x += 4
                        let phase: CGFloat = x / 13 + CGFloat(line) * 2
                        wave.addLine(to: CGPoint(x: x, y: base + sin(phase) * 2.5))
                    }
                    context.stroke(wave, with: .color(.white.opacity(0.75)), lineWidth: 1.2)
                }
            }
            .clipShape(shape)
            shape.strokeBorder(Color.white.opacity(0.9), lineWidth: 1)
        }
    }
}

private struct NeonRainSurface: View {
    let radius: CGFloat
    let rain: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let neon = LinearGradient(colors: [Color(hex: 0xFF2E97), Color(hex: 0x8A5CFF), Color(hex: 0x00E5FF)],
                                  startPoint: .leading, endPoint: .trailing)
        ZStack {
            shape.fill(LinearGradient(colors: [Color(hex: 0x1A1038), Color(hex: 0x070512)], startPoint: .top, endPoint: .bottom))
            Canvas { context, size in
                var random = Scatter()
                for _ in 0..<(rain ? min(Int(size.width * size.height / 700), 320) : 0) {
                    let x = CGFloat.random(in: 0..<size.width, using: &random)
                    let y = CGFloat.random(in: -8..<size.height, using: &random)
                    let length = CGFloat.random(in: 5...14, using: &random)
                    var drop = Path()
                    drop.move(to: CGPoint(x: x, y: y))
                    drop.addLine(to: CGPoint(x: x - length * 0.25, y: y + length))
                    context.stroke(drop, with: .color(Color(hex: 0x9FD8FF, opacity: .random(in: 0.08...0.3, using: &random))), lineWidth: 1)
                }
            }
            .clipShape(shape)
            shape.strokeBorder(neon, lineWidth: 4).blur(radius: 4).opacity(0.7).clipShape(shape)
            shape.strokeBorder(neon, lineWidth: 1.5)
        }
    }
}

private struct BlackSurface: View {
    let radius: CGFloat
    let ownRim: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(Color(hex: 0x050506))
            shape.strokeBorder(Color.white.opacity(ownRim ? 0.16 : 0), lineWidth: 1)
        }
    }
}

private struct LumnoSurface: View {
    let radius: CGFloat
    let ownRim: Bool
    /// Joined panel: flat, in the color where the bar gradient starts, so the seam doesn't show.
    let joined: Bool
    /// The gradient starts from the inner side of the screen.
    let dock: DockEdge

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let top = Color(hex: 0x2B2823)
        let start: UnitPoint = dock == .left ? .trailing : dock == .right ? .leading : .top
        let end: UnitPoint = dock == .left ? .leading : dock == .right ? .trailing : .bottom
        ZStack {
            shape.fill(LinearGradient(colors: [top, joined ? top : Color(hex: 0x151416)], startPoint: start, endPoint: end))
            if ownRim {
                shape.strokeBorder(LinearGradient(colors: [Color(hex: 0xFFE7C2, opacity: 0.75), Color(hex: 0xFFE7C2, opacity: 0.08)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 1)
            }
        }
    }
}

private struct ThickSlabSurface: View {
    let radius: CGFloat
    let sample: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            Backdrop(sample: sample).clipShape(shape)
            // Dark enough for white text to work even over a light window.
            shape.fill(Color(hex: 0x17181D, opacity: 0.82))
            // Bevel: light hits from the top and left, shadow falls at the bottom and right.
            shape.strokeBorder(LinearGradient(stops: [.init(color: .white.opacity(0.55), location: 0),
                                                      .init(color: .white.opacity(0.14), location: 0.45),
                                                      .init(color: .black.opacity(0.75), location: 1)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 4)
            RoundedRectangle(cornerRadius: max(radius - 4, 2), style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
                .padding(4)
        }
    }
}

private struct VividSurface: View {
    let radius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [Color(hex: 0x30189A), Color(hex: 0x6E1667), Color(hex: 0x8C2E14)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
            shape.fill(LinearGradient(colors: [.white.opacity(0.14), .clear], startPoint: .top, endPoint: .center))
            shape.strokeBorder(Color.white.opacity(0.3), lineWidth: 1)
        }
    }
}

/// Rectangle with stepped corners.
struct PixelShape: Shape {
    var step: CGFloat = 3
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        let s = step
        var path = Path()
        path.addLines([
            CGPoint(x: r.minX + 2 * s, y: r.minY), CGPoint(x: r.maxX - 2 * s, y: r.minY),
            CGPoint(x: r.maxX - 2 * s, y: r.minY + s), CGPoint(x: r.maxX - s, y: r.minY + s),
            CGPoint(x: r.maxX - s, y: r.minY + 2 * s), CGPoint(x: r.maxX, y: r.minY + 2 * s),
            CGPoint(x: r.maxX, y: r.maxY - 2 * s), CGPoint(x: r.maxX - s, y: r.maxY - 2 * s),
            CGPoint(x: r.maxX - s, y: r.maxY - s), CGPoint(x: r.maxX - 2 * s, y: r.maxY - s),
            CGPoint(x: r.maxX - 2 * s, y: r.maxY), CGPoint(x: r.minX + 2 * s, y: r.maxY),
            CGPoint(x: r.minX + 2 * s, y: r.maxY - s), CGPoint(x: r.minX + s, y: r.maxY - s),
            CGPoint(x: r.minX + s, y: r.maxY - 2 * s), CGPoint(x: r.minX, y: r.maxY - 2 * s),
            CGPoint(x: r.minX, y: r.minY + 2 * s), CGPoint(x: r.minX + s, y: r.minY + 2 * s),
            CGPoint(x: r.minX + s, y: r.minY + s), CGPoint(x: r.minX + 2 * s, y: r.minY + s),
        ])
        path.closeSubpath()
        return path
    }
}

private struct PixelSurface: View {
    var body: some View {
        ZStack {
            PixelShape().fill(Color(hex: 0x0B0D1C))
            PixelShape(inset: 2).fill(Color(hex: 0xE9E6D0))
            PixelShape(inset: 4).fill(Color(hex: 0x23264A))
            Canvas { context, size in
                // Sparse checkerboard on the lower half, like a gradient of few tones.
                let cell: CGFloat = 4
                var row = Int(size.height * 0.55 / cell)
                while CGFloat(row) * cell < size.height {
                    var column = row % 2
                    while CGFloat(column) * cell < size.width {
                        context.fill(Path(CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell, width: cell, height: cell)),
                                     with: .color(Color(hex: 0x1A1C38)))
                        column += 2
                    }
                    row += 1
                }
            }
            .clipShape(PixelShape(inset: 4))
        }
    }
}

private struct PixelMeadowSurface: View {
    var body: some View {
        ZStack {
            PixelShape().fill(Color(hex: 0x46301F))
            PixelShape(inset: 2).fill(Color(hex: 0xF4ECD5))
            PixelShape(inset: 4).fill(Color(hex: 0xBFE6F7))
            Canvas { context, size in
                func fill(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: UInt32) {
                    context.fill(Path(CGRect(x: x, y: y, width: width, height: height)), with: .color(Color(hex: color)))
                }
                // Low grass at the foot, with a tufted edge, and a red flower now and then.
                let ground = size.height - 4
                fill(0, ground - 8, size.width, 8, 0x6CC24A)
                fill(0, ground - 2, size.width, 6, 0x4E9A36)
                var random = Scatter()
                var x: CGFloat = 0
                while x < size.width {
                    let height: CGFloat = Bool.random(using: &random) ? 2 : 4
                    fill(x, ground - 8 - height, 4, height, 0x6CC24A)
                    if Int.random(in: 0..<14, using: &random) == 0 {
                        fill(x, ground - 8, 3, 3, 0xD8432F)
                    }
                    x += 4
                }
            }
            .clipShape(PixelShape(inset: 4))
        }
    }
}

private struct BentoSurface: View {
    let radius: CGFloat
    let ownRim: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(Color(hex: 0x171717))
            shape.strokeBorder(Color.black.opacity(ownRim ? 0.14 : 0), lineWidth: 1)
        }
    }
}

// MARK: Dock pieces

extension View {
    /// Capsule outline in the shape of the theme's surface.
    @ViewBuilder func dockOutline(_ color: Color, cornerRadius: CGFloat) -> some View {
        let theme = DockTheme.current
        if theme.isPixel {
            overlay(PixelShape(inset: 0.5).stroke(color, lineWidth: 1))
        } else {
            overlay(RoundedRectangle(cornerRadius: theme.cornerRadius(cornerRadius), style: .continuous)
                .strokeBorder(color, lineWidth: 1))
        }
    }
}

/// Open app mark: one per window, up to three ("Line" is always just one).
struct DockIndicator: View {
    let style: IndicatorStyle
    /// Nil: the theme color.
    let color: Color?
    let count: Int
    let dimmed: Bool
    /// Side dock: the long marks stand upright, one above the other.
    let vertical: Bool

    var body: some View {
        let marks = style == .line ? 1 : min(max(count, 1), RunningWindowStore.limit)
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 2.5)) : AnyLayout(HStackLayout(spacing: 2.5))
        layout {
            ForEach(0..<marks, id: \.self) { _ in mark(crowded: marks > 1) }
        }
        .opacity(dimmed ? 0.45 : 1)
    }

    private var tint: Color { color ?? Color.primary.opacity(0.85) }

    private func bar(_ length: CGFloat, _ thickness: CGFloat, _ fill: Color) -> some View {
        Capsule().fill(fill).frame(width: vertical ? thickness : length, height: vertical ? length : thickness)
    }

    @ViewBuilder private func mark(crowded: Bool) -> some View {
        switch style {
        case .theme: themeMark(crowded: crowded)
        case .dot: Circle().fill(tint).frame(width: 4, height: 4)
        case .dash: bar(7, 2.5, tint)
        case .line: bar(16, 2.5, tint)
        case .glow: Circle().fill(tint).frame(width: 4, height: 4).shadow(color: tint, radius: 3).shadow(color: tint, radius: 2)
        }
    }

    @ViewBuilder private func themeMark(crowded: Bool) -> some View {
        switch DockTheme.current {
        case .glass, .clearGlass, .frosted:
            Circle().fill(tint).frame(width: 4, height: 4)
        case .black, .thickSlab:
            Circle().fill(color ?? .white).frame(width: 4, height: 4)
        case .lumno:
            Circle().fill(color ?? Color(hex: 0xF0B040)).frame(width: 4, height: 4)
        case .vivid:
            bar(crowded ? 7 : 9, 3.5, color ?? .white)
        case .pixelMeadow:
            // Over the grass, a dark square with a light outline, so it isn't confused with the flowers.
            Rectangle().fill(color ?? Color(hex: 0x46301F)).frame(width: 4, height: 4)
                .padding(1).background(Color(hex: 0xFFF6C8))
        case .cafe:
            Ellipse().fill(color ?? Color(hex: 0x4A2A14)).frame(width: vertical ? 4 : 7, height: vertical ? 7 : 4)
        case .christmas:
            Rectangle().fill(color ?? Color(hex: 0xF2C961)).frame(width: 4, height: 4).rotationEffect(.degrees(45))
        case .costa:
            Circle().fill(color ?? Color(hex: 0xE8634F)).frame(width: 5, height: 5)
        case .neonRain:
            bar(crowded ? 7 : 12, 2.5, color ?? Color(hex: 0xFF2E97))
                .shadow(color: color ?? Color(hex: 0xFF2E97), radius: 3)
        case .pixel:
            Rectangle().fill(color ?? Color(hex: 0x7CE36A)).frame(width: 4, height: 4)
        case .bento:
            bar(crowded ? 7 : 14, 3, color ?? Color(hex: 0xF4512F))
        }
    }
}

/// The background of the name bubble: the same in all themes, from what the system has.
enum DockNameMaterial: Equatable {
    case liquidGlass, translucent

    static func of(_ theme: DockTheme, liquidGlassAvailable: Bool) -> DockNameMaterial {
        liquidGlassAvailable ? .liquidGlass : .translucent
    }

    static var systemHasLiquidGlass: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    /// The system glass, without the theme tint.
    @available(macOS 26.0, *)
    static var glass: Glass { .regular }

    /// Black tint between background and text. In dark mode, over white, the glass (and the material) comes out
    /// too light for white text: measured in a capture, 2.9:1 (and 3.5:1) without the tint. In light mode the
    /// text is black and doesn't need it.
    static func veil(_ scheme: ColorScheme) -> Double { scheme == .dark ? 0.25 : 0 }
}

/// Item name, on hover.
struct DockNameLabel: View {
    let title: String
    /// False draws the capsule of systems before 26.
    var liquidGlass = DockNameMaterial.systemHasLiquidGlass
    @Environment(\.dockTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let text = Text(title)
            .font(theme.labelFont(size: 13))
            // The theme's fontDesign, inherited from the dock, would swap the custom font for the system one.
            .fontDesign(nil)
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(.black.opacity(DockNameMaterial.veil(scheme))))
        if DockNameMaterial.of(theme, liquidGlassAvailable: liquidGlass) == .liquidGlass, #available(macOS 26.0, *) {
            text.glassEffect(DockNameMaterial.glass, in: Capsule())
        } else {
            text.background(Capsule().fill(.regularMaterial))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
        }
    }
}

// MARK: Samples

/// The apps in the theme samples: the first three pinned, filled up without repeating.
enum ThemeSample {
    private static let fallbacks = [finderURL, URL(fileURLWithPath: "/Applications/Safari.app"),
                                    URL(fileURLWithPath: "/System/Applications/System Settings.app")]

    static func apps(pinned: [URL]) -> [URL] {
        var apps = Array(pinned.filter { $0.pathExtension == "app" || BrowserPin($0) != nil }.prefix(3))
        // By file name: the same app may be pinned from another folder.
        for url in fallbacks where apps.count < 3 && !apps.contains(where: { $0.lastPathComponent == url.lastPathComponent }) {
            apps.append(url)
        }
        return apps
    }
}

/// Theme cards, four per row, in the gallery and tour.
struct ThemeGrid: View {
    let themes: [DockTheme]
    var compact = false
    @ObservedObject private var settings = DockSettings.shared
    @ObservedObject private var store = DockStore.shared
    @ObservedObject private var icons = IconStore.shared

    var body: some View {
        let apps = ThemeSample.apps(pinned: store.pinned).map { IconCache.shared.icon(for: $0) }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
            ForEach(themes) { theme in
                ThemeCard(theme: theme, icons: apps, selected: settings.theme == theme, compact: compact) { settings.theme = theme }
            }
        }
    }
}

/// One theme: its bar with three icons over a colored background, and the name below.
private struct ThemeCard: View {
    let theme: DockTheme
    let icons: [NSImage]
    let selected: Bool
    let compact: Bool
    let select: () -> Void

    var body: some View {
        let accent = Color(nsColor: .controlAccentColor)
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        Button(action: select) {
            VStack(spacing: compact ? 3 : 5) {
                preview
                Text(theme.title)
                    .font(compact ? .caption2.weight(.medium) : .caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(compact ? 4 : 5)
            .frame(maxWidth: .infinity)
            .background(shape.fill(selected ? accent.opacity(0.11) : Color.primary.opacity(0.04)))
            .overlay(shape.strokeBorder(selected ? accent : Color.primary.opacity(0.07), lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var preview: some View {
        let side: CGFloat = compact ? 16 : 19
        return ZStack {
            ThemeBackdrop()
            HStack(spacing: compact ? 4 : 5) {
                ForEach(Array(icons.enumerated()), id: \.offset) { _, icon in
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: side, height: side)
                }
            }
            .padding(.horizontal, compact ? 6 : 7)
            .padding(.vertical, compact ? 4 : 5)
            .background(DockGlass(cornerRadius: 9, theme: theme, sample: true))
            // Glass doesn't fix light or dark: the sample follows the window.
            .transformEnvironment(\.colorScheme) { scheme in
                if let appearance = theme.appearance { scheme = appearance.name == .darkAqua ? .dark : .light }
            }
        }
        .frame(height: compact ? 42 : 58)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Card background: a striped gradient, so the glass has something to refract.
private struct ThemeBackdrop: View {
    var body: some View {
        Canvas { context, size in
            let colors = Gradient(colors: [Color(hex: 0x45508A), Color(hex: 0xB86A7E), Color(hex: 0xE0A06A)])
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .linearGradient(colors, startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
            var x = -size.height
            while x < size.width {
                var stripe = Path()
                stripe.addLines([CGPoint(x: x, y: size.height), CGPoint(x: x + size.height, y: 0),
                                 CGPoint(x: x + size.height + 8, y: 0), CGPoint(x: x + 8, y: size.height)])
                context.fill(stripe, with: .color(.white.opacity(0.28)))
                x += 20
            }
        }
    }
}

// MARK: Settings

struct ThemeSettingsSection: View {
    @ObservedObject var settings: DockSettings

    var body: some View {
        Section { ThemeGrid(themes: DockTheme.classics) } header: {
            // Right after the empty preview section, the Form draws the title small, gray and stuck to it.
            title("Classics").padding(.top, 22)
        }
        Section { ThemeGrid(themes: DockTheme.immersives) } header: { title("Immersive") }
        Section("Theme") {
            Text(settings.theme.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
            if settings.theme == .glass {
                Picker("Glass", selection: $settings.glassStyle) {
                    ForEach(GlassStyle.allCases) { Text($0.title).tag($0) }
                }
            } else if settings.theme.hasScene {
                Toggle("Animated scene on the dock", isOn: $settings.themeScenes)
                Text("Stops when the Mac is idle, the dock is hidden or in Low Power Mode. With \"Reduce motion\" on in macOS, decorations stay still.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if settings.theme == .christmas, settings.themeScenes {
                Toggle("Snow over the desktop", isOn: $settings.snowOnDesktop)
                Text("Snow also falls over the wallpaper, behind windows, on every display. It stops when the Mac is idle, with \"Reduce motion\" on and, if \"Save energy on battery\" is on, on battery.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Snow build-up", selection: $settings.snowPace) {
                    ForEach(SnowPace.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: settings.snowPace) { _, _ in SceneActivity.shared.updateSnow() }
                Text("With the dock at the bottom. A click on an empty part of the bar (or \"Clear the snow\" in the menu) removes the pile.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if settings.theme == .costa, settings.themeScenes {
                Toggle("Reflection tracks the pointer", isOn: $settings.reflectionFollows)
                Text("The sun's reflection on the dock varnish moves with the pointer.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if settings.theme == .neonRain, settings.themeScenes {
                Text("A click on an empty part of the bar or on the drone turns off the city lights for a few seconds.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func title(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.headline).foregroundStyle(.primary)
    }
}
