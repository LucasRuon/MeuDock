import AppKit
import Carbon.HIToolbox
import Combine
import Darwin
import SwiftTerm
import SwiftUI

// MARK: Settings

enum TerminalShortcut: String, CaseIterable, Identifiable {
    case none, controlCommandT, optionCommandT, controlGrave
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return String(localized: "None")
        case .controlCommandT: return "⌃⌘T"
        case .optionCommandT: return "⌥⌘T"
        case .controlGrave: return "⌃`"
        }
    }
    var key: (code: UInt32, modifiers: UInt32)? {
        switch self {
        case .none: return nil
        case .controlCommandT: return (UInt32(kVK_ANSI_T), UInt32(controlKey | cmdKey))
        case .optionCommandT: return (UInt32(kVK_ANSI_T), UInt32(optionKey | cmdKey))
        case .controlGrave: return (UInt32(kVK_ANSI_Grave), UInt32(controlKey))
        }
    }
}

enum TerminalTheme: String, CaseIterable, Identifiable {
    case dark, light, system
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dark: return String(localized: "Dark")
        case .light: return String(localized: "Light")
        case .system: return String(localized: "Same as system")
        }
    }
}

enum TerminalPanelSize: String, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var title: String {
        switch self {
        case .small: return String(localized: "Small")
        case .medium: return String(localized: "Medium")
        case .large: return String(localized: "Large")
        }
    }
    var size: CGSize {
        switch self {
        case .small: return CGSize(width: 560, height: 300)
        case .medium: return CGSize(width: 740, height: 420)
        case .large: return CGSize(width: 960, height: 560)
        }
    }
}

/// Terminal apps for the "Open in" button. Only installed ones appear.
enum TerminalApp: String, CaseIterable, Identifiable {
    case terminal, iTerm, ghostty, warp
    var id: String { rawValue }
    var title: String {
        switch self {
        case .terminal: return String(localized: "Terminal")
        case .iTerm: return "iTerm"
        case .ghostty: return "Ghostty"
        case .warp: return "Warp"
        }
    }
    var bundleID: String {
        switch self {
        case .terminal: return "com.apple.Terminal"
        case .iTerm: return "com.googlecode.iterm2"
        case .ghostty: return "com.mitchellh.ghostty"
        case .warp: return "dev.warp.Warp-Stable"
        }
    }
    var url: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }
    static var installed: [TerminalApp] { allCases.filter { $0.url != nil } }
}

final class TerminalSettings: ObservableObject {
    static let shared = TerminalSettings()
    private let store = UserDefaults.standard

    /// Shell path; empty uses the account's login shell.
    @Published var shell: String { didSet { store.set(shell, forKey: "termShell") } }
    /// Folder where the shell starts; empty is the home folder.
    @Published var startFolder: String { didSet { store.set(startFolder, forKey: "termStartFolder") } }
    @Published var fontSize: Int { didSet { store.set(fontSize, forKey: "termFontSize"); TerminalSession.applySettingsLater() } }
    @Published var scrollback: Int { didSet { store.set(scrollback, forKey: "termScrollback"); TerminalSession.applySettingsLater() } }
    @Published var theme: TerminalTheme { didSet { store.set(theme.rawValue, forKey: "termTheme"); TerminalSession.applySettingsLater() } }
    @Published var panelSize: TerminalPanelSize { didSet { store.set(panelSize.rawValue, forKey: "termPanelSize") } }
    @Published var shortcut: TerminalShortcut { didSet { store.set(shortcut.rawValue, forKey: "termShortcut"); TerminalSession.applySettingsLater() } }
    @Published var openWith: TerminalApp { didSet { store.set(openWith.rawValue, forKey: "termOpenWith") } }
    @Published var cursorBlink: Bool { didSet { store.set(cursorBlink, forKey: "termCursorBlink"); TerminalSession.applySettingsLater() } }
    @Published var optionAsMeta: Bool { didSet { store.set(optionAsMeta, forKey: "termOptionAsMeta"); TerminalSession.applySettingsLater() } }

    static let fontSizes = Array(10...18)
    static let scrollbackSizes = [1000, 5000, 10000, 50000]

