import SwiftUI

// Typeface of panel text (F13): the system one, as always, and Space Grotesk in the Bento panel.
// Each text asks for its font here (`dockFont`), because an explicit font beats the container's.

struct DockFont {
    /// The requested font, the same the panel had before.
    private var system: Font
    /// Its size and weight, for the Bento one.
    private let size: CGFloat
    private var weighted: Font.Weight
    /// Code and hex values stay monospaced.
    private var fixedWidth = false
    private var tabular = false

    private init(_ system: Font, _ size: CGFloat, _ weight: Font.Weight = .regular) {
        self.system = system
        self.size = size
        weighted = weight
    }

    // The text styles, at macOS sizes.
    static let largeTitle = DockFont(.largeTitle, 26)
    static let title = DockFont(.title, 22)
    static let title2 = DockFont(.title2, 17)
    static let title3 = DockFont(.title3, 15)
    static let headline = DockFont(.headline, 13, .bold)
    static let subheadline = DockFont(.subheadline, 11)
    static let body = DockFont(.body, 13)
    static let callout = DockFont(.callout, 12)
    static let footnote = DockFont(.footnote, 10)
    static let caption = DockFont(.caption, 10)
    static let caption2 = DockFont(.caption2, 10, .medium)

    static func system(size: CGFloat, weight: Font.Weight? = nil, design: Font.Design? = nil) -> DockFont {
        var font = DockFont(.system(size: size, weight: weight, design: design), size, weight ?? .regular)
        font.fixedWidth = design == .monospaced
        return font
    }

    static func system(_ style: Font.TextStyle, design: Font.Design? = nil) -> DockFont {
        let styles: [Font.TextStyle: DockFont] = [
            .largeTitle: .largeTitle, .title: .title, .title2: .title2, .title3: .title3, .headline: .headline,
            .subheadline: .subheadline, .body: .body, .callout: .callout, .footnote: .footnote,
            .caption: .caption, .caption2: .caption2,
        ]
        var font = styles[style] ?? .body
        font.system = .system(style, design: design)
        font.fixedWidth = design == .monospaced
        return font
    }

    func weight(_ weight: Font.Weight) -> DockFont {
        var font = self
        font.system = system.weight(weight)
        font.weighted = weight
        return font
    }

    func bold() -> DockFont { weight(.bold) }

    func monospaced() -> DockFont {
        var font = self
        font.system = system.monospaced()
        font.fixedWidth = true
        return font
    }

    func monospacedDigit() -> DockFont {
        var font = self
        font.system = system.monospacedDigit()
        font.tabular = true
        return font
    }

    /// `theme` is that of the panel the text is in; nil outside a panel (Settings, alerts).
    func font(in theme: DockTheme?) -> Font {
        guard theme == .bento, !fixedWidth else { return system }
        let font = DockTheme.bento.faceFont(size: size, weight: weighted, design: nil)
        return tabular ? font.monospacedDigit() : font
    }
}

private struct PanelThemeKey: EnvironmentKey { static let defaultValue: DockTheme? = nil }

extension EnvironmentValues {
    /// Only the dock panel container fills it in.
    var panelTheme: DockTheme? {
        get { self[PanelThemeKey.self] }
        set { self[PanelThemeKey.self] = newValue }
    }
}

private struct DockFontModifier: ViewModifier {
    @Environment(\.panelTheme) private var theme
    let font: DockFont

    func body(content: Content) -> some View { content.font(font.font(in: theme)) }
}

private struct PanelLetter: ViewModifier {
    @ObservedObject private var settings = DockSettings.shared

    func body(content: Content) -> some View {
        let theme = settings.theme
        content
            .environment(\.panelTheme, theme)
            // Text that asks for no font at all (fields, labels) also comes out in the Bento one. Native AppKit
            // controls (bordered button, segmented picker) keep the system font, and that is accepted.
            .transformEnvironment(\.font) { font in
                if theme == .bento { font = DockFont.body.font(in: theme) }
            }
    }
}

extension View {
    func dockFont(_ font: DockFont) -> some View { modifier(DockFontModifier(font: font)) }

    /// On the panel container: tells the texts which theme they are in.
    func dockPanelLetter() -> some View { modifier(PanelLetter()) }
}
