import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Combine
import SwiftUI

// MARK: - Options

enum SwitcherShortcut: String, CaseIterable, Identifiable {
    case optionTab, commandTab
    var id: String { rawValue }
    var title: String { self == .optionTab ? "⌥Tab" : String(localized: "⌘Tab (replacing macOS)") }
    var flag: CGEventFlags { self == .optionTab ? .maskAlternate : .maskCommand }
}

enum SwitcherStyle: String, CaseIterable, Identifiable {
    case grid, strip, stage, dock, fan, list
    var id: String { rawValue }
    var title: String {
        switch self {
        case .grid: return String(localized: "Grid")
        case .strip: return String(localized: "Strip")
        case .stage: return String(localized: "Stage")
        case .dock: return String(localized: "The dock")
        case .fan: return String(localized: "Fan")
        case .list: return String(localized: "List")
        }
    }
    var detail: String {
        switch self {
        case .grid: return String(localized: "Windows side by side, in rows.")
        case .strip: return String(localized: "A sliding row; the chosen window stays in the middle, larger.")
        case .stage: return String(localized: "The chosen window shown large and the apps in a row below.")
        case .dock: return String(localized: "Rises from the dock, with an arrow on the chosen window's app icon.")
        case .fan: return String(localized: "Cards fanned out; the chosen one comes forward.")
        case .list: return String(localized: "Names in a list: type to filter, numbers to jump.")
        }
    }
    /// Styles that draw the selection their own way (the "Selection" setting doesn't apply to them).
    var hasOwnSelection: Bool { self == .strip || self == .stage || self == .fan || self == .list }
}

enum SwitcherOpening: String, CaseIterable, Identifiable {
    case appear, focus, rise, instant
    var id: String { rawValue }
    var title: String {
        switch self {
        case .appear: return String(localized: "Appear")
        case .focus: return String(localized: "Come into focus")
        case .rise: return String(localized: "Rise from dock")
        case .instant: return String(localized: "No animation")
        }
    }
}

enum SwitcherSelectionLook: String, CaseIterable, Identifiable {
    case ring, magnify, glow
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ring: return String(localized: "Outline")
        case .magnify: return String(localized: "Magnify")
        case .glow: return String(localized: "Brightness")
        }
    }
}

enum SwitcherChoosing: String, CaseIterable, Identifiable {
    case fly, fade, instant
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fly: return String(localized: "Fly to window")
        case .fade: return String(localized: "Fade")
        case .instant: return String(localized: "No animation")
        }
    }
}

enum SwitcherOrder: String, CaseIterable, Identifiable {
    case recent, byApp
    var id: String { rawValue }
    var title: String { self == .recent ? String(localized: "Recently used") : String(localized: "Grouped by app") }
}

enum SwitcherDisplays: String, CaseIterable, Identifiable {
    case all, mouse
    var id: String { rawValue }
    var title: String { self == .all ? String(localized: "All displays") : String(localized: "Mouse display only") }
}

enum SwitcherSpaces: String, CaseIterable, Identifiable {
    case all, current
    var id: String { rawValue }
    var title: String { self == .all ? String(localized: "All Spaces and full screen") : String(localized: "Current Space only") }
}

// MARK: - macOS ⌘Tab

/// Turns macOS's own ⌘Tab on and off (WindowServer symbolic hotkeys). The state doesn't
/// survive a logout, but it does survive the process: so it is recorded in a setting and
/// restored on quit, on signals, on the next launch and by `--restore-native-dock`.
enum SystemSwitcher {
    @_silgen_name("CGSSetSymbolicHotKeyEnabled")
    private static func CGSSetSymbolicHotKeyEnabled(_ hotKey: Int32, _ enabled: Bool) -> Int32

    /// 1 = ⌘Tab, 2 = ⌘⇧Tab.
    private static let hotKeys: [Int32] = [1, 2]
    private static let key = "systemSwitcherDisabled"

    static var isDisabled: Bool { UserDefaults.standard.bool(forKey: key) }

    static func setEnabled(_ on: Bool) {
        guard on == isDisabled else { return }
        for hotKey in hotKeys { _ = CGSSetSymbolicHotKeyEnabled(hotKey, on) }
        UserDefaults.standard.set(!on, forKey: key)
        NSLog("MeuDock: macOS ⌘Tab \(on ? "restored" : "disabled")")
    }

