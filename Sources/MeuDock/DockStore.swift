import AppKit
import Combine

struct DockAppItem: Equatable {
    let url: URL
    let name: String
    var pinned: Bool
    var pid: pid_t?
    var isActive: Bool
    var isHidden: Bool
    var isRunning: Bool { pid != nil }
}

enum DockEntryKind: Equatable {
    case app(DockAppItem)
    case folder(URL)
    case file(URL)
    case link(URL, DockLink)
    case group(URL, DockGroup, running: Bool)
    case trash
    case separator
    case window(MinimizedItem)
    case widget(DockWidget)
}

struct DockEntry: Identifiable, Equatable {
    let id: String
    let kind: DockEntryKind

    var app: DockAppItem? { if case .app(let a) = kind { return a } else { return nil } }
    var widget: DockWidget? { if case .widget(let w) = kind { return w } else { return nil } }

    var title: String {
        switch kind {
        case .app(let a): return a.name
        case .folder(let url): return FileManager.default.displayName(atPath: url.path)
        case .file(let url): return FileManager.default.displayName(atPath: url.path)
        case .link(_, let link): return link.name
        case .group(_, let group, _): return group.name
        case .trash: return String(localized: "Trash")
        case .separator: return ""
        case .window(let w): return w.title.isEmpty ? w.appName : w.title
        case .widget(let w): return w.title
        }
    }

    /// The path kept in the dock lists; nil for what is not an arrangeable item.
    var itemURL: URL? {
        switch kind {
        case .app(let a): return a.url
        case .folder(let url), .file(let url), .link(let url, _), .group(let url, _, _): return url
        case .trash, .separator, .window, .widget: return nil
        }
    }

    /// Gets a ⊖ in edit mode: widgets and pinned items. Finder, Trash and apps that are only open don't.
    var isRemovable: Bool {
        if widget != nil { return true }
        guard let itemURL, app?.pinned != false else { return false }
        return itemURL.standardizedFileURL.path != finderURL.path
    }

    var canSitByTrash: Bool {
        switch kind {
        case .folder, .file, .link: return true
        default: return false
        }
    }

    /// Can go into a group: a real app, other than Finder and browser profiles.
    var canJoinGroups: Bool {
        guard let app else { return false }
        return app.url.standardizedFileURL.path != finderURL.path && BrowserPin(app.url) == nil
    }
}

let finderURL = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")

/// The dock's two saved lists, with no UI: pinned apps (Finder always first) and the Trash side.
struct DockLists: Equatable {
    var pinned: [URL]
    var folders: [URL]

    /// No saved list means first run: import from Apple's Dock.
    static func load(_ defaults: UserDefaults, importDock: () -> (apps: [URL], folders: [URL])) -> DockLists {
        var lists: DockLists
        if defaults.object(forKey: "pinnedApps") == nil {
            let imported = importDock()
            lists = DockLists(pinned: imported.apps, folders: imported.folders)
        } else {
            lists = DockLists(pinned: (defaults.stringArray(forKey: "pinnedApps") ?? []).map { URL(fileURLWithPath: $0) },
                              folders: (defaults.stringArray(forKey: "folders") ?? []).map { URL(fileURLWithPath: $0) })
        }
        lists.replace(apps: lists.pinned, folders: lists.folders)
        return lists
    }

    func save(_ defaults: UserDefaults) {
        defaults.set(pinned.map(\.path), forKey: "pinnedApps")
        defaults.set(folders.map(\.path), forKey: "folders")
    }

    mutating func replace(apps: [URL], folders: [URL]) {
        pinned = [finderURL] + apps.filter { $0.standardizedFileURL.path != finderURL.path }
        self.folders = folders
    }

    /// Puts the item on the requested side and position, removing it from where it was. Finder never leaves
    /// the start.
    mutating func place(_ url: URL, side: DockSide, at index: Int) {
        guard url.standardizedFileURL.path != finderURL.path else { return }
        remove(url)
        switch side {
        case .apps: pinned.insert(url, at: min(max(index, 1), pinned.count))
        case .trash: folders.insert(url, at: min(max(index, 0), folders.count))
        }
    }

    mutating func remove(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard path != finderURL.path else { return }
        pinned.removeAll { $0.standardizedFileURL.path == path }
        folders.removeAll { $0.standardizedFileURL.path == path }
    }
}

/// Dock state: pinned apps, open apps, folders and Trash.
final class DockStore: ObservableObject {
    static let shared = DockStore()

    @Published private(set) var entries: [DockEntry] = []
    /// Items of the workspaces fixed to some screen (by workspace id), when they are not the active one.
    @Published private(set) var fixed: [String: [DockEntry]] = [:]
    @Published private(set) var launching: Set<String> = []
    @Published private(set) var trashFull = false
    /// Without the Dock key and without Full Disk Access there is no way to know whether the Trash has items.
    @Published private(set) var trashUnknown = false
    private var trashReadDenied = false

