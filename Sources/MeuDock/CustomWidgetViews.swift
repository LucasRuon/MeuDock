import AppKit
import SwiftUI
import WebKit

private func statusColor(_ status: CustomWidgetCardData.Status?) -> Color {
    switch status {
    case .success: return .green
    case .failure: return .red
    case .running: return .yellow
    case .warning: return .orange
    case .neutral, nil: return .secondary
    }
}

private func symbol(_ name: String?, else fallback: String) -> String {
    for candidate in [name, fallback].compactMap({ $0 }) where NSImage(systemSymbolName: candidate, accessibilityDescription: nil) != nil {
        return candidate
    }
    return "puzzlepiece.extension"
}

// MARK: Dock face

struct CustomWidgetFace: View {
    let id: String
    let size: CGFloat
    var vertical = false
    @ObservedObject private var center = CustomWidgetCenter.shared

    var body: some View {
        let widget = CustomWidgetLibrary.widget(id)
        let state = center.states[id]
        let span = CGFloat(widget?.manifest?.size ?? 1)
        WidgetCard(size: size) {
            content(widget, state, wide: span > 1 && !vertical)
                .frame(width: vertical ? size : size * span, height: vertical ? size * span : size)
        }
    }

    @ViewBuilder
    private func content(_ widget: CustomWidget?, _ state: CustomWidgetState?, wide: Bool) -> some View {
        if let widget, let manifest = widget.manifest {
            if !CustomWidgetLibrary.isApproved(widget) {
                mark("lock.shield", .orange)
            } else if manifest.face == .web {
                if let image = state?.image {
                    Image(nsImage: image).resizable().interpolation(.high)
                } else {
                    mark(manifest.icon, .secondary)
                }
            } else {
                card(manifest, state?.card, wide: wide)
            }
        } else {
            mark("exclamationmark.triangle", .orange)
        }
    }

    private func mark(_ name: String, _ color: Color) -> some View {
        Image(systemName: symbol(name, else: "puzzlepiece.extension"))
            .font(.system(size: size * 0.4))
            .foregroundStyle(color)
    }

    private func card(_ manifest: CustomWidgetManifest, _ data: CustomWidgetCardData?, wide: Bool) -> some View {
        let icon = Image(systemName: symbol(data?.icon, else: manifest.icon))
            .font(.system(size: size * (wide ? 0.34 : 0.3), weight: .medium))
            .foregroundStyle(data?.status == nil ? Color.primary : statusColor(data?.status))
        let title = Text(data?.text ?? manifest.name)
            .faceFont(size * (wide ? 0.24 : 0.2), weight: .semibold)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
        return Group {
            if wide {
                HStack(spacing: size * 0.14) {
                    icon.frame(width: size * 0.44)
                    VStack(alignment: .leading, spacing: size * 0.05) {
                        title
                        if let subtitle = data?.subtitle {
                            Text(subtitle)
                                .faceFont(size * 0.18)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if let progress = data?.progress { ProgressBar(value: progress, color: statusColor(data?.status)) }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, size * 0.16)
            } else {
                VStack(spacing: size * 0.06) {
                    icon
                    title
                    if let progress = data?.progress { ProgressBar(value: progress, color: statusColor(data?.status)) }
                }
                .padding(.horizontal, size * 0.08)
            }
        }
    }
}

private struct ProgressBar: View {
    let value: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.15))
                Capsule().fill(color == .secondary ? Color.dockAccent : color).frame(width: geo.size.width * value)
            }
        }
        .frame(height: 4)
    }
}

// MARK: Panel

struct CustomWidgetPanel: View {
    let id: String
    @ObservedObject private var center = CustomWidgetCenter.shared
    @State private var pageHeight: CGFloat = 200