    private init() {
        store.register(defaults: [
            "termShell": "",
            "termStartFolder": "",
            "termFontSize": 12,
            "termScrollback": 5000,
            "termTheme": TerminalTheme.dark.rawValue,
            "termPanelSize": TerminalPanelSize.medium.rawValue,
            "termShortcut": TerminalShortcut.controlCommandT.rawValue,
            "termOpenWith": TerminalApp.terminal.rawValue,
            "termCursorBlink": true,
            "termOptionAsMeta": false,
        ])
        shell = store.string(forKey: "termShell") ?? ""
        startFolder = store.string(forKey: "termStartFolder") ?? ""
        fontSize = store.integer(forKey: "termFontSize")
        scrollback = store.integer(forKey: "termScrollback")
        theme = TerminalTheme(rawValue: store.string(forKey: "termTheme") ?? "") ?? .dark
        panelSize = TerminalPanelSize(rawValue: store.string(forKey: "termPanelSize") ?? "") ?? .medium
        shortcut = TerminalShortcut(rawValue: store.string(forKey: "termShortcut") ?? "") ?? .controlCommandT
        openWith = TerminalApp(rawValue: store.string(forKey: "termOpenWith") ?? "") ?? .terminal
        cursorBlink = store.bool(forKey: "termCursorBlink")
        optionAsMeta = store.bool(forKey: "termOptionAsMeta")
    }

    /// Shell that will be opened: the chosen one, if it exists and is executable; otherwise the login one.
    var resolvedShell: String {
        let chosen = shell.trimmingCharacters(in: .whitespaces)
        if !chosen.isEmpty, FileManager.default.isExecutableFile(atPath: chosen) { return chosen }
        if let entry = getpwuid(getuid()), let raw = entry.pointee.pw_shell {
            let path = String(cString: raw)
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return "/bin/zsh"
    }

    var resolvedStartFolder: String {
        let folder = (startFolder as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        if !folder.isEmpty, FileManager.default.fileExists(atPath: folder, isDirectory: &isDir), isDir.boolValue { return folder }
        return NSHomeDirectory()
    }
}

// MARK: Session

/// The dock shell. Starts the first time the panel opens and keeps running with the panel
/// closed: the SwiftTerm view is kept here and only changes windows.
@MainActor
final class TerminalSession: NSObject, ObservableObject, LocalProcessTerminalViewDelegate {
    static let shared = TerminalSession()

    /// The current view (new on each "Restart").
    @Published private(set) var view: LocalProcessTerminalView?
    @Published private(set) var running = false
    @Published private(set) var exitCode: Int32?
    @Published private(set) var directory: String = NSHomeDirectory()
    @Published private(set) var title: String = ""

    private var hotKey: GlobalHotKey?
    private var directoryTimer: Timer?

    var settings: TerminalSettings { .shared }

    /// The settings changed (may come from off the main thread).
    nonisolated static func applySettingsLater() {
        DispatchQueue.main.async { MainActor.assumeIsolated { TerminalSession.shared.applySettings() } }
    }

    /// Registers the global shortcut. Called when the app launches.
    func start() {
        applySettings()
    }

    /// The terminal view, with the shell already running (starts here the first time).
    func ensureStarted() -> LocalProcessTerminalView {
        if let view { return view }
        return launch()
    }

    @discardableResult
    private func launch() -> LocalProcessTerminalView {
        let size = settings.panelSize.size
        let view = LocalProcessTerminalView(frame: NSRect(origin: .zero, size: size))
        view.processDelegate = self
        style(view)
        let shell = settings.resolvedShell
        let folder = settings.resolvedStartFolder
        // "-zsh" as argv[0]: the shell starts as a login shell and reads the profile (path_helper PATH etc.).
        let login = "-" + (shell as NSString).lastPathComponent
        view.startProcess(executable: shell, args: [], environment: Self.environment(shell: shell),
                          execName: login, currentDirectory: folder)
        self.view = view
        running = true
        exitCode = nil
        directory = folder
        title = ""
        return view
    }

    /// Shell environment: MeuDock's, without the test variables, plus what a terminal needs.
    private static func environment(shell: String) -> [String] {
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("MEUDOCK_") }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "MeuDock"
        env["SHELL"] = shell
        env["HOME"] = NSHomeDirectory()
        env["USER"] = env["USER"] ?? NSUserName()
        env["LOGNAME"] = env["LOGNAME"] ?? NSUserName()
        if env["LANG"] == nil {
            let locale = Locale.current.identifier
            env["LANG"] = (locale.contains("_") ? locale : "en_US") + ".UTF-8"
        }
        env.removeValue(forKey: "TERM_SESSION_ID")
        return env.map { "\($0.key)=\($0.value)" }
    }

    /// Ends the current shell and opens another.
    func restart() {
        if let view, running { view.terminate() }
        view?.processDelegate = nil
        view?.removeFromSuperview()
        view = nil
        launch()
    }

    /// Clears the screen and the history (like ⌘K in Terminal).
    func clear() {
        guard let view else { return }
        view.clearScrollback()
        if running { view.send(txt: "\u{0C}") }
    }

    /// Ends the shell when quitting MeuDock.
    func shutdown() {
        hotKey = nil
        guard let view, running else { return }
        let pid = view.process.shellPid
        if pid > 0 { kill(pid, SIGHUP) }
        view.terminate()
    }

    func applySettings() {
        hotKey = nil
        if let key = settings.shortcut.key {
            hotKey = GlobalHotKey(keyCode: key.code, modifiers: key.modifiers) {
                AppDelegate.shared?.openWidgetFromShortcut(.terminal)
            }
        }
        if let view { style(view) }
    }

    private func style(_ view: LocalProcessTerminalView) {
        let font = NSFont.monospacedSystemFont(ofSize: CGFloat(settings.fontSize), weight: .regular)
        if view.font.pointSize != font.pointSize || view.font.fontName != font.fontName { view.font = font }
        view.changeScrollback(settings.scrollback)
        view.optionAsMetaKey = settings.optionAsMeta
        view.setCursorStyle(settings.cursorBlink ? .blinkBlock : .steadyBlock)
        let dark: Bool
        switch settings.theme {
        case .dark: dark = true
        case .light: dark = false
        case .system: dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        if dark {
            view.nativeBackgroundColor = NSColor(calibratedWhite: 0.07, alpha: 0.86)
            view.nativeForegroundColor = NSColor(calibratedWhite: 0.92, alpha: 1)
            view.caretColor = NSColor(calibratedRed: 0.45, green: 0.85, blue: 0.55, alpha: 1)
        } else {
            view.nativeBackgroundColor = NSColor(calibratedWhite: 0.99, alpha: 0.9)
            view.nativeForegroundColor = NSColor(calibratedWhite: 0.12, alpha: 1)
            view.caretColor = NSColor(calibratedRed: 0.1, green: 0.45, blue: 0.85, alpha: 1)
        }
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    }

    // MARK: Current folder

    /// Current folder of the shell, read from the process (works with any shell, without OSC 7).
    func refreshDirectory() {
        guard let view, running else { return }
        let pid = view.process.shellPid
        guard pid > 0 else { return }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return }
        let path = withUnsafePointer(to: info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        if !path.isEmpty, path != directory { directory = path }
    }

    /// Reads the folder every second while the panel is open.
    func panelVisible(_ visible: Bool) {
        directoryTimer?.invalidate()
        directoryTimer = nil
        guard visible else { return }
        if let view { style(view) }
        refreshDirectory()
        let timer = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { TerminalSession.shared.refreshDirectory() }
        }
        RunLoop.main.add(timer, forMode: .common)
        directoryTimer = timer
    }

    /// Opens the shell's current folder in the chosen terminal app.
    func openInApp() {
        refreshDirectory()
        let app = settings.openWith.url ?? TerminalApp.terminal.url
        guard let app else { return }
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: config)
        WidgetPanelController.shared.close()
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        guard source === view else { return }
        self.title = title
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard source === view, let directory, let url = URL(string: directory), url.isFileURL else { return }
        self.directory = url.path
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard source === view else { return }
        running = false
        self.exitCode = exitCode
    }
}

