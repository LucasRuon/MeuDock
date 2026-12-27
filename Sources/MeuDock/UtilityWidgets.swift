import AppKit
import Combine
import SwiftUI

// Quick note, switch apps and keep the Mac awake (F10.7.2).

// MARK: Quick note

/// A single note, saved on every keystroke.
final class QuickNoteStore: ObservableObject {
    static let shared = QuickNoteStore()
    private static let key = "quickNote"

    @Published var text: String {
        didSet { UserDefaults.standard.set(text, forKey: Self.key) }
    }

    private init() { text = UserDefaults.standard.string(forKey: Self.key) ?? "" }

    /// The first line with something in it, which shows on the face.
    var preview: String? {
        text.split(whereSeparator: \.isNewline)
            .lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }
}

struct QuickNoteFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = QuickNoteStore.shared

    var body: some View {
        WidgetCard(size: size) {
            if vertical {
                icon(0.4).frame(width: size, height: size)
            } else {
                HStack(spacing: size * 0.14) {
                    icon(0.34)
                    VStack(alignment: .leading, spacing: size * 0.04) {
                        Text("Quick note").faceFont(size * 0.2, weight: .semibold)
                        Text(store.preview ?? String(localized: "Write something"))
                            .faceFont(size * 0.16, weight: .medium)
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, size * 0.16)
                .frame(width: size * DockWidgetKind.quickNote.span, height: size)
            }
        }
    }

    private func icon(_ factor: CGFloat) -> some View {
        Image(systemName: "note.text")
            .font(.system(size: size * factor, weight: .medium))
            .foregroundStyle(Color.dockAccent)
    }
}

struct QuickNotePanel: View {
    @ObservedObject private var store = QuickNoteStore.shared
    /// The text from before clearing, to go back.
    @State private var cleared: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                PanelTitle(fallback: String(localized: "Quick note"))
                Spacer()
                PanelCloseButton()
            }
            TextEditor(text: $store.text)
                .dockFont(.body)
                .scrollContentBackground(.hidden)
                .focused($focused)
                .padding(8)
                .frame(height: 190)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
                .overlay(alignment: .topLeading) {
                    if store.text.isEmpty {
                        Text("Write something")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                }
            HStack {
                Button("Copy") { CopyFeedback.copy(store.text, kind: .quickNote, symbol: "note.text") }
                    .disabled(store.text.isEmpty)
                Spacer()
                if let cleared, store.text.isEmpty {
                    Button("Undo") { store.text = cleared; self.cleared = nil }
                } else {
                    Button("Clear") { cleared = store.text; store.text = "" }
                        .disabled(store.text.isEmpty)
                }
            }
            .buttonStyle(.borderless)
            .dockFont(.callout)
        }
        .frame(width: 316)
        .onAppear { DispatchQueue.main.async { focused = true } }
    }
}

// MARK: Switch apps

/// The open apps, from the most recently used to the oldest.
final class AppSwitcherStore: ObservableObject {
    static let shared = AppSwitcherStore()

    @Published private(set) var apps: [NSRunningApplication] = []
    private var recent: [pid_t] = []
    private var observers: [NSObjectProtocol] = []

    private init() {
        if let front = NSWorkspace.shared.frontmostApplication { recent = [front.processIdentifier] }
        refresh()
    }

