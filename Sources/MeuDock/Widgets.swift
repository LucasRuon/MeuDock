import AppKit
import Combine
import SwiftUI

/// Widgets that can live in the dock. Each has a face (the item in the dock) and a panel (on click).
enum DockWidgetKind: RawRepresentable, CaseIterable, Identifiable, Hashable {
    case clock, weather, calendar, reminders, music, sound, toggles, clipboard, webSearch, fileSearch, recentFiles, terminal, timers, water, voiceMemo, contacts
    case pulseRings, pulseCPU, pulseMemory, pulseNetwork, pulseBattery, pulseStorage
    case githubContributions, githubActions
    case mailUnread, nextMeeting
    case aiUsage, agents
    case colorPicker, screenshot, converter, emoji
    case fileShelf, airDrop, links, shortcutRunner
    case quickNote, appSwitcher, keepAwake
    /// User widget (a folder with widget.json), by the manifest id.
    case custom(String)

    static let builtIn: [DockWidgetKind] = [
        .clock, .weather, .calendar, .reminders, .music, .sound, .toggles, .clipboard, .webSearch, .fileSearch, .recentFiles,
        .terminal, .timers, .water, .voiceMemo, .contacts,
        .pulseRings, .pulseCPU, .pulseMemory, .pulseNetwork, .pulseBattery, .pulseStorage,
        .githubContributions, .githubActions, .mailUnread, .nextMeeting, .aiUsage, .agents,
        .colorPicker, .screenshot, .converter, .emoji, .fileShelf, .airDrop, .links, .shortcutRunner,
        .quickNote, .appSwitcher, .keepAwake,
    ]

    static var allCases: [DockWidgetKind] { builtIn + CustomWidgetLibrary.widgets.map { .custom($0.id) } }

    /// Name stored in settings: the case name, or "custom:<id>".
    var rawValue: String {
        if let id = customID { return "custom:" + id }
        return String(describing: self)
    }

    init?(rawValue: String) {
        if rawValue.hasPrefix("custom:") {
            let id = String(rawValue.dropFirst(7))
            guard CustomWidgetManifest.isValidID(id) else { return nil }
            self = .custom(id)
        } else if let kind = Self.builtIn.first(where: { $0.rawValue == rawValue }) {
            self = kind
        } else {
            return nil
        }
    }