// MARK: Face in the dock

struct TerminalFace: View {
    let size: CGFloat
    @ObservedObject private var session = TerminalSession.shared

    var body: some View {
        WidgetCard(size: size) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: size * 0.16, style: .continuous)
                    .fill(Color(white: 0.08).opacity(0.88))
                    .padding(size * 0.1)
                HStack(spacing: size * 0.02) {
                    Text(">")
                        .faceFont(size * 0.24, weight: .bold, design: .monospaced)
                        .foregroundStyle(Color(red: 0.45, green: 0.85, blue: 0.55))
                    Rectangle()
                        .fill(Color.white.opacity(0.85))
                        .frame(width: size * 0.13, height: size * 0.04)
                        .offset(y: size * 0.07)
                }
                .padding(.leading, size * 0.2)
                .padding(.top, size * 0.22)
                if session.view != nil {
                    Circle()
                        .fill(session.running ? Color.green : Color.orange)
                        .frame(width: size * 0.12, height: size * 0.12)
                        .overlay(Circle().strokeBorder(Color.black.opacity(0.25), lineWidth: 0.5))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(size * 0.14)
                }
            }
            .frame(width: size, height: size)
        }
    }
}

// MARK: Panel

struct TerminalPanel: View {
    @ObservedObject private var session = TerminalSession.shared
    @ObservedObject private var settings = TerminalSettings.shared

