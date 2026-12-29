import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: Dock face

/// Two-icon face: what was copied last.
struct ClipboardFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = ClipboardStore.shared
    @ObservedObject private var settings = ClipboardSettings.shared

    var body: some View {
        WidgetCard(size: size) {
            Group {
                if vertical {
                    VStack(spacing: size * 0.06) { preview; caption }
                } else {
                    HStack(spacing: size * 0.1) { preview; caption.frame(maxWidth: .infinity, alignment: .leading) }
                }
            }
            .padding(size * 0.1)
        }
        .faceService { store.start() }
    }

    private var preview: some View {
        let side = size * 0.8
        return ZStack(alignment: .bottomTrailing) {
            if let item = store.latest {
                ClipThumb(item: item, side: side)
            } else {
                RoundedRectangle(cornerRadius: side * 0.22, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
                    .overlay(Image(systemName: "doc.on.clipboard").font(.system(size: side * 0.42)).foregroundStyle(.secondary))
            }
            if settings.paused || !settings.enabled {
                Image(systemName: "pause.circle.fill")
                    .font(.system(size: side * 0.3))
                    .foregroundStyle(.white, .orange)
                    .offset(x: side * 0.08, y: side * 0.08)
            }
        }
        .frame(width: side, height: side)
    }

    private var caption: some View {
        VStack(alignment: vertical ? .center : .leading, spacing: 1) {
            FaceFit(settings.paused ? String(localized: "Paused (capture)", defaultValue: "Paused") : String(localized: "Last copy"))
                .faceFont(size * 0.16, weight: .semibold)
                .foregroundStyle(.secondary)
            Text(store.latest.map(ClipText.short) ?? String(localized: "Nothing copied"))
                .faceFont(size * 0.19, weight: .medium)
                .lineLimit(vertical || FaceText.isCompact(size) ? 1 : 2)
                .blur(radius: store.latest?.isBlurred == true ? 3 : 0)
        }
        .multilineTextAlignment(vertical ? .center : .leading)
    }
}

/// One-icon faces: the whole history and the quick copies.
struct ClipboardIconFace: View {
    let style: WidgetStyle
    let size: CGFloat
    @ObservedObject private var settings = ClipboardSettings.shared

    var body: some View {
        Image(systemName: style == .quickCopies ? "doc.on.doc.fill" : "list.clipboard.fill")
            .font(.system(size: size * 0.42))
            .foregroundStyle(.primary.opacity(settings.paused || !settings.enabled ? 0.35 : 0.85))
            .overlay(alignment: .bottomTrailing) {
                if settings.paused || !settings.enabled {
                    Image(systemName: "pause.circle.fill")
                        .font(.system(size: size * 0.22))
                        .foregroundStyle(.white, .orange)
                        .offset(x: size * 0.1, y: size * 0.06)
                }
            }
            .faceService { ClipboardStore.shared.start() }
    }
}

/// The short list: the latest copies, one click copies again.
struct ClipboardQuickPanel: View {
    @ObservedObject private var store = ClipboardStore.shared
    @ObservedObject private var settings = ClipboardSettings.shared

    static let limit = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                PanelTitle(fallback: String(localized: "Recent copies"))
                Spacer()
                PanelCloseButton()
            }
            .padding(.bottom, 4)
            let items = Array(store.items.filter(store.isAvailable).prefix(Self.limit))
            if items.isEmpty {
                Text(settings.enabled ? "Nothing copied yet." : "The clipboard history is off.")
                    .dockFont(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
                if !settings.enabled { ClipboardTurnOnButton() }
            }
            ForEach(items) { item in
                QuickCopyRow(item: item) {
                    store.copy(item)
                    WidgetPanelController.shared.close()
                }
            }
            Divider().padding(.vertical, 4)
            Button("Open the whole history") { (NSApp.delegate as? AppDelegate)?.openClipboard() }
                .buttonStyle(.borderless)
                .dockFont(.callout)
        }
        .frame(width: 300, alignment: .leading)
        .onAppear { store.start() }
    }
}