    var customID: String? { if case .custom(let id) = self { return id } else { return nil } }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .clock: return String(localized: "Clock")
        case .weather: return String(localized: "Weather")
        case .calendar: return String(localized: "Calendar")
        case .reminders: return String(localized: "Reminders")
        case .music: return String(localized: "Music")
        case .sound: return String(localized: "Sound")
        case .toggles: return String(localized: "Shortcuts")
        case .clipboard: return String(localized: "Clipboard")
        case .webSearch: return String(localized: "Web search")
        case .fileSearch: return String(localized: "Search files")
        case .recentFiles: return String(localized: "Recent files")
        case .terminal: return String(localized: "Terminal")
        case .timers: return String(localized: "Timers")
        case .water: return String(localized: "Water")
        case .voiceMemo: return String(localized: "Voice memo")
        case .contacts: return String(localized: "Contacts")
        case .pulseRings: return String(localized: "System rings")
        case .pulseCPU: return String(localized: "CPU graph")
        case .pulseMemory: return String(localized: "Memory")
        case .pulseNetwork: return String(localized: "Network speed")
        case .pulseBattery: return String(localized: "Battery")
        case .pulseStorage: return String(localized: "Storage")
        case .githubContributions: return String(localized: "GitHub contributions")
        case .githubActions: return "GitHub Actions"
        case .mailUnread: return String(localized: "Unread email")
        case .nextMeeting: return String(localized: "Next meeting")
        case .aiUsage: return String(localized: "AI usage")
        case .agents: return String(localized: "Agents")
        case .colorPicker: return String(localized: "Color picker")
        case .screenshot: return String(localized: "Screenshot")
        case .converter: return String(localized: "Unit converter")
        case .emoji: return "Emoji"
        case .fileShelf: return String(localized: "File Shelf")
        case .airDrop: return "AirDrop"
        case .links: return "Links"
        case .shortcutRunner: return String(localized: "Run a Shortcut")
        case .quickNote: return String(localized: "Quick note")
        case .appSwitcher: return String(localized: "Switch apps")
        case .keepAwake: return String(localized: "Keep awake")
        case .custom(let id): return CustomWidgetLibrary.widget(id)?.manifest?.name ?? id
        }
    }

    var summary: String {
        switch self {
        case .clock: return String(localized: "Analog or digital time, plus the time in other cities.")
        case .weather: return String(localized: "Temperature now, the next hours and the week, from Open-Meteo.")
        case .calendar: return String(localized: "The month, events for today and the coming days, and new events in the Mac's Calendar.")
        case .reminders: return String(localized: "What's left to do in the Reminders app: complete with one click and create reminders.")
        case .music: return String(localized: "What's playing in any app, with artwork, controls and synced lyrics from LRCLIB.")
        case .sound: return String(localized: "Volume, mute and the sound output and input (speakers, headphones, AirPods, microphone).")
        case .toggles: return String(localized: "Wi-Fi, Bluetooth, dark mode, keep awake, microphone mute, brightness, lock screen and sleep.")
        case .clipboard: return String(localized: "What you copied last; opens the short list of copies (the whole history also opens with ⌃⌘V).")
        case .webSearch: return String(localized: "Search Google, DuckDuckGo, Bing, Brave, Perplexity or ChatGPT, or open an address directly.")
        case .fileSearch: return String(localized: "Find files, folders and apps by name with Spotlight; without a search, the ones used recently.")
        case .recentFiles: return String(localized: "What arrived last in Downloads (or another folder), with thumbnails; drag into another app.")
        case .terminal: return String(localized: "A real shell in a panel above the dock (also with ⌃⌘T); keeps running with the panel closed.")
        case .timers: return String(localized: "Timer, stopwatch with laps and focus blocks with breaks; alerts above the dock when time is up.")
        case .water: return String(localized: "Glasses drunk today, the goal and a reminder at each interval, during the hours you choose.")
        case .voiceMemo: return String(localized: "Record a microphone memo with one click; play, rename and delete the memos in the folder.")
        case .contacts: return String(localized: "Your favorite people from Contacts, with message, call, FaceTime and email.")
        case .pulseRings: return String(localized: "Up to three rings with CPU, memory, GPU, disk or battery; the panel shows everything in detail.")
        case .pulseCPU: return String(localized: "CPU usage now and over the last minute, with user, system and each core in the panel.")
        case .pulseMemory: return String(localized: "Memory in use, colored by pressure; in the panel, apps, wired, compressed, cache and swap.")
        case .pulseNetwork: return String(localized: "Download and upload speed now and over the last minute, and the total since launch.")
        case .pulseBattery: return String(localized: "Charge and whether it's charging; in the panel, time left, cycles, health and temperature.")
        case .pulseStorage: return String(localized: "Free space on the startup disk, and reads and writes in the panel.")
        case .githubContributions: return String(localized: "Last year's contribution grid, with streak and best day; just the username is enough.")
        case .githubActions: return String(localized: "The latest Actions runs for the chosen repositories; alerts when one finishes.")
        case .mailUnread: return String(localized: "How many emails are waiting in the Mail inbox, per account, and the latest unread ones.")
        case .nextMeeting: return String(localized: "The next Calendar meeting with a button to join on Meet, Zoom, Teams or Webex; alerts beforehand and shows the call in progress.")
        case .aiUsage: return String(localized: "How much of the Claude, Codex, Cursor, Copilot, Grok, Cline, Z.ai, OpenCode and Antigravity limits is used, when they reset, and today’s tokens.")
        case .agents: return String(localized: "Open Claude Code, Codex, Cursor, Copilot, Gemini and Antigravity sessions, what each one is doing, and approvals and questions (Claude Code's, and Codex approvals, can be answered from the dock).")
        case .colorPicker: return String(localized: "The system loupe to pick any color on screen, with history in HEX, RGB, HSL or SwiftUI.")
        case .screenshot: return String(localized: "Capture a window, an area or the whole screen, straight into your Mac’s screenshots folder.")
        case .converter: return String(localized: "Converts length, mass, temperature, volume, area, speed, data and time.")
        case .emoji: return String(localized: "Your emoji one click from copying, with name search for all the others.")
        case .fileShelf: return String(localized: "Drop files to keep them handy and drag them back out when you need them; nothing is copied or moved.")
        case .airDrop: return String(localized: "Drop files or links to send them with AirDrop; click to open the AirDrop window.")
        case .links: return String(localized: "Your websites one click away; drag a link from your browser onto the widget or add it in the panel.")
        case .shortcutRunner: return String(localized: "A shortcut from the Shortcuts app one click away; each copy can run a different one.")
        case .quickNote: return String(localized: "A note always at hand: click and write; the first line shows on the dock.")
        case .appSwitcher: return String(localized: "The apps used last; click to see every open app and switch.")
        case .keepAwake: return String(localized: "One click keeps the screen lit and the Mac awake; another lets it sleep.")
        case .custom(let id):
            guard let widget = CustomWidgetLibrary.widget(id) else { return String(localized: "This widget's folder is no longer there.") }
            if let error = widget.error { return error }
            return widget.manifest?.command == nil ? String(localized: "Your widget: a page from the folder \u{201C}\(widget.folder.lastPathComponent)\u{201D}.") : String(localized: "Your widget: runs the command from the folder \u{201C}\(widget.folder.lastPathComponent)\u{201D}.")
        }
    }

    var symbol: String {
        switch self {
        case .clock: return "clock"
        case .weather: return "cloud.sun"
        case .calendar: return "calendar"
        case .reminders: return "checklist"
        case .music: return "music.note"
        case .sound: return "speaker.wave.2"
        case .toggles: return "switch.2"
        case .clipboard: return "doc.on.clipboard"
        case .webSearch: return "globe"
        case .fileSearch: return "doc.text.magnifyingglass"
        case .recentFiles: return "arrow.down.circle"
        case .terminal: return "apple.terminal"
        case .timers: return "timer"
        case .water: return "drop"
        case .voiceMemo: return "mic"
        case .contacts: return "person.2"
        case .pulseRings: return "circle.circle"
        case .pulseCPU: return "cpu"
        case .pulseMemory: return "memorychip"
        case .pulseNetwork: return "arrow.up.arrow.down"
        case .pulseBattery: return "battery.75percent"
        case .pulseStorage: return "internaldrive"
        case .githubContributions: return "square.grid.3x3.fill"
        case .githubActions: return "gearshape.2"
        case .mailUnread: return "envelope.badge"
        case .nextMeeting: return "video"
        case .aiUsage: return "gauge.with.dots.needle.67percent"
        case .agents: return "sparkles"
        case .colorPicker: return "eyedropper"
        case .screenshot: return "camera.viewfinder"
        case .converter: return "arrow.left.arrow.right"
        case .emoji: return "face.smiling"
        case .fileShelf: return "tray.and.arrow.down"
        case .airDrop: return "dot.radiowaves.left.and.right"
        case .links: return "link"
        case .shortcutRunner: return "wand.and.stars"
        case .quickNote: return "note.text"
        case .appSwitcher: return "square.grid.2x2"
        case .keepAwake: return "cup.and.saucer"
        case .custom(let id): return CustomWidgetLibrary.widget(id)?.manifest?.icon ?? "puzzlepiece.extension"
        }
    }

    /// Width of the first face in multiples of the icon size.
    var span: CGFloat {
        switch self {
        case .colorPicker: return 2.2
        case .screenshot, .converter, .links: return 2.6
        case .calendar, .music, .githubContributions, .fileSearch, .emoji, .quickNote: return 3
        case .toggles, .voiceMemo, .webSearch: return 3.2
        case .reminders, .nextMeeting: return 3.6
        case .contacts, .mailUnread, .water, .clipboard, .pulseRings, .pulseCPU, .aiUsage, .agents: return 2.6
        case .clock, .sound, .terminal, .timers, .pulseMemory, .pulseBattery, .pulseStorage, .githubActions: return 1
        case .weather, .recentFiles, .pulseNetwork, .fileShelf: return 2
        case .airDrop, .shortcutRunner, .appSwitcher, .keepAwake: return 1
        case .custom(let id): return CGFloat(CustomWidgetLibrary.widget(id)?.manifest?.size ?? 1)
        }
    }

    /// Height of the first face in a side dock, where the wide ones grow only a little downward.
    var verticalSpan: CGFloat {
        switch self {
        case .calendar, .reminders, .mailUnread, .water, .toggles, .voiceMemo, .webSearch, .fileSearch, .pulseRings,
             .colorPicker, .screenshot, .converter, .emoji, .fileShelf, .links, .quickNote: return 1
        case .custom: return span
        default: return min(span, 2)
        }
    }

    /// Asks for the permission the widget needs only when it enters the dock.
    func didAdd() {
        switch self {
        case .calendar: CalendarStore.shared.requestAccess()
        case .reminders: RemindersStore.shared.requestAccess()
        case .music: MusicStore.shared.start()
        case .sound: SoundStore.shared.start()
        case .toggles: QuickToggleStore.shared.start()
        case .clipboard: ClipboardStore.shared.start()
        case .recentFiles: RecentFilesStore.shared.start()
        case .timers: TimersStore.shared.start()
        case .water: WaterStore.shared.start()
        case .voiceMemo: VoiceMemoStore.shared.start()
        case .contacts: ContactsStore.shared.start(); ContactsStore.shared.requestAccess()
        case .mailUnread: MainActor.assumeIsolated { MailUnreadStore.shared.start() }
        case .nextMeeting: MainActor.assumeIsolated { MeetingStore.shared.start(); MeetingStore.shared.requestAccess() }
        default: break
        }
    }
}

