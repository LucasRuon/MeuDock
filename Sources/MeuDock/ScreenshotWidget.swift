import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ScreenshotMode: String, CaseIterable, Identifiable {
    case window, area, screen
    var id: String { rawValue }

    var title: String {
        switch self {
        case .window: return String(localized: "Window")
        case .area: return String(localized: "Area")
        case .screen: return String(localized: "Full screen (capture)", defaultValue: "Full screen")
        }
    }

    var symbol: String {
        switch self {
        case .window: return "macwindow"
        case .area: return "crop"
        case .screen: return "display"
        }
    }
}

/// Screenshots via macOS `screencapture`, saved in the system's screenshot folder, and the ones already
/// there.
final class ScreenshotStore: ObservableObject {
    static let shared = ScreenshotStore()

    struct Shot: Identifiable, Equatable {
        let url: URL
        let date: Date
        var id: URL { url }
    }

    /// Start of our screenshots' name: finds them even without the mark macOS puts on the file.
    private static let prefix = "MeuDock "
    @Published private(set) var shots: [Shot] = []
    @Published private(set) var failure: String?
    @Published var copiesToo = UserDefaults.standard.bool(forKey: "screenshotCopies") {
        didSet { UserDefaults.standard.set(copiesToo, forKey: "screenshotCopies") }
    }
    /// Wait before capturing the whole screen, in seconds.
    @Published var delay = UserDefaults.standard.integer(forKey: "screenshotDelay") {
        didSet { UserDefaults.standard.set(delay, forKey: "screenshotDelay") }
    }
    private var capturing = false

    /// Only with `MEUDOCK_DEBUG`: swaps the folder and the program, to test without touching the real
    /// screenshots.
    private static func override(_ name: String) -> String? {
        let environment = ProcessInfo.processInfo.environment
        return environment["MEUDOCK_DEBUG"] == nil ? nil : environment[name]
    }

    var folder: URL {
        let chosen = Self.override("MEUDOCK_SCREENSHOT_DIR")
            ?? UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
        var isDirectory: ObjCBool = false
        if let chosen {
            let path = (chosen as NSString).expandingTildeInPath
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }

    /// `screen` is the screen that was clicked, for the full screen capture.
    func capture(_ mode: ScreenshotMode, on screen: NSScreen? = nil) {
        guard !capturing else { return }
        let tool = Self.override("MEUDOCK_SCREENCAPTURE")
        let screen = screen ?? WidgetPanelController.shared.screen
        WidgetPanelController.shared.close()
        DockToast.shared.close()
        guard tool != nil || CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            report(String(localized: "To take screenshots, allow MeuDock in System Settings › Privacy & Security › Screen Recording and reopen the app."))
            return
        }
        failure = nil
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = Self.prefix + formatter.string(from: Date())
        var url = folder.appendingPathComponent(base + ".png")
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(number).png")
            number += 1
        }
        var arguments: [String]
        switch mode {
        case .window: arguments = ["-i", "-W"]
        case .area: arguments = ["-i", "-s"]
        case .screen:
            // `screencapture` numbers the screens from 1, the main one first, like `NSScreen.screens`.
            arguments = ["-D", String((screen.flatMap { NSScreen.screens.firstIndex(of: $0) } ?? 0) + 1)]
            if delay > 0 { arguments += ["-T", String(delay)] }
        }
        arguments.append(url.path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool ?? "/usr/sbin/screencapture")
        process.arguments = arguments
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.finished(url, mode) }
        }
        capturing = true
        // The time for the panel to disappear from the screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            do { try process.run() } catch {
                self?.capturing = false
                self?.report(String(localized: "Couldn’t capture the screen."))
            }
        }
    }

    private func finished(_ url: URL, _ mode: ScreenshotMode) {
        capturing = false
        guard FileManager.default.fileExists(atPath: url.path) else {
            // For window and area, no file means Esc; for the whole screen there is nothing to cancel: it failed.
            if mode == .screen { report(String(localized: "Couldn’t capture the screen.")) }
            return
        }
        if copiesToo { copy(url) }
        // Reading the folder with the history closed would ask for Desktop access for no reason.
        if WidgetPanelController.shared.widget?.style == .screenshotHistory { reload() }
        DockToast.shared.show(id: "screenshot", kind: .screenshot, symbol: "camera.viewfinder", tint: .dockAccent,
                              title: String(localized: "Screenshot saved"), message: url.lastPathComponent,
                              actions: [DockToastAction(title: String(localized: "Show in Finder")) { [weak self] in self?.reveal(url) }],
                              duration: 4)
    }

    private func report(_ text: String) {
        failure = text
        DockToast.shared.show(id: "screenshot-error", kind: .screenshot, symbol: "exclamationmark.triangle.fill", tint: .orange,
                              title: String(localized: "Screenshot"), message: text, actions: [], duration: 6)
    }

    /// Reads the folder only when the history appears (the first read of Desktop or Documents asks for
    /// permission).
    func reload() {
        let folder = folder
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try Self.read(folder) }
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let shots):
                    self.shots = shots
                    self.failure = nil
                case .failure:
                    self.shots = []
                    self.failure = String(localized: "Couldn’t read the screenshots folder.")
                }
            }
        }
    }

    private static func read(_ folder: URL) throws -> [Shot] {
        let keys: [URLResourceKey] = [.creationDateKey, .contentTypeKey, .isRegularFileKey]
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
            .compactMap { url -> Shot? in
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                      values.contentType?.conforms(to: .image) == true else { return nil }
                let marked = getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) >= 0
                guard marked || url.lastPathComponent.hasPrefix(prefix) else { return nil }
                return Shot(url: url, date: values.creationDate ?? .distantPast)
            }
            .sorted { $0.date > $1.date }
            .prefix(18).map { $0 }
    }

    /// The image and the file: pastes as an image into an editor and as a file into Finder.
    func copy(_ url: URL) {
        guard let data = try? Data(contentsOf: url), let type = UTType(filenameExtension: url.pathExtension) else { return }
        let item = NSPasteboardItem()
        item.setData(data, forType: NSPasteboard.PasteboardType(type.identifier))
        item.setString(url.absoluteString, forType: .fileURL)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
    }

    func open(_ url: URL) {
        WidgetPanelController.shared.close()
        NSWorkspace.shared.open(url)
    }

    func reveal(_ url: URL) {
        WidgetPanelController.shared.close()
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func trash(_ url: URL) {
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        reload()
    }
}

