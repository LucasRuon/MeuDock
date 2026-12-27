import AppKit
import CoreImage
import UniformTypeIdentifiers

/// How an item's icon is composed in the editor: the artwork (the app's or a chosen image),
/// the plate behind it and the color.
struct IconRecipe: Codable, Equatable {
    enum Plate: String, Codable, CaseIterable, Identifiable {
        case none, color, gradient
        var id: String { rawValue }
        var title: String { self == .none ? String(localized: "No background") : self == .color ? String(localized: "Color") : String(localized: "Gradient") }
    }
    enum Shape: String, Codable, CaseIterable, Identifiable {
        case rounded, circle, square
        var id: String { rawValue }
        var title: String { self == .rounded ? String(localized: "Rounded") : self == .circle ? String(localized: "Circle") : String(localized: "Square") }
    }
    enum Tint: String, Codable, CaseIterable, Identifiable {
        case original, gray, mono, silhouette
        var id: String { rawValue }
        var title: String {
            switch self {
            case .original: return String(localized: "Original")
            case .gray: return String(localized: "Gray")
            case .mono: return String(localized: "One tone")
            case .silhouette: return String(localized: "Silhouette")
            }
        }
    }

    var plate = Plate.none
    var shape = Shape.rounded
    var plateTop = "#5E8BFF"
    var plateBottom = "#2B3A8F"
    var scale = 1.0
    var tint = Tint.original
    var tintColor = "#FFFFFF"
    /// File of the chosen image, inside the `apps` folder; nil uses the item's own icon.
    var source: String?
    /// Emoji or letter in place of the artwork; wins over the image and the item's icon.
    var glyph: String?

    /// The editor's ready-made backgrounds (our own colors).
    static let swatches = ["#5E8BFF", "#2FB4AC", "#4CAF6D", "#E5B93C", "#EE8A45", "#E45D5D", "#D9629C", "#9A6BE0", "#56607A", "#2A2A2E"]

    /// What a pack can apply to all icons: no artwork of its own and with the size within the editor's
    /// limits. `pack.json` can come from outside, and `source` is a file name inside the `apps` folder.
    var asStyle: IconRecipe {
        var style = self
        style.source = nil
        style.glyph = nil
        style.scale = min(max(style.scale, 0.4), 1.25)
        return style
    }

    /// Ready-made background color: turns the background on if absent and darkens the bottom of the gradient.
    mutating func paint(_ hex: String) {
        if plate == .none { plate = .gradient }
        plateTop = hex
        let color = IconRenderer.color(hex)
        plateBottom = IconRenderer.hex(color.blended(withFraction: 0.45, of: .black) ?? color)
    }
}

/// Icons changed by the user and icon packs, in `~/Library/Application Support/MeuDock/Icons`.
/// The lookup is also called off the main thread (the switcher gathers windows on another queue),
/// so the state sits behind a lock; changes are made only on the main thread.
final class IconStore: ObservableObject {
    static let shared = IconStore()

    struct Custom: Codable {
        var name: String
        var path: String
        var recipe: IconRecipe
        /// Already composed PNG, inside the `apps` folder.
        var file: String
    }

    static let imageTypes: [UTType] = [.png, .jpeg, .icns, .svg, .tiff, .heic]
    private static let extensions: Set<String> = ["png", "jpg", "jpeg", "icns", "svg", "tif", "tiff", "heic"]
    private static let maxFileSize = 20_000_000
    private static let maxPackFiles = 2000

    /// Changes on every icon or pack switch, so the views redraw.
    @Published private(set) var revision = 0
    @Published private(set) var packs: [String] = []
    @Published private(set) var customs: [String: Custom] = [:]
    @Published private(set) var activePack = ""
    /// Adjustment the active pack applies to all app and folder icons; nil = none.
    @Published private(set) var style: IconRecipe?
    @Published private(set) var canUndo = false
    /// Drawing the copy of a ready-made pack.
    @Published private(set) var isCopying = false

    private let root: URL
    private var appsFolder: URL { root.appendingPathComponent("apps", isDirectory: true) }
    private var packsFolder: URL { root.appendingPathComponent("packs", isDirectory: true) }
    private var manifest: URL { root.appendingPathComponent("apps.json") }

