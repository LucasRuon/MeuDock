import AppKit
import SwiftUI

/// Reading of a dock folder, for the menu and for the grid.
enum FolderContents {
    struct Item: Identifiable, Equatable {
        let url: URL
        /// Where the item points, if it is a shortcut (alias or symbolic link); otherwise, `url` itself.
        let target: URL
        let name: String
        let date: Date
        /// Directory, including packages (.app, .rtfd): the icon comes from the system, not from Quick Look.
        let isDirectory: Bool
        /// A real folder: in the grid, a click goes into it.
        let isFolder: Bool
        var id: String { url.path }
    }

    struct Listing: Equatable {
        let items: [Item]
        /// How many were left beyond the limit.
        let hidden: Int
    }

    /// Folder contents, most recent first, like Apple's Dock stack sorted by date added.
    static func read(_ folder: URL, limit: Int) -> Result<Listing, Error> {
        let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .creationDateKey, .isDirectoryKey, .isPackageKey, .isAliasFileKey]
        do {
            // Listing by URL doesn't follow a symbolic link on the folder itself.
            let urls = try FileManager.default.contentsOfDirectory(
                at: folder.resolvingSymlinksInPath(), includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            let entries = urls.map { url -> (url: URL, date: Date, values: URLResourceValues?) in
                let values = try? url.resourceValues(forKeys: Set(keys))
                return (url, values?.addedToDirectoryDate ?? values?.creationDate ?? .distantPast, values)
            }
            let items = entries.sorted { $0.date > $1.date }.prefix(limit).map { entry in
                // A shortcut counts as its target: one to a folder goes into it, one to an app takes its icon.
                var target = entry.url
                var values = entry.values
                if values?.isAliasFile == true, let resolved = try? URL(resolvingAliasFileAt: entry.url, options: [.withoutUI, .withoutMounting]) {
                    target = resolved
                    values = try? resolved.resourceValues(forKeys: Set(keys))
                }
                let isDirectory = values?.isDirectory == true
                return Item(url: entry.url, target: target, name: FileManager.default.displayName(atPath: entry.url.path), date: entry.date,
                            isDirectory: isDirectory, isFolder: isDirectory && values?.isPackage != true)
            }
            return .success(Listing(items: items, hidden: max(0, urls.count - limit)))
        } catch {
            return .failure(error)
        }
    }
}

// MARK: Panel

/// Grid of a dock folder. Clicking a file or app opens it; on a subfolder, goes into it.
struct FolderGridPanel: View {
    let root: URL
    /// Path traveled inside the folder, for the back button.
    @State private var path: [URL] = []
    @State private var state: Result<FolderContents.Listing, Error>?
    /// Changes to reread the folder after moving an item to the Trash.
    @State private var revision = 0

    nonisolated private static let limit = 300
    private static let cell = CGSize(width: 96, height: 108)
    private static let spacing: CGFloat = 8

    private var folder: URL { path.last ?? root }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            content
        }
        .frame(width: width)
        .task(id: "\(folder.path)#\(revision)") {
            // Off the main thread: a large folder, a network volume or the macOS access prompt
            // don't freeze the dock.
            let folder = folder
            let result = await Task.detached { FolderContents.read(folder, limit: Self.limit) }.value
            guard !Task.isCancelled else { return }
            state = result
        }
    }

    /// Four to seven columns, close to a square.
    private var columns: Int {
        let count = (try? state?.get())?.items.count ?? 0
        return min(max(Int(Double(count).squareRoot().rounded(.up)), 4), 7)
    }

    private var width: CGFloat {
        CGFloat(columns) * Self.cell.width + CGFloat(columns - 1) * Self.spacing
    }

    private var header: some View {
        HStack(spacing: 8) {
            if !path.isEmpty {
                Button { show { path.removeLast() } } label: {
                    Image(systemName: "chevron.left").font(.title3.weight(.semibold))
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Back")
            }
            Image(nsImage: IconCache.shared.icon(for: folder))
                .resizable()
                .frame(width: 22, height: 22)
            Text(FileManager.default.displayName(atPath: folder.path))
                .dockFont(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button { open(folder) } label: {
                Image(systemName: "arrow.up.forward.square").font(.title3)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Open folder in Finder")
        }
    }

    @ViewBuilder private var content: some View {
        switch state {
        case nil:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 130)
        case .failure:
            message("lock", String(localized: "Couldn't read this folder."))
        case .success(let listing) where listing.items.isEmpty:
            message("tray", String(localized: "Empty folder."))
        case .success(let listing):
            grid(listing)
        }
    }

    private func grid(_ listing: FolderContents.Listing) -> some View {
        let rows = (listing.items.count + columns - 1) / columns
        // Up to four rows; an extra half row showing indicates there is more to scroll.
        let visible = rows > 4 ? 4.5 : CGFloat(rows)
        return VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.cell.width), spacing: Self.spacing), count: columns),
                          spacing: Self.spacing) {
                    ForEach(listing.items) { item in cell(item) }
                }
            }
            .frame(height: visible * Self.cell.height + (visible.rounded(.up) - 1) * Self.spacing)
            .id(folder.path)
            if listing.hidden > 0 {
                Text("\(listing.hidden) more in Finder")
                    .dockFont(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func message(_ symbol: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.title).foregroundStyle(.tertiary)
            Text(text).dockFont(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 130)
    }

    private func cell(_ item: FolderContents.Item) -> some View {
        FolderCell(item: item, size: Self.cell)
            .onTapGesture {
                if item.isFolder { show { path.append(item.target) } } else { open(item.url) }
            }
            .onDrag { NSItemProvider(object: item.url as NSURL) }
            .contextMenu {
                Button("Open") { open(item.url) }
                Button("Show in Finder") {
                    WidgetPanelController.shared.close()
                    NSWorkspace.shared.activateFileViewerSelecting([item.url])
                }
                Divider()
                Button("Copy") { FileActions.copyFile(item.url) }
                Button("Copy path") { FileActions.copyPath(item.url) }
                Divider()
                Button("Move to Trash") {
                    NSWorkspace.shared.recycle([item.url]) { _, _ in revision += 1 }
                }
            }
            .help(item.name)
    }

    /// Folder change inside the panel.
    private func show(_ change: () -> Void) {
        state = nil
        change()
    }

    private func open(_ url: URL) {
        WidgetPanelController.shared.close()
        NSWorkspace.shared.open(url)
    }
}

private struct FolderCell: View {
    let item: FolderContents.Item
    let size: CGSize
    @State private var hovering = false
    @State private var thumbnail: NSImage?

    private static let side: CGFloat = 60

    var body: some View {
        VStack(spacing: 4) {
            icon.frame(width: Self.side, height: Self.side)
            Text(item.name)
                .dockFont(.caption.weight(.medium))
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .frame(height: 30, alignment: .top)
        }
        .padding(.horizontal, 4)
        .frame(width: size.width, height: size.height)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.1 : 0))
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .task {
            guard !item.isDirectory else { return }
            thumbnail = await FileThumbnails.shared.load(item.target, date: item.date, side: Self.side)
        }
    }

    private var icon: some View {
        // Without a thumbnail (folder, app or while loading), the item's icon, with the user's replacement.
        Image(nsImage: thumbnail ?? IconCache.shared.icon(for: item.target))
            .resizable()
            .aspectRatio(contentMode: .fit)
    }
}