    var body: some View {
        let widget = CustomWidgetLibrary.widget(id)
        let manifest = widget?.manifest
        let state = center.states[id]
        let approved = widget.map(CustomWidgetLibrary.isApproved) ?? false
        let width = CGFloat(manifest?.panelWidth ?? 320)

        VStack(alignment: .leading, spacing: 12) {
            header(widget, state, approved: approved)
            if let widget, let manifest {
                if !approved {
                    consent(widget, manifest)
                } else if let page = manifest.panel {
                    let height = manifest.panelHeight.map { CGFloat($0) } ?? pageHeight
                    WidgetPage(widget: widget, page: page, data: state?.data, stamp: state?.updatedAt, height: $pageHeight)
                        // Another version of the folder is another page.
                        .id(widget.fingerprint)
                        .frame(width: width, height: height)
                } else {
                    details(manifest, state)
                }
                if approved, let error = state?.error {
                    Text(error).dockFont(.caption).foregroundStyle(.orange)
                }
            } else {
                Text(widget?.error ?? String(localized: "This widget's folder is no longer there."))
                    .dockFont(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open widgets folder") { open(widget?.folder) }
            }
        }
        .frame(width: width, alignment: .leading)
    }

    private func header(_ widget: CustomWidget?, _ state: CustomWidgetState?, approved: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol(widget?.manifest?.icon, else: "puzzlepiece.extension"))
                .foregroundStyle(.secondary)
            Text(widget?.manifest?.name ?? id).dockFont(.headline).lineLimit(1)
            Spacer()
            if approved, let widget {
                if state?.running == true {
                    ProgressView().controlSize(.small)
                } else if let updated = state?.updatedAt {
                    Text(updated, format: .dateTime.hour().minute())
                        .dockFont(.caption)
                        .foregroundStyle(.secondary)
                }
                Button { center.refresh(id) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain)
                    .help("Refresh now")
                Menu {
                    if let draft = WidgetDraft.load(widget) {
                        Button("Edit widget…") { WidgetEditorRequest.shared.open(draft) }
                    }
                    Button("Show folder") { open(widget.folder) }
                    if !widget.runsNothing { Button("Revoke permission") { center.revoke(widget) } }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
    }

    /// Permission request: shows what will run before anything runs.
    private func consent(_ widget: CustomWidget, _ manifest: CustomWidgetManifest) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(CustomWidgetLibrary.changedSinceApproval(widget)
                  ? "The folder changed since you allowed it." : "You haven't allowed this widget yet.",
                  systemImage: "lock.shield")
                .foregroundStyle(.orange)
            if let command = manifest.command {
                Text("It will run this command on your Mac, every \(interval(manifest.interval)):")
                    .dockFont(.callout)
                // The whole command, uncut: whoever allows it must be able to read to the end.
                let text = Text(command)
                    .dockFont(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                Group {
                    if command.count > 500 {
                        ScrollView { text }.frame(height: 220)
                    } else {
                        text
                    }
                }
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.07)))
                if !manifest.env.isEmpty {
                    Text(String(localized: "With the variables: ") + manifest.env.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
                        .dockFont(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Runs no command.").dockFont(.callout)
            }
            if manifest.face == .web || manifest.panel != nil {
                Text(manifest.network.isEmpty
                     ? String(localized: "Its page doesn't access the internet.")
                     : String(localized: "Its page can access: ") + Array(Set(manifest.network.compactMap { URL(string: $0)?.host ?? $0 })).sorted().joined(separator: ", "))
                    .dockFont(.callout)
            }
            Text("Only allow it if you trust whoever made it. Any change to the folder asks for permission again.")
                .dockFont(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("Allow") { center.approve(widget) }
                    .buttonStyle(.borderedProminent)
                Button("Show folder") { open(widget.folder) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func details(_ manifest: CustomWidgetManifest, _ state: CustomWidgetState?) -> some View {
        let data = state?.card
        return VStack(alignment: .leading, spacing: 8) {
            if let data {
                HStack(spacing: 8) {
                    if data.status != nil { Circle().fill(statusColor(data.status)).frame(width: 9, height: 9) }
                    Text(data.text ?? String(localized: "No text")).dockFont(.title3.weight(.semibold)).textSelection(.enabled)
                }
                if let subtitle = data.subtitle { Text(subtitle).foregroundStyle(.secondary).textSelection(.enabled) }
                if let progress = data.progress { ProgressBar(value: progress, color: statusColor(data.status)) }
                ForEach(Array(data.fields.enumerated()), id: \.offset) { _, field in
                    HStack(alignment: .firstTextBaseline) {
                        Text(field.label).foregroundStyle(.secondary)
                        Spacer()
                        Text(field.value).multilineTextAlignment(.trailing).textSelection(.enabled)
                    }
                    .dockFont(.callout)
                }
                if let url = data.url {
                    Button("Open \(url.host ?? String(localized: "the link"))") {
                        NSWorkspace.shared.open(url)
                        WidgetPanelController.shared.close()
                    }
                }
            } else if manifest.command == nil {
                Text("Nothing received yet. Send it from Terminal:").foregroundStyle(.secondary)
                Text(verbatim: "meudock widget set \(manifest.id) --text \"…\"")
                    .dockFont(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
            } else {
                Text("Waiting for the first result…").foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func interval(_ seconds: TimeInterval) -> String {
        if seconds >= 3600 { return "\(Int(seconds / 3600)) h" }
        if seconds >= 60 { return "\(Int(seconds / 60)) min" }
        return "\(Int(seconds)) s"
    }

    private func open(_ folder: URL?) {
        let target = folder ?? CustomWidgetLibrary.directory
        try? FileManager.default.createDirectory(at: CustomWidgetLibrary.directory, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([target])
        WidgetPanelController.shared.close()
    }
}

/// The panel page, alive while the panel is open.
private struct WidgetPage: NSViewRepresentable {
    let widget: CustomWidget
    let page: String
    let data: [String: Any]?
    let stamp: Date?
    @Binding var height: CGFloat

    @MainActor
    final class Coordinator {
        let delegate = WidgetPageDelegate()
        var loaded = false
        var data: [String: Any]?
        var stamp: Date?
        var onHeight: (CGFloat) -> Void = { _ in }

        func deliver(_ view: WKWebView) {
            guard loaded else { return }
            WidgetWeb.deliver(data, to: view) { [weak self] value in
                if let value, value > 0 { self?.onHeight(min(max(value, 80), 640)) }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WidgetWebView {
        let coordinator = context.coordinator
        let view = WidgetWeb.makeWebView(widget, place: "panel", look: WidgetWeb.currentLook(), data: data,
                                         size: CGSize(width: widget.manifest?.panelWidth ?? 340, height: 200))
        coordinator.data = data
        coordinator.stamp = stamp
        coordinator.onHeight = { height = $0 }
        coordinator.delegate.onLoad = { [weak coordinator, weak view] in
            guard let coordinator, let view else { return }
            coordinator.loaded = true
            coordinator.deliver(view)
        }
        coordinator.delegate.onOpenedLink = { WidgetPanelController.shared.close() }
        view.navigationDelegate = coordinator.delegate
        view.uiDelegate = coordinator.delegate
        view.load(URLRequest(url: WidgetWeb.url(widget, page)))
        return view
    }

    func updateNSView(_ view: WidgetWebView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.stamp != stamp else { return }
        coordinator.stamp = stamp
        coordinator.data = data
        coordinator.deliver(view)
    }

    static func dismantleNSView(_ view: WidgetWebView, coordinator: Coordinator) {
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
    }
}
