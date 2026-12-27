import AppKit
import SwiftUI

// Files and shortcuts (F10.7.1): the file tray, AirDrop, website links and the widget that runs
// a shortcut from the Shortcuts app.

/// Only with `MEUDOCK_DEBUG` and `MEUDOCK_DEBUG_SHARE`: logs what would leave MeuDock (AirDrop, opening
/// the browser) instead of doing it.
private var holdsExternalActions: Bool {
    let environment = ProcessInfo.processInfo.environment
    return environment["MEUDOCK_DEBUG"] != nil && environment["MEUDOCK_DEBUG_SHARE"] != nil
}

// MARK: File tray

/// Files dropped by hand. The tray only keeps where each one is: nothing is copied, moved or deleted.
final class ShelfStore: ObservableObject {
    static let shared = ShelfStore()

    /// The bookmark follows a renamed or moved file; the path is the fallback.
    private struct Entry: Codable {
        var bookmark: Data?
        var path: String
    }

    private static let key = "fileShelf"
    private var entries: [Entry] = []
    @Published private(set) var files: [RecentFile] = []

    private init() {
        entries = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    private func url(of entry: Entry) -> URL? {
        var stale = false
        let resolved = entry.bookmark.flatMap {
            try? URL(resolvingBookmarkData: $0, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
        }
        let url = resolved ?? URL(fileURLWithPath: entry.path)
        // What went to the Trash leaves the view, but comes back if recovered.
        // On external disks the Trash is called .Trashes.
        guard FileManager.default.fileExists(atPath: url.path),
              !url.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" }) else { return nil }
        return url
    }

    /// Rereads who still exists. A file on an unmounted disk stays saved and reappears later.
    func reload() {
        let keys: Set<URLResourceKey> = [.localizedNameKey, .fileSizeKey, .isDirectoryKey, .isPackageKey, .contentModificationDateKey]
        let next = entries.compactMap { entry -> RecentFile? in
            guard let url = url(of: entry) else { return nil }
            let values = try? url.resourceValues(forKeys: keys)
            return RecentFile(url: url, name: values?.localizedName ?? url.lastPathComponent,
                              date: values?.contentModificationDate ?? .distantPast, size: values?.fileSize,
                              isFolder: values?.isDirectory == true && values?.isPackage != true, isPartial: false)
        }
        if next != files { files = next }
    }

    /// The newest goes in front; one already there just moves up.
    func add(_ urls: [URL]) {
        var seen = Set<String>()
        let added = urls.filter { $0.isFileURL && seen.insert($0.standardizedFileURL.path).inserted }
        // A single pass: comparing file by file reread the bookmarks for each one and froze with many.
        remove(paths: seen)
        entries.insert(contentsOf: added.map { Entry(bookmark: try? $0.bookmarkData(), path: $0.standardizedFileURL.path) }, at: 0)
        save()
    }

    private func remove(paths: Set<String>) {
        entries.removeAll { entry in paths.contains(url(of: entry)?.standardizedFileURL.path ?? entry.path) }
    }

    func remove(_ file: RecentFile) {
        remove(paths: [file.url.standardizedFileURL.path])
        save()
    }

    func clear() {
        entries = []
        save()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(entries), forKey: Self.key)
        reload()
    }

    func open(_ file: RecentFile) {
        WidgetPanelController.shared.close()
        NSWorkspace.shared.open(file.url)
    }

    func reveal(_ file: RecentFile) {
        WidgetPanelController.shared.close()
        NSWorkspace.shared.activateFileViewerSelecting([file.url])
    }

    func copy(_ file: RecentFile) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([file.url as NSURL])
    }
}

