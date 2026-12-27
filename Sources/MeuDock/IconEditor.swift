import SwiftUI
import UniformTypeIdentifiers

/// Icon editor window for a dock app or folder.
final class IconEditorWindow {
    static let shared = IconEditorWindow()
    private var window: NSWindow?
    private var closeObserver: NSObjectProtocol?

    func show(_ url: URL) {
        let window = self.window ?? makeWindow()
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        window.title = String(localized: "\(name) icon")
        // `id` per item: opening another replaces the editor's state, not just the title.
        window.contentViewController = NSHostingController(rootView: IconEditorView(url: url) { [weak window] in
            window?.close()
        }.id(url))
        present(window)
    }

    /// The same editor, without the choice of art: the result applies to all icons in the pack.
    func showStyle() {
        let pack = IconStore.shared.activePack
        guard IconStore.shared.activePackFolder != nil else { return }
        let window = self.window ?? makeWindow()
        window.title = String(localized: "Adjust \(pack)")
        window.contentViewController = NSHostingController(rootView: IconEditorView(url: nil) { [weak window] in
            window?.close()
        }.id("pack:" + pack))
        present(window)
    }

    private func present(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 720),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                NSColorPanel.shared.close()
                self.window?.contentViewController = nil
                self.window = nil
                if let observer = self.closeObserver { NotificationCenter.default.removeObserver(observer) }
                self.closeObserver = nil
            }
        }
        return window
    }

    /// Image or folder picker, for the editor and Settings.
    static func choose(folder: Bool) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folder
        panel.canChooseFiles = !folder
        if !folder { panel.allowedContentTypes = IconStore.imageTypes }
        panel.prompt = folder ? String(localized: "Import") : String(localized: "Choose")
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// Icon of an item (`url`) or the adjustment of the active pack (`url` nil).
struct IconEditorView: View {
    private enum Art: String, CaseIterable, Identifiable {
        case item, glyph, image
        var id: String { rawValue }
        var title: String {
            self == .item ? String(localized: "Item’s own") : self == .glyph ? String(localized: "Emoji or letter") : String(localized: "Image")
        }
    }

    let url: URL?
    let close: () -> Void
    @State private var recipe: IconRecipe
    @State private var mode: Art
    @State private var glyph: String
    /// Image chosen just now, not yet copied.
    @State private var newSource: URL?
    @State private var image: NSImage?
    @State private var peeking = false
    @State private var error: String?
    @ObservedObject private var icons = IconStore.shared
    private let original: NSImage
    /// Dock apps that show the pack adjustment: the system icon and the art the adjustment receives.
    private let samples: [(original: NSImage, art: NSImage)]

    init(url: URL?, close: @escaping () -> Void) {
        self.url = url
        self.close = close
        var recipe = url.map { IconStore.shared.custom(for: $0)?.recipe ?? IconRecipe() } ?? IconStore.shared.style ?? IconRecipe()
        let saved = recipe.source.flatMap { IconStore.shared.sourceImage($0) }
        if saved == nil { recipe.source = nil }
        _recipe = State(initialValue: recipe)
        _mode = State(initialValue: recipe.glyph != nil ? .glyph : saved != nil ? .image : .item)
        _glyph = State(initialValue: recipe.glyph ?? "")
        _image = State(initialValue: saved)
        original = url.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage()
        samples = url != nil ? [] : DockStore.shared.entries.compactMap { $0.app?.url }
            .filter { IconStore.shared.custom(for: $0) == nil }
            .prefix(5).map { (NSWorkspace.shared.icon(forFile: $0.path), IconStore.shared.packArt(for: $0)) }
    }

    private var isStyle: Bool { url == nil }

    /// The recipe as it will be saved: only the art of the chosen mode.
    private var result: IconRecipe {
        var result = recipe
        result.glyph = mode == .glyph && !glyph.isEmpty ? glyph : nil
        if mode != .image { result.source = nil }
        return result
    }

    private var art: NSImage {
        if let text = result.glyph { return IconRenderer.glyph(text) }
        return mode == .image ? image ?? original : original
    }

