import AppKit
import QuickLookThumbnailing
import SwiftUI

// MARK: Store

struct RecentFile: Identifiable, Equatable {
    let url: URL
    let name: String
    let date: Date
    let size: Int?
    let isFolder: Bool
    /// Download still in progress (Safari, Chrome, Firefox and others leave an extension of their own).
    let isPartial: Bool
    var id: String { url.path }
}

/// The files that arrived last in a folder (Downloads by default), updated when it changes.
final class RecentFilesStore: ObservableObject {
    static let shared = RecentFilesStore()

    @Published private(set) var files: [RecentFile] = []
    @Published private(set) var noAccess = false
    @Published private(set) var missing = false

    private var source: DispatchSourceFileSystemObject?
    private var poll: Timer?
    private var started = false
    private var pendingReload: DispatchWorkItem?
    private let queue = DispatchQueue(label: "MeuDock.recentFiles", qos: .utility)

    private static let partialExtensions: Set<String> = ["crdownload", "download", "part", "partial", "opdownload", "tmp"]

    var folder: URL { URL(fileURLWithPath: SearchSettings.shared.recentFolder, isDirectory: true) }
    var folderName: String { FileManager.default.displayName(atPath: folder.path) }

    func start() {
        guard !started else { return }
        started = true
        watch()
        reload()
    }

    func folderChanged() {
        guard started else { return }
        watch()
        reload()
    }

    /// Watches the folder: any file added, deleted or renamed triggers a reread.
    private func watch() {
        source?.cancel()
        source = nil
        let fd = Darwin.open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in self?.scheduleReload() }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        self.source = source
    }

    private func scheduleReload() {
        pendingReload?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reload() }
        pendingReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func reload() {
        let folder = folder
        let limit = SearchSettings.shared.recentCount
        queue.async { [weak self] in
            let result = Self.read(folder, limit: limit)
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let files):
                    if files != self.files { self.files = files }
                    self.noAccess = false
                    self.missing = false
                case .failure(let error):
                    self.files = []
                    let code = (error as NSError).code
                    self.missing = code == NSFileReadNoSuchFileError || code == NSFileNoSuchFileError
                    self.noAccess = !self.missing
                }
                self.updatePoll()
                // A folder that didn't exist may have been created; or access granted.
                if self.source == nil { self.watch() }
            }
        }
    }

    /// With a download in progress, rereads every 2 s to follow the size and the end.
    private func updatePoll() {
        let needs = files.contains(where: \.isPartial) || noAccess || missing
        if needs, poll == nil {
            poll = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.reload() }
        } else if !needs {
            poll?.invalidate()
            poll = nil
        }
    }

    private static func read(_ folder: URL, limit: Int) -> Result<[RecentFile], Error> {
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .creationDateKey, .contentModificationDateKey,
                                      .isDirectoryKey, .isPackageKey, .fileSizeKey, .localizedNameKey]
        do {
            let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            let files: [RecentFile] = urls.compactMap { url in
                guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
                if url.lastPathComponent == "Icon\r" { return nil }
                let date = values.addedToDirectoryDate ?? values.creationDate ?? values.contentModificationDate ?? .distantPast
                let partial = partialExtensions.contains(url.pathExtension.lowercased())
                let isFolder = values.isDirectory == true && values.isPackage != true && !partial
                return RecentFile(url: url, name: values.localizedName ?? url.lastPathComponent, date: date,
                                  size: values.fileSize, isFolder: isFolder, isPartial: partial)
            }
            return .success(Array(files.sorted { $0.date > $1.date }.prefix(limit)))
        } catch {
            return .failure(error)
        }
    }

    // MARK: Actions

    func open(_ file: RecentFile) {
        WidgetPanelController.shared.close()
        NSWorkspace.shared.open(file.url)
    }

    func reveal(_ file: RecentFile) {
        WidgetPanelController.shared.close()
        NSWorkspace.shared.activateFileViewerSelecting([file.url])
    }

    func openFolder() {
        WidgetPanelController.shared.close()
        NSWorkspace.shared.open(folder)
    }

    func trash(_ file: RecentFile) {
        NSWorkspace.shared.recycle([file.url]) { [weak self] _, _ in self?.reload() }
    }

    static func chooseFolder() {
        WidgetPanelController.shared.close()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Use this folder")
        panel.message = String(localized: "Choose the folder the Recent files widget follows.")
        panel.directoryURL = URL(fileURLWithPath: SearchSettings.shared.recentFolder)
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            SearchSettings.shared.recentFolder = url.path
        }
    }

    static let quickFolders: [(String, String)] = [
        ("Downloads", "Downloads"), (String(localized: "Desktop"), "Desktop"), (String(localized: "Documents"), "Documents"),
    ]
}

// MARK: Thumbnails

/// Quick Look thumbnails, stored by path, date and size.
final class FileThumbnails {
    static let shared = FileThumbnails()
    private let cache = NSCache<NSString, NSImage>()

    func cached(_ url: URL, date: Date, side: CGFloat) -> NSImage? {
        cache.object(forKey: key(url, date, side))
    }

    func load(_ url: URL, date: Date, side: CGFloat) async -> NSImage? {
        if let image = cached(url, date: date, side: side) { return image }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side), scale: scale,
                                                   representationTypes: [.thumbnail, .icon])
        guard let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return nil }
        let image = representation.nsImage
        cache.setObject(image, forKey: key(url, date, side))
        return image
    }

    private func key(_ url: URL, _ date: Date, _ side: CGFloat) -> NSString {
        "\(url.path)|\(date.timeIntervalSince1970)|\(Int(side))" as NSString
    }
}