    /// For the exit paths: always restores, without depending on the setting.
    static func restore() {
        for hotKey in hotKeys { _ = CGSSetSymbolicHotKeyEnabled(hotKey, true) }
        UserDefaults.standard.set(false, forKey: key)
    }
}

// MARK: - Keyboard tap

enum SwitcherCommand {
    /// `frontOnly`: only the frontmost app's windows.
    case open(backward: Bool, frontOnly: Bool)
    case move(SwitcherMove)
    case choose
    case cancel
    case closeWindow, minimizeWindow, quitApp
    case jump(Int)
    case searchKey(CGEvent)
    case searchDelete
}

enum SwitcherMove { case next, previous, left, right, up, down }

/// Watches the shortcut on its own thread. While the switcher is open, swallows the keys (so they don't
/// leak to the frontmost app) and treats releasing the modifier as the choice.
final class SwitcherTap {
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var thread: Thread?
    private var _enabled = false
    private var _modifier: CGEventFlags = .maskAlternate
    private var _open = false
    /// In the List style, letters filter; after typing, releasing the modifier no longer chooses.
    private var _search = false
    /// Setting for the frontmost-app-only shortcut, and whether the current opening came from it.
    private var _frontShortcut = false
    private var _frontOnly = false
    private var _sticky = false
    /// Touched only on the tap thread: keys whose keyDown was swallowed, to swallow the keyUp too.
    private var swallowed: Set<Int64> = []

    var handler: (SwitcherCommand) -> Void = { _ in }
    private static let debug = ProcessInfo.processInfo.environment["MEUDOCK_DEBUG"] != nil

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return tap != nil }

    /// The key above Tab: on ISO keyboards it is 10 (50 sits next to the left ⇧).
    static func keyAboveTab(iso: Bool) -> Int64 { iso ? 10 : 50 }

    /// With the switcher closed: whether the key opens it (nil: doesn't) and whether for the frontmost app only.
    static func opening(key: Int64, flags: CGEventFlags, modifier: CGEventFlags,
                        frontShortcut: Bool, iso: Bool) -> (frontOnly: Bool, backward: Bool)? {
        guard flags.subtracting(.maskShift) == modifier else { return nil }
        let backward = flags.contains(.maskShift)
        if key == 48 { return (false, backward) }  // Tab
        if frontShortcut, key == keyAboveTab(iso: iso) { return (true, backward) }
        return nil
    }

    func configure(enabled: Bool, modifier: CGEventFlags, search: Bool, frontShortcut: Bool) {
        lock.lock()
        _enabled = enabled
        _modifier = modifier
        _search = search
        _frontShortcut = frontShortcut
        if !enabled { _open = false }
        let tap = self.tap
        lock.unlock()
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: enabled)
        } else if enabled, thread == nil {
            let thread = Thread { [weak self] in self?.run() }
            thread.name = "MeuDock.switcherTap"
            thread.qualityOfService = .userInteractive
            self.thread = thread
            thread.start()
        }
    }

    /// The switcher closed some other way (click, mouse choice).
    func markClosed() {
        lock.lock(); _open = false; _sticky = false; lock.unlock()
    }

    private func run() {
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            return Unmanaged<SwitcherTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
        }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(mask), callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            NSLog("MeuDock: window switcher tap refused (Input Monitoring missing?)")
            DispatchQueue.main.async { self.thread = nil }
            return
        }
        lock.lock()
        tap = port
        let on = _enabled
        lock.unlock()
        CGEvent.tapEnable(tap: port, enable: on)
        NSLog("MeuDock: window switcher tap created (enabled=\(on))")
        CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        DispatchQueue.main.async { WindowSwitcher.shared.refresh() }
        CFRunLoopRun()
    }

    private func send(_ command: SwitcherCommand) {
        DispatchQueue.main.async { [handler] in handler(command) }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        lock.lock()
        let enabled = _enabled, modifier = _modifier, open = _open, tap = self.tap
        let search = _search, sticky = _sticky
        let frontShortcut = _frontShortcut, frontOnly = _frontOnly
        lock.unlock()
        let flags = event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
        let key = event.getIntegerValueField(.keyboardEventKeycode)

        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if enabled, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass

        case .flagsChanged:
            if open, !sticky, !flags.contains(modifier) {
                setOpen(false)
                send(.choose)
            }
            return pass

        case .keyUp:
            if swallowed.remove(key) != nil || open { return nil }
            return pass

        case .keyDown:
            if Self.debug { NSLog("MeuDock: window switcher key \(key) flags \(flags.rawValue) open=\(open) enabled=\(enabled)") }
            guard enabled else { return pass }
            let shift = flags.contains(.maskShift)
            let type = Int16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeyboardType))
            let iso = KBGetLayoutType(type) == OSType(kKeyboardISO)
            let aboveTab = Self.keyAboveTab(iso: iso)
            if !open {
                guard let opening = Self.opening(key: key, flags: flags, modifier: modifier,
                                                 frontShortcut: frontShortcut, iso: iso) else { return pass }
                setOpen(true, frontOnly: opening.frontOnly)
                swallowed.insert(key)
                send(.open(backward: opening.backward, frontOnly: opening.frontOnly))
                return nil
            }
            swallowed.insert(key)
            let digits: [Int64] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
            let navigation: Set<Int64> = [48, aboveTab, 123, 124, 125, 126, 53, 36, 76]
            if search, !navigation.contains(key) {
                // List: ⇧W/⇧M/⇧Q act, numbers jump, ⌫ deletes, the rest filters.
                switch key {
                case 13 where shift: send(.closeWindow)
                case 46 where shift: send(.minimizeWindow)
                case 12 where shift: send(.quitApp)
                case 51, 117: send(.searchDelete)
                case _ where digits.contains(key) && !shift:
                    setOpen(false)
                    send(.jump(digits.firstIndex(of: key)!))
                default:
                    // The key's text is read on the main thread (NSEvent belongs to AppKit).
                    if let copy = event.copy() {
                        lock.lock(); _sticky = true; lock.unlock()
                        send(.searchKey(copy))
                    }
                }
                return nil
            }
            switch key {
            case 48: send(.move(shift ? .previous : .next))
            // If opened by it (frontmost app only), the key above Tab moves forward; otherwise, back.
            case aboveTab: send(.move(frontOnly && !shift ? .next : .previous))
            case 123: send(.move(.left))
            case 124: send(.move(.right))
            case 125: send(.move(.down))
            case 126: send(.move(.up))
            case 53: setOpen(false); send(.cancel)  // Esc
            case 36, 76: setOpen(false); send(.choose)  // Return, Enter
            case 13: send(.closeWindow)              // W
            case 46: send(.minimizeWindow)           // M
            case 12: send(.quitApp)                  // Q
            case 18, 19, 20, 21, 23, 22, 26, 28, 25:  // 1 to 9
                setOpen(false)
                send(.jump(digits.firstIndex(of: key)!))
            default: break
            }
            return nil

        default:
            return pass
        }
    }

    private func setOpen(_ on: Bool, frontOnly: Bool = false) {
        lock.lock(); _open = on; _frontOnly = frontOnly; _sticky = false; lock.unlock()
    }
}