/// Which widgets are in the dock and in what order.
final class DockWidgetStore: ObservableObject {
    static let shared = DockWidgetStore()
    @Published private(set) var widgets: [DockWidget]
    /// The kinds visible on some display: those in the dock plus those in pinned workspaces. They are what
    /// turns on and off the things that only run while the widget is in the dock.
    @Published private(set) var shown: [DockWidgetKind] = []

    private init() {
        let saved = DockWidget.list(UserDefaults.standard.stringArray(forKey: "dockWidgets") ?? [])
        widgets = saved
        shown = Self.kinds(of: saved)
    }

    private static func kinds(of widgets: [DockWidget]) -> [DockWidgetKind] {
        var seen = Set<DockWidgetKind>()
        return widgets.map(\.kind).filter { seen.insert($0).inserted }
    }

    /// Those in pinned workspaces are read on the spot: on a workspace switch, a widget that moves from the
    /// active one to a pinned display must not stop and start again.
    func sync() {
        let settings = DockSettings.shared
        let fixed = settings.dockScreens.compactMap { settings.fixedWorkspaceID(for: $0) }
            .flatMap { id in DockWidget.list(WorkspaceStore.shared.list.first { $0.id == id }?.widgets ?? []) }
        let old = shown
        let next = Self.kinds(of: widgets + fixed)
        guard next != old else { return }
        shown = next
        // Without the widget in the dock there would be nowhere to unlock the keyboard or turn off "keep awake".
        if old.contains(.toggles), !next.contains(.toggles) { QuickToggleStore.shared.unlockKeyboard() }
        if old.contains(.toggles) || old.contains(.keepAwake), !next.contains(.toggles), !next.contains(.keepAwake) {
            QuickToggleStore.shared.releaseKeepAwake()
        }
        if old.contains(.water), !next.contains(.water) { WaterStore.shared.stop() }
        if old.contains(.nextMeeting), !next.contains(.nextMeeting) { MainActor.assumeIsolated { MeetingStore.shared.stop() } }
        for kind in next where !old.contains(kind) { kind.didAdd() }
    }

    func contains(_ kind: DockWidgetKind) -> Bool { widgets.contains { $0.kind == kind } }

    /// How many copies of that face are in the dock.
    func count(of widget: DockWidget) -> Int { widgets.filter { $0.sameFace(as: widget) }.count }

    /// The gallery card: adds the face, or removes all its copies.
    func toggle(_ widget: DockWidget) {
        if count(of: widget) == 0 { addCopy(widget) } else { remove { $0.sameFace(as: widget) } }
    }

    /// The widget's first face, if none of its faces is in the dock.
    func add(_ kind: DockWidgetKind) {
        guard !contains(kind) else { return }
        add(DockWidget(kind))
    }

    func add(_ widget: DockWidget) {
        guard !widgets.contains(widget) else { return }
        widgets.append(widget)
        save()
        sync()
    }

    /// One more of that face. The number does not repeat another workspace's, so each copy has its own choice.
    func addCopy(_ widget: DockWidget) {
        var next = widget
        next.copy = 1
        if widget.allowsCopies {
            let workspaces = WorkspaceStore.shared
            let others = workspaces.list.filter { $0.id != workspaces.activeID }.flatMap { DockWidget.list($0.widgets) }
            next.copy = ((widgets + others).filter { $0.sameFace(as: widget) }.map(\.copy).max() ?? 0) + 1
        }
        add(next)
    }

