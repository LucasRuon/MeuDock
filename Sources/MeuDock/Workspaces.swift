import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

/// A saved dock workspace: pinned apps, folders and widgets.
struct DockWorkspace: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    var symbol: String
    var apps: [String] = []
    var folders: [String] = []
    var widgets: [String] = []
    /// Open apps that are not in the workspace show up in the dock.
    var showsOtherApps = true
    /// Optional so that already saved workspaces stay readable.
    var hidesFinder: Bool?
    var shortcut: WorkspaceShortcut?
    /// Open-app indicator for this workspace only; nil follows the one in settings.
    var indicator: WorkspaceIndicator?
    /// Open apps that are not in the workspace go after a divider.
    var separatesOpenApps: Bool?
    /// Path of the group that is this workspace's "+": stays in the dock even when empty.
    var addGroup: String?

    static let symbols: [(name: String, title: String)] = [
        ("square.grid.2x2", String(localized: "General")), ("briefcase", String(localized: "Work")), ("house", String(localized: "Home")),
        ("chevron.left.forwardslash.chevron.right", String(localized: "Code")), ("paintbrush", String(localized: "Creative")),
        ("book", String(localized: "Study")), ("gamecontroller", String(localized: "Games")), ("music.note", String(localized: "Music")),
        ("heart", String(localized: "Health")), ("camera", String(localized: "Creator")),
    ]
}

struct WorkspaceIndicator: Codable, Equatable {
    var style: String
    /// "#RRGGBB"; empty uses the theme color.
    var color: String
}

/// Global shortcut of a workspace (or of "next"), in Carbon's format.
struct WorkspaceShortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    /// The key as written in the menu ("1", "W", "F5").
    var key: String

    private static let flags: [(carbon: Int, cocoa: NSEvent.ModifierFlags, symbol: String)] = [
        (controlKey, .control, "⌃"), (optionKey, .option, "⌥"), (shiftKey, .shift, "⇧"), (cmdKey, .command, "⌘"),
    ]

    var title: String {
        Self.flags.filter { modifiers & UInt32($0.carbon) != 0 }.map(\.symbol).joined() + key
    }

    var cocoaModifiers: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(Self.flags.filter { modifiers & UInt32($0.carbon) != 0 }.map(\.cocoa))
    }

    func sameKeys(as other: WorkspaceShortcut?) -> Bool {
        other.map { $0.keyCode == keyCode && $0.modifiers == modifiers } ?? false
    }

    private static let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                                 kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]

    /// ⌃⌥1 to ⌃⌥9.
    static func number(_ n: Int) -> WorkspaceShortcut {
        WorkspaceShortcut(keyCode: UInt32(digits[n - 1]), modifiers: UInt32(controlKey | optionKey), key: String(n))
    }

    static let next = WorkspaceShortcut(keyCode: UInt32(kVK_ANSI_W), modifiers: UInt32(controlKey | optionKey), key: "W")

    private static let named: [Int: String] = [
        kVK_Space: "␣", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
        kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        // Without a name here, the character the system gives is invisible and the shortcut shows with no key.
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_ForwardDelete: "⌦",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18",
        kVK_F19: "F19", kVK_F20: "F20",
    ]

    /// The pressed shortcut. It needs ⌃, ⌥ or ⌘: with only ⇧ the key could no longer be typed.
    init?(event: NSEvent) {
        let held = event.modifierFlags.intersection([.control, .option, .shift, .command])
        guard !held.isDisjoint(with: [.control, .option, .command]) else { return nil }
        let typed = Self.named[Int(event.keyCode)] ?? event.characters(byApplyingModifiers: [])?.uppercased() ?? ""
        guard !typed.isEmpty else { return nil }
        self.init(keyCode: UInt32(event.keyCode),
                  modifiers: Self.flags.filter { held.contains($0.cocoa) }.reduce(0) { $0 | UInt32($1.carbon) },
                  key: typed)
    }

    init(keyCode: UInt32, modifiers: UInt32, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }
}

/// The workspaces and which one is in the dock. The active workspace's content lives in the dock stores
/// (and in their keys); here is only the copy of the others, updated at switch time.
final class WorkspaceStore: ObservableObject, HotKeyStore {
    static let shared = WorkspaceStore()