// MARK: - Items

struct SwitcherItem: Identifiable {
    static let placeholder = SwitcherItem(id: "", window: nil, pid: 0, appName: "", appURL: nil, icon: NSImage(),
                                          title: "", isMinimized: false, isHidden: false, frame: nil)

    let id: String
    /// nil for an open app with no windows.
    let window: DockWindow?
    let pid: pid_t
    let appName: String
    let appURL: URL?
    let icon: NSImage
    let title: String
    let isMinimized: Bool
    let isHidden: Bool
    let frame: NSRect?
}

/// Gathers the windows for the switcher. Runs off the main thread (Accessibility can be slow).
enum SwitcherGatherer {
    struct Options {
        var order: SwitcherOrder
        var displays: SwitcherDisplays
        var spaces: SwitcherSpaces
        var minimized: Bool
        var hidden: Bool
        var windowless: Bool
        var mouseScreen: NSRect?
        var minimizedOrder: [String]
    }

    static func gather(_ options: Options, apps: [NSRunningApplication]) -> [SwitcherItem] {
        // Front-to-back order of the windows visible on the current Space.
        var zIndex: [CGWindowID: Int] = [:]
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for info in list where (info[kCGWindowLayer as String] as? Int ?? 0) == 0 {
                if let id = info[kCGWindowNumber as String] as? CGWindowID, zIndex[id] == nil { zIndex[id] = zIndex.count }
            }
        }

        let others = OtherSpacesSnapshot.read()

