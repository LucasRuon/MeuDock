import AppKit
import ServiceManagement

enum DockEdge: String, CaseIterable, Identifiable {
    case bottom, left, right
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bottom: return String(localized: "Bottom")
        case .left: return String(localized: "Left")
        case .right: return String(localized: "Right")
        }
    }
    var isVertical: Bool { self != .bottom }
}

enum DockDisplayMode: String, CaseIterable, Identifiable {
    case all, main, builtin, external, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return String(localized: "On all displays")
        case .main: return String(localized: "Main display only")
        case .builtin: return String(localized: "Mac display only")
        case .external: return String(localized: "External displays only")
        case .custom: return String(localized: "Custom")
        }
    }
}

final class DockSettings: ObservableObject {
    static let shared = DockSettings()
    private let store: UserDefaults
    static let iconSizes: ClosedRange<Double> = 32...96

    /// Now playing, day and next event, time and day: the dock of a new install.
    static let factoryWidgets = ["music", "calendar", "clock.timeAndDay"]
    /// The defaults from before F11.6, for those who already used MeuDock.
    private static let earlierDefaults: [String: Any] = [
        "iconSize": 52.0, "magnifiedSize": 84.0, "previewDelay": 0.5, "reverseOnRight": false,
        "switcherStyle": SwitcherStyle.grid.rawValue, "switcherOpening": SwitcherOpening.appear.rawValue,
    ]

    /// Runs once, before the app writes anything. `register()` doesn't write, so existing MeuDock
    /// users get the old values written for what they never touched; a new install gets the widgets.
    private static func settleFactoryDefaults(_ store: UserDefaults, saved: [String: Any]) {
        guard saved["factoryVersion"] == nil else { return }
        // What only exists after the app has run.
        if ["pinnedApps", "onboardingCompleted", "workspaceShortcutsAssigned"].contains(where: { saved[$0] != nil }) {
            for (key, value) in earlierDefaults where saved[key] == nil { store.set(value, forKey: key) }
        } else if saved["dockWidgets"] == nil {
            store.set(factoryWidgets, forKey: "dockWidgets")
        }
        store.set(1, forKey: "factoryVersion")
    }

    /// The clipboard history and the AI usage providers used to start on. Who already has one of those
    /// widgets in the dock keeps it on; everybody else chooses.
    static func settlePrivacyDefaults(_ store: UserDefaults, saved: [String: Any]) {
        guard saved["privacyVersion"] == nil else { return }
        let widgets = saved["dockWidgets"] as? [String] ?? []
        func has(_ names: String...) -> Bool {
            widgets.contains { widget in names.contains { widget == $0 || widget.hasPrefix($0 + ".") || widget.hasPrefix($0 + "#") } }
        }
        if saved["clipEnabled"] == nil, has("clipboard") { store.set(true, forKey: "clipEnabled") }
        if saved["aiProviders"] == nil, has("aiUsage", "agents") {
            store.set(AIProvider.allCases.map(\.rawValue), forKey: "aiProviders")
        }
        store.set(1, forKey: "privacyVersion")
    }

    /// Clear glass and Frosted were finishes of Glass and became themes (F13): what is stored is
    /// translated and written again. With no stored finish there is nothing to migrate.
    private static func migrateGlass(_ store: UserDefaults, saved: [String: Any]) {
        guard let old = saved["glassStyle"] as? String else { return }
        // A missing or unreadable theme is the factory Glass.
        var theme = DockTheme(rawValue: saved["theme"] as? String ?? "") ?? .glass
        if theme == .glass, old == "clear" { theme = .clearGlass }
        if theme == .glass, old == "frosted" { theme = .frosted }
        store.set(theme.rawValue, forKey: "theme")
        store.set((GlassStyle(rawValue: old) ?? .system).rawValue, forKey: "glassStyle")
    }