private struct QuickCopyRow: View {
    let item: ClipItem
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                ClipThumb(item: item, side: 28)
                Text(ClipText.short(item))
                    .dockFont(.callout)
                    .lineLimit(1)
                    .blur(radius: item.isBlurred ? 3 : 0)
                Spacer(minLength: 8)
                Text(ClipText.ago(item.lastCopiedAt)).dockFont(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(hovering ? 0.1 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Click to copy")
    }
}

/// Square thumbnail of an item (color, image, file icon or type symbol).
struct ClipThumb: View {
    let item: ClipItem
    let side: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.22, style: .continuous)
        Group {
            switch item.kind {
            case .color:
                shape.fill(Color(nsColor: ClipboardStore.color(hex: item.colorHex ?? "") ?? .gray))
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
            case .image:
                if let image = ClipboardStore.shared.thumbnail(item, maxPixels: 400) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: side, height: side).clipShape(shape)
                } else {
                    symbol("photo")
                }
            case .file:
                Image(nsImage: ClipText.fileIcon(item))
                    .resizable().aspectRatio(contentMode: .fit)
            case .link:
                symbol("link")
            case .text:
                symbol("text.alignleft")
            }
        }
        .frame(width: side, height: side)
        .blur(radius: item.isBlurred ? side * 0.08 : 0)
        .clipShape(shape)
    }

    private func symbol(_ name: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.22, style: .continuous)
        return shape.fill(Color.dockAccent.opacity(0.18))
            .overlay(Image(systemName: name).font(.system(size: side * 0.4, weight: .medium)).foregroundStyle(Color.dockAccent))
    }
}

/// Short text of the items.
enum ClipText {
    static func short(_ item: ClipItem) -> String {
        switch item.kind {
        case .text: return item.title.replacingOccurrences(of: "\n", with: " ")
        case .link: return item.title
        case .color: return item.colorHex ?? item.title
        case .image: return String(localized: "Image · ") + item.title
        case .file: return item.title
        }
    }

