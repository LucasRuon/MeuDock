import AppKit
import Combine
import SwiftUI

// MARK: Settings

/// Web search engines. The addresses are each site's public search ones.
enum SearchEngine: String, CaseIterable, Identifiable {
    case google, duckDuckGo, bing, brave, perplexity, chatGPT

    var id: String { rawValue }

    var title: String {
        switch self {
        case .google: return "Google"
        case .duckDuckGo: return "DuckDuckGo"
        case .bing: return "Bing"
        case .brave: return "Brave"
        case .perplexity: return "Perplexity"
        case .chatGPT: return "ChatGPT"
        }
    }

    func url(for text: String) -> URL? {
        let base: String
        switch self {
        case .google: base = "https://www.google.com/search"
        case .duckDuckGo: base = "https://duckduckgo.com/"
        case .bing: base = "https://www.bing.com/search"
        case .brave: base = "https://search.brave.com/search"
        case .perplexity: base = "https://www.perplexity.ai/search"
        case .chatGPT: base = "https://chatgpt.com/"
        }
        var components = URLComponents(string: base)
        components?.queryItems = [URLQueryItem(name: "q", value: text)]
        return components?.url
    }
}

enum FileSearchScope: String, CaseIterable, Identifiable {
    case home, computer

    var id: String { rawValue }
    var title: String { self == .home ? String(localized: "Home folder") : String(localized: "Whole Mac") }
    var scopes: [Any] { self == .home ? [NSMetadataQueryUserHomeScope] : [NSMetadataQueryLocalComputerScope] }
}

final class SearchSettings: ObservableObject {
    static let shared = SearchSettings()
    private let store = UserDefaults.standard

    @Published var engine: SearchEngine { didSet { store.set(engine.rawValue, forKey: "webSearchEngine") } }
    @Published var keepRecent: Bool {
        didSet {
            store.set(keepRecent, forKey: "webSearchKeepRecent")
            if !keepRecent { recentSearches = [] }
        }
    }
    @Published var recentSearches: [String] { didSet { store.set(recentSearches, forKey: "webSearchRecent") } }
    @Published var fileScope: FileSearchScope {
        didSet { store.set(fileScope.rawValue, forKey: "fileSearchScope"); FileSearchStore.shared.refresh() }
    }
    @Published var recentFolder: String {
        didSet { store.set(recentFolder, forKey: "recentFilesFolder"); RecentFilesStore.shared.folderChanged() }
    }
    @Published var recentCount: Int { didSet { store.set(recentCount, forKey: "recentFilesCount"); RecentFilesStore.shared.reload() } }

    static let recentCounts = [8, 12, 16, 24, 32]
    static let defaultFolder = (NSHomeDirectory() as NSString).appendingPathComponent("Downloads")

    private init() {
        store.register(defaults: [
            "webSearchEngine": SearchEngine.google.rawValue,
            "webSearchKeepRecent": true,
            "fileSearchScope": FileSearchScope.home.rawValue,
            "recentFilesFolder": Self.defaultFolder,
            "recentFilesCount": 12,
        ])
        engine = SearchEngine(rawValue: store.string(forKey: "webSearchEngine") ?? "") ?? .google
        keepRecent = store.bool(forKey: "webSearchKeepRecent")
        recentSearches = store.stringArray(forKey: "webSearchRecent") ?? []
        fileScope = FileSearchScope(rawValue: store.string(forKey: "fileSearchScope") ?? "") ?? .home
        recentFolder = store.string(forKey: "recentFilesFolder") ?? Self.defaultFolder
        recentCount = store.integer(forKey: "recentFilesCount")
    }

    func remember(_ text: String) {
        guard keepRecent else { return }
        var list = recentSearches.filter { $0.caseInsensitiveCompare(text) != .orderedSame }
        list.insert(text, at: 0)
        recentSearches = Array(list.prefix(12))
    }
}

/// Keys common to the search panels: Return with an IME (marked text) doesn't count as choosing.
enum PanelKeys {
    static func isReturn(_ event: NSEvent) -> Bool {
        guard event.keyCode == 36 || event.keyCode == 76 else { return false }
        if let editor = event.window?.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        return true
    }
    static let up: UInt16 = 126
    static let down: UInt16 = 125
    static let tab: UInt16 = 48
}

