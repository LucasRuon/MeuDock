import AppKit
import Combine
import SwiftUI

// Water reminder: glasses drunk in the day (goal, glass size), a vessel that fills in the
// dock and an alert at each interval within the chosen hours. Resets at midnight and keeps
// the last few days for the week chart.

enum WaterVessel: String, CaseIterable, Identifiable {
    case glass, bottle, mug

    var id: String { rawValue }

    var title: String {
        switch self {
        case .glass: return String(localized: "Glass (cup)", defaultValue: "Glass")
        case .bottle: return String(localized: "Bottle")
        case .mug: return String(localized: "Mug")
        }
    }
}

final class WaterSettings: ObservableObject {
    static let shared = WaterSettings()
    private let store = UserDefaults.standard

    @Published var goal: Int { didSet { store.set(goal, forKey: "waterGoal"); changed() } }
    @Published var glassML: Int { didSet { store.set(glassML, forKey: "waterGlassML") } }
    @Published var interval: Int { didSet { store.set(interval, forKey: "waterInterval"); changed() } }
    @Published var startHour: Int {
        didSet {
            store.set(startHour, forKey: "waterStartHour")
            if endHour <= startHour { endHour = startHour + 1 }
            changed()
        }
    }
    @Published var endHour: Int { didSet { store.set(endHour, forKey: "waterEndHour"); changed() } }
    @Published var reminders: Bool { didSet { store.set(reminders, forKey: "waterReminders"); changed() } }
    @Published var vessel: WaterVessel { didSet { store.set(vessel.rawValue, forKey: "waterVessel") } }
    @Published var sound: Bool { didSet { store.set(sound, forKey: "waterSound") } }

    static let glassSizes = [150, 200, 250, 300, 350, 400, 500]
    static let intervals = [20, 30, 45, 60, 90, 120]

    private init() {
        store.register(defaults: [
            "waterGoal": 8, "waterGlassML": 250, "waterInterval": 60, "waterStartHour": 9, "waterEndHour": 21,
            "waterReminders": true, "waterVessel": WaterVessel.glass.rawValue, "waterSound": true,
        ])
        goal = min(max(store.integer(forKey: "waterGoal"), 1), 30)
        glassML = store.integer(forKey: "waterGlassML")
        interval = max(store.integer(forKey: "waterInterval"), 5)
        startHour = store.integer(forKey: "waterStartHour")
        endHour = store.integer(forKey: "waterEndHour")
        reminders = store.bool(forKey: "waterReminders")
        vessel = WaterVessel(rawValue: store.string(forKey: "waterVessel") ?? "") ?? .glass
        sound = store.bool(forKey: "waterSound")
    }

    private func changed() {
        // Without the widget in the dock, water doesn't remind: changing Settings must not fire an alert.
        DispatchQueue.main.async { if WaterStore.shared.isRunning { WaterStore.shared.check() } }
    }

    /// "2 l", "1,75 l", "750 ml".
    static func volume(_ ml: Int) -> String {
        if ml < 1000 { return "\(ml) ml" }
        let liters = Double(ml) / 1000
        let text = liters == liters.rounded() ? String(Int(liters)) : String(format: "%.2f", locale: L10n.locale, liters)
            .replacingOccurrences(of: "0$", with: "", options: .regularExpression)
        return text + " l"
    }
}

final class WaterStore: ObservableObject {
    static let shared = WaterStore()

    @Published private(set) var glasses: Int
    @Published private(set) var lastDrink: Date?
    /// Glasses for each past day ("2026-12-21" → 7), up to 14 days.
    @Published private(set) var history: [String: Int]
    /// Past due and neither drunk nor snoozed yet.
    @Published private(set) var isDue = false
    @Published private(set) var now = Date()

    private let settings = WaterSettings.shared
    private let defaults = UserDefaults.standard
    private var dayKey: String
    private var lastAnnounced: Date?
    private var timer: Timer?

