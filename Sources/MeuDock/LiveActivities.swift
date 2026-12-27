import AppKit
import Combine
import SwiftUI

// Live Activities (F6.3.1): a capsule at the dock's edge with what the agents are doing right now
// (working, asking for approval, finished), alive for as long as it lasts and clickable. Volume and
// brightness: LevelActivity.swift. Reads the `AgentStore` (Claude Code and other agents through the
// hooks, Codex also through the sessions in ~/.codex) and stores nothing.

enum LiveActivityPosition: String, CaseIterable, Identifiable {
    case center, start, end
    var id: String { rawValue }
    var title: String {
        switch self {
        case .center: return String(localized: "Middle of the dock")
        case .start: return String(localized: "Start of the dock")
        case .end: return String(localized: "End of the dock")
        }
    }
}

/// What the capsule shows.
struct LiveActivityItem: Equatable {
    enum Kind: Equatable { case working, request, done }
    let kind: Kind
    let sessionID: String
    let agent: String
    let project: String
    let title: String
    let line: String?
    let since: Date?
    let others: Int
    /// The request can still be answered from the dock.
    var canAnswer = false
    /// Identifies the request, so the "×" hides only that one.
    var key = ""
    let tint: Color
}

@MainActor
final class LiveActivityCenter: ObservableObject {
    static let shared = LiveActivityCenter()

    @Published var enabled: Bool {
        didSet { save(enabled, "liveActivities"); refresh(); LevelActivityCenter.shared.update() }
    }
    @Published var showWorking: Bool { didSet { save(showWorking, "liveWorking"); refresh() } }
    @Published var showRequests: Bool { didSet { save(showRequests, "liveRequests"); refresh() } }
    @Published var showDone: Bool { didSet { save(showDone, "liveDone"); refresh() } }
    @Published var position: LiveActivityPosition {
        didSet { UserDefaults.standard.set(position.rawValue, forKey: "livePosition"); refresh(force: true) }
    }
    @Published var doneSeconds: Int {
        didSet { UserDefaults.standard.set(doneSeconds, forKey: "liveDoneSeconds"); refresh() }
    }
    static let doneOptions = [3, 5, 8, 15]

    @Published private(set) var item: LiveActivityItem?