        struct Ranked { let item: SwitcherItem; let group: Int; let rank: Int }
        var ranked: [Ranked] = []
        var appRank: [pid_t: Int] = [:]
        for (appIndex, app) in apps.enumerated() {
            let pid = app.processIdentifier
            if app.isHidden && !options.hidden { continue }
            let name = app.localizedName ?? String(localized: "App")
            let icon = app.bundleURL.flatMap { IconStore.shared.image(for: $0) } ?? app.icon ?? NSImage()
            var count = 0
            for window in WindowRegistry.windows(pid: pid, others: others, remote: options.spaces == .all) {
                if window.isMinimized && !options.minimized { continue }
                if window.isOnOtherSpace && options.spaces == .current { continue }
                let frame = WindowRegistry.frame(window.element)
                if options.displays == .mouse, let screen = options.mouseScreen, let frame,
                   !screen.contains(NSPoint(x: frame.midX, y: frame.midY)) { continue }
                let item = SwitcherItem(
                    id: window.id, window: window, pid: pid, appName: name, appURL: app.bundleURL, icon: icon,
                    title: window.title.isEmpty ? name : window.title,
                    isMinimized: window.isMinimized, isHidden: app.isHidden, frame: frame
                )
                count += 1
                let group: Int, rank: Int
                if app.isHidden {
                    group = 2; rank = appIndex
                } else if window.isMinimized {
                    // The most recently minimized first.
                    group = 1; rank = -(options.minimizedOrder.firstIndex(of: window.id) ?? -1)
                } else if let z = zIndex[window.windowID] {
                    group = 0; rank = z
                } else if window.isOnOtherSpace, let others {
                    // Other Spaces right after the windows on screen, in WindowServer order.
                    group = 0; rank = 5_000 + (others.order[window.windowID] ?? 4_000)
                } else {
                    group = 0; rank = 10_000 + appIndex
                }
                ranked.append(Ranked(item: item, group: group, rank: rank))
            }
            if count == 0, options.windowless, !app.isHidden {
                let item = SwitcherItem(id: "app\(pid)", window: nil, pid: pid, appName: name, appURL: app.bundleURL, icon: icon,
                                        title: name, isMinimized: false, isHidden: false, frame: nil)
                ranked.append(Ranked(item: item, group: 3, rank: appIndex))
            }
        }
        var items = ranked.sorted { ($0.group, $0.rank) < ($1.group, $1.rank) }.map(\.item)

        if options.order == .byApp {
            // Each app at the position of its most recent window; within the app, the order of use.
            for (index, item) in items.enumerated() where appRank[item.pid] == nil { appRank[item.pid] = index }
            items = items.enumerated()
                .sorted { (appRank[$0.element.pid]!, $0.offset) < (appRank[$1.element.pid]!, $1.offset) }
                .map(\.element)
        }
        return items
    }
}

// MARK: - Controller

/// The window switcher: hold the modifier and press Tab to cycle through the windows; releasing
/// chooses. A quick tap (before the panel appears) goes straight back to the previous window.
final class WindowSwitcher {
    static let shared = WindowSwitcher()

    private let settings = DockSettings.shared
    private let tap = SwitcherTap()
    private let model = SwitcherModel()
    private var panel: SwitcherPanel?
    private var hosting: SwitcherHostingView?
    private let queue = DispatchQueue(label: "MeuDock.switcher", qos: .userInteractive)
    private var cancellables: Set<AnyCancellable> = []
    private var monitors: [Any] = []
    private var permissionTimer: Timer?
    /// Image that flies to the chosen window.
    private var flyer: NSPanel?

    /// Current switcher session (each opening gets a new number).
    private var session = 0
    private var isOpen = false
    private var gathered = false
    private var backward = false
    /// In this opening, only this app's windows (frontmost-app shortcut).
    private var frontApp: NSRunningApplication?
    private var frontOnly = false
    private var pendingSteps = 0
    private var chooseWhenReady = false
    private var jumpWhenReady: Int?
    private var showWhenGathered = false
    private var showWork: DispatchWorkItem?
    private var captureTask: Task<Void, Never>?
    /// All the gathered windows; `model.items` is what remains after the search.
    private var allItems: [SwitcherItem] = []

