import AppKit

/// Ready-made packs (F10.9.2 and F11.13): styles over marks drawn here, in strokes. No drawing
/// comes from another app or SF Symbols: each mark says what the app does. Only "Tinted" uses the
/// app's own icon, read from the system.
enum BuiltInPack: String, CaseIterable, Identifiable {
    case brand, glass, line, mono, pastel
    // The theme ones and the tinted logo (F11.13).
    case cafe, costa, pixel, christmas, neon, tinted

    /// "/" can't go in a file name: it never collides with the folder of a user's pack.
    var id: String { "meudock/" + rawValue }
    init?(id: String) {
        guard id.hasPrefix("meudock/") else { return nil }
        self.init(rawValue: String(id.dropFirst(8)))
    }

    var title: String {
        switch self {
        case .brand: return String(localized: "Brand")
        case .glass: return String(localized: "Glass")
        case .line: return String(localized: "Line")
        case .mono: return String(localized: "Mono")
        case .pastel: return String(localized: "Pastel")
        case .cafe: return String(localized: "Café")
        case .costa: return String(localized: "Coast")
        case .pixel: return "Pixel"
        case .christmas: return String(localized: "Christmas")
        case .neon: return "Neon"
        case .tinted: return String(localized: "Tinted")
        }
    }
}

enum BuiltInIcons {
    /// Strokes on a 24×24 grid, with y pointing down: M, L, Q, C and Z as in SVG;
    /// `O cx cy r` is a circle, `D cx cy r` a filled dot and `R x y width height radius` a rectangle.
    private struct Mark {
        let color: String
        let path: String
    }

