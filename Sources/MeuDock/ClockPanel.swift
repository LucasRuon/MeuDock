import SwiftUI

// Clock panel (F11.9): Clock, Timer and Stopwatch tabs. The timers are those of `TimersStore`,
// the same as the widgets'. "Focus" is a fourth tab, which only appears when it makes sense.

/// The panel's calculations, without UI.
enum ClockMath {
    /// How much of the day has passed, from 0 to 1 (23 and 25 h daylight saving days included).
    static func dayProgress(_ date: Date, calendar: Calendar) -> Double {
        guard let day = calendar.dateInterval(of: .day, for: date) else { return 0 }
        return min(max(date.timeIntervalSince(day.start) / day.duration, 0), 1)
    }

    /// Whether the hour starting at `start` falls entirely within that time zone's working hours.
    static func isWorking(_ start: Date, zone: TimeZone, hours: Range<Int>) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return [0.0, 3599].allSatisfy { hours.contains(calendar.component(.hour, from: start.addingTimeInterval($0))) }
    }

    /// For each of the `count` hours from `start`, whether it is working hours in all time zones.
    static func working(from start: Date, count: Int = 24, zones: [TimeZone], hours: Range<Int>) -> [Bool] {
        (0..<count).map { offset in
            let hour = start.addingTimeInterval(Double(offset) * 3600)
            return zones.allSatisfy { isWorking(hour, zone: $0, hours: hours) }
        }
    }

    /// The longest consecutive run of true hours in a day that wraps around.
    static func longestRun(_ flags: [Bool]) -> (start: Int, length: Int)? {
        guard flags.contains(true) else { return nil }
        guard let gap = flags.firstIndex(of: false) else { return (0, flags.count) }
        var best = (start: 0, length: 0), length = 0
        // Starting after a hole, no run is cut at the wrap.
        for step in 1...flags.count {
            let index = (gap + step) % flags.count
            length = flags[index] ? length + 1 : 0
            if length > best.length { best = ((index - length + 1 + flags.count) % flags.count, length) }
        }
        return best
    }
}

enum ClockTab: CaseIterable {
    case clock, timer, stopwatch, focus

    init(_ mode: TimerMode) {
        switch mode {
        case .timer: self = .timer
        case .stopwatch: self = .stopwatch
        case .focus: self = .focus
        }
    }

    var mode: TimerMode? {
        switch self {
        case .clock: return nil
        case .timer: return .timer
        case .stopwatch: return .stopwatch
        case .focus: return .focus
        }
    }

    var title: String { mode?.title ?? String(localized: "Clock") }
}

struct ClockPanel: View {
    /// The widget that opened the panel: decides the initial tab and, in "Another city", receives the choice.
    let widget: DockWidget
    @ObservedObject private var store = ClockStore.shared
    @ObservedObject private var timers = TimersStore.shared
    @State private var tab: ClockTab

    init(widget: DockWidget, tab: ClockTab = .clock) {
        self.widget = widget
        _tab = State(initialValue: tab)
    }

    private var tabs: [ClockTab] {
        // Opened by a timer widget, the tabs stay even when turned off in Settings.
        guard store.showTimerTabs || widget.kind == .timers else { return [.clock] }
        // "Focus" is an extra tab: only in the focus or timer widgets, or with a block running.
        let focus = (widget.kind == .timers && widget.style != .countdown && widget.style != .stopwatch) || timers.isFocusActive
        return ClockTab.allCases.filter { $0 != .focus || tab == .focus || focus }
    }

    var body: some View {
        VStack(spacing: 14) {
            if tabs.count > 1 {
                HStack(spacing: 6) {
                    ForEach(tabs, id: \.self) { item in
                        PanelChip(title: item.title, selected: item == tab, height: 28) {
                            tab = item
                            if let mode = item.mode { timers.setMode(mode) }
                        }
                    }
                }
            }
            if let mode = tab.mode {
                TimerTabView(mode: mode)
            } else {
                ClockTabView(widget: widget)
            }
        }
        .frame(width: 304)
        .onAppear {
            timers.start()
            if let mode = tab.mode { timers.setMode(mode) }
        }
    }
}

