import AppKit
import Carbon
import Combine
import CryptoKit
import SwiftData
import UniformTypeIdentifiers

// MARK: Model (SwiftData)

/// A copied item. Images and small files are kept in their own folder (`assetNames`);
/// files and folders over 100 MB are kept only as a reference to the original location.
@Model
final class ClipItem {
    @Attribute(.unique) var id: UUID
    var kindRaw: String
    var title: String
    var text: String?
    var colorHex: String?
    var assetNames: [String]
    var originalPaths: [String]
    var isExternal: Bool
    var byteCount: Int
    var contentHash: String
    var sourceApp: String?
    var sourceBundleID: String?
    var capturedAt: Date
    var lastCopiedAt: Date
    var copyCount: Int
    var isFavorite: Bool
    var isBlurred: Bool
    var categoryID: UUID?

    init(kind: ClipKind, title: String, hash: String) {
        id = UUID()
        kindRaw = kind.rawValue
        self.title = title
        assetNames = []
        originalPaths = []
        isExternal = false
        byteCount = 0
        contentHash = hash
        capturedAt = Date()
        lastCopiedAt = Date()
        copyCount = 1
        isFavorite = false
        isBlurred = false
    }

    var kind: ClipKind { ClipKind(rawValue: kindRaw) ?? .text }
    /// Favorites and items with a category don't expire.
    var isKept: Bool { isFavorite || categoryID != nil }
}

@Model
final class ClipCategory {
    @Attribute(.unique) var id: UUID
    var name: String
    var colorHex: String
    var sortOrder: Int
    var createdAt: Date

    init(name: String, colorHex: String, sortOrder: Int) {
        id = UUID()
        self.name = name
        self.colorHex = colorHex
        self.sortOrder = sortOrder
        createdAt = Date()
    }
}

enum ClipKind: String, CaseIterable {
    case text, link, color, image, file

    var title: String {
        switch self {
        case .text: return String(localized: "Text")
        case .link: return String(localized: "Link")
        case .color: return String(localized: "Color")
        case .image: return String(localized: "Image")
        case .file: return String(localized: "File")
        }
    }

    var symbol: String {
        switch self {
        case .text: return "text.alignleft"
        case .link: return "link"
        case .color: return "paintpalette"
        case .image: return "photo"
        case .file: return "doc"
        }
    }
}

/// The panel's filters by type.
enum ClipFilter: String, CaseIterable, Identifiable {
    case all, text, links, colors, images, files, favorites
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return String(localized: "All")
        case .text: return String(localized: "Text (filter)", defaultValue: "Text")
        case .links: return String(localized: "Links")
        case .colors: return String(localized: "Colors")
        case .images: return String(localized: "Images")
        case .files: return String(localized: "Files")
        case .favorites: return String(localized: "Favorites")
        }
    }

    func includes(_ item: ClipItem) -> Bool {
        switch self {
        case .all: return true
        case .text: return item.kind == .text
        case .links: return item.kind == .link
        case .colors: return item.kind == .color
        case .images: return item.kind == .image
        case .files: return item.kind == .file
        case .favorites: return item.isFavorite
        }
    }
}

// MARK: Settings

enum ClipRetention: Int, CaseIterable, Identifiable {
    case day = 1, week = 7, month = 30, year = 365, forever = 0
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .day: return String(localized: "1 day")
        case .week: return String(localized: "7 days")
        case .month: return String(localized: "30 days")
        case .year: return String(localized: "1 year")
        case .forever: return String(localized: "Forever")
        }
    }
}

enum ClipCardSize: String, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var title: String {
        switch self {
        case .small: return String(localized: "Small")
        case .medium: return String(localized: "Medium")
        case .large: return String(localized: "Large")
        }
    }
    var width: CGFloat {
        switch self {
        case .small: return 132
        case .medium: return 168
        case .large: return 216
        }
    }
}

/// Global shortcut that opens the panel (Carbon, no extra permission).
enum ClipShortcut: String, CaseIterable, Identifiable {
    case none, controlCommandV, optionCommandV, shiftCommandV
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return String(localized: "None")
        case .controlCommandV: return "⌃⌘V"
        case .optionCommandV: return "⌥⌘V"
        case .shiftCommandV: return "⇧⌘V"
        }
    }
    var modifiers: UInt32? {
        switch self {
        case .none: return nil
        case .controlCommandV: return UInt32(controlKey | cmdKey)
        case .optionCommandV: return UInt32(optionKey | cmdKey)
        case .shiftCommandV: return UInt32(shiftKey | cmdKey)
        }
    }
}

