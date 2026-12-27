import AppKit
import EventKit
import SwiftUI

// MARK: Common EventKit

/// A single `EKEventStore` for calendar and reminders, and the permission state of each.
enum EventHub {
    static let store = EKEventStore()

    /// With `MEUDOCK_DEBUG_SAMPLE`, the widgets show sample data and don't touch EventKit
    /// (to check the look without asking for permission).
    static let sample = ProcessInfo.processInfo.environment["MEUDOCK_DEBUG_SAMPLE"] != nil

    enum Access { case unknown, granted, denied }

    static func access(for type: EKEntityType) -> Access {
        if sample { return .granted }
        switch EKEventStore.authorizationStatus(for: type) {
        case .notDetermined: return .unknown
        case .fullAccess, .authorized: return .granted
        default: return .denied
        }
    }

    static func request(_ type: EKEntityType, done: @escaping (Bool) -> Void) {
        guard access(for: type) == .unknown else { done(access(for: type) == .granted); return }
        // App without a Dock icon: the system prompt only shows up in front with the app active.
        NSApp.activate(ignoringOtherApps: true)
        let finish: (Bool, Error?) -> Void = { granted, _ in DispatchQueue.main.async { done(granted) } }
        if type == .event {
            store.requestFullAccessToEvents(completion: finish)
        } else {
            store.requestFullAccessToReminders(completion: finish)
        }
    }

    static func openPrivacySettings(_ type: EKEntityType) {
        let pane = type == .event ? "Privacy_Calendars" : "Privacy_Reminders"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) {
            NSWorkspace.shared.open(url)
        }
    }

    static func openApp(_ bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        WidgetPanelController.shared.close()
    }
}

/// Missing permission notice, used by both panels.
struct EventAccessPrompt: View {
    let type: EKEntityType
    let access: EventHub.Access
    let onAsk: () -> Void

