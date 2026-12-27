import AppKit
import Combine

/// What is known about a custom widget that is in the dock.
struct CustomWidgetState {
    /// Output of the last command (JSON object).
    var data: [String: Any]?
    var updatedAt: Date?
    var running = false
    /// Snapshot of a web widget's face.
    var image: NSImage?
    var error: String?

    var card: CustomWidgetCardData? { data.map(CustomWidgetCardData.init) }
}

/// Runs the commands, draws the faces and tracks the folder, only for the widgets in the dock.
@MainActor
final class CustomWidgetCenter: ObservableObject {
    static let shared = CustomWidgetCenter()

    /// Changes when the folder or a permission changes.
    @Published private(set) var revision = 0
    @Published private(set) var states: [String: CustomWidgetState] = [:]

    private var active: Set<String> = []
    private var timer: Timer?
    private var ticks = 0
    private var nextRun: [String: Date] = [:]
    private var commands: [String: CustomCommand] = [:]
    private var renderers: [String: WidgetFaceRenderer] = [:]
    /// Fingerprint the current state was built with; if the folder changes, the state is discarded.
    private var fingerprints: [String: String] = [:]
    private var rendering: Set<String> = []
    private var dirty: Set<String> = []
    /// Date of the file sent by `meudock` that was already read.
    private var pushed: [String: Date] = [:]
    private var watching: AnyCancellable?

    func start() {
        guard watching == nil else { return }
        watching = DockWidgetStore.shared.$shown.sink { [weak self] widgets in
            let ids = Set(widgets.compactMap(\.customID))
            DispatchQueue.main.async { self?.setActive(ids) }
        }
    }

    private func setActive(_ ids: Set<String>) {
        for id in active.subtracting(ids) { drop(id) }
        active = ids
        if ids.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            timer.tolerance = 0.2
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        rescan()
        tick()
    }

    private func drop(_ id: String) {
        commands.removeValue(forKey: id)?.cancel()
        renderers.removeValue(forKey: id)?.close()
        states[id] = nil
        nextRun[id] = nil
        fingerprints[id] = nil
        rendering.remove(id)
        dirty.remove(id)
        pushed[id] = nil
    }

    /// Reads what `meudock` sent (or deleted) since the last look.
    private func readPushed(_ id: String) {
        let date = WidgetDataStore.date(id)
        guard date != pushed[id] else { return }
        pushed[id] = date
        var state = states[id] ?? CustomWidgetState()
        state.data = date == nil ? nil : WidgetDataStore.read(id)
        state.updatedAt = date
        states[id] = state
        render(id)
    }

    /// Re-reads the folder (also called by the gallery).
    func rescan() {
        if CustomWidgetLibrary.reload() {
            revision += 1
        }
        for id in active {
            let fingerprint = CustomWidgetLibrary.widget(id)?.fingerprint ?? ""
            guard fingerprints[id] != fingerprint else { continue }
            drop(id)
            fingerprints[id] = fingerprint
        }
    }

    private func tick() {
        ticks += 1
        if ticks % 3 == 0 { rescan() }
        let look = WidgetWeb.currentLook()
        for id in active {
            guard let widget = CustomWidgetLibrary.widget(id), widget.manifest != nil,
                  CustomWidgetLibrary.isApproved(widget) else { continue }
            readPushed(id)
            // With a command running, the request waits: it may have started before the change.
            if commands[id] == nil, WidgetDataStore.takeRefresh(id) {
                refresh(id)
            } else if Date() >= (nextRun[id] ?? .distantPast) {
                refresh(id)
            } else if let renderer = renderers[id], renderer.look != look, commands[id] == nil {
                render(id)
            }
        }
    }

    func approve(_ widget: CustomWidget) {
        CustomWidgetLibrary.setApproved(widget, true)
        revision += 1
        nextRun[widget.id] = nil
        tick()
    }

    func revoke(_ widget: CustomWidget) {
        CustomWidgetLibrary.setApproved(widget, false)
        drop(widget.id)
        fingerprints[widget.id] = widget.fingerprint
        revision += 1
    }

    /// Runs the command now (if there is one) and redraws.
    func refresh(_ id: String) {
        rescan()
        guard active.contains(id), commands[id] == nil, let widget = CustomWidgetLibrary.widget(id),
              let manifest = widget.manifest, CustomWidgetLibrary.isApproved(widget) else { return }
        nextRun[id] = Date().addingTimeInterval(manifest.interval)
        guard let line = manifest.command else {
            if !widget.runsNothing { states[id, default: CustomWidgetState()].updatedAt = Date() }
            render(id)
            return
        }
        let command = CustomCommand()
        commands[id] = command
        states[id, default: CustomWidgetState()].running = true
        var env = manifest.env
        env["MEUDOCK_WIDGET_ID"] = id
        command.run(line, in: widget.folder, env: env, timeout: manifest.timeout) { [weak self, weak command] result in
            MainActor.assumeIsolated {
                guard let self, let command, self.commands[id] === command else { return }
                self.commands[id] = nil
                var state = self.states[id] ?? CustomWidgetState()
                state.running = false
                state.updatedAt = Date()
                if result.launchFailed {
                    state.data = ["error": String(localized: "Couldn't run the command.")]
                } else if result.timedOut {
                    state.data = ["error": String(localized: "The command ran past \(Int(manifest.timeout)) s and was stopped.")]
                } else {
                    state.data = CustomWidgetCardData.parse(output: result.output, exitCode: result.exitCode,
                                                            errorOutput: result.errorOutput)
                }
                self.states[id] = state
                self.render(id)
            }
        }
    }

    private func render(_ id: String) {
        guard let widget = CustomWidgetLibrary.widget(id), widget.manifest?.face == .web,
              CustomWidgetLibrary.isApproved(widget) else { return }
        // One snapshot at a time: requests made midway become a single one, at the end.
        if rendering.contains(id) { dirty.insert(id); return }
        let look = WidgetWeb.currentLook()
        if let old = renderers[id], old.look != look || old.fingerprint != widget.fingerprint {
            old.close()
            renderers[id] = nil
        }
        let renderer = renderers[id] ?? WidgetFaceRenderer(widget: widget, look: look)
        renderers[id] = renderer
        rendering.insert(id)
        renderer.render(states[id]?.data) { [weak self, weak renderer] image, error in
            guard let self, let renderer, self.renderers[id] === renderer else { return }
            self.rendering.remove(id)
            var state = self.states[id] ?? CustomWidgetState()
            if let image { state.image = image }
            state.error = error
            self.states[id] = state
            if error != nil {
                renderer.close()
                self.renderers[id] = nil
                self.dirty.remove(id)
            } else if self.dirty.remove(id) != nil {
                self.render(id)
            }
        }
    }
}
