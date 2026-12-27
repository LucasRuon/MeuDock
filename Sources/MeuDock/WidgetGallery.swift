import AppKit
import SwiftUI

// The widget gallery (F10.6.1.1), in the Widgets pane of Settings: space in the dock, search, categories,
// app group, folder shortcuts and one card per widget.

enum GalleryCategory: String, CaseIterable, Identifiable {
    case time, timers, calendar, daily, people, audio, controls, capture, tools, weather, system, files, clipboard, developer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .time: return String(localized: "Time")
        case .timers: return String(localized: "Timers")
        case .calendar: return String(localized: "Calendar")
        case .daily: return String(localized: "Everyday")
        case .people: return String(localized: "People")
        case .audio: return String(localized: "Music & Sound")
        case .controls: return String(localized: "Controls")
        case .capture: return String(localized: "Capture")
        case .tools: return String(localized: "Tools")
        case .weather: return String(localized: "Weather")
        case .system: return String(localized: "System & Terminal")
        case .files: return String(localized: "Files and Shortcuts")
        case .clipboard: return String(localized: "Clipboard")
        case .developer: return String(localized: "Developer")
        }
    }

    var kinds: [DockWidgetKind] {
        switch self {
        case .time: return [.clock]
        case .timers: return [.timers]
        case .calendar: return [.calendar, .reminders, .nextMeeting]
        case .daily: return [.water, .quickNote]
        case .people: return [.contacts, .mailUnread]
        case .audio: return [.music, .sound]
        case .controls: return [.toggles, .keepAwake, .appSwitcher]
        case .capture: return [.screenshot, .voiceMemo]
        case .tools: return [.colorPicker, .converter, .emoji, .webSearch, .fileSearch]
        case .weather: return [.weather]
        case .system: return [.pulseRings, .pulseCPU, .pulseMemory, .pulseNetwork, .pulseBattery, .pulseStorage, .terminal]
        case .files: return [.fileShelf, .recentFiles, .airDrop, .links, .shortcutRunner]
        case .clipboard: return [.clipboard]
        case .developer: return [.githubContributions, .githubActions, .agents, .aiUsage]
        }
    }

    /// One card per face of each widget in the category.
    var items: [DockWidget] { kinds.flatMap(WidgetGalleryView.faces) }
}

/// What is in the search, the category and the gallery tab.
final class GalleryState: ObservableObject {
    static let shared = GalleryState()
    @Published var query = ""
    /// nil means all.
    @Published var category: GalleryCategory?
    @Published var showsCustom = false
}

struct WidgetGalleryView: View {
    @ObservedObject private var state = GalleryState.shared
    @ObservedObject private var store = DockWidgetStore.shared
    @ObservedObject private var dock = DockStore.shared
    @ObservedObject private var settings = DockSettings.shared
    @ObservedObject private var custom = CustomWidgetCenter.shared
    @ObservedObject private var editor = WidgetEditorRequest.shared