    var body: some View {
        let what = type == .event ? String(localized: "Calendar") : String(localized: "Reminders")
        VStack(spacing: 10) {
            Image(systemName: type == .event ? "calendar.badge.exclamationmark" : "checklist")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            if access == .denied {
                Text("MeuDock doesn't have access to \(what).")
                    .dockFont(.headline)
                Text("Allow it in System Settings > Privacy & Security > \(what).")
                    .dockFont(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Open System Settings") { EventHub.openPrivacySettings(type) }
            } else {
                Text("Show \(type == .event ? String(localized: "your events") : String(localized: "your reminders")) here on the dock.")
                    .dockFont(.headline)
                    .multilineTextAlignment(.center)
                Button("Allow access to \(what)", action: onAsk)
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}

// MARK: Calendar model

/// Event ready to be shown (without holding the `EKEvent` in the views).
struct CalendarItem: Identifiable, Equatable {
    var id: String
    var title: String
    var start: Date
    var end: Date
    var allDay: Bool
    var color: Color
    var calendar: String
    var location: String?
    var editable: Bool
}

struct WritableCalendar: Identifiable, Hashable {
    var id: String
    var title: String
    var color: NSColor
}

/// Events from the Mac Calendar: visible month, chosen day, upcoming days and event creation.
final class CalendarStore: ObservableObject {
    static let shared = CalendarStore()

    @Published private(set) var access: EventHub.Access = .unknown
    /// First day of the month shown in the grid.
    @Published private(set) var month: Date
    @Published var selectedDay: Date { didSet { reloadDay() } }
    /// Grid days that have an event, by the `dayKey` key.
    @Published private(set) var eventDays: Set<Int> = []
    @Published private(set) var dayEvents: [CalendarItem] = []
    /// Events of the day after the chosen one (the panel shows both).
    @Published private(set) var followingEvents: [CalendarItem] = []
    /// Upcoming days after today (up to 7), only days that have events.
    @Published private(set) var upcoming: [(day: Date, events: [CalendarItem])] = []
    @Published private(set) var today: [CalendarItem] = []

    private var calendar: Calendar = { var local = Calendar.current; local.locale = L10n.locale; return local }()
    private var started = false
    private var samples: [CalendarItem] = []

    private init() {
        let now = Date()
        month = Calendar.current.dateInterval(of: .month, for: now)?.start ?? now
        selectedDay = Calendar.current.startOfDay(for: now)
    }

    /// Starts following Calendar (called when the face appears in the dock).
    func start() {
        access = EventHub.access(for: .event)
        guard !started else { return }
        started = true
        if EventHub.sample { samples = Self.makeSamples() }
        let center = NotificationCenter.default
        center.addObserver(forName: .EKEventStoreChanged, object: EventHub.store, queue: .main) { [weak self] _ in
            self?.reloadAll()
        }
        center.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.calendar = Calendar.current
            self.goToToday()
        }
        reloadAll()
    }

    func requestAccess() {
        EventHub.request(.event) { [weak self] _ in
            guard let self else { return }
            self.access = EventHub.access(for: .event)
            self.reloadAll()
        }
    }

    // MARK: Navigation

    func shiftMonth(_ step: Int) {
        guard let next = calendar.date(byAdding: .month, value: step, to: month) else { return }
        month = next
        reloadMonth()
    }

    /// Chooses `day` and takes the grid to its month.
    func show(_ day: Date) {
        month = calendar.dateInterval(of: .month, for: day)?.start ?? day
        selectedDay = calendar.startOfDay(for: day)
        reloadMonth()
    }

    func goToToday() {
        let now = Date()
        month = calendar.dateInterval(of: .month, for: now)?.start ?? now
        selectedDay = calendar.startOfDay(for: now)
        reloadAll()
    }

    /// 42 days (6 weeks) from the start of the week of day 1.
    var gridDays: [Date] {
        let weekday = calendar.component(.weekday, from: month)
        let lead = (weekday - calendar.firstWeekday + 7) % 7
        guard let first = calendar.date(byAdding: .day, value: -lead, to: month) else { return [] }
        return (0..<42).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }
    }

    var weekdaySymbols: [(symbol: String, weekend: Bool)] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols.enumerated()
            .map { (symbol: $0.element, weekend: $0.offset == 0 || $0.offset == 6) }
        let shift = calendar.firstWeekday - 1
        return Array(symbols[shift...] + symbols[..<shift])
    }

    /// The weeks of the visible month; the days of the neighboring months stay empty (nil).
    var monthCells: [Date?] {
        let cells = gridDays.map { isSameMonth($0) ? $0 : nil }
        let used = (cells.lastIndex { $0 != nil } ?? 0) / 7 + 1
        return Array(cells.prefix(used * 7))
    }

    func isWeekend(_ date: Date) -> Bool { calendar.isDateInWeekend(date) }
    func weekNumber(_ date: Date) -> Int { calendar.component(.weekOfYear, from: date) }
    func day(after date: Date) -> Date { calendar.date(byAdding: .day, value: 1, to: date) ?? date }

    func dayKey(_ date: Date) -> Int {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
    }

    func isSameMonth(_ date: Date) -> Bool { calendar.isDate(date, equalTo: month, toGranularity: .month) }
    func isToday(_ date: Date) -> Bool { calendar.isDateInToday(date) }
    func isSelected(_ date: Date) -> Bool { calendar.isDate(date, inSameDayAs: selectedDay) }

    /// Next event today that hasn't ended yet (for the face and the label).
    var nextEventToday: CalendarItem? {
        let now = Date()
        return today.first { !$0.allDay && $0.end > now } ?? today.first { $0.allDay }
    }

    /// The next events from `date` on: today's timed ones that haven't ended, the all-day ones and those
    /// of the upcoming days. A multi-day event is in each day's list and counts only once.
    func nextEvents(_ count: Int, at date: Date) -> [CalendarItem] {
        let timed = today.filter { !$0.allDay && $0.end > date }
        let allDay = today.filter(\.allDay)
        var seen = Set<String>()
        let all = (timed + allDay + upcoming.flatMap(\.events))
            // The start goes into the key: the repetitions of an event have the same identifier.
            .filter { seen.insert("\($0.id)|\($0.start.timeIntervalSince1970)").inserted }
        return Array(all.prefix(count))
    }

    // MARK: Reading

    private func events(from start: Date, to end: Date) -> [CalendarItem] {
        if EventHub.sample {
            return samples.filter { $0.end > start && $0.start < end }.sorted(by: Self.order)
        }
        guard access == .granted else { return [] }
        let predicate = EventHub.store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return EventHub.store.events(matching: predicate).map { event in
            CalendarItem(
                id: event.eventIdentifier ?? UUID().uuidString,
                title: event.title?.isEmpty == false ? event.title : String(localized: "Untitled"),
                start: event.startDate,
                end: event.endDate,
                allDay: event.isAllDay,
                color: Color(nsColor: event.calendar?.color ?? .systemBlue),
                calendar: event.calendar?.title ?? "",
                location: event.location?.isEmpty == false ? event.location : nil,
                editable: event.calendar?.allowsContentModifications ?? false
            )
        }
        .sorted(by: Self.order)
    }

    private static func order(_ a: CalendarItem, _ b: CalendarItem) -> Bool {
        if a.allDay != b.allDay { return a.allDay }
        return a.start < b.start
    }

    func reloadAll() {
        reloadMonth()
        reloadDay()
        reloadUpcoming()
    }

    private func reloadMonth() {
        let days = gridDays
        guard let first = days.first, let last = days.last,
              let end = calendar.date(byAdding: .day, value: 1, to: last) else { return }
        var marked: Set<Int> = []
        for event in events(from: first, to: end) {
            // A multi-day event marks all of them.
            var day = calendar.startOfDay(for: max(event.start, first))
            let stop = min(event.end, end)
            repeat {
                marked.insert(dayKey(day))
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            } while day < stop
        }
        eventDays = marked
    }

    private func reloadDay() {
        let start = calendar.startOfDay(for: selectedDay)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return }
        dayEvents = events(from: start, to: end)
        followingEvents = calendar.date(byAdding: .day, value: 1, to: end).map { events(from: end, to: $0) } ?? []
    }