    private init() {
        tap.handler = { [weak self] in self?.handle($0) }
        model.onChoose = { [weak self] index in self?.choose(index) }
        settings.objectWillChange
            .sink { [weak self] _ in DispatchQueue.main.async { self?.refresh() } }
            .store(in: &cancellables)
        model.$selection
            .removeDuplicates()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.updatePointer() } }
            .store(in: &cancellables)
        // Permissions can be granted while the app is open.
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.refresh() }
    }

    static var canReadKeys: Bool { CGPreflightListenEventAccess() }

    func refresh() {
        let on = settings.switcherEnabled && WindowRegistry.isTrusted
        if on, !Self.canReadKeys, OnboardingWindow.isCompleted, !UserDefaults.standard.bool(forKey: "askedListenEvent") {
            UserDefaults.standard.set(true, forKey: "askedListenEvent")
            _ = CGRequestListenEventAccess()
        }
        tap.configure(enabled: on, modifier: settings.switcherShortcut.flag, search: settings.switcherStyle == .list,
                      frontShortcut: settings.switcherFrontShortcut)
        // Only removes the macOS ⌘Tab once ours is listening: never be left with neither.
        let takeOver = on && settings.switcherShortcut == .commandTab && tap.isRunning && Self.canReadKeys
        SystemSwitcher.setEnabled(!takeOver)
        if !on, isOpen { close() }
    }

    // MARK: Commands

    private func handle(_ command: SwitcherCommand) {
        switch command {
        case .open(let backward, let frontOnly): open(backward: backward, frontOnly: frontOnly)
        case .move(let move): guard isOpen else { return }; step(move)
        case .choose: guard isOpen else { return }; chooseCurrent()
        case .cancel: close()
        case .jump(let index):
            guard isOpen else { return }
            if gathered { choose(index) } else { jumpWhenReady = index }
        case .closeWindow: act { WindowRegistry.close($0) }
        case .minimizeWindow: act { WindowRegistry.minimize($0) }
        case .quitApp:
            guard isOpen, model.items.indices.contains(model.selection) else { return }
            NSRunningApplication(processIdentifier: model.items[model.selection].pid)?.terminate()
            reloadSoon()
        case .searchKey(let event):
            guard isOpen, let text = NSEvent(cgEvent: event)?.charactersIgnoringModifiers, !text.isEmpty,
                  text.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 && $0.value < 0xF700 }) else { return }
            model.query += text
            applyQuery(resetSelection: true)
        case .searchDelete:
            guard isOpen, !model.query.isEmpty else { return }
            model.query.removeLast()
            applyQuery(resetSelection: true)
        }
    }

    /// Filters by the search: each typed word has to appear in the title or in the app name.
    private func applyQuery(resetSelection: Bool) {
        let words = Self.fold(model.query).split(separator: " ").map(String.init)
        let items = words.isEmpty ? allItems : allItems.filter { item in
            let text = Self.fold(item.title + " " + item.appName)
            return words.allSatisfy { text.contains($0) }
        }
        model.items = items
        if resetSelection { model.selection = 0 }
        model.selection = min(model.selection, max(items.count - 1, 0))
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private func options(screen: NSRect?) -> SwitcherGatherer.Options {
        SwitcherGatherer.Options(
            order: settings.switcherOrder, displays: settings.switcherDisplays,
            spaces: settings.switcherSpaces,
            minimized: settings.switcherMinimized, hidden: settings.switcherHidden,
            windowless: settings.switcherWindowless && !frontOnly, mouseScreen: screen,
            minimizedOrder: MinimizedWindowStore.shared.items.map(\.key)
        )
    }

    private func switchableApps() -> [NSRunningApplication] {
        let me = getpid()
        // Frontmost app only: any activation policy counts (menu bar app with a window).
        if frontOnly { return [frontApp].compactMap { $0 }.filter { $0.processIdentifier != me && !$0.isTerminated } }
        return NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != me && !$0.isTerminated
        }
    }

    private func open(backward: Bool, frontOnly: Bool) {
        if isOpen { close() }
        session += 1
        let current = session
        isOpen = true
        gathered = false
        self.backward = backward
        self.frontOnly = frontOnly
        frontApp = frontOnly ? NSWorkspace.shared.frontmostApplication : nil
        pendingSteps = 0
        chooseWhenReady = false
        jumpWhenReady = nil
        showWhenGathered = false
        model.hoverEnabled = false
        model.query = ""

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let options = options(screen: screen.frame)
        let apps = switchableApps()
        queue.async { [weak self] in
            let items = SwitcherGatherer.gather(options, apps: apps)
            DispatchQueue.main.async { self?.didGather(items, session: current, screen: screen) }
        }
        // The panel only appears if the shortcut is still held: a quick tap switches without showing anything.
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.session == current, self.isOpen else { return }
            if self.gathered { self.showPanel(on: screen) } else { self.showWhenGathered = true }
        }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.13, execute: work)
    }

    private func didGather(_ items: [SwitcherItem], session current: Int, screen: NSScreen) {
        guard current == session else { return }
        gathered = true
        if ProcessInfo.processInfo.environment["MEUDOCK_DEBUG"] != nil {
            NSLog("MeuDock: window switcher \(items.count) items: " + items.map { "\($0.appName)|\($0.title)|\($0.window?.spaceLabel ?? "-")" }.joined(separator: "; "))
        }
        allItems = items
        model.style = settings.switcherStyle
        model.thumbnails = settings.switcherThumbnails
        model.listPreview = settings.switcherListPreview
        model.selectionLook = settings.switcherSelection
        model.listRows = min(max(items.count, 1), 12)
        model.images = [:]
        applyQuery(resetSelection: false)
        // As in ⌘Tab: the first choice is the previous window (or the last one, going backwards).
        let count = model.items.count
        let start = model.query.isEmpty ? (count > 1 ? (backward ? count - 1 : 1) : 0) : 0
        model.selection = start
        for _ in 0..<abs(pendingSteps) { step(pendingSteps > 0 ? .next : .previous) }
        pendingSteps = 0
        if let jump = jumpWhenReady {
            choose(jump)
            return
        }
        if chooseWhenReady {
            chooseWhenReady = false
            chooseCurrent()
            return
        }
        if isOpen, showWhenGathered { showPanel(on: screen) }
    }

    private func step(_ move: SwitcherMove) {
        guard gathered else {
            pendingSteps += (move == .previous || move == .left || move == .up) ? -1 : 1
            return
        }
        let count = model.items.count
        guard count > 0 else { return }
        var index = model.selection
        let columns = model.style == .grid ? model.columns : 1
        let column = index % columns
        switch move {
        case .next, .right: index += 1
        case .previous, .left: index -= 1
        case .down:
            index += columns
            if index >= count { index = column }  // back to the first row
        case .up:
            index -= columns
            if index < 0 {  // to the last row, same column
                index = (count - 1) / columns * columns + column
                if index >= count { index -= columns }
            }
        }
        model.selection = (index % count + count) % count
    }

    private func chooseCurrent() {
        guard gathered else { chooseWhenReady = true; return }
        choose(model.selection)
    }

    private func choose(_ index: Int) {
        let item = model.items.indices.contains(index) ? model.items[index] : nil
        // The choice animation only applies with the panel on screen.
        let visible = panel?.isVisible == true && (panel?.alphaValue ?? 0) > 0.5
        var flight: (from: NSRect, to: NSRect, image: NSImage)?
        if visible, settings.switcherChoosing == .fly, let item, index == model.selection {
            flight = flightPath(for: item)
        }
        close(fade: visible && settings.switcherChoosing != .instant && flight == nil)
        guard let item else { return }
        if let flight { fly(flight.image, from: flight.from, to: flight.to) }
        if let window = item.window {
            WindowRegistry.focus(window)
        } else if let app = NSRunningApplication(processIdentifier: item.pid) {
            app.unhide()
            app.activate()
        }
    }

    /// Closes or minimizes the selected window and re-reads the list, keeping the switcher open.
    private func act(_ action: (DockWindow) -> Void) {
        guard isOpen, gathered, model.items.indices.contains(model.selection),
              let window = model.items[model.selection].window else { return }
        action(window)
        reloadSoon()
    }

    private func reloadSoon() {
        let current = session
        let selection = model.selection
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.session == current, self.isOpen else { return }
            self.session += 1
            let next = self.session
            let options = self.options(screen: self.panel?.screen?.frame)
            let apps = self.switchableApps()
            self.queue.async {
                let items = SwitcherGatherer.gather(options, apps: apps)
                DispatchQueue.main.async {
                    guard self.session == next, self.isOpen else { return }
                    let images = self.model.images
                    self.allItems = items
                    self.applyQuery(resetSelection: false)
                    self.model.images = images
                    self.model.selection = min(selection, max(self.model.items.count - 1, 0))
                    if let screen = self.panel?.screen { self.layout(on: screen) }
                }
            }
        }
    }

    func close() { close(fade: false) }

    private func close(fade: Bool) {
        isOpen = false
        tap.markClosed()
        showWork?.cancel()
        showWork = nil
        captureTask?.cancel()
        captureTask = nil
        session += 1
        jumpWhenReady = nil
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        guard let panel else { return }
        if fade, panel.isVisible {
            let current = session
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.16
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                // If the switcher was opened again in the meantime, don't dismiss it.
                guard let self, self.session == current else { return }
                panel.orderOut(nil)
            })
        } else {
            panel.orderOut(nil)
        }
    }

    // MARK: Panel

    private func showPanel(on mouseScreen: NSScreen) {
        if panel == nil {
            let panel = SwitcherPanel(
                contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)))
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            panel.hidesOnDeactivate = false
            panel.acceptsMouseMovedEvents = true
            let hosting = SwitcherHostingView(rootView: SwitcherView(model: model))
            panel.contentView = hosting
            self.panel = panel
            self.hosting = hosting
        }
        guard let panel else { return }
        // The "The dock" style appears on the dock's screen.
        let screen = settings.switcherStyle == .dock ? (AppDelegate.shared?.dockBar()?.screen ?? mouseScreen) : mouseScreen
        let opening = settings.switcherOpening
        model.opening = opening
        model.shown = opening == .instant || opening == .rise
        layout(on: screen)
        model.reveal += 1
        let final = panel.frame
        // Styles without their own glass across the whole panel (Fan, The dock) get no window shadow.
        panel.hasShadow = model.style != .fan && model.style != .dock
        switch opening {
        case .instant:
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        case .rise:
            panel.alphaValue = 0
            panel.setFrame(final.offsetBy(dx: riseOffset.dx, dy: riseOffset.dy), display: false)
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(final, display: true)
            }
        case .appear, .focus:
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            DispatchQueue.main.async { [model] in
                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) { model.shown = true }
            }
        }
        loadThumbnails()

        // A click outside closes it (the monitors are removed in close()).
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.close()
        } as Any)
        let moved: (NSEvent) -> Void = { [weak self] _ in self?.model.hoverEnabled = true }
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: moved) as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { moved($0); return $0 } as Any)
    }

    /// Where the panel rises from in the "Rise from dock" opening: the dock's side.
    private var riseOffset: CGVector {
        switch panel?.screen.map({ settings.edge(for: $0) }) ?? settings.edge {
        case .bottom: return CGVector(dx: 0, dy: -60)
        case .left: return CGVector(dx: -60, dy: 0)
        case .right: return CGVector(dx: 60, dy: 0)
        }
    }

    private func layout(on screen: NSScreen) {
        guard let panel, let hosting else { return }
        let visible = screen.visibleFrame
        let count = max(model.items.count, 1)
        let thumbs = model.thumbnails
        model.maxHeight = visible.height * 0.8
        switch model.style {
        case .grid, .list:
            // Smaller thumbnails when there are many windows.
            let width: CGFloat = thumbs ? (count > 12 ? 170 : 220) : 120
            model.cell = CGSize(width: width, height: thumbs ? width * 0.62 : 84)
            let fit = Int((visible.width * 0.9 - 32 + 10) / (width + 16 + 10))
            model.columns = max(1, min(count, fit, count <= 4 ? 4 : max(Int(ceil(sqrt(Double(count)) * 1.4)), 4)))
        case .strip:
            model.cell = thumbs ? CGSize(width: 220, height: 138) : CGSize(width: 110, height: 96)
            let content = CGFloat(count) * (model.cell.width + 22) + model.cell.width * 1.2
            model.stripWidth = min(max(content, 560), visible.width * 0.86)
        case .fan:
            model.cell = thumbs ? CGSize(width: 250, height: 158) : CGSize(width: 150, height: 112)
            model.stripWidth = min(visible.width * 0.9, model.cell.width * 4.2)
        case .stage:
            let width = min(visible.width * 0.5, 960)
            model.stage = CGSize(width: width, height: min(width * 0.62, visible.height * 0.55))
        case .dock:
            let edge = settings.edge(for: screen)
            model.dockEdge = edge
            model.cell = thumbs ? CGSize(width: 180, height: 112) : CGSize(width: 96, height: 72)
            let cellAlong = edge.isVertical ? model.cell.height + 37 + 6 : model.cell.width + 16 + 6
            let available = edge.isVertical ? visible.height * 0.85 : visible.width * 0.86
            model.stripWidth = min(CGFloat(count) * cellAlong - 6 + 24, available)
        }
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        var origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2 + visible.height * 0.05)
        if model.style == .dock {
            origin = dockOrigin(size: size, screen: screen)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        updatePointer()
    }

    /// "The dock": against the bar, centered on it (or mid-edge, with the dock hidden).
    private func dockOrigin(size: CGSize, screen: NSScreen) -> NSPoint {
        let frame = screen.frame
        let bar = AppDelegate.shared?.dockBar().flatMap { $0.screen == screen ? $0.frame : nil }
        let gap: CGFloat = 6
        var origin: NSPoint
        switch settings.edge(for: screen) {
        case .bottom:
            let top = bar?.maxY ?? (frame.minY + 8)
            origin = NSPoint(x: (bar?.midX ?? frame.midX) - size.width / 2, y: top + gap)
        case .left:
            let right = bar?.maxX ?? (frame.minX + 8)
            origin = NSPoint(x: right + gap, y: (bar?.midY ?? frame.midY) - size.height / 2)
        case .right:
            let left = bar?.minX ?? (frame.maxX - 8)
            origin = NSPoint(x: left - gap - size.width, y: (bar?.midY ?? frame.midY) - size.height / 2)
        }
        origin.x = min(max(origin.x, frame.minX + 8), frame.maxX - size.width - 8)
        origin.y = min(max(origin.y, frame.minY + 8), frame.maxY - size.height - 8)
        return origin
    }

    /// Puts the "The dock" style's arrow over the app icon of the selected window.
    private func updatePointer() {
        guard model.style == .dock, let panel, model.items.indices.contains(model.selection) else { return }
        let item = model.items[model.selection]
        guard let url = item.appURL, let icon = AppDelegate.shared?.dockIconFrame(appURL: url, screen: panel.screen) else {
            model.pointer = nil
            return
        }
        let frame = panel.frame
        // Along the panel: x from the left; y from the top (SwiftUI coordinates).
        model.pointer = model.dockEdge.isVertical ? frame.maxY - icon.midY : icon.midX - frame.minX
    }

    // MARK: Animated choice

    /// From the window's image in the panel to the window on screen, when both are in view.
    private func flightPath(for item: SwitcherItem) -> (from: NSRect, to: NSRect, image: NSImage)? {
        guard let window = item.window, !item.isMinimized, !item.isHidden, !window.isOnOtherSpace,
              let target = item.frame, let image = model.images[item.id],
              let local = model.selectedFrame, let panel else { return nil }
        let box = NSRect(x: panel.frame.minX + local.minX, y: panel.frame.maxY - local.maxY,
                         width: local.width, height: local.height)
        // The image fills the box with the window's aspect ratio.
        let scale = min(box.width / max(image.size.width, 1), box.height / max(image.size.height, 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let start = NSRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height)
        return (start, target, image)
    }

    private func fly(_ image: NSImage, from start: NSRect, to end: NSRect) {
        flyer?.orderOut(nil)
        let window = NSPanel(contentRect: start, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.ignoresMouseEvents = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)))
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let view = NSImageView(frame: NSRect(origin: .zero, size: start.size))
        view.image = image
        view.imageScaling = .scaleAxesIndependently
        view.autoresizingMask = [.width, .height]
        view.wantsLayer = true
        view.layer?.cornerRadius = 10
        view.layer?.masksToBounds = true
        window.contentView = view
        window.orderFrontRegardless()
        flyer = window
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.26
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.0, 0.2, 1)
            window.animator().setFrame(end, display: true)
        }, completionHandler: { [weak self] in
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.12
                window.animator().alphaValue = 0
            }, completionHandler: {
                window.orderOut(nil)
                if self?.flyer === window { self?.flyer = nil }
            })
        })
    }

    private func loadThumbnails() {
        guard model.thumbnails, WindowCapture.hasPermission else { return }
        let items = allItems
        let current = session
        let big = model.style == .stage ? model.stage : CGSize(width: 340, height: 230)
        let maxSize = CGSize(width: max(model.cell.width, big.width), height: max(model.cell.height, big.height))
        for item in items {
            if let id = item.window?.windowID, let cached = WindowCapture.shared.lastImage(windowID: id) {
                model.images[item.id] = cached
            }
        }
        captureTask = Task { @MainActor [weak self] in
            for item in items {
                guard let self, self.session == current, !Task.isCancelled else { return }
                guard let id = item.window?.windowID, id != 0,
                      let image = await WindowCapture.shared.image(windowID: id, maxSize: maxSize, offscreen: item.window?.isOnOtherSpace == true) else { continue }
                guard self.session == current else { return }
                self.model.images[item.id] = image
            }
        }
    }
}