/// Three buttons: window, area and whole screen. On a side dock, only the area one.
struct ScreenshotFace: View {
    let size: CGFloat
    var vertical = false

    var body: some View {
        WidgetCard(size: size) {
            HStack(spacing: size * 0.1) {
                ForEach(vertical ? [ScreenshotMode.area] : ScreenshotMode.allCases) { mode in
                    Image(systemName: mode.symbol)
                        .font(.system(size: size * 0.28, weight: .medium))
                        .frame(width: size * 0.68, height: size * 0.68)
                        .background(Circle().fill(Color.primary.opacity(0.1)))
                        .faceAction(.capture(mode))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct ScreenshotPanel: View {
    @ObservedObject private var store = ScreenshotStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Screenshot").dockFont(.headline)
            HStack(spacing: 8) {
                ForEach(ScreenshotMode.allCases) { mode in
                    Button { store.capture(mode) } label: {
                        VStack(spacing: 6) {
                            Image(systemName: mode.symbol).font(.title2)
                            Text(mode.title).dockFont(.caption)
                        }
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.08)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            Toggle("Copy the screenshot too", isOn: $store.copiesToo)
            Picker("Full-screen delay", selection: $store.delay) {
                Text(String(localized: "None (screenshots)", defaultValue: "None")).tag(0)
                Text("5 s").tag(5)
                Text("10 s").tag(10)
            }
            Text("Saved in \((store.folder.path as NSString).abbreviatingWithTildeInPath). Esc cancels.")
                .dockFont(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(width: 300)
    }
}

/// An icon that opens the screenshots kept in the folder.
struct ScreenshotHistoryFace: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "photo.on.rectangle")
            .font(.system(size: size * 0.4))
            .foregroundStyle(.primary.opacity(0.85))
    }
}

struct ScreenshotHistoryPanel: View {
    @ObservedObject private var store = ScreenshotStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Screenshot history").dockFont(.headline)
            if let failure = store.failure {
                Text(failure).dockFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 100)
            } else if store.shots.isEmpty {
                Text("No screenshots in the folder yet.").dockFont(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 100)
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(132), spacing: 8), count: 3), spacing: 8) {
                        ForEach(store.shots) { card($0) }
                    }
                }
                .frame(height: min(CGFloat((store.shots.count + 2) / 3) * 112, 336))
                Text("Click copies the image; drag it to another app; right-click for more.")
                    .dockFont(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(width: 412)
        .onAppear { store.reload() }
    }

    private func card(_ shot: ScreenshotStore.Shot) -> some View {
        VStack(spacing: 4) {
            FileThumbView(file: RecentFile(url: shot.url, name: shot.url.lastPathComponent, date: shot.date, size: nil,
                                           isFolder: false, isPartial: false), side: 84)
                .frame(width: 132, height: 84)
            Text(shot.date, format: .dateTime.day().month(.abbreviated).hour().minute())
                .dockFont(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: 132, height: 104)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
        .contentShape(Rectangle())
        .help(shot.url.lastPathComponent)
        .onTapGesture {
            store.copy(shot.url)
            DockToast.shared.show(id: "copied", kind: .screenshot, symbol: "doc.on.doc", tint: .dockAccent,
                                  title: String(localized: "Copied"), message: shot.url.lastPathComponent, actions: [], duration: 1.5)
        }
        .onDrag { NSItemProvider(object: shot.url as NSURL) }
        .contextMenu {
            Button("Open") { store.open(shot.url) }
            Button("Show in Finder") { store.reveal(shot.url) }
            Button("Move to Trash", role: .destructive) { store.trash(shot.url) }
        }
    }
}
