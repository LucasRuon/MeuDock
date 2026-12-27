import SwiftUI

// The Settings panels (F10.5.1): what appears in the sidebar and what search finds.

enum SettingsGroup: CaseIterable {
    case top, appearance, features, widgetOptions, bottom

    var title: String? {
        switch self {
        case .top, .bottom: return nil
        case .appearance: return String(localized: "Appearance")
        case .features: return String(localized: "Features")
        case .widgetOptions: return String(localized: "Widget options")
        }
    }

    var panels: [SettingsPanel] { SettingsPanel.allCases.filter { $0.group == self } }
}

/// In sidebar order.
enum SettingsPanel: String, CaseIterable, Identifiable {
    case general, permissions
    case themes, dock, screens, animations, switcher, icons, pets
    case workspaces, widgets, activities
    case music, calendar, clock, weather, github, agents, clipboard, search, water, memo, mail, system, terminal
    case about

    var id: String { rawValue }

    var group: SettingsGroup {
        switch self {
        case .general, .permissions: return .top
        case .themes, .dock, .screens, .animations, .switcher, .icons, .pets: return .appearance
        case .workspaces, .widgets, .activities: return .features
        case .music, .calendar, .clock, .weather, .github, .agents, .clipboard, .search, .water, .memo, .mail, .system, .terminal:
            return .widgetOptions
        case .about: return .bottom
        }
    }

    var title: String {
        switch self {
        case .general: return String(localized: "General")
        case .permissions: return String(localized: "Permissions")
        case .themes: return String(localized: "Themes")
        case .dock: return "Dock"
        case .screens: return String(localized: "Displays")
        case .animations: return String(localized: "Animations")
        case .switcher: return String(localized: "Window switcher")
        case .icons: return String(localized: "Icons")
        case .pets: return String(localized: "Pets")
        case .workspaces: return String(localized: "Dock sets")
        case .widgets: return "Widgets"
        case .activities: return "Live Activities"
        case .music: return String(localized: "Music")
        case .calendar: return String(localized: "Calendar")
        case .clock: return String(localized: "Clock")
        case .weather: return String(localized: "Weather")
        case .github: return "GitHub"
        case .agents: return String(localized: "Agents")
        case .clipboard: return String(localized: "Clipboard")
        case .search: return String(localized: "Search and files")
        case .water: return String(localized: "Water and alerts")
        case .memo: return String(localized: "Voice memo")
        case .mail: return String(localized: "Email")
        case .system: return String(localized: "System")
        case .terminal: return "Terminal"
        case .about: return String(localized: "About")
        }
    }

