import AppKit
import SwiftUI

// Welcome tour (F10.11.3): opens the first time and comes back from Settings › General. Each choice
// takes effect right away, on the real dock; the full list of permissions is in Settings › Permissions.

enum TourPage: Int, CaseIterable {
    case welcome, theme, screens, widgets, moments, permissions, switcher, startup

    var kicker: String {
        switch self {
        case .welcome: return String(localized: "Welcome to MeuDock (tour)", defaultValue: "Welcome to MeuDock")
        case .theme: return String(localized: "Appearance")
        case .screens: return String(localized: "Displays")
        case .widgets: return "Widgets"
        case .moments: return String(localized: "Shortcuts and alerts")
        case .permissions: return String(localized: "Permissions")
        case .switcher: return String(localized: "Window switcher")
        case .startup: return String(localized: "Startup")
        }
    }

    var title: String {
        switch self {
        case .welcome: return String(localized: "A dock made your way.")
        case .theme: return String(localized: "How should it look?")
        case .screens: return String(localized: "Which displays show it?")
        case .widgets: return String(localized: "Information without opening apps.")
        case .moments: return String(localized: "There when it matters.")
        case .permissions: return String(localized: "Two permissions for now.")
        case .switcher: return String(localized: "Jump straight to the right window.")
        case .startup: return String(localized: "Ready for everyday use.")
        }
    }

    var subtitle: String {
        switch self {
        case .welcome: return String(localized: "It takes the place of Apple's Dock, with themes, widgets and alerts. Just a few steps, and you can skip them.")
        case .theme: return String(localized: "The dock changes as soon as you click. You can switch themes later in Settings.")
        case .screens: return String(localized: "More than one display is connected. In Settings › Displays you can choose them one by one.")
        case .widgets: return String(localized: "Add only what you use, from the gallery in Settings › Widgets. Some examples:")
        case .moments: return String(localized: "Keyboard shortcuts and short capsules at the edge of the dock.")
        case .permissions: return String(localized: "Each of the others is requested the first time you use it.")
        case .switcher: return String(localized: "A list of windows, not just apps. Styles are in Settings › Window switcher.")
        case .startup: return String(localized: "Two choices about startup and Apple's Dock.")
        }
    }

    /// The displays step only exists when there is something to choose.
    static func pages(screens: Int) -> [TourPage] { allCases.filter { $0 != .screens || screens > 1 } }
}

final class TourModel: ObservableObject {
    @Published var page = TourPage.welcome
    @Published var screens = NSScreen.screens.count
    /// The Input Monitoring row did appear: on close, don't prompt right afterwards.
    var sawKeysRow = false

    var pages: [TourPage] { TourPage.pages(screens: screens) }
}