    /// The widgets of a duplicated workspace: a copy with its own choice gets a new number and takes the
    /// choice (city or contact) with it, to change in one workspace without changing in the other.
    func duplicate(_ names: [String]) -> [String] {
        var taken = widgets + WorkspaceStore.shared.list.flatMap { DockWidget.list($0.widgets) }
        return DockWidget.list(names).map { widget in
            guard widget.allowsCopies else { return widget.rawValue }
            var next = widget
            next.copy = (taken.filter { $0.sameFace(as: widget) }.map(\.copy).max() ?? 0) + 1
            taken.append(next)
            switch widget.style {
            case .otherCity: ClockStore.shared.setCity(ClockStore.shared.city(for: widget), for: next)
            case .weatherCity: WeatherStore.copyChoice(from: widget, to: next)
            case .contact: ContactsStore.shared.copyChoice(from: widget, to: next)
            default:
                if widget.kind == .shortcutRunner { ShortcutStore.shared.copyChoice(from: widget, to: next) }
            }
            return next.rawValue
        }
    }

    /// Removed by the user (drag, menu, gallery); switching workspaces goes through `replace`.
    func remove(_ widget: DockWidget) { remove { $0 == widget } }

    /// Removes all faces and copies of the widget.
    func remove(_ kind: DockWidgetKind) { remove { $0.kind == kind } }

    private func remove(where matches: (DockWidget) -> Bool) {
        guard widgets.contains(where: matches) else { return }
        RemoveSound.play()
        if let open = WidgetPanelController.shared.widget, matches(open) { WidgetPanelController.shared.close() }
        widgets.removeAll(where: matches)
        save()
        sync()
    }

    /// Swaps the widgets all at once (another workspace): stops what only runs with the widget in the dock and
    /// starts what came in.
    func replace(_ next: [DockWidget]) {
        widgets = next
        save()
        sync()
    }

    func move(_ widget: DockWidget, to index: Int) {
        guard let from = widgets.firstIndex(of: widget) else { return }
        widgets.remove(at: from)
        widgets.insert(widget, at: min(max(index, 0), widgets.count))
        save()
    }

    private func save() {
        UserDefaults.standard.set(widgets.map(\.rawValue), forKey: "dockWidgets")
    }
}

// MARK: Face service

private struct GalleryFaceKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// The face is a sample on a gallery card, not a dock item.
    var isGalleryFace: Bool {
        get { self[GalleryFaceKey.self] }
        set { self[GalleryFaceKey.self] = newValue }
    }
}

private struct FaceService: ViewModifier {
    @Environment(\.isGalleryFace) private var isGalleryFace
    let start: () -> Void
    let stop: () -> Void

    func body(content: Content) -> some View {
        content
            .onAppear { if !isGalleryFace { start() } }
            .onDisappear { if !isGalleryFace { stop() } }
    }
}

extension View {
    /// Starts what the face shows only outside the gallery: the gallery draws every widget, and starting there
    /// would request permissions and leave timers running without the widget in the dock.
    func faceService(start: @escaping () -> Void, stop: @escaping () -> Void = {}) -> some View {
        modifier(FaceService(start: start, stop: stop))
    }
}

// MARK: Face in the dock

/// What the widget shows inside the dock.
struct DockWidgetFace: View {
    let widget: DockWidget
    let size: CGFloat
    /// In a side dock the face grows downward instead of sideways.
    var vertical = false

    var body: some View {
        Group {
            if let style = widget.style {
                StyledWidgetFace(widget: widget, style: style, size: size, vertical: vertical)
            } else {
                standard
            }
        }
        .frame(width: vertical ? size : size * widget.span, height: vertical ? size * widget.span(vertical: true) : size)
    }

    private var standard: some View {
        Group {
            switch widget.kind {
            case .clock: ClockFace(size: size)
            case .weather: WeatherFace(size: size, vertical: vertical)
            case .calendar: CalendarFace(size: size, vertical: vertical)
            case .reminders: RemindersFace(size: size, vertical: vertical)
            case .music: MusicFace(size: size, vertical: vertical)
            case .sound: SoundFace(size: size)
            case .toggles: TogglesFace(size: size, vertical: vertical)
            case .clipboard: ClipboardFace(size: size, vertical: vertical)
            case .webSearch: WebSearchFace(size: size, vertical: vertical)
            case .fileSearch: FileSearchFace(size: size, vertical: vertical)
            case .recentFiles: RecentFilesFace(size: size, vertical: vertical)
            case .terminal: TerminalFace(size: size)
            case .timers: TimersFace(size: size)
            case .water: WaterFace(size: size, vertical: vertical)
            case .voiceMemo: VoiceMemoFace(size: size, vertical: vertical)
            case .contacts: ContactsFace(size: size, vertical: vertical)
            case .pulseRings: PulseRingsFace(size: size, vertical: vertical)
            case .pulseCPU: PulseCPUFace(size: size, vertical: vertical)
            case .pulseMemory: PulseMemoryFace(size: size)
            case .pulseNetwork: PulseNetworkFace(size: size, vertical: vertical)
            case .pulseBattery: PulseBatteryFace(size: size)
            case .pulseStorage: PulseStorageFace(size: size)
            case .githubContributions: GitHubContributionsFace(size: size, vertical: vertical)
            case .githubActions: GitHubActionsFace(size: size)
            case .mailUnread: MailUnreadFace(size: size, vertical: vertical)
            case .nextMeeting: MeetingFace(size: size, vertical: vertical)
            case .aiUsage: AIUsageFace(size: size, vertical: vertical)
            case .agents: AgentsFace(size: size, vertical: vertical)
            case .colorPicker: ColorPickerFace(size: size, vertical: vertical)
            case .screenshot: ScreenshotFace(size: size, vertical: vertical)
            case .converter: ConverterFace(size: size, vertical: vertical)
            case .emoji: EmojiFace(size: size, vertical: vertical)
            case .fileShelf: ShelfFace(size: size, vertical: vertical)
            case .airDrop: AirDropFace(size: size)
            case .links: LinksFace(size: size, vertical: vertical)
            case .shortcutRunner: ShortcutFace(widget: widget, size: size)
            case .quickNote: QuickNoteFace(size: size, vertical: vertical)
            case .appSwitcher: AppSwitcherFace(size: size)
            case .keepAwake: KeepAwakeFace(size: size)
            case .custom(let id): CustomWidgetFace(id: id, size: size, vertical: vertical)
            }
        }
    }
}