struct ShelfFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = ShelfStore.shared

    var body: some View {
        WidgetCard(size: size) {
            Group {
                if store.files.isEmpty {
                    empty
                } else if vertical {
                    VStack(spacing: size * 0.04) { stack; count }
                } else {
                    HStack(spacing: size * 0.12) { stack; count }
                }
            }
            .padding(size * 0.1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .faceAction(.shelfDrop)
        .faceService { store.reload() }
    }

    private var empty: some View {
        HStack(spacing: size * 0.08) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: size * (vertical ? 0.42 : 0.26), weight: .medium))
            if !vertical {
                Text("Drop files")
                    .faceFont(size * 0.18, weight: .semibold)
                    .lineLimit(2)
            }
        }
        .foregroundStyle(.secondary)
    }

    private var stack: some View {
        let side = size * (vertical ? 0.55 : 0.72)
        let shown = Array(store.files.prefix(3).reversed())
        return ZStack {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, file in
                let depth = CGFloat(shown.count - 1 - index)
                FileThumbView(file: file, side: side * 0.82)
                    .rotationEffect(.degrees(Double(depth) * -9))
                    .offset(x: -depth * side * 0.08, y: -depth * side * 0.03)
                    .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
            }
        }
        .frame(width: side, height: side)
    }

    private var count: some View {
        Text(verbatim: "\(store.files.count)")
            .faceFont(size * (vertical ? 0.2 : 0.3), weight: .semibold, design: .rounded)
    }
}

struct ShelfPanel: View {
    @ObservedObject private var store = ShelfStore.shared
    private let columns = Array(repeating: GridItem(.fixed(96), spacing: 8), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("File Shelf").dockFont(.headline)
                Spacer()
                if !store.files.isEmpty {
                    Button("AirDrop") { AirDrop.send(store.files.map(\.url)) }
                    Button("Clear") { store.clear() }
                        .help("Empty the shelf (the files stay where they are)")
                }
            }
            if store.files.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray.and.arrow.down").font(.title).foregroundStyle(.tertiary)
                    Text("Drop files on this widget to keep them handy.")
                        .dockFont(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 100)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(store.files) { file in card(file) }
                    }
                }
                .frame(height: min(CGFloat((store.files.count + 3) / 4) * 98, 300))
                Text("Drag a file from here into another app.").dockFont(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(width: 408)
        .onAppear { store.reload() }
    }

    private func card(_ file: RecentFile) -> some View {
        VStack(spacing: 4) {
            FileThumbView(file: file, side: 56)
            Text(file.name)
                .dockFont(.caption)
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .frame(height: 28, alignment: .top)
        }
        .frame(width: 96)
        .padding(.top, 4)
        .contentShape(Rectangle())
        .help(file.url.path)
        .onTapGesture { store.open(file) }
        .onDrag { NSItemProvider(object: file.url as NSURL) }
        .contextMenu {
            Button("Open") { store.open(file) }
            Button("Show in Finder") { store.reveal(file) }
            Button("Copy") { store.copy(file) }
            Divider()
            Button("Remove from Shelf") { store.remove(file) }
        }
        .overlay(alignment: .topTrailing) {
            Button { store.remove(file) } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).padding(2)
            }
            .buttonStyle(.plain)
            .help("Remove from Shelf")
        }
    }
}

// MARK: AirDrop

enum AirDrop {
    static func send(_ items: [URL]) {
        if holdsExternalActions {
            NSLog("MeuDock: AirDrop of %@", items.map { $0.isFileURL ? $0.lastPathComponent : $0.absoluteString }.joined(separator: ", "))
            return
        }
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: items) else {
            DockToast.shared.show(id: "airdrop", kind: .airDrop, symbol: "exclamationmark.triangle.fill", tint: .orange,
                                  title: "AirDrop", message: String(localized: "This couldn't be sent with AirDrop."),
                                  actions: [], duration: 4)
            return
        }
        WidgetPanelController.shared.close()
        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: items)
    }

    /// Finder's AirDrop window, to see who is nearby and receive.
    static func open() {
        WidgetPanelController.shared.close()
        if holdsExternalActions {
            NSLog("MeuDock: open the AirDrop window")
            return
        }
        let app = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app/Contents/Applications/AirDrop.app")
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if error != nil { DispatchQueue.main.async { NSSound.beep() } }
        }
    }
}

struct AirDropFace: View {
    let size: CGFloat

    var body: some View {
        WidgetCard(size: size) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: size * 0.38, weight: .medium))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .faceAction(.openAirDrop)
        .faceAction(.airDropDrop)
    }
}