    private var lastStates: [String: AgentState] = [:]
    /// Sessions that finished recently, and until when they show "finished".
    private var finishedUntil: [String: (until: Date, session: AgentSession)] = [:]
    private var cancellables: Set<AnyCancellable> = []
    /// Hidden by the "×", per session. They are removed when it leaves the state, so the next one appears again.
    private var dismissedRequests: [String: String] = [:]
    /// With the turn's start: a new turn with no gap (interrupted and resent) appears again.
    private var dismissedTurns: [String: Date] = [:]
    private var timer: Timer?
    private let host = LiveActivityPanel<LiveActivityView>(
        // Below the dock: the app name and window previews go over the capsule.
        level: NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1), clickable: true, fade: 0.25)
    private var hostItem: LiveActivityItem?
    private var hostSize: CGSize = .zero
    /// The font changes with the theme: the capsule on view needs to be measured again.
    private var hostTheme: DockTheme?

    private init() {
        let defaults = UserDefaults.standard
        enabled = defaults.object(forKey: "liveActivities") as? Bool ?? true
        showWorking = defaults.object(forKey: "liveWorking") as? Bool ?? true
        showRequests = defaults.object(forKey: "liveRequests") as? Bool ?? true
        showDone = defaults.object(forKey: "liveDone") as? Bool ?? true
        position = LiveActivityPosition(rawValue: defaults.string(forKey: "livePosition") ?? "") ?? .center
        let done = defaults.integer(forKey: "liveDoneSeconds")
        doneSeconds = Self.doneOptions.contains(done) ? done : 5
    }

    private func save(_ value: Bool, _ key: String) { UserDefaults.standard.set(value, forKey: key) }

    func start() {
        let store = AgentStore.shared
        lastStates = Dictionary(uniqueKeysWithValues: store.sessions.map { ($0.id, $0.state) })
        store.$sessions.combineLatest(store.$prompts)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] sessions, _ in
                MainActor.assumeIsolated {
                    self?.track(sessions)
                    self?.refresh()
                }
            }
            .store(in: &cancellables)
        // One tick per second: clears "finished", gives way to notices and panels, follows the dock.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Keeps the sessions that went from working to finished.
    private func track(_ sessions: [AgentSession]) {
        let now = Date()
        for session in sessions {
            let before = lastStates[session.id]
            if session.state == .done, let before, before == .working || before.needsYou {
                finishedUntil[session.id] = (now.addingTimeInterval(TimeInterval(doneSeconds)), session)
            } else if session.state != .done {
                finishedUntil[session.id] = nil
            }
        }
        lastStates = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0.state) })
        let waiting = Set(sessions.filter { $0.state.needsYou }.map(\.id))
        dismissedRequests = dismissedRequests.filter { waiting.contains($0.key) }
        // A request in the middle of the turn doesn't end the turn.
        let busy = waiting.union(sessions.filter { $0.state == .working }.map(\.id))
        dismissedTurns = dismissedTurns.filter { busy.contains($0.key) }
        let ids = Set(sessions.map(\.id))
        for id in finishedUntil.keys where !ids.contains(id) { finishedUntil[id] = nil }
    }

    private func refresh(force: Bool = false) {
        let now = Date()
        finishedUntil = finishedUntil.filter { $0.value.until > now }
        let next = enabled ? choose(now: now) : nil
        if next != item { item = next }
        // Gives way to a notice over the dock, to an open widget panel and to volume or brightness.
        let covered = DockToast.shared.currentID != nil || WidgetPanelController.shared.isVisible
            || LevelActivityCenter.shared.isShowing
        guard let item, !covered else { host.hide(); return }
        let view = LiveActivityView(item: item)
        if item != hostItem || hostTheme != DockTheme.current {
            let measured = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 600, height: 200))
            hostSize = CGSize(width: ceil(measured.width), height: ceil(measured.height))
            host.show(view, size: hostSize, position: position, force: force, over: .agents)
            hostItem = item
            hostTheme = DockTheme.current
        } else {
            host.show(nil, size: hostSize, position: position, force: force, over: .agents)
        }
    }

    func levelVisibilityChanged() { refresh() }

    /// The point is over the capsule on view: the dock doesn't count the mouse there, and the click reaches it.
    func covers(_ point: NSPoint) -> Bool { host.covers(point) }

    private func choose(now: Date) -> LiveActivityItem? {
        let store = AgentStore.shared
        let requests = store.sessions.filter { $0.state.needsYou }
        let working = store.sessions.filter { $0.state == .working }
        let active = requests.count + working.count
        func requestKey(_ s: AgentSession) -> String {
            if let prompt = store.prompts.last(where: { $0.sessionID == s.id }) { return "request-\(prompt.id)" }
            return "no-prompt\u{1}\(s.tool ?? "")\u{1}\(s.detail ?? "")"
        }
        let shown = requests.filter { dismissedRequests[$0.id] != requestKey($0) }
        if showRequests, let session = shown.max(by: { $0.updated < $1.updated }) {
            let prompt = store.prompts.last { $0.sessionID == session.id }
            // Private mode: only the tool name remains.
            let line = store.privateMode ? prompt?.tool ?? session.tool ?? "" : prompt.map { p in
                p.kind == .approval ? [p.tool, p.summary].filter { !$0.isEmpty }.joined(separator: " · ")
                    : (p.questions.first?.text ?? p.summary)
            } ?? (session.state == .asking ? session.detail ?? "" : [session.tool, session.detail].compactMap { $0 }.joined(separator: " · "))
            return LiveActivityItem(kind: .request, sessionID: session.id, agent: session.agent, project: session.project,
                                    title: session.state == .waiting ? String(localized: "needs approval") : String(localized: "has a question"),
                                    line: line.isEmpty ? nil : line, since: nil, others: active - 1,
                                    canAnswer: prompt.map(store.canAnswer) ?? false, key: requestKey(session), tint: session.state.color)
        }
        if showDone, let (_, entry) = finishedUntil.max(by: { $0.value.until < $1.value.until }) {
            let session = entry.session
            return LiveActivityItem(kind: .done, sessionID: session.id, agent: session.agent, project: session.project,
                                    title: String(localized: "finished"), line: store.privateMode ? nil : session.detail, since: nil, others: active,
                                    tint: AgentState.done.color)
        }
        if showWorking, let session = working.filter({ dismissedTurns[$0.id] != ($0.turnStarted ?? .distantPast) }).max(by: { ($0.turnStarted ?? $0.updated) < ($1.turnStarted ?? $1.updated) }) {
            let line = [session.tool, store.privateMode ? nil : session.detail].compactMap { $0 }.joined(separator: " · ")
            return LiveActivityItem(kind: .working, sessionID: session.id, agent: session.agent, project: session.project,
                                    title: String(localized: "working"), line: line.isEmpty ? (store.privateMode ? nil : session.prompt) : line,
                                    since: session.turnStarted, others: active - 1, tint: AgentState.working.color)
        }
        return nil
    }

    func activate(_ item: LiveActivityItem) {
        switch item.kind {
        case .request:
            AppDelegate.shared?.openWidgetFromShortcut(.agents)
        case .working, .done:
            finishedUntil[item.sessionID] = nil
            if let session = AgentStore.shared.session(item.sessionID), AgentStore.shared.canFocus(session) {
                AgentStore.shared.focusTerminal(sessionID: item.sessionID)
            } else {
                AppDelegate.shared?.openWidgetFromShortcut(.agents)
            }
            refresh()
        }
    }

    func dismiss(_ item: LiveActivityItem) {
        switch item.kind {
        case .request: dismissedRequests[item.sessionID] = item.key
        case .working: dismissedTurns[item.sessionID] = item.since ?? .distantPast
        case .done: finishedUntil[item.sessionID] = nil
        }
        refresh()
    }
}