final class ClipboardSettings: ObservableObject {
    static let shared = ClipboardSettings()
    private let store = UserDefaults.standard

    @Published var enabled: Bool { didSet { store.set(enabled, forKey: "clipEnabled"); ClipboardStore.shared.settingsChanged() } }
    @Published var paused: Bool { didSet { store.set(paused, forKey: "clipPaused") } }
    @Published var shortcut: ClipShortcut { didSet { store.set(shortcut.rawValue, forKey: "clipShortcut"); ClipboardStore.shared.settingsChanged() } }
    @Published var retention: ClipRetention { didSet { store.set(retention.rawValue, forKey: "clipRetention"); ClipboardStore.shared.prune() } }
    @Published var historySize: Int { didSet { store.set(historySize, forKey: "clipHistorySize"); ClipboardStore.shared.prune() } }
    @Published var ignorePasswords: Bool { didSet { store.set(ignorePasswords, forKey: "clipIgnorePasswords") } }
    @Published var ignoredApps: [String] { didSet { store.set(ignoredApps, forKey: "clipIgnoredApps") } }
    @Published var cardSize: ClipCardSize { didSet { store.set(cardSize.rawValue, forKey: "clipCardSize") } }
    @Published var clearOnQuit: Bool { didSet { store.set(clearOnQuit, forKey: "clipClearOnQuit") } }

    static let historySizes = [50, 100, 200, 500, 1000]

    private init() {
        store.register(defaults: [
            "clipEnabled": false,
            "clipPaused": false,
            "clipShortcut": ClipShortcut.controlCommandV.rawValue,
            "clipRetention": ClipRetention.month.rawValue,
            "clipHistorySize": 200,
            "clipIgnorePasswords": true,
            "clipCardSize": ClipCardSize.medium.rawValue,
            "clipClearOnQuit": false,
        ])
        enabled = store.bool(forKey: "clipEnabled")
        paused = store.bool(forKey: "clipPaused")
        shortcut = ClipShortcut(rawValue: store.string(forKey: "clipShortcut") ?? "") ?? .controlCommandV
        retention = ClipRetention(rawValue: store.integer(forKey: "clipRetention")) ?? .month
        historySize = store.integer(forKey: "clipHistorySize")
        ignorePasswords = store.bool(forKey: "clipIgnorePasswords")
        ignoredApps = store.stringArray(forKey: "clipIgnoredApps") ?? []
        cardSize = ClipCardSize(rawValue: store.string(forKey: "clipCardSize") ?? "") ?? .medium
        clearOnQuit = store.bool(forKey: "clipClearOnQuit")
    }
}

// MARK: Store

/// Clipboard history: watches `NSPasteboard`, stores in SwiftData and gives items back.
final class ClipboardStore: ObservableObject {
    static let shared = ClipboardStore()

    @Published private(set) var items: [ClipItem] = []
    @Published private(set) var categories: [ClipCategory] = []
    @Published private(set) var lastError: String?
    /// Item just copied from the panel (for the "Copied").
    @Published private(set) var justCopied: UUID?

    /// Beyond this, files and folders are kept only as a reference.
    static let copyLimit = 100 * 1024 * 1024
    static let textLimit = 2 * 1024 * 1024

    private let pasteboard = NSPasteboard.general
    private var container: ModelContainer?
    private var context: ModelContext?
    private var timer: Timer?
    private var retentionTimer: Timer?
    private var lastChangeCount = 0
    private var ignoredChangeCounts: Set<Int> = []
    private var started = false
    private var hotKey: GlobalHotKey?
    private let fileQueue = DispatchQueue(label: "MeuDock.clipboard.files", qos: .utility)
    private let thumbnails = NSCache<NSString, NSImage>()