struct AirDropPanel: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("AirDrop").dockFont(.headline)
            Text("Drop files or links on the widget to send them.")
                .dockFont(.callout)
                .foregroundStyle(.secondary)
            Button("Open the AirDrop Window") { AirDrop.open() }
        }
        .frame(width: 280, alignment: .leading)
    }
}

// MARK: Links

/// The sites of the Links widget.
final class WidgetLinkStore: ObservableObject {
    static let shared = WidgetLinkStore()
    private static let key = "widgetLinks"
    /// How many fit on the face.
    static let faceLimit = 4

    @Published private(set) var links: [DockLink] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(links), forKey: Self.key) }
    }
    private var icons: [String: NSImage] = [:]

    private init() {
        links = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([DockLink].self, from: $0) } ?? []
    }

    /// An address goes in only once; adding it again changes the name.
    func add(_ link: DockLink) {
        if let index = links.firstIndex(where: { $0.address == link.address }) { links[index] = link } else { links.append(link) }
    }

    func remove(_ link: DockLink) { links.removeAll { $0.address == link.address } }

    func move(_ link: DockLink, by offset: Int) {
        guard let from = links.firstIndex(of: link), links.indices.contains(from + offset) else { return }
        links.swapAt(from, from + offset)
    }

    /// A site's icon arrived: remakes the tiles and redraws the face and the panel.
    func iconsChanged() {
        objectWillChange.send()
        icons.removeAll()
    }

    func icon(_ link: DockLink) -> NSImage {
        let key = link.name + "\n" + link.address
        if let image = icons[key] { return image }
        let image = DockItems.icon(for: link)
        icons[key] = image
        return image
    }

    func open(_ address: String) -> Bool {
        guard let url = URL(string: address) else { return false }
        WidgetPanelController.shared.close()
        if holdsExternalActions {
            NSLog("MeuDock: open %@", address)
            return true
        }
        return NSWorkspace.shared.open(url)
    }
}