// MARK: Buttons on the face

/// What a button drawn on a face does. The dock click belongs to AppKit (the SwiftUI `Button` does not
/// receive it): the face reports where each button is and the dock panel checks the point.
enum FaceAction: Equatable {
    case drinkWater, micMute, record
    case toggle(DockQuickToggle)
    case music(MusicCommand)
    case pickColor
    case copyColor(String), copyEmoji(String)
    case capture(ScreenshotMode)
    case openPlayer(String)
    case openAirDrop, openLink(String), runShortcut(DockWidget)
    case keepAwake
    /// These are not buttons: places on the face to drop a file (send to that contact, keep in the
    /// tray, send by AirDrop) or a link (add to the widget's links).
    case sendTo(String)
    case shelfDrop, airDropDrop, linkDrop

    var isButton: Bool {
        switch self {
        case .sendTo, .shelfDrop, .airDropDrop, .linkDrop: return false
        default: return true
        }
    }

    /// False when it failed: the click then opens the panel, which shows the reason.
    func run() -> Bool {
        switch self {
        case .drinkWater: WaterStore.shared.drink()
        case .music(let command):
            guard MusicStore.shared.current != nil else { return false }
            MusicStore.shared.perform(command)
        case .openPlayer(let bundleID): MusicStore.shared.openApp(bundleID)
        case .sendTo, .shelfDrop, .airDropDrop, .linkDrop: return false
        case .openAirDrop: AirDrop.open()
        case .openLink(let address): return WidgetLinkStore.shared.open(address)
        case .runShortcut(let widget): return ShortcutStore.shared.run(widget)
        // Without the shortcuts' `start`, which would read Wi-Fi and
        // Bluetooth (and ask for permission) for nothing.
        case .keepAwake:
            let store = QuickToggleStore.shared
            store.perform(.keepAwake)
            return store.failure == nil
        case .pickColor: ColorPickerStore.shared.pick()
        case .copyColor(let hex):
            CopyFeedback.copy(ColorPickerStore.shared.format.text(hex), kind: .colorPicker, symbol: "eyedropper")
        case .copyEmoji(let emoji): CopyFeedback.copy(emoji, kind: .emoji, symbol: "face.smiling")
        case .capture(let mode):
            // The display of the click is the one under the pointer.
            ScreenshotStore.shared.capture(mode, on: NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) })
        case .micMute:
            let store = SoundStore.shared
            store.start()
            guard store.input != nil else { return false }
            store.setInputMuted(!store.inputMuted)
        case .record:
            let store = VoiceMemoStore.shared
            store.start()
            store.toggleRecording()
            return store.failure == nil
        case .toggle(let toggle):
            let store = QuickToggleStore.shared
            store.start()
            guard store.isAvailable(toggle) else { return false }
            store.perform(toggle)
            return store.failure == nil
        }
        return true
    }
}

struct FaceRegion: Equatable {
    let action: FaceAction
    let frame: CGRect
}

struct FaceRegionsKey: PreferenceKey {
    static var defaultValue: [FaceRegion] = []
    static func reduce(value: inout [FaceRegion], nextValue: () -> [FaceRegion]) { value += nextValue() }
}

extension View {
    /// Makes this part of the face a button; the rest of the face still opens the panel.
    func faceAction(_ action: FaceAction) -> some View {
        background(GeometryReader { geo in
            Color.clear.preference(key: FaceRegionsKey.self, value: [FaceRegion(action: action, frame: geo.frame(in: .named("dock")))])
        })
    }
}

/// Background of widget faces: a discreet card that lets the dock glass show through.
struct WidgetCard<Content: View>: View {
    let size: CGFloat
    @ViewBuilder var content: Content
    @Environment(\.dockTheme) private var theme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
        let plate = theme.widgetPlateHex.map { Color(hex: $0) }
        content
            .background(shape.fill(plate ?? Color.primary.opacity(0.07)))
            .overlay(shape.strokeBorder(Color.primary.opacity(plate == nil ? 0.1 : 0), lineWidth: 0.5))
            .clipShape(shape)
    }
}

// MARK: Panel that comes out of the dock

/// What the panel shows: a widget's content or the grid of a dock folder.
enum DockPanelContent: Equatable {
    case widget(DockWidget)
    case folder(URL)
    case group(URL)
    case menu(DockMenuModel)

    var entryID: String {
        switch self {
        case .widget(let widget): return widget.entryID
        case .folder(let url): return DockStore.folderID(url)
        case .group(let url): return DockStore.groupID(url)
        case .menu(let model): return model.entryID
        }
    }

    var widget: DockWidget? { if case .widget(let widget) = self { return widget } else { return nil } }
}

final class WidgetPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Draws over the panel without catching clicks.
private final class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Panel of a widget or folder, anchored to the dock item. One at a time; closes on an outside click, on
/// Esc or on a second click on the widget.
final class WidgetPanelController {
    static let shared = WidgetPanelController()

