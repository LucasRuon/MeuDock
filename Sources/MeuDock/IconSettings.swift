import AppKit
import SwiftUI

/// Settings › Icons: the pack in use (with its actions) and app-by-app icon replacement.
struct IconSettingsSection: View {
    private enum Filter: String, CaseIterable, Identifiable {
        case dock, all, edited
        var id: String { rawValue }
        var title: String {
            self == .dock ? String(localized: "In the Dock") : self == .all ? String(localized: "All apps") : String(localized: "Edited")
        }
    }

    private struct Row: Identifiable {
        let id: String
        let url: URL
        let name: String
        /// Key in `customs`, when the icon was changed.
        let key: String?
    }

    /// Pack images shown in the grid; the rest can be seen in Finder.
    private static let shownImages = 60

    @ObservedObject private var icons = IconStore.shared
    @ObservedObject private var store = DockStore.shared
    @State private var error: String?
    @State private var newName: String?
    @State private var filter = Filter.dock
    @State private var search = ""
    @State private var installed: [URL] = []

    var body: some View {
        Group {
            packSection
            appSection
        }
        .onChange(of: icons.activePack) { newName = nil }
        .task {
            installed = await Task.detached { InstalledApp.all().map { URL(fileURLWithPath: $0.path) } }.value
        }
    }

    // MARK: Pack

    private var packSection: some View {
        Section("Icon pack") {
            cards
            Picker("Pack in use", selection: Binding(get: { icons.activePack }, set: { icons.use($0) })) {
                Text("None").tag("")
                ForEach(BuiltInPack.allCases) { Text($0.title).tag($0.id) }
                if !icons.packs.isEmpty { Divider() }
                ForEach(icons.packs, id: \.self) { Text($0).tag($0) }
            }
            HStack {
                Button("New pack") { perform { try icons.createPack() } }
                Button("Import folder…", action: importPack)
                Spacer()
                HoldButton(title: String(localized: "Hold to see the originals")) { icons.peek($0) }
                Button("Undo") { icons.undo() }.disabled(!icons.canUndo)
            }
            if icons.builtIn != nil {
                HStack {
                    Text("Pack drawn by MeuDock, with nothing to adjust.").foregroundStyle(.secondary)
                    Spacer()
                    if icons.isCopying { ProgressView().controlSize(.small) }
                    Button("Make an editable copy") { perform { try icons.duplicatePack() } }
                        .disabled(icons.isCopying)
                }
            }
            if let folder = icons.activePackFolder {
                HStack {
                    Button("Adjust pack…") { IconEditorWindow.shared.showStyle() }
                    Button("Rename…") { newName = icons.activePack }
                    Button("Duplicate") { perform { try icons.duplicatePack() } }
                    Button("Export…", action: exportPack)
                }
                if newName != nil {
                    HStack {
                        TextField("Pack name", text: Binding(get: { newName ?? "" }, set: { newName = $0 }))
                            .onSubmit(rename)
                        Button("Rename", action: rename)
                        Button("Cancel") { newName = nil }
                    }
                }
                HStack {
                    Button("Add images…", action: addImages)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                    Button(String(localized: "Move to Trash (icon pack)", defaultValue: "Move to Trash")) { icons.removeActivePack() }
                }
                images
            }
            Text("Each image applies to the app with the same file name (Safari.png, Google Chrome.svg, com.apple.mail.icns). folder, trash and trash-full apply to folders and the Trash.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
    }

    /// The ready-made packs, each shown on six system apps.
    private var cards: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
            card("", title: String(localized: "Original"), pack: nil)
            ForEach(BuiltInPack.allCases) { card($0.id, title: $0.title, pack: $0) }
        }
    }