    private static let cardColumns = [GridItem(.adaptive(minimum: 140), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            spaceMeter
            Picker("", selection: $state.showsCustom) {
                Text("Built-in (\(builtIn.count))").tag(false)
                Text("Your widgets (\(customKinds.count))").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            searchField
            if state.showsCustom { customWidgets } else { included }
        }
        .onAppear { custom.rescan() }
        .sheet(item: $editor.draft) { draft in
            WidgetEditorView(draft: draft) { editor.draft = nil }
        }
    }

    // MARK: Space in the dock

    private var spaceMeter: some View {
        let usage = NSScreen.main.map { DockFit.usage(entries: dock.entries, screen: $0) } ?? (fraction: 0, more: 0)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Dock space").font(.headline)
                Spacer()
                Text(usage.fraction, format: .percent.precision(.fractionLength(0))).foregroundStyle(.secondary)
            }
            ProgressView(value: min(usage.fraction, 1))
                .tint(usage.fraction > 1 ? .orange : .accentColor)
            Group {
                if usage.fraction <= 1 { Text("Room for about \(usage.more) more icons on this screen.") }
                else if settings.shrinkToFit { Text("It doesn't fit at the chosen size: the icons shrink.") }
                else { Text("The dock goes past the edge of the screen.") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(GalleryTile())
    }

    // MARK: Search and categories

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search widgets", text: $state.query)
                .textFieldStyle(.plain)
            if !state.query.isEmpty {
                Button { state.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background(GalleryTile())
    }

    private var query: String { state.query.trimmingCharacters(in: .whitespaces) }

    private func found(_ text: String) -> Bool {
        query.isEmpty || text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    private func matches(_ widget: DockWidget) -> Bool { found(widget.title) || found(widget.summary) }

    /// All the faces of a widget, the first one in front.
    static func faces(_ kind: DockWidgetKind) -> [DockWidget] {
        [DockWidget(kind)] + WidgetStyle.allCases.filter { $0.kind == kind }.map { DockWidget($0) }
    }

    private var builtIn: [DockWidget] { DockWidgetKind.builtIn.flatMap(Self.faces) }

    private var chips: some View {
        ChipFlow(spacing: 6) {
            chip(nil, String(localized: "All (widgets)", defaultValue: "All"), builtIn.count)
            ForEach(GalleryCategory.allCases) { chip($0, $0.title, $0.items.count) }
        }
    }

    private func chip(_ category: GalleryCategory?, _ title: String, _ count: Int) -> some View {
        let selected = state.category == category
        return Button { state.category = category } label: {
            HStack(spacing: 4) {
                Text(title)
                Text(verbatim: "\(count)").foregroundStyle(selected ? Color.white.opacity(0.8) : .secondary)
            }
            .font(.callout)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .foregroundStyle(selected ? .white : .primary)
            .background(Capsule().fill(selected ? Color.accentColor : Color.primary.opacity(0.07)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: Included

    @ViewBuilder private var included: some View {
        chips
        let groups = (state.category.map { [$0] } ?? GalleryCategory.allCases)
            .map { (category: $0, widgets: $0.items.filter(matches)) }
            .filter { !$0.widgets.isEmpty }
        let folders = state.category == nil ? GalleryFolder.all.filter { found($0.name) || found(String(localized: "Folders")) } : []
        let showsGroup = state.category == nil && found(String(localized: "New app group"))
        if showsGroup {
            section(String(localized: "Apps")) { newGroupCard }
        }
        if !folders.isEmpty {
            section(String(localized: "Folders")) {
                LazyVGrid(columns: Self.cardColumns, spacing: 8) {
                    ForEach(folders, id: \.url) { folderCard($0) }
                    moreFoldersCard
                }
                Text("Drag a folder along the dock to move it, even next to the apps.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        ForEach(groups, id: \.category) { group in
            section(group.category.title) { grid(group.widgets) }
        }
        if groups.isEmpty && folders.isEmpty && !showsGroup { nothing }
    }

    private var nothing: some View {
        Text("Nothing found.").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 20)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func grid(_ widgets: [DockWidget]) -> some View {
        LazyVGrid(columns: Self.cardColumns, spacing: 10) {
            ForEach(widgets) { card($0) }
        }
    }

    private func card(_ widget: DockWidget) -> some View {
        let copies = store.count(of: widget)
        let added = copies > 0
        let error = widget.kind.customID.flatMap { CustomWidgetLibrary.widget($0)?.error }
        return Button { store.toggle(widget) } label: {
            VStack(spacing: 8) {
                // The face controls (play, pause) don't respond on the card.
                DockWidgetFace(widget: widget, size: min(46, 120 / max(widget.span, 1)))
                    .allowsHitTesting(false)
                    .environment(\.isGalleryFace, true)
                    .frame(height: 48)
                HStack(spacing: 4) {
                    Text(widget.title).font(.callout).lineLimit(1).minimumScaleFactor(0.8)
                    if added { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                }
                if let error {
                    Text(error).font(.caption2).foregroundStyle(.orange).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 80)
            .padding(10)
            .background(GalleryTile(selected: added))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(widget.summary)
        .accessibilityLabel(widget.title)
        .accessibilityValue(added ? Text("On the dock") : Text("Not in the dock"))
        .overlay(alignment: .topTrailing) {
            if added, widget.allowsCopies {
                Button { store.addCopy(widget) } label: {
                    HStack(spacing: 3) {
                        if copies > 1 { Text(verbatim: "\(copies)") }
                        Image(systemName: "plus.circle.fill")
                    }
                    .font(.callout)
                    .padding(6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Add another copy")
            }
        }
    }

    // MARK: Apps and folders

    private var newGroupCard: some View {
        Button {
            AppDelegate.shared?.openGroup(dock.addGroup())
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 22))
                    .frame(width: 40, height: 40)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.08)))
                VStack(alignment: .leading, spacing: 2) {
                    Text("New app group").font(.callout.weight(.semibold))
                    Text("Several apps in a single icon; you pick the apps and the name.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "plus.circle.fill").foregroundStyle(.secondary)
            }
            .padding(12)
            .background(GalleryTile())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func folderCard(_ folder: GalleryFolder) -> some View {
        let added = DockStore.contains(dock.folders, folder.url) || dock.isPinned(folder.url)
        return Button {
            if added { dock.remove(folder.url) } else { dock.addFolder(folder.url) }
        } label: {
            folderLabel(folder.name, image: NSWorkspace.shared.icon(forFile: folder.url.path),
                        mark: added ? "checkmark.circle.fill" : "plus.circle.fill", selected: added)
        }
        .buttonStyle(.plain)
        .help(folder.url.path)
        .accessibilityValue(added ? Text("On the dock") : Text("Not in the dock"))
    }

    private var moreFoldersCard: some View {
        Button {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = true
            panel.prompt = String(localized: "Add")
            guard panel.runModal() == .OK else { return }
            for url in panel.urls where !dock.isPinned(url) { dock.addFolder(url) }
        } label: {
            folderLabel(String(localized: "More folders…"), image: nil, mark: nil, selected: false)
        }
        .buttonStyle(.plain)
    }

    private func folderLabel(_ name: String, image: NSImage?, mark: String?, selected: Bool) -> some View {
        HStack(spacing: 8) {
            if let image {
                Image(nsImage: image).resizable().frame(width: 24, height: 24)
            } else {
                Image(systemName: "folder.badge.plus").frame(width: 24, height: 24)
            }
            Text(name).font(.callout).lineLimit(1)
            Spacer(minLength: 0)
            if let mark {
                Image(systemName: mark).foregroundStyle(selected ? Color.green : .secondary)
            }
        }
        .padding(8)
        .background(GalleryTile(selected: selected))
        .contentShape(Rectangle())
    }

    // MARK: The user's

    private var customKinds: [DockWidgetKind] { CustomWidgetLibrary.widgets.map { .custom($0.id) } }

    @ViewBuilder private var customWidgets: some View {
        let widgets = customKinds.map { DockWidget($0) }.filter(matches)
        Button { editor.draft = WidgetDraft(.command) } label: {
            Label("New widget…", systemImage: "plus")
        }
        .buttonStyle(.borderedProminent)
        if customKinds.isEmpty {
            Text("No widgets of yours yet: create one, install the examples or add a folder with widget.json.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else if widgets.isEmpty {
            nothing
        } else {
            grid(widgets)
        }
        HStack {
            Button("Install examples") {
                CustomWidgetLibrary.installExamples()
                custom.rescan()
            }
            Button("Open widgets folder") {
                try? FileManager.default.createDirectory(at: CustomWidgetLibrary.directory, withIntermediateDirectories: true)
                NSWorkspace.shared.open(CustomWidgetLibrary.directory)
            }
            Button("Reload") { custom.rescan() }
        }
        MeuDockCommandSection()
    }
}

/// Folder shortcuts offered ready-made.
struct GalleryFolder {
    let url: URL

    var name: String { FileManager.default.displayName(atPath: url.path) }

    static var all: [GalleryFolder] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Downloads", "Documents", "Desktop", "Pictures", "Movies", "Music"]
            .map { GalleryFolder(url: home.appendingPathComponent($0, isDirectory: true)) } + [GalleryFolder(url: home)]
    }
}

private struct GalleryTile: View {
    var selected = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        shape.fill(Color.primary.opacity(0.05))
            .overlay(shape.strokeBorder(Color.primary.opacity(selected ? 0.45 : 0.08), lineWidth: selected ? 1.5 : 0.5))
    }
}

/// Chips side by side, wrapping when they don't fit.
private struct ChipFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let frames = arrange(subviews, width: width)
        return CGSize(width: proposal.width ?? frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, arrange(subviews, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        return subviews.map { view in
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += row + spacing; row = 0 }
            let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
            x += size.width + spacing
            row = max(row, size.height)
            return frame
        }
    }
}