    var body: some View {
        VStack(spacing: 12) {
            preview
            HoldButton(title: String(localized: "Hold to see the originals")) { peeking = $0 }
            if !isStyle {
                Picker("Artwork", selection: $mode) {
                    ForEach(Art.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: mode) { _, mode in
                    // Emoji and letter without a background vanish in the dock: start with one.
                    guard mode == .glyph else { return }
                    if recipe.plate == .none { recipe.plate = .gradient }
                    recipe.scale = min(recipe.scale, 0.75)
                }
                artControls
            }
            Form {
                LabeledContent("Color") {
                    HStack(spacing: 5) {
                        ForEach(IconRecipe.swatches, id: \.self) { hex in
                            Button { recipe.paint(hex) } label: {
                                Circle().fill(Color(nsColor: IconRenderer.color(hex))).frame(width: 18, height: 18)
                                    .overlay {
                                        let chosen = recipe.plate != .none && recipe.plateTop == hex
                                        Circle().strokeBorder(chosen ? Color.primary : Color.primary.opacity(0.25), lineWidth: chosen ? 2 : 1)
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(hex)
                        }
                    }
                }
                Picker("Background", selection: $recipe.plate) {
                    ForEach(IconRecipe.Plate.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if recipe.plate != .none {
                    Picker("Shape", selection: $recipe.shape) {
                        ForEach(IconRecipe.Shape.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    ColorPicker(recipe.plate == .gradient ? "Top color" : "Background color",
                                selection: color(\.plateTop), supportsOpacity: false)
                    if recipe.plate == .gradient {
                        ColorPicker("Bottom color", selection: color(\.plateBottom), supportsOpacity: false)
                    }
                }
                LabeledContent("Artwork size") {
                    Slider(value: $recipe.scale, in: 0.4...1.25)
                }
                Picker("Artwork color", selection: $recipe.tint) {
                    ForEach(IconRecipe.Tint.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if recipe.tint == .mono || recipe.tint == .silhouette {
                    ColorPicker("Tone", selection: color(\.tintColor), supportsOpacity: false)
                }
            }
            .formStyle(.grouped)
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            footer
        }
        .padding(16)
        .frame(width: 460, height: 720)
        // The adjustment belongs to the pack in the title: switching or renaming the pack closes, so it isn't
        // saved to another one.
        .onChange(of: icons.activePack) { if isStyle { close() } }
    }

    @ViewBuilder private var preview: some View {
        let edited = IconRenderer.image(art: art, recipe: result) ?? NSImage()
        HStack(alignment: .bottom, spacing: isStyle ? 14 : 24) {
            if isStyle {
                ForEach(Array(samples.enumerated()), id: \.offset) { _, sample in
                    let shown = peeking ? sample.original : IconRenderer.image(art: sample.art, recipe: result) ?? sample.art
                    Image(nsImage: shown).resizable().interpolation(.high).frame(width: 66, height: 66)
                }
            } else {
                let shown = peeking ? original : edited
                Image(nsImage: shown).resizable().interpolation(.high).frame(width: 130, height: 130)
                Image(nsImage: shown).resizable().interpolation(.high).frame(width: 52, height: 52)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 130)
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard !isStyle, let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { file, _ in
                if let file { DispatchQueue.main.async { pick(file) } }
            }
            return true
        }
    }

    @ViewBuilder private var artControls: some View {
        switch mode {
        case .item:
            EmptyView()
        case .glyph:
            HStack {
                TextField("An emoji or a letter", text: $glyph)
                    .frame(width: 180)
                    // The last one typed stays: to change it, just type another.
                    .onChange(of: glyph) { _, text in
                        let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last.map { String($0).uppercased() } ?? ""
                        if last != text { glyph = last }
                    }
                Button("Emojis…") { NSApp.orderFrontCharacterPalette(nil) }
            }
        case .image:
            HStack {
                Button("Choose image…") { if let file = IconEditorWindow.choose(folder: false) { pick(file) } }
                Text("or drop a file on the preview").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var footer: some View {
        HStack {
            if let url {
                if !icons.activePack.isEmpty {
                    Button("Follow the pack") {
                        icons.reset(key: icons.key(for: url))
                        close()
                    }
                    .disabled(icons.custom(for: url) == nil)
                    Button("Back to original") { save(IconRecipe(), source: nil) }
                } else {
                    Button("Restore original") {
                        icons.reset(key: icons.key(for: url))
                        close()
                    }
                    .disabled(icons.custom(for: url) == nil)
                }
            } else {
                Button("Remove adjustments") { save(IconRecipe(), source: nil) }
                    .disabled(icons.style == nil)
            }
            Spacer()
            Button("Cancel", action: close).keyboardShortcut(.cancelAction)
            Button("Save") { save(result, source: mode == .image ? newSource : nil) }.keyboardShortcut(.defaultAction)
        }
    }

    private func pick(_ file: URL) {
        guard IconStore.imageTypes.contains(where: { UTType(filenameExtension: file.pathExtension)?.conforms(to: $0) == true }),
              let picked = NSImage(contentsOf: file) else {
            error = String(localized: "Couldn't read that image.")
            return
        }
        error = nil
        newSource = file
        image = picked
        mode = .image
    }

    private func save(_ recipe: IconRecipe, source: URL?) {
        do {
            if let url { try icons.save(recipe, for: url, newSource: source) }
            else { try icons.setStyle(recipe) }
            close()
        } catch {
            self.error = String(localized: "Couldn't save: \(error.localizedDescription)")
        }
    }

    private func color(_ path: WritableKeyPath<IconRecipe, String>) -> Binding<Color> {
        Binding(get: { Color(nsColor: IconRenderer.color(recipe[keyPath: path])) },
                set: { recipe[keyPath: path] = IconRenderer.hex(NSColor($0)) })
    }
}

/// Button that applies while held down.
struct HoldButton: View {
    private struct Style: ButtonStyle {
        let changed: (Bool) -> Void
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.25 : 0.1)))
                .contentShape(Capsule())
                .onChange(of: configuration.isPressed) { _, pressed in changed(pressed) }
        }
    }

    let title: String
    let changed: (Bool) -> Void

    var body: some View {
        Button(title) {}
            .buttonStyle(Style(changed: changed))
            // Closing the window with the button held down must not leave the state stuck.
            .onDisappear { changed(false) }
    }
}