    private func card(_ id: String, title: String, pack: BuiltInPack?) -> some View {
        let chosen = icons.activePack == id
        return Button { icons.use(id) } label: {
            VStack(spacing: 4) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(22), spacing: 2), count: 3), spacing: 2) {
                    ForEach(Self.samples, id: \.url) { sample in
                        Image(nsImage: pack.map { BuiltInIcons.image($0, url: sample.url, key: sample.key) }
                              ?? NSWorkspace.shared.icon(forFile: sample.url.path))
                            .resizable().interpolation(.high).frame(width: 22, height: 22)
                    }
                }
                Text(title).font(.caption).lineLimit(1)
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: chosen ? 2 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private static let samples: [(url: URL, key: String)] = [
        ("/System/Library/CoreServices/Finder.app", "com.apple.finder"),
        ("/Applications/Safari.app", "com.apple.Safari"),
        ("/System/Applications/Mail.app", "com.apple.mail"),
        ("/System/Applications/Calendar.app", "com.apple.iCal"),
        ("/System/Applications/Music.app", "com.apple.Music"),
        ("/System/Applications/System Settings.app", "com.apple.systempreferences"),
    ].map { (URL(fileURLWithPath: $0.0), $0.1) }

    @ViewBuilder private var images: some View {
        let files = icons.packImages
        if !files.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], spacing: 10) {
                ForEach(files.prefix(Self.shownImages), id: \.self) { file in
                    cell(NSImage(contentsOf: file) ?? NSImage(), name: file.deletingPathExtension().lastPathComponent)
                        .overlay(alignment: .topTrailing) {
                            Button { icons.removeImage(file) } label: {
                                Image(systemName: "minus.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, Color.red)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(localized: "Remove from pack"))
                            .padding(.trailing, 12)
                        }
                }
            }
            if files.count > Self.shownImages {
                Text("And \(files.count - Self.shownImages) more, in the pack’s folder.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Apps

    private var appSection: some View {
        Section("Each app’s icon") {
            Picker("Show", selection: $filter) {
                ForEach(Filter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            TextField("Search apps", text: $search)
            let rows = rows
            if rows.isEmpty {
                Text("Nothing found.").foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], spacing: 10) {
                    ForEach(rows) { row in appCell(row) }
                }
            }
            Text("Click an app to change its icon. You can also right-click it in the dock and choose Edit Icon.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var rows: [Row] {
        let rows: [Row]
        switch filter {
        case .edited:
            rows = icons.customs.map { Row(id: $0.key, url: URL(fileURLWithPath: $0.value.path), name: $0.value.name, key: $0.key) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .dock:
            rows = store.entries.compactMap { entry -> URL? in
                if case .folder(let url) = entry.kind { return url }
                return entry.app.flatMap { BrowserPin($0.url) == nil ? $0.url : nil }
            }.map(row)
        case .all:
            rows = ([finderURL] + installed).map(row)
        }
        let text = search.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? rows : rows.filter { $0.name.localizedStandardContains(text) }
    }

    private func row(_ url: URL) -> Row {
        let key = icons.key(for: url)
        return Row(id: url.path, url: url, name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""),
                   key: icons.customs[key] != nil ? key : nil)
    }

    private func appCell(_ row: Row) -> some View {
        // Deleted app: only the stored PNG remains, and it can only be restored.
        let exists = FileManager.default.fileExists(atPath: row.url.path)
        let image = exists ? IconCache.shared.icon(for: row.url)
            : row.key.flatMap { icons.customs[$0] }.flatMap { icons.sourceImage($0.file) } ?? NSImage()
        return Button { if exists { IconEditorWindow.shared.show(row.url) } } label: {
            cell(image, name: row.name)
                .overlay(alignment: .topTrailing) {
                    if row.key != nil {
                        Circle().fill(Color.accentColor).frame(width: 8, height: 8).padding(.trailing, 16)
                    }
                }
                .opacity(exists ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let key = row.key { Button("Restore") { icons.reset(key: key) } }
        }
    }

    private func cell(_ image: NSImage, name: String) -> some View {
        VStack(spacing: 4) {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit().frame(width: 40, height: 40)
            Text(name).font(.caption).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    // MARK: Actions

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func rename() {
        guard let name = newName else { return }
        perform {
            try icons.renamePack(to: name)
            newName = nil
        }
    }

    private func importPack() {
        guard let folder = IconEditorWindow.choose(folder: true) else { return }
        perform { try icons.importPack(from: folder) }
    }

    private func exportPack() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = icons.activePack
        panel.prompt = String(localized: "Export")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        perform { try icons.exportPack(to: destination) }
    }

    private func addImages() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = IconStore.imageTypes
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Add")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        perform { try icons.addImages(panel.urls) }
    }
}