    private let lock = NSLock()
    private var lockedCustoms: [String: Custom] = [:]
    /// Normalized name → image of the active pack.
    private var lockedIndex: [String: URL] = [:]
    private var keys: [String: String] = [:]
    private var lockedStyle: IconRecipe?
    private var lockedBuiltIn: BuiltInPack?
    /// Holding "see the originals": nothing is replaced.
    private var lockedPeeking = false
    /// Part of the composed icons' key, so an old drawing finished on another queue doesn't count later.
    private var generation = 0
    private let styled = NSCache<NSString, NSImage>()
    /// How to revert each change made in this run, from oldest to newest.
    private var history: [() -> Void] = [] { didSet { canUndo = !history.isEmpty } }

    private init() {
        if let path = ProcessInfo.processInfo.environment["MEUDOCK_ICONS_DIR"] {
            root = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("MeuDock/Icons", isDirectory: true)
        }
        let broken = root.appendingPathComponent("apps.json.ilegivel")
        if let data = try? Data(contentsOf: manifest) {
            if let saved = try? JSONDecoder().decode([String: Custom].self, from: data) {
                customs = saved
                // With an `apps.json` set aside for being unreadable, its images are kept for recovery.
                if !FileManager.default.fileExists(atPath: broken.path) { collectGarbage(keeping: saved) }
            } else {
                // Don't write over a file that couldn't be read.
                try? FileManager.default.removeItem(at: broken)
                try? FileManager.default.moveItem(at: manifest, to: broken)
                NSLog("MeuDock: apps.json unreadable, saved as \(broken.path)")
            }
        }
        lockedCustoms = customs
        removeHalfCopies()
        reloadPacks()
        let saved = UserDefaults.standard.string(forKey: "iconPack") ?? ""
        activePack = packs.contains(saved) || BuiltInPack(id: saved) != nil ? saved : ""
        lockedBuiltIn = BuiltInPack(id: activePack)
        lockedIndex = Self.index(activePackFolder)
        style = activePackFolder.flatMap(Self.readStyle)
        lockedStyle = style
    }