    private init() {
        dayKey = defaults.string(forKey: "waterDay") ?? Self.key(for: Date())
        glasses = defaults.integer(forKey: "waterGlasses")
        lastDrink = defaults.object(forKey: "waterLastDrink") as? Date
        lastAnnounced = defaults.object(forKey: "waterLastAnnounced") as? Date
        history = defaults.dictionary(forKey: "waterHistory") as? [String: Int] ?? [:]
        isDue = defaults.bool(forKey: "waterDue")
        rollDay()
    }

    /// Starts counting time (with the widget in the dock).
    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in self?.check() }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        check()
    }

    var isRunning: Bool { timer != nil }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    var level: Double { min(Double(glasses) / Double(max(settings.goal, 1)), 1) }
    var remaining: Int { max(settings.goal - glasses, 0) }
    var drankML: Int { glasses * settings.glassML }

    func drink() {
        rollDay()
        glasses += 1
        lastDrink = Date()
        clearDue()
        save()
    }

    func undo() {
        rollDay()
        guard glasses > 0 else { return }
        glasses -= 1
        save()
    }

    func resetToday() {
        glasses = 0
        clearDue()
        save()
    }

    /// Snoozes the next alert until `minutes` from now.
    func snooze(minutes: Int) {
        lastAnnounced = Date().addingTimeInterval(TimeInterval((minutes - settings.interval) * 60))
        clearDue()
        save()
    }

    private func clearDue() {
        isDue = false
        DockToast.shared.close(id: "water")
        DockNotifier.shared.remove(id: "water")
    }

    // MARK: Hours

    private func today(hour: Int, _ date: Date = Date()) -> Date {
        Calendar.current.date(bySettingHour: min(max(hour, 0), 23), minute: 0, second: 0, of: date) ?? date
    }

    /// End of the alert hours (on the hour; 24 becomes midnight).
    private func dayEnd(_ date: Date = Date()) -> Date {
        settings.endHour >= 24 ? Calendar.current.startOfDay(for: date).addingTimeInterval(86400) : today(hour: settings.endHour, date)
    }

    /// When the next alert comes (nil with alerts off or the goal met).
    var nextReminder: Date? {
        guard settings.reminders, glasses < settings.goal else { return nil }
        let now = Date()
        let start = today(hour: settings.startHour, now)
        let end = dayEnd(now)
        let interval = TimeInterval(settings.interval * 60)
        let base = max(lastDrink ?? .distantPast, lastAnnounced ?? .distantPast)
        // The interval counts from the last glass or alert (also from a snooze, which records an alert
        // in the past), and never before the start of the hours.
        let next = base == .distantPast ? start : max(start, base.addingTimeInterval(interval))
        if next >= end || now >= end {
            // Tomorrow, in the first hour of the range.
            let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now) ?? now
            return today(hour: settings.startHour, tomorrow)
        }
        return next
    }

    /// Checks the day and whether it is time to alert.
    func check() {
        rollDay()
        now = Date()
        if !settings.reminders || glasses >= settings.goal {
            if isDue { clearDue(); save() }
            return
        }
        guard let next = nextReminder, now >= next, now < dayEnd(now) else { return }
        announce()
    }

    /// Shows the alert now (also used by the test).
    func announce() {
        lastAnnounced = Date()
        isDue = true
        save()
        if settings.sound { AlertSound.purr.play() }
        let message = glasses == 0
            ? String(localized: "No glasses yet today; the goal is \(settings.goal).")
            : String(localized: "\(glasses) of \(settings.goal) glasses today (\(WaterSettings.volume(drankML))).")
        DockToast.shared.show(id: "water", kind: .water, symbol: "drop.fill", tint: Color(red: 0.2, green: 0.55, blue: 0.95),
                              title: String(localized: "Time to drink water"), message: message,
                              actions: [
                                DockToastAction(title: String(localized: "In 15 min")) { WaterStore.shared.snooze(minutes: 15) },
                                DockToastAction(title: String(localized: "I drank a glass"), primary: true) { WaterStore.shared.drink() },
                              ],
                              duration: 60)
        DockNotifier.shared.post(id: "water", title: String(localized: "Time to drink water"), body: message, category: DockNotifier.waterCategory)
    }

    // MARK: Day

    static func key(for date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private func rollDay() {
        let key = Self.key(for: Date())
        guard key != dayKey else { return }
        if glasses > 0 { history[dayKey] = glasses }
        let keep = Set((1...14).compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: Date()) }.map(Self.key(for:)))
        history = history.filter { keep.contains($0.key) }
        dayKey = key
        glasses = 0
        isDue = false
        save()
    }

    /// Glasses for the last 7 days, from the oldest to today.
    var week: [(date: Date, glasses: Int)] {
        (0..<7).reversed().compactMap { offset in
            guard let date = Calendar.current.date(byAdding: .day, value: -offset, to: Date()) else { return nil }
            return (date, offset == 0 ? glasses : history[Self.key(for: date)] ?? 0)
        }
    }

    private func save() {
        defaults.set(dayKey, forKey: "waterDay")
        defaults.set(glasses, forKey: "waterGlasses")
        defaults.set(lastDrink, forKey: "waterLastDrink")
        defaults.set(lastAnnounced, forKey: "waterLastAnnounced")
        defaults.set(history, forKey: "waterHistory")
        defaults.set(isDue, forKey: "waterDue")
        now = Date()
    }
}

