import SwiftUI

// Advanced agent mode (F10.10.3): a single panel with overview, sessions, usage and limits, and the four
// widgets that open into it (sessions, limit as a ring, limits as bars and today's usage). The numbers are
// those of the stores that already existed: `AgentStore`, `AIUsageStore` and `AIHistoryStore`.

enum AgentsTab: String, CaseIterable, Identifiable {
    case overview, sessions, usage, limits
    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return String(localized: "Overview")
        case .sessions: return String(localized: "Sessions")
        case .usage: return String(localized: "Usage")
        case .limits: return String(localized: "Limits")
        }
    }
}

final class AgentsNavigation: ObservableObject {
    static let shared = AgentsNavigation()
    @Published var tab = AgentsTab.overview
}

// MARK: Limit windows

extension AIUsageWindow {
    var remaining: Double { max(0, min(100, 100 - used)) }

    /// Only the 5 h and weekly windows have a known duration, and the label identifies them.
    var duration: TimeInterval? {
        if label == AIFormat.windowLabel(seconds: 5 * 3600) { return 5 * 3600 }
        if label.hasPrefix(AIFormat.windowLabel(seconds: 7 * 86400)) { return 7 * 86400 }
        return nil
    }

    /// How much of the window has passed (0 to 1): where usage would be at a steady pace until reset.
    func elapsed(now: Date = Date()) -> Double? {
        guard let duration, let resetsAt, resetsAt > now else { return nil }
        return max(0, min(1, 1 - resetsAt.timeIntervalSince(now) / duration))
    }
}

extension AIProviderUsage {
    /// Without the credits, which are a balance and not a limit.
    var limitWindows: [AIUsageWindow] { windows.filter { $0.id != "credits" } }
}

private func remainingTint(_ remaining: Double, _ base: Color) -> Color {
    remaining <= 10 ? .red : remaining <= 25 ? .orange : base
}

// MARK: Faces

/// An icon with how many sessions are working.
struct AgentSessionsFace: View {
    let size: CGFloat
    @ObservedObject private var store = AgentStore.shared

    var body: some View {
        let working = store.sessions.filter { $0.state == .working }.count
        let waiting = store.needsYouCount
        VStack(spacing: size * 0.02) {
            Image(systemName: "sparkles")
                .font(.system(size: size * 0.22, weight: .semibold))
                .foregroundStyle(working > 0 ? Color.green : .secondary)
            Text("\(working)")
                .faceFont(size * 0.36, weight: .semibold, design: .rounded)
                .monospacedDigit()
                .foregroundStyle(working > 0 ? .primary : .secondary)
        }
        .overlay(alignment: .topTrailing) {
            if waiting > 0 {
                Circle().fill(Color.orange).frame(width: size * 0.18, height: size * 0.18).offset(x: size * 0.16, y: -size * 0.04)
            }
        }
    }
}

/// Ring with what remains of the limit chosen in Settings.
struct AgentLimitFace: View {
    let size: CGFloat
    @ObservedObject private var store = AIUsageStore.shared

