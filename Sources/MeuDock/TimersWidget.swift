import AppKit
import Combine
import SwiftUI

// Dock timers: countdown timer, stopwatch with laps and focus blocks
// (focus, break and long break every N rounds). The state is saved: a running timer
// keeps counting with MeuDock closed and alerts on reopening, if the time has already passed.

enum TimerMode: String, CaseIterable, Identifiable, Codable {
    case timer, stopwatch, focus

    var id: String { rawValue }

    var title: String {
        switch self {
        case .timer: return String(localized: "Timer")
        case .stopwatch: return String(localized: "Stopwatch")
        case .focus: return String(localized: "Focus")
        }
    }
}

struct TimersState: Codable, Equatable {
    var mode: TimerMode = .timer
    var duration: TimeInterval = 300
    var timerEnd: Date?
    var timerPaused: TimeInterval?
    var stopwatchStart: Date?
    var stopwatchAccumulated: TimeInterval = 0
    var laps: [TimeInterval] = []
    var focusRound = 1
    var focusBreak = false
    var focusEnd: Date?
    var focusPaused: TimeInterval?
    /// Total of the current countdown with the time added by "+1 min" (nil = the duration).
    var timerTotal: TimeInterval?
}

final class TimerSettings: ObservableObject {
    static let shared = TimerSettings()
    private let store = UserDefaults.standard

    @Published var focusMinutes: Int { didSet { store.set(focusMinutes, forKey: "focusMinutes") } }
    @Published var breakMinutes: Int { didSet { store.set(breakMinutes, forKey: "focusBreakMinutes") } }
    @Published var longBreakMinutes: Int { didSet { store.set(longBreakMinutes, forKey: "focusLongBreakMinutes") } }
    @Published var rounds: Int { didSet { store.set(rounds, forKey: "focusRounds") } }
    @Published var autoStart: Bool { didSet { store.set(autoStart, forKey: "focusAutoStart") } }
    @Published var sound: AlertSound { didSet { store.set(sound.rawValue, forKey: "timerSound"); sound.play() } }

    static let focusChoices = [15, 20, 25, 30, 40, 45, 50, 60, 90]
    static let breakChoices = [2, 3, 5, 10, 15]
    static let longBreakChoices = [10, 15, 20, 25, 30]
    static let roundChoices = [2, 3, 4, 5, 6]

    private init() {
        store.register(defaults: [
            "focusMinutes": 25, "focusBreakMinutes": 5, "focusLongBreakMinutes": 15, "focusRounds": 4,
            "focusAutoStart": true, "timerSound": AlertSound.glass.rawValue,
        ])
        focusMinutes = store.integer(forKey: "focusMinutes")
        breakMinutes = store.integer(forKey: "focusBreakMinutes")
        longBreakMinutes = store.integer(forKey: "focusLongBreakMinutes")
        rounds = max(1, store.integer(forKey: "focusRounds"))
        autoStart = store.bool(forKey: "focusAutoStart")
        sound = AlertSound(rawValue: store.string(forKey: "timerSound") ?? "") ?? .glass
    }
}

final class TimersStore: ObservableObject {
    static let shared = TimersStore()

    @Published private(set) var state: TimersState { didSet { if state != oldValue { save(); schedule() } } }
    /// Clock for the faces and the math (one tick per second while something runs).
    @Published private(set) var now = Date()

    private let settings = TimerSettings.shared
    private var ticker: Timer?
    private var endTimers: [Timer] = []
    private var started = false

    static let presets: [Int] = [1, 5, 10, 25, 60]

    private init() {
        if let data = UserDefaults.standard.data(forKey: "timersState"),
           let saved = try? JSONDecoder().decode(TimersState.self, from: data) {
            state = saved
        } else {
            state = TimersState()
        }
    }

    /// Resumes what was running (called when the app opens).
    func start() {
        guard !started else { return }
        started = true
        schedule()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(state) { UserDefaults.standard.set(data, forKey: "timersState") }
    }

    func setMode(_ mode: TimerMode) { state.mode = mode }

    // MARK: Timer

    var isTimerRunning: Bool { state.timerEnd != nil }
    var isTimerActive: Bool { state.timerEnd != nil || state.timerPaused != nil }

    /// Total of the current countdown, for the ring (the duration plus the time added later).
    var timerLength: TimeInterval { max(state.timerTotal ?? state.duration, 1) }