    var summary: String {
        switch self {
        case .general: return String(localized: "How MeuDock starts and how it gets along with the Apple Dock.")
        case .permissions: return String(localized: "Each permission unlocks one thing; everything else works without it.")
        case .themes: return String(localized: "How the dock looks. Changes show up right away.")
        case .dock: return String(localized: "Where the dock sits, how big it is and how it behaves.")
        case .screens: return String(localized: "Which displays show the dock, and what each one shows.")
        case .animations: return String(localized: "How panels come out of the dock, how windows go into it and what shows on hover.")
        case .switcher: return String(localized: "Hold the shortcut to see your windows and switch to any of them.")
        case .icons: return String(localized: "Icon packs and each app’s icon.")
        case .pets: return String(localized: "A pet that lives on top of the dock, in any theme.")
        case .workspaces: return String(localized: "A dock with the apps and widgets for each kind of work.")
        case .widgets: return String(localized: "Click a widget to add it to the dock or remove it. On the dock, drag to reorder or off the dock to remove.")
        case .activities: return String(localized: "Agents, volume and brightness show briefly at the edge of the dock.")
        case .music: return String(localized: "The music and sound widgets.")
        case .calendar: return String(localized: "Events, reminders and meetings in the dock.")
        case .clock: return String(localized: "The clock, timers and focus blocks.")
        case .weather: return String(localized: "The weather forecast in the dock.")
        case .github: return String(localized: "Contributions and Actions runs in the dock.")
        case .agents: return String(localized: "What your coding agents are doing, and how much they have used.")
        case .clipboard: return String(localized: "The history of what you copied.")
        case .search: return String(localized: "Web search, file search and recent files.")
        case .water: return String(localized: "The water goal, the reminder and the dock alerts.")
        case .memo: return String(localized: "Microphone recordings straight from the dock.")
        case .mail: return String(localized: "Unread email from Mail.")
        case .system: return String(localized: "How your Mac is doing, without opening Activity Monitor.")
        case .terminal: return String(localized: "A shell in a panel above the dock.")
        case .about: return String(localized: "Version and licenses.")
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .permissions: return "checkmark.shield.fill"
        case .themes: return "paintpalette.fill"
        case .dock: return "dock.rectangle"
        case .screens: return "display"
        case .animations: return "arrow.down.right.and.arrow.up.left"
        case .switcher: return "square.on.square"
        case .icons: return "paintbrush.fill"
        case .pets: return "pawprint.fill"
        case .workspaces: return "square.stack.3d.up.fill"
        case .widgets: return "square.grid.2x2.fill"
        case .activities: return "waveform.path.ecg"
        case .music: return "music.note"
        case .calendar: return "calendar"
        case .clock: return "clock.fill"
        case .weather: return "cloud.sun.fill"
        case .github: return "square.grid.3x3.fill"
        case .agents: return "sparkles"
        case .clipboard: return "doc.on.clipboard.fill"
        case .search: return "magnifyingglass"
        case .water: return "drop.fill"
        case .memo: return "mic.fill"
        case .mail: return "envelope.fill"
        case .system: return "cpu"
        case .terminal: return "apple.terminal.fill"
        case .about: return "info.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .general, .terminal: return .gray
        case .permissions, .github, .system, .about: return .green
        case .themes, .screens: return .indigo
        case .dock, .weather, .clipboard: return .teal
        case .animations, .music, .calendar, .memo: return .red
        case .switcher, .agents: return .purple
        case .icons, .clock: return .orange
        case .pets: return .brown
        case .workspaces, .widgets, .search, .water, .mail: return .blue
        case .activities: return .pink
        }
    }

    /// The widgets listed in the panel, under "In the Dock".
    var widgetKinds: [DockWidgetKind] {
        switch self {
        case .music: return [.music, .sound]
        case .calendar: return [.calendar, .reminders, .nextMeeting]
        case .clock: return [.clock, .timers]
        case .weather: return [.weather]
        case .github: return [.githubContributions, .githubActions]
        case .agents: return [.agents, .aiUsage]
        case .clipboard: return [.clipboard]
        case .search: return [.webSearch, .fileSearch, .recentFiles]
        case .water: return [.water]
        case .memo: return [.voiceMemo]
        case .mail: return [.mailUnread]
        case .system: return [.pulseRings, .pulseCPU, .pulseMemory, .pulseNetwork, .pulseBattery, .pulseStorage]
        case .terminal: return [.terminal]
        default: return []
        }
    }

    var showsPreview: Bool { [.themes, .dock, .icons].contains(self) }

