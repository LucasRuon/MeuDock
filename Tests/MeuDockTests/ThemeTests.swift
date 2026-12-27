import AppKit
import SwiftUI
import Testing
@testable import MeuDock

/// The English source key has a distinct Portuguese translation.
private func hasPortuguese(_ key: String) -> Bool {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let portuguese = NSDictionary(contentsOf: root.appendingPathComponent("Resources/pt.lproj/Localizable.strings"))
    guard let text = portuguese?[key] as? String else { return false }
    return !text.isEmpty && text != key
}

/// The view drawn off screen, one pixel per point, in 8-bit sRGB.
private struct Bitmap {
    let width: Int, height: Int
    let bytes: [UInt8]

    subscript(x: Int, y: Int) -> (Int, Int, Int) {
        let at = (y * width + x) * 4
        return (Int(bytes[at]), Int(bytes[at + 1]), Int(bytes[at + 2]))
    }

    func count(_ matches: ((Int, Int, Int)) -> Bool) -> Int {
        var total = 0
        for y in 0..<height { for x in 0..<width where matches(self[x, y]) { total += 1 } }
        return total
    }
}

/// Don't draw here a face that asks for a secret when it appears (the GitHub one reads the Keychain).
@MainActor private func bitmap(_ view: some View) -> Bitmap {
    let renderer = ImageRenderer(content: view)
    renderer.scale = 1
    let image = renderer.cgImage!
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return Bitmap(width: image.width, height: image.height, bytes: bytes)
}

private func near(_ color: (Int, Int, Int), _ red: Int, _ green: Int, _ blue: Int) -> Bool {
    abs(color.0 - red) <= 3 && abs(color.1 - green) <= 3 && abs(color.2 - blue) <= 3
}

private let sampleContributions = GitHubContributions(
    user: "example", fetched: Date(timeIntervalSince1970: 0),
    days: (1...28).map { GitHubDay(date: String(format: "2026-12-%02d", $0), count: 3, level: 3) }, viaAPI: false)