    func timerRemaining(at date: Date) -> TimeInterval {
        if let end = state.timerEnd { return max(0, end.timeIntervalSince(date)) }
        return state.timerPaused ?? state.duration
    }

    func toggleTimer() {
        if let end = state.timerEnd {
            state.timerPaused = max(0, end.timeIntervalSinceNow)
            state.timerEnd = nil
        } else {
            let remaining = state.timerPaused ?? state.duration
            guard remaining > 0 else { return }
            state.timerEnd = Date().addingTimeInterval(remaining)
            state.timerPaused = nil
        }
    }

    func resetTimer() {
        state.timerEnd = nil
        state.timerPaused = nil
        state.timerTotal = nil
    }

    /// Duration of the stopped timer (1 s to 24 h).
    func setDuration(_ seconds: TimeInterval) {
        guard !isTimerActive else { return }
        state.duration = min(max(seconds, 1), 24 * 3600)
    }

    /// Adds (or removes) time: to what is left, if active, or to the duration.
    func addTime(_ seconds: TimeInterval) {
        if let end = state.timerEnd {
            state.timerEnd = max(Date().addingTimeInterval(1), end.addingTimeInterval(seconds))
            state.timerTotal = max(1, timerLength + seconds)
        } else if let paused = state.timerPaused {
            state.timerPaused = max(1, paused + seconds)
            state.timerTotal = max(1, timerLength + seconds)
        } else {
            setDuration(state.duration + seconds)
        }
    }

    /// Starts a new timer now (e.g. "+1 min" on the alert).
    func startTimer(seconds: TimeInterval) {
        state.duration = seconds
        state.timerPaused = nil
        state.timerTotal = nil
        state.timerEnd = Date().addingTimeInterval(seconds)
    }

    private func timerFinished() {
        let duration = state.duration
        state.timerEnd = nil
        state.timerPaused = nil
        state.timerTotal = nil
        settings.sound.play()
        let title = String(localized: "\(Self.spoken(duration)) timer finished")
        DockToast.shared.show(id: "timer", kind: .timers, symbol: "timer", tint: .orange, title: title,
                              message: String(localized: "Finished at \(Self.clock(Date()))."),
                              actions: [
                                DockToastAction(title: String(localized: "+1 min")) {
                                    // Old alert: with another timer already counting, doesn't replace it with a 1 min one.
                                    if !TimersStore.shared.isTimerActive { TimersStore.shared.startTimer(seconds: 60) }
                                },
                                DockToastAction(title: "OK", primary: true) {},
                              ])
        DockNotifier.shared.post(id: "timer", title: title, body: String(localized: "Finished at \(Self.clock(Date()))."))
    }

    // MARK: Stopwatch

    var isStopwatchRunning: Bool { state.stopwatchStart != nil }
    var isStopwatchActive: Bool { isStopwatchRunning || state.stopwatchAccumulated > 0 }

    func stopwatchElapsed(at date: Date) -> TimeInterval {
        state.stopwatchAccumulated + (state.stopwatchStart.map { max(0, date.timeIntervalSince($0)) } ?? 0)
    }

    func toggleStopwatch() {
        if let start = state.stopwatchStart {
            state.stopwatchAccumulated += Date().timeIntervalSince(start)
            state.stopwatchStart = nil
        } else {
            state.stopwatchStart = Date()
        }
    }

    func lap() {
        // Up to 99 laps: dropping the oldest would change the numbering and the last lap time.
        guard isStopwatchRunning, state.laps.count < 99 else { return }
        state.laps.insert(stopwatchElapsed(at: Date()), at: 0)
    }

    func resetStopwatch() {
        state.stopwatchStart = nil
        state.stopwatchAccumulated = 0
        state.laps = []
    }

    // MARK: Focus

    var isFocusRunning: Bool { state.focusEnd != nil }
    var isFocusActive: Bool { state.focusEnd != nil || state.focusPaused != nil || state.focusRound > 1 || state.focusBreak }
    /// The break after the last round is the long one.
    var isLongBreak: Bool { state.focusBreak && state.focusRound >= settings.rounds }

    var focusLength: TimeInterval {
        let minutes = state.focusBreak ? (isLongBreak ? settings.longBreakMinutes : settings.breakMinutes) : settings.focusMinutes
        return TimeInterval(minutes * 60)
    }