    private static let marks: [String: Mark] = [
        "finder": Mark(color: "#2F8FE8", path: "R 3 3 18 18 5 D 8.5 9 1.2 D 15.5 9 1.2 M 12.8 3.5 Q 9.5 11 11 13 L 13 13 M 7 15.5 Q 12 19.5 17 15.5"),
        "compass": Mark(color: "#1E9BF0", path: "O 12 12 9 M 16 8 L 13.5 13.5 L 8 16 L 10.5 10.5 Z"),
        "globe": Mark(color: "#3E7BD6", path: "O 12 12 9 M 3 12 L 21 12 M 12 3 Q 4.5 12 12 21 Q 19.5 12 12 3"),
        "envelope": Mark(color: "#2A86F0", path: "R 3 5.5 18 13 2.5 M 4 7.5 L 12 13.5 L 20 7.5"),
        "bubble": Mark(color: "#35C759", path: "M 12 4 C 17 4 21 7 21 11 C 21 15 17 18 12 18 Q 11 18 10 17.8 L 5.5 20.5 L 6.3 16.4 C 4.2 15 3 13.2 3 11 C 3 7 7 4 12 4 Z"),
        "calendar": Mark(color: "#E8544E", path: "R 3.5 4.5 17 16 3 M 3.5 9.5 L 20.5 9.5 M 8 2.8 L 8 6 M 16 2.8 L 16 6 D 8 13.5 1 D 12 13.5 1 D 16 13.5 1 D 8 17 1 D 12 17 1"),
        "note": Mark(color: "#E5B93C", path: "M 6 3.5 L 18 3.5 Q 19.5 3.5 19.5 5 L 19.5 15 L 14 20.5 L 6 20.5 Q 4.5 20.5 4.5 19 L 4.5 5 Q 4.5 3.5 6 3.5 Z M 19.5 15 L 14 15 L 14 20.5 M 8 8 L 16 8 M 8 11.5 L 16 11.5"),
        "checklist": Mark(color: "#EE8A45", path: "O 6 7 2 D 6 7 0.8 M 11 7 L 20 7 O 6 17 2 M 11 17 L 20 17"),
        "music": Mark(color: "#F0455A", path: "O 6.5 18 2.8 O 17 16 2.8 M 9.3 18 L 9.3 6 L 19.8 3.8 L 19.8 16 M 9.3 9.5 L 19.8 7.3"),
        "flower": Mark(color: "#D9629C", path: "O 12 6.5 3.2 O 17.2 10.3 3.2 O 15.2 16.4 3.2 O 8.8 16.4 3.2 O 6.8 10.3 3.2 D 12 12 1.6"),
        "gear": Mark(color: "#8A8A90", path: "M 10.1 5.0 L 10.5 2.4 L 13.5 2.4 L 13.9 5.0 L 15.6 5.8 L 17.7 4.2 L 19.8 6.3 L 18.2 8.4 L 19.0 10.1 L 21.6 10.5 L 21.6 13.5 L 19.0 13.9 L 18.2 15.6 L 19.8 17.7 L 17.7 19.8 L 15.6 18.2 L 13.9 19.0 L 13.5 21.6 L 10.5 21.6 L 10.1 19.0 L 8.4 18.2 L 6.3 19.8 L 4.2 17.7 L 5.8 15.6 L 5.0 13.9 L 2.4 13.5 L 2.4 10.5 L 5.0 10.1 L 5.8 8.4 L 4.2 6.3 L 6.3 4.2 L 8.4 5.8 Z O 12 12 3.2"),
        "terminal": Mark(color: "#4A4A52", path: "R 2.5 4 19 16 3 M 6.5 9 L 10 12 L 6.5 15 M 12.5 15.5 L 17 15.5"),
        "store": Mark(color: "#1E8CF0", path: "M 4.5 8.5 L 19.5 8.5 L 18.5 19 Q 18.4 20.5 17 20.5 L 7 20.5 Q 5.6 20.5 5.5 19 Z M 8.5 8.5 L 8.5 7 C 8.5 2.5 15.5 2.5 15.5 7 L 15.5 8.5"),
        "pin": Mark(color: "#3DAE6B", path: "M 12 21.5 C 8 17 5 13.5 5 10 C 5 6 8 3 12 3 C 16 3 19 6 19 10 C 19 13.5 16 17 12 21.5 Z O 12 10 2.6"),
        "camera": Mark(color: "#2FBF5B", path: "R 2.5 6.5 13.5 11 3 M 16 10.5 L 21.5 7.5 L 21.5 16.5 L 16 13.5"),
        "person": Mark(color: "#A98B6F", path: "O 12 8 4 M 4.5 20.5 C 5 12.5 19 12.5 19.5 20.5"),
        "tv": Mark(color: "#3A3A42", path: "R 2.5 4.5 19 13 2.5 M 8 21 L 16 21 M 10 8 L 15 11 L 10 14 Z"),
        "podcast": Mark(color: "#9A4FD8", path: "D 12 10.5 2 M 12 14 L 12 20 M 8 14.5 C 5 11.5 7 6 12 6 C 17 6 19 11.5 16 14.5 M 6 18 C 0 12.5 3.5 2.5 12 2.5 C 20.5 2.5 24 12.5 18 18"),
        "book": Mark(color: "#F08A2E", path: "M 12 6 Q 8 3 3 4.5 L 3 18.5 Q 8 17 12 20 Q 16 17 21 18.5 L 21 4.5 Q 16 3 12 6 L 12 20"),
        "calculator": Mark(color: "#F59A23", path: "R 5 2.5 14 19 3 M 8 7 L 16 7 D 8.5 12 1 D 12 12 1 D 15.5 12 1 D 8.5 16.5 1 D 12 16.5 1 D 15.5 16.5 1"),
        "clock": Mark(color: "#4C4C55", path: "O 12 12 9 M 12 6.5 L 12 12 L 16 14.5"),
        "weather": Mark(color: "#3FA3E8", path: "O 8 8 3.5 M 8 1.8 L 8 2.8 M 1.8 8 L 2.8 8 M 3.6 3.6 L 4.4 4.4 M 12.4 3.6 L 11.6 4.4 M 9 20 C 4.5 20 4.5 14 9 14 C 9.5 10 16 10 16.5 13.5 C 21.5 13 21.5 20 17 20 Z"),
        "eye": Mark(color: "#4A90D9", path: "M 2.5 12 Q 12 2 21.5 12 Q 12 22 2.5 12 Z O 12 12 3.2"),
        "document": Mark(color: "#7C8798", path: "M 6 2.8 L 14 2.8 L 19.5 8.3 L 19.5 19.5 Q 19.5 21.2 18 21.2 L 6 21.2 Q 4.5 21.2 4.5 19.5 L 4.5 4.5 Q 4.5 2.8 6 2.8 Z M 14 2.8 L 14 8.3 L 19.5 8.3 M 8 13 L 16 13 M 8 17 L 14 17"),
        "layers": Mark(color: "#7B5CE0", path: "M 12 3 L 21 8 L 12 13 L 3 8 Z M 3 12.5 L 12 17.5 L 21 12.5 M 3 16.5 L 12 21.5 L 21 16.5"),
        "pulse": Mark(color: "#2FA36B", path: "M 2.5 12.5 L 7 12.5 L 9.5 6 L 14 19 L 16.5 12.5 L 21.5 12.5"),
        "disk": Mark(color: "#7A828E", path: "R 3 4 18 16 3 M 3 14 L 21 14 D 17.5 17 1.2 M 6 17 L 11 17"),
        "key": Mark(color: "#D9A62E", path: "O 8 15 4.5 M 11.2 11.8 L 20 3 M 16.5 6.5 L 19.5 9.5 M 14 9 L 16.5 11.5"),
        "phone": Mark(color: "#2FBF5B", path: "M 6 3.5 L 9 3.5 L 11 8.5 L 8.5 10 Q 10.5 14 14 15.5 L 15.5 13 L 20.5 15 L 20.5 18 Q 20.5 20.5 18 20.5 C 10 20 4 14 3.5 6 Q 3.5 3.5 6 3.5 Z"),
        "grid": Mark(color: "#565C68", path: "D 6 6 1.7 D 12 6 1.7 D 18 6 1.7 D 6 12 1.7 D 12 12 1.7 D 18 12 1.7 D 6 18 1.7 D 12 18 1.7 D 18 18 1.7"),
        "home": Mark(color: "#F2A23A", path: "M 3 11 L 12 3.5 L 21 11 M 5.5 9.5 L 5.5 20 L 18.5 20 L 18.5 9.5 M 10 20 L 10 14 L 14 14 L 14 20"),
        "chart": Mark(color: "#2E3138", path: "M 3.5 3.5 L 3.5 20.5 L 20.5 20.5 M 7 16 L 11 11 L 14 14 L 20 6"),
        "waveform": Mark(color: "#E0453A", path: "M 3 10 L 3 14 M 6.6 7 L 6.6 17 M 10.2 3.5 L 10.2 20.5 M 13.8 8 L 13.8 16 M 17.4 5.5 L 17.4 18.5 M 21 10 L 21 14"),
        "brush": Mark(color: "#E0662F", path: "M 20.5 3.5 L 11 13 M 8.5 13.5 Q 4 14 4.5 18 Q 4.5 20 3 20.5 Q 9 22.5 11 18.5 Q 12.5 14.5 8.5 13.5 Z"),
        "shortcuts": Mark(color: "#C2449A", path: "R 3 3 12 12 3.5 R 9 9 12 12 3.5"),
        "code": Mark(color: "#2D7FD3", path: "M 8 6.5 L 2.5 12 L 8 17.5 M 16 6.5 L 21.5 12 L 16 17.5 M 14 4.5 L 10 19.5"),
        "hammer": Mark(color: "#1C84E8", path: "M 3 7 L 8 2.5 L 14 8.5 L 11 11.5 Z M 11 9.5 L 21 19.5 L 18.5 21.5 L 9 11"),
        "spark": Mark(color: "#D5744F", path: "M 12 2.5 Q 13 11 21.5 12 Q 13 13 12 21.5 Q 11 13 2.5 12 Q 11 11 12 2.5 Z"),
        "people": Mark(color: "#5B5FC7", path: "O 8.5 8 3.2 M 2.5 19 C 3 12.5 14 12.5 14.5 19 O 16.5 9 2.6 M 16.5 14 C 20 14.5 21.3 16.5 21.5 19"),
        "video": Mark(color: "#2D8CFF", path: "R 3 5 18 14 4 M 10 9 L 15 12 L 10 15 Z"),
        "streaming": Mark(color: "#1DB954", path: "O 12 12 9.5 M 6.5 9 Q 12.5 7 18 10 M 7.2 12.5 Q 12 11 17 13.5 M 8 16 Q 12 15 15.5 17"),
        "game": Mark(color: "#6C55D9", path: "R 2.5 7 19 11 5 M 7.5 10 L 7.5 15 M 5 12.5 L 10 12.5 D 15.5 11 1.2 D 18 13.8 1.2"),
        "network": Mark(color: "#3B4252", path: "O 12 5 2.5 O 5 18 2.5 O 19 18 2.5 M 10.8 7.2 L 6.2 15.8 M 13.2 7.2 L 17.8 15.8 M 7.5 18 L 16.5 18"),
        "box": Mark(color: "#2396ED", path: "M 12 2.8 L 20.5 7.3 L 20.5 16.7 L 12 21.2 L 3.5 16.7 L 3.5 7.3 Z M 3.5 7.3 L 12 12 L 20.5 7.3 M 12 12 L 12 21.2"),
        "sticky": Mark(color: "#E0B02B", path: "M 4 4 L 20 4 L 20 14 L 14 20 L 4 20 Z M 14 20 L 14 14 L 20 14"),
        "mic": Mark(color: "#E45D5D", path: "R 9 2.8 6 11 3 M 5.5 11 C 5.5 19 18.5 19 18.5 11 M 12 17 L 12 21 M 8.5 21 L 15.5 21"),
        "folder": Mark(color: "#3F9CEB", path: "M 3 7 Q 3 5 5 5 L 9 5 L 11.5 7.5 L 19 7.5 Q 21 7.5 21 9.5 L 21 17 Q 21 19 19 19 L 5 19 Q 3 19 3 17 Z M 3 10.5 L 21 10.5"),
        "trash": Mark(color: "#8A8A90", path: "M 4.5 6 L 19.5 6 M 9 6 L 9 3.5 L 15 3.5 L 15 6 M 6 6 L 7 19.5 Q 7.1 21 8.5 21 L 15.5 21 Q 16.9 21 17 19.5 L 18 6 M 10 10 L 10.3 17 M 14 10 L 13.7 17"),
        "trash-full": Mark(color: "#8A8A90", path: "M 4.5 8 L 19.5 8 M 6 8 L 7 19.5 Q 7.1 21 8.5 21 L 15.5 21 Q 16.9 21 17 19.5 L 18 8 M 6.5 8 L 8.5 3.5 L 12 6 L 14.5 2.8 L 17.5 8 M 10 11.5 L 10.3 17.5 M 14 11.5 L 13.7 17.5"),
    ]

