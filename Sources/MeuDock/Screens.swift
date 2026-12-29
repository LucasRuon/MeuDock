import AppKit
import SwiftUI

// Screens (F10.5.2): which ones the dock appears on, what each one shows, the question when a new one is
// connected and the "Screens" panel in Settings.

private nonisolated(unsafe) var screenUUIDKey: UInt8 = 0

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    /// Identity that survives disconnecting and reconnecting. Kept on the instance: the dock loop asks for it
    /// several times a frame, and finding it goes through ColorSync.
    var uuid: String {
        if let known = objc_getAssociatedObject(self, &screenUUIDKey) as? String { return known }
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return String(displayID) }
        let found = CFUUIDCreateString(nil, uuid) as String
        objc_setAssociatedObject(self, &screenUUIDKey, found, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return found
    }

    var isBuiltin: Bool { CGDisplayIsBuiltin(displayID) != 0 }

    /// Left to right, as in System Settings › Displays.
    static var arranged: [NSScreen] {
        screens.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
    }

    static var underPointer: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(mouse, $0.frame, false) }
    }
}

/// What was chosen for a screen; whatever is nil follows the general setting.
struct DisplayPrefs: Codable, Equatable {
    var name: String
    /// Only applies in "Custom" mode.
    var shows: Bool?
    /// Workspace the screen always shows (id); nil follows the active one.
    var workspace: String?
    var liveActivities: Bool?
    var edge: String?
}

enum NewDisplayBehavior: String, CaseIterable, Identifiable {
    case ask, show, hide
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ask: return String(localized: "Ask")
        case .show: return String(localized: "Show the dock")
        case .hide: return String(localized: "Don’t show the dock")
        }
    }
}

extension DockSettings {
    static let activityAutomatic = "auto"
    static let activityPointer = "pointer"

    /// Screens that have a dock. Never empty: with Apple's Dock hidden, there is always a dock.
    var dockScreens: [NSScreen] {
        let all = NSScreen.screens
        let chosen: [NSScreen]
        switch displayMode {
        case .main: chosen = []
        case .all: chosen = all
        case .builtin: chosen = all.filter(\.isBuiltin)
        case .external: chosen = all.filter { !$0.isBuiltin }
        case .custom: chosen = all.filter { displays[$0.uuid]?.shows == true }
        }
        return chosen.isEmpty ? Array(all.prefix(1)) : chosen
    }

    func showsDock(on screen: NSScreen) -> Bool { dockScreens.contains { $0.uuid == screen.uuid } }

    /// Turns the dock on or off on a screen: switches to "Custom" starting from what is on view.
    /// The last screen with a dock doesn't turn off, and asking for what the screen already does doesn't change
    /// the mode.
    func setShowsDock(_ on: Bool, on screen: NSScreen) {
        let target = screen.uuid
        let shown = Set(dockScreens.map(\.uuid))
        if shown.contains(target) == on || (!on && shown.count == 1) { return }
        var next = displays
        for other in NSScreen.screens {
            next[other.uuid, default: DisplayPrefs(name: other.localizedName)].shows = shown.contains(other.uuid)
        }
        // Disconnected ones follow what the previous mode would do with them.
        let connected = Set(NSScreen.screens.map(\.uuid))
        for key in next.keys where !connected.contains(key) && next[key]?.shows == nil { next[key]?.shows = displayMode == .all }
        next[target]?.shows = on
        displays = next
        displayMode = .custom
    }

    func update(_ screen: NSScreen, _ change: (inout DisplayPrefs) -> Void) {
        var prefs = displays[screen.uuid] ?? DisplayPrefs(name: screen.localizedName)
        change(&prefs)
        if displays[screen.uuid] != prefs { displays[screen.uuid] = prefs }
    }

    var mainDisplayEdge: DockEdge? {
        mainDisplayEdge(screens: NSScreen.screens.map(\.uuid), shown: dockScreens.map(\.uuid))
    }

    /// Screen order comes from NSScreen.screens, whose first entry is the main display.
    func mainDisplayEdge(screens: [String], shown: [String]) -> DockEdge? {
        guard let main = screens.first, shown.contains(main) else { return nil }
        return displays[main]?.edge.flatMap(DockEdge.init(rawValue:)) ?? edge
    }

    func edge(for screen: NSScreen) -> DockEdge {
        displays[screen.uuid]?.edge.flatMap(DockEdge.init(rawValue:)) ?? edge
    }

    /// The dock position of the screen the frame is on (the destination of a minimized window).
    func edge(toward rect: NSRect?) -> DockEdge {
        rect.flatMap { rect in NSScreen.screens.first { $0.frame.intersects(rect) } }.map { edge(for: $0) } ?? edge
    }