struct LinksFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = WidgetLinkStore.shared

    var body: some View {
        WidgetCard(size: size) {
            Group {
                if store.links.isEmpty {
                    empty
                } else if vertical {
                    VStack(spacing: size * 0.04) {
                        HStack(spacing: size * 0.04) { icon(0, 0.42); icon(1, 0.42) }
                        if store.links.count > 2 {
                            HStack(spacing: size * 0.04) { icon(2, 0.42); icon(3, 0.42) }
                        }
                    }
                } else {
                    HStack(spacing: size * 0.06) {
                        ForEach(0..<min(store.links.count, WidgetLinkStore.faceLimit), id: \.self) { icon($0, 0.56) }
                        // The "+" is not a face button: the click falls through to the widget and opens the panel.
                        if store.links.count < WidgetLinkStore.faceLimit {
                            Image(systemName: "plus")
                                .font(.system(size: size * 0.2, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: size * 0.4, height: size * 0.56)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .faceAction(.linkDrop)
    }

    private var empty: some View {
        Group {
            if vertical {
                Image(systemName: "link.badge.plus").font(.system(size: size * 0.38, weight: .medium))
            } else {
                FaceFit(String(localized: "Add links"), String(localized: "Links"))
                    .faceFont(size * 0.19, weight: .semibold)
                    .padding(.horizontal, size * 0.1)
            }
        }
        .foregroundStyle(.secondary)
    }

    @ViewBuilder private func icon(_ index: Int, _ factor: CGFloat) -> some View {
        if store.links.indices.contains(index) {
            let link = store.links[index]
            Image(nsImage: store.icon(link))
                .resizable()
                .frame(width: size * factor, height: size * factor)
                .faceAction(.openLink(link.address))
        } else {
            Color.clear.frame(width: size * factor, height: size * factor)
        }
    }
}

struct LinksPanel: View {
    @ObservedObject private var store = WidgetLinkStore.shared
    @State private var address = ""
    @State private var name = ""
    @State private var invalid = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Links").dockFont(.headline)
            if store.links.isEmpty {
                Text("Type an address below or drag a link from your browser onto the widget.")
                    .dockFont(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if store.links.count > 7 {
                ScrollView { list }.frame(height: 270)
            } else {
                list
            }
            Divider()
            TextField("Address (e.g. example.com)", text: $address)
                .textFieldStyle(.roundedBorder)
                .onSubmit(add)
            HStack {
                TextField("Name (optional)", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                Button("Add", action: add).disabled(address.isEmpty)
            }
            if invalid {
                Text("That address isn't valid.").dockFont(.caption).foregroundStyle(.orange)
            }
        }
        .frame(width: 320)
    }

    private var list: some View {
        VStack(spacing: 4) {
            ForEach(store.links, id: \.address) { link in row(link) }
        }
    }

    private func row(_ link: DockLink) -> some View {
        HStack(spacing: 8) {
            Button { _ = store.open(link.address) } label: {
                HStack(spacing: 8) {
                    Image(nsImage: store.icon(link)).resizable().frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(link.name).dockFont(.callout).lineLimit(1)
                        Text(link.address).dockFont(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            small("chevron.up", String(localized: "Move up"), off: link == store.links.first) { store.move(link, by: -1) }
            small("chevron.down", String(localized: "Move down"), off: link == store.links.last) { store.move(link, by: 1) }
            small("trash", String(localized: "Remove"), off: false) { store.remove(link) }
        }
    }

    private func small(_ symbol: String, _ help: String, off: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 18, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .disabled(off)
        .opacity(off ? 0.3 : 1)
        .help(help)
    }

    private func add() {
        guard let valid = DockItems.address(from: address) else {
            invalid = !address.isEmpty
            return
        }
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        store.add(DockLink(name: typed.isEmpty ? DockItems.name(forAddress: valid) : typed, address: valid))
        address = ""
        name = ""
        invalid = false
    }
}

// MARK: Shortcuts app shortcuts

/// Runs shortcuts through `/usr/bin/shortcuts`; each copy of the widget keeps its own.
final class ShortcutStore: ObservableObject {
    static let shared = ShortcutStore()
    private static let key = "widgetShortcuts"

    @Published private var chosen = UserDefaults.standard.dictionary(forKey: ShortcutStore.key) as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(chosen, forKey: Self.key) }
    }
    /// The user's shortcuts; nil while the list hasn't arrived.
    @Published private(set) var names: [String]?
    @Published private(set) var failure: String?
    @Published private var running: [String: Process] = [:]

    /// Only with `MEUDOCK_DEBUG`: swaps the program, to test without running a real shortcut.
    static var tool: URL {
        let environment = ProcessInfo.processInfo.environment
        let fake = environment["MEUDOCK_DEBUG"] != nil ? environment["MEUDOCK_SHORTCUTS"] : nil
        return URL(fileURLWithPath: fake ?? "/usr/bin/shortcuts")
    }

    func name(for widget: DockWidget) -> String? { chosen[widget.id] }
    func isRunning(_ widget: DockWidget) -> Bool { running[widget.id] != nil }

    func choose(_ name: String?, for widget: DockWidget) { chosen[widget.id] = name }

    func copyChoice(from old: DockWidget, to new: DockWidget) { chosen[new.id] = chosen[old.id] }

    func loadNames() {
        failure = nil
        let tool = Self.tool
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let process = Process()
            let pipe = Pipe()
            process.executableURL = tool
            process.arguments = ["list"]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            var output = ""
            var ok = false
            if (try? process.run()) != nil {
                output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                ok = process.terminationStatus == 0
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.names = output.split(separator: "\n").map(String.init)
                    .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                if !ok { self.failure = String(localized: "Couldn't read your shortcuts.") }
            }
        }
    }

    /// One click runs; another, while it runs, stops it (a shortcut can stay waiting forever).
    func run(_ widget: DockWidget) -> Bool {
        if let process = running[widget.id] {
            running[widget.id] = nil
            process.terminate()
            return true
        }
        guard let name = chosen[widget.id] else { return false }
        let process = Process()
        let errors = Pipe()
        process.executableURL = Self.tool
        // The "--" keeps a shortcut named "-something" from being read as an option.
        process.arguments = ["run", "--", name]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        let id = widget.id
        do { try process.run() } catch {
            report(name, error.localizedDescription)
            return true
        }
        running[id] = process
        // Read the error to the end before waiting: a chatty shortcut doesn't hang on a full pipe.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let data = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            DispatchQueue.main.async {
                // One stopped by the user has already left the list: nothing to report.
                guard let self, self.running[id] === process else { return }
                self.running[id] = nil
                if process.terminationStatus == 0 {
                    DockToast.shared.show(id: "shortcut", kind: .shortcutRunner, symbol: "checkmark.circle.fill", tint: .dockAccent,
                                          title: String(localized: "Shortcut finished"), message: name, actions: [], duration: 2)
                } else {
                    let line = String(decoding: data, as: UTF8.self).split(separator: "\n").first.map(String.init)
                    self.report(name, line)
                }
            }
        }
        return true
    }

    private func report(_ name: String, _ detail: String?) {
        DockToast.shared.show(id: "shortcut", kind: .shortcutRunner, symbol: "exclamationmark.triangle.fill", tint: .orange,
                              title: String(localized: "The \u{201C}\(name)\u{201D} shortcut failed."), message: detail ?? "",
                              actions: [], duration: 6)
    }
}

struct ShortcutFace: View {
    let widget: DockWidget
    let size: CGFloat
    @ObservedObject private var store = ShortcutStore.shared

    var body: some View {
        let name = store.name(for: widget)
        let running = store.isRunning(widget)
        WidgetCard(size: size) {
            VStack(spacing: size * 0.06) {
                Image(systemName: running ? "stop.circle" : "wand.and.stars")
                    .font(.system(size: size * (name == nil ? 0.38 : 0.32), weight: .medium))
                if let name {
                    Text(name)
                        .faceFont(size * 0.14, weight: .medium)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, size * 0.06)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // With no shortcut chosen, the click falls through to the widget and opens the list. While running, the
        // click stops it even if the choice was removed midway.
        .modifier(ShortcutButton(widget: widget, active: name != nil || running))
    }
}

private struct ShortcutButton: ViewModifier {
    let widget: DockWidget
    let active: Bool

    func body(content: Content) -> some View {
        if active { content.faceAction(.runShortcut(widget)) } else { content }
    }
}

struct ShortcutPanel: View {
    let widget: DockWidget
    @ObservedObject private var store = ShortcutStore.shared
    @State private var query = ""

    private var found: [String] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return (store.names ?? []).filter {
            needle.isEmpty || $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Run a Shortcut").dockFont(.headline)
            if let name = store.name(for: widget) {
                HStack {
                    Text("Chosen: \(name)").dockFont(.callout).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button(String(localized: "Remove (widget folder)", defaultValue: "Remove")) { store.choose(nil, for: widget) }
                }
            }
            TextField("Search shortcuts", text: $query)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if let first = found.first { pick(first) } }
            if let failure = store.failure {
                Text(failure).dockFont(.callout).foregroundStyle(.orange)
            } else if store.names == nil {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 80)
            } else if found.isEmpty {
                Text(store.names?.isEmpty == true ? String(localized: "You don't have any shortcuts in the Shortcuts app yet.") : String(localized: "Nothing found."))
                    .dockFont(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(found, id: \.self) { row($0) }
                    }
                }
                .frame(height: min(CGFloat(found.count) * 26, 260))
            }
            Button("Open the Shortcuts App") {
                WidgetPanelController.shared.close()
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Shortcuts.app"))
            }
        }
        .frame(width: 280)
        .onAppear { store.loadNames() }
    }

    private func row(_ name: String) -> some View {
        Button { pick(name) } label: {
            HStack {
                Text(name).lineLimit(1)
                Spacer(minLength: 0)
                if store.name(for: widget) == name { Image(systemName: "checkmark") }
            }
            .dockFont(.callout)
            .frame(height: 26)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pick(_ name: String) {
        store.choose(name, for: widget)
        WidgetPanelController.shared.close()
    }
}