    var focusLabel: String {
        if state.focusBreak { return isLongBreak ? String(localized: "Long break") : String(localized: "Break") }
        return String(localized: "Focus \(min(state.focusRound, settings.rounds))/\(settings.rounds)")
    }

    func focusRemaining(at date: Date) -> TimeInterval {
        if let end = state.focusEnd { return max(0, end.timeIntervalSince(date)) }
        return state.focusPaused ?? focusLength
    }

    func toggleFocus() {
        if let end = state.focusEnd {
            state.focusPaused = max(0, end.timeIntervalSinceNow)
            state.focusEnd = nil
        } else {
            state.focusEnd = Date().addingTimeInterval(state.focusPaused ?? focusLength)
            state.focusPaused = nil
        }
    }

    /// Moves to the next block; `run` decides whether it starts counting right away.
    func advanceFocus(run: Bool) {
        var next = state
        if next.focusBreak {
            next.focusBreak = false
            next.focusRound = next.focusRound >= settings.rounds ? 1 : next.focusRound + 1
        } else {
            next.focusBreak = true
        }
        next.focusPaused = nil
        next.focusEnd = nil
        state = next
        if run { state.focusEnd = Date().addingTimeInterval(focusLength) }
    }

    /// Skips the current block (keeps counting if it was counting).
    func skipFocus() {
        advanceFocus(run: isFocusRunning)
    }

    /// Test: the current block ends `seconds` from now.
    func debugEndFocus(in seconds: TimeInterval) {
        state.focusPaused = nil
        state.focusEnd = Date().addingTimeInterval(seconds)
    }

    func resetFocus() {
        state.focusEnd = nil
        state.focusPaused = nil
        state.focusRound = 1
        state.focusBreak = false
    }

    private func focusFinished() {
        let wasBreak = state.focusBreak
        let finishedRound = state.focusRound
        advanceFocus(run: settings.autoStart)
        // The block this alert announces; if focus changes from the panel, the alert buttons do nothing.
        let block = (round: state.focusRound, isBreak: state.focusBreak)
        let sameBlock = { TimersStore.shared.state.focusRound == block.round && TimersStore.shared.state.focusBreak == block.isBreak }
        settings.sound.play()
        let title: String
        let message: String
        if wasBreak {
            title = String(localized: "Back to focus")
            message = settings.autoStart ? String(localized: "Round \(state.focusRound) of \(settings.rounds): \(settings.focusMinutes) min.") : String(localized: "Start round \(state.focusRound) whenever you like.")
        } else {
            title = isLongBreak ? String(localized: "Time for a long break") : String(localized: "Time for a break")
            let minutes = Int(focusLength / 60)
            message = String(localized: "Round \(finishedRound) done. ") + (settings.autoStart ? String(localized: "\(minutes) min break.") : String(localized: "Start the \(minutes) min break whenever you like."))
        }
        var actions: [DockToastAction] = []
        if settings.autoStart && !wasBreak {
            actions.append(DockToastAction(title: String(localized: "Skip break")) { if sameBlock() { TimersStore.shared.skipFocus() } })
        } else if !settings.autoStart {
            actions.append(DockToastAction(title: String(localized: "Start")) {
                if sameBlock() && !TimersStore.shared.isFocusRunning { TimersStore.shared.toggleFocus() }
            })
        }
        actions.append(DockToastAction(title: "OK", primary: true) {})
        DockToast.shared.show(id: "focus", kind: .timers, symbol: wasBreak ? "brain.head.profile" : "cup.and.saucer.fill",
                              tint: wasBreak ? .red : .green, title: title, message: message, actions: actions)
        DockNotifier.shared.post(id: "focus", title: title, body: message)
    }

    // MARK: Internal clock

