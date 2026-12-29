import SwiftUI

// The Settings sections that don't live next to the feature they configure.

struct DockSettingsSections: View {
    @ObservedObject var settings: DockSettings

    var body: some View {
        Section("Position on screen") {
            HStack(spacing: 10) {
                ForEach(DockEdge.allCases) { edge in
                    Button { settings.edge = edge } label: { card(edge) }
                        .buttonStyle(.plain)
                }
            }
            Toggle("Reverse the order when the Dock is on the right", isOn: $settings.reverseOnRight)
        }
        Section("Size") {
            LabeledContent("Icon size") {
                Slider(value: $settings.iconSize, in: DockSettings.iconSizes, step: 2)
            }
            Toggle("Shrink icons to fit the screen", isOn: $settings.shrinkToFit)
            Toggle("Magnification", isOn: $settings.magnify)
            LabeledContent("Magnified size") {
                Slider(value: $settings.magnifiedSize, in: 48...140, step: 2)
            }
            .disabled(!settings.magnify)
        }
        Section("Behavior") {
            Toggle("Automatically hide and show the dock", isOn: $settings.autohide)
            Toggle("Show and hide without sliding", isOn: $settings.instantHide)
            Toggle("Clicking the frontmost app hides it", isOn: $settings.clickToHide)
            Toggle("Bounce icon when opening an app", isOn: $settings.bounceOnLaunch)
            Toggle("Maximized windows above the dock", isOn: $settings.keepWindowsClear)
            Text(settings.autohide
                 ? "No effect while the dock auto-hides: windows can use the whole screen."
                 : "Shortens maximized or half-screen windows so they don't go under the dock. Needs Accessibility.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Show the Trash", isOn: $settings.showTrash)
            Toggle("Show app badges", isOn: $settings.showBadges)
            Toggle("Save energy on battery", isOn: $settings.saveEnergy)
            Text("On battery or in Low Power Mode, indicators, system readings, weather, GitHub and the Trash update less often.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        IndicatorSettingsSection(settings: settings)
    }

    /// A small screen with the bar on the chosen edge.
    private func card(_ edge: DockEdge) -> some View {
        let selected = settings.edge == edge
        let alignment: Alignment = edge == .bottom ? .bottom : edge == .left ? .leading : .trailing
        return VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.primary.opacity(0.3))
                .frame(width: 92, height: 60)
                .overlay(alignment: alignment) {
                    Capsule()
                        .fill(Color.primary.opacity(0.8))
                        .frame(width: edge.isVertical ? 7 : 50, height: edge.isVertical ? 38 : 7)
                        .padding(4)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
            Text(edge.title)
                .font(.caption)
                .foregroundStyle(selected ? .primary : .secondary)
        }
        .contentShape(Rectangle())
    }
}

struct AnimationSettingsSections: View {
    @ObservedObject var settings: DockSettings