    func start() {
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let names: [NSNotification.Name] = [
            NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didActivateApplicationNotification,
        ]
        observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self else { return }
                if name == NSWorkspace.didActivateApplicationNotification,
                   let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                    self.recent.removeAll { $0 == app.processIdentifier }
                    self.recent.insert(app.processIdentifier, at: 0)
                }
                self.refresh()
            }
        }
        refresh()
    }

    func refresh() {
        let own = ProcessInfo.processInfo.processIdentifier
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != own && !$0.isTerminated
        }
        let rank = Dictionary(recent.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = running.enumerated().sorted {
            (rank[$0.element.processIdentifier] ?? Int.max, $0.offset) < (rank[$1.element.processIdentifier] ?? Int.max, $1.offset)
        }.map(\.element)
        // One tile per app: several instances of the same one (terminals, for example) count as the last used.
        var seen = Set<URL>()
        apps = ordered.filter { app in app.bundleURL.map { seen.insert($0).inserted } ?? true }
    }

    /// Like a click in the Dock: brings it to the front, shows what was hidden and reopens a window if there
    /// is none.
    func activate(_ app: NSRunningApplication) {
        app.unhide()
        guard let url = app.bundleURL else { app.activate(); return }
        // With several instances, opening by path would bring up any of them: go to the one in the tile.
        if NSWorkspace.shared.runningApplications
            .filter({ $0.bundleURL == url && $0.activationPolicy == .regular && !$0.isTerminated }).count > 1 {
            DockAppActions.bringForward(app)
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    static func icon(_ app: NSRunningApplication) -> NSImage {
        guard let url = app.bundleURL else { return app.icon ?? NSImage() }
        return IconStore.shared.image(for: url) ?? IconCache.shared.icon(for: url)
    }
}

struct AppSwitcherFace: View {
    let size: CGFloat
    @ObservedObject private var store = AppSwitcherStore.shared

    var body: some View {
        WidgetCard(size: size) {
            LazyVGrid(columns: [GridItem(.fixed(size * 0.34), spacing: size * 0.08), GridItem(.fixed(size * 0.34))], spacing: size * 0.08) {
                ForEach(store.apps.prefix(4), id: \.processIdentifier) { app in
                    Image(nsImage: AppSwitcherStore.icon(app))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: size * 0.34, height: size * 0.34)
                }
            }
            .frame(width: size, height: size)
        }
        .faceService { store.start() }
    }
}

struct AppSwitcherPanel: View {
    @ObservedObject private var store = AppSwitcherStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Switch apps").dockFont(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(78), spacing: 6), count: 4), spacing: 8) {
                ForEach(store.apps, id: \.processIdentifier) { app in
                    AppSwitcherTile(app: app) {
                        WidgetPanelController.shared.close()
                        store.activate(app)
                    }
                }
            }
        }
        .onAppear { store.start(); store.refresh() }
    }
}

private struct AppSwitcherTile: View {
    let app: NSRunningApplication
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(nsImage: AppSwitcherStore.icon(app))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 46, height: 46)
                    .opacity(app.isHidden ? 0.5 : 1)
                Text(app.localizedName ?? "")
                    .dockFont(.caption)
                    .lineLimit(1)
            }
            .padding(6)
            .frame(width: 78)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(hovering ? 0.1 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(app.localizedName ?? "")
    }
}

// MARK: Keep awake

/// The same "keep awake" as the Shortcuts widget, in a single icon: one click turns it on or off.
struct KeepAwakeFace: View {
    let size: CGFloat
    @ObservedObject private var store = QuickToggleStore.shared

    var body: some View {
        let on = store.keepAwake
        WidgetCard(size: size) {
            VStack(spacing: size * 0.05) {
                Image(systemName: DockQuickToggle.keepAwake.symbol(isOn: on))
                    .font(.system(size: size * 0.28, weight: .semibold))
                    .frame(width: size * 0.54, height: size * 0.54)
                    .background(Circle().fill(on ? Color.dockAccent : Color.primary.opacity(0.12)))
                    .foregroundStyle(on ? Color.white : Color.primary.opacity(0.85))
                // On a small icon the button color already tells the state.
                if !FaceText.isCompact(size) {
                    FaceFit(on ? String(localized: "Awake") : String(localized: "Normal"))
                        .faceFont(size * 0.14, weight: .medium)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: size, height: size)
        }
        .faceAction(.keepAwake)
    }
}

/// Only opens when turning on fails (a click in the dock turns it on and off directly).
struct KeepAwakePanel: View {
    @ObservedObject private var store = QuickToggleStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Keep awake", isOn: Binding(get: { store.keepAwake }, set: { _ in store.perform(.keepAwake) }))
                .toggleStyle(.switch)
                .dockFont(.headline)
            Text("While on, the screen stays lit and the Mac doesn’t sleep when idle.")
                .dockFont(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let failure = store.failure {
                Text(failure).dockFont(.caption).foregroundStyle(.red)
            }
        }
        .frame(width: 260)
    }
}
