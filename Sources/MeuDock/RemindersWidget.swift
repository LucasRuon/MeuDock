import AppKit
import EventKit
import SwiftUI

/// Reminder ready to display.
struct ReminderRow: Identifiable, Equatable {
    var id: String
    var title: String
    var due: Date?
    /// The due date has a time (otherwise it is all day).
    var dueHasTime: Bool
    var list: String
    var color: Color
    var notes: String?

    var isOverdue: Bool {
        guard let due else { return false }
        if dueHasTime { return due < Date() }
        return due < Calendar.current.startOfDay(for: Date())
    }

    var isDueToday: Bool { due.map(Calendar.current.isDateInToday) ?? false }

    var dueText: String? {
        guard let due else { return nil }
        let cal = Calendar.current
        let day: String
        if cal.isDateInToday(due) { day = String(localized: "Today") }
        else if cal.isDateInTomorrow(due) { day = String(localized: "Tomorrow") }
        else if cal.isDateInYesterday(due) { day = String(localized: "Yesterday") }
        else { day = due.formatted(.dateTime.day().month(.abbreviated)) }
        guard dueHasTime else { return day }
        return day + ", " + due.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }
}

/// Due date chosen when creating a reminder.
enum ReminderDue: String, CaseIterable, Identifiable {
    case none, today, tomorrow
    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return String(localized: "No date")
        case .today: return String(localized: "Today")
        case .tomorrow: return String(localized: "Tomorrow")
        }
    }

    /// Date components (day only) for EventKit.
    var components: DateComponents? {
        let offset: Int
        switch self {
        case .none: return nil
        case .today: offset = 0
        case .tomorrow: offset = 1
        }
        let cal = Calendar.current
        guard let day = cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: Date())) else { return nil }
        return cal.dateComponents([.year, .month, .day], from: day)
    }
}

/// Pending reminders from the Reminders app: list, complete and create.
final class RemindersStore: ObservableObject {
    static let shared = RemindersStore()

    @Published private(set) var access: EventHub.Access = .unknown
    @Published private(set) var rows: [ReminderRow] = []
    /// Just checked off: they stay struck through for a moment before leaving the list.
    @Published private(set) var completing: Set<String> = []
    @Published private(set) var justAdded: String?
    @Published var failure: String?

    private var started = false
    private var samples: [ReminderRow] = []
    private var fetchID = 0

    /// Overdue and today's (the number on the face).
    var dueNow: Int { rows.filter { ($0.isOverdue || $0.isDueToday) && !completing.contains($0.id) }.count }
    var hasOverdue: Bool { rows.contains { $0.isOverdue && !completing.contains($0.id) } }

    func start() {
        access = EventHub.access(for: .reminder)
        guard !started else { return }
        started = true
        if EventHub.sample { samples = Self.makeSamples() }
        let center = NotificationCenter.default
        center.addObserver(forName: .EKEventStoreChanged, object: EventHub.store, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        center.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            self?.objectWillChange.send()
        }
        refresh()
    }

    func requestAccess() {
        EventHub.request(.reminder) { [weak self] _ in
            guard let self else { return }
            self.access = EventHub.access(for: .reminder)
            self.refresh()
        }
    }

    func refresh() {
        if EventHub.sample {
            rows = Self.sorted(samples)
            return
        }
        guard access == .granted else { rows = []; return }
        fetchID += 1
        let id = fetchID
        let predicate = EventHub.store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        EventHub.store.fetchReminders(matching: predicate) { [weak self] reminders in
            let found = (reminders ?? []).map(Self.row)
            DispatchQueue.main.async {
                guard let self, id == self.fetchID else { return }
                self.rows = Self.sorted(found)
            }
        }
    }