    private(set) var content: DockPanelContent?
    /// Widget of the open panel; nil when the panel is a folder's.
    var kind: DockWidgetKind? { content?.widget?.kind }
    var widget: DockWidget? { content?.widget }
    private var panel: WidgetPanel?
    private var monitors: [Any] = []
    private var anchor: (rect: NSRect, bar: NSRect, edge: DockEdge, screen: NSScreen)?
    private var closedAt = Date.distantPast
    /// Clip and border line of the open panel.
    private var contour: PanelContour?
    private var reveal: PanelReveal?
    /// The opening, waiting for the content size (which only arrives after the window is on screen).
    private var appear: (() -> Void)?

    /// Keys the open panel wants to handle before the text field (arrows, Return, Tab).
    /// Returns true if it used the key. Cleared when the panel closes.
    var keyHandler: ((NSEvent) -> Bool)?
    /// Called once when the panel closes (e.g. to stop the Spotlight search).
    var onClose: (() -> Void)?
    /// Esc closes the panel; the terminal turns this off so Esc goes to the shell.
    var escapeCloses = true

    var isVisible: Bool { panel?.isVisible == true }
    /// Frame of the open panel on screen.
    var frame: NSRect? { isVisible ? panel?.frame : nil }
    /// Display of the dock the panel came out of.
    var screen: NSScreen? { anchor?.screen }

    /// Opens (or closes, if already open) the panel anchored at `rect`.
    func toggle(_ content: DockPanelContent, at rect: NSRect, bar: NSRect, edge: DockEdge, screen: NSScreen) {
        if self.content == content && isVisible { close(); return }
        // The click that closed the panel (global monitor) must not reopen it right away.
        if self.content == content && Date().timeIntervalSince(closedAt) < 0.25 { return }
        open(content, at: rect, bar: bar, edge: edge, screen: screen)
    }

    func open(_ content: DockPanelContent, at rect: NSRect, bar: NSRect, edge: DockEdge, screen: NSScreen) {
        close()
        // The panel shows the same as the widget's alert: the alert goes away.
        if let kind = content.widget?.kind {
            DockToast.shared.close(kind: kind)
            // Rereads the folder before building the page: a recent change drops the old permission.
            if kind.customID != nil { MainActor.assumeIsolated { CustomWidgetCenter.shared.rescan() } }
        }
        self.content = content
        anchor = (rect, bar, edge, screen)
        let panel = WidgetPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        let opening = DockSettings.shared.panelOpening
        // Radius and foot come from the same theme for the surface, the clip, the line and the pet.
        let theme = DockTheme.current
        // Joined to the dock, the shadow would mark the seam.
        panel.hasShadow = !opening.isFused
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let reveal = PanelReveal()
        let host = NSHostingView(rootView: WidgetPanelRoot(content: content, opening: opening, edge: edge, theme: theme, reveal: reveal))
        host.sizingOptions = []
        // The clip goes on a non-flipped view around it, with the layer origin at the bottom.
        let container = NSView()
        container.wantsLayer = true
        let mask = CAShapeLayer()
        container.layer?.mask = mask
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        let root = NSView()
        root.wantsLayer = true
        container.autoresizingMask = [.width, .height]
        root.addSubview(container)
        // The line goes on top, outside the clip; only in themes that draw it on the outline.
        var border: CAShapeLayer?
        if opening.isFused, let color = theme.panelEdge {
            let line = CAShapeLayer()
            line.fillColor = nil
            line.strokeColor = color.cgColor
            line.lineWidth = 1
            line.contentsScale = screen.backingScaleFactor
            let overlay = PassthroughView()
            overlay.layer = line
            overlay.wantsLayer = true
            overlay.autoresizingMask = [.width, .height]
            root.addSubview(overlay)
            border = line
        }
        panel.contentView = root
        self.panel = panel
        self.reveal = reveal
        contentSize = host.fittingSize
        let contour = PanelContour(shape: PanelShape(opening: opening, edge: edge, size: contentSize, joined: opening.isFused,
                                                     radius: theme.panelRadius, foot: theme.panelFoot),
                                   mask: mask, line: border)
        // The shadow of the detached window follows the drawing, which changes every frame.
        if panel.hasShadow {
            contour.onFrame = { [weak panel] in DispatchQueue.main.async { panel?.invalidateShadow() } }
        }
        self.contour = contour
        appear = { [weak self, weak panel] in
            guard let self, let panel, let contour = self.contour, let view = panel.contentView else { return }
            let timing = opening.timing(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            let started = CACurrentMediaTime()
            contour.open(at: timing.contour > 0 ? started : nil)
            if timing.contour > 0 { contour.follow(view) }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = timing.fade
                panel.animator().alphaValue = 1
            }
            // The content counts from the same instant as the outline.
            let spent = CACurrentMediaTime() - started
            reveal.show(after: max(timing.contentDelay - spent, 0), fade: timing.contentFade)
        }
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        place()

        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.closeFromOutside()
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, let panel = self.panel else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 && self.escapeCloses { self.close(); return nil }
                if event.window === panel, let handler = self.keyHandler, handler(event) { return nil }
                return event
            }
            if event.window !== panel && !(event.window is DockPanel) { self.closeFromOutside() }
            return event
        } as Any)
    }

    private func closeFromOutside() {
        close()
        closedAt = Date()
    }

    private var contentSize: CGSize = .zero

    /// Where the open panel is, on screen.
    var panelFrame: NSRect? { panel?.frame }

    /// Stretch of the bar border that the joined panel covers right now; nil leaves the whole border.
    func fusedSeam(bar: CGRect) -> ClosedRange<CGFloat>? {
        guard isVisible, let panel else { return nil }
        return contour?.seam(panel: panel.frame, bar: bar)
    }

    /// The outline the joined panel occupies right now, on screen: the pet disappears under it.
    var fusedContour: CGPath? {
        guard isVisible, let panel, let contour, contour.shape.opening.isFused else { return nil }
        var move = CGAffineTransform(translationX: panel.frame.minX, y: panel.frame.minY)
        return contour.path?.copy(using: &move)
    }

    /// The content changed size (e.g. city search results).
    func contentResized(_ size: CGSize) {
        guard size.width > 1, size != contentSize else { return }
        contentSize = size
        place()
    }

    /// Repositions the panel next to the widget, inside the visible area of the display.
    private func place() {
        guard let panel, let anchor else { return }
        let size = contentSize
        guard let contour else { return }
        let shape = contour.shape
        var origin = PanelShape.origin(size: size, item: anchor.rect, bar: anchor.bar, edge: anchor.edge,
                                       visible: anchor.screen.visibleFrame, fused: shape.opening.isFused)
        var joined = false
        if shape.opening.isFused {
            // The feet must land on the straight stretch of the bar, without going past its corner.
            let bar = anchor.bar
            let corner = shape.radius > 0 ? PanelShape.barCorner(bar) : 0
            if anchor.edge.isVertical {
                if size.height <= bar.height - corner * 2 {
                    origin.y = min(max(origin.y, bar.minY + corner), bar.maxY - corner - size.height)
                    joined = true
                }
            } else if size.width <= bar.width - corner * 2 {
                origin.x = min(max(origin.x, bar.minX + corner), bar.maxX - corner - size.width)
                joined = true
            }
        }
        let before = panel.frame.origin
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        let target = PanelShape(opening: shape.opening, edge: shape.edge, size: size, joined: joined, radius: shape.radius,
                                foot: shape.foot)
        let shift = anchor.edge.isVertical ? before.y - origin.y : before.x - origin.x
        contour.reshape(target, shift: shift, at: CACurrentMediaTime())
        if size.width > 1, let appear {
            self.appear = nil
            appear()
        }
        // The shadow of a transparent window follows the drawing: rebuild it after the new size shows up.
        DispatchQueue.main.async { [weak panel] in panel?.invalidateShadow() }
    }

    func close() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        keyHandler = nil
        escapeCloses = true
        let closing = onClose
        onClose = nil
        closing?()
        let contour = self.contour
        self.contour = nil
        contour?.stop()
        appear = nil
        reveal?.cancel()
        reveal = nil
        guard let panel else { content = nil; anchor = nil; return }
        self.panel = nil
        content = nil
        anchor = nil
        // The outgoing outline continues on its own loop, which is not the next panel's.
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let view = panel.contentView,
           contour?.close(at: CACurrentMediaTime()) == true {
            contour?.follow(view)
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = PanelShape.closingDuration
            panel.animator().alphaValue = 0
        }, completionHandler: {
            // Off screen the loop is no longer called: finish here.
            contour?.stop()
            panel.orderOut(nil)
        })
    }
}