struct TourView: View {
    @ObservedObject var model: TourModel
    let done: () -> Void
    @ObservedObject private var settings = DockSettings.shared

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            header
            content
                .frame(maxWidth: 480)
                .padding(.top, 20)
            Spacer(minLength: 0)
            footer
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.08))
        .environment(\.colorScheme, .dark)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            model.screens = NSScreen.screens.count
            if !model.pages.contains(model.page) { step(1) }
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            if model.page == .permissions || model.page == .switcher { PermissionCenter.shared.refresh() }
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(LinearGradient(colors: [.blue, .indigo], startPoint: .top, endPoint: .bottom))
                .frame(width: 56, height: 56)
                .overlay { Image(systemName: "dock.rectangle").font(.system(size: 28)).foregroundStyle(.white) }
                .accessibilityHidden(true)
            Text(model.page.kicker).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(model.page.title).font(.system(size: 28, weight: .bold)).multilineTextAlignment(.center)
            Text(model.page.subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 440)
        }
    }

    @ViewBuilder private var content: some View {
        switch model.page {
        case .welcome: EmptyView()
        case .theme: themes
        case .screens: screenModes
        case .widgets: widgets
        case .moments: moments
        case .permissions: permissions
        case .switcher: switcher
        case .startup: startup
        }
    }

    private var footer: some View {
        let pages = model.pages
        let first = model.page == .welcome
        return ZStack {
            HStack(spacing: 6) {
                ForEach(pages, id: \.self) { page in
                    Capsule()
                        .fill(page == model.page ? Color.accentColor : Color.white.opacity(0.18))
                        .frame(width: 14, height: 4)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(Text("Step \((pages.firstIndex(of: model.page) ?? 0) + 1) of \(pages.count)"))
            HStack {
                Button(first ? String(localized: "Skip tour") : String(localized: "Back")) {
                    if first { done() } else { step(-1) }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                Spacer()
                Button(first ? String(localized: "Take the tour") : model.page == pages.last ? String(localized: "Done") : String(localized: "Continue")) {
                    if model.page == pages.last { done() } else { step(1) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    /// Moves in the order of the cases, not by index: unplugging a screen doesn't change the step on view.
    private func step(_ direction: Int) {
        let pages = model.pages
        let next = direction > 0 ? pages.first { $0.rawValue > model.page.rawValue } : pages.last { $0.rawValue < model.page.rawValue }
        if let next { model.page = next }
    }

    // MARK: Theme

    private var themes: some View {
        ThemeGrid(themes: DockTheme.allCases, compact: true)
    }

    // MARK: Displays

    private var screenModes: some View {
        // Without a built-in display (desktop Mac), "Mac display only" would have nothing to show.
        let modes = DockDisplayMode.allCases.filter { $0 != .builtin || NSScreen.screens.contains(where: \.isBuiltin) }
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
            ForEach(modes) { mode in
                TourChoice(selected: settings.displayMode == mode) { choose(mode) } content: {
                    VStack(spacing: 8) {
                        HStack(alignment: .bottom, spacing: 6) {
                            miniScreen(width: 42, height: 28, dock: mode == .all || mode == .builtin || mode == .main)
                            miniScreen(width: 54, height: 36, dock: mode == .all || mode == .external)
                        }
                        .opacity(mode == .custom ? 0.4 : 1)
                        .overlay { if mode == .custom { Image(systemName: "hand.point.up.left.fill").font(.title2) } }
                        Text(mode.title)
                            .font(.caption.weight(.medium))
                            .multilineTextAlignment(.center)
                            .lineLimit(2, reservesSpace: true)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                }
            }
        }
    }

    private func miniScreen(width: CGFloat, height: CGFloat, dock: Bool) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Color.white.opacity(dock ? 0.25 : 0.1))
            .frame(width: width, height: height)
            .overlay(alignment: .bottom) {
                if dock { Capsule().fill(.white).frame(width: width * 0.6, height: 3).padding(.bottom, 3) }
            }
    }

    private func choose(_ mode: DockDisplayMode) {
        // "Custom" starts from what is currently shown, like a screen's switch in Settings.
        if mode == .custom, settings.displayMode != .custom {
            let shown = Set(settings.dockScreens.map(\.uuid))
            for screen in NSScreen.screens {
                settings.update(screen) { $0.shows = shown.contains(screen.uuid) }
            }
        }
        settings.displayMode = mode
    }

    // MARK: Lists

    private var widgets: some View {
        TourCard {
            TourRow(symbol: "music.note", title: String(localized: "Music"),
                    detail: String(localized: "Artwork, controls and lyrics for what's playing."))
            TourRow(symbol: "calendar", title: String(localized: "Clock and calendar"),
                    detail: String(localized: "Today's agenda, stopwatches and time zones."))
            TourRow(symbol: "cloud.sun.fill", title: String(localized: "Weather"),
                    detail: String(localized: "Now, the next hours and the week."))
            TourRow(symbol: "cpu", title: String(localized: "System"),
                    detail: String(localized: "CPU, memory, network, battery and disk."))
        }
    }

    private var moments: some View {
        // With history turned off the shortcut isn't registered: don't advertise it.
        let clipboard = ClipboardSettings.shared.enabled ? ClipboardSettings.shared.shortcut : .none
        let terminal = TerminalSettings.shared.shortcut
        return TourCard {
            TourRow(symbol: "doc.on.clipboard", title: String(localized: "Clipboard"),
                    detail: clipboard == .none && !ClipboardSettings.shared.enabled
                        ? String(localized: "What you copied earlier, back again. Off until you turn it on.")
                        : String(localized: "What you copied earlier, back again."),
                    mark: clipboard == .none ? nil : clipboard.title)
            TourRow(symbol: "apple.terminal", title: "Terminal",
                    detail: String(localized: "A shell in a panel above the dock."),
                    mark: terminal == .none ? nil : terminal.title)
            TourRow(symbol: "speaker.wave.2.fill", title: String(localized: "Volume and brightness"),
                    detail: String(localized: "The level shows at the edge of the dock while it changes."))
            TourRow(symbol: "sparkles", title: String(localized: "Agents"),
                    detail: String(localized: "Claude Code, Codex and others let you know when they need something or finish."))
        }
    }

    private var permissions: some View {
        VStack(spacing: 10) {
            TourCard {
                PermissionRow(permission: .accessibility)
                PermissionRow(permission: .calendar)
            }
            Label("MeuDock reads windows and events only to show them here on your Mac.", systemImage: "lock.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear { PermissionCenter.shared.refresh() }
    }

    // MARK: Switcher and startup

    private var switcher: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                ForEach(Array([Color.blue, .purple, .green, .orange, .pink].enumerated()), id: \.offset) { index, color in
                    RoundedRectangle(cornerRadius: 4)
                        .fill(color.opacity(0.75))
                        .frame(width: 44, height: 30)
                        .padding(3)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(index == 2 ? Color.white : .clear, lineWidth: 2))
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.07)))
            .accessibilityHidden(true)
            TourCard {
                TourSwitch(symbol: "square.on.square", title: String(localized: "Use the window switcher"),
                           detail: String(localized: "Hold the shortcut to see your windows and release to go."),
                           mark: settings.switcherShortcut.title, isOn: $settings.switcherEnabled)
                if settings.switcherEnabled {
                    PermissionRow(permission: .inputMonitoring)
                        .onAppear {
                            model.sawKeysRow = true
                            PermissionCenter.shared.refresh()
                        }
                }
            }
        }
    }

    private var startup: some View {
        TourCard {
            TourSwitch(symbol: "power", title: String(localized: "Open at login"),
                       detail: String(localized: "The dock is already there when your Mac starts."),
                       mark: String(localized: "Recommended"), isOn: $settings.launchAtLogin)
            TourSwitch(symbol: "dock.arrow.down.rectangle", title: String(localized: "Hide Apple's Dock"),
                       detail: String(localized: "When you quit MeuDock, Apple's Dock comes back unchanged."),
                       mark: String(localized: "Recommended"), isOn: $settings.hideNativeDock)
        }
    }
}

/// A clickable card, outlined when chosen.
private struct TourChoice<Content: View>: View {
    let selected: Bool
    let select: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        Button(action: select) {
            content
                .padding(8)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct TourCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.06)))
    }
}

