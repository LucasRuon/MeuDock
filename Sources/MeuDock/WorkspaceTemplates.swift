import SwiftUI

/// A ready-made workspace: widgets only, with the "+" for apps (F10.12).
enum WorkspaceTemplate: CaseIterable {
    case health, work, design, development, study, creator, home

    var name: String {
        switch self {
        case .health: return String(localized: "Health")
        case .work: return String(localized: "Work")
        case .design: return "Design"
        case .development: return String(localized: "Development")
        case .study: return String(localized: "Study")
        case .creator: return String(localized: "Creator")
        case .home: return String(localized: "Home")
        }
    }

    var summary: String {
        switch self {
        case .health: return String(localized: "Hydration, focus periods, reminders and sun hours.")
        case .work: return String(localized: "Schedule, inbox, a note and the Mac's toggles.")
        case .design: return String(localized: "Color picker, screenshots, emoji and app switching.")
        case .development: return String(localized: "A shell, agent sessions, contributions and processor load.")
        case .study: return String(localized: "Focus periods, a countdown, tasks, conversions and search.")
        case .creator: return String(localized: "Record voice and screen, play music and control audio.")
        case .home: return String(localized: "The weather outside, music, hydration and the people close to you.")
        }
    }

    var symbol: String {
        switch self {
        case .health: return "heart"
        case .work: return "briefcase"
        case .design: return "paintbrush"
        case .development: return "chevron.left.forwardslash.chevron.right"
        case .study: return "book"
        case .creator: return "camera"
        case .home: return "house"
        }
    }

    /// In the order they go into the dock.
    var widgets: [DockWidget] {
        switch self {
        case .health:
            return [DockWidget(.waterGlass), DockWidget(.focus), DockWidget(.reminders), DockWidget(.sunTimes), DockWidget(.dayRing)]
        case .work:
            return [DockWidget(.nextMeeting), DockWidget(.nextTwo), DockWidget(.mailUnread), DockWidget(.quickNote), DockWidget(.toggles)]
        case .design:
            return [DockWidget(.colorPicker), DockWidget(.screenshot), DockWidget(.screenshotHistory), DockWidget(.emoji), DockWidget(.appSwitcher)]
        case .development:
            return [DockWidget(.terminal), DockWidget(.agents), DockWidget(.githubContributions), DockWidget(.pulseCPU), DockWidget(.clipboard)]
        case .study:
            return [DockWidget(.focus), DockWidget(.countdown), DockWidget(.reminders), DockWidget(.quickNote), DockWidget(.converter),
                    DockWidget(.webSearch)]
        case .creator:
            return [DockWidget(.voiceMemo), DockWidget(.screenshot), DockWidget(.screenshotHistory), DockWidget(.player),
                    DockWidget(.soundOutput), DockWidget(.micMute)]
        case .home:
            return [DockWidget(.forecast), DockWidget(.miniPlayer), DockWidget(.water), DockWidget(.contacts), DockWidget(.yearDots)]
        }
    }
}

struct WorkspaceTemplatesSection: View {
    var body: some View {
        Section("Ready-made sets") {
            ForEach(WorkspaceTemplate.allCases, id: \.self) { template in
                HStack(spacing: 10) {
                    Image(systemName: template.symbol)
                        .frame(width: 20)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: template.name)
                        Text(verbatim: template.summary).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Add") { WorkspaceStore.shared.add(template: template) }
                }
            }
            Text("Each template creates a new set and switches to it: widgets only, without Finder or other open apps, with the + button for your apps. Some widgets ask for macOS permission when they enter the dock.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