    /// Position on screen from the dock menu: on a screen with its own position, changes only that one.
    func setEdge(_ new: DockEdge, on screen: NSScreen?) {
        if let screen, displays[screen.uuid]?.edge != nil { update(screen) { $0.edge = new.rawValue } }
        else { edge = new }
    }

    /// The screen's fixed workspace, when it isn't the active one (the active one uses the dock's live items).
    func fixedWorkspaceID(for screen: NSScreen) -> String? {
        guard let id = displays[screen.uuid]?.workspace, id != WorkspaceStore.shared.activeID,
              WorkspaceStore.shared.list.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    /// The screens that can receive Live Activities; never empty.
    var activityScreens: [NSScreen] {
        let allowed = NSScreen.screens.filter { displays[$0.uuid]?.liveActivities ?? true }
        return allowed.isEmpty ? Array(NSScreen.screens.prefix(1)) : allowed
    }
}

// MARK: New screens

/// Records the known screens and decides what to do when one never seen before appears.
final class DisplayWatcher {
    static let shared = DisplayWatcher()
    private let settings = DockSettings.shared
    private var prompts: [String: NSPanel] = [:]

    /// Called at launch and on every screen change. The first time, only records the ones there are.
    func refresh() {
        let connected = Set(NSScreen.screens.map(\.uuid))
        for (uuid, panel) in prompts where !connected.contains(uuid) {
            panel.orderOut(nil)
            prompts[uuid] = nil
        }
        let first = settings.displays.isEmpty
        for screen in NSScreen.screens {
            if settings.displays[screen.uuid] == nil {
                settings.update(screen) { _ in }
                if !first { arrived(screen) }
            } else if let panel = prompts[screen.uuid] {
                place(panel, on: screen)
            }
        }
    }

    /// "Mac only" and "External only" already decide by the type of screen.
    func arrived(_ screen: NSScreen) {
        guard settings.displayMode != .builtin, settings.displayMode != .external else { return }
        switch settings.newDisplay {
        case .ask: ask(screen)
        case .show: settings.setShowsDock(true, on: screen)
        case .hide: settings.setShowsDock(false, on: screen)
        }
    }

    private func ask(_ screen: NSScreen) {
        let uuid = screen.uuid
        prompts[uuid]?.orderOut(nil)
        let card = NewDisplayPromptView(name: screen.localizedName) { [weak self] show in
            guard let self else { return }
            self.prompts.removeValue(forKey: uuid)?.orderOut(nil)
            if let screen = NSScreen.screens.first(where: { $0.uuid == uuid }) { self.settings.setShowsDock(show, on: screen) }
        }
        let panel = overlayPanel(FirstClickHostingView(rootView: card))
        prompts[uuid] = panel
        place(panel, on: screen)
        panel.orderFrontRegardless()
    }

    private func place(_ panel: NSPanel, on screen: NSScreen) {
        guard let size = panel.contentView?.fittingSize else { return }
        let visible = screen.visibleFrame
        panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                              width: size.width, height: size.height), display: true)
    }

    /// A large number on each screen, for a few seconds.
    func identify() {
        for (index, screen) in NSScreen.arranged.enumerated() {
            let view = NSHostingView(rootView: ScreenBadge(number: index + 1, name: screen.localizedName))
            let panel = overlayPanel(view)
            panel.ignoresMouseEvents = true
            place(panel, on: screen)
            panel.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { panel.orderOut(nil) }
        }
    }

    private func overlayPanel(_ content: NSView) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = content
        return panel
    }
}