    /// App identifier → mark. An app not on the list uses its own icon (in Line, the initial).
    private static let apps: [String: String] = {
        let groups: [String: String] = [
            "finder": "com.apple.finder",
            "compass": "com.apple.Safari com.apple.SafariTechnologyPreview",
            "globe": "com.google.Chrome com.google.Chrome.canary org.mozilla.firefox com.microsoft.edgemac com.brave.Browser company.thebrowser.Browser company.thebrowser.dia app.zen-browser.zen com.operasoftware.Opera com.vivaldi.Vivaldi",
            "envelope": "com.apple.mail com.microsoft.Outlook com.readdle.smartemail-Mac",
            "bubble": "com.apple.MobileSMS net.whatsapp.WhatsApp ru.keepcoder.Telegram org.telegram.desktop com.tdesktop.Telegram com.tinyspeck.slackmacgap com.hnc.Discord org.whispersystems.signal-desktop",
            "calendar": "com.apple.iCal com.flexibits.fantastical2.mac notion.cron.id",
            "note": "com.apple.Notes md.obsidian notion.id net.shinyfrog.bear",
            "checklist": "com.apple.reminders com.culturedcode.ThingsMac com.todoist.mac.Todoist com.linear",
            "music": "com.apple.Music com.apple.garageband10",
            "flower": "com.apple.Photos",
            "gear": "com.apple.systempreferences",
            "terminal": "com.apple.Terminal com.mitchellh.ghostty com.googlecode.iterm2 dev.warp.Warp-Stable net.kovidgoyal.kitty",
            "store": "com.apple.AppStore",
            "pin": "com.apple.Maps com.apple.findmy",
            "camera": "com.apple.FaceTime com.apple.PhotoBooth com.apple.Image_Capture",
            "person": "com.apple.AddressBook",
            "tv": "com.apple.TV org.videolan.vlc com.colliderli.iina",
            "podcast": "com.apple.podcasts",
            "book": "com.apple.iBooksX com.apple.Dictionary",
            "calculator": "com.apple.calculator",
            "clock": "com.apple.clock",
            "weather": "com.apple.weather",
            "eye": "com.apple.Preview",
            "document": "com.apple.TextEdit com.apple.iWork.Pages com.microsoft.Word",
            "layers": "com.apple.freeform com.apple.exposelauncher",
            "pulse": "com.apple.ActivityMonitor com.apple.Console",
            "disk": "com.apple.DiskUtility com.apple.backup.launcher com.apple.SystemProfiler",
            "key": "com.apple.Passwords com.apple.keychainaccess com.1password.1password com.bitwarden.desktop",
            "phone": "com.apple.mobilephone com.apple.ScreenContinuity",
            "grid": "com.apple.apps.launcher com.apple.launchpad.launcher",
            "home": "com.apple.Home",
            "chart": "com.apple.stocks com.apple.iWork.Numbers com.microsoft.Excel",
            "waveform": "com.apple.VoiceMemos",
            "brush": "com.figma.Desktop com.apple.FontBook com.bohemiancoding.sketch3 com.adobe.Photoshop com.apple.iWork.Keynote com.microsoft.Powerpoint",
            "shortcuts": "com.apple.shortcuts com.apple.Automator com.apple.ScriptEditor2",
            "code": "com.microsoft.VSCode com.todesktop.230313mzl4w4u92 dev.zed.Zed com.sublimetext.4 com.jetbrains.intellij com.google.antigravity",
            "hammer": "com.apple.dt.Xcode",
            "spark": "com.anthropic.claudefordesktop com.openai.chat com.openai.codex com.apple.siri.launcher",
            "people": "com.microsoft.teams2 com.apple.ScreenSharing",
            "video": "us.zoom.xos com.apple.QuickTimePlayerX com.apple.iMovieApp com.obsproject.obs-studio",
            "streaming": "com.spotify.client",
            "game": "com.apple.games com.apple.Chess com.valvesoftware.steam",
            "network": "io.tailscale.ipn.macsys io.tailscale.ipn.macos",
            "box": "dev.kdrag0n.MacVirt com.docker.docker",
            "sticky": "com.apple.Stickies com.apple.journal",
            "mic": "com.apple.VoiceOverUtility com.apple.audio.AudioMIDISetup",
        ]
        var apps: [String: String] = [:]
        for (mark, ids) in groups {
            for id in ids.split(separator: " ") { apps[String(id)] = mark }
        }
        return apps
    }()