    static let root: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("MeuDock/Clipboard", isDirectory: true)
    }()
    static let assets = root.appendingPathComponent("assets", isDirectory: true)

    /// Types that password managers and other apps use to say "don't store this" (nspasteboard.org).
    private static let concealedTypes: Set<String> = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword",
        "de.petermaurer.TransientPasteboardType",
        "Pasteboard generator type",
        "net.antelle.keeweb",
    ]

    var settings: ClipboardSettings { .shared }
    var latest: ClipItem? { items.first }

    func start() {
        guard !started else { return }
        started = true
        openContainer()
        reload()
        prune()
        lastChangeCount = pasteboard.changeCount
        settingsChanged()
        let retention = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in self?.prune() }
        RunLoop.main.add(retention, forMode: .common)
        retentionTimer = retention
    }

    /// Turns capture and the shortcut on or off according to the settings.
    func settingsChanged() {
        guard started else { return }
        if settings.enabled {
            if timer == nil {
                lastChangeCount = pasteboard.changeCount
                let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.poll() }
                RunLoop.main.add(timer, forMode: .common)
                self.timer = timer
            }
        } else {
            timer?.invalidate()
            timer = nil
        }
        hotKey = nil
        if settings.enabled, let modifiers = settings.shortcut.modifiers {
            hotKey = GlobalHotKey(keyCode: UInt32(kVK_ANSI_V), modifiers: modifiers) {
                AppDelegate.shared?.openClipboard()
            }
        }
    }

    private func openContainer() {
        do {
            try FileManager.default.createDirectory(at: Self.assets, withIntermediateDirectories: true)
            let config = ModelConfiguration(url: Self.root.appendingPathComponent("history.store"))
            let container = try ModelContainer(for: ClipItem.self, ClipCategory.self, configurations: config)
            self.container = container
            context = ModelContext(container)
        } catch {
            lastError = String(localized: "Couldn't open the clipboard history.")
            NSLog("MeuDock: clipboard history failed: \(error)")
        }
    }

    private func reload() {
        guard let context else { return }
        let itemFetch = FetchDescriptor<ClipItem>(sortBy: [SortDescriptor(\.lastCopiedAt, order: .reverse)])
        items = (try? context.fetch(itemFetch)) ?? []
        let catFetch = FetchDescriptor<ClipCategory>(sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.createdAt)])
        categories = (try? context.fetch(catFetch)) ?? []
    }

    private func save() {
        guard let context else { return }
        do {
            try context.save()
        } catch {
            lastError = String(localized: "Couldn't save the clipboard history.")
            NSLog("MeuDock: saving the history failed: \(error)")
        }
        reload()
    }

    // MARK: Capture

    private func poll() {
        let count = pasteboard.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count
        if ignoredChangeCounts.remove(count) != nil { return }
        guard settings.enabled, !settings.paused else { return }
        capture()
    }

    /// Reads what is on the clipboard now and stores it.
    func capture() {
        guard context != nil else { return }
        let types = Set((pasteboard.types ?? []).map(\.rawValue))
        if types.isEmpty { return }
        if settings.ignorePasswords && !types.isDisjoint(with: Self.concealedTypes) { return }
        let front = NSWorkspace.shared.frontmostApplication
        if let id = front?.bundleIdentifier, settings.ignoredApps.contains(id) { return }
        let source = (front?.localizedName, front?.bundleIdentifier)

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            captureFiles(urls, source: source)
            return
        }
        let string = pasteboard.string(forType: .string)
        let trimmed = string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let imageType = [NSPasteboard.PasteboardType.png, .tiff].first { types.contains($0.rawValue) }
        if let imageType, trimmed.isEmpty || Self.linkURL(trimmed) != nil,
           let data = pasteboard.data(forType: imageType) {
            captureImage(data, isPNG: imageType == .png, source: source)
            return
        }
        if trimmed.isEmpty, types.contains(NSPasteboard.PasteboardType.color.rawValue),
           let color = pasteboard.readObjects(forClasses: [NSColor.self])?.first as? NSColor {
            captureText(Self.hex(color), kind: .color, source: source)
            return
        }
        guard let string, !trimmed.isEmpty, string.utf8.count <= Self.textLimit else { return }
        if let hex = Self.parseHex(trimmed) {
            captureText(hex, kind: .color, source: source)
        } else if Self.linkURL(trimmed) != nil {
            captureText(trimmed, kind: .link, source: source)
        } else {
            captureText(string, kind: .text, source: source)
        }
    }

    private func captureText(_ text: String, kind: ClipKind, source: (String?, String?)) {
        let hash = Self.hash(Data((kind.rawValue + "\u{0}" + text).utf8))
        if bump(hash, source: source) { return }
        let title: String
        switch kind {
        case .link: title = URL(string: text)?.host ?? text
        case .color: title = text
        default: title = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        }
        let item = ClipItem(kind: kind, title: title, hash: hash)
        if kind == .color { item.colorHex = text } else { item.text = text }
        item.byteCount = text.utf8.count
        insert(item, source: source)
    }

    private func captureImage(_ data: Data, isPNG: Bool, source: (String?, String?)) {
        let hash = Self.hash(data)
        if bump(hash, source: source) { return }
        let png: Data
        if isPNG {
            png = data
        } else if let rep = NSBitmapImageRep(data: data), let converted = rep.representation(using: .png, properties: [:]) {
            png = converted
        } else {
            return
        }
        let name = UUID().uuidString + ".png"
        do {
            try png.write(to: Self.assets.appendingPathComponent(name))
        } catch {
            lastError = String(localized: "Couldn't keep the copied image.")
            return
        }
        let size = NSBitmapImageRep(data: png).map { "\($0.pixelsWide) × \($0.pixelsHigh)" } ?? String(localized: "Image")
        let item = ClipItem(kind: .image, title: size, hash: hash)
        item.assetNames = [name]
        item.byteCount = png.count
        insert(item, source: source)
    }

    private func captureFiles(_ urls: [URL], source: (String?, String?)) {
        let paths = urls.map(\.path)
        let hash = Self.hash(Data(("file\u{0}" + paths.joined(separator: "\n")).utf8))
        if bump(hash, source: source) { return }
        let title = urls.count == 1 ? urls[0].lastPathComponent : String(localized: "\(urls.count) files")
        // Copying can take a while (folders): the item goes in right away, as a reference, and gets the copy later.
        let item = ClipItem(kind: .file, title: title, hash: hash)
        item.originalPaths = paths
        item.isExternal = true
        insert(item, source: source)
        let id = item.id
        fileQueue.async {
            let total = urls.reduce(0) { $0 + Self.fileSize($1) }
            guard total <= Self.copyLimit else {
                DispatchQueue.main.async { self.update(id) { $0.byteCount = total } }
                return
            }
            let folder = Self.assets.appendingPathComponent(id.uuidString, isDirectory: true)
            var names: [String] = []
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for url in urls {
                    let target = folder.appendingPathComponent(url.lastPathComponent)
                    try FileManager.default.copyItem(at: url, to: target)
                    names.append(id.uuidString + "/" + url.lastPathComponent)
                }
            } catch {
                try? FileManager.default.removeItem(at: folder)
                DispatchQueue.main.async { self.update(id) { $0.byteCount = total } }
                return
            }
            DispatchQueue.main.async {
                self.update(id) {
                    $0.assetNames = names
                    $0.isExternal = false
                    $0.byteCount = total
                }
            }
        }
    }

    /// Already exists: moves to the top instead of duplicating.
    private func bump(_ hash: String, source: (String?, String?)) -> Bool {
        guard let item = items.first(where: { $0.contentHash == hash }) else { return false }
        item.lastCopiedAt = Date()
        item.copyCount += 1
        if let app = source.0 { item.sourceApp = app; item.sourceBundleID = source.1 }
        save()
        return true
    }

    private func insert(_ item: ClipItem, source: (String?, String?)) {
        item.sourceApp = source.0
        item.sourceBundleID = source.1
        context?.insert(item)
        save()
        prune()
    }

    private func update(_ id: UUID, _ change: (ClipItem) -> Void) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        change(item)
        save()
    }

    // MARK: Retention

    /// Removes what is past the history's time or size limit (favorites and items with a category stay).
    func prune() {
        guard let context else { return }
        var removed = false
        let limit = settings.retention.rawValue
        let cutoff = limit > 0 ? Calendar.current.date(byAdding: .day, value: -limit, to: Date()) : nil
        var kept = 0
        for item in items where !item.isKept {
            if let cutoff, item.lastCopiedAt < cutoff {
                delete(item, in: context); removed = true
                continue
            }
            kept += 1
            if kept > settings.historySize {
                delete(item, in: context); removed = true
            }
        }
        if removed { save() }
    }

    private func delete(_ item: ClipItem, in context: ModelContext) {
        for name in item.assetNames {
            let url = Self.assets.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: url)
            // Copied files live in a folder named with the item's id.
            let folder = url.deletingLastPathComponent()
            if folder.lastPathComponent == item.id.uuidString { try? FileManager.default.removeItem(at: folder) }
        }
        thumbnails.removeObject(forKey: item.id.uuidString as NSString)
        context.delete(item)
    }

    /// Clears the history; `everything` also removes favorites and items with a category.
    func clear(everything: Bool) {
        guard let context else { return }
        for item in items where everything || !item.isKept { delete(item, in: context) }
        save()
    }

    func clearOnQuitIfNeeded() {
        guard settings.clearOnQuit, started else { return }
        clear(everything: false)
    }

    // MARK: Actions

    func remove(_ item: ClipItem) {
        guard let context else { return }
        delete(item, in: context)
        save()
    }

    func toggleFavorite(_ item: ClipItem) { item.isFavorite.toggle(); save() }
    func toggleBlur(_ item: ClipItem) { item.isBlurred.toggle(); save() }
    func setCategory(_ item: ClipItem, _ category: ClipCategory?) { item.categoryID = category?.id; save() }

    @discardableResult
    func createCategory(name: String, colorHex: String) -> ClipCategory? {
        let clean = name.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, let context else { return nil }
        let category = ClipCategory(name: clean, colorHex: colorHex, sortOrder: (categories.map(\.sortOrder).max() ?? 0) + 1)
        context.insert(category)
        save()
        return category
    }

    func deleteCategory(_ category: ClipCategory) {
        guard let context else { return }
        for item in items where item.categoryID == category.id { item.categoryID = nil }
        context.delete(category)
        save()
    }

    func category(of item: ClipItem) -> ClipCategory? {
        guard let id = item.categoryID else { return nil }
        return categories.first { $0.id == id }
    }

    /// Puts the item on the system clipboard (without it becoming a new copy in the history).
    func copy(_ item: ClipItem) {
        pasteboard.clearContents()
        switch item.kind {
        case .text, .link:
            pasteboard.setString(item.text ?? "", forType: .string)
            if item.kind == .link, let url = URL(string: item.text ?? "") {
                pasteboard.setString(url.absoluteString, forType: .URL)
            }
        case .color:
            let hex = item.colorHex ?? ""
            pasteboard.setString(hex, forType: .string)
            if let color = Self.color(hex: hex) { color.write(to: pasteboard) }
        case .image:
            if let url = fileURLs(item).first, let data = try? Data(contentsOf: url) {
                pasteboard.setData(data, forType: .png)
                if let tiff = NSImage(data: data)?.tiffRepresentation { pasteboard.setData(tiff, forType: .tiff) }
            }
        case .file:
            pasteboard.writeObjects(fileURLs(item) as [NSURL])
        }
        ignoredChangeCounts.insert(pasteboard.changeCount)
        item.lastCopiedAt = Date()
        item.copyCount += 1
        save()
        justCopied = item.id
        let id = item.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            if self?.justCopied == id { self?.justCopied = nil }
        }
    }

    /// Copies, closes the panel and sends ⌘V to the frontmost app.
    func paste(_ item: ClipItem) {
        copy(item)
        WidgetPanelController.shared.close()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            let source = CGEventSource(stateID: .combinedSessionState)
            let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
            let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
            down?.flags = .maskCommand
            up?.flags = .maskCommand
            down?.post(tap: .cghidEventTap)
            up?.post(tap: .cghidEventTap)
        }
    }

    /// The item's files: the originals if they still exist, otherwise the stored copies.
    func fileURLs(_ item: ClipItem) -> [URL] {
        if item.kind == .file {
            let originals = item.originalPaths.map { URL(fileURLWithPath: $0) }
            if !originals.isEmpty, originals.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) { return originals }
        }
        let stored = item.assetNames.map { Self.assets.appendingPathComponent($0) }
        return stored.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func isAvailable(_ item: ClipItem) -> Bool {
        switch item.kind {
        case .image, .file: return !fileURLs(item).isEmpty
        default: return true
        }
    }

    func revealInFinder(_ item: ClipItem) {
        let urls = fileURLs(item)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    /// Saves the content to ~/Downloads (text becomes .txt, image .png, files are copied).
    func saveToDownloads(_ item: ClipItem) {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        do {
            var saved: [URL] = []
            switch item.kind {
            case .text, .link, .color:
                let url = Self.uniqueURL(downloads.appendingPathComponent(String(localized: "Clipboard.txt")))
                try (item.text ?? item.colorHex ?? "").write(to: url, atomically: true, encoding: .utf8)
                saved = [url]
            case .image, .file:
                for source in fileURLs(item) {
                    let name = item.kind == .image ? String(localized: "Copied image.png") : source.lastPathComponent
                    let url = Self.uniqueURL(downloads.appendingPathComponent(name))
                    try FileManager.default.copyItem(at: source, to: url)
                    saved.append(url)
                }
            }
            if !saved.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(saved) }
        } catch {
            lastError = String(localized: "Couldn't save this item to Downloads.")
        }
    }

    func dismissError() { lastError = nil }

    /// Image thumbnail (downscaled, cached).
    func thumbnail(_ item: ClipItem, maxPixels: CGFloat) -> NSImage? {
        let key = item.id.uuidString as NSString
        if let cached = thumbnails.object(forKey: key) { return cached }
        guard let url = fileURLs(item).first,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        thumbnails.setObject(image, forKey: key)
        return image
    }

    // MARK: Utilities

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func linkURL(_ text: String) -> URL? {
        guard !text.contains(where: \.isWhitespace), let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), ["http", "https", "mailto", "ftp"].contains(scheme) else { return nil }
        if scheme != "mailto" && url.host == nil { return nil }
        return url
    }

    /// `#RGB`, `#RRGGBB` or `#RRGGBBAA` (with or without #) become a color normalized to `#RRGGBB(AA)`.
    static func parseHex(_ text: String) -> String? {
        var body = text.uppercased()
        let hadHash = body.hasPrefix("#")
        if hadHash { body.removeFirst() }
        guard [3, 6, 8].contains(body.count), body.allSatisfy(\.isHexDigit) else { return nil }
        // Without "#", only six digits with at least one letter (so as not to confuse them with numbers).
        if !hadHash && (body.count != 6 || body.allSatisfy(\.isNumber)) { return nil }
        if body.count == 3 { body = body.map { "\($0)\($0)" }.joined() }
        return "#" + body
    }

    static func color(hex: String) -> NSColor? {
        var body = hex
        if body.hasPrefix("#") { body.removeFirst() }
        guard let value = UInt64(body, radix: 16) else { return nil }
        let r, g, b, a: CGFloat
        if body.count == 8 {
            r = CGFloat((value >> 24) & 0xFF) / 255; g = CGFloat((value >> 16) & 0xFF) / 255
            b = CGFloat((value >> 8) & 0xFF) / 255; a = CGFloat(value & 0xFF) / 255
        } else if body.count == 6 {
            r = CGFloat((value >> 16) & 0xFF) / 255; g = CGFloat((value >> 8) & 0xFF) / 255
            b = CGFloat(value & 0xFF) / 255; a = 1
        } else {
            return nil
        }
        return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    static func hex(_ color: NSColor) -> String {
        guard let c = color.usingColorSpace(.sRGB) else { return "#000000" }
        let r = Int(round(c.redComponent * 255)), g = Int(round(c.greenComponent * 255)), b = Int(round(c.blueComponent * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    static func fileSize(_ url: URL) -> Int {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        if values.isDirectory != true { return values.fileSize ?? values.totalFileAllocatedSize ?? 0 }
        var total = 0
        if let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) {
            for case let child as URL in walker {
                total += (try? child.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                if total > copyLimit { break }
            }
        }
        return total
    }

    static func uniqueURL(_ url: URL) -> URL {
        var candidate = url
        var n = 2
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent().appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return candidate
    }
}

// MARK: Global shortcut (Carbon)

/// A global keyboard shortcut registered with `RegisterEventHotKey` (needs no permission).
final class GlobalHotKey {
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var nextID: UInt32 = 1
    private static var installed = false

    private var ref: EventHotKeyRef?
    private let id: UInt32

    init?(keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) {
        Self.installHandler()
        id = Self.nextID
        Self.nextID += 1
        let hotKeyID = EventHotKeyID(signature: OSType(0x4D44_434B), id: id) // "MDCK"
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            NSLog("MeuDock: global shortcut refused (\(status))")
            return nil
        }
        self.ref = ref
        Self.handlers[id] = handler
        if ProcessInfo.processInfo.environment["MEUDOCK_DEBUG"] != nil { NSLog("MeuDock: global shortcut \(id) registered") }
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        Self.handlers[id] = nil
    }

    private static func installHandler() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let id = hotKeyID.id
            if ProcessInfo.processInfo.environment["MEUDOCK_DEBUG"] != nil { NSLog("MeuDock: global shortcut \(id) pressed") }
            DispatchQueue.main.async { GlobalHotKey.handlers[id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