// MARK: Drawing

/// Inside of the vessel (where the water sits), in coordinates of the given rectangle.
struct VesselShape: Shape {
    let vessel: WaterVessel

    func path(in r: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
        var path = Path()
        switch vessel {
        case .glass:
            path.move(to: p(0.12, 0.04))
            path.addLine(to: p(0.88, 0.04))
            path.addLine(to: p(0.8, 0.92))
            path.addQuadCurve(to: p(0.72, 1), control: p(0.79, 1))
            path.addLine(to: p(0.28, 1))
            path.addQuadCurve(to: p(0.2, 0.92), control: p(0.21, 1))
            path.closeSubpath()
        case .bottle:
            path.move(to: p(0.38, 0.14))
            path.addLine(to: p(0.62, 0.14))
            path.addLine(to: p(0.62, 0.24))
            path.addQuadCurve(to: p(0.78, 0.4), control: p(0.78, 0.27))
            path.addLine(to: p(0.78, 0.92))
            path.addQuadCurve(to: p(0.7, 1), control: p(0.78, 1))
            path.addLine(to: p(0.3, 1))
            path.addQuadCurve(to: p(0.22, 0.92), control: p(0.22, 1))
            path.addLine(to: p(0.22, 0.4))
            path.addQuadCurve(to: p(0.38, 0.24), control: p(0.22, 0.27))
            path.closeSubpath()
        case .mug:
            path.move(to: p(0.08, 0.16))
            path.addLine(to: p(0.72, 0.16))
            path.addLine(to: p(0.72, 0.86))
            path.addQuadCurve(to: p(0.58, 1), control: p(0.72, 1))
            path.addLine(to: p(0.22, 1))
            path.addQuadCurve(to: p(0.08, 0.86), control: p(0.08, 1))
            path.closeSubpath()
        }
        return path
    }

    /// Where the water starts and ends on the vertical axis (fraction of the rectangle).
    var waterSpan: (top: CGFloat, bottom: CGFloat) {
        switch vessel {
        case .glass: return (0.1, 1)
        case .bottle: return (0.22, 1)
        case .mug: return (0.22, 1)
        }
    }
}

/// Outer parts of the vessel: bottle cap and mug handle.
private struct VesselExtras: Shape {
    let vessel: WaterVessel