    private static func row(_ reminder: EKReminder) -> ReminderRow {
        let parts = reminder.dueDateComponents
        let hasTime = parts?.hour != nil
        return ReminderRow(
            id: reminder.calendarItemIdentifier,
            title: reminder.title?.isEmpty == false ? reminder.title : String(localized: "Untitled"),
            due: parts.flatMap { Calendar.current.date(from: $0) },
            dueHasTime: hasTime,
            list: reminder.calendar?.title ?? "",
            color: Color(nsColor: reminder.calendar?.color ?? .systemOrange),
            notes: reminder.notes?.isEmpty == false ? reminder.notes : nil
        )
    }

    /// Overdue and dated first, by due date; then the undated ones, by title.
    static func sorted(_ rows: [ReminderRow]) -> [ReminderRow] {
        rows.sorted { a, b in
            switch (a.due, b.due) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
        }
    }

    func complete(_ row: ReminderRow) {
        guard !completing.contains(row.id) else { return }
        completing.insert(row.id)
        if !EventHub.sample {
            guard let reminder = EventHub.store.calendarItem(withIdentifier: row.id) as? EKReminder else { return }
            reminder.isCompleted = true
            do {
                try EventHub.store.save(reminder, commit: true)
            } catch {
                completing.remove(row.id)
                failure = String(localized: "Couldn't complete the reminder.")
                return
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self else { return }
            self.samples.removeAll { $0.id == row.id }
            self.rows.removeAll { $0.id == row.id }
            self.completing.remove(row.id)
        }
    }

    var lists: [WritableCalendar] {
        if EventHub.sample {
            return Self.sampleLists()
        }
        guard access == .granted else { return [] }
        return EventHub.store.calendars(for: .reminder)
            .filter(\.allowsContentModifications)
            .map { WritableCalendar(id: $0.calendarIdentifier, title: $0.title, color: $0.color) }
    }

    var defaultListID: String? {
        if EventHub.sample { return "lembretes" }
        return EventHub.store.defaultCalendarForNewReminders()?.calendarIdentifier ?? lists.first?.id
    }

    @discardableResult
    func add(_ title: String, due: ReminderDue, listID: String?) -> Bool {
        let name = title.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return false }
        failure = nil
        if EventHub.sample {
            let list = lists.first { $0.id == listID } ?? lists[0]
            let row = ReminderRow(id: UUID().uuidString, title: name, due: due.components.flatMap { Calendar.current.date(from: $0) },
                                  dueHasTime: false, list: list.title, color: Color(nsColor: list.color), notes: nil)
            samples.append(row)
            justAdded = row.id
            refresh()
            return true
        }
        let reminder = EKReminder(eventStore: EventHub.store)
        reminder.title = name
        reminder.dueDateComponents = due.components
        reminder.calendar = listID.flatMap { EventHub.store.calendar(withIdentifier: $0) } ?? EventHub.store.defaultCalendarForNewReminders()
        guard reminder.calendar != nil else {
            failure = String(localized: "No list accepts new reminders.")
            return false
        }
        do {
            try EventHub.store.save(reminder, commit: true)
        } catch {
            failure = String(localized: "Couldn't save the reminder.")
            return false
        }
        justAdded = reminder.calendarItemIdentifier
        refresh()
        return true
    }

    static func sampleLists(bundle: Bundle = .main) -> [WritableCalendar] {
        [WritableCalendar(id: "lembretes", title: String(localized: "Reminders", bundle: bundle), color: .systemOrange),
         WritableCalendar(id: "mercado", title: String(localized: "Groceries", bundle: bundle), color: .systemGreen)]
    }