    var body: some View {
        Section("Panel opening") {
            HStack(alignment: .top, spacing: 8) {
                ForEach(PanelOpening.allCases) { opening in
                    PanelOpeningCard(opening: opening, selected: settings.panelOpening == opening) {
                        settings.panelOpening = opening
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Text("How a widget panel comes out of the dock. Hover a card to see it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("Minimize") {
            Picker("Minimize effect", selection: $settings.minimizeEffect) {
                ForEach(MinimizeEffect.allCases) { Text($0.title).tag($0) }
            }
            if settings.minimizeEffect != .system {
                Text("The effect animates a picture of the window into the dock: it needs Screen Recording, and the picture stays only in memory. Without the permission, windows minimize as in macOS.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Toggle("Minimize windows into the app icon", isOn: $settings.minimizeToApp)
            Text(settings.minimizeToApp
                 ? "Minimized windows stay in the app's menu and preview."
                 : "Minimized windows appear on the dock, after the separator. Click to restore.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("Window previews") {
            Toggle("Window previews on hover", isOn: $settings.windowPreviews)
            LabeledContent("Delay before preview") {
                HStack {
                    Slider(value: $settings.previewDelay, in: 0...1.5, step: 0.05)
                    Text(String(format: "%.2f s", settings.previewDelay))
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
            }
            .disabled(!settings.windowPreviews)
        }
    }
}

struct SwitcherSettingsSection: View {
    @ObservedObject var settings: DockSettings

    var body: some View {
        Section("Window switcher") {
            Toggle("Use the window switcher", isOn: $settings.switcherEnabled)
            if settings.switcherEnabled && !WindowSwitcher.canReadKeys {
                Text("The Input Monitoring permission is missing (in the Permissions pane): without it the shortcut doesn't reach MeuDock.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Picker("Shortcut", selection: $settings.switcherShortcut) {
                ForEach(SwitcherShortcut.allCases) { Text($0.title).tag($0) }
            }
            Text(settings.switcherShortcut == .commandTab
                 ? "While MeuDock runs, the macOS ⌘Tab is off; it comes back when MeuDock quits or when you choose ⌥Tab."
                 : "Hold ⌥ and press Tab to move through windows; release to go. A quick tap returns to the previous window. The macOS ⌘Tab stays as it is.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Shortcut for the front app only", isOn: $settings.switcherFrontShortcut)
            if settings.switcherFrontShortcut {
                Text(settings.switcherShortcut == .commandTab
                     ? "⌘ with the key above Tab shows only the windows of the app in use; press it again to move on."
                     : "⌥ with the key above Tab shows only the windows of the app in use; press it again to move on.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Picker("Style", selection: $settings.switcherStyle) {
                ForEach(SwitcherStyle.allCases) { Text($0.title).tag($0) }
            }
            Text(settings.switcherStyle.detail + String(localized: " Uses the same theme as the dock."))
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("Opening", selection: $settings.switcherOpening) {
                ForEach(SwitcherOpening.allCases) { Text($0.title).tag($0) }
            }
            Picker("Selection", selection: $settings.switcherSelection) {
                ForEach(SwitcherSelectionLook.allCases) { Text($0.title).tag($0) }
            }
            .disabled(settings.switcherStyle.hasOwnSelection)
            if settings.switcherStyle.hasOwnSelection {
                Text("This style shows the selection in its own way.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Picker("On choose", selection: $settings.switcherChoosing) {
                ForEach(SwitcherChoosing.allCases) { Text($0.title).tag($0) }
            }
            if settings.switcherStyle == .list {
                Toggle("Preview beside the list", isOn: $settings.switcherListPreview)
            }
            Picker("Order", selection: $settings.switcherOrder) {
                ForEach(SwitcherOrder.allCases) { Text($0.title).tag($0) }
            }
            Picker("Windows from", selection: $settings.switcherDisplays) {
                ForEach(SwitcherDisplays.allCases) { Text($0.title).tag($0) }
            }
            Picker("Spaces", selection: $settings.switcherSpaces) {
                ForEach(SwitcherSpaces.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Include minimized windows", isOn: $settings.switcherMinimized)
            Toggle("Include hidden apps (⌘H)", isOn: $settings.switcherHidden)
            Toggle("Include open apps without windows", isOn: $settings.switcherWindowless)
            Toggle("Window thumbnails", isOn: $settings.switcherThumbnails)
            Text(settings.switcherStyle == .list
                 ? "With the switcher open: type to filter (after typing, releasing the key no longer chooses; use Return), ⌫ deletes, Tab and arrows move, Esc cancels, 1 to 9 jump, ⇧W closes the window, ⇧M minimizes and ⇧Q quits the app."
                 : "With the switcher open: Tab and arrows move, ⇧Tab goes back, Return or releasing the key chooses, Esc cancels, 1 to 9 jump, W closes the window, M minimizes and Q quits the app.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct PetSettingsSection: View {
    @ObservedObject var settings: DockSettings

    var body: some View {
        Section {
            Picker("Pet", selection: $settings.pet) {
                ForEach(PetKind.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            if settings.pet != .none {
                Text(settings.edge.isVertical
                     ? "The pet only appears with the dock at the bottom; it comes back when the dock does."
                     : "Walks along the dock, sleeps while the Mac is idle and reacts to clicks. Works with any theme.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct PermissionsSettingsSection: View {
    var body: some View {
        Section("The dock") {
            ForEach(AppPermission.core) { PermissionRow(permission: $0) }
            Text("Screen Recording and Input Monitoring may only apply after you reopen MeuDock.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("Only if you use the feature") {
            ForEach(AppPermission.onDemand) { PermissionRow(permission: $0) }
        }
        .onAppear { PermissionCenter.shared.refresh() }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in PermissionCenter.shared.refresh() }
    }
}

/// One switch per widget: when on, it is in the dock.
struct WidgetTogglesSection: View {
    var title = String(localized: "On the dock")
    let kinds: [DockWidgetKind]
    @ObservedObject private var store = DockWidgetStore.shared

    var body: some View {
        Section(title) {
            ForEach(kinds) { kind in
                Toggle(isOn: Binding(get: { store.contains(kind) }, set: { $0 ? store.add(kind) : store.remove(kind) })) {
                    Label(kind.title, systemImage: kind.symbol)
                }
            }
        }
    }
}

/// Mac apps not yet in the dock, to pin to the active workspace.
struct WorkspaceAppsSection: View {
    @ObservedObject private var dock = DockStore.shared
    @State private var installed: [URL] = []
    @State private var search = ""

    var body: some View {
        Section("Apps") {
            Button("Add the apps from the Apple Dock") {
                for url in AppleDockImport.read().apps where !isInDock(url) { dock.pin(url) }
            }
            TextField("Search apps", text: $search)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], spacing: 10) {
                ForEach(shown, id: \.self) { url in
                    Button { dock.pin(url) } label: { cell(url) }
                        .buttonStyle(.plain)
                }
            }
        }
        .onAppear { installed = Self.installedApps() }
    }

    private var shown: [URL] {
        installed.filter { url in
            !isInDock(url) && (search.isEmpty || Self.name(url).localizedStandardContains(search))
        }
    }

    /// Pinned or inside a group: pinning again would leave the app in two places.
    private func isInDock(_ url: URL) -> Bool { dock.isPinned(url) || dock.groupEntryID(containing: url) != nil }

    private func cell(_ url: URL) -> some View {
        VStack(spacing: 4) {
            Image(nsImage: IconCache.shared.icon(for: url))
                .resizable()
                .frame(width: 34, height: 34)
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "plus.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.accentColor)
                        .offset(x: 6, y: -4)
                }
            Text(Self.name(url)).font(.caption).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private static func name(_ url: URL) -> String {
        FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    /// The app folders and their subfolders (Utilities, vendor folders).
    private static func installedApps() -> [URL] {
        let manager = FileManager.default
        func contents(_ folder: URL) -> [URL] {
            (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        }
        let roots = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]
        var apps: [URL] = []
        for root in roots {
            for url in contents(URL(fileURLWithPath: root)) {
                if url.pathExtension == "app" { apps.append(url) }
                else { apps += contents(url).filter { $0.pathExtension == "app" } }
            }
        }
        return apps.filter { $0.lastPathComponent != "MeuDock.app" }
            .sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
    }
}

struct AboutSettingsSection: View {
    @ObservedObject private var updates = UpdateCheck.shared

    static func about(bundle: Bundle = .main) -> String {
        String(localized: "An independent project inspired by dock apps for macOS, not affiliated with any of them. Uses SwiftTerm (MIT), mediaremote-adapter (BSD-3), code adapted from Voulum (MIT) and OFL fonts; their licenses ship inside the app.", bundle: bundle)
    }

    var body: some View {
        Section {
            LabeledContent("Version") {
                Text(verbatim: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
            }
            Toggle("Check for new versions once a day", isOn: $updates.enabled)
            if let version = updates.newer {
                Link("MeuDock \(version) is available", destination: UpdateCheck.page)
            }
            Text(verbatim: Self.about())
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}