    func path(in r: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
        var path = Path()
        switch vessel {
        case .glass: break
        case .bottle:
            path.addRoundedRect(in: CGRect(origin: p(0.35, 0), size: CGSize(width: r.width * 0.3, height: r.height * 0.1)),
                                cornerSize: CGSize(width: r.width * 0.04, height: r.width * 0.04))
        case .mug:
            path.move(to: p(0.72, 0.32))
            path.addCurve(to: p(0.72, 0.74), control1: p(1.0, 0.3), control2: p(1.0, 0.76))
        }
        return path
    }
}

/// Water surface with a ripple; `phase` advances so the wave runs.
private struct WaveShape: Shape {
    var level: CGFloat
    var phase: CGFloat
    var amplitude: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(level, phase) }
        set { level = newValue.first; phase = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        var path = Path()
        let y0 = r.maxY - r.height * level
        let amp = level <= 0.001 ? 0 : amplitude
        path.move(to: CGPoint(x: r.minX, y: r.maxY))
        let steps = 24
        for i in 0...steps {
            let x = r.minX + r.width * CGFloat(i) / CGFloat(steps)
            let y = y0 + sin(CGFloat(i) / CGFloat(steps) * .pi * 2 + phase) * amp
            path.addLine(to: CGPoint(x: x, y: y))
        }
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        path.closeSubpath()
        return path
    }
}

private let waterBlue = Color(red: 0.25, green: 0.6, blue: 1)

/// Vessel with water at the given level. `animated` makes the wave run (panel only).
struct WaterVesselView: View {
    let vessel: WaterVessel
    let level: Double
    var animated = false
    var lineWidth: CGFloat = 1.5

    var body: some View {
        if animated {
            TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                drawing(phase: CGFloat(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1000)) * 2.4)
            }
        } else {
            drawing(phase: 0.6)
        }
    }

    private func drawing(phase: CGFloat) -> some View {
        GeometryReader { geo in
            let shape = VesselShape(vessel: vessel)
            let span = shape.waterSpan
            let waterRect = CGRect(x: 0, y: geo.size.height * span.top, width: geo.size.width,
                                   height: geo.size.height * (span.bottom - span.top))
            let amp = max(1, geo.size.height * 0.025)
            ZStack {
                shape.fill(Color.primary.opacity(0.06))
                ZStack {
                    WaveShape(level: CGFloat(level), phase: phase + 1.8, amplitude: amp)
                        .fill(waterBlue.opacity(0.45))
                    WaveShape(level: CGFloat(level), phase: phase, amplitude: amp)
                        .fill(LinearGradient(colors: [waterBlue.opacity(0.85), waterBlue], startPoint: .top, endPoint: .bottom))
                }
                .frame(width: waterRect.width, height: waterRect.height)
                .position(x: waterRect.midX, y: waterRect.midY)
                .animation(.spring(response: 0.6, dampingFraction: 0.6), value: level)
                .clipShape(shape)
                shape.stroke(Color.primary.opacity(0.55), style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round))
                VesselExtras(vessel: vessel)
                    .stroke(Color.primary.opacity(0.55), style: StrokeStyle(lineWidth: lineWidth * (vessel == .mug ? 1.6 : 1), lineCap: .round))
            }
        }
    }
}

// MARK: Dock face

/// No `store.start()` in the faces: they also appear in the gallery and in previews, and water only
/// reminds with the widget in the dock (`DockWidgetKind.didAdd` and app launch turn it on).
private extension WaterStore {
    /// Short line about the next reminder.
    func faceStatus(at now: Date) -> String {
        if glasses >= WaterSettings.shared.goal { return String(localized: "Goal reached") }
        if isDue { return String(localized: "Time to drink") }
        guard let next = nextReminder else { return String(localized: "No reminders") }
        let minutes = max(Int((next.timeIntervalSince(now) / 60).rounded(.up)), 0)
        if minutes <= 120 { return String(localized: "In \(minutes) min") }
        return String(localized: "At \(next.formatted(Date.FormatStyle(locale: L10n.locale).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))")
    }
}