    static func ago(_ date: Date) -> String {
        let seconds = Date().timeIntervalSince(date)
        if seconds < 60 { return String(localized: "now") }
        if seconds < 3600 { return String(localized: "\(Int(seconds / 60)) min ago") }
        if seconds < 86400 { return String(localized: "\(Int(seconds / 3600)) h ago") }
        if Calendar.current.isDateInYesterday(date) { return String(localized: "yesterday") }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    static func bytes(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    static func fileIcon(_ item: ClipItem) -> NSImage {
        if let url = ClipboardStore.shared.fileURLs(item).first {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        if let path = item.originalPaths.first {
            let ext = (path as NSString).pathExtension
            return NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
        }
        return NSWorkspace.shared.icon(for: .data)
    }

    static func appIcon(_ bundleID: String?) -> NSImage? {
        guard let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

// MARK: Panel

/// Category palette.
let clipPalette = ["#FF6B6B", "#FFA94D", "#FFD43B", "#69DB7C", "#38D9A9", "#4DABF7", "#9775FA", "#F783AC", "#ADB5BD"]

struct ClipboardPanel: View {
    @ObservedObject private var store = ClipboardStore.shared
    @ObservedObject private var settings = ClipboardSettings.shared
    @State private var query = ""
    @State private var filter: ClipFilter = .all
    @State private var categoryID: UUID?
    @State private var confirmClear = false
    @State private var newCategory = false
    @State private var newName = ""
    @State private var newColor = clipPalette[5]
    @FocusState private var searchFocused: Bool
    @FocusState private var nameFocused: Bool

    private var filtered: [ClipItem] {
        let words = Self.fold(query).split(separator: " ").map(String.init)
        return store.items.filter { item in
            guard filter.includes(item) else { return false }
            if let categoryID, item.categoryID != categoryID { return false }
            guard !words.isEmpty else { return true }
            let hay = Self.fold([item.title, item.text ?? "", item.colorHex ?? "", item.originalPaths.joined(separator: " "),
                                 item.sourceApp ?? ""].joined(separator: " "))
            return words.allSatisfy { hay.contains($0) }
        }
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            toolbar
            chips
            if newCategory { categoryForm }
            if let error = store.lastError { banner(error) }
            if confirmClear { clearBanner }
            content
        }
        .frame(width: 760)
        .onAppear {
            store.start()
            DispatchQueue.main.async { searchFocused = true }
        }
    }

    // MARK: Top bar

    private var toolbar: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.on.clipboard").font(.title3).foregroundStyle(.secondary)
            PanelTitle(fallback: String(localized: "Clipboard")).fixedSize()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search the clipboard", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit { if let first = filtered.first { store.paste(first) } }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
            Button {
                settings.paused.toggle()
            } label: {
                Image(systemName: settings.paused ? "play.fill" : "pause.fill")
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .foregroundStyle(settings.paused ? Color.orange : .secondary)
            .help(settings.paused ? "Resume clipboard capture" : "Pause clipboard capture")
            Menu {
                Picker("Card size", selection: $settings.cardSize) {
                    ForEach(ClipCardSize.allCases) { Text($0.title).tag($0) }
                }
                Divider()
                Button(settings.paused ? String(localized: "Resume capture") : String(localized: "Pause capture (button)", defaultValue: "Pause capture")) { settings.paused.toggle() }
                Button("Clear history…") { confirmClear = true }
                Divider()
                Button("Clipboard settings…") {
                    WidgetPanelController.shared.close()
                    AppDelegate.shared?.showSettings(.clipboard)
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            PanelCloseButton()
        }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(ClipFilter.allCases) { option in
                    chip(option.title, selected: filter == option && categoryID == nil) {
                        filter = option
                        categoryID = nil
                    }
                }
                if !store.categories.isEmpty {
                    Divider().frame(height: 16)
                }
                ForEach(store.categories) { category in
                    chip(category.name, color: ClipboardStore.color(hex: category.colorHex), selected: categoryID == category.id) {
                        categoryID = categoryID == category.id ? nil : category.id
                        filter = .all
                    }
                    .contextMenu {
                        Button("Delete category", role: .destructive) {
                            if categoryID == category.id { categoryID = nil }
                            store.deleteCategory(category)
                        }
                    }
                }
                Button {
                    newCategory.toggle()
                    if newCategory { DispatchQueue.main.async { nameFocused = true } } else { searchFocused = true }
                } label: {
                    Label("New category", systemImage: "plus")
                        .dockFont(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().strokeBorder(Color.primary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [3])))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func chip(_ title: String, color: NSColor? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let color { Circle().fill(Color(nsColor: color)).frame(width: 8, height: 8) }
                Text(title)
            }
            .dockFont(.caption.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(selected ? Color.dockAccent : Color.primary.opacity(0.07)))
            .foregroundStyle(selected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private var categoryForm: some View {
        HStack(spacing: 10) {
            TextField("Category name", text: $newName)
                .textFieldStyle(.roundedBorder)
                .frame(width: 200)
                .focused($nameFocused)
                .onSubmit(createCategory)
            HStack(spacing: 6) {
                ForEach(clipPalette, id: \.self) { hex in
                    Circle()
                        .fill(Color(nsColor: ClipboardStore.color(hex: hex) ?? .gray))
                        .frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(Color.primary, lineWidth: newColor == hex ? 2 : 0))
                        .onTapGesture { newColor = hex }
                }
            }
            Spacer()
            Button("Cancel") { newCategory = false; newName = ""; searchFocused = true }
            Button("Create", action: createCategory)
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
    }

    private func createCategory() {
        if let category = store.createCategory(name: newName, colorHex: newColor) {
            categoryID = category.id
            filter = .all
        }
        newName = ""
        newCategory = false
        searchFocused = true
    }

    private func banner(_ text: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).dockFont(.callout)
            Spacer()
            Button("OK") { store.dismissError() }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
    }

    private var clearBanner: some View {
        let kept = store.items.filter(\.isKept).count
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Clear the clipboard history?").dockFont(.callout.weight(.semibold))
                Text(kept > 0 ? "Favorites and items with a category (\(kept)) stay, unless you clear everything."
                              : "This can't be undone.")
                    .dockFont(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel") { confirmClear = false }
            if kept > 0 {
                Button("Clear everything", role: .destructive) { store.clear(everything: true); confirmClear = false }
            }
            Button("Clear history") { store.clear(everything: false); confirmClear = false }
                .keyboardShortcut(.defaultAction)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
    }

    // MARK: Cards

    @ViewBuilder
    private var content: some View {
        let items = filtered
        let width = settings.cardSize.width
        if items.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "doc.on.clipboard").font(.largeTitle).foregroundStyle(.tertiary)
                Text(store.items.isEmpty ? "Copy something to start the history." : "No items found.")
                    .foregroundStyle(.secondary)
                if store.items.isEmpty && !settings.enabled {
                    Text("The clipboard history is off.").dockFont(.caption).foregroundStyle(.orange)
                    ClipboardTurnOnButton()
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: width * 1.15)
        } else {
            ScrollView(.horizontal, showsIndicators: true) {
                LazyHStack(spacing: 10) {
                    ForEach(items) { item in
                        ClipCard(item: item, width: width)
                    }
                }
                .padding(.bottom, 8)
            }
            .frame(height: width * 1.15 + 12)
            Text("Click to copy, double-click to paste into the front app. Return pastes the first one. Drag a card to drop it into another app.")
                .dockFont(.caption2)
                .foregroundStyle(.tertiary)
        }
    }
}

struct ClipCard: View {
    let item: ClipItem
    let width: CGFloat
    @ObservedObject private var store = ClipboardStore.shared
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let category = store.category(of: item)
        let available = store.isAvailable(item)
        VStack(alignment: .leading, spacing: 6) {
            header(category)
            preview
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .blur(radius: item.isBlurred ? 6 : 0)
                .opacity(available ? 1 : 0.4)
            footer(available)
        }
        .padding(10)
        .frame(width: width, height: width * 1.15)
        .background(shape.fill(Color.primary.opacity(hovered ? 0.11 : 0.07)))
        .overlay(shape.strokeBorder(category.flatMap { ClipboardStore.color(hex: $0.colorHex) }.map { Color(nsColor: $0) } ?? Color.primary.opacity(0.1),
                                    lineWidth: category == nil ? 0.5 : 1.5))
        .overlay {
            if store.justCopied == item.id {
                shape.fill(Color.dockAccent.opacity(0.85))
                    .overlay(Label("Copied", systemImage: "checkmark").dockFont(.callout.weight(.semibold)).foregroundStyle(.white))
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: store.justCopied)
        .contentShape(shape)
        .onHover { hovered = $0 }
        .onTapGesture(count: 2) { store.paste(item) }
        .onTapGesture { store.copy(item) }
        .onDrag { provider }
        .contextMenu { menu }
        .help(item.kind == .file ? item.originalPaths.joined(separator: "\n") : "")
    }

    private func header(_ category: ClipCategory?) -> some View {
        HStack(spacing: 5) {
            if let icon = ClipText.appIcon(item.sourceBundleID) {
                Image(nsImage: icon).resizable().frame(width: 16, height: 16)
            } else {
                Image(systemName: item.kind.symbol).font(.caption).foregroundStyle(.secondary).frame(width: 16)
            }
            Text(category?.name ?? item.kind.title)
                .dockFont(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if item.isFavorite {
                Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow)
            }
        }
    }

    @ViewBuilder
    private var preview: some View {
        switch item.kind {
        case .text:
            Text(item.text ?? item.title)
                .dockFont(.system(size: 11))
                .lineLimit(Int(width / 16))
        case .link:
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: "link.circle.fill").font(.title2).foregroundStyle(Color.dockAccent)
                Text(item.title).dockFont(.callout.weight(.semibold)).lineLimit(2)
                Text(item.text ?? "").dockFont(.caption2).foregroundStyle(.secondary).lineLimit(3)
            }
        case .color:
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: ClipboardStore.color(hex: item.colorHex ?? "") ?? .gray))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                Text(item.colorHex ?? "").dockFont(.system(.callout, design: .monospaced).weight(.semibold))
            }
        case .image:
            if let image = store.thumbnail(item, maxPixels: 500) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                unavailable
            }
        case .file:
            VStack(alignment: .leading, spacing: 6) {
                Image(nsImage: ClipText.fileIcon(item)).resizable().frame(width: width * 0.36, height: width * 0.36)
                Text(item.title).dockFont(.callout.weight(.medium)).lineLimit(2)
                if item.originalPaths.count > 1 {
                    Text(item.originalPaths.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
                        .dockFont(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }

    private var unavailable: some View {
        VStack(spacing: 4) {
            Image(systemName: "questionmark.folder").font(.title2)
            Text("The original file isn't available.").dockFont(.caption2).multilineTextAlignment(.center)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func footer(_ available: Bool) -> some View {
        HStack(spacing: 4) {
            Text(ClipText.ago(item.lastCopiedAt))
            if item.copyCount > 1 { Text("· \(item.copyCount)×") }
            Spacer(minLength: 0)
            if item.kind == .file && item.isExternal && available {
                Image(systemName: "arrow.up.forward.square").help("This item points to the original file.")
            }
            if item.kind == .image || item.kind == .file, item.byteCount > 0 {
                Text(ClipText.bytes(item.byteCount))
            } else if item.kind == .text, let text = item.text {
                Text("\(text.count) chars")
            }
        }
        .dockFont(.caption2)
        .foregroundStyle(.tertiary)
        .lineLimit(1)
    }

    private var provider: NSItemProvider {
        switch item.kind {
        case .text, .link, .color:
            return NSItemProvider(object: (item.text ?? item.colorHex ?? "") as NSString)
        case .image, .file:
            if let url = store.fileURLs(item).first, let provider = NSItemProvider(contentsOf: url) { return provider }
            return NSItemProvider()
        }
    }

    @ViewBuilder
    private var menu: some View {
        Button("Copy") { store.copy(item) }
        Button("Paste into front app") { store.paste(item) }
        Divider()
        Button(item.isFavorite ? "Remove from favorites" : "Add to favorites") { store.toggleFavorite(item) }
        Button(item.isBlurred ? "Show content" : "Blur content") { store.toggleBlur(item) }
        Menu("Pin to category") {
            Button("No category") { store.setCategory(item, nil) }
                .disabled(item.categoryID == nil)
            if !store.categories.isEmpty { Divider() }
            ForEach(store.categories) { category in
                Button((item.categoryID == category.id ? "✓ " : "") + category.name) { store.setCategory(item, category) }
            }
        }
        Divider()
        if item.kind == .link, let url = URL(string: item.text ?? "") {
            Button("Open link") { NSWorkspace.shared.open(url) }
        }
        if item.kind == .file || item.kind == .image {
            Button("Show in Finder") { store.revealInFinder(item) }
            if let url = store.fileURLs(item).first {
                Button("Open") { NSWorkspace.shared.open(url) }
            }
        }
        Button("Save to Downloads") { store.saveToDownloads(item) }
        Divider()
        Button("Delete", role: .destructive) { store.remove(item) }
    }
}

/// The history starts off: copies can hold passwords and keys, so the person turns it on.
struct ClipboardTurnOnButton: View {
    var body: some View {
        VStack(spacing: 4) {
            Button("Turn on the history") { ClipboardSettings.shared.enabled = true }
                .controlSize(.small)
            Text("It keeps what you copy on this Mac.").dockFont(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: Settings

struct ClipboardSettingsSection: View {
    @ObservedObject var settings = ClipboardSettings.shared
    @ObservedObject var store = ClipboardStore.shared
    @State private var confirmClear = false

    var body: some View {
        Section("Clipboard") {
            Toggle("Keep a history of copies", isOn: $settings.enabled)
            Text(settings.enabled
                 ? "Keeps copied text, links, colors, images, files and folders, only on this Mac. No widget needed: the shortcut opens the panel on the dock."
                 : "When off, new copies aren't saved and the shortcut goes away. The history stays.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("Shortcut to open", selection: $settings.shortcut) {
                ForEach(ClipShortcut.allCases) { Text($0.title).tag($0) }
            }
            .disabled(!settings.enabled)
            Toggle("Pause capture", isOn: $settings.paused)
                .disabled(!settings.enabled)
            Picker("Keep items for", selection: $settings.retention) {
                ForEach(ClipRetention.allCases) { Text($0.title).tag($0) }
            }
            Picker("History size", selection: $settings.historySize) {
                ForEach(ClipboardSettings.historySizes, id: \.self) { Text("\($0) items").tag($0) }
            }
            Text("Favorites and items with a category stay until you delete them. Files and folders over 100 MB are kept as a pointer to the original location.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Ignore passwords", isOn: $settings.ignorePasswords)
            Text("Skips whatever password managers and other apps mark as confidential or temporary.")
                .font(.caption)
                .foregroundStyle(.secondary)
            LabeledContent("Ignored apps") {
                Button("Add app…", action: addIgnoredApp)
            }
            if settings.ignoredApps.isEmpty {
                Text("No ignored apps.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(settings.ignoredApps, id: \.self) { id in
                HStack {
                    if let icon = ClipText.appIcon(id) { Image(nsImage: icon).resizable().frame(width: 18, height: 18) }
                    Text(Self.appName(id))
                    Spacer()
                    Button {
                        settings.ignoredApps.removeAll { $0 == id }
                    } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                }
            }
            Picker("Card size", selection: $settings.cardSize) {
                ForEach(ClipCardSize.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Clear history on quit", isOn: $settings.clearOnQuit)
            HStack {
                Text("\(store.items.count) items saved").foregroundStyle(.secondary)
                Spacer()
                if confirmClear {
                    Button("Cancel") { confirmClear = false }
                    Button("Clear anyway") { store.clear(everything: false); confirmClear = false }
                } else {
                    Button("Clear history…") { confirmClear = true }
                }
            }
        }
        .onAppear { store.start() }
    }

    static func appName(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private func addIgnoredApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, !settings.ignoredApps.contains(id) {
                settings.ignoredApps.append(id)
            }
        }
    }
}