    private func schedule() {
        guard started else { return }
        endTimers.forEach { $0.invalidate() }
        endTimers.removeAll()
        if let end = state.timerEnd { addEndTimer(at: end) { [weak self] in self?.timerFinished() } }
        if let end = state.focusEnd { addEndTimer(at: end) { [weak self] in self?.focusFinished() } }
        let running = state.timerEnd != nil || state.focusEnd != nil || state.stopwatchStart != nil
        if running && ticker == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.now = Date() }
            timer.tolerance = 0.1
            RunLoop.main.add(timer, forMode: .common)
            ticker = timer
        } else if !running {
            ticker?.invalidate()
            ticker = nil
        }
        now = Date()
    }

    private func addEndTimer(at date: Date, _ action: @escaping () -> Void) {
        let timer = Timer(fire: max(date, Date().addingTimeInterval(0.05)), interval: 0, repeats: false) { _ in action() }
        RunLoop.main.add(timer, forMode: .common)
        endTimers.append(timer)
    }

    // MARK: Text

    /// "4:05", "25:00", "1:02:03".
    static func format(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.up))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// For the small face: "4:05", "25:00", "1h02".
    static func short(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.up))
        if total >= 3600 { return String(format: "%dh%02d", total / 3600, (total % 3600) / 60) }
        return format(seconds)
    }

    /// Stopwatch with tenths: "0:12,3", "1:02:03,4".
    static func stopwatch(_ seconds: TimeInterval) -> String {
        let tenths = Int((seconds * 10).rounded(.down))
        let total = tenths / 10
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        let base = h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
        return base + ",\(tenths % 10)"
    }

    /// "5 min", "1 h 30 min", "45 s".
    static func spoken(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        var parts: [String] = []
        if h > 0 { parts.append("\(h) h") }
        if m > 0 { parts.append("\(m) min") }
        if s > 0 && h == 0 { parts.append("\(s) s") }
        return parts.isEmpty ? "0 s" : parts.joined(separator: " ")
    }

    static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = L10n.locale
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}

// MARK: Ring

private struct TimerRing: View {
    let progress: Double
    let tint: Color
    let lineWidth: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.12), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0, min(progress, 1)))
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.25), value: progress)
        }
    }
}

// MARK: Dock face

struct TimersFace: View {
    let size: CGFloat
    @ObservedObject private var store = TimersStore.shared

    var body: some View {
        WidgetCard(size: size) {
            content.frame(width: size, height: size)
        }
        .onAppear { store.start() }
    }

    @ViewBuilder private var content: some View {
        let now = store.now
        if store.isTimerActive {
            ring(progress: store.timerRemaining(at: now) / store.timerLength, tint: .orange,
                 text: TimersStore.short(store.timerRemaining(at: now)), paused: !store.isTimerRunning, label: nil)
        } else if store.isFocusActive {
            ring(progress: store.focusRemaining(at: now) / max(store.focusLength, 1), tint: store.state.focusBreak ? .green : .red,
                 text: TimersStore.short(store.focusRemaining(at: now)), paused: !store.isFocusRunning,
                 label: store.state.focusBreak ? String(localized: "break") : String(localized: "focus"))
        } else if store.isStopwatchActive {
            let elapsed = store.stopwatchElapsed(at: now)
            ring(progress: elapsed.truncatingRemainder(dividingBy: 60) / 60, tint: .blue,
                 text: TimersStore.short(elapsed), paused: !store.isStopwatchRunning, label: nil)
        } else {
            Image(systemName: "timer")
                .font(.system(size: size * 0.42, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.8))
        }
    }

    private func ring(progress: Double, tint: Color, text: String, paused: Bool, label: String?) -> some View {
        ZStack {
            TimerRing(progress: progress, tint: tint.opacity(paused ? 0.5 : 1), lineWidth: size * 0.07)
                .padding(size * (FaceText.isCompact(size) ? 0.04 : 0.1))
            VStack(spacing: 0) {
                // On a small icon the ring only has room for the time; "paused" and the color say the rest.
                if FaceText.isCompact(size) {
                } else if paused {
                    Image(systemName: "pause.fill").font(.system(size: size * 0.12, weight: .bold)).foregroundStyle(.secondary)
                } else if let label {
                    Text(label).faceFont(size * 0.12, weight: .semibold).foregroundStyle(tint)
                }
                FaceFit(text, String(text.prefix { $0 != ":" }))
                    .faceFont(size * (text.count > 4 ? 0.17 : 0.2), weight: .semibold, design: .rounded)
                    .monospacedDigit()
            }
            .padding(.horizontal, size * (FaceText.isCompact(size) ? 0.1 : 0.18))
        }
    }
}

// MARK: Panel

/// The content of the Timer, Stopwatch and Focus tabs of the clock panel (`ClockPanel`).
struct TimerTabView: View {
    let mode: TimerMode
    @ObservedObject private var store = TimersStore.shared
    @ObservedObject private var settings = TimerSettings.shared