/// The "+" button on wide faces.
private struct WaterPlus: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "plus")
            .font(.system(size: size * 0.22, weight: .bold))
            .frame(width: size * 0.52, height: size * 0.52)
            .background(Circle().fill(Color.primary.opacity(0.14)))
            .faceAction(.drinkWater)
    }
}

/// Vessel with the count, in a square: "Mini water" and the side form of "Water".
private struct WaterSmall: View {
    let size: CGFloat
    @ObservedObject private var store = WaterStore.shared
    @ObservedObject private var settings = WaterSettings.shared

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: size * 0.03) {
                WaterVesselView(vessel: settings.vessel, level: store.level, lineWidth: max(1, size * 0.03))
                    .frame(width: size * 0.5, height: size * 0.54)
                Text("\(store.glasses)/\(settings.goal)")
                    .faceFont(size * 0.16, weight: .semibold, design: .rounded)
                    .monospacedDigit()
                    .foregroundStyle(store.glasses >= settings.goal ? waterBlue : Color.primary.opacity(0.85))
            }
            .frame(width: size, height: size)
            if store.isDue {
                // Core Animation: a SwiftUI `repeatForever` also caught the bar changing width
                // and the glass material kept drifting back and forth out of place.
                LoopingArt(art: .dot, tint: .orange)
                    .frame(width: size * 0.16, height: size * 0.16)
                    .padding(size * 0.1)
            }
        }
    }
}

struct WaterFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = WaterStore.shared
    @ObservedObject private var settings = WaterSettings.shared

    var body: some View {
        WidgetCard(size: size) {
            if vertical {
                WaterSmall(size: size)
            } else {
                HStack(spacing: size * 0.14) {
                    WaterVesselView(vessel: settings.vessel, level: store.level, lineWidth: max(1, size * 0.03))
                        .frame(width: size * 0.46, height: size * 0.66)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(store.glasses) of \(settings.goal)")
                            .faceFont(size * 0.24, weight: .semibold, design: .rounded)
                            .monospacedDigit()
                        // The time is the current one: the `TimelineView` one is the start of the minute and, right after
                        // a glass, would count one minute more than the interval.
                        TimelineView(.everyMinute) { _ in
                            FaceFit(store.faceStatus(at: Date()))
                                .faceFont(size * 0.15, weight: .medium)
                                .foregroundStyle(store.isDue ? Color.orange : .secondary)
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    WaterPlus(size: size)
                }
                .padding(.horizontal, size * 0.14)
                .frame(width: size * DockWidgetKind.water.span, height: size)
            }
        }
    }
}

/// "Full glass", "Water timer" and "Mini water".
struct WaterStyleFace: View {
    let style: WidgetStyle
    let size: CGFloat
    let vertical: Bool
    @ObservedObject private var store = WaterStore.shared
    @ObservedObject private var settings = WaterSettings.shared

    var body: some View {
        if style == .waterMini {
            WaterSmall(size: size)
        } else {
            TimelineView(.everyMinute) { _ in card(Date()) }
        }
    }