    /// The names of the panel's settings, for search.
    var terms: [String] {
        let own: [String]
        switch self {
        case .general:
            own = [String(localized: "Reopen now")]
                + [String(localized: "Interface language"), String(localized: "Open at login"),
                   String(localized: "Hide Apple's Dock"), String(localized: "Menu bar icon"),
                   String(localized: "Hide when an app is full screen"), String(localized: "Sound when removing a widget"),
                   String(localized: "Welcome tour")]
        case .permissions:
            own = AppPermission.allCases.map(\.title)
        case .themes:
            own = [String(localized: "Theme")]
                + DockTheme.allCases.map(\.title) + [String(localized: "Glass"), String(localized: "Animated scene on the dock"),
                                                     String(localized: "Snow build-up"), String(localized: "Snow over the desktop"),
                                                     String(localized: "Reflection tracks the pointer")]
        case .dock:
            own = IndicatorStyle.allCases.map(\.title)
                + [String(localized: "Magnified size"), String(localized: "Behavior"), String(localized: "Show indicators for open apps")]
                + [String(localized: "Position on screen"), String(localized: "Icon size"), String(localized: "Magnification"),
                   String(localized: "Shrink icons to fit the screen"), String(localized: "Bounce icon when opening an app"),
                   String(localized: "Automatically hide and show the dock"), String(localized: "Show and hide without sliding"),
                   String(localized: "Clicking the frontmost app hides it"), String(localized: "Maximized windows above the dock"),
                   String(localized: "Show the Trash"), String(localized: "Show app badges"),
                   String(localized: "Save energy on battery"), String(localized: "Running App Indicator")]
        case .screens:
            own = [String(localized: "Show the Dock On"), String(localized: "New displays")]
                + DockDisplayMode.allCases.map(\.title)
                + [String(localized: "Identify displays"), String(localized: "Show the dock on this display"), String(localized: "Active set"),
                   String(localized: "Position"), String(localized: "Show Live Activities on"),
                   String(localized: "When a new display is connected")]
        case .animations:
            own = [String(localized: "Panel opening")] + PanelOpening.allCases.map(\.title)
                + MinimizeEffect.allCases.map(\.title)
                + [String(localized: "Minimize effect"), String(localized: "Minimize windows into the app icon"),
                   String(localized: "Window previews on hover"), String(localized: "Delay before preview")]
        case .switcher:
            own = [String(localized: "Preview beside the list")]
                + [String(localized: "Use the window switcher"), String(localized: "Shortcut"), String(localized: "Shortcut for the front app only"), String(localized: "Style"),
                   String(localized: "Opening"), String(localized: "Selection"), String(localized: "On choose"), String(localized: "Order"),
                   String(localized: "Windows from"), "Spaces", String(localized: "Include minimized windows"),
                   String(localized: "Include hidden apps (⌘H)"), String(localized: "Include open apps without windows"),
                   String(localized: "Window thumbnails")]
        case .icons:
            own = BuiltInPack.allCases.map(\.title)
                + [String(localized: "Pack in use"), String(localized: "Undo"), String(localized: "Make an editable copy"), String(localized: "Rename…"), String(localized: "Duplicate"), String(localized: "Add images…"), String(localized: "Show in Finder"), String(localized: "Move to Trash (icon pack)", defaultValue: "Move to Trash"), String(localized: "Restore"), String(localized: "Search apps")]
                + [String(localized: "Icon pack"), String(localized: "New pack"), String(localized: "Import folder…"),
                   String(localized: "Export…"), String(localized: "Adjust pack…"), String(localized: "Each app’s icon"),
                   String(localized: "Edit Icon")]
        case .pets:
            own = [String(localized: "Pet")]
                + PetKind.allCases.filter { $0 != .none }.map(\.title)
        case .workspaces:
            own = [String(localized: "New empty"), String(localized: "Delete"), String(localized: "Name"), String(localized: "Icon"), String(localized: "Search apps")]
                + [String(localized: "New from current"), String(localized: "Next set shortcut"),
                   String(localized: "Shortcut for this set"), String(localized: "Show the Finder"),
                   String(localized: "Put open apps after a divider"), String(localized: "Own open-app indicator"),
                   String(localized: "Add folder or file…"), String(localized: "Add link…"), String(localized: "New group"),
                   String(localized: "Add the apps from the Apple Dock"), String(localized: "Ready-made sets")]
                + WorkspaceTemplate.allCases.map(\.name)
        case .widgets:
            own = [String(localized: "New widget…")]
                + DockWidgetKind.allCases.map(\.title) + WidgetStyle.allCases.map(\.title)
                + [String(localized: "Dock space"), String(localized: "New app group"), String(localized: "Folders"),
                   String(localized: "Install examples")]
        case .activities:
            own = [String(localized: "Agent working (with the tool and the turn's time)"), String(localized: "Show the end for"), String(localized: "Place")]
                + [String(localized: "Show Live Activities on the dock edge"), String(localized: "Approval request or question"),
                   String(localized: "Turn that finished"), "Volume", String(localized: "Brightness")]
        case .calendar:
            own = [String(localized: "Meetings and calls"), String(localized: "Show only events with a call link"), String(localized: "Alert on the dock when a call starts")]
                + [String(localized: "Alert before the meeting"), String(localized: "Detect a call in progress (camera and microphone)")]
        case .clock:
            own = [String(localized: "Rounds until long break"), String(localized: "Start the next block automatically")]
                + [String(localized: "Timers and focus"), String(localized: "Long break"), String(localized: "Alert sound")]
                + [String(localized: "Clock panel"), String(localized: "Face"), String(localized: "Dock face"), String(localized: "Time ruler"),
                   String(localized: "Best common time"), String(localized: "Work day starts"), String(localized: "Work day ends"),
                   String(localized: "Timer and stopwatch tabs")]
        case .github:
            own = [String(localized: "Use the GitHub CLI token (gh)")]
                + ["Token", String(localized: "User"), String(localized: "Alert when an Actions run finishes")]
        case .agents:
            own = AIProvider.allCases.map(\.title)
                + [String(localized: "Connect"), String(localized: "Disconnect"), String(localized: "Before the terminal asks, wait"), String(localized: "Alert when a session needs approval or asks something"), String(localized: "Alert when a session finishes (turns of 20 s or more)"), String(localized: "Follow Codex (reads ~/.codex/sessions, changes nothing)"), String(localized: "Show the file copies"), String(localized: "Refresh every"), String(localized: "Show today's tokens (Claude Code and Codex logs)")]
                + ["Claude Code", "Codex", String(localized: "AI usage"), String(localized: "Advanced mode"),
                   String(localized: "Private mode"), String(localized: "Codex reset credit"),
                   String(localized: "Provider for the limit widgets"), String(localized: "Ring limit"),
                   String(localized: "Answer approvals and questions from the dock"), String(localized: "Alert above")]
        case .clipboard:
            own = [String(localized: "Pause capture"), String(localized: "History size"), String(localized: "Add app…"), String(localized: "Card size"), String(localized: "Clear history…")]
                + [String(localized: "Keep a history of copies"), String(localized: "Shortcut to open"),
                   String(localized: "Keep items for"), String(localized: "Ignore passwords"), String(localized: "Ignored apps"),
                   String(localized: "Clear history on quit")]
        case .search:
            own = [String(localized: "Keep recent web searches"), String(localized: "Recent files shown")]
                + [String(localized: "Search the web with"), String(localized: "Search files in"),
                   String(localized: "Recent files folder")]
        case .water:
            own = [String(localized: "Container on the dock"), String(localized: "Every"), String(localized: "Reminder sound"), String(localized: "Alerts")]
                + [String(localized: "Remind me to drink water"), String(localized: "Glass size"),
                   String(localized: "Also send a macOS notification")]
        case .memo:
            own = [String(localized: "Folder"), String(localized: "Quality")]
        case .mail:
            own = [String(localized: "Also read sender and subject"), String(localized: "Refresh every")]
        case .system:
            own = [String(localized: "Rings")]
                + ["Pulse", String(localized: "Refresh every"), String(localized: "Network speed in")]
        case .terminal:
            own = [String(localized: "Shortcut"), String(localized: "Panel size"), String(localized: "Theme"), String(localized: "Open folder in"), String(localized: "Home folder")]
                + ["Shell", String(localized: "Start in"), String(localized: "Text size"),
                   String(localized: "Scrollback lines"), String(localized: "Blinking cursor"), String(localized: "Use ⌥ as Meta")]
        case .music:
            own = [String(localized: "Show lyrics"), String(localized: "Position in the panel"), String(localized: "Lyrics on the dock widget"), String(localized: "Player")]
                + [String(localized: "Lyrics"), String(localized: "Listen to"), String(localized: "Show the app that's playing"),
                   String(localized: "Play button on the widget")]
                + [String(localized: "Per-app volume shortcuts")] + AppVolumeShortcuts.Action.allCases.map(\.title)
        case .weather:
            own = [String(localized: "Units"), String(localized: "Temperature and wind")]
        case .about:
            own = [String(localized: "Version"), "SwiftTerm", "mediaremote-adapter"]
        }
        return own + widgetKinds.map(\.title)
    }