    private func reloadUpcoming() {
        let start = calendar.startOfDay(for: Date())
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: start) else { return }
        today = events(from: start, to: tomorrow)
        var result: [(Date, [CalendarItem])] = []
        for offset in 1...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: start),
                  let next = calendar.date(byAdding: .day, value: 1, to: day) else { continue }
            let list = events(from: day, to: next)
            if !list.isEmpty { result.append((day, list)) }
        }
        upcoming = result
    }

    // MARK: Writing

    var writableCalendars: [WritableCalendar] {
        if EventHub.sample {
            return Self.sampleCalendars()
        }
        guard access == .granted else { return [] }
        return EventHub.store.calendars(for: .event)
            .filter(\.allowsContentModifications)
            .map { WritableCalendar(id: $0.calendarIdentifier, title: $0.title, color: $0.color) }
    }

    var defaultCalendarID: String? {
        if EventHub.sample { return "casa" }
        return EventHub.store.defaultCalendarForNewEvents?.calendarIdentifier ?? writableCalendars.first?.id
    }

    /// Creates the event; returns an error message if it failed.
    func createEvent(title: String, start: Date, minutes: Int?, calendarID: String?, location: String = "") -> String? {
        let place = location.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = title.trimmingCharacters(in: .whitespaces)
        let end = minutes.flatMap { calendar.date(byAdding: .minute, value: $0, to: start) }
            ?? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: start))!
        if EventHub.sample {
            let target = writableCalendars.first { $0.id == calendarID } ?? writableCalendars[0]
            samples.append(CalendarItem(id: UUID().uuidString, title: name, start: minutes == nil ? calendar.startOfDay(for: start) : start,
                                        end: end, allDay: minutes == nil, color: Color(nsColor: target.color),
                                        calendar: target.title, location: place.isEmpty ? nil : place, editable: true))
            reloadAll()
            return nil
        }
        let event = EKEvent(eventStore: EventHub.store)
        event.title = name
        event.isAllDay = minutes == nil
        event.startDate = minutes == nil ? calendar.startOfDay(for: start) : start
        event.endDate = end
        if !place.isEmpty {
            event.location = place
            // A link also goes in its own field, which Calendar shows as clickable.
            if let url = URL(string: place), url.scheme == "http" || url.scheme == "https" { event.url = url }
        }
        event.calendar = calendarID.flatMap { EventHub.store.calendar(withIdentifier: $0) } ?? EventHub.store.defaultCalendarForNewEvents
        guard event.calendar != nil else { return String(localized: "No calendar accepts new events. Add an account in System Settings.") }
        do {
            try EventHub.store.save(event, span: .thisEvent, commit: true)
        } catch {
            return String(localized: "Couldn't save the event.")
        }
        reloadAll()
        return nil
    }

    func delete(_ item: CalendarItem) {
        if EventHub.sample {
            samples.removeAll { $0.id == item.id }
            reloadAll()
            return
        }
        guard let event = EventHub.store.event(withIdentifier: item.id) else { return }
        try? EventHub.store.remove(event, span: .thisEvent, commit: true)
        reloadAll()
    }

    /// Opens the Calendar app (at the event, when the system accepts its address).
    func openInCalendar(_ item: CalendarItem? = nil) {
        if let item, !EventHub.sample,
           let event = EventHub.store.event(withIdentifier: item.id),
           let external = event.calendarItemExternalIdentifier?.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let url = URL(string: "ical://ekevent/\(external)?method=show&options=more"),
           NSWorkspace.shared.open(url) {
            WidgetPanelController.shared.close()
            return
        }
        EventHub.openApp("com.apple.iCal")
    }

    // MARK: Sample

    static func sampleCalendars(bundle: Bundle = .main) -> [WritableCalendar] {
        [WritableCalendar(id: "casa", title: String(localized: "Home", bundle: bundle), color: .systemBlue),
         WritableCalendar(id: "trabalho", title: String(localized: "Work", bundle: bundle), color: .systemOrange)]
    }

    static func makeSamples(bundle: Bundle = .main) -> [CalendarItem] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            cal.date(byAdding: .minute, value: day * 1440 + hour * 60 + minute, to: today)!
        }
        func item(_ title: String, _ start: Date, _ minutes: Int, _ color: NSColor, _ calendar: String, allDay: Bool = false, place: String? = nil) -> CalendarItem {
            CalendarItem(id: UUID().uuidString, title: title, start: start, end: start.addingTimeInterval(Double(minutes) * 60),
                         allDay: allDay, color: Color(nsColor: color), calendar: calendar, location: place, editable: true)
        }
        let home = String(localized: "Home", bundle: bundle), work = String(localized: "Work", bundle: bundle)
        return [
            item(String(localized: "Product meeting", bundle: bundle), at(0, 10), 60, .systemOrange, work, place: String(localized: "Room 2", bundle: bundle)),
            item(String(localized: "Lunch with Ana", bundle: bundle), at(0, 12, 30), 90, .systemBlue, home),
            item(String(localized: "Review MeuDock", bundle: bundle), at(0, 16), 45, .systemOrange, work),
            item(String(localized: "Pedro's birthday", bundle: bundle), at(1, 0), 1440, .systemPurple, String(localized: "Birthdays", bundle: bundle), allDay: true),
            item(String(localized: "Dentist", bundle: bundle), at(1, 9), 60, .systemBlue, home, place: String(localized: "120 Augusta Street", bundle: bundle)),
            item(String(localized: "Planning", bundle: bundle), at(3, 14), 120, .systemOrange, work),
            item(String(localized: "Movies", bundle: bundle), at(5, 20), 150, .systemBlue, home),
            item(String(localized: "Trip", bundle: bundle), at(9, 0), 3 * 1440, .systemGreen, home, allDay: true),
        ]
    }
}