    @Published var theme: DockTheme { didSet { store.set(theme.rawValue, forKey: "theme") } }
    @Published var glassStyle: GlassStyle { didSet { store.set(glassStyle.rawValue, forKey: "glassStyle") } }
    @Published var themeScenes: Bool { didSet { store.set(themeScenes, forKey: "themeScenes") } }
    @Published var pet: PetKind { didSet { store.set(pet.rawValue, forKey: "pet") } }
    @Published var snowPace: SnowPace { didSet { store.set(snowPace.rawValue, forKey: "snowPace") } }
    /// The Christmas snow also falls on the desktop (`DesktopSnow`).
    @Published var snowOnDesktop: Bool { didSet { store.set(snowOnDesktop, forKey: "snowOnDesktop") } }
    /// The sun's glint on the varnish of the Coast theme follows the mouse.
    @Published var reflectionFollows: Bool { didSet { store.set(reflectionFollows, forKey: "reflectionFollows") } }
    @Published var edge: DockEdge { didSet { store.set(edge.rawValue, forKey: "edge") } }
    @Published var displayMode: DockDisplayMode { didSet { store.set(displayMode.rawValue, forKey: "displayMode") } }
    /// Per-screen choices, by the screen's identity (`NSScreen.uuid`).
    @Published var displays: [String: DisplayPrefs] { didSet { store.set(try? JSONEncoder().encode(displays), forKey: "displays") } }
    @Published var newDisplay: NewDisplayBehavior { didSet { store.set(newDisplay.rawValue, forKey: "newDisplayBehavior") } }
    /// Where Live Activities appear: "auto", "pointer" or a screen's identity.
    @Published var activityScreen: String { didSet { store.set(activityScreen, forKey: "activityScreen") } }
    @Published var iconSize: Double { didSet { store.set(iconSize, forKey: "iconSize") } }
    @Published var magnify: Bool { didSet { store.set(magnify, forKey: "magnify") } }
    @Published var magnifiedSize: Double { didSet { store.set(magnifiedSize, forKey: "magnifiedSize") } }
    /// With the dock on the right the order is reversed: Trash at the top, Finder at the bottom.
    @Published var reverseOnRight: Bool { didSet { store.set(reverseOnRight, forKey: "reverseOnRight") } }
    @Published var autohide: Bool { didSet { store.set(autohide, forKey: "autohide") } }
    @Published var hideNativeDock: Bool { didSet { store.set(hideNativeDock, forKey: "hideNativeDock") } }
    @Published var showIndicators: Bool { didSet { store.set(showIndicators, forKey: "showIndicators") } }
    @Published var indicatorStyle: IndicatorStyle { didSet { store.set(indicatorStyle.rawValue, forKey: "indicatorStyle") } }
    /// "#RRGGBB"; empty uses the theme color.
    @Published var indicatorColor: String { didSet { store.set(indicatorColor, forKey: "indicatorColor") } }
    /// Clicking the frontmost app's icon hides it.
    @Published var clickToHide: Bool { didSet { store.set(clickToHide, forKey: "clickToHide") } }
    /// Show and hide without sliding.
    @Published var instantHide: Bool { didSet { store.set(instantHide, forKey: "instantHide") } }
    /// Tucks away the dock on the screen that has an app in full screen.
    @Published var hideInFullScreen: Bool { didSet { store.set(hideInFullScreen, forKey: "hideInFullScreen") } }
    @Published var shrinkToFit: Bool { didSet { store.set(shrinkToFit, forKey: "shrinkToFit") } }
    @Published var showTrash: Bool { didSet { store.set(showTrash, forKey: "showTrash") } }
    @Published var saveEnergy: Bool { didSet { store.set(saveEnergy, forKey: "saveEnergy") } }
    @Published var removeSound: Bool { didSet { store.set(removeSound, forKey: "removeSound") } }
    @Published var showMenuBarIcon: Bool { didSet { store.set(showMenuBarIcon, forKey: "showMenuBarIcon") } }
    /// Shortens maximized windows so they don't end up under the dock (`WindowGuard`).
    @Published var keepWindowsClear: Bool { didSet { store.set(keepWindowsClear, forKey: "keepWindowsClear") } }
    @Published var bounceOnLaunch: Bool { didSet { store.set(bounceOnLaunch, forKey: "bounceOnLaunch") } }
    @Published var windowPreviews: Bool { didSet { store.set(windowPreviews, forKey: "windowPreviews") } }
    @Published var previewDelay: Double { didSet { store.set(previewDelay, forKey: "previewDelay") } }
    @Published var showBadges: Bool { didSet { store.set(showBadges, forKey: "showBadges") } }
    /// Minimize into the app icon (no minimized section), like Apple's Dock `minimize-to-application`.
    @Published var minimizeToApp: Bool { didSet { store.set(minimizeToApp, forKey: "minimizeToApp") } }
    @Published var panelOpening: PanelOpening { didSet { store.set(panelOpening.rawValue, forKey: "panelOpening") } }
    @Published var minimizeEffect: MinimizeEffect { didSet { store.set(minimizeEffect.rawValue, forKey: "minimizeEffect") } }
    // Window switcher (F2.3).
    @Published var switcherEnabled: Bool { didSet { store.set(switcherEnabled, forKey: "switcherEnabled") } }
    @Published var switcherShortcut: SwitcherShortcut { didSet { store.set(switcherShortcut.rawValue, forKey: "switcherShortcut") } }
    /// The modifier with the key above Tab opens only the frontmost app's windows.
    @Published var switcherFrontShortcut: Bool { didSet { store.set(switcherFrontShortcut, forKey: "switcherFrontShortcut") } }
    @Published var switcherStyle: SwitcherStyle { didSet { store.set(switcherStyle.rawValue, forKey: "switcherStyle") } }
    @Published var switcherOrder: SwitcherOrder { didSet { store.set(switcherOrder.rawValue, forKey: "switcherOrder") } }
    @Published var switcherDisplays: SwitcherDisplays { didSet { store.set(switcherDisplays.rawValue, forKey: "switcherDisplays") } }
    @Published var switcherSpaces: SwitcherSpaces { didSet { store.set(switcherSpaces.rawValue, forKey: "switcherSpaces") } }
    @Published var switcherMinimized: Bool { didSet { store.set(switcherMinimized, forKey: "switcherMinimized") } }
    @Published var switcherHidden: Bool { didSet { store.set(switcherHidden, forKey: "switcherHidden") } }
    @Published var switcherWindowless: Bool { didSet { store.set(switcherWindowless, forKey: "switcherWindowless") } }
    @Published var switcherThumbnails: Bool { didSet { store.set(switcherThumbnails, forKey: "switcherThumbnails") } }
    @Published var switcherListPreview: Bool { didSet { store.set(switcherListPreview, forKey: "switcherListPreview") } }
    @Published var switcherOpening: SwitcherOpening { didSet { store.set(switcherOpening.rawValue, forKey: "switcherOpening") } }
    @Published var switcherSelection: SwitcherSelectionLook { didSet { store.set(switcherSelection.rawValue, forKey: "switcherSelection") } }
    @Published var switcherChoosing: SwitcherChoosing { didSet { store.set(switcherChoosing.rawValue, forKey: "switcherChoosing") } }