/// Panel content: the glass and each widget's content, or a folder's grid.
struct WidgetPanelRoot: View {
    let content: DockPanelContent
    let opening: PanelOpening
    let edge: DockEdge
    /// The theme from when the panel opened: the same as the clip's.
    let theme: DockTheme
    @ObservedObject var reveal: PanelReveal
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            switch content {
            case .widget(let item): widget(item)
            case .folder(let url): FolderGridPanel(root: url)
            case .group(let url): GroupPanel(token: url)
            case .menu(let model): DockMenuPanel(model: model)
            }
        }
        .padding(16)
        .dockPanelLetter()
        .dockThemed()
        .opacity(reveal.content ? 1 : 0)
        // The feet of the joined panel, one on each side.
        .padding(edge.isVertical ? .vertical : .horizontal, opening.isFused ? theme.panelFoot : 0)
        .background { seamVeil }
        // The excess that the clip hides, outside the content and the veil.
        .padding(dockSide, opening.isFused ? PanelShape.lip : 0)
        // When joined, the glass extends past the border on the dock
        // side, so its corners don't bite into the feet.
        .background(DockGlass(cornerRadius: theme.panelRadiusBase, contour: opening.isFused, edgeLine: true)
            .padding(dockSide, opening.isFused ? -30 : 0))
        .fixedSize()
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { WidgetPanelController.shared.contentResized(geo.size) }
                .onChange(of: geo.size) { _, size in WidgetPanelController.shared.contentResized(size) }
        })
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// With macOS 26 glass the panel, which is another glass layer, comes out
    /// lighter than the bar: a veil that fades out away from the seam brings the
    /// two tones closer. It sits behind the content, which stays sharp.
    @ViewBuilder private var seamVeil: some View {
        if #available(macOS 26.0, *), opening.isFused, scheme == .dark,
           let strength = theme.glassLook(style: DockSettings.shared.glassStyle)?.seamVeil, strength > 0 {
            let toDock: UnitPoint = edge == .bottom ? .bottom : edge == .left ? .leading : .trailing
            let away: UnitPoint = edge == .bottom ? .top : edge == .left ? .trailing : .leading
            LinearGradient(colors: [.black.opacity(strength), .clear], startPoint: toDock, endPoint: away)
                .frame(width: edge.isVertical ? 64 : nil, height: edge.isVertical ? nil : 64)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: edge == .bottom ? .bottom : edge == .left ? .leading : .trailing)
        }
    }

    private var dockSide: Edge.Set {
        switch edge {
        case .bottom: return .bottom
        case .left: return .leading
        case .right: return .trailing
        }
    }

    @ViewBuilder private func widget(_ item: DockWidget) -> some View {
        switch item.style {
        case .otherCity: ClockPanel(widget: item)
        case .weatherCity: WeatherPanel(widget: item)
        case .contact: ContactPanel(widget: item)
        case .clipHistory: ClipboardPanel()
        case .quickCopies: ClipboardQuickPanel()
        case .screenshotHistory: ScreenshotHistoryPanel()
        case .agentSessions: AgentsAdvancedPanel(start: .sessions)
        case .agentLimit, .agentLimits: AgentsAdvancedPanel(start: .limits)
        case .agentToday: AgentsAdvancedPanel(start: .usage)
        case .focus: ClockPanel(widget: item, tab: .focus)
        case .countdown: ClockPanel(widget: item, tab: .timer)
        case .stopwatch: ClockPanel(widget: item, tab: .stopwatch)
        default:
            if item.kind == .shortcutRunner { ShortcutPanel(widget: item) } else { panel(item.kind) }
        }
    }

    @ViewBuilder private func panel(_ kind: DockWidgetKind) -> some View {
        switch kind {
        case .clock: ClockPanel(widget: DockWidget(.clock))
        case .weather: WeatherPanel()
        case .calendar: CalendarPanel()
        case .reminders: RemindersPanel()
        case .music: MusicPanel()
        case .sound: SoundPanel()
        case .toggles: TogglesPanel()
        case .clipboard: ClipboardQuickPanel()
        case .webSearch: WebSearchPanel()
        case .fileSearch: FileSearchPanel()
        case .recentFiles: RecentFilesPanel()
        case .terminal: TerminalPanel()
        case .timers: ClockPanel(widget: DockWidget(.timers), tab: ClockTab(TimersStore.shared.state.mode))
        case .water: WaterPanel()
        case .voiceMemo: VoiceMemoPanel()
        case .contacts: ContactsPanel()
        case .pulseRings, .pulseCPU, .pulseMemory, .pulseNetwork, .pulseBattery, .pulseStorage:
            PulsePanel(focus: kind.pulseMetric ?? .cpu)
        case .githubContributions: GitHubPanel(tab: .contributions)
        case .githubActions: GitHubPanel(tab: .actions)
        case .mailUnread: MailUnreadPanel()
        case .nextMeeting: MeetingPanel()
        case .aiUsage: AIUsagePanel()
        case .agents: AgentsEntryPanel()
        case .colorPicker: ColorPickerPanel()
        case .screenshot: ScreenshotPanel()
        case .converter: ConverterPanel()
        case .emoji: EmojiPanel()
        case .fileShelf: ShelfPanel()
        case .airDrop: AirDropPanel()
        case .links: LinksPanel()
        case .shortcutRunner: ShortcutPanel(widget: DockWidget(.shortcutRunner))
        case .quickNote: QuickNotePanel()
        case .appSwitcher: AppSwitcherPanel()
        case .keepAwake: KeepAwakePanel()
        case .custom(let id): CustomWidgetPanel(id: id)
        }
    }
}