    @Published private(set) var list: [DockWorkspace]
    @Published private(set) var activeID: String
    /// Shortcut that moves to the next workspace.
    @Published private(set) var nextShortcut: WorkspaceShortcut
    @Published var nextEnabled: Bool { didSet { defaults.set(nextEnabled, forKey: "workspaceNextEnabled"); registerHotKeys() } }
    /// Workspaces (by id) and "next" whose shortcut the system refused.
    @Published private(set) var refused: Set<String> = []
    static let nextID = "next"

    private let defaults: UserDefaults
    private var hotKeys: [GlobalHotKey] = []
    private static let toastID = "workspace"

    var active: DockWorkspace { list.first { $0.id == activeID } ?? list[0] }

    /// Tests pass their own suite; the app only uses `shared`.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.data(forKey: "workspaces")
            .flatMap { try? JSONDecoder().decode([DockWorkspace].self, from: $0) } ?? []
        var list = saved.isEmpty ? [DockWorkspace(name: String(localized: "Default"), symbol: DockWorkspace.symbols[0].name)] : saved
        nextShortcut = defaults.data(forKey: "workspaceNextShortcut")
            .flatMap { try? JSONDecoder().decode(WorkspaceShortcut.self, from: $0) } ?? .next
        // Before, each workspace used its position number, and a single setting turned them all off.
        let enabled = defaults.object(forKey: "workspaceShortcuts") as? Bool ?? true
        nextEnabled = defaults.object(forKey: "workspaceNextEnabled") as? Bool ?? enabled
        let migrates = !defaults.bool(forKey: "workspaceShortcutsAssigned")
        if migrates, enabled {
            for index in list.indices.prefix(9) { list[index].shortcut = .number(index + 1) }
        }
        self.list = list
        let id = defaults.string(forKey: "activeWorkspace") ?? ""
        activeID = list.contains { $0.id == id } ? id : list[0].id
        if migrates {
            defaults.set(true, forKey: "workspaceShortcutsAssigned")
            save()
        }
    }

    /// Only with two or more workspaces: with just one there is nowhere to switch to.
    func registerHotKeys() {
        hotKeys = []
        var refused: Set<String> = []
        defer { if refused != self.refused { self.refused = refused } }
        guard list.count > 1 else { return }
        var wanted: [(id: String, shortcut: WorkspaceShortcut, action: () -> Void)] = list.compactMap { workspace in
            let id = workspace.id
            return workspace.shortcut.map { (id, $0, { [weak self] in self?.shortcutActivate(id) }) }
        }
        if nextEnabled { wanted.append((Self.nextID, nextShortcut, { [weak self] in self?.shortcutNext() })) }
        for item in wanted {
            if let key = GlobalHotKey(keyCode: item.shortcut.keyCode, modifiers: item.shortcut.modifiers, handler: item.action) {
                hotKeys.append(key)
            } else {
                refused.insert(item.id)
            }
        }
    }

    /// While a shortcut is being recorded, the keys need to reach the window.
    func suspendHotKeys() { hotKeys = [] }

    /// Records the shortcut of a workspace (or of `nextID`); nil removes the workspace's. Returns who already
    /// uses the keys.
    @discardableResult
    func setShortcut(_ shortcut: WorkspaceShortcut?, for id: String) -> String? {
        if let shortcut {
            if let owner = list.first(where: { $0.id != id && shortcut.sameKeys(as: $0.shortcut) }) { return owner.name }
            if id != Self.nextID, nextEnabled, shortcut.sameKeys(as: nextShortcut) { return String(localized: "Next set") }
            if let owner = AppVolumeShortcuts.shared.owner(of: shortcut) { return owner }
        }
        if id == Self.nextID {
            if let shortcut {
                nextShortcut = shortcut
                defaults.set(try? JSONEncoder().encode(shortcut), forKey: "workspaceNextShortcut")
            }
        } else if let index = list.firstIndex(where: { $0.id == id }) {
            list[index].shortcut = shortcut
            save()
        }
        registerHotKeys()
        return nil
    }

    /// Which workspace (or "next") uses the keys.
    func owner(of shortcut: WorkspaceShortcut) -> String? {
        if let workspace = list.first(where: { shortcut.sameKeys(as: $0.shortcut) }) { return workspace.name }
        return nextEnabled && shortcut.sameKeys(as: nextShortcut) ? String(localized: "Next set") : nil
    }

    /// The first free ⌃⌥number; none for those who had turned shortcuts off in the old setting.
    private func freeShortcut() -> WorkspaceShortcut? {
        guard defaults.object(forKey: "workspaceShortcuts") as? Bool != false else { return nil }
        return (1...9).map(WorkspaceShortcut.number).first { candidate in
            !list.contains { candidate.sameKeys(as: $0.shortcut) } && !candidate.sameKeys(as: nextShortcut)
                && AppVolumeShortcuts.shared.owner(of: candidate) == nil
        }
    }

    // MARK: Switching

    /// The pointer's screen, if it has a fixed workspace: the shortcut switches only that one.
    private var fixedScreenUnderPointer: (screen: NSScreen, workspace: String)? {
        let settings = DockSettings.shared
        guard let screen = NSScreen.underPointer, settings.showsDock(on: screen),
              let id = settings.displays[screen.uuid]?.workspace, list.contains(where: { $0.id == id }) else { return nil }
        return (screen, id)
    }

    func shortcutActivate(_ id: String) {
        guard let fixed = fixedScreenUnderPointer else { activate(id); return }
        DockSettings.shared.update(fixed.screen) { $0.workspace = id }
    }

    private func shortcutNext() {
        guard let fixed = fixedScreenUnderPointer,
              let index = list.firstIndex(where: { $0.id == fixed.workspace }) else { activateNext(); return }
        shortcutActivate(list[(index + 1) % list.count].id)
    }

    func activate(index: Int) {
        guard list.indices.contains(index) else { return }
        activate(list[index].id)
    }

    func activateNext() {
        guard let index = list.firstIndex(where: { $0.id == activeID }) else { return }
        activate(index: (index + 1) % list.count)
    }

    func activate(_ id: String) {
        guard id != activeID, let target = list.first(where: { $0.id == id }) else { return }
        // Open panels and previews point to items that may leave the dock.
        WidgetPanelController.shared.close()
        stashActive()
        activeID = id
        save()
        DockWidgetStore.shared.replace(DockWidget.list(target.widgets))
        DockStore.shared.replace(apps: target.apps.map { URL(fileURLWithPath: $0) },
                                 folders: target.folders.map { URL(fileURLWithPath: $0) })
        announce(target)
    }

    /// Saves what is in the dock into the active workspace's record.
    private func stashActive() {
        guard let index = list.firstIndex(where: { $0.id == activeID }) else { return }
        list[index].apps = DockStore.shared.pinned.map(\.path)
        list[index].folders = DockStore.shared.folders.map(\.path)
        list[index].widgets = DockWidgetStore.shared.widgets.map(\.rawValue)
    }

    /// Workspace name for a moment. It doesn't take the place of another alert (an agent request, say).
    private func announce(_ workspace: DockWorkspace) {
        let toast = DockToast.shared
        guard toast.currentID == nil || toast.currentID == Self.toastID else { return }
        // After the next frame: the dock already has the new workspace's width.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard self?.activeID == workspace.id, toast.currentID == nil || toast.currentID == Self.toastID else { return }
            toast.show(id: Self.toastID, kind: nil, symbol: workspace.symbol, tint: .accentColor,
                       title: workspace.name, message: String(localized: "Dock set"), actions: [], duration: 1.6)
        }
    }

    // MARK: Editing

    /// Creates a workspace and switches to it; empty with Finder and the "+", otherwise a copy of what is in
    /// the dock.
    func add(empty: Bool) {
        stashActive()
        var new = active
        new.id = UUID().uuidString
        new.name = unusedName()
        new.shortcut = freeShortcut()
        if empty {
            let group = DockItems.add(DockGroup(name: new.name)).path
            new.apps = [group]
            new.addGroup = group
            new.folders = []
            new.widgets = []
            new.hidesFinder = nil
        } else {
            new.apps = new.apps.map { path in
                let copy = DockItems.duplicate(path)
                if path == new.addGroup { new.addGroup = copy }
                return copy
            }
            new.folders = new.folders.map(DockItems.duplicate)
            new.widgets = DockWidgetStore.shared.duplicate(new.widgets)
        }
        list.append(new)
        save()
        registerHotKeys()
        activate(new.id)
    }

    /// Creates the workspace of a template and switches to it.
    func add(template: WorkspaceTemplate) {
        var new = DockWorkspace(name: unusedName(template.name), symbol: template.symbol)
        new.widgets = template.widgets.map(\.rawValue)
        new.showsOtherApps = false
        new.hidesFinder = true
        new.shortcut = freeShortcut()
        let group = DockItems.add(DockGroup(name: new.name)).path
        new.apps = [group]
        new.addGroup = group
        list.append(new)
        save()
        registerHotKeys()
        activate(new.id)
    }

    /// The template name, numbered from the second time on.
    private func unusedName(_ base: String) -> String {
        var name = base
        var number = 2
        while list.contains(where: { $0.name == name }) {
            name = "\(base) \(number)"
            number += 1
        }
        return name
    }

    private func unusedName() -> String {
        var number = list.count + 1
        while list.contains(where: { $0.name == String(localized: "Set \(number)") }) { number += 1 }
        return String(localized: "Set \(number)")
    }

    func remove(_ id: String) {
        guard list.count > 1, let index = list.firstIndex(where: { $0.id == id }) else { return }
        if id == activeID { activate(list[index == 0 ? 1 : index - 1].id) }
        for workspace in list where workspace.id == id {
            (workspace.apps + workspace.folders).forEach { DockItems.delete(URL(fileURLWithPath: $0)) }
        }
        list.removeAll { $0.id == id }
        save()
        registerHotKeys()
        DockStore.shared.rebuild()
    }

    func moveUp(_ id: String) {
        guard let index = list.firstIndex(where: { $0.id == id }), index > 0 else { return }
        list.swapAt(index, index - 1)
        save()
        registerHotKeys()
    }

    func update(_ id: String, _ change: (inout DockWorkspace) -> Void) {
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        change(&list[index])
        save()
        DockStore.shared.rebuild()
    }

    // MARK: The workspace's "+"

    /// The group is the "+" of some workspace: it stays even when empty.
    func isAddButton(_ group: URL) -> Bool { list.contains { $0.addGroup == group.path } }

    var hasAddButton: Bool {
        active.addGroup.map { DockStore.shared.isPinned(URL(fileURLWithPath: $0)) } ?? false
    }

    /// On: creates the empty group at the end of the apps. Off: the empty group goes; with apps, it becomes
    /// a regular group.
    func setAddButton(_ on: Bool) {
        if on {
            guard !hasAddButton else { return }
            let token = DockStore.shared.addGroup()
            DockStore.shared.rename(token, active.name)
            update(activeID) { $0.addGroup = token.path }
        } else if let path = active.addGroup {
            update(activeID) { $0.addGroup = nil }
            let token = URL(fileURLWithPath: path)
            if DockItems.group(token)?.apps.isEmpty == true { DockStore.shared.remove(token) }
        }
    }

    /// The folder is also in another workspace (so as not to forget how that one opens it).
    func otherWorkspacesContain(folder: URL) -> Bool {
        list.contains { $0.id != activeID && ($0.folders + $0.apps).contains(folder.path) }
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(list), forKey: "workspaces")
        defaults.set(activeID, forKey: "activeWorkspace")
    }

    // MARK: Menu

    func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: String(localized: "Dock set"), action: nil, keyEquivalent: "")
        let menu = NSMenu()
        fill(menu)
        item.submenu = menu
        return item
    }

    /// One item per workspace, with the active one checked.
    func addWorkspaces(to menu: NSMenu) {
        for workspace in list {
            let item = ClosureMenuItem(workspace.name) { [weak self] in self?.activate(workspace.id) }
            item.image = NSImage(systemSymbolName: workspace.symbol, accessibilityDescription: nil)
            item.state = workspace.id == activeID ? .on : .off
            if list.count > 1, let shortcut = workspace.shortcut, shortcut.key.count == 1 {
                item.keyEquivalent = shortcut.key.lowercased()
                item.keyEquivalentModifierMask = shortcut.cocoaModifiers
            }
            menu.addItem(item)
        }
    }

    func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        addWorkspaces(to: menu)
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(String(localized: "New set")) { [weak self] in self?.add(empty: false) })
        menu.addItem(ClosureMenuItem(String(localized: "Manage sets…")) { AppDelegate.shared?.showSettings(.workspaces) })
    }
}