    static func makeSamples(bundle: Bundle = .main) -> [ReminderRow] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        func day(_ offset: Int, _ hour: Int? = nil) -> Date {
            let base = cal.date(byAdding: .day, value: offset, to: today)!
            return hour.flatMap { cal.date(bySettingHour: $0, minute: 0, second: 0, of: base) } ?? base
        }
        let orange = Color(nsColor: .systemOrange), green = Color(nsColor: .systemGreen)
        let reminders = String(localized: "Reminders", bundle: bundle)
        return [
            ReminderRow(id: "1", title: String(localized: "Pay the electricity bill", bundle: bundle), due: day(-1), dueHasTime: false, list: reminders, color: orange),
            ReminderRow(id: "2", title: String(localized: "Call the accountant", bundle: bundle), due: day(0, 15), dueHasTime: true, list: reminders, color: orange),
            ReminderRow(id: "3", title: String(localized: "Buy coffee", bundle: bundle), due: day(0), dueHasTime: false, list: String(localized: "Groceries", bundle: bundle), color: green),
            ReminderRow(id: "4", title: String(localized: "Take the car in for service", bundle: bundle), due: day(2), dueHasTime: false, list: reminders, color: orange),
            ReminderRow(id: "5", title: String(localized: "Read chapter 3", bundle: bundle), due: nil, dueHasTime: false, list: reminders, color: orange,
                        notes: String(localized: "From the Swift book", bundle: bundle)),
        ]
    }
}

// MARK: Face