// MARK: Face

/// Calendar face: calendar page with the weekday and the day of the month.
/// "Day and next": the day sheet and the next event. On a side dock, only the sheet.
struct CalendarFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = CalendarStore.shared

    var body: some View {
        TimelineView(.everyMinute) { context in
            let date = context.date
            WidgetCard(size: size) {
                if vertical {
                    sheet(date, side: size)
                } else {
                    HStack(spacing: size * 0.1) {
                        sheet(date, side: size * 0.82)
                            .clipShape(RoundedRectangle(cornerRadius: size * 0.13, style: .continuous))
                            .frame(width: size, height: size)
                        EventLine(event: store.nextEvents(1, at: date).first, access: store.access, size: size, date: date)
                    }
                    .padding(.trailing, size * 0.1)
                    .frame(width: size * DockWidgetKind.calendar.span, height: size)
                }
            }
        }
        .onAppear { store.start() }
    }

    private func sheet(_ date: Date, side: CGFloat) -> some View {
                VStack(spacing: 0) {
                    Text(date.formatted(.dateTime.weekday(.abbreviated)).replacingOccurrences(of: ".", with: "").uppercased())
                        .faceFont(side * 0.16, weight: .bold)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: max(side * 0.27, 11))
                        .background(Color.red)
                    Text("\(Calendar.current.component(.day, from: date))")
                        .faceFont(side * 0.42, weight: .medium, design: .rounded)
                        .foregroundStyle(.black.opacity(0.85))
                        .frame(maxHeight: .infinity)
                        .padding(.top, -side * 0.04)
                    if let next = store.nextEventToday, side >= 40 {
                        // Dot in the color of today's next event.
                        Circle().fill(next.color).frame(width: side * 0.09, height: side * 0.09)
                            .padding(.bottom, side * 0.07)
                    }
                }
                .frame(width: side, height: side)
                .background(Color.white)
    }
}

/// An event in two lines (title and when); without permission or event, says what happened.
struct EventLine: View {
    let event: CalendarItem?
    let access: EventHub.Access
    let size: CGFloat
    let date: Date
    var compact = false
    var showsSubtitle = true