/// Menu bar submenu: it is built once, so it is rebuilt each time it opens.
final class WorkspaceStatusMenu: NSObject, NSMenuDelegate {
    static let shared = WorkspaceStatusMenu()

    func item() -> NSMenuItem {
        let item = WorkspaceStore.shared.menuItem()
        item.submenu?.delegate = self
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) { WorkspaceStore.shared.fill(menu) }
}

// MARK: Settings

struct WorkspaceSettingsSection: View {
    @ObservedObject private var store = WorkspaceStore.shared
    @State private var removing: DockWorkspace?

    var body: some View {
        Section("Dock sets") {
            ForEach(Array(store.list.enumerated()), id: \.element.id) { index, workspace in
                row(workspace, index: index)
            }
            HStack {
                Button("New from current") { store.add(empty: false) }
                Button("New empty") { store.add(empty: true) }
            }
            HStack {
                Button("Add folder or file…") { DockItemDialogs.addFiles() }
                Button("Add link…") { DockItemDialogs.link() }
                Button("New group") { DockStore.shared.addGroup() }
            }
            Toggle("Next set shortcut", isOn: $store.nextEnabled)
            if store.nextEnabled {
                ShortcutRow(label: String(localized: "Next set"), id: WorkspaceStore.nextID,
                            shortcut: store.nextShortcut, removable: false, store: store)
            }
            Text("Each set keeps its pinned apps, folders, files, links, groups and widgets. To change a set, pick it and arrange the dock as usual. You can also switch from the dock menu (right-click) and from the menu bar.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .confirmationDialog(
            "Delete \u{201C}\(removing?.name ?? "")\u{201D}?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { workspace in
            Button("Delete", role: .destructive) { store.remove(workspace.id) }
        } message: { _ in
            Text("Only this set goes away; apps and files stay on the Mac.")
        }
        WorkspaceTemplatesSection()
        ActiveWorkspaceSection()
    }

    private func row(_ workspace: DockWorkspace, index: Int) -> some View {
        HStack {
            Button {
                store.activate(workspace.id)
            } label: {
                Image(systemName: workspace.id == store.activeID ? "checkmark.circle.fill" : "circle")
            }
            .buttonStyle(.borderless)
            .help("Use this set")
            TextField("Name", text: Binding(
                get: { workspace.name },
                set: { name in store.update(workspace.id) { $0.name = name } }
            ))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            Picker("Icon", selection: Binding(
                get: { workspace.symbol },
                set: { symbol in store.update(workspace.id) { $0.symbol = symbol } }
            )) {
                ForEach(DockWorkspace.symbols, id: \.name) { symbol in
                    Label(symbol.title, systemImage: symbol.name).tag(symbol.name)
                }
            }
            .labelsHidden()
            .fixedSize()
            Button { store.moveUp(workspace.id) } label: { Image(systemName: "arrow.up") }
                .buttonStyle(.borderless)
                .disabled(index == 0)
                .help("Move up")
            Button { removing = workspace } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .disabled(store.list.count < 2)
                .help("Delete")
        }
    }
}

/// Options of the workspace that is in the dock.
private struct ActiveWorkspaceSection: View {
    @ObservedObject private var store = WorkspaceStore.shared
    @ObservedObject private var settings = DockSettings.shared
    @ObservedObject private var dock = DockStore.shared