/// Reminders face: how many are overdue or due today (orange when overdue), or a checkmark.
struct RemindersFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = RemindersStore.shared

    var body: some View {
        WidgetCard(size: size) {
            if vertical {
                square
            } else {
                // The overdue "timed" ones change on their own as time passes.
                TimelineView(.everyMinute) { _ in row }
            }
        }
        .onAppear { store.start() }
    }

    /// The next one to do and how many are for today.
    private var row: some View {
        let next = store.rows.first { !store.completing.contains($0.id) }
        return HStack(spacing: size * 0.14) {
            // The Portuguese label for "due today" at 9 pt needs a bit more than 0.7 of the icon.
            square.frame(width: FaceText.isCompact(size) ? size * 0.7 : max(size * 0.7, 46))
            VStack(alignment: .leading, spacing: 0) {
                Text(title(next))
                    .faceFont(size * 0.19, weight: .semibold)
                if let next, store.access == .granted {
                    Text(next.dueText ?? next.list)
                        .faceFont(size * 0.15, weight: .medium)
                        .foregroundStyle(next.isOverdue ? Color.orange : .secondary)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, size * 0.08)
        .frame(width: size * DockWidgetKind.reminders.span, height: size)
    }

    private func title(_ next: ReminderRow?) -> String {
        guard store.access == .granted else { return String(localized: "Reminders") }
        return next?.title ?? String(localized: "All clear.")
    }

    private var square: some View {
        VStack(spacing: size * 0.02) {
            if store.access != .granted {
                Image(systemName: "checklist")
                    .font(.system(size: size * 0.4))
                    .foregroundStyle(.secondary)
            } else if store.dueNow == 0 {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: size * 0.38))
                    .foregroundStyle(.green)
                if vertical {
                    FaceFit(store.rows.isEmpty ? String(localized: "all done") : String(localized: "\(store.rows.count) to do"),
                            "\(store.rows.count)")
                        .faceFont(size * 0.14, weight: .medium)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("\(store.dueNow)")
                    .faceFont(size * 0.42, weight: .semibold, design: .rounded)
                    .foregroundStyle(store.hasOverdue ? Color.orange : Color.primary)
                    .monospacedDigit()
                FaceFit(String(localized: "due today"), String(localized: "today"))
                    .faceFont(size * 0.14, weight: .medium)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .frame(width: size, height: size)
    }
}

// MARK: Panel

struct RemindersPanel: View {
    @ObservedObject private var store = RemindersStore.shared

    static let size = CGSize(width: 356, height: 444)

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                RemindersAppIcon(size: 24)
                PanelTitle(fallback: String(localized: "Reminders"))
                Spacer()
                PanelCloseButton()
            }
            if store.access == .granted {
                ReminderComposer(store: store)
                if let failure = store.failure {
                    Text(failure).dockFont(.caption).foregroundStyle(.red)
                }
                list.frame(maxHeight: .infinity)
                openButton
            } else {
                EventAccessPrompt(type: .reminder, access: store.access) { store.requestAccess() }
                    .frame(maxHeight: .infinity)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .onAppear { store.start(); store.refresh() }
    }

    @ViewBuilder private var list: some View {
        if store.rows.isEmpty {
            VStack(spacing: 10) {
                RemindersAppIcon(size: 40)
                Text("All clear.").dockFont(.headline).foregroundStyle(.secondary)
            }
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(store.rows) { row in
                            ReminderRowView(row: row, done: store.completing.contains(row.id)) { store.complete(row) }
                                .id(row.id)
                        }
                    }
                }
                .onChange(of: store.justAdded) { _, id in
                    guard let id else { return }
                    withAnimation { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
    }

    private var openButton: some View {
        Button {
            EventHub.openApp("com.apple.reminders")
            WidgetPanelController.shared.close()
        } label: {
            HStack(spacing: 8) {
                RemindersAppIcon(size: 18)
                Text("Open Reminders").dockFont(.system(size: 13, weight: .semibold))
                Spacer()
                Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The icon of this Mac's Reminders app.
struct RemindersAppIcon: View {
    let size: CGFloat
    private static let image = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.reminders")
        .map { NSWorkspace.shared.icon(forFile: $0.path) }

    var body: some View {
        Group {
            if let image = Self.image {
                Image(nsImage: image).resizable()
            } else {
                Image(systemName: "checklist").resizable().scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct ReminderRowView: View {
    let row: ReminderRow
    let done: Bool
    let onComplete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: onComplete) {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(done ? row.color : Color.secondary)
            }
            .buttonStyle(.plain)
            .help("Done")
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .dockFont(.callout)
                    .strikethrough(done)
                    .foregroundStyle(done ? .secondary : .primary)
                    .lineLimit(2)
                detail
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .animation(.easeOut(duration: 0.2), value: done)
    }

    private var detail: some View {
        HStack(spacing: 4) {
            if let due = row.dueText {
                Text(due).foregroundStyle(row.isOverdue ? Color.red : Color.secondary)
                Text("·").foregroundStyle(.tertiary)
            }
            Circle().fill(row.color).frame(width: 6, height: 6)
            Text(row.list).foregroundStyle(.secondary)
            if let notes = row.notes {
                Text("·").foregroundStyle(.tertiary)
                Text(notes).foregroundStyle(.tertiary)
            }
        }
        .dockFont(.caption)
        .lineLimit(1)
    }
}

/// New reminder field, with the three due dates in view and the list (when there is more than one).
struct ReminderComposer: View {
    @ObservedObject var store: RemindersStore
    @State private var title = ""
    @State private var due: ReminderDue = .none
    @State private var listID: String?
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("New reminder", text: $title)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit(save)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.08)))
                Button(action: save) {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .bold))
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.primary.opacity(0.1)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Add")
                .accessibilityLabel("Add")
            }
            HStack(spacing: 6) {
                ForEach(ReminderDue.allCases) { chip($0) }
                Spacer(minLength: 0)
                if store.lists.count > 1 { listMenu }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .onAppear {
            if listID == nil { listID = store.defaultListID }
            DispatchQueue.main.async { focused = true }
        }
    }

    private func chip(_ option: ReminderDue) -> some View {
        let on = option == due
        return Button { due = option } label: {
            Text(option.title)
                .dockFont(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 11)
                .frame(height: 26)
                .background(Capsule().fill(on ? Color.primary : Color.primary.opacity(0.1)))
                .foregroundStyle(on ? (scheme == .dark ? Color.black : Color.white) : Color.primary)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var listMenu: some View {
        let current = store.lists.first { $0.id == listID }
        return Menu {
            Picker("List", selection: $listID) {
                ForEach(store.lists) { Text($0.title).tag(Optional($0.id)) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 5) {
                Circle().fill(Color(nsColor: current?.color ?? .systemGray)).frame(width: 8, height: 8)
                Text(current?.title ?? String(localized: "List")).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            }
            .dockFont(.system(size: 12, weight: .medium))
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("List")
        .accessibilityValue(current?.title ?? "")
    }

    private func save() {
        if store.add(title, due: due, listID: listID) {
            title = ""
            due = .none
        }
    }
}