// MARK: Panel

/// Start of a card along the dock's axis: stays where asked, without going past the bar's ends. Wider than
/// the bar, it sits in the middle of it.
func keptWithinDock(_ start: CGFloat, length: CGFloat, barMin: CGFloat, barMax: CGFloat) -> CGFloat {
    guard length < barMax - barMin else { return (barMin + barMax - length) / 2 }
    return min(max(start, barMin), barMax - length)
}

/// A capsule's panel, attached to the dock's edge.
@MainActor
final class LiveActivityPanel<Content: View> {
    private let level: NSWindow.Level
    private let clickable: Bool
    private let fade: TimeInterval
    private var panel: NSPanel?
    private var hosting: NSHostingView<Content>?
    private var lastFrame: NSRect = .zero
    private var hiding = false

    init(level: NSWindow.Level, clickable: Bool, fade: TimeInterval) {
        self.level = level
        self.clickable = clickable
        self.fade = fade
    }

    var isShown: Bool { panel?.isVisible == true && !hiding }

    func covers(_ point: NSPoint) -> Bool { isShown && lastFrame.contains(point) }

    /// A nil `view` keeps the content already in the panel. With `over`, it sits over that widget, if it is in
    /// the dock.
    func show(_ view: Content?, size: CGSize, position: LiveActivityPosition, force: Bool = false, followPointer: Bool = false,
              over widget: DockWidgetKind? = nil) {
        let frame = NSRect(origin: origin(for: size, position: position, followPointer: followPointer, over: widget), size: size)
        if let panel, let hosting {
            if let view { hosting.rootView = view }
            if force || frame != lastFrame {
                // Without `animate`: it blocks the main thread until the animation ends (about 0.15 s per change).
                panel.setFrame(frame, display: true)
                lastFrame = frame
            }
            if !isShown { fadeIn(panel) }
            return
        }
        guard let view else { return }
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = []
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = level
        panel.ignoresMouseEvents = !clickable
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = hosting
        panel.setFrame(frame, display: true)
        self.panel = panel
        self.hosting = hosting
        lastFrame = frame
        fadeIn(panel)
    }