    var body: some View {
        let size = settings.panelSize.size
        VStack(alignment: .leading, spacing: 10) {
            header
            ZStack {
                TerminalHost(session: session)
                if !session.running, session.view != nil {
                    ended
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        }
        .onAppear {
            WidgetPanelController.shared.escapeCloses = false
            WidgetPanelController.shared.keyHandler = { event in
                // ⌘K clears, as in Terminal.
                if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                   event.charactersIgnoringModifiers == "k" {
                    TerminalSession.shared.clear()
                    return true
                }
                return false
            }
            WidgetPanelController.shared.onClose = { TerminalSession.shared.panelVisible(false) }
            session.panelVisible(true)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "apple.terminal")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.title.isEmpty ? (settings.resolvedShell as NSString).lastPathComponent : session.title)
                    .dockFont(.headline)
                    .lineLimit(1)
                Text((session.directory as NSString).abbreviatingWithTildeInPath)
                    .dockFont(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 12)
            Text("Esc goes to the shell")
                .dockFont(.caption2)
                .foregroundStyle(.tertiary)
            headerButton(String(localized: "Clear (⌘K)"), symbol: "eraser") { session.clear() }
            headerButton(String(localized: "Restart shell"), symbol: "arrow.clockwise") { session.restart() }
            headerButton(String(localized: "Open this folder in \(settings.openWith.title)"), symbol: "arrow.up.forward.app") { session.openInApp() }
            PanelCloseButton()
        }
    }

    private func headerButton(_ help: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
    }

    private var ended: some View {
        VStack(spacing: 10) {
            Image(systemName: "power")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.secondary)
            Text(session.exitCode.map { "The shell ended (code \($0))." } ?? "The shell ended.")
                .dockFont(.callout)
            Button("Restart shell") { session.restart() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Puts the kept SwiftTerm view inside the panel (it leaves the previous panel).
struct TerminalHost: NSViewRepresentable {
    @ObservedObject var session: TerminalSession

    func makeNSView(context: Context) -> TerminalContainer {
        let container = TerminalContainer()
        container.attach(session.ensureStarted())
        return container
    }

    func updateNSView(_ container: TerminalContainer, context: Context) {
        if let view = session.view, container.terminal !== view { container.attach(view) }
    }

    static func dismantleNSView(_ container: TerminalContainer, coordinator: ()) {
        container.detach()
    }
}

final class TerminalContainer: NSView {
    private(set) weak var terminal: LocalProcessTerminalView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func attach(_ view: LocalProcessTerminalView) {
        terminal?.removeFromSuperview()
        view.removeFromSuperview()
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
        terminal = view
        focus()
    }

    func detach() {
        terminal?.removeFromSuperview()
        terminal = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focus()
    }

    private func focus() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let terminal = self.terminal, let window = self.window else { return }
            window.makeFirstResponder(terminal)
        }
    }
}

// MARK: Settings (section)

struct TerminalSettingsSection: View {
    @ObservedObject var settings = TerminalSettings.shared

    var body: some View {
        Section("Terminal") {
            TextField("Shell", text: $settings.shell, prompt: Text(defaultShell))
            Text("Empty uses the account's login shell. Changes apply when the shell restarts.")
                .font(.caption)
                .foregroundStyle(.secondary)
            LabeledContent("Start in") {
                HStack {
                    Text(settings.startFolder.isEmpty ? String(localized: "Home folder") : (settings.startFolder as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.head)
                    Button("Choose…") { chooseFolder() }
                    if !settings.startFolder.isEmpty {
                        Button("Home folder") { settings.startFolder = "" }
                    }
                }
            }
            Picker("Shortcut", selection: $settings.shortcut) {
                ForEach(TerminalShortcut.allCases) { Text($0.title).tag($0) }
            }
            Picker("Panel size", selection: $settings.panelSize) {
                ForEach(TerminalPanelSize.allCases) { Text($0.title).tag($0) }
            }
            Picker("Text size", selection: $settings.fontSize) {
                ForEach(TerminalSettings.fontSizes, id: \.self) { Text("\($0) pt").tag($0) }
            }
            Picker("Theme", selection: $settings.theme) {
                ForEach(TerminalTheme.allCases) { Text($0.title).tag($0) }
            }
            Picker("Scrollback lines", selection: $settings.scrollback) {
                ForEach(TerminalSettings.scrollbackSizes, id: \.self) { Text("\($0)").tag($0) }
            }
            Toggle("Blinking cursor", isOn: $settings.cursorBlink)
            Toggle("Use ⌥ as Meta", isOn: $settings.optionAsMeta)
            Picker("Open folder in", selection: $settings.openWith) {
                ForEach(TerminalApp.installed) { Text($0.title).tag($0) }
            }
        }
    }

    private var defaultShell: String {
        if let entry = getpwuid(getuid()), let raw = entry.pointee.pw_shell { return String(cString: raw) }
        return "/bin/zsh"
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose")
        if panel.runModal() == .OK, let url = panel.url { settings.startFolder = url.path }
    }
}