/// Capsule search field, the same in the search panels.
struct PanelSearchField: View {
    let prompt: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .dockFont(.title3)
                .focused(focus)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .help("Clear search")
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
    }
}

/// Result row highlighted when chosen with the arrow keys.
struct PanelRow<Content: View>: View {
    let selected: Bool
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Color.dockAccent.opacity(0.25) : Color.clear)
            )
            .contentShape(Rectangle())
    }
}

// MARK: Web search

/// The field drawn on wide search faces (the real field is in the panel).
private struct SearchFieldFace: View {
    let size: CGFloat
    let prompt: String
    var trailing: String?

    var body: some View {
        HStack(spacing: size * 0.08) {
            Image(systemName: "magnifyingglass").font(.system(size: size * 0.22, weight: .semibold))
            FaceFit(prompt, String(localized: "Search")).faceFont(size * 0.18, weight: .medium)
            Spacer(minLength: 0)
            if let trailing, !FaceText.isCompact(size) {
                Text(trailing).faceFont(size * 0.14, weight: .semibold).foregroundStyle(Color.dockAccent)
            }
        }
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, size * 0.16)
        .frame(height: size * 0.56)
        .background(Capsule().fill(Color.primary.opacity(0.09)))
        .padding(.horizontal, size * 0.14)
    }
}

struct WebSearchFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var settings = SearchSettings.shared

    var body: some View {
        WidgetCard(size: size) {
            if vertical {
                icon
            } else {
                SearchFieldFace(size: size, prompt: String(localized: "Search the web"), trailing: settings.engine.title)
                    .frame(width: size * DockWidgetKind.webSearch.span, height: size)
            }
        }
    }

    private var icon: some View {
        ZStack {
                Image(systemName: "globe")
                    .font(.system(size: size * 0.42, weight: .light))
                    .foregroundStyle(.secondary)
                Image(systemName: "magnifyingglass")
                    .font(.system(size: size * 0.26, weight: .bold))
                    .foregroundStyle(Color.dockAccent)
                    .padding(size * 0.05)
                    .background(Circle().fill(.background.opacity(0.9)))
                    .offset(x: size * 0.18, y: size * 0.18)
            }
        .frame(width: size, height: size)
    }
}

/// One action in the web search panel's list.
enum WebRow: Hashable {
    case search(String, SearchEngine)
    case site(URL)
    case recent(String)
}

final class WebSearchModel: ObservableObject {
    static let shared = WebSearchModel()
    @Published var query = "" { didSet { selected = 0 } }
    @Published var selected = 0

    var rows: [WebRow] {
        let settings = SearchSettings.shared
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var rows: [WebRow] = []
        if !text.isEmpty {
            if let site = Self.siteURL(text) { rows.append(.site(site)) }
            rows.append(.search(text, settings.engine))
        }
        let needle = ClipboardPanel.fold(text)
        let recents = settings.recentSearches.filter {
            needle.isEmpty || (ClipboardPanel.fold($0).contains(needle) && $0.caseInsensitiveCompare(text) != .orderedSame)
        }
        rows += recents.prefix(8).map { .recent($0) }
        return rows
    }

    /// Address typed directly (with or without http): no spaces, with a domain of at least two parts.
    static func siteURL(_ text: String) -> URL? {
        guard !text.contains(" ") else { return nil }
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return URL(string: text) }
        let host = text.split(separator: "/").first.map(String.init) ?? text
        let parts = host.split(separator: ".")
        guard parts.count >= 2, let tld = parts.last, tld.count >= 2, tld.allSatisfy(\.isLetter),
              host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == ":" }) else { return nil }
        return URL(string: "https://" + text)
    }

    func perform(_ row: WebRow) {
        let settings = SearchSettings.shared
        switch row {
        case .search(let text, let engine):
            guard let url = engine.url(for: text) else { return }
            settings.remember(text)
            open(url)
        case .site(let url):
            open(url)
        case .recent(let text):
            guard let url = settings.engine.url(for: text) else { return }
            settings.remember(text)
            open(url)
        }
    }

    private func open(_ url: URL) {
        WidgetPanelController.shared.close()
        query = ""
        NSWorkspace.shared.open(url)
    }

    /// Arrows choose the row, Tab switches the engine, Return opens.
    func handle(_ event: NSEvent) -> Bool {
        let rows = rows
        if PanelKeys.isReturn(event) {
            if rows.indices.contains(selected) { perform(rows[selected]) }
            return true
        }
        switch event.keyCode {
        case PanelKeys.down:
            if !rows.isEmpty { selected = min(selected + 1, rows.count - 1) }
            return true
        case PanelKeys.up:
            selected = max(selected - 1, 0)
            return true
        case PanelKeys.tab:
            let all = SearchEngine.allCases
            let index = all.firstIndex(of: SearchSettings.shared.engine) ?? 0
            let step = event.modifierFlags.contains(.shift) ? all.count - 1 : 1
            SearchSettings.shared.engine = all[(index + step) % all.count]
            objectWillChange.send()
            return true
        default:
            return false
        }
    }
}