struct FileThumbView: View {
    let file: RecentFile
    let side: CGFloat
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image = image ?? FileThumbnails.shared.cached(file.url, date: file.date, side: side) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path)).resizable().aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: side, height: side)
        .task(id: file.id + "\(file.date.timeIntervalSince1970)") {
            guard !file.isPartial else { return }
            image = await FileThumbnails.shared.load(file.url, date: file.date, side: side)
        }
    }
}

// MARK: Dock face

/// Two-icon face: the latest thumbnails fanned out, the folder name and the newest file.
struct RecentFilesFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = RecentFilesStore.shared

    var body: some View {
        WidgetCard(size: size) {
            Group {
                if vertical {
                    VStack(spacing: size * 0.06) { stack; caption }
                } else {
                    HStack(spacing: size * 0.1) { stack; caption.frame(maxWidth: .infinity, alignment: .leading) }
                }
            }
            .padding(size * 0.1)
        }
        .faceService { store.start() }
    }

    private var stack: some View {
        let side = size * 0.8
        let shown = Array(store.files.prefix(3).reversed())
        return ZStack {
            if shown.isEmpty {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: side * 0.5, weight: .light))
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, file in
                let depth = CGFloat(shown.count - 1 - index)
                FileThumbView(file: file, side: side * 0.78)
                    .rotationEffect(.degrees(Double(depth) * -9))
                    .offset(x: -depth * side * 0.08, y: -depth * side * 0.03)
                    .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
            }
        }
        .frame(width: side, height: side)
    }

    private var caption: some View {
        VStack(alignment: vertical ? .center : .leading, spacing: 1) {
            FaceFit(store.folderName)
                .faceFont(size * 0.16, weight: .semibold)
                .foregroundStyle(.secondary)
            Text(store.files.first?.name ?? String(localized: "Nothing new"))
                .faceFont(size * 0.19, weight: .medium)
                .lineLimit(vertical || FaceText.isCompact(size) ? 1 : 2)
                .truncationMode(.middle)
        }
        .multilineTextAlignment(vertical ? .center : .leading)
    }
}

// MARK: Panel

struct RecentFilesPanel: View {
    @ObservedObject private var store = RecentFilesStore.shared
    @ObservedObject private var settings = SearchSettings.shared

    private let columns = Array(repeating: GridItem(.fixed(108), spacing: 10), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            content
        }
        .frame(width: 462)
        .onAppear {
            store.start()
            store.reload()
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: store.folder.path))
                .resizable()
                .frame(width: 22, height: 22)
            Text(store.folderName).dockFont(.headline)
            Spacer()
            Button { store.openFolder() } label: {
                Image(systemName: "folder").font(.title3)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Open folder in Finder")
            Menu {
                ForEach(RecentFilesStore.quickFolders, id: \.1) { title, name in
                    let path = (NSHomeDirectory() as NSString).appendingPathComponent(name)
                    Toggle(title, isOn: Binding(
                        get: { settings.recentFolder == path },
                        set: { if $0 { settings.recentFolder = path } }
                    ))
                }
                Button("Other folder…") { RecentFilesStore.chooseFolder() }
                Divider()
                Picker("Show", selection: $settings.recentCount) {
                    ForEach(SearchSettings.recentCounts, id: \.self) { Text("\($0) files").tag($0) }
                }
                Divider()
                Button("Open folder in Finder") { store.openFolder() }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    @ViewBuilder private var content: some View {
        if store.noAccess {
            message("lock", String(localized: "MeuDock doesn't have access to \(store.folderName).")) {
                Button("Open System Settings") {
                    WidgetPanelController.shared.close()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        } else if store.missing {
            message("questionmark.folder", String(localized: "The folder \((settings.recentFolder as NSString).abbreviatingWithTildeInPath) doesn't exist.")) {
                Button("Choose another folder…") { RecentFilesStore.chooseFolder() }
            }
        } else if store.files.isEmpty {
            message("tray", String(localized: "Nothing new in \(store.folderName).")) { EmptyView() }
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(store.files) { file in card(file) }
                }
            }
            .frame(height: min(CGFloat((store.files.count + 3) / 4) * 142, 430))
        }
    }

    private func message<Extra: View>(_ symbol: String, _ text: String, @ViewBuilder extra: () -> Extra) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.title).foregroundStyle(.tertiary)
            Text(text).dockFont(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            extra()
        }
        .frame(maxWidth: .infinity, minHeight: 130)
    }

    private func card(_ file: RecentFile) -> some View {
        RecentFileCard(file: file)
            .onTapGesture(count: 1) { store.open(file) }
            .onDrag { NSItemProvider(object: file.url as NSURL) }
            .contextMenu {
                Button("Open") { store.open(file) }
                Button("Show in Finder") { store.reveal(file) }
                Divider()
                Button("Copy") { FileActions.copyFile(file.url) }
                Button("Copy path") { FileActions.copyPath(file.url) }
                Divider()
                Button("Move to Trash") { store.trash(file) }
            }
            .help(file.name)
    }
}

struct RecentFileCard: View {
    let file: RecentFile
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 5) {
            ZStack(alignment: .bottomTrailing) {
                FileThumbView(file: file, side: 72)
                    .opacity(file.isPartial ? 0.5 : 1)
                if file.isPartial {
                    ProgressView().controlSize(.small)
                        .padding(3)
                        .background(Circle().fill(.background))
                }
            }
            .frame(width: 84, height: 78)
            Text(file.name)
                .dockFont(.caption.weight(.medium))
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .frame(height: 30, alignment: .top)
            Text(detail)
                .dockFont(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(6)
        .frame(width: 108, height: 136)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.1 : 0.04))
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    private var detail: String {
        if file.isPartial { return String(localized: "Downloading…") }
        let ago = ClipText.ago(file.date)
        guard !file.isFolder, let size = file.size else { return ago }
        return "\(ago) · \(ClipText.bytes(size))"
    }
}