    var body: some View {
        let usage = store.widgetUsage
        let window = usage.flatMap { store.widgetWindow(in: $0) }
        ZStack {
            Circle().stroke(Color.primary.opacity(0.14), lineWidth: size * 0.08)
            if let usage, let window {
                Circle()
                    .trim(from: 0, to: window.remaining / 100)
                    .stroke(remainingTint(window.remaining, usage.provider.color),
                            style: StrokeStyle(lineWidth: size * 0.08, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: 0) {
                if let usage, !FaceText.isCompact(size) { Image(systemName: usage.provider.symbol).font(.system(size: size * 0.14, weight: .semibold)).foregroundStyle(usage.provider.color) }
                // The ring of a small icon fits the digits, without the "%".
                Text(window.map { FaceText.isCompact(size) ? "\(Int($0.remaining.rounded()))" : AIFormat.percent($0.remaining) } ?? "–")
                    .faceFont(size * 0.18, weight: .semibold, design: .rounded)
                    .monospacedDigit()
            }
        }
        .frame(width: size * 0.72, height: size * 0.72)
        .faceService(start: { store.attach() }, stop: { store.detach() })
    }
}

/// A provider's windows as bars, with what remains in each.
struct AgentLimitsFace: View {
    let size: CGFloat
    let vertical: Bool
    @ObservedObject private var store = AIUsageStore.shared

    var body: some View {
        Group {
            if let usage = store.widgetUsage {
                let windows = Array(usage.limitWindows.prefix(2))
                VStack(spacing: size * (vertical ? 0.04 : 0.08)) {
                    if vertical, !FaceText.isCompact(size) {
                        Image(systemName: usage.provider.symbol).font(.system(size: size * 0.2, weight: .semibold)).foregroundStyle(usage.provider.color)
                    }
                    ForEach(windows) { window in
                        HStack(spacing: size * 0.08) {
                            if !vertical {
                                Image(systemName: usage.provider.symbol).font(.system(size: size * 0.13, weight: .semibold))
                                    .foregroundStyle(usage.provider.color)
                                Text(window.label)
                                    .faceFont(size * 0.13, weight: .medium)
                                    .lineLimit(1)
                                    .frame(width: size * 1.1, alignment: .leading)
                                AIUsageBar(used: window.used, tint: usage.provider.color, height: size * 0.08)
                            }
                            Text(AIFormat.percent(window.remaining))
                                .faceFont(size * 0.16, weight: .semibold, design: .rounded)
                                .monospacedDigit()
                                .foregroundStyle(remainingTint(window.remaining, .primary))
                                .lineLimit(1)
                                .frame(width: vertical ? nil : max(size * 0.48, 27), alignment: .trailing)
                        }
                    }
                }
                .padding(.horizontal, vertical ? 0 : size * 0.1)
            } else {
                Text(vertical ? "–" : "No limits").faceFont(size * 0.15, weight: .medium).foregroundStyle(.secondary)
            }
        }
        .faceService(start: { store.attach() }, stop: { store.detach() })
    }
}

/// What was spent today, according to the Claude Code and Codex logs.
struct AgentTodayFace: View {
    let size: CGFloat
    let vertical: Bool
    @ObservedObject private var history = AIHistoryStore.shared

    var body: some View {
        let today = history.snapshot?.today
        VStack(alignment: vertical ? .center : .leading, spacing: 0) {
            Text("Today").faceFont(size * 0.14, weight: .medium).foregroundStyle(.secondary)
            Group {
                if vertical, let cost = today?.cost {
                    // At the width of one icon the full value does not fit: drop the cents.
                    FaceFit(AIFormat.money(cost), "$" + cost.formatted(.number.precision(.fractionLength(0))),
                            "$" + cost.formatted(.number.notation(.compactName)))
                } else {
                    Text(today.map { AIFormat.money($0.cost) } ?? "–")
                }
            }
            .faceFont(size * (vertical ? 0.2 : 0.3), weight: .semibold, design: .rounded)
            .monospacedDigit()
            if let today, !vertical, FaceText.lines(size) >= 3 {
                Text("\(AIFormat.tokens(today.tokens)) tokens").faceFont(size * 0.14).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: vertical ? .center : .leading)
        .padding(.horizontal, vertical ? 0 : size * 0.12)
        .faceService(start: { history.attach() }, stop: { history.detach() })
    }
}

// MARK: Panel

struct AgentsAdvancedPanel: View {
    /// Tab of the widget that opened the panel.
    var start = AgentsTab.overview
    @ObservedObject private var navigation = AgentsNavigation.shared
    @ObservedObject private var store = AgentStore.shared
    @ObservedObject private var usage = AIUsageStore.shared
    @ObservedObject private var history = AIHistoryStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            ScrollView {
                Group {
                    switch navigation.tab {
                    case .overview: AgentsOverviewPage()
                    case .sessions: AgentsSessionsPage()
                    case .usage: AIHistoryView()
                    case .limits: AgentsLimitsPage()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(height: height)
        }
        .frame(width: 620)
        .onAppear {
            navigation.tab = start
            store.refreshStatus()
            usage.attach(panel: true)
            history.attach()
        }
        .onDisappear {
            usage.detach(panel: true)
            history.detach()
        }
    }

    /// Fits on the display the panel came from.
    private var height: CGFloat {
        let screen = WidgetPanelController.shared.screen ?? NSScreen.main
        return min(420, max(240, (screen?.visibleFrame.height ?? 900) - 260))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Picker("Show", selection: $navigation.tab) {
                ForEach(AgentsTab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer()
            if usage.loading || history.scanning { ProgressView().controlSize(.small) }
            if let updated = usage.updated {
                Text("Updated \(updated.formatted(date: .omitted, time: .shortened))").dockFont(.caption).foregroundStyle(.secondary)
            }
            AgentsPrivacyButton()
            Button { usage.retry(); usage.refreshTokens(); history.refresh(force: true) } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .help("Refresh")
                .disabled(usage.loading || history.scanning)
            Button {
                WidgetPanelController.shared.close()
                AppDelegate.shared?.showSettings(.agents)
            } label: { Image(systemName: "gearshape") }
                .buttonStyle(.borderless)
                .help("Settings…")
        }
    }
}

/// Requests waiting for a reply: shown on the first two tabs.
private struct AgentsPrompts: View {
    @ObservedObject private var store = AgentStore.shared

    var body: some View {
        ForEach(store.prompts) { prompt in
            AgentPromptCard(prompt: prompt, session: store.session(prompt.sessionID))
        }
    }
}

private struct AgentsBlock<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

private struct AgentsOverviewPage: View {
    @ObservedObject private var store = AgentStore.shared
    @ObservedObject private var usage = AIUsageStore.shared
    @ObservedObject private var history = AIHistoryStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AgentsPrompts()
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 10) {
                    AgentsBlock {
                        title(String(localized: "Sessions"), .sessions)
                        let working = store.sessions.filter { $0.state == .working }.count
                        Text("\(working) working · \(store.sessions.count) open").dockFont(.callout)
                        ForEach(store.faceSessions.prefix(3)) { session in
                            AgentSessionRow(session: session, tokens: history.snapshot?.sessions[session.id])
                        }
                        if store.sessions.isEmpty {
                            Text(store.connectedNames.isEmpty ? "No agent connected." : "No open session.")
                                .dockFont(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                VStack(spacing: 10) {
                    AgentsBlock {
                        title(String(localized: "Usage"), .usage)
                        if let snapshot = history.snapshot {
                            HStack {
                                total(String(localized: "Today"), snapshot.today)
                                total(String(localized: "30 days"), snapshot.total)
                            }
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    AgentsBlock {
                        title(String(localized: "Limits"), .limits)
                        let entries = usage.faceEntries(limit: 4)
                        ForEach(entries, id: \.provider) { entry in
                            if let window = entry.limitWindows.max(by: { $0.used < $1.used }) {
                                HStack(spacing: 6) {
                                    Image(systemName: entry.provider.symbol).foregroundStyle(entry.provider.color).frame(width: 14)
                                    Text(entry.provider.title).dockFont(.callout).frame(width: 80, alignment: .leading)
                                    AIUsageBar(used: window.used, tint: entry.provider.color)
                                    Text("\(AIFormat.percent(window.remaining)) left")
                                        .dockFont(.caption).monospacedDigit().foregroundStyle(remainingTint(window.remaining, .secondary))
                                }
                            }
                        }
                        if entries.isEmpty {
                            Text("No limits reported.").dockFont(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func title(_ text: String, _ tab: AgentsTab) -> some View {
        Button { AgentsNavigation.shared.tab = tab } label: {
            HStack(spacing: 4) {
                Text(text).dockFont(.caption.weight(.semibold))
                Image(systemName: "chevron.right").font(.caption2)
            }
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func total(_ label: String, _ amount: AIHistoryAmount) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).dockFont(.caption).foregroundStyle(.secondary)
            Text(AIFormat.money(amount.cost)).dockFont(.system(.title3, design: .rounded).weight(.semibold)).monospacedDigit()
            Text("\(AIFormat.tokens(amount.tokens)) tokens").dockFont(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AgentsSessionsPage: View {
    @ObservedObject private var store = AgentStore.shared
    @ObservedObject private var history = AIHistoryStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AgentsPrompts()
            ForEach(store.faceSessions) { session in
                AgentSessionRow(session: session, tokens: history.snapshot?.sessions[session.id])
            }
            if store.sessions.isEmpty {
                Text(store.connectedNames.isEmpty
                     ? "No agent connected. Connect one in Settings, Agents panel."
                     : "No open sessions. Sessions show up here from their next event (opening, sending a prompt, using a tool).")
                    .dockFont(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct AgentsLimitsPage: View {
    @ObservedObject private var store = AIUsageStore.shared
    @State private var picked: AIProvider?

    var body: some View {
        let selected = picked.flatMap { store.enabled.contains($0) ? $0 : nil } ?? store.widgetUsage?.provider ?? store.enabled.first
        if let selected {
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 6) {
                    ForEach(store.enabled) { provider in row(provider, selected: provider == selected) }
                }
                .frame(width: 210)
                AgentsBlock { detail(selected) }
            }
        } else {
            Text("No provider enabled. Pick one in Settings, Agents pane.").dockFont(.callout).foregroundStyle(.secondary)
        }
    }

    private func row(_ provider: AIProvider, selected: Bool) -> some View {
        let window = store.usage[provider]?.limitWindows.max { $0.used < $1.used }
        return Button { picked = provider } label: {
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: provider.symbol).foregroundStyle(provider.color).frame(width: 14)
                    Text(provider.title).dockFont(.callout.weight(.medium))
                    Spacer()
                    Text(window.map { AIFormat.percent($0.remaining) } ?? String(localized: "Unavailable"))
                        .dockFont(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                AIUsageBar(used: window?.used ?? 0, tint: provider.color, height: 4)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(selected ? 0.1 : 0.03)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func detail(_ provider: AIProvider) -> some View {
        let usage = store.usage[provider]
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: provider.symbol).foregroundStyle(provider.color)
            Text(provider.title).dockFont(.headline)
            if let plan = usage?.plan { Text(plan).dockFont(.caption).foregroundStyle(.secondary) }
            Spacer()
            if let usage { Text("Read \(AIFormat.ago(usage.fetched))").dockFont(.caption).foregroundStyle(.secondary) }
        }
        if let usage {
            ForEach(usage.windows) { window in
                if window.id == "credits" {
                    HStack { Text(window.label); Spacer(); Text(window.detail ?? "") }.dockFont(.callout)
                } else {
                    windowView(window, provider: provider)
                }
            }
            if let note = usage.note { Text(note).dockFont(.caption).foregroundStyle(.secondary) }
        }
        if provider == .codex { CodexResetCreditsRow() }
        if let problem = store.problems[provider] {
            Label(problem, systemImage: "exclamationmark.triangle").dockFont(.caption).foregroundStyle(.secondary)
        } else if store.signedOut.contains(provider) {
            Text(provider.signInHint).dockFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func windowView(_ window: AIUsageWindow, provider: AIProvider) -> some View {
        let pace = window.elapsed()
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label).dockFont(.callout.weight(.medium))
                Spacer()
                if let resets = window.resetsAt { Text(AIFormat.reset(resets)).dockFont(.caption).foregroundStyle(.secondary) }
            }
            HStack(alignment: .firstTextBaseline) {
                Text("\(AIFormat.percent(window.remaining)) left")
                    .dockFont(.system(.title3, design: .rounded).weight(.semibold))
                    .foregroundStyle(remainingTint(window.remaining, .primary))
                Spacer()
                Text("\(AIFormat.percent(window.used)) used").dockFont(.caption).foregroundStyle(.secondary)
            }
            AIUsageBar(used: window.used, tint: provider.color, height: 8)
                .overlay {
                    // Pace mark: where usage would be if it were steady until reset.
                    if let pace {
                        GeometryReader { geo in
                            Capsule().fill(Color.primary).frame(width: 2, height: 14).position(x: geo.size.width * pace, y: 4)
                        }
                    }
                }
                .padding(.vertical, 3)
            if window.used >= 100 {
                Text("Limit reached").dockFont(.caption).foregroundStyle(.red)
            } else if let pace, window.used > pace * 100 + 5 {
                Text("Ahead of pace: runs out before it resets.").dockFont(.caption).foregroundStyle(.orange)
            }
            if let detail = window.detail { Text(detail).dockFont(.caption).foregroundStyle(.secondary) }
        }
        .monospacedDigit()
    }
}