/// F13, S2: transparent Glass and Frosted are themes, and the look of the classics follows the mock.
@Suite struct ClassicThemeTests {
    @Test func bentoFont() {
        let bento = DockTheme.bento
        #expect(bento.labelFont(size: 13) == Font.custom("Space Grotesk", fixedSize: 13).weight(.medium))
        #expect(bento.faceFont(size: 12, weight: .semibold, design: .rounded)
            == Font.custom("Space Grotesk", fixedSize: 12).weight(.bold))
        #expect(bento.cssFont.contains("Space Grotesk"))
        // Only Bento changes the font of the faces.
        for theme in [DockTheme.glass, .clearGlass, .frosted, .black, .lumno] {
            #expect(theme.faceFont(size: 12, weight: .semibold, design: .rounded)
                == Font.system(size: 12, weight: .semibold, design: .rounded))
            #expect(!theme.cssFont.contains("Space Grotesk"))
        }
    }

    @Test func classicsHaveNoScene() {
        for theme in [DockTheme.glass, .clearGlass, .frosted, .black, .lumno, .bento, .thickSlab, .vivid] {
            #expect(!theme.hasScene, "\(theme.rawValue)")
        }
        // The immersive ones keep their own.
        for theme in [DockTheme.cafe, .christmas, .costa, .neonRain, .pixel, .pixelMeadow] {
            #expect(theme.hasScene, "\(theme.rawValue)")
        }
    }

    @Test func bentoDescription() {
        let text = "Dark tray, with open apps marked in red."
        #expect(DockTheme.bento.detail == text)
        #expect(hasPortuguese(text))
        // Those of the two new themes.
        let clear = "Glass with almost no color, with the background in plain view."
        let frosted = "A milky glass that hides what is behind it."
        #expect(DockTheme.clearGlass.detail == clear)
        #expect(DockTheme.frosted.detail == frosted)
        #expect(hasPortuguese(clear) && hasPortuguese(frosted))
    }

    @Test @MainActor func bentoPlates() {
        // The dock faces and the number blocks in the panel use the same block (AC 17).
        #expect(DockTheme.bento.widgetPlateHex == 0x2A2A2A)
        for theme in DockTheme.allCases where theme != .bento { #expect(theme.widgetPlateHex == nil, "\(theme.rawValue)") }
        // The real GitHub panel, with sample data: in Bento the four numbers get the block.
        func plate(_ theme: DockTheme) -> Int {
            let pane = GitHubContributionsPane(fixed: sampleContributions)
                .frame(width: 400)
                .background(Color(hex: 0x171717))
                .environment(\.colorScheme, .dark)
                .environment(\.dockTheme, theme)
            return bitmap(pane).count { near($0, 0x2A, 0x2A, 0x2A) }
        }
        // Four blocks of about 90 × 38 pt; without them what is left is the legend square.
        #expect(plate(.bento) > 6000)
        #expect(plate(.black) < 1000)
    }

    @Test @MainActor func gridFollowsTheEnvironmentTheme() {
        // In the Settings preview the theme changes without the grid's data changing (AC 23).
        for (theme, red, green, blue) in [(DockTheme.lumno, 0xE8, 0xA8, 0x38), (.bento, 0xF4, 0x51, 0x2F), (.black, 0x36, 0xC4, 0x63)] {
            let week: [GitHubDay?] = Array(repeating: GitHubDay(date: "2026-12-01", count: 9, level: 4), count: 7)
            let grid = ContributionGrid(weeks: [week], cell: 10, gap: 2).environment(\.dockTheme, theme)
            #expect(bitmap(grid).count { near($0, red, green, blue) } > 400, "\(theme.rawValue)")
        }
        // The face reads the same environment, but is not drawn here:
        // on appearing it asks the Keychain for the token.
    }

    @Test @MainActor func lineOnlyOnTheBarAndPanels() {
        /// The color of the middle of the top border.
        func rim(_ theme: DockTheme, line: Bool) -> (Int, Int, Int) {
            let surface = DockGlass(cornerRadius: 10, theme: theme, edgeLine: line).frame(width: 60, height: 40)
            return bitmap(surface)[30, 0]
        }
        // Alerts, switcher and capsules: the previous border (cream in Lumno, dark in Bento, 16% white in Black).
        #expect(rim(.lumno, line: false).2 > 110)
        #expect(rim(.bento, line: false).0 < 0x17)
        #expect(rim(.black, line: false).0 > 40)
        // Bar, panels and swatches: the AC 7 line.
        #expect(rim(.lumno, line: true).2 < 70)
        #expect(rim(.bento, line: true).0 > 0x20)
        #expect(rim(.black, line: true).0 < 40)
    }

    @Test @MainActor func barLineOpensInTheDrawing() {
        // With the stretch covered, only the background remains there;
        // outside it the amber line continues (AC 7).
        let seam = BarSeam()
        seam.gap = 20...40
        let bar = bitmap(DockGlass(cornerRadius: 10, theme: .lumno, edgeLine: true, seam: seam).frame(width: 60, height: 40))
        #expect(bar[30, 0].0 < 60)
        #expect(bar[12, 0].0 > 90)
        #expect(bar[48, 0].0 > 90)
    }

    @Test func bentoPanelFont() {
        func grotesk(_ size: CGFloat, _ weight: Font.Weight) -> Font { .custom("Space Grotesk", fixedSize: size).weight(weight) }
        #expect(DockFont.headline.font(in: .bento) == grotesk(13, .bold))
        #expect(DockFont.caption.font(in: .bento) == grotesk(10, .regular))
        #expect(DockFont.callout.weight(.semibold).font(in: .bento) == grotesk(12, .bold))
        #expect(DockFont.title3.font(in: .bento) == grotesk(15, .regular))
        #expect(DockFont.system(size: 26, weight: .light, design: .rounded).font(in: .bento) == grotesk(26, .light))
        #expect(DockFont.caption.monospacedDigit().font(in: .bento) == grotesk(10, .regular).monospacedDigit())
        // Code stays in a monospaced font.
        #expect(DockFont.system(.callout, design: .monospaced).font(in: .bento) == Font.system(.callout, design: .monospaced))
        // Outside the Bento panel it is the previous font, with nothing extra.
        for theme in [DockTheme?.none] + DockTheme.allCases.filter({ $0 != .bento }).map(Optional.some) {
            #expect(DockFont.headline.font(in: theme) == Font.headline)
            #expect(DockFont.caption.weight(.medium).font(in: theme) == Font.caption.weight(.medium))
            #expect(DockFont.system(size: 13).font(in: theme) == Font.system(size: 13))
            #expect(DockFont.system(size: 15, weight: .semibold).font(in: theme) == Font.system(size: 15, weight: .semibold))
            #expect(DockFont.system(.callout, design: .monospaced).font(in: theme) == Font.system(.callout, design: .monospaced))
        }
    }

    @Test func bentoSemiboldWeight() {
        // In Space Grotesk semibold comes out the same as medium: in Bento it goes in the Bold cut (AC 18).
        let bento = DockTheme.bento
        #expect(bento.faceFont(size: 12, weight: .semibold, design: nil) == bento.faceFont(size: 12, weight: .bold, design: nil))
        #expect(bento.faceFont(size: 12, weight: .medium, design: nil) == Font.custom("Space Grotesk", fixedSize: 12).weight(.medium))
        #expect(bento.faceFont(size: 12, weight: .regular, design: nil) == Font.custom("Space Grotesk", fixedSize: 12).weight(.regular))
        #expect(DockTheme.black.faceFont(size: 12, weight: .semibold, design: nil) == Font.system(size: 12, weight: .semibold))
    }

    @Test func lumnoDescription() {
        let text = "Graphite with a thread of amber light on the edge."
        #expect(DockTheme.lumno.detail == text)
        #expect(hasPortuguese(text))
    }

    @Test func classicsAppearance() {
        for theme in [DockTheme.clearGlass, .frosted, .bento] {
            #expect(theme.appearance?.name == .darkAqua, "\(theme.rawValue)")
        }
        #expect(DockTheme.glass.appearance == nil)
    }

    @Test func nameMaterialInEveryTheme() {
        let themes: [DockTheme] = [.glass, .clearGlass, .frosted, .black, .lumno, .bento, .thickSlab, .vivid,
                                   .cafe, .christmas, .costa, .neonRain, .pixel, .pixelMeadow]
        #expect(themes == DockTheme.allCases)
        for theme in themes {
            #expect(DockNameMaterial.of(theme, liquidGlassAvailable: true) == .liquidGlass, "\(theme.rawValue)")
            #expect(DockNameMaterial.of(theme, liquidGlassAvailable: false) == .translucent, "\(theme.rawValue)")
        }
        // The glass is the system's regular one, with no tint.
        if #available(macOS 26.0, *) {
            #expect(DockNameMaterial.glass == .regular)
            #expect(DockNameMaterial.glass != .regular.tint(.black) && DockNameMaterial.glass != .clear)
        }
    }

    @Test func githubGridByTheme() {
        let tints: [(DockTheme, UInt32)] = [(.clearGlass, 0x36C463), (.frosted, 0x36C463), (.black, 0x36C463),
                                            (.lumno, 0xE8A838), (.bento, 0xF4512F), (.glass, 0x36C463)]
        for (theme, hex) in tints {
            for (level, opacity) in [(1, 0.4), (2, 0.6), (3, 0.8), (4, 1.0)] {
                #expect(GitHubPalette.color(level, theme: theme) == Color(hex: hex, opacity: opacity), "\(theme.rawValue) \(level)")
            }
        }
        // The other themes keep the previous palette.
        let greens = [Color(red: 0.55, green: 0.85, blue: 0.55), Color(red: 0.25, green: 0.72, blue: 0.38),
                      Color(red: 0.12, green: 0.56, blue: 0.27), Color(red: 0.05, green: 0.40, blue: 0.18)]
        for theme in [DockTheme.thickSlab, .vivid, .cafe, .christmas, .costa, .neonRain, .pixel, .pixelMeadow] {
            for level in 1...4 { #expect(GitHubPalette.color(level, theme: theme) == greens[level - 1], "\(theme.rawValue) \(level)") }
        }
        for theme in DockTheme.allCases { #expect(GitHubPalette.color(0, theme: theme) == Color.primary.opacity(0.09)) }
    }

    @Test func glassesWithoutGlassEffect() {
        for style in GlassStyle.allCases {
            #expect(DockTheme.frosted.glassLook(style: style)?.fallback
                == GlassFallback(material: 1, veil: 0x3A363E, veilOpacity: 0.62))
            #expect(DockTheme.clearGlass.glassLook(style: style)?.fallback == GlassFallback(material: 0.6))
        }
        // Glass follows the finish, and the other themes are not made of glass.
        #expect(DockTheme.glass.glassLook(style: .system)?.fallback == GlassFallback(material: 1))
        #expect(DockTheme.glass.glassLook(style: .smoky)?.fallback == GlassFallback(material: 1, veil: 0, veilOpacity: 0.35))
        #expect(DockTheme.black.glassLook(style: .system) == nil)
    }

    /// F13.8: the dark veil at the seam between panel and bar; smoked is already dark and gets none.
    @Test func seamVeilByGlass() {
        #expect(GlassLook.system.seamVeil == 0.25)
        #expect(GlassLook.clear.seamVeil == 0.25)
        #expect(GlassLook.frosted.seamVeil == 0.12)
        #expect(GlassLook.smoky.seamVeil == 0)
    }

    /// What was stored → the theme and the finish (nil: key absent).
    private static let oldSettings: [(String?, String, DockTheme, GlassStyle)] = [
        ("glass", "clear", .clearGlass, .system),
        (nil, "clear", .clearGlass, .system),
        ("glass", "frosted", .frosted, .system),
        (nil, "frosted", .frosted, .system),
        ("glass", "smoky", .glass, .smoky),
        (nil, "smoky", .glass, .smoky),
        ("costa", "clear", .costa, .system),
        ("costa", "frosted", .costa, .system),
        ("theme that does not exist", "clear", .clearGlass, .system),
    ]

    private func defaults(theme: String?, glassStyle: String) -> TestDefaults {
        let test = TestDefaults()
        if let theme { test.store.set(theme, forKey: "theme") }
        test.store.set(glassStyle, forKey: "glassStyle")
        return test
    }

    private func settings(_ test: TestDefaults) -> DockSettings {
        DockSettings(store: test.store, domain: test.name, nativeMinimizeToApp: false)
    }

    @Test func oldFinishBecomesATheme() {
        for (theme, glassStyle, expected, style) in Self.oldSettings {
            let test = defaults(theme: theme, glassStyle: glassStyle)
            let migrated = settings(test)
            let origin = "\(theme ?? "absent") + \(glassStyle)"
            #expect(migrated.theme == expected, "\(origin)")
            #expect(migrated.glassStyle == style, "\(origin)")
            let saved = test.store.persistentDomain(forName: test.name) ?? [:]
            #expect(saved["theme"] as? String == expected.rawValue, "\(origin)")
            #expect(saved["glassStyle"] as? String == style.rawValue, "\(origin)")
        }
    }

    @Test func migrationHoldsOnTheSecondLaunch() {
        for (theme, glassStyle, expected, style) in Self.oldSettings {
            let test = defaults(theme: theme, glassStyle: glassStyle)
            _ = settings(test)
            let second = settings(test)
            #expect(second.theme == expected && second.glassStyle == style, "\(theme ?? "absent") + \(glassStyle)")
        }
        // Whoever picks a new theme afterwards stays on it, with the finish kept for Glass.
        let test = TestDefaults()
        let first = settings(test)
        first.glassStyle = .smoky
        first.theme = .clearGlass
        let second = settings(test)
        #expect(second.theme == .clearGlass)
        #expect(second.glassStyle == .smoky)
    }

    @Test func glassHasTwoFinishes() {
        #expect(GlassStyle.allCases == [.system, .smoky])
        #expect(GlassStyle.allCases.map(\.rawValue) == ["system", "smoky"])
        #expect(GlassStyle.allCases.map(\.title) == ["Default", "Smoked"])
    }
}