private struct TourRow: View {
    let symbol: String
    let title: String
    let detail: String
    var mark: String? = nil

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let mark {
                Text(mark)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
                    .fixedSize()
            }
        }
    }
}

private struct TourSwitch: View {
    let symbol: String
    let title: String
    let detail: String
    let mark: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            TourRow(symbol: symbol, title: title, detail: detail, mark: mark)
            Toggle(title, isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }
}

final class OnboardingWindow: NSObject, NSWindowDelegate {
    static let shared = OnboardingWindow()
    private var window: NSWindow?
    private var model = TourModel()

    /// Until the tour has been closed once, MeuDock doesn't open system prompts on its own.
    static var isCompleted: Bool { UserDefaults.standard.bool(forKey: "onboardingCompleted") }

    /// `page` is only for tests; anyone opening it starts at the welcome page.
    func show(page: TourPage? = nil) {
        if window == nil {
            model = TourModel()
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 720, height: 652),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = String(localized: "Welcome to MeuDock")
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            window.delegate = self
            let view = TourView(model: model) { [weak window] in window?.performClose(nil) }
            let host = NSHostingController(rootView: view.ignoresSafeArea())
            // The size is the window's: measured by the content, it would gain the title bar's height.
            host.sizingOptions = []
            window.contentViewController = host
            window.setContentSize(NSSize(width: 720, height: 652))
            window.center()
            self.window = window
        }
        if let page { model.page = page }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.performClose(nil) }

    func windowWillClose(_ notification: Notification) {
        UserDefaults.standard.set(true, forKey: "onboardingCompleted")
        // Whoever saw the Input Monitoring row and didn't allow it doesn't get the prompt right afterwards.
        if model.sawKeysRow { UserDefaults.standard.set(true, forKey: "askedListenEvent") }
        // Discards the content so the re-read clock stops.
        DispatchQueue.main.async {
            self.window?.contentViewController = nil
            self.window = nil
        }
    }
}