    /// The panel's settings that match the search; nil when not even the panel matches.
    func matches(_ query: String) -> [String]? {
        func found(_ text: String) -> Bool { text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        var seen = Set<String>()
        let hits = terms.filter { found($0) && seen.insert($0).inserted }
        return hits.isEmpty && !found(title) && !found(summary) ? nil : hits
    }
}

/// Which panel is open and what is in the search; whoever opens Settings can choose the panel.
final class SettingsNavigation: ObservableObject {
    static let shared = SettingsNavigation()
    @Published var panel = SettingsPanel.general
    @Published var query = ""
}

/// The accessibility methods read from any node (SwiftUI's are not `NSView` nor fully adopt the
/// AppKit protocol).
@objc private protocol SettingsNode {
    @objc optional func accessibilityLabel() -> String?
    @objc optional func accessibilityTitle() -> String?
    @objc optional func accessibilityValue() -> Any?
    @objc optional func accessibilityFrame() -> NSRect
    @objc optional func accessibilityChildren() -> [Any]?
}

/// Scrolls the panel to what the search found. `Form` does not give rows an identifier: the text is looked
/// up in the window's own accessibility tree, which SwiftUI builds when someone asks.
enum SettingsScroll {
    static func reveal(_ query: String, on panel: SettingsPanel) {
        guard !query.isEmpty, let window = NSApp.windows.first(where: { $0.isVisible && $0.title == String(localized: "MeuDock Settings") }),
              let content = window.contentView else { return }
        // SwiftUI only builds the tree when a screen reader announces itself: the app announces itself.
        let announced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        // With VoiceOver on the value is already true: restore what it was, not false.
        let before = NSApp.accessibilityAttributeValue(announced) as? Bool ?? false
        NSApp.accessibilitySetValue(true, forAttribute: announced)
        defer { NSApp.accessibilitySetValue(before, forAttribute: announced) }
        // The rightmost scroll view is the panel's; the other is the sidebar's.
        let scroll = scrollViews(in: content).max { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        guard let scroll, let document = scroll.documentView else { return }
        let area = window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
        var visited = 0
        var best: NSRect?
        func walk(_ element: AnyObject, depth: Int) {
            visited += 1
            guard visited < 5000, depth < 60 else { return }
            let node = unsafeBitCast(element, to: SettingsNode.self)
            let texts = [node.accessibilityLabel?(), node.accessibilityTitle?(), node.accessibilityValue?() as? String]
            let found = texts.compactMap { $0 ?? nil }.contains { text in
                text != panel.title && text != panel.summary
                    && text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
            if found, let frame = node.accessibilityFrame?(), frame.height > 0, frame.minX >= area.minX - 1,
               frame.maxY > (best?.maxY ?? -.greatestFiniteMagnitude) {
                best = frame
            }
            for child in (node.accessibilityChildren?() ?? nil) ?? [] { walk(child as AnyObject, depth: depth + 1) }
        }
        walk(content, depth: 0)
        guard let best else { return }
        let target = document.convert(window.convertFromScreen(best), from: nil)
        // Near the top of the panel, with what comes before in view.
        let height = scroll.contentView.bounds.height
        let top = document.isFlipped ? target.minY - height * 0.25 : target.maxY + height * 0.25 - height
        let y = min(max(top, 0), max(document.bounds.height - height, 0))
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            scroll.contentView.animator().setBoundsOrigin(NSPoint(x: 0, y: y))
        }
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
    }
}