    func hide() {
        guard let panel, isShown else { return }
        hiding = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            panel.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                // If it showed up again in the middle of leaving, it stays.
                if self.hiding { self.hiding = false; panel.orderOut(nil) }
            }
        })
    }

    private func fadeIn(_ panel: NSPanel) {
        hiding = false
        if !panel.isVisible { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = fade
            panel.animator().alphaValue = 1
        }
        DispatchQueue.main.async { panel.invalidateShadow() }
    }

    /// Against the dock's inner edge (on the screen side), at the chosen point.
    private func origin(for size: CGSize, position: LiveActivityPosition, followPointer: Bool,
                        over widget: DockWidgetKind?) -> CGPoint {
        let settings = DockSettings.shared
        let target = AppDelegate.shared?.activityAnchor(followPointer: followPointer)
        let screen = target?.screen ?? NSScreen.screens[0]
        let edge = settings.edge(for: screen)
        // The clickable capsule stays next to the dock (magnified icons pass in front of it). Volume and
        // brightness sit above the magnification strip, so they don't disappear behind it.
        let dock = target?.bar
        let gap: CGFloat = 8 + (dock == nil || clickable ? 0 : settings.maxIconSize - settings.iconSize)
        let item = widget.flatMap { AppDelegate.shared?.restingFrame(of: $0, on: screen) }
        let visible = screen.visibleFrame
        // Dock hidden: the capsule stays alone at the screen edge.
        let bar = dock ?? {
            switch edge {
            case .bottom: return NSRect(x: visible.midX - 200, y: screen.frame.minY, width: 400, height: 0)
            case .left: return NSRect(x: screen.frame.minX, y: visible.midY - 200, width: 0, height: 400)
            case .right: return NSRect(x: screen.frame.maxX, y: visible.midY - 200, width: 0, height: 400)
            }
        }()
        var origin: CGPoint
        switch edge {
        case .bottom:
            let x: CGFloat
            switch position {
            case .center: x = bar.midX - size.width / 2
            case .start: x = bar.minX
            case .end: x = bar.maxX - size.width
            }
            origin = CGPoint(x: item.map { $0.midX - size.width / 2 } ?? x, y: bar.maxY + gap)
        case .left, .right:
            let y: CGFloat
            switch position {
            case .center: y = bar.midY - size.height / 2
            case .start: y = bar.maxY - size.height
            case .end: y = bar.minY
            }
            origin = CGPoint(x: edge == .left ? bar.maxX + gap : bar.minX - gap - size.width,
                             y: item.map { $0.midY - size.height / 2 } ?? y)
        }
        // Centered on a widget near the end, the capsule would stick out past the dock.
        if let dock {
            if edge == .bottom {
                origin.x = keptWithinDock(origin.x, length: size.width, barMin: dock.minX, barMax: dock.maxX)
            } else {
                origin.y = keptWithinDock(origin.y, length: size.height, barMin: dock.minY, barMax: dock.maxY)
            }
        }
        if !clickable {
            // Volume and brightness appear even with a panel or notice open: on the outside of it.
            for taken in [WidgetPanelController.shared.frame, DockToast.shared.frame].compactMap({ $0 })
            where taken.intersects(NSRect(origin: origin, size: size)) {
                switch edge {
                case .bottom: origin.y = taken.maxY + 8
                case .left: origin.x = taken.maxX + 8
                case .right: origin.x = taken.minX - 8 - size.width
                }
            }
        }
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        origin.y = min(max(origin.y, screen.frame.minY + 4), visible.maxY - size.height - 8)
        return origin
    }
}

// MARK: Visuals

struct LiveActivityView: View {
    let item: LiveActivityItem
    @State private var hover = false

    /// The outline and the margin depend on the theme.
    @ObservedObject private var settings = DockSettings.shared

