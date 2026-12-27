import AppKit
import SwiftUI

/// The request to open the editor, from the gallery or the dock.
final class WidgetEditorRequest: ObservableObject {
    static let shared = WidgetEditorRequest()
    @Published var draft: WidgetDraft?

    /// Opens Settings on the gallery, with the editor on top.
    @MainActor
    func open(_ draft: WidgetDraft) {
        WidgetPanelController.shared.close()
        GalleryState.shared.showsCustom = true
        AppDelegate.shared?.showSettings(.widgets)
        self.draft = draft
    }
}

struct WidgetEditorView: View {
    @State var draft: WidgetDraft
    let close: () -> Void
    @State private var failure: String?
    @State private var github: String?
    @State private var checking: CustomCommand?

    private var isNew: Bool { draft.existing == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(WidgetTemplate.allCases) { templateButton($0) }
            }
            labeled("Name") {
                TextField("", text: $draft.name, prompt: Text(draft.defaultName)).labelsHidden()
            }
            fields
            HStack(alignment: .top, spacing: 16) {
                if draft.template != .data {
                    labeled("Every") {
                        Picker("Every", selection: $draft.interval) {
                            ForEach(intervals, id: \.self) { Text(verbatim: label($0)).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                }
                labeled("Size") {
                    Picker("Size", selection: $draft.size) {
                        Text("Small").tag(1)
                        Text("Medium").tag(2)
                        Text("Large").tag(3)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
            if let failure {
                Text(failure).font(.caption).foregroundStyle(.orange)
            }
            footer
        }
        .textFieldStyle(.roundedBorder)
        .padding(20)
        .frame(width: 520)
        .onDisappear { checking?.cancel() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: draft.template.symbol)
                .font(.title2)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.08)))
            VStack(alignment: .leading, spacing: 2) {
                Text(isNew ? "New widget" : "Edit widget").font(.headline)
                Text(draft.template.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private func templateButton(_ template: WidgetTemplate) -> some View {
        let selected = draft.template == template
        return Button {
            guard !selected else { return }
            draft.template = template
            draft.size = template.defaultSize
            failure = nil
        } label: {
            HStack(spacing: 6) {
                Image(systemName: template.symbol).frame(width: 18)
                Text(template.title).font(.callout).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(selected ? .white : .primary)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected ? Color.accentColor : Color.primary.opacity(0.07)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func labeled<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    @ViewBuilder private var fields: some View {
        switch draft.template {
        case .actionsLatest, .actionsAll:
            labeled("Repository") {
                TextField("", text: $draft.repository, prompt: Text("owner/name")).labelsHidden().font(.system(.body, design: .monospaced))
            }
            HStack {
                if let github { Text(github).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Check gh") { checkGitHub() }.disabled(checking != nil)
            }
        case .site:
            labeled("Address") {
                TextField("", text: $draft.address).labelsHidden().font(.system(.body, design: .monospaced))
            }
        case .command:
            labeled("Command") {
                CommandField(text: $draft.command)
                    .frame(height: 90)
                    .border(Color.primary.opacity(0.15))
                Text("Runs in your login shell, inside the widget’s folder. Print text or a JSON object with text, subtitle, status, icon, progress, url and fields.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .data:
            Text(verbatim: "meudock widget set \(draft.existing ?? "<id>") --text \"…\" --status success")
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
        }
    }

    private var footer: some View {
        HStack {
            if !isNew {
                Button("Move to Trash", role: .destructive) { delete() }
            }
            Spacer()
            if let problem = draft.problem {
                Text(problem).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Button("Cancel", action: close).keyboardShortcut(.cancelAction)
            Button(isNew ? "Add to dock" : "Save") { save() }
                .buttonStyle(.borderedProminent)
                .disabled(draft.problem != nil)
        }
    }

    private var intervals: [Double] {
        WidgetDraft.intervals.contains(draft.interval) ? WidgetDraft.intervals : (WidgetDraft.intervals + [draft.interval]).sorted()
    }

    private func label(_ seconds: Double) -> String {
        if seconds >= 3600 { return "\(Int(seconds / 3600)) h" }
        if seconds >= 60 { return "\(Int(seconds / 60)) min" }
        return "\(Int(seconds)) s"
    }

    private func checkGitHub() {
        let command = CustomCommand()
        checking = command
        github = String(localized: "Checking…")
        command.run("gh auth status", in: FileManager.default.homeDirectoryForCurrentUser, env: [:], timeout: 15) { result in
            checking = nil
            github = result.exitCode == 0 ? String(localized: "gh found and signed in.")
                : String(localized: "gh isn’t installed or isn’t signed in (run gh auth login).")
        }
    }

    private func save() {
        do {
            // Rereads first (the folder may have changed since the last look) and after saving, through the hub,
            // so the dock and gallery redraw.
            MainActor.assumeIsolated { CustomWidgetCenter.shared.rescan() }
            let wasApproved = draft.existing.flatMap(CustomWidgetLibrary.widget).map(CustomWidgetLibrary.isApproved) ?? true
            let id = try draft.save()
            MainActor.assumeIsolated { CustomWidgetCenter.shared.rescan() }
            // What the user has just written here is allowed; what was already without permission
            // still goes through the panel's prompt.
            if wasApproved, let widget = CustomWidgetLibrary.widget(id) {
                MainActor.assumeIsolated { CustomWidgetCenter.shared.approve(widget) }
            }
            if draft.existing == nil { DockWidgetStore.shared.add(.custom(id)) }
            close()
        } catch {
            failure = error.localizedDescription
        }
    }

    private func delete() {
        guard let id = draft.existing, let widget = CustomWidgetLibrary.widget(id) else { close(); return }
        do {
            try FileManager.default.trashItem(at: widget.folder, resultingItemURL: nil)
        } catch {
            failure = error.localizedDescription
            return
        }
        DockWidgetStore.shared.remove(DockWidgetKind.custom(id))
        CustomWidgetLibrary.setApproved(widget, false)
        WidgetDataStore.remove(id)
        MainActor.assumeIsolated { CustomWidgetCenter.shared.rescan() }
        close()
    }
}

/// Command field: `TextEditor` swaps quotes and dashes for typographic ones, which breaks the shell.
private struct CommandField: NSViewRepresentable {
    @Binding var text: String

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(_ text: Binding<String>) { self.text = text }
        func textDidChange(_ notification: Notification) {
            if let view = notification.object as? NSTextView { text.wrappedValue = view.string }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.delegate = context.coordinator
        view.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.smartInsertDeleteEnabled = false
        view.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.text = $text
        if let view = scroll.documentView as? NSTextView, view.string != text { view.string = text }
    }
}

/// The `meudock` command line, on the "Your widgets" tab.
struct MeuDockCommandSection: View {
    @State private var state = MeuDockCommand.state
    /// Command for Terminal, when the folder requires an administrator.
    @State private var manual: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "meudock").font(.headline.monospaced())
                    Text("Lets your scripts send data to your widgets from Terminal.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    status
                }
                Spacer(minLength: 0)
                buttons
            }
            Text(verbatim: "meudock widget set build --text \"Deploy\" --status running")
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
            if let manual {
                Text("That folder needs an administrator. Run in Terminal:").font(.caption)
                Text(verbatim: manual).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(manual, forType: .string)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
        .onAppear { state = MeuDockCommand.state }
    }

    @ViewBuilder private var status: some View {
        switch state {
        case .absent: EmptyView()
        case .installed(let url): Text("Installed in \(url.path).").font(.caption).foregroundStyle(.green)
        case .outdated(let url): Text("Installed in \(url.path), pointing to another copy of the app.").font(.caption).foregroundStyle(.orange)
        case .foreign(let url): Text("Another file is already at \(url.path); it won’t be replaced.").font(.caption).foregroundStyle(.orange)
        }
    }

    @ViewBuilder private var buttons: some View {
        switch state {
        case .absent: Button("Install…") { install() }
        case .installed(let url): Button("Uninstall") { uninstall(url) }
        case .outdated(let url):
            Button("Reinstall") { install() }
            Button("Uninstall") { uninstall(url) }
        case .foreign: EmptyView()
        }
    }

    private func install() {
        manual = MeuDockCommand.install() == nil ? MeuDockCommand.manualCommand() : nil
        state = MeuDockCommand.state
    }

    private func uninstall(_ url: URL) {
        manual = MeuDockCommand.uninstall(url) ? nil : "sudo rm \(HookCommand.quoted(url.path))"
        state = MeuDockCommand.state
    }
}