    var body: some View {
        Section("In this set: \(store.active.name)") {
            ShortcutRow(label: String(localized: "Shortcut for this set"), id: store.activeID,
                        shortcut: store.active.shortcut, removable: true, store: store)
                .id(store.activeID)
            Toggle("Show open apps that aren't in the set", isOn: option(
                get: { $0.showsOtherApps }, set: { $0.showsOtherApps = $1 }))
            Toggle("Put open apps after a divider", isOn: option(
                get: { $0.separatesOpenApps == true }, set: { $0.separatesOpenApps = $1 ? true : nil }))
                .disabled(!store.active.showsOtherApps)
            Toggle("Show the Finder", isOn: option(
                get: { $0.hidesFinder != true }, set: { $0.hidesFinder = $1 ? nil : true }))
            Toggle("+ button (an empty group for apps)", isOn: Binding(
                get: { store.hasAddButton }, set: { store.setAddButton($0) }))
            Text("With no Finder, no + button and no other apps, the dock holds only widgets.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Own open-app indicator", isOn: Binding(
                get: { store.active.indicator != nil },
                set: { own in
                    store.update(store.activeID) {
                        $0.indicator = own ? WorkspaceIndicator(style: settings.indicatorStyle.rawValue, color: settings.indicatorColor) : nil
                    }
                }
            ))
            .disabled(!settings.showIndicators)
            if let indicator = store.active.indicator {
                IndicatorPicker(
                    style: Binding(
                        get: { IndicatorStyle(rawValue: indicator.style) ?? .theme },
                        set: { style in store.update(store.activeID) { $0.indicator?.style = style.rawValue } }
                    ),
                    color: Binding(
                        get: { indicator.color },
                        set: { color in store.update(store.activeID) { $0.indicator?.color = color } }
                    )
                )
                .disabled(!settings.showIndicators)
            }
        }
    }