    var body: some View {
        HStack(spacing: 10) {
            // A new icon per state: the "working" rotation doesn't carry over to the others.
            LiveActivityGlyph(item: item).id(item.kind)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(item.project).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    Text(item.title).font(.system(size: 12, weight: .medium)).foregroundStyle(item.tint)
                    if item.agent != "claude" {
                        Text(AgentStore.agentName(item.agent))
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.primary.opacity(0.08)))
                    }
                }
                if let line = item.line, !line.isEmpty {
                    Text(line)
                        .font(.system(size: 11, design: item.kind == .working ? .monospaced : .default))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 300, alignment: .leading)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            if let since = item.since {
                Text(since, style: .timer)
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 34, alignment: .trailing)
                    .fixedSize()
            }
            if item.others > 0 {
                Text("+\(item.others)")
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                    .help("\(item.others) more \(item.others == 1 ? String(localized: "active session") : String(localized: "active sessions"))")
            }
            if item.kind == .request {
                Text(item.canAnswer ? "Answer" : "View")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(item.tint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(item.tint.opacity(0.15)))
            }
            Button { LiveActivityCenter.shared.dismiss(item) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "Hide (activity)", defaultValue: "Hide"))
            .accessibilityLabel(String(localized: "Hide (activity)", defaultValue: "Hide"))
        }
        .padding(.leading, DockTheme.current.isPixel ? 12 : 6)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .dockThemed()
        .background(
            ZStack(alignment: .bottom) {
                DockGlass(cornerRadius: 22)
                if item.kind == .working { LoopingArt(art: .bar, tint: item.tint).frame(height: 2).padding(.horizontal, 18) }
            }
        )
        .dockOutline(item.tint.opacity(item.kind == .working ? 0.25 : 0.55), cornerRadius: 22)
        .scaleEffect(hover ? 1.02 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hover)
        .onHover { hover = $0 }
        .contentShape(Capsule())
        .onTapGesture { LiveActivityCenter.shared.activate(item) }
        .contextMenu {
            Button("Open the agents panel") { AppDelegate.shared?.openWidgetFromShortcut(.agents) }
            Button(String(localized: "Hide (activity)", defaultValue: "Hide")) { LiveActivityCenter.shared.dismiss(item) }
            Divider()
            Button("Live Activities settings…") { AppDelegate.shared?.showSettings(.activities) }
        }
        .help(helpText)
        .padding(2)
        .fixedSize()
    }

    private var helpText: String {
        switch item.kind {
        case .request: return String(localized: "Open requests in the agents panel")
        case .working, .done:
            return item.agent == "codex" ? String(localized: "Open Codex (or the agents panel)") : String(localized: "Go to this session's terminal")
        }
    }
}

/// Agent icon in a circle of the state's color; pulses while working or waiting.
private struct LiveActivityGlyph: View {
    let item: LiveActivityItem

    var body: some View {
        ZStack {
            if item.kind != .done { LoopingArt(art: .ring(lineWidth: 3, growth: 1.45), tint: item.tint) }
            Circle().fill(item.tint.gradient)
            if item.kind == .working {
                LoopingArt(art: .spin(symbol), tint: .white)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 28, height: 28)
    }

    private var symbol: String {
        switch item.kind {
        case .done: return "checkmark"
        case .request: return item.title == String(localized: "has a question") ? "questionmark" : "hand.raised.fill"
        case .working: return item.agent == "codex" ? "circle.hexagongrid.fill" : "sparkle"
        }
    }
}

/// Drawing animated nonstop by Core Animation. A SwiftUI `repeatForever` redraws the whole capsule
/// or dock at every frame (about 30% CPU while an agent works); here the app does nothing per frame.
struct LoopingArt: NSViewRepresentable {
    enum Art: Equatable {
        /// Ring that grows and fades around the icon.
        case ring(lineWidth: CGFloat, growth: CGFloat)
        /// Spinning symbol.
        case spin(String)
        /// Thin stripe that runs along the base of the capsule.
        case bar
        /// Solid dot that pulses.
        case dot
    }

    let art: Art
    let tint: Color

    func makeNSView(context: Context) -> LoopingArtView { LoopingArtView() }
    func updateNSView(_ view: LoopingArtView, context: Context) { view.set(art, tint: NSColor(tint)) }

    final class LoopingArtView: NSView {
        private var art: Art?
        private var tint: NSColor = .clear
        private var drawnSize: CGSize = .zero

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        /// The clicks belong to the capsule.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func set(_ art: Art, tint: NSColor) {
            guard art != self.art || tint != self.tint else { return }
            self.art = art
            self.tint = tint
            rebuild()
        }