    private static let cache = NSCache<NSString, NSImage>()

    /// The icon of an app (`key` is its identifier) or of a folder. Also works off the main
    /// thread. Always returns a copy: whoever receives it changes the `size`.
    static func image(_ pack: BuiltInPack, url: URL, key: String) -> NSImage {
        let isApp = url.pathExtension == "app"
        return cached("\(pack.rawValue)#\(url.path)") {
            guard isApp else { return render(pack, mark: marks["folder"]) }
            // Tinted is always the app's logo; the drawn mark is for folders and Trash.
            if pack != .tinted, let mark = apps[key].flatMap({ marks[$0] }) { return render(pack, mark: mark) }
            return render(pack, mark: nil, app: url)
        }
    }

    static func trash(_ pack: BuiltInPack, full: Bool) -> NSImage {
        cached("\(pack.rawValue)#\(full ? "trash-full" : "trash")") {
            render(pack, mark: marks[full ? "trash-full" : "trash"])
        }
    }

    private static func cached(_ key: String, _ make: () -> NSImage) -> NSImage {
        if let image = cache.object(forKey: key as NSString) { return image.copy() as? NSImage ?? image }
        let image = make()
        cache.setObject(image, forKey: key as NSString)
        return image.copy() as? NSImage ?? image
    }