    var body: some View {
        HStack(spacing: size * 0.08) {
            Capsule().fill(event?.color ?? Color.secondary.opacity(0.4)).frame(width: size * 0.05)
                .frame(height: size * (compact ? 0.32 : 0.46))
            VStack(alignment: .leading, spacing: 0) {
                Text(title).faceFont(size * (compact ? 0.16 : 0.19), weight: .semibold)
                if showsSubtitle {
                    // When tight, only the time ("Today, 14:30" becomes "14:30").
                    FaceFit(subtitle, subtitle.components(separatedBy: ", ").last ?? subtitle)
                        .faceFont(size * (compact ? 0.13 : 0.15), weight: .medium).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    private var title: String {
        guard access == .granted else { return String(localized: "Calendar") }
        return event?.title ?? String(localized: "Nothing scheduled")
    }

    private var subtitle: String {
        guard access == .granted else { return String(localized: "Click to allow") }
        guard let event else { return String(localized: "Next 7 days") }
        let day = Calendar.current.isDate(event.start, inSameDayAs: date) || event.start < date
            ? String(localized: "Today")
            : Calendar.current.isDateInTomorrow(event.start)
                ? String(localized: "Tomorrow")
                : event.start.formatted(Date.FormatStyle(locale: L10n.locale).weekday(.abbreviated).day())
                    .replacingOccurrences(of: ".", with: "")
        guard !event.allDay else { return String(localized: "\(day), all day") }
        let time = event.start.formatted(Date.FormatStyle(locale: L10n.locale).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        return "\(day), \(time)"
    }
}

/// "Date", "Week", "Up next" and "Next two".
struct CalendarStyleFace: View {
    let style: WidgetStyle
    let size: CGFloat
    let vertical: Bool
    @ObservedObject private var store = CalendarStore.shared

    var body: some View {
        TimelineView(.everyMinute) { context in content(context.date) }
            .onAppear { store.start() }
    }

    @ViewBuilder private func content(_ date: Date) -> some View {
        switch style {
        case .date:
            day(date, number: 0.44, weekdayTint: .red)
        case .week:
            if vertical { day(date, number: 0.44, weekdayTint: Color.dockAccent) } else { week(date) }
        case .upNext:
            if vertical { short(store.nextEvents(1, at: date).first, date) } else {
                EventLine(event: store.nextEvents(1, at: date).first, access: store.access, size: size, date: date)
                    .padding(.horizontal, size * 0.1)
            }
        default:
            let next = store.nextEvents(2, at: date)
            if vertical { short(next.first, date) } else {
                HStack(spacing: size * 0.1) {
                    day(date, number: 0.4, weekdayTint: .red).frame(width: size * 0.7)
                    VStack(spacing: size * 0.06) {
                        EventLine(event: next.first, access: store.access, size: size, date: date, compact: true,
                                  showsSubtitle: !FaceText.isCompact(size))
                        if next.count > 1 {
                            EventLine(event: next[1], access: store.access, size: size, date: date, compact: true,
                                      showsSubtitle: !FaceText.isCompact(size))
                        }
                    }
                }
                .padding(.horizontal, size * 0.08)
            }
        }
    }

    private func day(_ date: Date, number: CGFloat, weekdayTint: Color) -> some View {
        VStack(spacing: 0) {
            Text(date.formatted(Date.FormatStyle(locale: L10n.locale).weekday(.abbreviated)).replacingOccurrences(of: ".", with: "").uppercased())
                .faceFont(size * 0.16, weight: .bold)
                .foregroundStyle(weekdayTint)
            Text(verbatim: "\(Calendar.current.component(.day, from: date))")
                .faceFont(size * number, weight: .semibold, design: .rounded)
                .monospacedDigit()
        }
    }

    /// On a side dock: the event's day and time, or the symbol when there is no event.
    @ViewBuilder private func short(_ event: CalendarItem?, _ date: Date) -> some View {
        VStack(spacing: size * 0.04) {
            if let event {
                Capsule().fill(event.color).frame(width: size * 0.3, height: size * 0.05)
                let style = Date.FormatStyle(locale: L10n.locale)
                let other = !Calendar.current.isDate(event.start, inSameDayAs: date) && event.start > date
                let when = other ? event.start.formatted(style.weekday(.abbreviated)).replacingOccurrences(of: ".", with: "")
                    : event.allDay ? String(localized: "All day (short)", defaultValue: "All day")
                    : event.start.formatted(style.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                // When tight: "Day" only for all-day; a timed event keeps the full hour ("12h").
                FaceFit(when, other ? when
                        : event.allDay ? String(localized: "Day", comment: "All-day event, abbreviated")
                        : "\(Calendar.current.component(.hour, from: event.start))h")
                    .faceFont(size * 0.22, weight: .semibold, design: .rounded)
                    .monospacedDigit()
                Text(event.title).faceFont(size * 0.13, weight: .medium).foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Image(systemName: "calendar").font(.system(size: size * 0.4)).foregroundStyle(.secondary)
            }
        }
    }

    private func week(_ date: Date) -> some View {
        var calendar = Calendar.current
        calendar.locale = L10n.locale
        let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        return HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { offset in
                let day = calendar.date(byAdding: .day, value: offset, to: start) ?? date
                let today = calendar.isDate(day, inSameDayAs: date)
                VStack(spacing: size * 0.04) {
                    Text(symbols[calendar.component(.weekday, from: day) - 1])
                        .faceFont(size * 0.16, weight: .semibold)
                        .opacity(today ? 1 : 0.55)
                    Text(verbatim: "\(calendar.component(.day, from: day))")
                        .faceFont(size * 0.23, weight: .semibold, design: .rounded)
                        .monospacedDigit()
                }
                .foregroundStyle(today ? Color.white : Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: size * 0.72)
                .background(RoundedRectangle(cornerRadius: size * 0.14, style: .continuous).fill(today ? Color.dockAccent : .clear))
            }
        }
        .padding(.horizontal, size * 0.08)
    }
}

// MARK: Panel

/// Header of the chosen day, agenda on the left, month on the right; the new event is a card on top.
struct CalendarPanel: View {
    @ObservedObject private var store = CalendarStore.shared
    @State private var composing = false
    @State private var hovering = false

    static let size = CGSize(width: 528, height: 230)

    var body: some View {
        Group {
            if store.access == .granted {
                ZStack {
                    VStack(spacing: 8) {
                        header
                        HStack(alignment: .top, spacing: 24) {
                            CalendarAgenda(store: store)
                                .frame(width: 252)
                            CalendarMonthGrid(store: store)
                                .frame(width: 252)
                        }
                        .frame(height: 196, alignment: .top)
                    }
                    .opacity(composing ? 0 : 1)
                    .disabled(composing)
                    .accessibilityHidden(composing)
                    if composing {
                        CalendarComposer(store: store, day: store.selectedDay) { composing = false }
                    }
                }
                .frame(width: Self.size.width, height: Self.size.height)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
            } else {
                EventAccessPrompt(type: .event, access: store.access) { store.requestAccess() }
                    .frame(width: 320)
            }
        }
        .onAppear { store.start(); store.reloadAll() }
    }

    private var header: some View {
        let style = Date.FormatStyle(locale: L10n.locale)
        let day = store.selectedDay
        let thisYear = Calendar.current.isDate(store.month, equalTo: Date(), toGranularity: .year)
        let monthStyle = thisYear ? style.month(.abbreviated) : style.month(.abbreviated).year()
        return HStack(spacing: 6) {
            HStack(spacing: 6) {
                Text(day.formatted(style.weekday(.abbreviated)).uppercased()).foregroundStyle(.red)
                Text(verbatim: "\(Calendar.current.component(.day, from: day))")
                Text("W\(store.weekNumber(day))", comment: "Week number in the calendar header")
                    .foregroundStyle(Color.red.opacity(0.6))
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer()
            // The buttons only appear with the pointer over the panel (VoiceOver always reaches them).
            HStack(spacing: 6) {
                round("chevron.left", String(localized: "Previous month")) { store.shiftMonth(-1) }
                round("chevron.right", String(localized: "Next month")) { store.shiftMonth(1) }
                round("plus", String(localized: "New event")) { composing = true }
                    .disabled(store.writableCalendars.isEmpty)
                round("arrow.up.left.and.arrow.down.right", String(localized: "Open in Calendar")) { store.openInCalendar() }
            }
            .opacity(hovering ? 1 : 0)
            Button { store.goToToday() } label: {
                Text(store.month.formatted(monthStyle).uppercased()).foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .help("Today")
        }
        .dockFont(.system(size: 14, weight: .bold))
        .monospacedDigit()
        .frame(height: 26)
    }

    private func round(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.primary.opacity(0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

struct CalendarMonthGrid: View {
    @ObservedObject var store: CalendarStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
        LazyVGrid(columns: columns, spacing: 0) {
            ForEach(Array(store.weekdaySymbols.enumerated()), id: \.offset) { _, day in
                Text(day.symbol.uppercased())
                    .dockFont(.system(size: 11, weight: .semibold))
                    .foregroundStyle(day.weekend ? .tertiary : .secondary)
                    .frame(height: 22)
            }
            ForEach(Array(store.monthCells.enumerated()), id: \.offset) { _, day in
                if let day { cell(day) } else { Color.clear.frame(height: 29) }
            }
        }
    }

    private func cell(_ day: Date) -> some View {
        let today = store.isToday(day)
        let selected = !today && store.isSelected(day)
        let marked = !today && !selected && store.eventDays.contains(store.dayKey(day))
        return Button {
            store.selectedDay = day
        } label: {
            Text(verbatim: "\(Calendar.current.component(.day, from: day))")
                .dockFont(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(today ? Color.white
                    : selected ? (scheme == .dark ? Color.black : Color.white)
                    : store.isWeekend(day) ? Color.secondary : Color.primary)
                .frame(width: 26, height: 26)
                .background(Circle().fill(today ? Color.red : (selected ? Color.primary : .clear)))
                .overlay(alignment: .bottom) {
                    if marked { Circle().fill(Color.secondary).frame(width: 3, height: 3) }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 29)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(Date.FormatStyle(locale: L10n.locale).weekday(.wide).day().month(.wide)))
        .accessibilityValue(store.eventDays.contains(store.dayKey(day)) ? String(localized: "Has events") : "")
        .accessibilityAddTraits(store.isSelected(day) ? .isSelected : [])
    }
}

/// The events of the chosen day and, under the date, those of the next day.
struct CalendarAgenda: View {
    @ObservedObject var store: CalendarStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                if store.dayEvents.isEmpty {
                    Text(store.isToday(store.selectedDay) ? "Nothing today." : "Nothing on this day.")
                        .dockFont(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                }
                ForEach(store.dayEvents) { CalendarEventCard(store: store, item: $0) }
                if !store.followingEvents.isEmpty {
                    Text(store.day(after: store.selectedDay)
                        .formatted(Date.FormatStyle(locale: L10n.locale).weekday(.abbreviated).day().month(.abbreviated))
                        .uppercased())
                        .dockFont(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(store.followingEvents) { CalendarEventCard(store: store, item: $0) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        // Another chosen day starts from the top.
        .id(store.selectedDay)
    }
}

/// Card in the calendar color: side bar, title and time.
struct CalendarEventCard: View {
    @ObservedObject var store: CalendarStore
    let item: CalendarItem
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let past = !item.allDay && item.end < Date()
        // The calendar color, lightened in dark mode and darkened in light mode so the text reads well.
        let base = NSColor(item.color)
        let ink = Color(nsColor: base.blended(withFraction: scheme == .dark ? 0.45 : 0.55, of: scheme == .dark ? .white : .black) ?? base)
        HStack(spacing: 8) {
            Capsule().fill(item.color).frame(width: 3)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.title).dockFont(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(timeText).dockFont(.system(size: 11, weight: .semibold)).opacity(0.8).lineLimit(1)
            }
            .foregroundStyle(ink)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(item.color.opacity(0.18)))
        .opacity(past ? 0.7 : 1)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { store.openInCalendar(item) }
        .help(([item.calendar, item.location ?? ""].filter { !$0.isEmpty }
               + [String(localized: "Double-click to open in Calendar")]).joined(separator: "\n"))
        .accessibilityElement(children: .combine)
        .contextMenu {
            Button("Open in Calendar") { store.openInCalendar(item) }
            if item.editable {
                Divider()
                Button("Delete event", role: .destructive) { store.delete(item) }
            }
        }
    }

    private var timeText: String {
        if item.allDay { return String(localized: "All day") }
        let time = Date.FormatStyle.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        return item.start.formatted(time) + " – " + item.end.formatted(time)
    }
}

/// New event card, on top of the panel.
struct CalendarComposer: View {
    @ObservedObject var store: CalendarStore
    let onDone: () -> Void
    @State private var title = ""
    @State private var location = ""
    @State private var start: Date
    @State private var minutes: Int? = 30
    @State private var calendarID: String?
    @State private var failure: String?
    @FocusState private var focused: Bool

    static let durations: [Int?] = [15, 30, 45, 60, 90, 120, nil]

    init(store: CalendarStore, day: Date, onDone: @escaping () -> Void) {
        self.store = store
        self.onDone = onDone
        _start = State(initialValue: Self.suggestedStart(on: day))
        _calendarID = State(initialValue: store.defaultCalendarID)
    }

    /// Next half hour mark if the day is today; 9 a.m. on other days.
    static func suggestedStart(on day: Date) -> Date {
        let cal = Calendar.current
        if cal.isDateInToday(day) {
            let now = Date()
            let parts = cal.dateComponents([.hour, .minute], from: now)
            let hour = cal.date(bySettingHour: parts.hour ?? 0, minute: 0, second: 0, of: now) ?? now
            return cal.date(byAdding: .minute, value: (parts.minute ?? 0) < 30 ? 30 : 60, to: hour) ?? now
        }
        return cal.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
    }

    static func durationTitle(_ minutes: Int?) -> String {
        guard let minutes else { return String(localized: "All day") }
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60)"
    }

    var body: some View {
        VStack(spacing: 8) {
            header
            field { TextField("Title", text: $title).focused($focused) }
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.dockAccent, lineWidth: focused ? 2 : 0))
            field {
                Image(systemName: "link").foregroundStyle(.secondary)
                TextField("Location or link", text: $location)
            }
            HStack(spacing: 6) {
                DatePicker("Date and time", selection: $start,
                           displayedComponents: minutes == nil ? [.date] : [.date, .hourAndMinute])
                    .datePickerStyle(.field)
                    .labelsHidden()
                    .fixedSize()
                Spacer()
                durationMenu
                calendarMenu
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button(action: onDone) { wide(Text("Cancel"), fill: Color.primary.opacity(0.12)) }
                    .keyboardShortcut(.cancelAction)
                Button(action: save) {
                    wide(Text("Add"), fill: Color.dockAccent.opacity(canSave ? 1 : 0.2))
                        .foregroundStyle(canSave ? Color.white : Color.secondary)
                }
                .disabled(!canSave)
            }
            .buttonStyle(.plain)
            // The error sits in the gap above the buttons: on its own line it overflowed the card's height.
            .overlay(alignment: .top) {
                if let failure {
                    Text(failure).dockFont(.caption).foregroundStyle(.red).lineLimit(1).help(failure)
                        .offset(y: -15)
                }
            }
        }
        .dockFont(.system(size: 13, weight: .medium))
        .textFieldStyle(.plain)
        .onSubmit(save)
        .padding(12)
        .frame(width: 468, height: 216)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "calendar.badge.plus")
                .font(.system(size: 17))
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.1)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("New event").dockFont(.system(size: 14, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text(summary).dockFont(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).monospacedDigit()
            }
            .lineLimit(1)
            // The summary must not truncate the time: the shortcuts get what is left.
            .layoutPriority(1)
            Spacer(minLength: 0)
            dayChip(0, String(localized: "Today"))
            dayChip(1, String(localized: "Tomorrow"))
            dayChip(7, String(localized: "In 7 days"))
        }
    }

    /// "Thu, Dec 31 · 09:00 – 09:30".
    private var summary: String {
        let day = start.formatted(Date.FormatStyle(locale: L10n.locale).weekday(.abbreviated).day().month(.abbreviated))
        guard let minutes else { return day + " · " + String(localized: "All day") }
        let time = Date.FormatStyle.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        return day + " · " + start.formatted(time) + " – " + start.addingTimeInterval(Double(minutes) * 60).formatted(time)
    }

    private var durationMenu: some View {
        Menu {
            Picker("Duration", selection: $minutes) {
                ForEach(Self.durations, id: \.self) { Text(Self.durationTitle($0)).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            pill {
                Image(systemName: "clock")
                Text(Self.durationTitle(minutes))
            }
        }
        .modifier(PillMenu())
        .accessibilityLabel("Duration")
        .accessibilityValue(Self.durationTitle(minutes))
    }

    private var calendarMenu: some View {
        let current = store.writableCalendars.first { $0.id == calendarID }
        return Menu {
            Picker("Calendar", selection: $calendarID) {
                ForEach(store.writableCalendars) { cal in
                    Label {
                        Text(cal.title)
                    } icon: {
                        Image(nsImage: Self.dot(cal.color))
                    }
                    .tag(Optional(cal.id))
                }
            }
            .pickerStyle(.inline)
        } label: {
            pill {
                Circle().fill(Color(nsColor: current?.color ?? .systemGray)).frame(width: 9, height: 9)
                Text(current?.title ?? String(localized: "Calendar")).truncationMode(.tail).frame(maxWidth: 110)
            }
        }
        .modifier(PillMenu())
        .accessibilityLabel("Calendar")
        .accessibilityValue(current?.title ?? "")
    }

    private func pill(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 5) {
            content()
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Capsule().fill(Color.primary.opacity(0.1)))
        .contentShape(Capsule())
    }

    private func field(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 7, content: content)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.08)))
    }

    private func wide(_ label: Text, fill: Color) -> some View {
        label
            .dockFont(.system(size: 13, weight: .semibold))
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background(Capsule().fill(fill))
            .contentShape(Capsule())
    }

    /// Colored dot that the menu doesn't paint white (a non-template image).
    static func dot(_ color: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    private var canSave: Bool { !title.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Day shortcut, counted from today; the chosen time stays.
    private func dayChip(_ offset: Int, _ label: String) -> some View {
        let cal = Calendar.current
        let date = cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: Date())) ?? Date()
        let on = cal.isDate(date, inSameDayAs: start)
        return Button {
            let time = cal.dateComponents([.hour, .minute], from: start)
            start = cal.date(bySettingHour: time.hour ?? 9, minute: time.minute ?? 0, second: 0, of: date) ?? date
        } label: {
            Text(label)
                .dockFont(.system(size: 12, weight: .semibold))
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(Capsule().fill(on ? Color.dockAccent.opacity(0.25) : Color.primary.opacity(0.1)))
                .foregroundStyle(on ? Color.dockAccent : Color.primary)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func save() {
        guard canSave else { return }
        if let error = store.createEvent(title: title, start: start, minutes: minutes, calendarID: calendarID, location: location) {
            failure = error
            return
        }
        store.show(start)
        onDone()
    }
}

/// Menu that looks like a capsule (the default style discards the label's drawing).
private struct PillMenu: ViewModifier {
    func body(content: Content) -> some View {
        content
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
    }
}