    @Published var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("MeuDock: open at login failed: \(error)")
            }
        }
    }

    private convenience init() {
        // First time: follows what the user already used in Apple's Dock.
        self.init(store: .standard, domain: Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName,
                  nativeMinimizeToApp: (CFPreferencesCopyAppValue("minimize-to-application" as CFString, "com.apple.dock" as CFString) as? NSNumber)?.boolValue ?? false)
    }

    /// Tests pass their own suite.
    init(store: UserDefaults, domain: String, nativeMinimizeToApp: Bool) {
        self.store = store
        // Only what is stored: command line arguments and registered defaults don't count.
        let saved = store.persistentDomain(forName: domain) ?? [:]
        Self.settleFactoryDefaults(store, saved: saved)
        Self.settlePrivacyDefaults(store, saved: saved)
        Self.migrateGlass(store, saved: saved)
        store.register(defaults: [
            "theme": DockTheme.glass.rawValue,
            "glassStyle": GlassStyle.system.rawValue,
            "themeScenes": true,
            "pet": PetKind.none.rawValue,
            "snowPace": SnowPace.normal.rawValue,
            "snowOnDesktop": false,
            "reflectionFollows": true,
            "edge": DockEdge.bottom.rawValue,
            "displayMode": DockDisplayMode.main.rawValue,
            "iconSize": 64.0,
            "magnify": true,
            // 12% above the factory size.
            "magnifiedSize": 72.0,
            "reverseOnRight": true,
            "autohide": false,
            "hideNativeDock": true,
            "showIndicators": true,
            "indicatorStyle": IndicatorStyle.theme.rawValue,
            "indicatorColor": "",
            "clickToHide": false,
            "instantHide": false,
            "hideInFullScreen": true,
            "shrinkToFit": true,
            "showTrash": true,
            "saveEnergy": true,
            "removeSound": true,
            "showMenuBarIcon": true,
            "keepWindowsClear": true,
            "bounceOnLaunch": true,
            "windowPreviews": true,
            "previewDelay": 0.35,
            "showBadges": true,
            "panelOpening": PanelOpening.standard.rawValue,
            "minimizeEffect": MinimizeEffect.system.rawValue,
            "switcherEnabled": false,
            "switcherShortcut": SwitcherShortcut.optionTab.rawValue,
            "switcherFrontShortcut": true,
            "switcherStyle": SwitcherStyle.dock.rawValue,
            "switcherOrder": SwitcherOrder.recent.rawValue,
            "switcherDisplays": SwitcherDisplays.all.rawValue,
            "switcherSpaces": SwitcherSpaces.all.rawValue,
            "switcherMinimized": true,
            "switcherHidden": true,
            "switcherWindowless": false,
            "switcherThumbnails": true,
            "switcherListPreview": true,
            "switcherOpening": SwitcherOpening.rise.rawValue,
            "switcherSelection": SwitcherSelectionLook.ring.rawValue,
            "switcherChoosing": SwitcherChoosing.fly.rawValue,
            "minimizeToApp": nativeMinimizeToApp,
        ])
        theme = DockTheme(rawValue: store.string(forKey: "theme") ?? "") ?? .glass
        glassStyle = GlassStyle(rawValue: store.string(forKey: "glassStyle") ?? "") ?? .system
        themeScenes = store.bool(forKey: "themeScenes")
        pet = PetKind(rawValue: store.string(forKey: "pet") ?? "") ?? .none
        snowPace = SnowPace(rawValue: store.string(forKey: "snowPace") ?? "") ?? .normal
        snowOnDesktop = store.bool(forKey: "snowOnDesktop")
        reflectionFollows = store.bool(forKey: "reflectionFollows")
        edge = DockEdge(rawValue: store.string(forKey: "edge") ?? "") ?? .bottom
        displayMode = DockDisplayMode(rawValue: store.string(forKey: "displayMode") ?? "") ?? .main
        displays = store.data(forKey: "displays").flatMap { try? JSONDecoder().decode([String: DisplayPrefs].self, from: $0) } ?? [:]
        newDisplay = NewDisplayBehavior(rawValue: store.string(forKey: "newDisplayBehavior") ?? "") ?? .ask
        activityScreen = store.string(forKey: "activityScreen") ?? Self.activityAutomatic
        iconSize = store.double(forKey: "iconSize")
        magnify = store.bool(forKey: "magnify")
        magnifiedSize = store.double(forKey: "magnifiedSize")
        reverseOnRight = store.bool(forKey: "reverseOnRight")
        autohide = store.bool(forKey: "autohide")
        hideNativeDock = store.bool(forKey: "hideNativeDock")
        showIndicators = store.bool(forKey: "showIndicators")
        indicatorStyle = IndicatorStyle(rawValue: store.string(forKey: "indicatorStyle") ?? "") ?? .theme
        indicatorColor = store.string(forKey: "indicatorColor") ?? ""
        clickToHide = store.bool(forKey: "clickToHide")
        instantHide = store.bool(forKey: "instantHide")
        hideInFullScreen = store.bool(forKey: "hideInFullScreen")
        shrinkToFit = store.bool(forKey: "shrinkToFit")
        showTrash = store.bool(forKey: "showTrash")
        saveEnergy = store.bool(forKey: "saveEnergy")
        removeSound = store.bool(forKey: "removeSound")
        showMenuBarIcon = store.bool(forKey: "showMenuBarIcon")
        bounceOnLaunch = store.bool(forKey: "bounceOnLaunch")
        keepWindowsClear = store.bool(forKey: "keepWindowsClear")
        windowPreviews = store.bool(forKey: "windowPreviews")
        previewDelay = store.double(forKey: "previewDelay")
        showBadges = store.bool(forKey: "showBadges")
        minimizeToApp = store.bool(forKey: "minimizeToApp")
        panelOpening = PanelOpening(rawValue: store.string(forKey: "panelOpening") ?? "") ?? .standard
        minimizeEffect = MinimizeEffect(rawValue: store.string(forKey: "minimizeEffect") ?? "") ?? .system
        switcherEnabled = store.bool(forKey: "switcherEnabled")
        switcherShortcut = SwitcherShortcut(rawValue: store.string(forKey: "switcherShortcut") ?? "") ?? .optionTab
        switcherFrontShortcut = store.bool(forKey: "switcherFrontShortcut")
        switcherStyle = SwitcherStyle(rawValue: store.string(forKey: "switcherStyle") ?? "") ?? .dock
        switcherOrder = SwitcherOrder(rawValue: store.string(forKey: "switcherOrder") ?? "") ?? .recent
        switcherDisplays = SwitcherDisplays(rawValue: store.string(forKey: "switcherDisplays") ?? "") ?? .all
        switcherSpaces = SwitcherSpaces(rawValue: store.string(forKey: "switcherSpaces") ?? "") ?? .all
        switcherMinimized = store.bool(forKey: "switcherMinimized")
        switcherHidden = store.bool(forKey: "switcherHidden")
        switcherWindowless = store.bool(forKey: "switcherWindowless")
        switcherThumbnails = store.bool(forKey: "switcherThumbnails")
        switcherListPreview = store.bool(forKey: "switcherListPreview")
        switcherOpening = SwitcherOpening(rawValue: store.string(forKey: "switcherOpening") ?? "") ?? .rise
        switcherSelection = SwitcherSelectionLook(rawValue: store.string(forKey: "switcherSelection") ?? "") ?? .ring
        switcherChoosing = SwitcherChoosing(rawValue: store.string(forKey: "switcherChoosing") ?? "") ?? .fly
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// Largest size an icon can reach with magnification.
    var maxIconSize: Double { magnify ? max(magnifiedSize, iconSize) : iconSize }
}