    // MARK: Drawing

    private static let side = CGFloat(IconRenderer.side)

    private static func render(_ pack: BuiltInPack, mark: Mark?, app: URL? = nil) -> NSImage {
        // With the link resolved: the Safari in /Applications is a link, and its icon would come with the arrow.
        let system = app.map { NSWorkspace.shared.icon(forFile: $0.resolvingSymlinksInPath().path) }
        let color = mark.map { IconRenderer.color($0.color) } ?? system.map(dominant) ?? .gray
        if pack == .pixel { return pixelated(mark: mark, system: system, color: color) }
        // No mark: the app icon, smaller, on the plate (gray in Mono, tinted in Tinted); in Line, the initial.
        var inset: NSImage?
        if let system, pack == .tinted {
            inset = tinted(system, color: color)
        } else if let system, pack != .line {
            var recipe = IconRecipe()
            recipe.scale = 0.66
            recipe.tint = pack == .mono ? .gray : .original
            inset = IconRenderer.image(art: system, recipe: recipe)
        }
        let initial = app.map { String(FileManager.default.displayName(atPath: $0.path).prefix(1)).uppercased() }
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            // Same plate as the macOS grid, as in the editor: 824 of 1024.
            let tile = rect.insetBy(dx: rect.width * 100 / 1024, dy: rect.height * 100 / 1024)
            let ink = plate(pack, tile: tile, color: color)
            if let mark {
                var area = tile.insetBy(dx: tile.width * 0.2, dy: tile.height * 0.2)
                // The snow takes the top of the plate and the sea, the foot.
                if pack == .christmas { area.origin.y -= tile.height * 0.06 }
                if pack == .costa { area.origin.y += tile.height * 0.05 }
                if pack == .neon {
                    // Glow in stroke layers, which shrink along with the icon (a shadow doesn't shrink).
                    draw(mark.path, in: area, color: ink.withAlphaComponent(0.14), width: 5)
                    draw(mark.path, in: area, color: ink.withAlphaComponent(0.3), width: 3.2)
                    draw(mark.path, in: area, color: ink, width: 1.8)
                    draw(mark.path, in: area, color: NSColor.white.withAlphaComponent(0.75), width: 0.6)
                } else {
                    draw(mark.path, in: area, color: ink, width: pack == .line ? 1.35 : 1.9)
                }
            } else if let inset {
                inset.draw(in: rect)
            } else if let initial {
                let font = NSFont.systemFont(ofSize: tile.height * 0.56, weight: .semibold)
                let rounded = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: font.pointSize) }
                // Stroke without fill: the width is a % of the body.
                let text = NSAttributedString(string: initial, attributes: [
                    .font: rounded ?? font, .strokeColor: ink, .strokeWidth: 3.5,
                ])
                let size = text.size()
                text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
            }
            // The snow falls over the logo too.
            if pack == .christmas { snow(on: tile) }
            return true
        }
    }

    /// The app logo in shades of a single color: its lights and darks stay, the hue becomes the plate's.
    private static func tinted(_ icon: NSImage, color: NSColor) -> NSImage? {
        let size = IconRenderer.side
        guard let layer = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let full = NSRect(x: 0, y: 0, width: side, height: side)
        let area = full.insetBy(dx: side * 0.16, dy: side * 0.16)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: layer, flipped: false)
        NSGraphicsContext.current?.imageInterpolation = .high
        icon.draw(in: area, from: .zero, operation: .sourceOver, fraction: 1)
        layer.setBlendMode(.color)
        layer.setFillColor(color.cgColor)
        layer.fill(full)
        // The fill leaked into the transparent area: clips back to the logo outline.
        icon.draw(in: area, from: .zero, operation: .destinationIn, fraction: 1)
        // `destinationIn` only touches where it draws; what is left around is erased separately.
        layer.setBlendMode(.clear)
        let outside = CGMutablePath()
        outside.addRect(full)
        outside.addRect(area)
        layer.addPath(outside)
        layer.fillPath(using: .evenOdd)
        NSGraphicsContext.restoreGraphicsState()
        return layer.makeImage().map { NSImage(cgImage: $0, size: full.size) }
    }

    /// Grid side of the Pixel pack.
    private static let grid = 48

    /// Draws on a 48×48 grid, without antialiasing, and scales up without interpolating.
    private static func pixelated(mark: Mark?, system: NSImage?, color: NSColor) -> NSImage {
        let empty = NSImage(size: NSSize(width: side, height: side))
        guard let context = CGContext(data: nil, width: grid, height: grid, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return empty }
        context.setShouldAntialias(false)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        /// Rectangle with stepped corners.
        func block(_ rect: NSRect, _ fill: NSColor) {
            fill.setFill()
            for (dx, dy) in [(4.0, 0.0), (2, 1), (1, 2), (0, 4)] { rect.insetBy(dx: dx, dy: dy).fill() }
        }
        let outline = NSColor(srgbRed: 0.09, green: 0.08, blue: 0.19, alpha: 1)
        let base = color.blended(withFraction: 0.15, of: outline) ?? color
        block(NSRect(x: 3, y: 3, width: 42, height: 42), outline)
        block(NSRect(x: 5, y: 5, width: 38, height: 38), base)
        (base.blended(withFraction: 0.35, of: .white) ?? base).setFill()
        NSRect(x: 9, y: 39, width: 30, height: 2).fill()
        (base.blended(withFraction: 0.35, of: .black) ?? base).setFill()
        NSRect(x: 9, y: 7, width: 30, height: 3).fill()
        if let mark {
            draw(mark.path, in: NSRect(x: 9, y: 9, width: 30, height: 30), color: .white, width: 1.6)
        } else if let system {
            NSGraphicsContext.current?.imageInterpolation = .high
            system.draw(in: NSRect(x: 7, y: 7, width: 34, height: 34))
        }
        guard let small = context.makeImage() else { return empty }
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let target = NSGraphicsContext.current?.cgContext else { return false }
            target.interpolationQuality = .none
            target.draw(small, in: rect)
            return true
        }
    }

    /// Draws the style's plate and returns the color of the mark on it.
    private static func plate(_ pack: BuiltInPack, tile: NSRect, color: NSColor) -> NSColor {
        let radius = tile.width * 0.225
        let path = NSBezierPath(roundedRect: tile, xRadius: radius, yRadius: radius)
        func mix(_ other: NSColor, _ fraction: CGFloat) -> NSColor { color.blended(withFraction: fraction, of: other) ?? color }
        /// The border goes inside the plate.
        func border(_ color: NSColor, _ width: CGFloat) {
            let line = NSBezierPath(roundedRect: tile.insetBy(dx: width / 2, dy: width / 2),
                                    xRadius: radius - width / 2, yRadius: radius - width / 2)
            line.lineWidth = width
            color.setStroke()
            line.stroke()
        }
        switch pack {
        case .brand:
            NSGradient(starting: mix(.black, 0.1), ending: mix(.white, 0.22))?.draw(in: path, angle: 90)
            return .white
        case .glass:
            NSGradient(starting: color.withAlphaComponent(0.72), ending: mix(.white, 0.35).withAlphaComponent(0.5))?
                .draw(in: path, angle: 90)
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            // Reflection: the upper half lighter.
            NSGradient(starting: NSColor.white.withAlphaComponent(0.04), ending: NSColor.white.withAlphaComponent(0.34))?
                .draw(in: NSRect(x: tile.minX, y: tile.midY, width: tile.width, height: tile.height / 2), angle: 90)
            NSGraphicsContext.restoreGraphicsState()
            border(NSColor.white.withAlphaComponent(0.65), 7)
            return .white
        case .line:
            // A dark color vanishes on a dark background: lightens until it shows.
            let rgb = color.usingColorSpace(.sRGB) ?? color
            let ink = max(rgb.redComponent, rgb.greenComponent, rgb.blueComponent) < 0.7 ? mix(.white, 0.5) : color
            NSColor(white: 0.1, alpha: 0.78).setFill()
            path.fill()
            border(ink, 13)
            return ink
        case .mono:
            NSGradient(starting: NSColor(white: 0.11, alpha: 1), ending: NSColor(white: 0.25, alpha: 1))?.draw(in: path, angle: 90)
            return .white
        case .pastel:
            NSGradient(starting: mix(.white, 0.58), ending: mix(.white, 0.76))?.draw(in: path, angle: 90)
            return mix(.black, 0.3)
        case .cafe:
            // Leather: the app color pulled toward brown, with dotted stitching.
            let brown = IconRenderer.color("#4E362A")
            NSGradient(starting: mix(brown, 0.72), ending: mix(brown, 0.52))?.draw(in: path, angle: 90)
            let cream = IconRenderer.color("#F6E7C8")
            let inset = tile.width * 0.075
            let stitch = NSBezierPath(roundedRect: tile.insetBy(dx: inset, dy: inset),
                                      xRadius: radius - inset, yRadius: radius - inset)
            stitch.lineWidth = tile.width * 0.018
            stitch.setLineDash([tile.width * 0.05, tile.width * 0.035], count: 2, phase: 0)
            cream.withAlphaComponent(0.55).setStroke()
            stitch.stroke()
            return cream
        case .costa:
            // The app's sky darkening toward the top, with sand and foam at the foot.
            NSGradient(starting: mix(.white, 0.12), ending: mix(IconRenderer.color("#10204A"), 0.6))?.draw(in: path, angle: 90)
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            func wave(_ height: CGFloat, _ fill: NSColor) {
                let y = tile.minY + tile.height * height
                let amplitude = tile.height * 0.07
                let wave = NSBezierPath()
                wave.move(to: NSPoint(x: tile.minX, y: tile.minY))
                wave.line(to: NSPoint(x: tile.minX, y: y))
                wave.curve(to: NSPoint(x: tile.maxX, y: y),
                           controlPoint1: NSPoint(x: tile.minX + tile.width * 0.35, y: y + amplitude * 1.6),
                           controlPoint2: NSPoint(x: tile.minX + tile.width * 0.65, y: y - amplitude * 1.6))
                wave.line(to: NSPoint(x: tile.maxX, y: tile.minY))
                wave.close()
                fill.setFill()
                wave.fill()
            }
            wave(0.21, NSColor.white.withAlphaComponent(0.8))
            wave(0.165, IconRenderer.color("#F3D9A4"))
            NSGraphicsContext.restoreGraphicsState()
            return .white
        case .christmas:
            // Wine, pine or night, according to the app's hue. The snow comes after the mark.
            let rgb = color.usingColorSpace(.sRGB) ?? color
            let hue = rgb.hueComponent
            let tone = rgb.saturationComponent < 0.2 || (hue > 0.2 && hue < 0.48) ? "#1F5A41"
                : hue <= 0.2 || hue > 0.85 ? "#A32B37" : "#27406E"
            let base = IconRenderer.color(tone)
            NSGradient(starting: base.blended(withFraction: 0.35, of: .black) ?? base,
                       ending: base.blended(withFraction: 0.12, of: .white) ?? base)?.draw(in: path, angle: 90)
            border(IconRenderer.color("#E5C365").withAlphaComponent(0.8), tile.width * 0.015)
            return IconRenderer.color("#FFF7E6")
        case .neon:
            NSGradient(starting: IconRenderer.color("#070714"), ending: IconRenderer.color("#171A3A"))?.draw(in: path, angle: 90)
            // Neon sign: the app's hue at maximum; what is gray turns cyan.
            let rgb = color.usingColorSpace(.sRGB) ?? color
            let ink = rgb.saturationComponent < 0.2 ? IconRenderer.color("#3BE8FF")
                : NSColor(colorSpace: .sRGB, hue: rgb.hueComponent, saturation: 0.72, brightness: 1, alpha: 1)
            border(ink.withAlphaComponent(0.25), tile.width * 0.05)
            border(ink, tile.width * 0.014)
            return ink
        case .tinted:
            NSGradient(starting: mix(.black, 0.72), ending: mix(.black, 0.45))?.draw(in: path, angle: 90)
            border(NSColor.white.withAlphaComponent(0.18), tile.width * 0.01)
            return mix(.white, 0.8)
        case .pixel:
            // Drawn in `pixelated`.
            return .white
        }
    }

    /// Snow piled on the top edge, with three drips.
    private static func snow(on tile: NSRect) {
        let radius = tile.width * 0.225
        func at(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: tile.minX + x * tile.width, y: tile.maxY - y * tile.height) }
        let cap = NSBezierPath()
        cap.move(to: at(0, 0.23))
        cap.appendArc(withCenter: NSPoint(x: tile.minX + radius, y: tile.maxY - radius), radius: radius,
                      startAngle: 180, endAngle: 90, clockwise: true)
        cap.appendArc(withCenter: NSPoint(x: tile.maxX - radius, y: tile.maxY - radius), radius: radius,
                      startAngle: 90, endAngle: 0, clockwise: true)
        cap.line(to: at(1, 0.23))
        cap.curve(to: at(0.78, 0.15), controlPoint1: at(0.93, 0.26), controlPoint2: at(0.88, 0.11))
        cap.curve(to: at(0.56, 0.17), controlPoint1: at(0.7, 0.19), controlPoint2: at(0.66, 0.28))
        cap.curve(to: at(0.34, 0.14), controlPoint1: at(0.48, 0.09), controlPoint2: at(0.42, 0.13))
        cap.curve(to: at(0, 0.23), controlPoint1: at(0.22, 0.16), controlPoint2: at(0.12, 0.32))
        cap.close()
        NSColor(white: 0.97, alpha: 1).setFill()
        cap.fill()
    }

    private static func draw(_ source: String, in area: NSRect, color: NSColor, width: CGFloat) {
        let unit = area.width / 24
        let parts = source.split(separator: " ")
        var index = 0
        var command: Character = "M"
        func number() -> CGFloat {
            guard index < parts.count else { return 0 }
            defer { index += 1 }
            return CGFloat(Double(parts[index]) ?? 0)
        }
        func point() -> NSPoint {
            let x = number()
            let y = number()
            return NSPoint(x: area.minX + x * unit, y: area.maxY - y * unit)
        }
        func circle(_ center: NSPoint, _ radius: CGFloat) -> NSRect {
            NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        }

        let lines = NSBezierPath()
        let dots = NSBezierPath()
        while index < parts.count {
            command = parts[index].first ?? "Z"
            index += 1
            switch command {
            case "M": lines.move(to: point())
            case "L": lines.line(to: point())
            case "Q":
                let start = lines.currentPoint, control = point(), end = point()
                lines.curve(to: end,
                            controlPoint1: NSPoint(x: start.x + (control.x - start.x) * 2 / 3, y: start.y + (control.y - start.y) * 2 / 3),
                            controlPoint2: NSPoint(x: end.x + (control.x - end.x) * 2 / 3, y: end.y + (control.y - end.y) * 2 / 3))
            case "C":
                let first = point(), second = point(), end = point()
                lines.curve(to: end, controlPoint1: first, controlPoint2: second)
            case "Z": lines.close()
            case "O":
                let center = point(), radius = number() * unit
                lines.appendOval(in: circle(center, radius))
            case "D":
                let center = point(), radius = number() * unit
                dots.appendOval(in: circle(center, radius))
            case "R":
                let corner = point()
                let w = number() * unit, h = number() * unit, r = number() * unit
                lines.appendRoundedRect(NSRect(x: corner.x, y: corner.y - h, width: w, height: h), xRadius: r, yRadius: r)
            default: break
            }
        }
        lines.lineWidth = width * unit
        lines.lineCapStyle = .round
        lines.lineJoinStyle = .round
        color.setStroke()
        color.setFill()
        lines.stroke()
        dots.fill()
    }

    /// The color that appears most in the icon, weighting the saturated ones; a colorless icon stays gray.
    private static func dominant(_ icon: NSImage) -> NSColor {
        let size = 24
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let gray = NSColor(srgbRed: 0.45, green: 0.46, blue: 0.5, alpha: 1)
        return pixels.withUnsafeMutableBytes { buffer -> NSColor in
            guard let context = CGContext(data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8,
                                          bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return gray }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            icon.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
            NSGraphicsContext.restoreGraphicsState()
            var red = 0.0, green = 0.0, blue = 0.0, total = 0.0
            for offset in stride(from: 0, to: buffer.count, by: 4) where buffer[offset + 3] > 200 {
                let r = Double(buffer[offset]) / 255, g = Double(buffer[offset + 1]) / 255, b = Double(buffer[offset + 2]) / 255
                let weight = pow(max(r, g, b) - min(r, g, b), 2)
                red += r * weight
                green += g * weight
                blue += b * weight
                total += weight
            }
            guard total > 0.5 else { return gray }
            return NSColor(srgbRed: red / total, green: green / total, blue: blue / total, alpha: 1)
        }
    }
}