/// F13, S3: the gallery shows how each theme looks.
@Suite struct ThemeGalleryTests {
    private let classics: [DockTheme] = [.glass, .clearGlass, .frosted, .black, .lumno, .bento, .thickSlab, .vivid]
    private let immersives: [DockTheme] = [.cafe, .christmas, .costa, .neonRain, .pixel, .pixelMeadow]

    @Test func classicsOrder() {
        #expect(DockTheme.classics == classics)
        #expect(DockTheme.classics.map(\.title)
            == ["Glass", "Clear glass", "Frosted", "Black", "Lumno", "Bento", "Thick slab", "Vivid"])
    }

    @Test func immersivesOrder() {
        #expect(DockTheme.immersives == immersives)
        #expect(DockTheme.immersives.map(\.title) == ["Café", "Christmas", "Coast", "Neon Rain", "Pixel", "Pixel meadow"])
    }

    @Test func allThemesInGalleryOrder() {
        // The tour and the "Theme" menu go through `allCases`.
        #expect(DockTheme.allCases.count == 14)
        #expect(DockTheme.allCases == classics + immersives)
    }

    @Test func cardIcons() {
        func app(_ path: String) -> URL { URL(fileURLWithPath: path) }
        let finder = app("/System/Library/CoreServices/Finder.app")
        let safari = app("/Applications/Safari.app")
        let settings = app("/System/Applications/System Settings.app")
        let one = app("/Applications/One.app"), two = app("/Applications/Two.app"), three = app("/Applications/Three.app")
        func paths(_ pinned: [URL]) -> [String] { ThemeSample.apps(pinned: pinned).map(\.path) }

        #expect(paths([finder, one, two, three]) == [finder, one, two].map(\.path))
        #expect(paths([]) == [finder, safari, settings].map(\.path))
        #expect(paths([finder]) == [finder, safari, settings].map(\.path))
        #expect(paths([finder, one]) == [finder, one, safari].map(\.path))
        // No repeating what is already pinned, even coming from another folder.
        #expect(paths([finder, safari]) == [finder, safari, settings].map(\.path))
        #expect(paths([settings]) == [settings, finder, safari].map(\.path))
        let cryptex = app("/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app")
        #expect(paths([finder, cryptex]) == [finder, cryptex, settings].map(\.path))
        // What is not an app (folder, link) does not become a sample.
        #expect(paths([finder, app("/Users/x/Downloads"), one]) == [finder, one, safari].map(\.path))
    }

    @Test func searchFindsTheNewThemes() {
        for name in ["Frosted", "Clear glass"] {
            #expect(SettingsPanel.themes.matches(name)?.contains(name) == true, "\(name)")
        }
    }
}

/// F13: with a joined panel on top, the pet disappears entirely under it.
@Suite struct PetUnderPanelTests {
    @Test func petHidesUnderThePanel() {
        // Screen coordinates (y up). The panel goes one point into the bar, as in the app.
        let bar = CGRect(x: 100, y: 6, width: 600, height: 80)
        let panel = CGRect(x: 250, y: bar.maxY - 1, width: 200, height: 260)
        let visible = PetStage.uncovered(by: CGPath(rect: panel, transform: nil), bar: bar)
        // On the stage the ground (top of the bar) is `y == height`, with y pointing down.
        let floor = PetStage.height
        // Under the panel nothing shows: not even what the tail and paws lower into the bar.
        for x in [CGFloat(151), 250, 349] {
            for y in [floor - 20, floor, floor + 0.5, floor + 1.5, floor + 3] {
                #expect(!visible.contains(CGPoint(x: x, y: y)), "\(x), \(y)")
            }
        }
        // Beside it the critter stays whole, stepping where it stepped.
        for x in [CGFloat(100), 149, 351, 500] {
            for y in [floor - 20, floor, floor + 2] { #expect(visible.contains(CGPoint(x: x, y: y)), "\(x), \(y)") }
        }
    }
}