    private var lists: DockLists
    private(set) var pinned: [URL] {
        get { lists.pinned }
        set { lists.pinned = newValue }
    }
    private(set) var folders: [URL] {
        get { lists.folders }
        set { lists.folders = newValue }
    }
    /// Folders a click opens as a menu; the others open as a grid.
    private var menuFolders = Set(UserDefaults.standard.stringArray(forKey: "menuFolders") ?? [])
    private var observers: [NSObjectProtocol] = []
    private var trashTimer: Timer?
    private var trashTick = 0
    private var profileTimer: Timer?
    private let browserWindows = BrowserWindowWatcher()
    /// Pinned browser profiles with an open window → owning process.
    private var openProfiles: [String: pid_t] = [:]
    private var cancellables: Set<AnyCancellable> = []
    private let defaults = UserDefaults.standard

    private init() {
        lists = DockLists.load(defaults, importDock: AppleDockImport.read)
        save()

        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                if name == NSWorkspace.didLaunchApplicationNotification,
                   let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                   let url = app.bundleURL {
                    self?.launching.remove(Self.appID(url))
                }
                self?.rebuild()
            })
        }
        MinimizedWindowStore.shared.$items
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.rebuild() } }
            .store(in: &cancellables)
        DockWidgetStore.shared.$widgets
            .removeDuplicates()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.rebuild() } }
            .store(in: &cancellables)
        DockSettings.shared.$minimizeToApp.combineLatest(DockSettings.shared.$showTrash)
            .removeDuplicates { $0 == $1 }
            .sink { [weak self] _ in DispatchQueue.main.async { self?.rebuild() } }
            .store(in: &cancellables)
        rebuild()
        refreshTrash()
        trashTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.trashTick += 1
            if !PowerSaver.skips(self.trashTick) { self.refreshTrash() }
        }
        profileTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refreshProfiles() }
        refreshProfiles()
    }

    static func appID(_ url: URL) -> String { "app:" + url.standardizedFileURL.path }

    // MARK: Building the list

    func rebuild() {
        let me = getpid()
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != me && $0.bundleURL != nil
        }
        var byPath: [String: NSRunningApplication] = [:]
        for app in running { byPath[app.bundleURL!.standardizedFileURL.path] = app }

        let settings = DockSettings.shared
        let workspaces = WorkspaceStore.shared
        let result = build(pinned: pinned, folders: folders, widgets: DockWidgetStore.shared.widgets,
                           workspace: workspaces.active, running: running, byPath: byPath)
        if result != entries { entries = result }

        var others: [String: [DockEntry]] = [:]
        for id in settings.dockScreens.compactMap({ settings.fixedWorkspaceID(for: $0) }) where others[id] == nil {
            guard let workspace = workspaces.list.first(where: { $0.id == id }) else { continue }
            let widgets = DockWidget.list(workspace.widgets)
            others[id] = build(
                pinned: [finderURL] + workspace.apps.map { URL(fileURLWithPath: $0) }
                    .filter { $0.standardizedFileURL.path != finderURL.path },
                folders: workspace.folders.map { URL(fileURLWithPath: $0) },
                widgets: widgets, workspace: workspace, running: running, byPath: byPath)
        }
        if others != fixed { fixed = others }
        // After this turn: turning on a widget can reach back to the dock itself, still being built.
        DispatchQueue.main.async { DockWidgetStore.shared.sync() }
    }

    private func build(pinned: [URL], folders: [URL], widgets: [DockWidget], workspace: DockWorkspace,
                       running: [NSRunningApplication], byPath: [String: NSRunningApplication]) -> [DockEntry] {
        // With "minimize into app icon", the icon is the window's only place: whoever has one stays,
        // even outside the workspace or inside a group.
        let minimized = DockSettings.shared.minimizeToApp ? Set(MinimizedWindowStore.shared.items.map(\.pid)) : []
        var result: [DockEntry] = []
        var used = Set<String>()
        for url in pinned {
            used.insert(url.standardizedFileURL.path)
            // Workspace without Finder: it only shows up if a window minimized into the icon depends on it.
            let hidden = url.standardizedFileURL.path == finderURL.path && workspace.hidesFinder == true
                && !(byPath[finderURL.path].map { minimized.contains($0.processIdentifier) } ?? false)
            if !hidden, let entry = entry(for: url, byPath: byPath) { result.append(entry) }
            for path in DockItems.group(url)?.apps ?? [] {
                if let app = byPath[path], !minimized.contains(app.processIdentifier) { used.insert(path) }
            }
        }
        let unpinned = running
            .filter { !used.contains($0.bundleURL!.standardizedFileURL.path) }
            .sorted { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) }
        // One icon per app: several instances (`open -n`) would have the same id.
        var others: [DockEntry] = []
        for app in unpinned where (workspace.showsOtherApps || minimized.contains(app.processIdentifier))
            && used.insert(app.bundleURL!.standardizedFileURL.path).inserted {
            others.append(appEntry(url: app.bundleURL!, running: app, pinned: false))
        }
        if workspace.separatesOpenApps == true, !result.isEmpty, !others.isEmpty {
            result.append(DockEntry(id: "separator:open", kind: .separator))
        }
        result += others

        if !widgets.isEmpty {
            // Dock with widgets only: no separator at the end.
            if !result.isEmpty { result.append(DockEntry(id: "separator:widgets", kind: .separator)) }
            for widget in widgets { result.append(DockEntry(id: widget.entryID, kind: .widget(widget))) }
        }
        let separatorIndex = result.count
        if !DockSettings.shared.minimizeToApp {
            for item in MinimizedWindowStore.shared.items {
                result.append(DockEntry(id: "window:" + item.key, kind: .window(item)))
            }
        }
        for url in folders { if let entry = entry(for: url, byPath: byPath) { result.append(entry) } }
        if DockSettings.shared.showTrash { result.append(DockEntry(id: "trash", kind: .trash)) }
        // With nothing before or after it (Trash off and no folders), the separator would be left at the end.
        if separatorIndex > 0, result.count > separatorIndex { result.insert(DockEntry(id: "separator", kind: .separator), at: separatorIndex) }
        return result
    }

    private func entry(for url: URL, byPath: [String: NSRunningApplication]) -> DockEntry? {
        let path = url.standardizedFileURL.path
        if let pin = BrowserPin(url) { return profileEntry(pin) }
        if DockItems.isGroup(url) {
            return DockItems.group(url).map { group in
                DockEntry(id: Self.groupID(url), kind: .group(url, group, running: group.apps.contains { byPath[$0] != nil }))
            }
        }
        if DockItems.isLink(url) { return DockItems.link(url).map { DockEntry(id: "link:" + path, kind: .link(url, $0)) } }
        // An app gone from disk stays an app; what is not an app counts as what is on disk.
        if url.pathExtension == "app" || byPath[path] != nil { return appEntry(url: url, running: byPath[path], pinned: true) }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        if (exists && isDirectory.boolValue && !NSWorkspace.shared.isFilePackage(atPath: path)) || (!exists && url.pathExtension.isEmpty) {
            return DockEntry(id: Self.folderID(url), kind: .folder(url))
        }
        return DockEntry(id: "file:" + path, kind: .file(url))
    }

    private func appEntry(url: URL, running: NSRunningApplication?, pinned: Bool) -> DockEntry {
        let name = running?.localizedName
            ?? FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        let item = DockAppItem(
            url: url, name: name, pinned: pinned,
            pid: running?.processIdentifier,
            isActive: running?.isActive ?? false,
            isHidden: running?.isHidden ?? false
        )
        return DockEntry(id: Self.appID(url), kind: .app(item))
    }

    private func profileEntry(_ pin: BrowserPin) -> DockEntry {
        let app = openProfiles[pin.url.path].flatMap { NSRunningApplication(processIdentifier: $0) }
        let item = DockAppItem(
            url: pin.url, name: BrowserProfiles.profile(pin)?.name ?? String(localized: "Browser profile"), pinned: true,
            pid: app?.processIdentifier,
            isActive: false,
            isHidden: app?.isHidden ?? false
        )
        return DockEntry(id: Self.appID(pin.url), kind: .app(item))
    }

    /// Only queries the windows when a profile is pinned.
    private func refreshProfiles() {
        let pins = (pinned + fixed.values.joined().compactMap(\.itemURL)).compactMap(BrowserPin.init)
        let open = browserWindows.openPins(pins)
        // The name comes from the browser: rebuilding also picks up a renamed profile.
        guard open != openProfiles || !pins.isEmpty else { return }
        openProfiles = open
        rebuild()
    }

    /// Swaps the dock content all at once (another workspace).
    func replace(apps: [URL], folders: [URL]) {
        lists.replace(apps: apps, folders: folders)
        launching = []
        save(); rebuild()
    }

    private func save() { lists.save(defaults) }

    /// Apple's Dock, even hidden, keeps `trash-full` in its settings, which can be read without permission.
    /// Only without that key is the folder read; if refused (no Full Disk Access), it isn't tried again,
    /// because the permission only takes effect after reopening the app.
    private func refreshTrash() {
        // MEUDOCK_DEBUG_TRASH_KEY points to a key that doesn't exist, to test the path without it.
        let key = ProcessInfo.processInfo.environment["MEUDOCK_DEBUG_TRASH_KEY"] ?? "trash-full"
        let dock = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(dock)
        var full = CFPreferencesCopyAppValue(key as CFString, dock) as? Bool
        if full == nil, !trashReadDenied {
            let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash").path
            do {
                full = try FileManager.default.contentsOfDirectory(atPath: trash)
                    .contains { $0 != ".DS_Store" && $0 != ".localized" }
            } catch CocoaError.fileReadNoPermission {
                trashReadDenied = true
                NSLog("MeuDock: no access to read the Trash; state unknown")
            } catch {}
        }
        if trashUnknown != (full == nil) { trashUnknown = full == nil }
        if trashFull != (full ?? false) { trashFull = full ?? false }
    }

    /// The Dock takes up to 1 s to write the change.
    private func refreshTrashSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refreshTrash() }
    }

    /// The items of a fixed workspace; nil (or the active one) means the dock's.
    func entries(of workspaceID: String?) -> [DockEntry] { workspaceID.flatMap { fixed[$0] } ?? entries }

    /// The items of all screens, with repeats.
    var allEntries: [DockEntry] { entries + fixed.values.joined() }

    /// Searches the dock and then the fixed workspaces.
    func entry(_ id: String) -> DockEntry? { allEntries.first { $0.id == id } }

    // MARK: Pin, reorder, remove

    func isPinned(_ url: URL) -> Bool { pinned.contains { $0.standardizedFileURL.path == url.standardizedFileURL.path } }

    func pin(_ url: URL, at index: Int? = nil) {
        guard !isPinned(url) else { return }
        place(url, side: .apps, at: index ?? pinned.count)
    }

    /// Pins right after `anchor` and the profiles already next to it; if it isn't in the dock, at the end.
    func pin(_ url: URL, after anchor: URL) {
        var index = pinned.firstIndex { $0.standardizedFileURL.path == anchor.standardizedFileURL.path }.map { $0 + 1 }
        while let i = index, i < pinned.count, BrowserPin(pinned[i]) != nil { index = i + 1 }
        pin(url, at: index)
    }

    func unpin(_ url: URL) { remove(url) }

    /// Folder or file next to the Trash (coming from the apps side, it changes sides).
    func addFolder(_ url: URL, at index: Int? = nil) {
        guard !Self.contains(folders, url) else { return }
        place(url, side: .trash, at: index ?? folders.count)
    }

    static func contains(_ list: [URL], _ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return list.contains { $0.standardizedFileURL.path == path }
    }

    /// Puts the item on the requested side and position, removing it from where it was. Finder never leaves
    /// the start.
    func place(_ url: URL, side: DockSide, at index: Int) {
        guard url.standardizedFileURL.path != finderURL.path else { return }
        lists.place(url, side: side, at: index)
        save(); rebuild()
    }

    /// Removes the item from the dock. The file or app stays on the Mac.
    func remove(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard path != finderURL.path else { return }
        if let open = WidgetPanelController.shared.content, open == .folder(url) || open == .group(url) {
            WidgetPanelController.shared.close()
        }
        if !WorkspaceStore.shared.otherWorkspacesContain(folder: url), opensAsMenu(url) { setOpensAsMenu(url, false) }
        if WorkspaceStore.shared.active.addGroup == url.path {
            WorkspaceStore.shared.update(WorkspaceStore.shared.activeID) { $0.addGroup = nil }
        }
        lists.remove(url)
        DockItems.delete(url)
        save(); rebuild()
    }

    // MARK: Default order

    /// Default side: folders and files next to the Trash; apps, groups and links with the apps.
    private func belongsByTrash(_ url: URL) -> Bool {
        switch entry(for: url, byPath: [:])?.kind {
        case .folder, .file: return true
        default: return false
        }
    }

    var hasCustomSides: Bool { pinned.contains(where: belongsByTrash) || folders.contains(where: DockItems.isLink) }

    /// Returns each item to its side, at the end of it; the order within each side is kept.
    func resetOrder() {
        let toTrash = pinned.filter(belongsByTrash)
        let toApps = folders.filter(DockItems.isLink)
        pinned = pinned.filter { !toTrash.contains($0) } + toApps
        folders = folders.filter { !toApps.contains($0) } + toTrash
        save(); rebuild()
    }

    // MARK: Links and groups

    static func groupID(_ url: URL) -> String { "group:" + url.path }

    func add(_ link: DockLink, side: DockSide = .apps, at index: Int? = nil) {
        place(DockItems.add(link), side: side, at: index ?? (side == .apps ? pinned.count : folders.count))
    }

    func update(_ token: URL, _ link: DockLink) {
        DockItems.set(link, at: token)
        IconCache.shared.invalidate()
        rebuild()
    }

    /// Creates a group at the end of the apps, or in place of the first app that was already pinned.
    @discardableResult
    func addGroup(_ apps: [URL] = []) -> URL {
        var paths: [String] = []
        for app in apps.map(\.standardizedFileURL.path) where !paths.contains(app) { paths.append(app) }
        let index = pinned.firstIndex { paths.contains($0.standardizedFileURL.path) } ?? pinned.count
        pinned.removeAll { paths.contains($0.standardizedFileURL.path) }
        let token = DockItems.add(DockGroup(name: String(localized: "New group"), apps: paths))
        place(token, side: .apps, at: index)
        return token
    }

    /// An app dropped on another (becomes a group) or on a group. Returns the group.
    @discardableResult
    func merge(_ app: URL, into target: DockEntry) -> URL? {
        let path = app.standardizedFileURL.path
        if case .group(let token, _, _) = target.kind {
            // The current record, not the snapshot taken on entry: several apps dropped at once go in one by one.
            guard var group = DockItems.group(token) else { return nil }
            if !group.apps.contains(path) { group.apps.append(path) }
            DockItems.set(group, at: token)
            pinned.removeAll { $0.standardizedFileURL.path == path }
            save(); rebuild()
            return token
        }
        guard let other = target.app?.url, other.standardizedFileURL.path != path else { return nil }
        // Target first: the group takes its place.
        if !isPinned(other) { pin(other) }
        pinned.removeAll { $0.standardizedFileURL.path == path }
        return addGroup([other, app])
    }

    func rename(_ token: URL, _ name: String) {
        guard var group = DockItems.group(token), group.name != name else { return }
        group.name = name
        DockItems.set(group, at: token)
        rebuild()
    }

    /// Checks or unchecks the app in the group.
    func toggle(_ path: String, in token: URL) {
        guard var group = DockItems.group(token) else { return }
        if group.apps.contains(path) { group.apps.removeAll { $0 == path } } else { group.apps.append(path) }
        DockItems.set(group, at: token)
        rebuild()
    }

    /// Returns the app to the dock, at the requested position or after the group; a group left empty goes
    /// away.
    func takeOut(_ path: String, from token: URL, at index: Int? = nil) {
        // Group of a fixed workspace: the app would go to the active workspace, which is not the group's.
        guard isPinned(token), var group = DockItems.group(token) else { return }
        group.apps.removeAll { $0 == path }
        DockItems.set(group, at: token)
        let app = URL(fileURLWithPath: path)
        // The app may already be pinned (checked in the group's picker): leaving from before the position
        // shortens it.
        if let index {
            let old = pinned.firstIndex { $0.standardizedFileURL.path == app.standardizedFileURL.path }
            place(app, side: .apps, at: old.map { $0 < index } == true ? index - 1 : index)
        }
        else if !isPinned(app) { pin(app, after: token) }
        if group.apps.isEmpty, !WorkspaceStore.shared.isAddButton(token) { remove(token) } else { rebuild() }
    }

    /// Ungroups: the apps go back to the dock in its place.
    func ungroup(_ token: URL) {
        guard isPinned(token), let group = DockItems.group(token) else { return }
        var index = pinned.firstIndex { $0.path == token.path } ?? pinned.count
        for app in group.apps.map({ URL(fileURLWithPath: $0) }) where !isPinned(app) {
            pinned.insert(app, at: index)
            index += 1
        }
        remove(token)
    }

    func groupEntryID(containing app: URL) -> String? {
        let path = app.standardizedFileURL.path
        return entries.first { if case .group(_, let group, _) = $0.kind { return group.apps.contains(path) } else { return false } }?.id
    }

    func openApp(_ url: URL) {
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.standardizedFileURL.path == url.path }) {
            app.unhide()
        }
        open(url)
    }

    static func folderID(_ url: URL) -> String { "folder:" + url.path }

    func opensAsMenu(_ url: URL) -> Bool { menuFolders.contains(url.path) }

    func setOpensAsMenu(_ url: URL, _ menu: Bool) {
        if menu { menuFolders.insert(url.path) } else { menuFolders.remove(url.path) }
        defaults.set(menuFolders.sorted(), forKey: "menuFolders")
    }

    func removeFolder(_ url: URL) { remove(url) }

    // MARK: Actions

    func runningApp(_ item: DockAppItem) -> NSRunningApplication? {
        item.pid.flatMap { NSRunningApplication(processIdentifier: $0) }
    }

    func click(_ id: String, modifiers: NSEvent.ModifierFlags, in workspaceID: String? = nil) {
        guard let entry = entries(of: workspaceID).first(where: { $0.id == id }) ?? entry(id) else { return }
        switch entry.kind {
        case .app(let item):
            if let pin = BrowserPin(item.url) {
                if modifiers.contains(.command), let appURL = pin.browser.appURL {
                    NSWorkspace.shared.activateFileViewerSelecting([appURL])
                    return
                }
                if modifiers.contains(.option), let app = runningApp(item) { hideOthers(except: app) }
                if !item.isRunning, DockSettings.shared.bounceOnLaunch { launching.insert(id) }
                BrowserProfiles.activate(pin) { [weak self] in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                        self?.launching.remove(id)
                        self?.refreshProfiles()
                    }
                }
                return
            }
            if modifiers.contains(.command) {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
                return
            }
            if let app = runningApp(item) {
                // With no window in sight (all minimized, or Finder with only the desktop), a click reopens.
                if DockSettings.shared.clickToHide, !modifiers.contains(.option), app.isActive, !app.isHidden,
                   RunningWindowStore.hasWindowOnScreen(pid: app.processIdentifier) {
                    app.hide()
                    return
                }
                if modifiers.contains(.option) {
                    hideOthers(except: app)
                }
                app.unhide()
                open(item.url)
            } else {
                if DockSettings.shared.bounceOnLaunch { launching.insert(id) }
                open(item.url)
                DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.launching.remove(id) }
            }
        case .folder(let url):
            NSWorkspace.shared.open(url)
        case .file(let url):
            if modifiers.contains(.command) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            else { NSWorkspace.shared.open(url) }
        case .link(_, let link):
            if let url = URL(string: link.address) { NSWorkspace.shared.open(url) }
        case .trash:
            NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash"))
        case .window(let item):
            MinimizedWindowStore.shared.restore(item.key)
        case .separator, .widget, .group:
            break
        }
    }

    /// Opens or reopens the app. For an app already open, the system sends the reopen event,
    /// which brings the window back or creates a new one, as Apple's Dock does.
    private func open(_ url: URL) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            if let error { NSLog("MeuDock: failed to open \(url.path): \(error)") }
        }
    }

    private func hideOthers(except app: NSRunningApplication) {
        for other in NSWorkspace.shared.runningApplications
        where other.activationPolicy == .regular && other != app && other.processIdentifier != getpid() {
            other.hide()
        }
    }

    func open(files: [URL], with appURL: URL) {
        if let pin = BrowserPin(appURL) {
            BrowserProfiles.open(pin, extra: files.map(\.absoluteString))
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open(files, withApplicationAt: appURL, configuration: config)
    }

    func moveToTrash(_ files: [URL]) {
        for file in files { try? FileManager.default.trashItem(at: file, resultingItemURL: nil) }
        refreshTrashSoon()
    }

    func move(_ files: [URL], into folder: URL) {
        for file in files {
            let target = folder.appendingPathComponent(file.lastPathComponent)
            try? FileManager.default.moveItem(at: file, to: target)
        }
    }

    func emptyTrash() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var error: NSDictionary?
            NSAppleScript(source: "tell application \"Finder\" to empty trash")?.executeAndReturnError(&error)
            if let error { NSLog("MeuDock: emptying the Trash failed: \(error)") }
            DispatchQueue.main.async { self?.refreshTrashSoon() }
        }
    }

    // MARK: Context menus

    /// In a fixed workspace that is not the active one, without the items that arrange the dock.
    func menu(for id: String, in workspaceID: String? = nil) -> NSMenu? {
        guard let entry = entries(of: workspaceID).first(where: { $0.id == id }) ?? entry(id) else { return nil }
        let editable = workspaceID.flatMap { fixed[$0] } == nil
        if editable, let pin = entry.app.flatMap({ BrowserPin($0.url) }) { return BrowserProfiles.menu(pin) }
        let menu = NSMenu()
        menu.autoenablesItems = false
        switch entry.kind {
        case .app(let item):
            let app = runningApp(item)
            if let app {
                let windows = WindowRegistry.windows(pid: app.processIdentifier, others: OtherSpacesSnapshot.read())
                for window in windows {
                    var title = window.title.isEmpty ? item.name : window.title
                    if let space = window.spaceLabel { title += " — \(space)" }
                    let menuItem = ClosureMenuItem(title, symbol: "macwindow") { WindowMinimizer.shared.bringBack(window) }
                    if window.isMinimized {
                        menuItem.state = .mixed
                    } else if window.isMain && app.isActive {
                        menuItem.state = .on
                    }
                    menu.addItem(menuItem)
                }
                if !windows.isEmpty { menu.addItem(.separator()) }
                if !WindowRegistry.isTrusted {
                    menu.addItem(ClosureMenuItem(String(localized: "Allow access to list windows"), symbol: "lock.shield") {
                        WindowRegistry.requestTrust()
                    })
                }
                if let id = app.bundleIdentifier { MusicMenu.addPlayerItems(to: menu, bundleID: id) }
                // Chromium browsers already have "New Window" alongside the profiles.
                if ChromiumBrowser.at(item.url) == nil, let open = DockAppActions.newWindow(in: app) {
                    menu.addItem(ClosureMenuItem(String(localized: "New Window"), symbol: "macwindow.badge.plus", handler: open))
                }
                menu.addItem(ClosureMenuItem(String(localized: "Show"), symbol: "arrow.up.forward.square") {
                    DockAppActions.bringForward(app)
                })
                if !app.isHidden {
                    menu.addItem(ClosureMenuItem(String(localized: "Hide"), symbol: "eye.slash") { app.hide() })
                }
                menu.addItem(.separator())
            } else {
                menu.addItem(ClosureMenuItem(String(localized: "Open"), symbol: "arrow.up.forward.square") { [weak self] in
                    self?.click(id, modifiers: [], in: workspaceID)
                })
                menu.addItem(.separator())
            }
            if editable, let browser = ChromiumBrowser.at(item.url) {
                BrowserProfiles.addBrowserItems(to: menu, browser: browser, after: item.url)
            }
            if editable, item.url.standardizedFileURL.path != finderURL.path {
                let title = item.pinned ? String(localized: "Remove from Dock") : String(localized: "Keep in Dock")
                menu.addItem(ClosureMenuItem(title, symbol: item.pinned ? "pin.slash" : "pin") { [weak self] in
                    guard let self else { return }
                    if item.pinned { self.unpin(item.url) } else { self.pin(item.url) }
                })
            }
            if editable, entry.canJoinGroups {
                menu.addItem(ClosureMenuItem(String(localized: "New group with this app"), symbol: "plus.square.on.square") { [weak self] in
                    self?.addGroup([item.url])
                })
            }
            menu.addItem(ClosureMenuItem(String(localized: "Show in Finder"), symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) })
            addIconItems(to: menu, url: item.url)
            if let app, item.url.standardizedFileURL.path != finderURL.path {
                menu.addItem(.separator())
                menu.addItem(ClosureMenuItem(String(localized: "Quit"), symbol: "xmark.circle", destructive: true) { app.terminate() })
                let force = ClosureMenuItem(String(localized: "Force Quit"), symbol: "xmark.octagon", destructive: true) { app.forceTerminate() }
                force.isAlternate = true
                force.keyEquivalentModifierMask = .option
                menu.addItem(force)
            } else if let app {
                menu.addItem(.separator())
                menu.addItem(ClosureMenuItem(String(localized: "Relaunch"), symbol: "arrow.clockwise") { DockAppActions.relaunch(app) })
            }
        case .folder(let url):
            menu.addItem(ClosureMenuItem(String(localized: "Open \u{201C}\(entry.title)\u{201D}")) { NSWorkspace.shared.open(url) })
            menu.addItem(.separator())
            for item in (try? FolderContents.read(url, limit: 40).get())?.items ?? [] {
                let menuItem = ClosureMenuItem(item.name) { NSWorkspace.shared.open(item.url) }
                menuItem.image = IconCache.shared.icon(for: item.target, size: 16)
                menu.addItem(menuItem)
            }
            menu.addItem(.separator())
            let style = NSMenuItem(title: String(localized: "On click, open as"), action: nil, keyEquivalent: "")
            let styles = NSMenu()
            for (title, asMenu) in [(String(localized: "Grid"), false), (String(localized: "Menu"), true)] {
                let option = ClosureMenuItem(title) { [weak self] in self?.setOpensAsMenu(url, asMenu) }
                option.state = opensAsMenu(url) == asMenu ? .on : .off
                styles.addItem(option)
            }
            style.submenu = styles
            menu.addItem(style)
            addIconItems(to: menu, url: url)
            if editable { menu.addItem(ClosureMenuItem(String(localized: "Remove from Dock")) { [weak self] in self?.remove(url) }) }
        case .file(let url):
            menu.addItem(ClosureMenuItem(String(localized: "Open")) { [weak self] in self?.click(id, modifiers: [], in: workspaceID) })
            menu.addItem(ClosureMenuItem(String(localized: "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) })
            addIconItems(to: menu, url: url)
            if editable { menu.addItem(ClosureMenuItem(String(localized: "Remove from Dock")) { [weak self] in self?.remove(url) }) }
        case .link(let token, let link):
            menu.addItem(ClosureMenuItem(String(localized: "Open")) { [weak self] in self?.click(id, modifiers: [], in: workspaceID) })
            menu.addItem(ClosureMenuItem(String(localized: "Copy address")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link.address, forType: .string)
            })
            menu.addItem(ClosureMenuItem(String(localized: "Edit link…")) { DockItemDialogs.link(editing: token) })
            if editable { menu.addItem(ClosureMenuItem(String(localized: "Remove from Dock")) { [weak self] in self?.remove(token) }) }
        case .group(let token, let group, _):
            for path in group.apps {
                let url = URL(fileURLWithPath: path)
                let name = FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
                let item = ClosureMenuItem(name) { [weak self] in self?.openApp(url) }
                item.image = IconCache.shared.icon(for: url, size: 16)
                menu.addItem(item)
            }
            if editable {
                if !group.apps.isEmpty { menu.addItem(.separator()) }
                menu.addItem(ClosureMenuItem(String(localized: "Ungroup")) { [weak self] in self?.ungroup(token) })
                menu.addItem(ClosureMenuItem(String(localized: "Remove from Dock")) { [weak self] in self?.remove(token) })
            }
        case .trash:
            menu.addItem(ClosureMenuItem(String(localized: "Open"), symbol: "arrow.up.forward.square") { [weak self] in
                self?.click(id, modifiers: [], in: workspaceID)
            })
            let empty = ClosureMenuItem(String(localized: "Empty Trash"), symbol: "trash", destructive: true) { [weak self] in
                self?.emptyTrash()
            }
            empty.isEnabled = trashFull || trashUnknown
            menu.addItem(empty)
            if trashUnknown {
                menu.addItem(.separator())
                let note = NSMenuItem(title: String(localized: "No access to tell if it has items"), action: nil, keyEquivalent: "")
                note.isEnabled = false
                menu.addItem(note)
                menu.addItem(ClosureMenuItem(String(localized: "Allow Full Disk Access…"), symbol: "lock.shield") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                })
            }
        case .window(let window):
            menu.addItem(ClosureMenuItem(String(localized: "Restore")) { MinimizedWindowStore.shared.restore(window.key) })
            menu.addItem(ClosureMenuItem(String(localized: "Close Window")) { MinimizedWindowStore.shared.close(window.key) })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(String(localized: "Show \u{201C}\(window.appName)\u{201D}")) {
                NSRunningApplication(processIdentifier: window.pid)?.activate()
            })
        case .widget(let widget):
            if widget.kind == .music { MusicMenu.addWidgetItems(to: menu) }
            // With a chosen shortcut a click runs it: the list to change it stays in the menu.
            if widget.kind == .shortcutRunner {
                menu.addItem(ClosureMenuItem(String(localized: "Choose Shortcut…")) { AppDelegate.shared?.openPanel(of: widget) })
            }
            if let custom = widget.kind.customID {
                menu.addItem(ClosureMenuItem(String(localized: "Refresh now")) { MainActor.assumeIsolated { CustomWidgetCenter.shared.refresh(custom) } })
                if let draft = CustomWidgetLibrary.widget(custom).flatMap(WidgetDraft.load) {
                    menu.addItem(ClosureMenuItem(String(localized: "Edit widget…")) { MainActor.assumeIsolated { WidgetEditorRequest.shared.open(draft) } })
                }
                if let folder = CustomWidgetLibrary.widget(custom)?.folder {
                    menu.addItem(ClosureMenuItem(String(localized: "Show folder")) { NSWorkspace.shared.activateFileViewerSelecting([folder]) })
                }
            }
            if editable { menu.addItem(ClosureMenuItem(String(localized: "Remove from Dock (widget)", defaultValue: "Remove from Dock")) { DockWidgetStore.shared.remove(widget) }) }
            if editable, widget.allowsCopies {
                menu.addItem(ClosureMenuItem(String(localized: "Add another copy")) { DockWidgetStore.shared.addCopy(widget) })
            }
            menu.addItem(ClosureMenuItem(String(localized: "Widgets…")) { AppDelegate.shared?.showSettings(.widgets) })
        case .separator:
            return DockMenus.separatorMenu()
        }
        return menu
    }

    private func addIconItems(to menu: NSMenu, url: URL) {
        menu.addItem(ClosureMenuItem(String(localized: "Edit Icon…"), symbol: "paintbrush") { IconEditorWindow.shared.show(url) })
        if IconStore.shared.custom(for: url) != nil {
            menu.addItem(ClosureMenuItem(String(localized: "Restore Original Icon"), symbol: "arrow.uturn.backward") {
                IconStore.shared.reset(key: IconStore.shared.key(for: url))
            })
        }
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    /// Only the merged panel uses it: the native menu has no icons.
    let symbol: String?
    let destructive: Bool

    init(_ title: String, symbol: String? = nil, destructive: Bool = false, handler: @escaping () -> Void) {
        self.handler = handler
        self.symbol = symbol
        self.destructive = destructive
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func fire() { handler() }

    func perform() { handler() }
}

final class IconCache {
    static let shared = IconCache()
    private let cache = NSCache<NSString, NSImage>()

    func icon(for url: URL, size: CGFloat = 128) -> NSImage {
        let key = "\(url.path)#\(Int(size))" as NSString
        if let image = cache.object(forKey: key) { return image }
        let image = BrowserPin(url).map(BrowserProfiles.icon) ?? IconStore.shared.image(for: url)
            ?? DockItems.link(url).map(DockItems.icon) ?? NSWorkspace.shared.icon(forFile: url.path)
        image.size = NSSize(width: size, height: size)
        cache.setObject(image, forKey: key)
        return image
    }

    /// After changing an icon or the icon pack.
    func invalidate() { cache.removeAllObjects() }

    func trash(full: Bool) -> NSImage {
        let file = full ? "FullTrashIcon.icns" : "TrashIcon.icns"
        let key = file as NSString
        if let image = cache.object(forKey: key) { return image }
        let path = "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/" + file
        let image = IconStore.shared.trashImage(full: full)
            ?? NSImage(contentsOfFile: path)
            ?? NSImage(named: full ? NSImage.Name("NSTrashFull") : NSImage.Name("NSTrashEmpty"))
            ?? NSImage()
        cache.setObject(image, forKey: key)
        return image
    }
}