    private func option(get: @escaping (DockWorkspace) -> Bool, set: @escaping (inout DockWorkspace, Bool) -> Void) -> Binding<Bool> {
        Binding(get: { get(store.active) }, set: { value in store.update(store.activeID) { set(&$0, value) } })
    }
}

/// Who holds shortcuts recorded by the user.
protocol HotKeyStore: ObservableObject {
    var refused: Set<String> { get }
    func registerHotKeys()
    func suspendHotKeys()
    /// Returns who already uses the keys.
    @discardableResult func setShortcut(_ shortcut: WorkspaceShortcut?, for id: String) -> String?
}

/// Stops the recording in progress: only one shortcut records at a time.
private enum ShortcutRecording {
    static var stop: (() -> Void)?
}

/// One shortcut: clicking records the next one pressed (Esc gives up).
struct ShortcutRow<Store: HotKeyStore>: View {
    let label: String
    let id: String
    let shortcut: WorkspaceShortcut?
    let removable: Bool
    @ObservedObject var store: Store
    @State private var monitor: Any?
    @State private var takenBy: String?

    var body: some View {
        LabeledContent(label) {
            HStack {
                Button(monitor != nil ? String(localized: "Press the keys…") : shortcut?.title ?? String(localized: "Record shortcut")) {
                    monitor == nil ? record() : stop()
                }
                .monospacedDigit()
                if removable, shortcut != nil {
                    Button("Remove") { stop(); takenBy = nil; store.setShortcut(nil, for: id) }
                }
            }
        }
        .onDisappear(perform: stop)
        // Window closed or another app in front: the shortcuts must not stay turned off.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
        if let takenBy {
            warning(String(localized: "\u{201C}\(takenBy)\u{201D} already uses these keys."))
        } else if store.refused.contains(id) {
            warning(String(localized: "Another shortcut already uses these keys. Pick different ones."))
        }
    }

    private func warning(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.orange)
    }

    private func record() {
        takenBy = nil
        ShortcutRecording.stop?()
        ShortcutRecording.stop = stop
        // All of them, so that the keys of an already assigned shortcut also reach the window.
        WorkspaceStore.shared.suspendHotKeys()
        AppVolumeShortcuts.shared.suspendHotKeys()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if Int(event.keyCode) == kVK_Escape {
                stop()
            } else if let pressed = WorkspaceShortcut(event: event) {
                stop()
                takenBy = store.setShortcut(pressed, for: id)
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stop() {
        guard let current = monitor else { return }
        NSEvent.removeMonitor(current)
        monitor = nil
        WorkspaceStore.shared.registerHotKeys()
        AppVolumeShortcuts.shared.registerHotKeys()
    }
}