    var body: some View {
        VStack(spacing: 14) {
            switch mode {
            case .timer: timerView
            case .stopwatch: stopwatchView
            case .focus: focusView
            }
        }
    }

    // MARK: Timer

    private var timerView: some View {
        VStack(spacing: 14) {
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                let remaining = store.timerRemaining(at: context.date)
                ZStack {
                    TimerRing(progress: store.isTimerActive ? remaining / store.timerLength : 1,
                              tint: .primary.opacity(store.isTimerActive && !store.isTimerRunning ? 0.5 : 1), lineWidth: 8)
                    VStack(spacing: 2) {
                        Text(Self.padded(TimersStore.format(remaining)))
                            .dockFont(.system(size: 36, weight: .semibold))
                            .monospacedDigit()
                            // At ten hours or more the time doesn't fit in the ring at this size: it shrinks.
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .padding(.horizontal, 14)
                        if let end = store.state.timerEnd {
                            Label("at \(TimersStore.clock(end))", systemImage: "bell.fill")
                                .dockFont(.caption).foregroundStyle(.secondary)
                        } else if store.isTimerActive {
                            Text("paused").dockFont(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 150, height: 150)
            }
            if !store.isTimerActive {
                durationEditor
            }
            HStack(spacing: 8) {
                ControlButton(title: store.isTimerRunning ? String(localized: "Pause") : (store.isTimerActive ? String(localized: "Resume") : String(localized: "Start"))) {
                    store.toggleTimer()
                }
                if store.isTimerActive {
                    ControlButton(title: String(localized: "+1 min")) { store.addTime(60) }
                }
                ControlButton(title: String(localized: "Reset")) { store.resetTimer() }
            }
        }
    }

    private var durationEditor: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(TimersStore.presets, id: \.self) { minutes in
                    PanelChip(title: minutes == 60 ? "1 h" : "\(minutes) min",
                              selected: Int(store.state.duration) == minutes * 60) {
                        store.setDuration(TimeInterval(minutes * 60))
                    }
                }
            }
            HStack(spacing: 8) {
                StepButton(label: String(localized: "−1 min")) { store.addTime(-60) }
                StepButton(label: "−5 s") { store.addTime(-5) }
                StepButton(label: "+5 s") { store.addTime(5) }
                StepButton(label: String(localized: "+1 min")) { store.addTime(60) }
            }
        }
    }

    /// "05:00" in the large ring; with hours, the format is already enough.
    private static func padded(_ text: String) -> String {
        let minutes = text.prefix { $0 != ":" && $0 != "," }
        return minutes.count == 1 && text.filter({ $0 == ":" }).count == 1 ? "0" + text : text
    }

    // MARK: Stopwatch

    private var stopwatchView: some View {
        VStack(spacing: 14) {
            TimelineView(.periodic(from: .now, by: 0.05)) { context in
                let elapsed = store.stopwatchElapsed(at: context.date)
                ZStack {
                    TimerRing(progress: elapsed.truncatingRemainder(dividingBy: 60) / 60,
                              tint: .primary.opacity(store.isStopwatchRunning ? 1 : 0.5), lineWidth: 8)
                    Text(Self.padded(TimersStore.stopwatch(elapsed)))
                        .dockFont(.system(size: 30, weight: .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding(.horizontal, 14)
                        .foregroundStyle(store.isStopwatchActive && !store.isStopwatchRunning ? .secondary : .primary)
                }
                .frame(width: 150, height: 150)
            }
            HStack(spacing: 8) {
                ControlButton(title: store.isStopwatchRunning ? String(localized: "Pause") : (store.isStopwatchActive ? String(localized: "Resume") : String(localized: "Start"))) {
                    store.toggleStopwatch()
                }
                if store.isStopwatchRunning {
                    ControlButton(title: String(localized: "Lap")) { store.lap() }
                }
                ControlButton(title: String(localized: "Reset")) { store.resetStopwatch() }
            }
            if !store.state.laps.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        let laps = store.state.laps
                        ForEach(Array(laps.enumerated()), id: \.offset) { index, total in
                            let previous = index + 1 < laps.count ? laps[index + 1] : 0
                            HStack {
                                Text("Lap \(laps.count - index)").foregroundStyle(.secondary)
                                Spacer()
                                Text(TimersStore.stopwatch(total - previous)).monospacedDigit()
                                Text(TimersStore.stopwatch(total)).monospacedDigit().foregroundStyle(.secondary)
                                    .frame(width: 78, alignment: .trailing)
                            }
                            .dockFont(.callout)
                            .padding(.vertical, 4)
                            Divider().opacity(0.5)
                        }
                    }
                }
                .frame(height: min(CGFloat(store.state.laps.count) * 28, 140))
            }
        }
    }

    // MARK: Focus

    private var focusView: some View {
        VStack(spacing: 14) {
            let tint: Color = store.state.focusBreak ? .green : .red
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                let remaining = store.focusRemaining(at: context.date)
                ZStack {
                    TimerRing(progress: remaining / max(store.focusLength, 1),
                              tint: tint.opacity(store.isFocusRunning ? 1 : 0.5), lineWidth: 8)
                    VStack(spacing: 3) {
                        Text(store.focusLabel).dockFont(.callout.weight(.semibold)).foregroundStyle(tint)
                        Text(TimersStore.format(remaining))
                            .dockFont(.system(size: 36, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                        HStack(spacing: 5) {
                            ForEach(1...max(settings.rounds, 1), id: \.self) { round in
                                let done = round < store.state.focusRound || (round == store.state.focusRound && store.state.focusBreak)
                                Circle()
                                    .fill(done ? Color.red : Color.primary.opacity(round == store.state.focusRound ? 0.35 : 0.15))
                                    .frame(width: 7, height: 7)
                            }
                        }
                    }
                }
                .frame(width: 168, height: 168)
            }
            HStack(spacing: 10) {
                if store.isFocusActive {
                    ControlButton(title: String(localized: "Reset (focus)", defaultValue: "Reset"), symbol: "arrow.counterclockwise") { store.resetFocus() }
                }
                ControlButton(title: String(localized: "Skip"), symbol: "forward.end.fill") { store.skipFocus() }
                ControlButton(title: store.isFocusRunning ? String(localized: "Pause") : (store.state.focusPaused != nil ? String(localized: "Resume") : String(localized: "Start")),
                              symbol: store.isFocusRunning ? "pause.fill" : "play.fill", tint: tint, primary: true) {
                    store.toggleFocus()
                }
            }
            Text("\(settings.focusMinutes) min focus, \(settings.breakMinutes) min break and \(settings.longBreakMinutes) min long break every \(settings.rounds) rounds. Change it in Settings.")
                .dockFont(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ControlButton: View {
    let title: String
    var symbol: String?
    var tint: Color = .primary
    var primary = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol) }
                Text(title)
            }
            .dockFont(.callout.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(primary ? Color.white : Color.primary)
            .padding(.horizontal, 12)
            .frame(minWidth: symbol == nil ? 88 : nil, minHeight: 32)
            .background(Capsule().fill(primary ? tint.opacity(hovering ? 0.85 : 1) : Color.primary.opacity(hovering ? 0.18 : 0.1)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct StepButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .dockFont(.caption.weight(.semibold))
                .monospacedDigit()
                .frame(minWidth: 30)
                .padding(.vertical, 4)
                .padding(.horizontal, 4)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: Settings

struct TimersSettingsSection: View {
    @ObservedObject var settings = TimerSettings.shared

    var body: some View {
        Section("Timers and focus") {
            Picker("Focus", selection: $settings.focusMinutes) {
                ForEach(TimerSettings.focusChoices, id: \.self) { Text("\($0) min").tag($0) }
            }
            Picker("Break", selection: $settings.breakMinutes) {
                ForEach(TimerSettings.breakChoices, id: \.self) { Text("\($0) min").tag($0) }
            }
            Picker("Long break", selection: $settings.longBreakMinutes) {
                ForEach(TimerSettings.longBreakChoices, id: \.self) { Text("\($0) min").tag($0) }
            }
            Picker("Rounds until long break", selection: $settings.rounds) {
                ForEach(TimerSettings.roundChoices, id: \.self) { Text("\($0)").tag($0) }
            }
            Toggle("Start the next block automatically", isOn: $settings.autoStart)
            Picker("Alert sound", selection: $settings.sound) {
                ForEach(AlertSound.allCases) { Text($0.title).tag($0) }
            }
        }
    }
}