/// The panel never becomes the active window: the first click already has to count.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct NewDisplayPromptView: View {
    let name: String
    let choose: (Bool) -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "display").font(.system(size: 34)).foregroundStyle(.tint)
            Text("New display: \(name)").font(.headline)
            Text("Show the dock on it too? You can change this later in Settings › Displays.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Don’t show") { choose(false) }
                Button("Show the dock") { choose(true) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct ScreenBadge: View {
    let number: Int
    let name: String

    var body: some View {
        VStack(spacing: 4) {
            Text(verbatim: "\(number)").font(.system(size: 96, weight: .bold, design: .rounded))
            Text(verbatim: name).font(.title3)
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

// MARK: Settings

/// The screen chosen in the panel.
final class ScreenSelection: ObservableObject {
    static let shared = ScreenSelection()
    @Published var uuid = ""
}

struct ScreensSettingsSection: View {
    @ObservedObject var settings: DockSettings
    @ObservedObject private var selection = ScreenSelection.shared
    @ObservedObject private var workspaces = WorkspaceStore.shared
    @State private var screens = NSScreen.arranged

    private var selected: NSScreen? { screens.first { $0.uuid == selection.uuid } ?? screens.first }

    var body: some View {
        Section("Show the Dock On") {
            Picker("Show the Dock On", selection: $settings.displayMode) {
                ForEach(DockDisplayMode.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
        }
        Section {
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(screens.enumerated()), id: \.element.uuid) { index, screen in
                    Button { selection.uuid = screen.uuid } label: { card(screen, number: index + 1) }
                        .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity)
            HStack {
                Spacer()
                Button("Identify displays") { DisplayWatcher.shared.identify() }
            }
        } header: {
            Text("Arrangement")
        } footer: {
            Text("Left to right, as in System Settings › Displays. Click a display to adjust it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screens = NSScreen.arranged
        }
        if let screen = selected { options(screen) }
        Section("Live Activities") {
            Picker("Show Live Activities on", selection: $settings.activityScreen) {
                Text("Automatic").tag(DockSettings.activityAutomatic)
                Text("Display with the pointer").tag(DockSettings.activityPointer)
                ForEach(screens, id: \.uuid) { Text(verbatim: $0.localizedName).tag($0.uuid) }
                if ![DockSettings.activityAutomatic, DockSettings.activityPointer].contains(settings.activityScreen),
                   !screens.contains(where: { $0.uuid == settings.activityScreen }) {
                    Text(verbatim: settings.displays[settings.activityScreen]?.name ?? "—").tag(settings.activityScreen)
                }
            }
            Text("On automatic, agents show on the main dock, and volume and brightness on the display with the pointer.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("New displays") {
            Picker("When a new display is connected", selection: $settings.newDisplay) {
                ForEach(NewDisplayBehavior.allCases) { Text($0.title).tag($0) }
            }
            .disabled(settings.displayMode == .builtin || settings.displayMode == .external)
        }
    }

    @ViewBuilder private func options(_ screen: NSScreen) -> some View {
        let prefs = settings.displays[screen.uuid]
        let shows = settings.showsDock(on: screen)
        let activities = prefs?.liveActivities ?? true
        Section {
            Toggle("Show the dock on this display", isOn: Binding(
                get: { shows }, set: { settings.setShowsDock($0, on: screen) }))
                .disabled(shows && settings.dockScreens.count == 1)
            Picker("Shows", selection: Binding(
                get: { prefs?.workspace.flatMap { id in workspaces.list.first { $0.id == id }?.id } ?? "" },
                set: { id in settings.update(screen) { $0.workspace = id.isEmpty ? nil : id } })) {
                Text("Active set").tag("")
                ForEach(workspaces.list) { Text(verbatim: $0.name).tag($0.id) }
            }
            .disabled(!shows)
            Picker("Position", selection: Binding(
                get: { prefs?.edge.flatMap(DockEdge.init(rawValue:))?.rawValue ?? "" },
                set: { edge in settings.update(screen) { $0.edge = edge.isEmpty ? nil : edge } })) {
                Text("Default (\(settings.edge.title))").tag("")
                ForEach(DockEdge.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .disabled(!shows)
            Toggle("Show Live Activities", isOn: Binding(
                get: { activities }, set: { value in settings.update(screen) { $0.liveActivities = value } }))
                .disabled(activities && settings.activityScreens.count == 1)
            if prefs?.workspace != nil {
                Text("With a fixed set, a set shortcut pressed with the pointer on this display switches only this one. To arrange its items, make that set the active one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(verbatim: screen.localizedName)
        }
    }

    /// A screen in miniature, with the bar on the edge where the dock is.
    private func card(_ screen: NSScreen, number: Int) -> some View {
        let shows = settings.showsDock(on: screen)
        let edge = settings.edge(for: screen)
        let selected = screen.uuid == self.selected?.uuid
        let alignment: Alignment = edge == .bottom ? .bottom : edge == .left ? .leading : .trailing
        let width: CGFloat = 116
        let height = width * screen.frame.height / max(screen.frame.width, 1)
        return VStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 7)
                .fill(LinearGradient(colors: [Color(red: 0.27, green: 0.31, blue: 0.5), Color(red: 0.55, green: 0.38, blue: 0.47)],
                                     startPoint: .top, endPoint: .bottom))
                .opacity(shows ? 1 : 0.35)
                .overlay(alignment: alignment) {
                    if shows {
                        Capsule()
                            .fill(Color.white.opacity(0.85))
                            .frame(width: edge.isVertical ? 5 : width * 0.55, height: edge.isVertical ? height * 0.55 : 5)
                            .padding(4)
                    }
                }
                .overlay { Text(verbatim: "\(number)").font(.title3.bold()).foregroundStyle(.white.opacity(0.9)) }
                .frame(width: width, height: height)
                .padding(3)
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
                .frame(height: 100)
            Text(verbatim: screen.localizedName).font(.caption.bold()).lineLimit(1)
            Text(shows ? "Shows the dock" : "No dock").font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: 160)
        .contentShape(Rectangle())
    }
}