    /// Replaced images stay on disk while undo is possible; on the next launch they are removed.
    /// Only with `apps.json` read: without it there is no way to know what is still in use.
    private func collectGarbage(keeping saved: [String: Custom]) {
        let used = Set(saved.values.flatMap { [$0.file, $0.recipe.source].compactMap { $0 } })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: appsFolder.path)) ?? [] where !used.contains(name) {
            remove(name)
        }
    }

    private static let halfCopyPrefix = ".copia-"

    /// Quitting in the middle of a ready-made pack copy leaves the hidden folder half done.
    private func removeHalfCopies() {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: packsFolder.path)) ?? []
        where name.hasPrefix(Self.halfCopyPrefix) {
            try? FileManager.default.removeItem(at: packsFolder.appendingPathComponent(name))
        }
    }

    // MARK: Lookup

    /// Changed (or pack) icon for the app or folder; nil = use the system's.
    func image(for url: URL) -> NSImage? {
        let key = key(for: url)
        lock.lock()
        let custom = lockedCustoms[key]
        let index = lockedIndex
        let style = lockedStyle
        let builtIn = lockedBuiltIn
        let peeking = lockedPeeking
        let generation = generation
        lock.unlock()
        if peeking { return nil }
        if let custom, let image = NSImage(contentsOf: appsFolder.appendingPathComponent(custom.file)) { return image }
        guard !index.isEmpty || style != nil || builtIn != nil else { return nil }
        let names = names(for: url, key: key)
        // No names: a document or link, which no pack replaces.
        if let builtIn { return names.isEmpty ? nil : BuiltInIcons.image(builtIn, url: url, key: key) }
        guard let style, !names.isEmpty else { return packImage(names, in: index) }
        let cacheKey = "\(generation)#\(url.path)" as NSString
        // A copy: `IconCache` changes the `size` of what it receives, and the 16 pt menu must not change the
        // dock's.
        if let image = styled.object(forKey: cacheKey) { return image.copy() as? NSImage }
        let art = packImage(names, in: index) ?? NSWorkspace.shared.icon(forFile: url.path)
        guard let image = IconRenderer.image(art: art, recipe: style) else { return nil }
        styled.setObject(image, forKey: cacheKey)
        return image.copy() as? NSImage
    }

    /// The artwork the pack adjustment receives: the active pack's image or the item's own icon.
    func packArt(for url: URL) -> NSImage {
        lock.lock()
        let index = lockedIndex
        lock.unlock()
        return packImage(names(for: url, key: key(for: url)), in: index) ?? NSWorkspace.shared.icon(forFile: url.path)
    }

    /// Empty or full Trash, if the active pack has those names.
    func trashImage(full: Bool) -> NSImage? {
        lock.lock()
        let index = lockedPeeking ? [:] : lockedIndex
        let builtIn = lockedPeeking ? nil : lockedBuiltIn
        lock.unlock()
        if let builtIn { return BuiltInIcons.trash(builtIn, full: full) }
        return packImage(full ? ["trash-full", "lixeira-cheia"] : ["trash", "lixeira"], in: index)
    }

    /// Shows the system icons while the button is held down.
    func peek(_ on: Bool) {
        lock.lock()
        let was = lockedPeeking
        lockedPeeking = on
        lock.unlock()
        if was != on { changed() }
    }

    var isPeeking: Bool {
        lock.lock()
        defer { lock.unlock() }
        return lockedPeeking
    }

    private func packImage(_ names: [String], in index: [String: URL]) -> NSImage? {
        for name in names {
            if let file = index[Self.normalize(name)], let image = NSImage(contentsOf: file) { return Self.squared(image) }
        }
        return nil
    }

    /// Whoever shows the icon assumes a square: an image with another ratio is centered, not stretched.
    private static func squared(_ image: NSImage) -> NSImage {
        let size = image.size
        guard size.width > 0, size.height > 0, size.width != size.height else { return image }
        let side = max(size.width, size.height)
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let fit = min(rect.width / size.width, rect.height / size.height)
            let width = size.width * fit, height = size.height * fit
            image.draw(in: NSRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height))
            return true
        }
    }

    /// App identifier (survives being moved) or the path.
    func key(for url: URL) -> String {
        let path = url.standardizedFileURL.path
        lock.lock()
        let known = keys[path]
        lock.unlock()
        if let known { return known }
        let key = (url.pathExtension == "app" ? Bundle(url: url)?.bundleIdentifier : nil) ?? path
        lock.lock()
        keys[path] = key
        lock.unlock()
        return key
    }

    private func names(for url: URL, key: String) -> [String] {
        let file = url.lastPathComponent
        if url.pathExtension == "app" {
            var names = [key, url.deletingPathExtension().lastPathComponent]
            names.append(FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
            if let name = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleName") as? String { names.append(name) }
            return names
        }
        // Package documents (.rtfd, .pages, photo library) are directories, but not folders.
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        guard values?.isDirectory == true, values?.isPackage != true else { return [] }
        return [file, FileManager.default.displayName(atPath: url.path), "folder", "pasta"]
    }

    /// Ignoring case, accents, spaces and hyphens: "Google Chrome" = "google-chrome".
    static func normalize(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber || $0 == "." }
    }

    private static func imageFiles(in folder: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return Array(files.filter { file in
            guard extensions.contains(file.pathExtension.lowercased()),
                  let values = try? file.resourceValues(forKeys: Set(keys)) else { return false }
            return values.isRegularFile == true && (values.fileSize ?? 0) <= maxFileSize
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }.prefix(maxPackFiles))
    }

    private static func index(_ folder: URL?) -> [String: URL] {
        guard let folder else { return [:] }
        var index: [String: URL] = [:]
        for file in imageFiles(in: folder) { index[normalize(file.deletingPathExtension().lastPathComponent)] = file }
        return index
    }

    // MARK: Changed icons

    func custom(for url: URL) -> Custom? { customs[key(for: url)] }

    /// Image stored in the `apps` folder (the chosen artwork or the composed PNG).
    func sourceImage(_ name: String) -> NSImage? { NSImage(contentsOf: appsFolder.appendingPathComponent(name)) }

    /// Saves the composed icon. `newSource` is the newly chosen image (copied into the folder);
    /// without it, `recipe.source` says whether the artwork is still the stored one or the item's own.
    func save(_ recipe: IconRecipe, for url: URL, newSource: URL?) throws {
        let key = key(for: url)
        let old = customs[key]
        try FileManager.default.createDirectory(at: appsFolder, withIntermediateDirectories: true)
        var recipe = recipe
        // A new name on every save: the previous version is removed only after everything succeeds.
        let id = UUID().uuidString
        if let newSource {
            let name = "\(id)-arte.\(newSource.pathExtension.lowercased())"
            try FileManager.default.copyItem(at: newSource.resolvingSymlinksInPath(), to: appsFolder.appendingPathComponent(name))
            recipe.source = name
        }
        let art: NSImage
        if let glyph = recipe.glyph {
            recipe.source = nil
            art = IconRenderer.glyph(glyph)
        } else if let source = recipe.source {
            guard let image = sourceImage(source) else { throw CocoaError(.fileReadCorruptFile) }
            art = image
        } else {
            art = NSWorkspace.shared.icon(forFile: url.path)
        }
        guard let png = IconRenderer.png(art: art, recipe: recipe) else { throw CocoaError(.fileWriteUnknown) }
        let file = "\(id).png"
        try png.write(to: appsFolder.appendingPathComponent(file), options: .atomic)
        var all = customs
        all[key] = Custom(name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""),
                          path: url.path, recipe: recipe, file: file)
        try commit(all)
        record { [weak self] in self?.put(old, for: key) }
    }

    func reset(key: String) {
        var all = customs
        guard let old = all.removeValue(forKey: key) else { return }
        do { try commit(all) } catch { NSLog("MeuDock: restoring the icon failed: \(error)"); return }
        record { [weak self] in self?.put(old, for: key) }
    }

    private func put(_ custom: Custom?, for key: String) {
        var all = customs
        all[key] = custom
        do { try commit(all) } catch { NSLog("MeuDock: undoing the icon failed: \(error)") }
    }

    private func record(_ undo: @escaping () -> Void) {
        history = Array((history + [undo]).suffix(50))
    }

    func undo() {
        guard let last = history.popLast() else { return }
        last()
    }

    private func remove(_ name: String) {
        try? FileManager.default.removeItem(at: appsFolder.appendingPathComponent(name))
    }

    private func commit(_ all: [String: Custom]) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(all).write(to: manifest, options: .atomic)
        customs = all
        lock.lock()
        lockedCustoms = all
        lock.unlock()
        changed()
    }

    // MARK: Packs

    /// A pack drawn by MeuDock in use: it has no folder or adjustments.
    var builtIn: BuiltInPack? { BuiltInPack(id: activePack) }

    var activePackFolder: URL? {
        activePack.isEmpty || builtIn != nil ? nil : packsFolder.appendingPathComponent(activePack, isDirectory: true)
    }

    func reloadPacks() {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: packsFolder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        packs = folders
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func use(_ pack: String) {
        let old = activePack
        activate(pack)
        if activePack != old { record { [weak self] in self?.activate(old) } }
    }

    /// Starts using the pack (or re-reads the active one), without entering undo.
    private func activate(_ pack: String) {
        reloadPacks()
        activePack = packs.contains(pack) || BuiltInPack(id: pack) != nil ? pack : ""
        UserDefaults.standard.set(activePack, forKey: "iconPack")
        let index = Self.index(activePackFolder)
        style = activePackFolder.flatMap(Self.readStyle)
        lock.lock()
        lockedIndex = index
        lockedStyle = style
        lockedBuiltIn = builtIn
        lock.unlock()
        changed()
    }

    struct EmptyPack: LocalizedError {
        var errorDescription: String? { String(localized: "The folder has no images (PNG, SVG, ICNS, JPEG, TIFF or HEIC).") }
    }

    struct BadName: LocalizedError {
        var errorDescription: String? { String(localized: "That name can’t be used or belongs to another pack.") }
    }

    private static let styleName = "pack.json"

    private static func readStyle(_ folder: URL) -> IconRecipe? {
        let file = folder.appendingPathComponent(styleName)
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? 0) < 10_000,
              let data = try? Data(contentsOf: file),
              let style = try? JSONDecoder().decode(IconRecipe.self, from: data) else { return nil }
        return style.asStyle
    }

    private static func writeStyle(_ style: IconRecipe?, to folder: URL) throws {
        let file = folder.appendingPathComponent(styleName)
        if let style {
            try JSONEncoder().encode(style).write(to: file, options: .atomic)
        } else if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }

    /// Saves the active pack's adjustment; one that changes nothing deletes it.
    func setStyle(_ recipe: IconRecipe) throws {
        guard let folder = activePackFolder else { return }
        let pack = activePack, old = style
        let new = recipe.asStyle == IconRecipe() ? nil : recipe.asStyle
        guard new != old else { return }
        try Self.writeStyle(new, to: folder)
        activate(pack)
        record { [weak self] in
            guard let self else { return }
            do { try Self.writeStyle(old, to: self.packsFolder.appendingPathComponent(pack)) } catch {
                NSLog("MeuDock: undoing the pack adjustment failed: \(error)")
            }
            self.activate(pack)
        }
    }

    /// First free folder with that name: "Name", "Name 2", "Name 3"…
    private static func freeFolder(_ name: String, in parent: URL) -> URL {
        var target = parent.appendingPathComponent(name, isDirectory: true)
        var number = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = parent.appendingPathComponent("\(name) \(number)", isDirectory: true)
            number += 1
        }
        return target
    }

    /// Empty pack, already in use.
    func createPack() throws {
        let target = Self.freeFolder(String(localized: "My pack"), in: packsFolder)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        use(target.lastPathComponent)
    }

    /// Copies the images (and the adjustment) from the folder into a new pack and starts using it.
    func importPack(from folder: URL) throws {
        let files = Self.imageFiles(in: folder).filter { NSImage(contentsOf: $0) != nil }
        let style = Self.readStyle(folder)
        guard !files.isEmpty || style != nil else { throw EmptyPack() }
        var name = folder.lastPathComponent
        if name.hasPrefix(".") || name == "/" { name = String(localized: "Pack") }
        let target = Self.freeFolder(name, in: packsFolder)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        for file in files {
            try FileManager.default.copyItem(at: file, to: target.appendingPathComponent(file.lastPathComponent))
        }
        try Self.writeStyle(style, to: target)
        use(target.lastPathComponent)
    }

    func renamePack(to name: String) throws {
        guard let folder = activePackFolder else { return }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name == activePack { return }
        let target = packsFolder.appendingPathComponent(name, isDirectory: true)
        // Changing only letter case is the same file on disk: go through a temporary name.
        let sameFile = name.compare(activePack, options: .caseInsensitive) == .orderedSame
        guard !name.isEmpty, name.count <= 80, !name.hasPrefix("."), !name.contains("/"), !name.contains(":"),
              sameFile || !FileManager.default.fileExists(atPath: target.path) else { throw BadName() }
        if sameFile {
            let temporary = packsFolder.appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.moveItem(at: folder, to: temporary)
            try FileManager.default.moveItem(at: temporary, to: target)
        } else {
            try FileManager.default.moveItem(at: folder, to: target)
        }
        // The saved undo steps point to the old name.
        history = []
        activate(name)
    }

    func duplicatePack() throws {
        if let builtIn { return try copyBuiltIn(builtIn) }
        guard let folder = activePackFolder else { return }
        let target = Self.freeFolder(String(localized: "\(activePack) copy"), in: packsFolder)
        try FileManager.default.copyItem(at: folder, to: target)
        use(target.lastPathComponent)
    }

    /// A ready-made pack becomes a user folder, with one image per app installed or in the dock: from there
    /// it can be adjusted, have images replaced and be exported. Draws on another queue; the new pack is put
    /// into use at the end.
    private func copyBuiltIn(_ pack: BuiltInPack) throws {
        guard !isCopying else { return }
        let name = String(localized: "\(pack.title) copy")
        // Name with a dot until finished: a half-done pack doesn't show in the list.
        let temporary = packsFolder.appendingPathComponent(Self.halfCopyPrefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        var apps = InstalledApp.all().map { URL(fileURLWithPath: $0.path) }
        apps += DockStore.shared.entries.compactMap { $0.app?.url }.filter { BrowserPin($0) == nil }
        apps.append(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
        isCopying = true
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            func write(_ image: NSImage, _ name: String) throws {
                guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                try png.write(to: temporary.appendingPathComponent(name + ".png"), options: .atomic)
            }
            let result = Result {
                for url in apps {
                    try autoreleasepool {
                        let key = key(for: url)
                        // Without an identifier the key is the path: the image goes by the file name.
                        try write(BuiltInIcons.image(pack, url: url, key: key),
                                  key.contains("/") ? url.deletingPathExtension().lastPathComponent : key)
                    }
                }
                try write(BuiltInIcons.image(pack, url: packsFolder, key: ""), "folder")
                try write(BuiltInIcons.trash(pack, full: false), "trash")
                try write(BuiltInIcons.trash(pack, full: true), "trash-full")
                // Chosen only at the end: a pack with that name may have appeared while drawing.
                let target = Self.freeFolder(name, in: packsFolder)
                try FileManager.default.moveItem(at: temporary, to: target)
                return target
            }
            DispatchQueue.main.async {
                self.isCopying = false
                switch result {
                // If the user switched packs while it was drawing, stay on that one.
                case .success(let target) where self.activePack == pack.id: self.use(target.lastPathComponent)
                case .success: self.reloadPacks()
                case .failure(let error):
                    NSLog("MeuDock: copying the ready-made pack failed: \(error.localizedDescription)")
                    try? FileManager.default.removeItem(at: temporary)
                }
            }
        }
    }

    /// A folder with the images and the adjustment, which "Import folder…" reads back. Never writes over:
    /// if the destination exists, the name gets a number.
    func exportPack(to destination: URL) throws {
        guard let folder = activePackFolder else { return }
        let target = Self.freeFolder(destination.lastPathComponent, in: destination.deletingLastPathComponent())
        try FileManager.default.copyItem(at: folder, to: target)
    }

    var packImages: [URL] { activePackFolder.map(Self.imageFiles) ?? [] }

    /// Puts images into the active pack; one that had the same name goes to the Trash.
    func addImages(_ files: [URL]) throws {
        guard let folder = activePackFolder else { return }
        defer { activate(activePack) }
        let inside = folder.resolvingSymlinksInPath().path
        for file in files {
            let source = file.resolvingSymlinksInPath()
            // Past the limit the pack would never read the new one, and the old one would already be in the Trash.
            guard source.deletingLastPathComponent().path != inside, Self.extensions.contains(source.pathExtension.lowercased()),
                  (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap({ $0 }).map({ $0 <= Self.maxFileSize }) == true,
                  NSImage(contentsOf: source) != nil else { continue }
            let stem = file.deletingPathExtension().lastPathComponent
            for old in Self.imageFiles(in: folder)
            where Self.normalize(old.deletingPathExtension().lastPathComponent) == Self.normalize(stem) {
                try FileManager.default.trashItem(at: old, resultingItemURL: nil)
            }
            try FileManager.default.copyItem(at: source, to: folder.appendingPathComponent(stem + "." + source.pathExtension))
        }
    }

    func removeImage(_ file: URL) {
        do { try FileManager.default.trashItem(at: file, resultingItemURL: nil) } catch {
            NSLog("MeuDock: removing the image from the pack failed: \(error)")
        }
        activate(activePack)
    }

    /// The pack goes to the Trash; it isn't deleted.
    func removeActivePack() {
        guard let folder = activePackFolder else { return }
        do { try FileManager.default.trashItem(at: folder, resultingItemURL: nil) } catch {
            NSLog("MeuDock: removing the pack failed: \(error)")
        }
        history = []
        activate("")
    }

    /// Some icon changed: empties the cache and tells the dock to redraw.
    func changed() {
        lock.lock()
        generation += 1
        lock.unlock()
        styled.removeAllObjects()
        IconCache.shared.invalidate()
        revision += 1
    }
}

/// Composes an icon's PNG from the artwork and the recipe.
enum IconRenderer {
    static let side = 512
    /// Same proportion as the macOS icon grid: the plate takes 824 of 1024.
    private static let plateSide = CGFloat(side) * 824 / 1024

    static func image(art: NSImage, recipe: IconRecipe) -> NSImage? {
        render(art: art, recipe: recipe).map { NSImage(cgImage: $0, size: NSSize(width: side, height: side)) }
    }

    static func png(art: NSImage, recipe: IconRecipe) -> Data? {
        render(art: art, recipe: recipe).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }

    /// An emoji or a letter as artwork, in white when the character has no color of its own.
    static func glyph(_ text: String) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let font = NSFont.systemFont(ofSize: rect.height * 0.74, weight: .bold)
            let rounded = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: font.pointSize) }
            let string = NSAttributedString(string: String(text.prefix(1)),
                                            attributes: [.font: rounded ?? font, .foregroundColor: NSColor.white])
            let size = string.size()
            string.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
            return true
        }
    }

    /// Only one: the editor rebuilds the preview on every step of the size control.
    private static let ciContext = CIContext()

    private static func context() -> CGContext? {
        CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func render(art: NSImage, recipe: IconRecipe) -> CGImage? {
        guard let canvas = context() else { return nil }
        let full = CGRect(x: 0, y: 0, width: side, height: side)
        var area = full
        if recipe.plate != .none {
            area = full.insetBy(dx: (CGFloat(side) - plateSide) / 2, dy: (CGFloat(side) - plateSide) / 2)
            let path: CGPath
            switch recipe.shape {
            case .rounded: path = CGPath(roundedRect: area, cornerWidth: area.width * 0.225, cornerHeight: area.width * 0.225, transform: nil)
            case .circle: path = CGPath(ellipseIn: area, transform: nil)
            case .square: path = CGPath(rect: area, transform: nil)
            }
            canvas.addPath(path)
            canvas.clip()
            let top = color(recipe.plateTop).cgColor
            let bottom = recipe.plate == .gradient ? color(recipe.plateBottom).cgColor : top
            if let gradient = CGGradient(colorsSpace: nil, colors: [top, bottom] as CFArray, locations: nil) {
                canvas.drawLinearGradient(gradient, start: CGPoint(x: area.midX, y: area.maxY),
                                          end: CGPoint(x: area.midX, y: area.minY), options: [])
            }
        }
        guard let layer = artLayer(art, in: area, recipe: recipe) else { return nil }
        canvas.draw(layer, in: full)
        return canvas.makeImage()
    }

    /// The artwork alone, already at its size and color, over a transparent background.
    private static func artLayer(_ art: NSImage, in area: CGRect, recipe: IconRecipe) -> CGImage? {
        guard let layer = context(), art.size.width > 0, art.size.height > 0 else { return nil }
        let fit = min(area.width / art.size.width, area.height / art.size.height) * recipe.scale
        let size = CGSize(width: art.size.width * fit, height: art.size.height * fit)
        var rect = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: layer, flipped: false)
        NSGraphicsContext.current?.imageInterpolation = .high
        art.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        rect = CGRect(x: 0, y: 0, width: side, height: side)
        switch recipe.tint {
        case .original:
            break
        case .silhouette:
            layer.setBlendMode(.sourceIn)
            layer.setFillColor(color(recipe.tintColor).cgColor)
            layer.fill(rect)
        case .gray, .mono:
            guard let image = layer.makeImage() else { return nil }
            let tone = recipe.tint == .gray ? NSColor(white: 0.7, alpha: 1) : color(recipe.tintColor)
            let output = CIImage(cgImage: image).applyingFilter("CIColorMonochrome", parameters: [
                kCIInputColorKey: CIColor(cgColor: tone.cgColor), kCIInputIntensityKey: 1.0,
            ])
            return ciContext.createCGImage(output, from: rect)
        }
        return layer.makeImage()
    }

    static func color(_ hex: String) -> NSColor {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    static func hex(_ color: NSColor) -> String {
        guard let rgb = color.usingColorSpace(.sRGB) else { return "#000000" }
        func part(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", part(rgb.redComponent), part(rgb.greenComponent), part(rgb.blueComponent))
    }
}