    private func card(_ now: Date) -> some View {
        let glass = style == .waterGlass
        let count = String(localized: "\(store.glasses) of \(settings.goal)")
        let minutes = store.nextReminder.map { max(Int(($0.timeIntervalSince(now) / 60).rounded(.up)), 0) }
        // The timer fills as the reminder approaches; outside the interval (from one day to the next) it stays
        // empty.
        let waited = minutes.map { 1 - Double($0) / Double(max(settings.interval, 1)) } ?? 0
        let level = glass ? store.level : (store.isDue ? 1 : min(max(waited, 0), 1))
        // Reminder far off (only tomorrow) or none: the timer shows the glasses and the time, not a huge
        // countdown.
        let near = minutes.flatMap { $0 <= 120 ? $0 : nil }
        let title = glass ? count : (store.isDue ? String(localized: "Now") : near.map { "\($0) min" } ?? count)
        let detail = !glass && (store.isDue || near != nil) ? String(localized: "Every \(settings.interval) min") : store.faceStatus(at: now)
        return ZStack {
            // The overflow to the sides covers the face margin; the card clips what is left over.
            GeometryReader { geo in
                Rectangle()
                    .fill(waterBlue.opacity(glass ? 0.5 : 0.65))
                    .frame(height: geo.size.height * level * 0.92)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .padding(.horizontal, -size * 0.06)
            if vertical {
                // Once due, the next reminder is already the one after: the timer says "Now", as when horizontal.
                let due = !glass && store.isDue
                let counting = !glass && !due && near != nil
                VStack(spacing: 0) {
                    Text(due ? title : counting ? "\(near ?? 0)" : "\(store.glasses)/\(settings.goal)")
                        .faceFont(size * (due ? 0.24 : 0.3), weight: .semibold, design: .rounded)
                        .monospacedDigit()
                    if !due {
                        Text(counting ? "min" : String(localized: "glasses")).faceFont(size * 0.14, weight: .medium)
                    }
                }
            } else {
                HStack(spacing: size * 0.1) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title).faceFont(size * 0.27, weight: .bold, design: .rounded).monospacedDigit()
                        FaceFit(detail, glass ? "" : String(localized: "\(settings.interval) min"))
                            .faceFont(size * 0.15, weight: .medium).foregroundStyle(Color.primary.opacity(0.75))
                    }
                    Spacer(minLength: 0)
                    WaterPlus(size: size)
                }
                .padding(.horizontal, size * 0.12)
            }
        }
    }
}

// MARK: Panel

