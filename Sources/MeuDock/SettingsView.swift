import SwiftUI

/// Settings: sidebar with search (⌘F) and one panel per subject.
struct SettingsView: View {
    @ObservedObject var settings: DockSettings
    @ObservedObject private var navigation = SettingsNavigation.shared
    @ObservedObject private var permissions = PermissionCenter.shared
    @FocusState private var searching: Bool

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 230)
            Divider()
            detail
        }
        .frame(minWidth: 780, idealWidth: 920, maxWidth: .infinity, minHeight: 520, idealHeight: 700, maxHeight: .infinity)
        .background {
            Button("Search settings") { searching = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .onAppear { permissions.refresh() }
        // Choosing a search result leads to the setting found.
        .onChange(of: navigation.panel) { _, panel in revealHit(on: panel) }
    }

    // MARK: Sidebar

    private var query: String { navigation.query.trimmingCharacters(in: .whitespaces) }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search settings", text: $navigation.query)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .onSubmit {
                        guard let first = SettingsPanel.allCases.first(where: { $0.matches(query) != nil }) else { return }
                        if first == navigation.panel { revealHit(on: first) } else { navigation.panel = first }
                    }
                if !navigation.query.isEmpty {
                    Button { navigation.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(7)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.08)))
            .padding(10)
            List(selection: Binding(get: { navigation.panel }, set: { if let panel = $0 { navigation.panel = panel } })) {
                if query.isEmpty {
                    ForEach(SettingsGroup.allCases, id: \.self) { group in
                        Section {
                            ForEach(group.panels) { row($0, hits: []) }
                        } header: {
                            if let title = group.title { Text(title) }
                        }
                    }
                } else {
                    let results = SettingsPanel.allCases.compactMap { panel in panel.matches(query).map { (panel: panel, hits: $0) } }
                    ForEach(results, id: \.panel) { row($0.panel, hits: $0.hits) }
                    if results.isEmpty {
                        Text("Nothing found.").foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }

    /// Waits for the new panel to draw itself.
    private func revealHit(on panel: SettingsPanel) {
        let query = query
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { SettingsScroll.reveal(query, on: panel) }
    }

    private func row(_ panel: SettingsPanel, hits: [String]) -> some View {
        HStack(spacing: 8) {
            PanelIcon(panel: panel, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(panel.title)
                if !hits.isEmpty {
                    Text(hits.prefix(3).joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .badge(panel == .permissions ? AppPermission.core.filter { permissions.state($0) != .granted }.count : 0)
        .tag(panel)
    }

    // MARK: Panel

    @ViewBuilder private var detail: some View {
        // The gallery is a grid of cards: inside a Form it would become card on card.
        if navigation.panel == .widgets {
            ScrollView {
                VStack(spacing: 18) {
                    header(.widgets)
                    WidgetGalleryView()
                }
                .padding(20)
            }
            .id(SettingsPanel.widgets)
        } else {
            form(navigation.panel)
        }
    }

    private func header(_ panel: SettingsPanel) -> some View {
        VStack(spacing: 8) {
            PanelIcon(panel: panel, size: 48)
            Text(panel.title).font(.title2.bold()).foregroundStyle(.primary)
            Text(panel.summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .textCase(nil)
        .frame(maxWidth: .infinity)
    }

    private func form(_ panel: SettingsPanel) -> some View {
        Form {
            Section {
            } header: {
                VStack(spacing: 8) {
                    header(panel)
                    if panel.showsPreview { DockPreview().padding(.top, 6) }
                    if panel == .workspaces {
                        DockPreview(editable: true).padding(.top, 6)
                        Text("Drag an item sideways to reorder; drag it off the bar, or use its ⊖, to remove it.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .textCase(nil)
                .frame(maxWidth: .infinity)
            }
            content(panel)
            if !panel.widgetKinds.isEmpty { WidgetTogglesSection(kinds: panel.widgetKinds) }
        }
        .formStyle(.grouped)
        // Each panel starts from the top.
        .id(panel)
    }

    @ViewBuilder private func content(_ panel: SettingsPanel) -> some View {
        switch panel {
        case .general: general
        case .permissions: PermissionsSettingsSection()
        case .themes: ThemeSettingsSection(settings: settings)
        case .dock: DockSettingsSections(settings: settings)
        case .screens: ScreensSettingsSection(settings: settings)
        case .animations: AnimationSettingsSections(settings: settings)
        case .switcher: SwitcherSettingsSection(settings: settings)
        case .icons: IconSettingsSection()
        case .pets: PetSettingsSection(settings: settings)
        case .workspaces:
            WorkspaceSettingsSection()
            WorkspaceAppsSection()
        case .widgets: EmptyView()
        case .activities: LiveActivitiesSettingsSection()
        case .calendar: MeetingSettingsSection()
        case .clock:
            ClockSettingsSection()
            TimersSettingsSection()
        case .github: GitHubSettingsSection()
        case .agents:
            AgentsSettingsSection()
            AIUsageSettingsSection()
        case .clipboard: ClipboardSettingsSection()
        case .search: SearchSettingsSection()
        case .water: WaterSettingsSection()
        case .memo: VoiceMemoSettingsSection()
        case .mail: MailSettingsSection()
        case .system: PulseSettingsSection()
        case .terminal: TerminalSettingsSection()
        case .about: AboutSettingsSection()
        case .music:
            MusicSettingsSection()
            if AppVolumeMixer.isAvailable { AppVolumeShortcutsSection() }
        case .weather: WeatherSettingsSection()
        }
    }

    @ViewBuilder private var general: some View {
        LanguageSettingsSection()
        Section {
            Toggle("Open at login", isOn: $settings.launchAtLogin)
            Toggle("Hide Apple's Dock", isOn: $settings.hideNativeDock)
            Toggle("Hide when an app is full screen", isOn: $settings.hideInFullScreen)
            Toggle("Sound when removing a widget", isOn: $settings.removeSound)
            Toggle("Menu bar icon", isOn: $settings.showMenuBarIcon)
            LabeledContent("Welcome tour") {
                Button("Open the tour…") { OnboardingWindow.shared.show() }
            }
            if !settings.showMenuBarIcon {
                Text("Settings stay in the dock menu (right-click) and open when you launch MeuDock again.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        Section {
            Text("Drag icons to reorder them, or off the dock to remove. Drop apps on the dock to pin them, files on an app to open them, and on the Trash to delete them. Right-click the dock for the menu.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

}

/// The panel icon: the symbol in a colored square.
private struct PanelIcon: View {
    let panel: SettingsPanel
    let size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(panel.color.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: panel.symbol)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * 0.62, height: size * 0.62)
                    .foregroundStyle(.white)
            }
    }
}