        override func layout() {
            super.layout()
            if bounds.size != drawnSize { rebuild() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { rebuild() }
        }

        private func rebuild() {
            guard let art, let layer, bounds.width > 0, bounds.height > 0 else { return }
            drawnSize = bounds.size
            layer.sublayers?.forEach { $0.removeFromSuperlayer() }
            layer.masksToBounds = art == .bar
            let drawing: CALayer
            let loop: CAAnimation
            switch art {
            case .ring(let lineWidth, let growth):
                let ring = CAShapeLayer()
                ring.path = CGPath(ellipseIn: bounds, transform: nil)
                ring.fillColor = nil
                ring.strokeColor = tint.withAlphaComponent(0.5).cgColor
                ring.lineWidth = lineWidth
                ring.frame = bounds
                let grow = CABasicAnimation(keyPath: "transform.scale")
                grow.fromValue = 1
                grow.toValue = growth
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0.8
                fade.toValue = 0
                let group = CAAnimationGroup()
                group.animations = [grow, fade]
                group.duration = 1.4
                group.timingFunction = CAMediaTimingFunction(name: .easeOut)
                (drawing, loop) = (ring, group)
            case .spin(let symbol):
                let icon = CALayer()
                let scale = window?.backingScaleFactor ?? 2
                let look = NSImage.SymbolConfiguration(pointSize: 13, weight: .bold)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [tint]))
                icon.contents = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(look)?.layerContents(forContentsScale: scale)
                icon.contentsScale = scale
                icon.contentsGravity = .center
                icon.frame = bounds
                let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                spin.fromValue = 0
                spin.toValue = -2 * Double.pi
                spin.duration = 4
                (drawing, loop) = (icon, spin)
            case .bar:
                let bar = CAGradientLayer()
                bar.colors = [0, 0.9, 0].map { tint.withAlphaComponent($0).cgColor }
                bar.startPoint = CGPoint(x: 0, y: 0.5)
                bar.endPoint = CGPoint(x: 1, y: 0.5)
                bar.frame = CGRect(x: 0, y: 0, width: bounds.width * 0.4, height: bounds.height)
                let run = CABasicAnimation(keyPath: "position.x")
                run.fromValue = -bounds.width * 0.2
                run.toValue = bounds.width * 1.2
                run.duration = 1.6
                run.autoreverses = true
                run.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                (drawing, loop) = (bar, run)
            case .dot:
                let dot = CAShapeLayer()
                dot.path = CGPath(ellipseIn: bounds, transform: nil)
                dot.fillColor = tint.cgColor
                dot.frame = bounds
                let pulse = CABasicAnimation(keyPath: "transform.scale")
                pulse.fromValue = 0.8
                pulse.toValue = 1.15
                pulse.duration = 0.8
                pulse.autoreverses = true
                pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                (drawing, loop) = (dot, pulse)
            }
            loop.repeatCount = .infinity
            loop.isRemovedOnCompletion = false
            layer.addSublayer(drawing)
            drawing.add(loop, forKey: "loop")
        }
    }
}

// MARK: Settings

struct LiveActivitiesSettingsSection: View {
    @ObservedObject private var center = LiveActivityCenter.shared

    var body: some View {
        Section("Live Activities") {
            Toggle("Show Live Activities on the dock edge", isOn: $center.enabled)
            Group {
                Toggle("Agent working (with the tool and the turn's time)", isOn: $center.showWorking)
                Toggle("Approval request or question", isOn: $center.showRequests)
                Toggle("Turn that finished", isOn: $center.showDone)
                Picker("Show the end for", selection: $center.doneSeconds) {
                    ForEach(LiveActivityCenter.doneOptions, id: \.self) { Text("\($0) s").tag($0) }
                }
                .disabled(!center.showDone)
                LevelActivitySettingsRows()
                Picker("Place", selection: $center.position) {
                    ForEach(LiveActivityPosition.allCases) { Text($0.title).tag($0) }
                }
            }
            .disabled(!center.enabled)
            Text("The agents capsule follows the Agents widget's sessions, even without the widget on the dock. With the widget on the dock, it sits above it. Clicking goes to the session's terminal (or to the panel, for requests); the × hides it until the next one. It gives way to alerts, widget panels, and volume and brightness.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