struct WaterPanel: View {
    @ObservedObject private var store = WaterStore.shared
    @ObservedObject private var settings = WaterSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                PanelTitle(fallback: String(localized: "Water"))
                Spacer()
                menu
                PanelCloseButton()
            }
            HStack(spacing: 18) {
                WaterVesselView(vessel: settings.vessel, level: store.level, animated: true, lineWidth: 2)
                    .frame(width: 92, height: 120)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(store.glasses)")
                            .dockFont(.system(size: 40, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text("of \(settings.goal) glasses").dockFont(.callout).foregroundStyle(.secondary)
                    }
                    Text("\(WaterSettings.volume(store.drankML)) of \(WaterSettings.volume(settings.goal * settings.glassML))")
                        .dockFont(.callout)
                        .foregroundStyle(.secondary)
                    statusLine.padding(.top, 4)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button { withAnimation { store.undo() } } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 34, height: 32)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(store.glasses == 0)
                .help("Remove a glass")
                Button { withAnimation { store.drink() } } label: {
                    Label("I drank a glass (\(WaterSettings.volume(settings.glassML)))", systemImage: "drop.fill")
                        .dockFont(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(Capsule().fill(waterBlue))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            if store.isDue {
                Button("Remind me in 15 min") { store.snooze(minutes: 15) }
                    .buttonStyle(.borderless)
                    .dockFont(.caption)
            }
            weekChart
        }
        .frame(width: 300)
        .onAppear {
            store.start()
            store.check()
        }
    }

    private var statusLine: some View {
        let (symbol, text, tint): (String, String, Color) = {
            if store.glasses >= settings.goal { return ("checkmark.circle.fill", String(localized: "Daily goal reached"), waterBlue) }
            if !settings.reminders { return ("bell.slash", String(localized: "Reminders off"), .secondary) }
            if store.isDue { return ("bell.badge.fill", String(localized: "Time to drink water"), .orange) }
            guard let next = store.nextReminder else { return ("bell", String(localized: "No reminder"), .secondary) }
            let sameDay = Calendar.current.isDate(next, inSameDayAs: Date())
            return ("bell", (sameDay ? String(localized: "Next reminder at ") : String(localized: "Tomorrow at ")) + TimersStore.clock(next), .secondary)
        }()
        return Label(text, systemImage: symbol)
            .dockFont(.caption.weight(.medium))
            .foregroundStyle(tint)
    }

    private var weekChart: some View {
        let week = store.week
        let goal = max(settings.goal, 1)
        let letters = L10n.isEnglish ? ["S", "M", "T", "W", "T", "F", "S"] : ["D", "S", "T", "Q", "Q", "S", "S"]
        return VStack(alignment: .leading, spacing: 6) {
            Text("Last 7 days").dockFont(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(Array(week.enumerated()), id: \.offset) { index, day in
                    let isToday = index == week.count - 1
                    let fraction = min(Double(day.glasses) / Double(goal), 1)
                    VStack(spacing: 4) {
                        ZStack(alignment: .bottom) {
                            Capsule().fill(Color.primary.opacity(0.07))
                            Capsule()
                                .fill(day.glasses >= goal ? waterBlue : waterBlue.opacity(isToday ? 0.8 : 0.5))
                                .frame(height: max(fraction * 44, day.glasses > 0 ? 6 : 0))
                        }
                        .frame(width: 16, height: 44)
                        .help("\(day.glasses) glasses")
                        Text(letters[Calendar.current.component(.weekday, from: day.date) - 1])
                            .dockFont(.system(size: 10, weight: isToday ? .bold : .regular))
                            .foregroundStyle(isToday ? Color.primary : Color.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    private var menu: some View {
        Menu {
            Picker("Container", selection: $settings.vessel) {
                ForEach(WaterVessel.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Reminders", isOn: $settings.reminders)
            Picker("Remind every", selection: $settings.interval) {
                ForEach(WaterSettings.intervals, id: \.self) { Text("\($0) min").tag($0) }
            }
            Divider()
            Button("Reset the day") { withAnimation { store.resetToday() } }
            Button("Settings…") {
                WidgetPanelController.shared.close()
                AppDelegate.shared?.showSettings(.water)
            }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 15))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

// MARK: Settings

struct WaterSettingsSection: View {
    @ObservedObject var settings = WaterSettings.shared
    @ObservedObject var notifier = DockNotifier.shared

    var body: some View {
        Section("Water") {
            Stepper("Goal: \(settings.goal) glasses (\(WaterSettings.volume(settings.goal * settings.glassML)))",
                    value: $settings.goal, in: 1...30)
            Picker("Glass size", selection: $settings.glassML) {
                ForEach(WaterSettings.glassSizes, id: \.self) { Text("\($0) ml").tag($0) }
            }
            Picker("Container on the dock", selection: $settings.vessel) {
                ForEach(WaterVessel.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Remind me to drink water", isOn: $settings.reminders)
            Picker("Every", selection: $settings.interval) {
                ForEach(WaterSettings.intervals, id: \.self) { Text("\($0) min").tag($0) }
            }
            .disabled(!settings.reminders)
            LabeledContent(String(localized: "From (hour)", defaultValue: "From")) {
                HStack {
                    Picker("", selection: $settings.startHour) {
                        ForEach(0..<23, id: \.self) { Text("\($0) h").tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Text("to")
                    Picker("", selection: $settings.endHour) {
                        ForEach((settings.startHour + 1)...24, id: \.self) { Text("\($0) h").tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            .disabled(!settings.reminders)
            Toggle("Reminder sound", isOn: $settings.sound)
        }
        Section("Alerts") {
            Toggle("Also send a macOS notification", isOn: $notifier.enabled)
            Text("The timer, focus and water always alert with a card above the dock. With the notification, the alert also stays in Notification Center. Permission: \(notifier.statusText).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear { notifier.refreshStatus() }
    }
}
