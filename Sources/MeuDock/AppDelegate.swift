import AppKit
import ApplicationServices
import Combine
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static weak var shared: AppDelegate?

    private let settings = DockSettings.shared
    private var controllers: [DockPanelController] = []
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var timer: Timer?
    private var cancellables: Set<AnyCancellable> = []
    private var signalSources: [DispatchSourceSignal] = []
    private var lastLayoutKey = ""
    private var lastSizeKey = ""
    private var lastDisplays: [String: DisplayPrefs] = [:]
    private var lastNativeDockWanted: Bool?
    private var appliedTheme: DockTheme?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        installEditMenu()
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != getpid() }
        // Exits without going through applicationWillTerminate: that would give back the Apple Dock and ⌘Tab
        // and run the quit cleanups on top of the MeuDock that is already open.
        if !others.isEmpty { exit(0) }

        installSignalHandlers()
        PowerSaver.watch()
        NativeDock.watch()
        updateNativeDock()
        _ = DockStore.shared
        _ = BadgeStore.shared
        WorkspaceStore.shared.registerHotKeys()
        WindowMinimizer.shared.refresh()
        // If the last session crashed with the macOS ⌘Tab turned off, give it back before deciding again.
        if SystemSwitcher.isDisabled { SystemSwitcher.restore() }
        WindowSwitcher.shared.refresh()
        ClipboardStore.shared.start()
        TerminalSession.shared.start()
        AppVolumeMixer.shared.startIfNeeded()
        AppVolumeShortcuts.shared.registerHotKeys()
        DockNotifier.shared.setup()
        // Claude Code sessions: the hook server always listens (alerts even without the widget in the dock).
        MainActor.assumeIsolated {
            AgentStore.shared.start()
            LiveActivityCenter.shared.start()
            LevelActivityCenter.shared.start()
            CustomWidgetCenter.shared.start()
        }
        // Timer and focus alert even without the widget in the dock; water only reminds with it in the dock.
        TimersStore.shared.start()
        if DockWidgetStore.shared.shown.contains(.water) { WaterStore.shared.start() }
        if DockWidgetStore.shared.contains(.nextMeeting) { MainActor.assumeIsolated { MeetingStore.shared.start() } }
        NSLog("MeuDock: accessibility=\(WindowRegistry.isTrusted) screenRecording=\(WindowCapture.hasPermission)")
        applyTheme()
        DisplayWatcher.shared.refresh()
        DockStore.shared.rebuild()
        rebuildPanels()
        DesktopSnow.shared.start()
        setupStatusItem()
        MainActor.assumeIsolated { watchUpdates() }
        if !OnboardingWindow.isCompleted { OnboardingWindow.shared.show() }

        settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.settingsChanged() } }
            .store(in: &cancellables)
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            DisplayWatcher.shared.refresh()
            DockStore.shared.rebuild()
            self?.updateNativeDock()
            self?.rebuildPanels()
        }

        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.controllers.forEach { $0.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        if ProcessInfo.processInfo.environment["MEUDOCK_DEBUG"] != nil {
            // Testing without touching the mouse: "MeuDock.debugWidget" with "gallery", or a widget id
            // (adds it to the dock if missing and opens its panel), or "close".
            DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("MeuDock.debugWidget"), object: nil, queue: .main
            ) { [weak self] note in
                guard let self, let name = note.object as? String else { return }
                // "gallery", "gallery-search:<text>", "gallery-category:<id>" and "gallery-custom".
                if name.hasPrefix("gallery") {
                    let state = GalleryState.shared
                    state.query = name.hasPrefix("gallery-search:") ? String(name.dropFirst(15)) : ""
                    state.category = name.hasPrefix("gallery-category:") ? GalleryCategory(rawValue: String(name.dropFirst(17))) : nil
                    state.showsCustom = name == "gallery-custom"
                    self.showSettings(.widgets); return
                }
                if name == "close" { WidgetPanelController.shared.close(); return }
                // Widget editor (F10.8): "editor:<template>" opens a new one and "editor-edit:<id>" an existing one.
                if name.hasPrefix("editor:") || name.hasPrefix("editor-edit:") {
                    let value = String(name.drop { $0 != ":" }.dropFirst())
                    let draft = name.hasPrefix("editor:") ? WidgetTemplate(rawValue: value).map(WidgetDraft.init)
                        : CustomWidgetLibrary.widget(value).flatMap(WidgetDraft.load)
                    if let draft { MainActor.assumeIsolated { WidgetEditorRequest.shared.open(draft) } }
                    return
                }
                if name == "clipboard-shortcut" { self.openClipboard(); return }
                if name == "terminal-shortcut" { self.openWidgetFromShortcut(.terminal); return }
                if name.hasPrefix("level-") {
                    MainActor.assumeIsolated { LevelActivityCenter.shared.debugShow(String(name.dropFirst(6))) }; return
                }
                // "settings", "settings:<panel>" and "settings-search:<text>".
                if name == "settings" { self.showSettings(); return }
                if name.hasPrefix("settings:") { self.showSettings(SettingsPanel(rawValue: String(name.dropFirst(9)))); return }
                if name.hasPrefix("settings-search:") {
                    self.showSettings(); SettingsNavigation.shared.query = String(name.dropFirst(16)); return
                }
                // Screens (F10.5.2): "screens-mode:<mode>", "screens-identify", "screen-new:<n>" (pretends the screen
                // has just arrived) and "screen:<n>:<key>=<value>", with n from left to right starting at 1 and
                // key "shows", "edge", "workspace" (number; 0 is the active one), "activities", "menu" (id) or "panel".
                if name.hasPrefix("screens-mode:") {
                    if let mode = DockDisplayMode(rawValue: String(name.dropFirst(13))) { self.settings.displayMode = mode }
                    return
                }
                // "minimize:<pid>": minimizes the first window of that process, with the chosen effect.
                if name.hasPrefix("minimize:") {
                    if let pid = pid_t(name.dropFirst(9)),
                       let window: [AXUIElement] = WindowRegistry.value(AXUIElementCreateApplication(pid), kAXWindowsAttribute),
                       let first = window.first {
                        WindowMinimizer.shared.minimize(element: first, pid: pid)
                    }
                    return
                }
                if name == "screens-identify" { DisplayWatcher.shared.identify(); return }
                if name.hasPrefix("screen-new:") || name.hasPrefix("screen:") {
                    let parts = name.split(separator: ":", maxSplits: 2).map(String.init)
                    let screens = NSScreen.arranged
                    guard parts.count > 1, let number = Int(parts[1]), screens.indices.contains(number - 1) else { return }
                    let screen = screens[number - 1]
                    if parts[0] == "screen-new" { DisplayWatcher.shared.arrived(screen); return }
                    let pair = (parts.count > 2 ? parts[2] : "").split(separator: "=", maxSplits: 1).map(String.init)
                    let value = pair.count > 1 ? pair[1] : ""
                    let controller = self.controllers.first { $0.screen == screen }
                    switch pair.first ?? "" {
                    case "shows": self.settings.setShowsDock(value == "1", on: screen)
                    case "edge": self.settings.update(screen) { $0.edge = value.isEmpty ? nil : value }
                    case "activities": self.settings.update(screen) { $0.liveActivities = value == "1" }
                    case "workspace":
                        let spaces = WorkspaceStore.shared.list
                        let id = Int(value).flatMap { spaces.indices.contains($0 - 1) ? spaces[$0 - 1].id : nil }
                        self.settings.update(screen) { $0.workspace = id }
                    case "menu":
                        let fixed = self.settings.fixedWorkspaceID(for: screen)
                        RunLoop.main.perform {
                            NSApp.activate(ignoringOtherApps: true)
                            let menu = DockStore.shared.menu(for: value, in: fixed)
                            menu?.popUp(positioning: nil, at: NSPoint(x: screen.frame.midX, y: screen.frame.midY), in: nil)
                        }
                    case "panel":
                        if let widget = DockWidget(rawValue: value) { controller?.togglePanel(.widget(widget)) }
                    default: break
                    }
                    return
                }
                // "onboarding" and "onboarding:<n>" (tour step, starting at 1).
                if name == "onboarding" { OnboardingWindow.shared.show(); return }
                if name.hasPrefix("onboarding:") {
                    OnboardingWindow.shared.show(page: Int(name.dropFirst(11)).flatMap { TourPage(rawValue: $0 - 1) })
                    return
                }
                if name == "onboarding-close" { OnboardingWindow.shared.close(); return }
                // "workspace:<n>" switches (starting at 1); "-new", "-empty", "-delete:<n>", "-others", "-finder",
                // "-next", "-separate", "-add" (the "+"), "-template:<n>" and "-indicator:<style>/<#color>".
                if name == "workspace-menu" {
                    // Off the main queue: the menu blocks the block and, inside it, SIGTERM would wait.
                    RunLoop.main.perform {
                        NSApp.activate(ignoringOtherApps: true)
                        WorkspaceStore.shared.menuItem().submenu?.popUp(positioning: nil, at: NSPoint(x: 700, y: 400), in: nil)
                    }
                    return
                }
                if name.hasPrefix("workspace") {
                    let spaces = WorkspaceStore.shared
                    let number = name.split(separator: ":").dropFirst().first.flatMap { Int($0) } ?? 0
                    if name == "workspace-new" { spaces.add(empty: false) }
                    else if name == "workspace-empty" { spaces.add(empty: true) }
                    else if name == "workspace-others" { spaces.update(spaces.activeID) { $0.showsOtherApps.toggle() } }
                    else if name == "workspace-next" { spaces.activateNext() }
                    else if name == "workspace-separate" { spaces.update(spaces.activeID) { $0.separatesOpenApps = $0.separatesOpenApps == true ? nil : true } }
                    else if name == "workspace-add" { spaces.setAddButton(!spaces.hasAddButton) }
                    else if name.hasPrefix("workspace-indicator:") {
                        // "workspace-indicator:line/#FF5C5C"; empty goes back to the one from the settings.
                        let parts = name.dropFirst("workspace-indicator:".count).split(separator: "/").map(String.init)
                        spaces.update(spaces.activeID) {
                            $0.indicator = parts.first.map { WorkspaceIndicator(style: $0, color: parts.count > 1 ? parts[1] : "") }
                        }
                    }
                    else if name == "workspace-finder" { spaces.update(spaces.activeID) { $0.hidesFinder = $0.hidesFinder == true ? nil : true } }
                    else if name.hasPrefix("workspace-template:") {
                        let templates = WorkspaceTemplate.allCases
                        if templates.indices.contains(number - 1) { spaces.add(template: templates[number - 1]) }
                    }
                    else if name.hasPrefix("workspace-delete:") {
                        if spaces.list.indices.contains(number - 1) { spaces.remove(spaces.list[number - 1].id) }
                    } else { spaces.activate(index: number - 1) }
                    return
                }
                // "group-new:/A.app,/B.app", "link-add:Name=address", "item-add:/path" (Trash side),
                // "item-apps:/path", "group-open:<n>", "group-ungroup:<n>", "item-remove:<id>",
                // "item-menu:<id>" and "link-dialog".
                if name.hasPrefix("group-new:") {
                    DockStore.shared.addGroup(name.dropFirst(10).split(separator: ",").map { URL(fileURLWithPath: String($0)) })
                    return
                }
                if name.hasPrefix("link-add:") {
                    let parts = name.dropFirst(9).split(separator: "=", maxSplits: 1).map(String.init)
                    if parts.count == 2, let address = DockItems.address(from: parts[1]) {
                        DockStore.shared.add(DockLink(name: parts[0], address: address))
                    }
                    return
                }
                if name == "link-dialog" { RunLoop.main.perform { DockItemDialogs.link() }; return }
                if name.hasPrefix("item-add:") { DockStore.shared.addFolder(URL(fileURLWithPath: String(name.dropFirst(9)))); return }
                if name.hasPrefix("item-apps:") { DockStore.shared.pin(URL(fileURLWithPath: String(name.dropFirst(10)))); return }
                if name.hasPrefix("group-open:") || name.hasPrefix("group-ungroup:") {
                    let groups = DockStore.shared.entries.compactMap { entry -> URL? in
                        if case .group(let token, _, _) = entry.kind { return token } else { return nil }
                    }
                    guard let number = Int(name.split(separator: ":").dropFirst().first ?? ""), groups.indices.contains(number - 1) else { return }
                    if name.hasPrefix("group-open:") { self.controllers.first?.togglePanel(.group(groups[number - 1])) }
                    else { DockStore.shared.ungroup(groups[number - 1]) }
                    return
                }
                if name.hasPrefix("item-remove:") {
                    if let url = DockStore.shared.entry(String(name.dropFirst(12)))?.itemURL { DockStore.shared.remove(url) }
                    return
                }
                if name.hasPrefix("item-menu:") {
                    let id = String(name.dropFirst(10))
                    // App and Trash open the merged panel; everything else, the system menu.
                    if id == "trash" || id.hasPrefix("app:") {
                        self.controllers.first?.openMenuPanel(id)
                        return
                    }
                    RunLoop.main.perform {
                        NSApp.activate(ignoringOtherApps: true)
                        DockStore.shared.menu(for: id)?.popUp(positioning: nil, at: NSPoint(x: 700, y: 500), in: nil)
                    }
                    return
                }
                // "folder:/folder" puts the folder in the dock and opens the grid; "folder-menu:", "folder-grid:" and
                // "folder-remove:" change how it opens and remove the folder.
                if name.hasPrefix("folder"), let colon = name.firstIndex(of: ":") {
                    let url = URL(fileURLWithPath: String(name[name.index(after: colon)...]), isDirectory: true)
                    switch name[..<colon] {
                    case "folder-menu": DockStore.shared.setOpensAsMenu(url, true)
                    case "folder-grid": DockStore.shared.setOpensAsMenu(url, false)
                    case "folder-remove": DockStore.shared.removeFolder(url)
                    default:
                        DockStore.shared.addFolder(url)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            self.controllers.first?.togglePanel(.folder(url))
                        }
                    }
                    return
                }
                // Chrome profiles: "profile-menu" (browser menu), "profile-pin:<folder>", "profile-click:<folder>",
                // "profile-private:<folder>", "profile-unpin:<folder>" and "profile-pinmenu:<folder>".
                if name.hasPrefix("profile-"), let chrome = ChromiumBrowser.named("com.google.Chrome"),
                   let appURL = chrome.appURL {
                    let parts = name.dropFirst(8).split(separator: ":", maxSplits: 1).map(String.init)
                    let pin = BrowserPin(browser: chrome, directory: parts.count > 1 ? parts[1] : "Default")
                    let store = DockStore.shared
                    switch parts[0] {
                    case "pin": store.pin(pin.url, after: appURL)
                    case "unpin": store.unpin(pin.url)
                    case "click": store.click(DockStore.appID(pin.url), modifiers: [])
                    case "private": BrowserProfiles.open(pin, extra: [chrome.privateFlag])
                    case "menu", "pinmenu":
                        let id = DockStore.appID(parts[0] == "menu" ? appURL : pin.url)
                        self.controllers.first?.openMenuPanel(id)
                    default: break
                    }
                    return
                }
                // "icons-import:/folder", "icons-pack:Name" (empty = none) and "icons-edit:/App.app".
                if name.hasPrefix("icons-import:") {
                    do { try IconStore.shared.importPack(from: URL(fileURLWithPath: String(name.dropFirst(13)))) }
                    catch { NSLog("MeuDock: importing the pack failed: \(error.localizedDescription)") }
                    return
                }
                if name.hasPrefix("icons-pack:") { IconStore.shared.use(String(name.dropFirst(11))); return }
                if name.hasPrefix("icons-edit:") { IconEditorWindow.shared.show(URL(fileURLWithPath: String(name.dropFirst(11)))); return }
                // "icons-new", "icons-style", "icons-rename:Name", "icons-duplicate", "icons-export:/folder",
                // "icons-add:/image", "icons-undo" and "icons-peek" (turns on and off).
                if name.hasPrefix("icons-") {
                    let store = IconStore.shared
                    let value = name.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
                    do {
                        switch name.split(separator: ":")[0] {
                        case "icons-new": try store.createPack()
                        case "icons-style": IconEditorWindow.shared.showStyle()
                        case "icons-rename": try store.renamePack(to: value)
                        case "icons-duplicate": try store.duplicatePack()
                        case "icons-export": try store.exportPack(to: URL(fileURLWithPath: value))
                        case "icons-add": try store.addImages([URL(fileURLWithPath: value)])
                        case "icons-undo": store.undo()
                        case "icons-peek": store.peek(!store.isPeeking)
                        default: break
                        }
                    } catch { NSLog("MeuDock: \(name) failed: \(error.localizedDescription)") }
                    return
                }
                // "appvol:<identifier>=<0 to 400>", "appmute:<identifier>" and "appvol-stats".
                if name.hasPrefix("appvol:") {
                    let parts = name.dropFirst(7).split(separator: "=")
                    if parts.count == 2, let value = Float(parts[1]) { AppVolumeMixer.shared.setVolume(value / 100, for: String(parts[0])) }
                    return
                }
                // "appeq-open:<identifier>" (empty goes back) and "appeq:<identifier>=<preset|off|ten gains>".
                if name.hasPrefix("appeq-open:") {
                    let id = String(name.dropFirst(11))
                    AppVolumeMixer.shared.editing = id.isEmpty ? nil : id
                    return
                }
                if name.hasPrefix("appeq:") {
                    let parts = name.dropFirst(6).split(separator: "=").map(String.init)
                    guard parts.count == 2 else { return }
                    var equalizer = AppVolumeMixer.shared.equalizer(for: parts[0])
                    if parts[1] == "off" { equalizer.enabled = false }
                    else if let preset = EQPreset.all.first(where: { $0.id == parts[1] }) { equalizer.apply(preset) }
                    else { for (band, gain) in parts[1].split(separator: ",").enumerated() { equalizer.setBand(band, Float(gain) ?? 0) } }
                    AppVolumeMixer.shared.setEqualizer(equalizer, for: parts[0])
                    return
                }
                // "appout:<identifier>=<UID>" (empty: system output) and "appout-hide:<UID>" (empty
                // undoes it), which pretends the device was disconnected.
                if name.hasPrefix("appout:") {
                    let parts = name.dropFirst(7).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                    guard parts.count == 2 else { return }
                    let device = AppVolumeMixer.shared.outputs.first { $0.uid == parts[1] }
                    let output = parts[1].isEmpty ? nil : AppOutput(uid: parts[1], name: device?.name ?? parts[1])
                    AppVolumeMixer.shared.setOutput(output, for: parts[0])
                    return
                }
                if name.hasPrefix("appout-hide:") {
                    let uid = String(name.dropFirst(12))
                    AppVolumeMixer.shared.debugHiddenOutput = uid.isEmpty ? nil : uid
                    return
                }
                if name.hasPrefix("appmute:") { AppVolumeMixer.shared.toggleMute(String(name.dropFirst(8))); return }
                if name == "appvol-stats" { AppVolumeMixer.shared.logPeaks(); return }
                // "appkey:<up|down|mute>" does what the shortcut would do; "appmeter" logs the bars.
                if name.hasPrefix("appkey:") {
                    if let action = AppVolumeShortcuts.Action(rawValue: String(name.dropFirst(7))) {
                        AppVolumeShortcuts.shared.perform(action)
                    }
                    return
                }
                if name == "appmeter" { NSLog("MeuDock: meter \(AppLevels.shared.levels)"); return }
                if name == "window-guard" { self.settings.keepWindowsClear.toggle(); return }
                if name == "scenes" { self.settings.themeScenes.toggle(); return }
                if name.hasPrefix("pet-") {
                    // "pet-cat" picks the pet; "pet-click" and "pet-sleep" (an act) play with it.
                    let value = String(name.dropFirst(4))
                    if let kind = PetKind(rawValue: value) { self.settings.pet = kind }
                    else { NotificationCenter.default.post(name: PetStage.debugCommand, object: value) }
                    return
                }
                if name.hasPrefix("snow-") { SceneActivity.shared.debugSnow(Double(name.dropFirst(5)) ?? 0); return }
                if name == "bar-click" { SceneActivity.shared.barClicked(); return }
                if name.hasPrefix("theme-") {
                    if let theme = DockTheme(rawValue: String(name.dropFirst(6))) { self.settings.theme = theme }
                    return
                }
                if name.hasPrefix("glass-") {
                    if let style = GlassStyle(rawValue: String(name.dropFirst(6))) { self.settings.glassStyle = style }
                    return
                }
                if name.hasPrefix("focus-") {
                    TimersStore.shared.debugEndFocus(in: TimeInterval(name.dropFirst(6)) ?? 3); return
                }
                if name == "water-due" { WaterStore.shared.announce(); return }
                if name == "memo-toggle" { VoiceMemoStore.shared.toggleRecording(); return }
                if name == "memo-pause" { VoiceMemoStore.shared.pauseOrResume(); return }
                if name == "github-run-done" { MainActor.assumeIsolated { GitHubStore.shared.debugFinish() }; return }
                if name == "github-token-gh" { MainActor.assumeIsolated { GitHubStore.shared.importFromGitHubCLI() }; return }
                if name == "meeting-soon" { MainActor.assumeIsolated { MeetingStore.shared.debugAnnounce() }; return }
                if name == "call-start" { MainActor.assumeIsolated { MeetingStore.shared.debugStartCall() }; return }
                if name == "call-end" { MainActor.assumeIsolated { MeetingStore.shared.debugEndCall() }; return }
                if name == "mail-refresh" { MainActor.assumeIsolated { MailUnreadStore.shared.refresh() }; return }
                // "ai-history" toggles the tab; "ai-history:tokens" or ":cost" switches the chart.
                if name.hasPrefix("ai-history") {
                    MainActor.assumeIsolated {
                        let history = AIHistoryStore.shared
                        if let metric = AIHistoryStore.Metric(rawValue: String(name.dropFirst("ai-history:".count))) {
                            history.metric = metric
                        } else {
                            history.showingHistory.toggle()
                        }
                    }
                    return
                }
                // "agents-tab:<overview|sessions|usage|limits>" switches the tab of the advanced panel.
                if name.hasPrefix("agents-tab:") {
                    if let tab = AgentsTab(rawValue: String(name.dropFirst(11))) { AgentsNavigation.shared.tab = tab }
                    return
                }
                // Only reaches the fake server: with MEUDOCK_DEBUG the real `codex` is not called.
                if name.hasPrefix("codex-reset:") {
                    MainActor.assumeIsolated {
                        switch name.dropFirst(12) {
                        case "ask": CodexResetStore.shared.ask()
                        case "confirm": CodexResetStore.shared.consume()
                        case "cancel": CodexResetStore.shared.cancel()
                        default: CodexResetStore.shared.refresh()
                        }
                    }
                    return
                }
                if name == "agents-private" { MainActor.assumeIsolated { AgentStore.shared.privateMode.toggle() }; return }
                if name == "ai-alert" { MainActor.assumeIsolated { AIUsageStore.shared.debugAlert() }; return }
                if name == "agents-sample" { MainActor.assumeIsolated { AgentStore.shared.debugSample() }; return }
                if name.hasPrefix("agents-reply-") {
                    MainActor.assumeIsolated { AgentStore.shared.debugReply(String(name.dropFirst("agents-reply-".count))) }; return
                }
                if name == "agents-connect" { MainActor.assumeIsolated { AgentStore.shared.connect() }; return }
                for agent in HookAgent.allCases {
                    if name == "agents-connect-\(agent.rawValue)" { MainActor.assumeIsolated { AgentStore.shared.connect(agent) }; return }
                    if name == "agents-disconnect-\(agent.rawValue)" { MainActor.assumeIsolated { AgentStore.shared.disconnect(agent) }; return }
                }
                if name == "agents-disconnect" { MainActor.assumeIsolated { AgentStore.shared.disconnect() }; return }
                if name == "ai-refresh" { MainActor.assumeIsolated { AIUsageStore.shared.retry(); AIUsageStore.shared.refreshTokens() }; return }
                if name == "github-token-remove" { MainActor.assumeIsolated { GitHubStore.shared.removeToken() }; return }
                // "toggle:keyboardLock" triggers a toggle like its button does.
                if name.hasPrefix("toggle:") {
                    if let toggle = DockQuickToggle(rawValue: String(name.dropFirst(7))) { QuickToggleStore.shared.perform(toggle) }
                    return
                }
                if name.hasPrefix("timer-") {
                    // "timer-5": a 5 s timer already counting.
                    TimersStore.shared.startTimer(seconds: TimeInterval(name.dropFirst(6)) ?? 5); return
                }
                // "copy:<id>" adds one more copy; the id may have a face and a number ("clock.otherCity#2").
                if name.hasPrefix("copy:") {
                    if let widget = DockWidget(rawValue: String(name.dropFirst(5))) { DockWidgetStore.shared.addCopy(widget) }
                    return
                }
                guard let widget = DockWidget(rawValue: name) else { return }
                DockWidgetStore.shared.add(widget)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    self.controllers.first?.togglePanel(.widget(widget))
                }
            }
        }
    }

    /// Opening MeuDock while it is open shows Settings: it is the way in without the menu bar icon.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSettings()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        ClipboardStore.shared.clearOnQuitIfNeeded()
        MusicStore.shared.shutdown()
        VoiceMemoStore.shared.shutdown()
        TerminalSession.shared.shutdown()
        MainActor.assumeIsolated { AgentStore.shared.shutdown() }
        CustomCommand.killAll()
        SystemSwitcher.restore()
        NativeDock.restore()
    }

    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                ClipboardStore.shared.clearOnQuitIfNeeded()
                MusicStore.shared.shutdown()
                VoiceMemoStore.shared.shutdown()
                MainActor.assumeIsolated { TerminalSession.shared.shutdown() }
                MainActor.assumeIsolated { AgentStore.shared.shutdown() }
                CustomCommand.killAll()
                SystemSwitcher.restore()
                NativeDock.restore()
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: Panels per screen

    private var layoutKey: String {
        let screens = settings.dockScreens.map { "\($0.uuid):\(settings.edge(for: $0).rawValue)" }
        return "\(settings.theme.rawValue)|\(screens.joined(separator: ","))"
    }

    /// Sizes only resize the panels: recreating them would cut off the separator drag.
    private var sizeKey: String { "\(settings.iconSize)|\(settings.magnify)|\(settings.magnifiedSize)" }

    private func updateNativeDock() {
        NativeDock.update(wanted: settings.hideNativeDock, previous: lastNativeDockWanted,
                          edge: settings.mainDisplayEdge)
        lastNativeDockWanted = settings.hideNativeDock
    }

    private func settingsChanged() {
        updateNativeDock()
        if settings.displays != lastDisplays {
            lastDisplays = settings.displays
            DockStore.shared.rebuild()
        }
        if !DockPanelController.isResizing { WindowGuard.shared.refresh() }
        if statusItem?.isVisible != settings.showMenuBarIcon { statusItem?.isVisible = settings.showMenuBarIcon }
        RunningWindowStore.shared.refresh()
        if sizeKey != lastSizeKey {
            lastSizeKey = sizeKey
            // The open panel is anchored to the bar at its previous size.
            WidgetPanelController.shared.close()
            controllers.forEach { $0.updateFrame() }
        }
        let key = layoutKey
        guard key != lastLayoutKey else { return }
        lastLayoutKey = key
        applyTheme()
        DockStore.shared.rebuild()
        // The open panel may belong to a dock that is going away.
        WidgetPanelController.shared.close()
        rebuildPanels()
    }

    /// The theme's light or dark, for all the app's windows (panels, menus, terminal, pages).
    private func applyTheme() {
        NSApp.appearance = settings.theme.appearance
        // The open panel was built in the previous theme.
        if appliedTheme != settings.theme {
            WidgetPanelController.shared.close()
            DockToast.shared.themeChanged()
        }
        appliedTheme = settings.theme
    }

    private func rebuildPanels() {
        lastLayoutKey = layoutKey
        lastSizeKey = sizeKey
        lastDisplays = settings.displays
        controllers.forEach { $0.close() }
        controllers = settings.dockScreens.map { DockPanelController(screen: $0) }
        WindowGuard.shared.refresh()
    }

    /// The gap opens in the dock under the pointer and closes in the others. Returns the position among the
    /// apps, or nil outside a dock; `nil` as the point closes everything.
    func incomingDrag(at mouse: NSPoint?) -> Int? {
        controllers.reduce(nil) { found, controller in controller.incomingDrag(at: mouse) ?? found }
    }

    /// Where the dock item of a minimized window is on screen: the thumbnail in the minimized section or,
    /// with "minimize into the app icon", the app icon.
    func minimizeTarget(for item: MinimizedItem) -> NSRect? {
        let id = settings.minimizeToApp ? DockStore.appID(item.appURL) : "window:" + item.key
        let group = DockStore.shared.groupEntryID(containing: item.appURL)
        for controller in controllers {
            if let rect = controller.screenFrame(ofEntry: id) ?? controller.screenFrame(ofEntry: DockStore.appID(item.appURL))
                ?? group.flatMap(controller.screenFrame(ofEntry:)) {
                return rect
            }
        }
        return controllers.first?.edgeTarget()
    }

    /// Icon of an app in the dock (the window switcher's "The dock" style), if it is showing.
    func dockIconFrame(appURL: URL, screen: NSScreen? = nil) -> NSRect? {
        let own = DockStore.appID(appURL)
        let id = DockStore.shared.entry(own) == nil ? DockStore.shared.groupEntryID(containing: appURL) ?? own : own
        for controller in controllers where screen == nil || controller.screen == screen {
            if let rect = controller.screenFrame(ofEntry: id) { return rect }
        }
        return nil
    }

    /// The docks; with `underPointer`, only the one on the pointer's screen, if any (dock on all screens).
    private func ordered(underPointer: Bool) -> [DockPanelController] {
        guard underPointer, let index = controllers.firstIndex(where: { NSMouseInRect(NSEvent.mouseLocation, $0.screen.frame, false) }) else { return controllers }
        return [controllers[index]]
    }

    /// The showing dock bar and its screen.
    func dockBar(underPointer: Bool = false) -> (frame: NSRect, screen: NSScreen)? {
        for controller in ordered(underPointer: underPointer) {
            if let rect = controller.barScreenFrame() { return (rect, controller.screen) }
        }
        return nil
    }

    /// The dock's screen, even with it hidden.
    func dockScreen(underPointer: Bool = false) -> NSScreen? { ordered(underPointer: underPointer).first?.screen }

    /// A widget's face and the dock bar it is in, if they are showing.
    func widgetAnchor(_ kind: DockWidgetKind) -> (rect: NSRect, bar: NSRect, screen: NSScreen)? {
        for controller in controllers {
            if let widget = controller.widget(of: kind), let rect = controller.screenFrame(ofEntry: widget.entryID), let bar = controller.barScreenFrame() {
                return (rect, bar, controller.screen)
            }
        }
        return nil
    }

    /// Where a Live Activity comes out: its screen and dock bar, if one is showing. In automatic mode,
    /// volume and brightness (`followPointer`) follow the pointer and the rest stays on the main dock.
    func activityAnchor(followPointer: Bool) -> (screen: NSScreen, bar: NSRect?) {
        let allowed = settings.activityScreens
        let docked = controllers.map(\.screen).filter { allowed.contains($0) }
        let pointer = NSScreen.underPointer
        let chosen: NSScreen?
        switch settings.activityScreen {
        case DockSettings.activityAutomatic:
            chosen = followPointer ? docked.first { $0 == pointer } : nil
        case DockSettings.activityPointer:
            chosen = allowed.first { $0 == pointer }
        default:
            chosen = allowed.first { $0.uuid == settings.activityScreen }
        }
        let screen = chosen ?? docked.first ?? allowed.first ?? NSScreen.screens[0]
        return (screen, controllers.first { $0.screen == screen }?.barScreenFrame())
    }

    /// Opens or closes the full history: at its icon, if it is in the dock; otherwise at the dock's middle.
    func openClipboard() {
        let panels = WidgetPanelController.shared
        // Any copy of the icon counts ("#2"), not only the first.
        if panels.isVisible, panels.widget?.style == .clipHistory { panels.close(); return }
        for controller in controllers {
            if let widget = controller.widget(style: .clipHistory), controller.screenFrame(ofEntry: widget.entryID) != nil {
                controller.togglePanel(.widget(widget))
                return
            }
        }
        openAtBar(.widget(DockWidget(.clipHistory)))
    }

    /// The panel of a group just created from the gallery, after the dock has drawn it.
    func openGroup(_ token: URL) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            let id = DockStore.groupID(token)
            if let controller = controllers.first(where: { $0.screenFrame(ofEntry: id) != nil }) {
                controller.togglePanel(.group(token))
            } else {
                openAtBar(.group(token))
            }
        }
    }

    /// With the dock hidden, the panel opens where the bar will appear (the open panel brings it back).
    private func openAtBar(_ content: DockPanelContent) {
        guard let bar = dockBar() ?? controllers.first.flatMap({ c in c.revealedBarFrame().map { ($0, c.screen) } }) else { return }
        WidgetPanelController.shared.open(content, at: bar.frame, bar: bar.frame, edge: settings.edge(for: bar.screen), screen: bar.screen)
    }

    /// Global shortcut: opens the panel at the widget, if it is in the dock, otherwise at the dock's middle;
    /// with the panel already open, closes it.
    func openWidgetFromShortcut(_ kind: DockWidgetKind) {
        let widgets = WidgetPanelController.shared
        if widgets.kind == kind && widgets.isVisible { widgets.close(); return }
        for controller in controllers {
            if let widget = controller.widget(of: kind), controller.screenFrame(ofEntry: widget.entryID) != nil {
                controller.togglePanel(.widget(widget))
                return
            }
        }
        openAtBar(.widget(DockWidget(kind)))
    }

    /// That item's panel (and not the one of the first item of the same widget).
    func openPanel(of widget: DockWidget) {
        // The menu was opened on this screen: with the dock on all of them, the panel can't come out on another.
        let mouse = NSEvent.mouseLocation
        // After the menu closes, so its click doesn't close the panel.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self else { return }
            let showing = self.controllers.filter { $0.screenFrame(ofEntry: widget.entryID) != nil }
            if let controller = showing.first(where: { $0.screen.frame.contains(mouse) }) ?? showing.first {
                controller.togglePanel(.widget(widget))
            } else {
                self.openAtBar(.widget(widget))
            }
        }
    }

    // MARK: Menu bar

    /// A new version shows at the top of the menu bar menu, and only then.
    @MainActor private func watchUpdates() {
        let item = ClosureMenuItem("") { NSWorkspace.shared.open(UpdateCheck.page) }
        item.isHidden = true
        statusItem?.menu?.insertItem(item, at: 0)
        UpdateCheck.shared.$newer.sink { version in
            item.title = version.map { String(localized: "MeuDock \($0) is available") } ?? ""
            item.isHidden = version == nil
        }.store(in: &cancellables)
        UpdateCheck.shared.start()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "dock.rectangle", accessibilityDescription: "MeuDock")
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(String(localized: "Clipboard")) { [weak self] in self?.openClipboard() })
        menu.addItem(ClosureMenuItem(String(localized: "Terminal")) { [weak self] in self?.openWidgetFromShortcut(.terminal) })
        menu.addItem(MemoMenuItem())
        menu.addItem(WorkspaceStatusMenu.shared.item())
        menu.addItem(ClosureMenuItem(String(localized: "Widgets…")) { AppDelegate.shared?.showSettings(.widgets) })
        menu.addItem(ClosureMenuItem(String(localized: "MeuDock Settings…")) { [weak self] in self?.showSettings() })
        menu.addItem(ClosureMenuItem(String(localized: "Permissions…")) { [weak self] in self?.showSettings(.permissions) })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(String(localized: "Quit and return to Apple's Dock")) { NSApp.terminate(nil) })
        item.menu = menu
        item.isVisible = settings.showMenuBarIcon
        statusItem = item
    }

    func showSettings(_ panel: SettingsPanel? = nil) {
        if let panel { SettingsNavigation.shared.panel = panel }
        if settingsWindow == nil {
            SettingsNavigation.shared.query = ""
            GalleryState.shared.query = ""
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 920, height: 700),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = String(localized: "MeuDock Settings")
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: SettingsView(settings: settings))
            window.delegate = self
            // The size comes after the content, which on entering shrinks the window down to its minimum.
            window.setContentSize(NSSize(width: 920, height: 700))
            window.center()
            settingsWindow = window
            // Search doesn't start focused: the arrows move through the panels and ⌘F takes you to it.
            DispatchQueue.main.async { window.makeFirstResponder(nil) }
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Discards Settings on close: the kept window would go on rereading the permissions every 2 s.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        settingsWindow = nil
        DispatchQueue.main.async { window.contentViewController = nil }
    }

    /// An app without a Dock icon has no menu bar of its own; without an Edit menu, ⌘A, ⌘C, ⌘V, ⌘X, ⌘Z
    /// don't reach the panels' text fields. The menu never appears (LSUIElement).
    private func installEditMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: String(localized: "Edit"))
        edit.addItem(withTitle: String(localized: "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: String(localized: "Redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }
}