// MARK: City search (Open-Meteo, used by the clock and the weather)

struct GeoPlace: Codable, Equatable, Identifiable, Hashable {
    var name: String
    var detail: String
    var latitude: Double
    var longitude: Double
    var timeZone: String

    var id: String { "\(name)|\(latitude)|\(longitude)" }
}

enum GeoSearch {
    private struct Response: Decodable {
        struct Item: Decodable {
            let name: String
            let latitude: Double
            let longitude: Double
            let timezone: String?
            let country: String?
            let admin1: String?
        }
        let results: [Item]?
    }

    /// Build a city search request in the interface language.
    static func searchURL(text: String, language: String) -> URL? {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard query.count >= 2 else { return nil }
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        components.queryItems = [
            URLQueryItem(name: "name", value: query),
            URLQueryItem(name: "count", value: "8"),
            URLQueryItem(name: "language", value: language),
            URLQueryItem(name: "format", value: "json"),
        ]
        return components.url
    }

    static func search(_ text: String) async -> [GeoPlace] {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard query.count >= 2 else { return [] }
        guard let url = searchURL(text: query, language: L10n.language),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let response = try? JSONDecoder().decode(Response.self, from: data) else {
            return offline(query)
        }
        return (response.results ?? []).compactMap { item in
            guard let zone = item.timezone, TimeZone(identifier: zone) != nil else { return nil }
            let detail = [item.admin1, item.country].compactMap { $0 }.filter { $0 != item.name }.joined(separator: ", ")
            return GeoPlace(name: item.name, detail: detail, latitude: item.latitude, longitude: item.longitude, timeZone: zone)
        }
    }

    /// No network: search the system's time zone names (no coordinates).
    static func offline(_ text: String) -> [GeoPlace] {
        let needle = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return TimeZone.knownTimeZoneIdentifiers.compactMap { id in
            let city = cityName(fromZone: id)
            guard city.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(needle) else { return nil }
            return GeoPlace(name: city, detail: id, latitude: 0, longitude: 0, timeZone: id)
        }
        .prefix(8)
        .map { $0 }
    }

    static func cityName(fromZone id: String) -> String {
        (id.split(separator: "/").last.map(String.init) ?? id).replacingOccurrences(of: "_", with: " ")
    }
}

/// City search field with the list of results below.
struct CitySearchField: View {
    let prompt: String
    let onPick: (GeoPlace) -> Void
    @State private var text = ""
    @State private var results: [GeoPlace] = []
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField(prompt, text: $text)
                .textFieldStyle(.roundedBorder)
                .onChange(of: text) { _, value in
                    task?.cancel()
                    task = Task {
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        guard !Task.isCancelled else { return }
                        let found = await GeoSearch.search(value)
                        guard !Task.isCancelled else { return }
                        await MainActor.run { results = found }
                    }
                }
            ForEach(results.prefix(5)) { place in
                Button {
                    onPick(place)
                    text = ""
                    results = []
                } label: {
                    HStack {
                        Text(place.name)
                        Text(place.detail).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                    }
                    .dockFont(.callout)
                    .padding(.vertical, 3)
                    .padding(.horizontal, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}