struct WebSearchPanel: View {
    @ObservedObject private var model = WebSearchModel.shared
    @ObservedObject private var settings = SearchSettings.shared
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "globe").font(.title3).foregroundStyle(.secondary)
                PanelTitle(fallback: String(localized: "Web search"))
                Spacer()
                Menu {
                    Toggle("Keep recent searches", isOn: $settings.keepRecent)
                    Button("Clear recent searches") { settings.recentSearches = [] }
                        .disabled(settings.recentSearches.isEmpty)
                    Divider()
                    Button("Search settings…") {
                        WidgetPanelController.shared.close()
                        AppDelegate.shared?.showSettings(.search)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                PanelCloseButton()
            }
            PanelSearchField(prompt: String(localized: "Search the web"), text: $model.query, focus: $focused)
            HStack(spacing: 6) {
                ForEach(SearchEngine.allCases) { engine in
                    let on = settings.engine == engine
                    Button {
                        settings.engine = engine
                        focused = true
                    } label: {
                        Text(engine.title)
                            .dockFont(.caption.weight(.medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(on ? Color.dockAccent.opacity(0.85) : Color.primary.opacity(0.07)))
                            .foregroundStyle(on ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            rowsList
            Text("Return opens · ↑↓ choose · Tab switches engine")
                .dockFont(.caption2)
                .foregroundStyle(.tertiary)
        }
        .frame(width: 460)
        .onAppear {
            WidgetPanelController.shared.keyHandler = { WebSearchModel.shared.handle($0) }
            DispatchQueue.main.async { focused = true }
        }
    }

    @ViewBuilder private var rowsList: some View {
        let rows = model.rows
        if rows.isEmpty {
            Text(settings.keepRecent ? "Type to search. Recent searches show up here." : "Type to search.")
                .dockFont(.callout)
                .foregroundStyle(.secondary)
                .padding(.vertical, 6)
        } else {
            VStack(spacing: 2) {
                if case .recent = rows.first {
                    Text("Recent").dockFont(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(Array(rows.enumerated()), id: \.element) { index, row in
                    Button { model.perform(row) } label: {
                        PanelRow(selected: index == model.selected) { label(row) }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if case .recent(let text) = row {
                            Button("Remove from recents") { settings.recentSearches.removeAll { $0 == text } }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func label(_ row: WebRow) -> some View {
        switch row {
        case .search(let text, let engine):
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").frame(width: 20).foregroundStyle(Color.dockAccent)
                (Text("Search \u{201C}") + Text(text).bold() + Text("\u{201D} on \(engine.title)")).lineLimit(1)
            }
        case .site(let url):
            HStack(spacing: 8) {
                Image(systemName: "safari").frame(width: 20).foregroundStyle(Color.dockAccent)
                Text("Open ") + Text(url.host ?? url.absoluteString).bold()
            }
        case .recent(let text):
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath").frame(width: 20).foregroundStyle(.secondary)
                Text(text).lineLimit(1)
            }
        }
    }
}

// MARK: File search (Spotlight)

enum FileFilter: String, CaseIterable, Identifiable {
    case all, folders, documents, images, pdf, apps

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return String(localized: "All")
        case .folders: return String(localized: "Folders")
        case .documents: return String(localized: "Documents")
        case .images: return String(localized: "Images")
        case .pdf: return "PDF"
        case .apps: return String(localized: "Apps")
        }
    }

    /// Types (UTI) that are included, checked against Spotlight's type tree.
    var types: [String] {
        switch self {
        case .all: return []
        case .folders: return ["public.folder"]
        case .documents: return ["public.text", "public.composite-content", "public.presentation", "public.spreadsheet", "com.adobe.pdf"]
        case .images: return ["public.image"]
        case .pdf: return ["com.adobe.pdf"]
        case .apps: return ["com.apple.application-bundle"]
        }
    }
}

struct FileHit: Identifiable, Equatable {
    let url: URL
    let name: String
    let date: Date?
    let isFolder: Bool
    var id: String { url.path }
    var folder: String { (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath }
}

final class FileSearchStore: NSObject, ObservableObject {
    static let shared = FileSearchStore()

    @Published private(set) var hits: [FileHit] = []
    @Published private(set) var searching = false
    @Published var selected = 0
    @Published var query = "" { didSet { if query != oldValue { schedule() } } }
    @Published var filter: FileFilter = .all { didSet { if filter != oldValue { schedule(delay: 0) } } }

    private var metadataQuery: NSMetadataQuery?
    private var observers: [NSObjectProtocol] = []
    private var pending: DispatchWorkItem?
    private static let maxRead = 500
    private static let maxShown = 60

    func refresh() { schedule(delay: 0) }

    private func schedule(delay: Double = 0.18) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.run() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private var words: [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Name contains each word; with no words, the files used in the last two weeks.
    private func run() {
        stop()
        selected = 0
        var parts: [NSPredicate] = words.map { word in
            NSCompoundPredicate(orPredicateWithSubpredicates: [
                NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemDisplayNameKey, word),
                NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, word),
            ])
        }
        if parts.isEmpty {
            parts.append(NSPredicate(format: "%K >= %@", "kMDItemLastUsedDate", Date().addingTimeInterval(-14 * 86400) as NSDate))
        }
        if !filter.types.isEmpty {
            let types = filter.types.map { NSPredicate(format: "%K == %@", "kMDItemContentTypeTree", $0) }
            parts.append(types.count == 1 ? types[0] : NSCompoundPredicate(orPredicateWithSubpredicates: types))
        }
        let query = NSMetadataQuery()
        // Spotlight refuses (and crashes the app on) an AND or OR with a single predicate inside.
        query.predicate = parts.count == 1 ? parts[0] : NSCompoundPredicate(andPredicateWithSubpredicates: parts)
        query.searchScopes = SearchSettings.shared.fileScope.scopes
        query.sortDescriptors = [NSSortDescriptor(key: "kMDItemLastUsedDate", ascending: false)]
        query.notificationBatchingInterval = 0.25
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: query, queue: .main) { [weak self] _ in
            self?.collect(finished: true)
        })
        observers.append(center.addObserver(forName: .NSMetadataQueryDidUpdate, object: query, queue: .main) { [weak self] _ in
            self?.collect(finished: false)
        })
        observers.append(center.addObserver(forName: .NSMetadataQueryGatheringProgress, object: query, queue: .main) { [weak self] _ in
            self?.collect(finished: false)
        })
        metadataQuery = query
        searching = true
        if !query.start() {
            searching = false
            hits = []
        }
    }

    func stop() {
        pending?.cancel()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        metadataQuery?.stop()
        metadataQuery = nil
        searching = false
    }

    private func collect(finished: Bool) {
        guard let query = metadataQuery else { return }
        query.disableUpdates()
        defer { query.enableUpdates() }
        let home = NSHomeDirectory()
        var found: [FileHit] = []
        for index in 0..<min(query.resultCount, Self.maxRead) {
            guard let item = query.result(at: index) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                  !Self.excluded(path, home: home) else { continue }
            let types = item.value(forAttribute: "kMDItemContentTypeTree") as? [String] ?? []
            let name = item.value(forAttribute: NSMetadataItemDisplayNameKey) as? String ?? (path as NSString).lastPathComponent
            let date = item.value(forAttribute: "kMDItemLastUsedDate") as? Date
                ?? item.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date
            found.append(FileHit(url: URL(fileURLWithPath: path), name: name, date: date,
                                 isFolder: types.contains("public.folder") && !types.contains("com.apple.package")))
        }
        hits = Array(rank(found).prefix(Self.maxShown))
        selected = min(selected, max(hits.count - 1, 0))
        if finished { searching = false }
    }

    /// Names starting with the query come first; the rest stay in last-used order.
    private func rank(_ hits: [FileHit]) -> [FileHit] {
        guard let first = words.first.map(ClipboardPanel.fold) else { return hits }
        let whole = ClipboardPanel.fold(query.trimmingCharacters(in: .whitespaces))
        func score(_ hit: FileHit) -> Int {
            let name = ClipboardPanel.fold(hit.name)
            if name == whole || (name as NSString).deletingPathExtension == whole { return 3 }
            if name.hasPrefix(first) { return 2 }
            if name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(first) }) { return 1 }
            return 0
        }
        return hits.enumerated()
            .sorted { lhs, rhs in
                let (a, b) = (score(lhs.element), score(rhs.element))
                return a != b ? a > b : lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// Left out: hidden items, the home folder's Library and the system folders.
    private static func excluded(_ path: String, home: String) -> Bool {
        if path.hasPrefix(home + "/Library/") || path.hasPrefix("/System/") || path.hasPrefix("/private/")
            || path.hasPrefix("/Library/") || path.hasPrefix("/usr/") || path.hasPrefix("/opt/") { return true }
        return path.split(separator: "/").contains { $0.hasPrefix(".") }
    }

    // MARK: Actions

    func open(_ hit: FileHit) {
        WidgetPanelController.shared.close()
        NSWorkspace.shared.open(hit.url)
    }

    func reveal(_ hit: FileHit) {
        WidgetPanelController.shared.close()
        NSWorkspace.shared.activateFileViewerSelecting([hit.url])
    }

    func showAllInFinder() {
        WidgetPanelController.shared.close()
        NSWorkspace.shared.showSearchResults(forQueryString: query)
    }

    func handle(_ event: NSEvent) -> Bool {
        if PanelKeys.isReturn(event) {
            guard hits.indices.contains(selected) else { return true }
            if event.modifierFlags.contains(.command) { reveal(hits[selected]) } else { open(hits[selected]) }
            return true
        }
        switch event.keyCode {
        case PanelKeys.down:
            if !hits.isEmpty { selected = min(selected + 1, hits.count - 1) }
            return true
        case PanelKeys.up:
            selected = max(selected - 1, 0)
            return true
        case PanelKeys.tab:
            let all = FileFilter.allCases
            let index = all.firstIndex(of: filter) ?? 0
            filter = all[(index + (event.modifierFlags.contains(.shift) ? all.count - 1 : 1)) % all.count]
            return true
        default:
            return false
        }
    }
}

/// File actions used in the menus of the file widgets.
enum FileActions {
    static func copyPath(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }

    static func copyFile(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([url as NSURL])
    }

    static func ago(_ date: Date?) -> String {
        guard let date else { return "" }
        return ClipText.ago(date)
    }
}

struct FileSearchFace: View {
    let size: CGFloat
    var vertical = false

    var body: some View {
        WidgetCard(size: size) {
            if vertical {
                icon
            } else {
                SearchFieldFace(size: size, prompt: String(localized: "Search files"))
                    .frame(width: size * DockWidgetKind.fileSearch.span, height: size)
            }
        }
    }

    private var icon: some View {
        ZStack {
                Image(systemName: "doc")
                    .font(.system(size: size * 0.44, weight: .light))
                    .foregroundStyle(.secondary)
                    .offset(x: -size * 0.06, y: -size * 0.04)
                Image(systemName: "magnifyingglass")
                    .font(.system(size: size * 0.26, weight: .bold))
                    .foregroundStyle(Color.dockAccent)
                    .padding(size * 0.05)
                    .background(Circle().fill(.background.opacity(0.9)))
                    .offset(x: size * 0.16, y: size * 0.16)
            }
        .frame(width: size, height: size)
    }
}

struct FileSearchPanel: View {
    @ObservedObject private var store = FileSearchStore.shared
    @ObservedObject private var settings = SearchSettings.shared
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "doc.text.magnifyingglass").font(.title3).foregroundStyle(.secondary)
                PanelTitle(fallback: String(localized: "Search files"))
                Spacer()
                if store.searching { ProgressView().controlSize(.small) }
                Menu {
                    Picker("Where to search", selection: $settings.fileScope) {
                        ForEach(FileSearchScope.allCases) { Text($0.title).tag($0) }
                    }
                    Divider()
                    Button("Show search in Finder") { store.showAllInFinder() }
                        .disabled(store.query.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Search settings…") {
                        WidgetPanelController.shared.close()
                        AppDelegate.shared?.showSettings(.search)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                PanelCloseButton()
            }
            PanelSearchField(prompt: String(localized: "Search files"), text: $store.query, focus: $focused)
            HStack(spacing: 6) {
                ForEach(FileFilter.allCases) { option in
                    let on = store.filter == option
                    Button {
                        store.filter = option
                        focused = true
                    } label: {
                        Text(option.title)
                            .dockFont(.caption.weight(.medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(on ? Color.dockAccent.opacity(0.85) : Color.primary.opacity(0.07)))
                            .foregroundStyle(on ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            results
            HStack {
                Text(footer)
                Spacer()
                Text("Return opens · ⌘Return shows in Finder · Tab switches filter")
            }
            .dockFont(.caption2)
            .foregroundStyle(.tertiary)
        }
        .frame(width: 560)
        .onAppear {
            WidgetPanelController.shared.keyHandler = { FileSearchStore.shared.handle($0) }
            WidgetPanelController.shared.onClose = { FileSearchStore.shared.stop() }
            store.refresh()
            DispatchQueue.main.async { focused = true }
        }
    }

    private var footer: String {
        let scope = settings.fileScope.title
        if store.query.trimmingCharacters(in: .whitespaces).isEmpty { return String(localized: "Used in the last two weeks · \(scope)") }
        let count = store.hits.count
        return "\(count)\(count == 60 ? "+" : "") \(count == 1 ? String(localized: "result") : String(localized: "results")) · \(scope)"
    }

    @ViewBuilder private var results: some View {
        if store.hits.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "doc.questionmark").font(.title).foregroundStyle(.tertiary)
                Text(store.searching ? "Searching…" : (store.query.isEmpty ? "No files used in the last few days." : "Nothing found."))
                    .dockFont(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 120)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(store.hits.enumerated()), id: \.element.id) { index, hit in
                            row(hit, selected: index == store.selected).id(hit.id)
                        }
                    }
                }
                .frame(height: min(CGFloat(store.hits.count) * 42 + 4, 380))
                .onChange(of: store.selected) { _, index in
                    guard store.hits.indices.contains(index) else { return }
                    proxy.scrollTo(store.hits[index].id)
                }
            }
        }
    }

    private func row(_ hit: FileHit, selected: Bool) -> some View {
        Button { store.open(hit) } label: {
            PanelRow(selected: selected) {
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: hit.url.path))
                        .resizable()
                        .frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(hit.name).lineLimit(1).truncationMode(.middle)
                        Text(hit.folder).dockFont(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                    Spacer(minLength: 8)
                    Text(FileActions.ago(hit.date)).dockFont(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .onDrag { NSItemProvider(object: hit.url as NSURL) }
        .contextMenu {
            Button("Open") { store.open(hit) }
            Button("Show in Finder") { store.reveal(hit) }
            Divider()
            Button("Copy") { FileActions.copyFile(hit.url) }
            Button("Copy path") { FileActions.copyPath(hit.url) }
        }
    }
}

// MARK: Settings

struct SearchSettingsSection: View {
    @ObservedObject var settings = SearchSettings.shared

    var body: some View {
        Section("Search and recent files") {
            Picker("Search the web with", selection: $settings.engine) {
                ForEach(SearchEngine.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Keep recent web searches", isOn: $settings.keepRecent)
            Picker("Search files in", selection: $settings.fileScope) {
                ForEach(FileSearchScope.allCases) { Text($0.title).tag($0) }
            }
            Text("File search uses Spotlight and leaves out the Library, system folders and hidden items.")
                .font(.caption)
                .foregroundStyle(.secondary)
            LabeledContent("Recent files folder") {
                HStack {
                    Text((settings.recentFolder as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.head)
                    Button("Choose…") { RecentFilesStore.chooseFolder() }
                }
            }
            Picker("Recent files shown", selection: $settings.recentCount) {
                ForEach(SearchSettings.recentCounts, id: \.self) { Text("\($0) files").tag($0) }
            }
        }
    }
}