/// Tab and shortcut capsule: the chosen one is filled, with inverted text.
struct PanelChip: View {
    let title: String
    let selected: Bool
    var height: CGFloat = 30
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Text(title)
                .dockFont(.callout.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 6)
                .foregroundStyle(selected ? (scheme == .dark ? Color.black : Color.white) : Color.primary)
                .frame(maxWidth: .infinity, minHeight: height)
                .background(Capsule().fill(selected ? Color.primary : Color.primary.opacity(0.1)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ClockTabView: View {
    @Environment(\.colorScheme) private var scheme
    let widget: DockWidget
    @ObservedObject private var store = ClockStore.shared
    /// Hours ahead chosen on the ruler (0 = now).
    @State private var ahead = 0
    @State private var adding = false

    private var forDock: Bool { widget.style == .otherCity }
    private var hours: Range<Int> { store.workStart..<max(store.workEnd, store.workStart + 1) }

    /// In "Another city", the chosen one comes first when it isn't one of the clock's.
    private var cities: [ClockCity] {
        guard forDock else { return store.cities }
        let chosen = store.city(for: widget)
        return store.cities.contains(chosen) ? store.cities : [chosen] + store.cities
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            let shown = now.addingTimeInterval(Double(ahead) * 3600)
            VStack(alignment: .leading, spacing: 12) {
                header(shown)
                if store.showBestTime, !cities.isEmpty { bestTime(now) }
                if store.showRuler { ruler(now) }
                if !cities.isEmpty { cityList(shown) }
                if adding {
                    CitySearchField(prompt: String(localized: "Search city")) { place in
                        store.add(place)
                        if forDock { store.setCity(ClockCity(name: place.name, timeZone: place.timeZone), for: widget) }
                        adding = false
                    }
                } else {
                    Button { adding = true } label: {
                        Label("Add a city", systemImage: "plus")
                            .dockFont(.callout.weight(.medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: Time, date and day

    private func header(_ date: Date) -> some View {
        let progress = ClockMath.dayProgress(date, calendar: .current)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if store.panelAnalog {
                    AnalogClock(date: date, zone: .current, showSeconds: store.showSeconds)
                        .frame(width: 92, height: 92)
                        .frame(maxWidth: .infinity)
                } else {
                    Text(date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                        .dockFont(.system(size: 40, weight: .semibold))
                    if ahead == 0 {
                        Text(String(format: ":%02d", Calendar.current.component(.second, from: date)))
                            .dockFont(.title3)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
            .monospacedDigit()
            .overlay(alignment: .topTrailing) {
                if ahead > 0 {
                    Button("Now") { ahead = 0 }
                        .buttonStyle(.borderless)
                        .dockFont(.callout)
                }
            }
            HStack {
                Text(date.formatted(Date.FormatStyle(locale: L10n.locale).day().month(.abbreviated).year()))
                    .dockFont(.callout.weight(.semibold))
                Spacer()
                Text("\(Int(progress * 100))% of the day")
                    .dockFont(.caption)
            }
            .foregroundStyle(.secondary)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.14))
                    Capsule().fill(Color.primary.opacity(0.85)).frame(width: geo.size.width * progress)
                }
            }
            .frame(height: 4)
            .accessibilityHidden(true)
        }
    }

    // MARK: Best time and ruler

    /// The window of the local day when it is working hours here and in all the cities.
    private func bestTime(_ now: Date) -> some View {
        let day = Calendar.current.startOfDay(for: now)
        let flags = ClockMath.working(from: day, zones: [.current] + cities.map(\.zone), hours: hours)
        let text: String
        if let run = ClockMath.longestRun(flags) {
            // The hour comes from the date, not the index: on the daylight saving day the two don't match.
            let hour = { (offset: Int) in Calendar.current.component(.hour, from: day.addingTimeInterval(Double(offset) * 3600)) }
            let end = hour(run.start + run.length)
            let from = String(format: "%02d:00", hour(run.start))
            let to = String(format: "%02d:00", end == 0 ? 24 : end)
            text = String(localized: "Best time: \(from)–\(to)")
        } else {
            text = String(localized: "Best time: no common hours")
        }
        return Text(text)
            .dockFont(.callout.weight(.semibold))
            // The system green vanishes on light themes.
            .foregroundStyle(scheme == .light ? Color(hex: 0x14672B) : .green)
    }

    /// The next 24 h: light is working hours here, green is working hours everywhere. Dragging shows the time
    /// further ahead.
    private func ruler(_ now: Date) -> some View {
        let start = Calendar.current.dateInterval(of: .hour, for: now)?.start ?? now
        let here = ClockMath.working(from: start, zones: [.current], hours: hours)
        let common = cities.isEmpty ? [] : ClockMath.working(from: start, zones: [.current] + cities.map(\.zone), hours: hours)
        return GeometryReader { geo in
            let step = geo.size.width / 24
            ZStack(alignment: .leading) {
                HStack(spacing: 2) {
                    ForEach(0..<24, id: \.self) { hour in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(!common.isEmpty && common[hour] ? Color.green.opacity(0.75)
                                  : Color.primary.opacity(here[hour] ? 0.28 : 0.11))
                    }
                }
                .frame(height: 16)
                Capsule().fill(Color.primary)
                    .frame(width: 4, height: 26)
                    .offset(x: min(CGFloat(ahead) * step, geo.size.width - 4))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                ahead = min(max(Int(value.location.x / step), 0), 23)
            })
        }
        .frame(height: 26)
        .accessibilityElement()
        .accessibilityLabel(String(localized: "Time ruler"))
        .accessibilityValue(ahead == 0 ? String(localized: "Now") : "+\(ahead) h")
        .accessibilityAdjustableAction { direction in
            ahead = min(max(ahead + (direction == .increment ? 1 : -1), 0), 23)
        }
    }

    // MARK: Cities

    @ViewBuilder private func cityList(_ date: Date) -> some View {
        let list = VStack(spacing: 10) {
            ForEach(cities) { city in
                ClockCityRow(city: city, now: date, working: hours,
                             inDock: forDock && city == store.city(for: widget),
                             choose: forDock ? { store.setCity(city, for: widget) } : nil,
                             remove: store.cities.contains(city) ? { store.remove(city) } : nil)
            }
        }
        // Many cities scroll, so the panel doesn't go past the screen.
        if cities.count > 6 {
            ScrollView { list }.frame(height: 240)
        } else {
            list
        }
    }
}

private struct ClockCityRow: View {
    let city: ClockCity
    let now: Date
    let working: Range<Int>
    let inDock: Bool
    /// Only in "Another city": puts this one in the widget.
    let choose: (() -> Void)?
    let remove: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        let day = isDay
        HStack(spacing: 8) {
            Image(systemName: day ? "sun.max.fill" : "moon.fill")
                .foregroundStyle(day ? Color.yellow : Color.secondary)
                .frame(width: 20)
                .accessibilityLabel(day ? String(localized: "Working hours") : String(localized: "Off hours"))
            if let choose {
                Button(action: choose) { name.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .help("Show \(city.name) in the Dock")
                    .accessibilityAddTraits(inDock ? .isSelected : [])
            } else {
                name
            }
            Spacer()
            if hovering, let remove {
                Button(action: remove) {
                    Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Remove \(city.name)")
            }
            Text(now.formatted(Date.FormatStyle(locale: L10n.locale, timeZone: city.zone)
                .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                .dockFont(.title3.weight(.medium))
                .monospacedDigit()
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
    }

    private var name: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(city.name).dockFont(.callout.weight(.semibold))
            Text(inDock ? String(localized: "In the Dock") + " · " + offsetText : offsetText)
                .dockFont(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var isDay: Bool {
        var there = Calendar(identifier: .gregorian)
        there.timeZone = city.zone
        return working.contains(there.component(.hour, from: now))
    }

    /// "−2h", "+12h · Tomorrow".
    private var offsetText: String {
        let diff = city.zone.secondsFromGMT(for: now) - TimeZone.current.secondsFromGMT(for: now)
        guard diff != 0 else { return String(localized: "Same time") }
        let number = (Double(abs(diff)) / 3600).formatted(.number.precision(.fractionLength(0...2)).locale(L10n.locale))
        var text = (diff < 0 ? "−" : "+") + number + "h"
        var here = Calendar(identifier: .gregorian)
        here.timeZone = .current
        var there = here
        there.timeZone = city.zone
        let a = here.dateComponents([.year, .month, .day], from: now)
        let b = there.dateComponents([.year, .month, .day], from: now)
        if a != b {
            // The time zones are less than a day apart: knowing the side is enough.
            text += " · " + (diff > 0 ? String(localized: "Tomorrow") : String(localized: "Yesterday"))
        }
        return text
    }
}

// MARK: Settings

struct ClockSettingsSection: View {
    @ObservedObject var store = ClockStore.shared

    var body: some View {
        Section("Clock panel") {
            Picker("Face", selection: $store.panelAnalog) {
                Text("Digital").tag(false)
                Text("Analog").tag(true)
            }
            .pickerStyle(.segmented)
            Picker("Dock face", selection: $store.style) {
                ForEach(ClockStyle.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("Time ruler", isOn: $store.showRuler)
            Toggle("Best common time", isOn: $store.showBestTime)
            Stepper(value: $store.workStart, in: 0...max(store.workEnd - 1, 0)) {
                LabeledContent("Work day starts", value: String(format: "%02d:00", store.workStart))
            }
            Stepper(value: $store.workEnd, in: min(store.workStart + 1, 24)...24) {
                LabeledContent("Work day ends", value: String(format: "%02d:00", store.workEnd))
            }
            Toggle("Timer and stopwatch tabs", isOn: $store.showTimerTabs)
        }
    }
}
