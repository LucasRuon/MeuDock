import AppKit
import SwiftUI

// Unread email (F5.3): the Mail inbox count, per account, and the latest unread
// messages. Mail has no public API: reading is an AppleScript run by `osascript`, and only
// with Mail open (the widget never opens Mail on its own).

struct MailAccountCount: Identifiable, Equatable {
    var id: String { name }
    var name: String
    var unread: Int
}

struct MailMessageInfo: Identifiable, Equatable {
    var id: String
    var sender: String
    var subject: String
    var received: Date
    var account: String

    /// Sender name, without the address ("Ana <ana@x.com>" becomes "Ana").
    var senderName: String {
        if let open = sender.firstIndex(of: "<") {
            let name = sender[..<open].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if !name.isEmpty { return name }
            return sender[sender.index(after: open)...].trimmingCharacters(in: CharacterSet(charactersIn: "> "))
        }
        return sender
    }

    var url: URL? {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "<>/%"))
        guard let encoded = id.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "message://%3C\(encoded)%3E")
    }
}

@MainActor
final class MailUnreadStore: ObservableObject {
    static let shared = MailUnreadStore()
    nonisolated static let bundleID = "com.apple.mail"
    nonisolated static let sample = ProcessInfo.processInfo.environment["MEUDOCK_DEBUG_SAMPLE"] != nil

    enum Problem: Equatable { case notAllowed, failed(String) }

    @Published private(set) var mailRunning = false
    /// Unread in the unified inbox; nil until the first read.
    @Published private(set) var total: Int?
    @Published private(set) var accounts: [MailAccountCount] = []
    @Published private(set) var messages: [MailMessageInfo] = []
    @Published private(set) var problem: Problem?
    @Published private(set) var loading = false
    @Published private(set) var updated: Date?
    @Published var interval: Int {
        didSet { UserDefaults.standard.set(interval, forKey: "mailRefreshSeconds") }
    }
    @Published var showSenders: Bool {
        didSet { UserDefaults.standard.set(showSenders, forKey: "mailShowSenders") }
    }

    static let intervals = [30, 60, 120, 300]

    private var viewers = 0
    private var panelOpen = false
    private var timer: Timer?
    private var started = false
    private var running: Process?
    /// Last time a read finished, successfully or not: the interval counts from it,
    /// so a failure (no permission, slow Mail) doesn't become a new `osascript` every 10 s.
    private var lastAttempt: Date?

    private init() {
        let defaults = UserDefaults.standard
        let saved = defaults.integer(forKey: "mailRefreshSeconds")
        interval = Self.intervals.contains(saved) ? saved : 60
        showSenders = defaults.object(forKey: "mailShowSenders") as? Bool ?? true
    }

    func start() {
        guard !started else { return }
        started = true
        if Self.sample { loadSample(); return }
        mailRunning = Self.isMailRunning
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard Self.bundle(of: note) == Self.bundleID else { return }
            MainActor.assumeIsolated {
                self?.mailRunning = true
                // Mail takes a few seconds to open the accounts.
                // Without the widget on screen there is nothing to read (nor any reason to ask for Automation).
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    MainActor.assumeIsolated { if (self?.viewers ?? 0) > 0 { self?.refresh() } }
                }
            }
        }
        center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard Self.bundle(of: note) == Self.bundleID else { return }
            MainActor.assumeIsolated {
                self?.mailRunning = false
                self?.running?.terminate()
            }
        }
    }

    private nonisolated static func bundle(of note: Notification) -> String? {
        (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
    }

    static var isMailRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    // MARK: Who is looking

    func attach(panel: Bool = false) {
        start()
        viewers += 1
        if panel { panelOpen = true }
        if timer == nil {
            let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        if panel { refresh() } else { tick() }
    }

    func detach(panel: Bool = false) {
        viewers = max(0, viewers - 1)
        if panel { panelOpen = false }
        if viewers == 0 { timer?.invalidate(); timer = nil }
    }

    private func tick() {
        guard !Self.sample else { return }
        let age = lastAttempt.map { Date().timeIntervalSince($0) } ?? .infinity
        // With the panel open, the list keeps up more closely.
        if age >= Double(panelOpen ? min(interval, 30) : interval) { refresh() }
    }

    // MARK: Reading

    func refresh() {
        guard !Self.sample, !loading else { return }
        mailRunning = Self.isMailRunning
        guard mailRunning else { return }
        loading = true
        let withMessages = panelOpen || showSenders
        DispatchQueue.global(qos: .utility).async {
            let track: (Process) -> Void = { process in
                DispatchQueue.main.async { MainActor.assumeIsolated { self.running = process } }
            }
            // The first time, macOS asks whether MeuDock may control Mail: the timeout covers
            // the time to answer.
            let counts = Self.runOSAScript(Self.countScript, timeout: 60, started: track)
            var list: Result<String, MailScriptError>?
            if withMessages, case .success = counts {
                list = Self.runOSAScript(Self.messagesScript, timeout: 30, started: track)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.running = nil
                    self.loading = false
                    self.lastAttempt = Date()
                    self.apply(counts)
                    // The list is extra: if it fails, the count still holds.
                    if case .success(let output)? = list { self.messages = Self.parse(output).messages }
                }
            }
        }
    }

    private func apply(_ result: Result<String, MailScriptError>) {
        switch result {
        case .failure(.notAllowed):
            problem = .notAllowed
        case .failure(.notRunning):
            mailRunning = false
        case .failure(.other(let message)):
            // Mail closed in the middle of the read: not an error.
            if !Self.isMailRunning { mailRunning = false; return }
            problem = .failed(message)
        case .success(let output):
            let parsed = Self.parse(output)
            guard let count = parsed.total else { problem = .failed(String(localized: "Mail didn't return the count.")); return }
            problem = nil
            total = count
            accounts = parsed.accounts
            if count == 0 { messages = [] }
            updated = Date()
        }
    }

    func openMail() {
        EventHub.openApp(Self.bundleID)
    }

    func open(_ message: MailMessageInfo) {
        if let url = message.url { NSWorkspace.shared.open(url) }
        WidgetPanelController.shared.close()
    }

    static func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: AppleScript

    /// Separators that don't appear in subjects or senders.
    private static let field = "\u{1F}"
    private static let record = "\u{1E}"

    /// Total of the unified inbox and unread of each account's inbox. Fast even with
    /// thousands of messages: Mail already keeps the counts.
    static let countScript = """
        set fs to character id 31
        set rs to character id 30
        tell application id "\(bundleID)"
            set out to "T" & fs & (unread count of inbox)
            try
                repeat with box in (mailboxes of inbox)
                    try
                        set out to out & rs & "A" & fs & (name of account of box) & fs & (unread count of box)
                    end try
                end repeat
            end try
            return out
        end tell
        """

    /// The unread among the 40 newest messages of each account's inbox
    /// (sender, subject, age in seconds, Message-ID, account). Doesn't use `whose` on the whole
    /// inbox, which takes minutes on a mailbox with thousands of messages.
    static let messagesScript = """
        set fs to character id 31
        set rs to character id 30
        set nowDate to current date
        set out to ""
        tell application id "\(bundleID)"
            set boxes to {}
            try
                set boxes to mailboxes of inbox
            end try
            if (count of boxes) is 0 then set boxes to {inbox}
            repeat with box in boxes
                try
                    if (unread count of box) > 0 then
                        set accountName to ""
                        try
                            set accountName to name of account of box
                        end try
                        set total to count of messages of box
                        if total > 40 then set total to 40
                        repeat with i from 1 to total
                            try
                                set m to message i of box
                                if read status of m is false then
                                    set out to out & rs & "M" & fs & (sender of m) & fs & (subject of m) & fs & ((nowDate - (date received of m)) as integer) & fs & (message id of m) & fs & accountName
                                end if
                            end try
                        end repeat
                    end if
                end try
            end repeat
        end tell
        return out
        """

    struct Parsed {
        var total: Int?
        var accounts: [MailAccountCount] = []
        var messages: [MailMessageInfo] = []
    }

    static func parse(_ output: String, now: Date = Date()) -> Parsed {
        var parsed = Parsed()
        for line in output.trimmingCharacters(in: .newlines).components(separatedBy: record) {
            let parts = line.components(separatedBy: field)
            switch parts.first {
            case "T" where parts.count >= 2:
                parsed.total = Int(parts[1].trimmingCharacters(in: .whitespaces))
            case "A" where parts.count >= 3:
                guard let unread = Int(parts[2].trimmingCharacters(in: .whitespaces)) else { continue }
                // Two mailboxes of the same account (rare) add up.
                if let index = parsed.accounts.firstIndex(where: { $0.name == parts[1] }) {
                    parsed.accounts[index].unread += unread
                } else {
                    parsed.accounts.append(MailAccountCount(name: parts[1], unread: unread))
                }
            case "M" where parts.count >= 6:
                let age = Double(parts[3].trimmingCharacters(in: .whitespaces)) ?? 0
                let id = parts[4]
                guard !id.isEmpty, !parsed.messages.contains(where: { $0.id == id }) else { continue }
                let subject = parts[2].isEmpty ? String(localized: "(no subject)") : parts[2]
                parsed.messages.append(MailMessageInfo(id: id, sender: parts[1], subject: subject,
                                                       received: now.addingTimeInterval(-age), account: parts[5]))
            default:
                continue
            }
        }
        parsed.messages.sort { $0.received > $1.received }
        if parsed.messages.count > 8 { parsed.messages = Array(parsed.messages.prefix(8)) }
        return parsed
    }

    enum MailScriptError: Error { case notAllowed, notRunning, other(String) }

    /// Runs the AppleScript off the main thread, with a timeout: a busy Mail doesn't hang the app.
    nonisolated static func runOSAScript(_ source: String, timeout: TimeInterval,
                                         started: (Process) -> Void) -> Result<String, MailScriptError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do { try process.run() } catch { return .failure(.other(error.localizedDescription)) }
        started(process)
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        let output = out.fileHandleForReading.readDataToEndOfFile()
        let errors = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        let text = String(decoding: output, as: UTF8.self)
        let errorText = String(decoding: errors, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if process.terminationStatus == 0 { return .success(text) }
        // -1743: the user didn't let MeuDock control Mail; -600: Mail isn't open.
        if errorText.contains("-1743") { return .failure(.notAllowed) }
        if errorText.contains("-600") || errorText.contains("-609") { return .failure(.notRunning) }
        if process.terminationReason == .uncaughtSignal { return .failure(.other(String(localized: "Mail took too long to respond."))) }
        return .failure(.other(errorText.isEmpty ? String(localized: "Mail didn't respond.") : errorText))
    }

    // MARK: Sample

    private func loadSample() {
        let now = Date()
        mailRunning = true
        total = 7
        (accounts, messages) = Self.sampleData(now: now)
        updated = now
    }

    static func sampleData(bundle: Bundle = .main, now: Date) -> (accounts: [MailAccountCount], messages: [MailMessageInfo]) {
        let work = String(localized: "Work", bundle: bundle)
        let domain = String(localized: "example.com", bundle: bundle)
        return ([MailAccountCount(name: "iCloud", unread: 4), MailAccountCount(name: work, unread: 3)], [
            MailMessageInfo(id: "a@exemplo", sender: "Ana Souza <ana@\(domain)>", subject: String(localized: "Revised proposal for Thursday", bundle: bundle),
                            received: now.addingTimeInterval(-4 * 60), account: work),
            MailMessageInfo(id: "b@exemplo", sender: "GitHub <noreply@github.com>", subject: String(localized: "[MeuDock] PR opened: F5.3", bundle: bundle),
                            received: now.addingTimeInterval(-38 * 60), account: "iCloud"),
            MailMessageInfo(id: "c@exemplo", sender: String(localized: "Bank <alerts@bank.com>", bundle: bundle), subject: String(localized: "Your statement is ready", bundle: bundle),
                            received: now.addingTimeInterval(-3 * 3600), account: "iCloud"),
            MailMessageInfo(id: "d@exemplo", sender: "Bruno <bruno@\(domain)>", subject: String(localized: "Re: meeting time", bundle: bundle),
                            received: now.addingTimeInterval(-26 * 3600), account: work),
        ])
    }
}

enum MailFormat {
    static func count(_ value: Int) -> String { value > 999 ? "999+" : "\(value)" }

    static func age(_ date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return String(localized: "now") }
        if seconds < 3600 { return "\(Int(seconds / 60)) min" }
        if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if Calendar.current.isDateInYesterday(date) { return String(localized: "yesterday") }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}

// MARK: Face

/// Envelope with the unread count and, when horizontal, the last sender; dimmed with Mail closed.
struct MailUnreadFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = MailUnreadStore.shared

    var body: some View {
        WidgetCard(size: size) {
            HStack(spacing: size * 0.08) {
                envelope
                if !vertical {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(headline).faceFont(size * 0.19, weight: .semibold)
                        Text(detail).faceFont(size * 0.15, weight: .medium).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, vertical ? 0 : size * 0.08)
            .frame(width: vertical ? size : size * DockWidgetKind.mailUnread.span, height: size)
            .opacity(store.mailRunning ? 1 : 0.6)
        }
        .faceService(start: { store.attach() }, stop: { store.detach() })
    }

    private var headline: String {
        guard store.mailRunning, store.showSenders, hasUnread, let last = store.messages.first else { return String(localized: "Mail") }
        return last.senderName
    }

    private var detail: String {
        if !store.mailRunning { return String(localized: "Closed") }
        if store.problem == .notAllowed { return String(localized: "No permission") }
        if hasUnread, store.showSenders, let last = store.messages.first { return last.subject }
        guard let total = store.total else { return String(localized: "Reading…") }
        if total == 0 { return String(localized: "Nothing to read.") }
        return total == 1 ? String(localized: "1 unread") : String(localized: "\(total) unread")
    }

    private var envelope: some View {
            VStack(spacing: size * 0.02) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: hasUnread ? "envelope.fill" : "envelope")
                        .font(.system(size: size * 0.34))
                        .foregroundStyle(hasUnread ? Color.dockAccent : Color.secondary)
                        .padding(.top, size * 0.06)
                        .padding(.trailing, size * 0.08)
                    if store.problem == .notAllowed {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: size * 0.18))
                            .foregroundStyle(.orange)
                    }
                }
                FaceFit(label)
                    .faceFont(size * (hasUnread ? 0.2 : 0.14), weight: hasUnread ? .semibold : .medium, design: .rounded)
                    .monospacedDigit()
                    .foregroundStyle(hasUnread ? .primary : .secondary)
            }
            .frame(width: vertical ? size : max(size * 0.7, 28), height: size)
    }

    private var hasUnread: Bool { store.mailRunning && (store.total ?? 0) > 0 }

    private var label: String {
        if !store.mailRunning { return String(localized: "Mail") }
        if store.problem == .notAllowed { return String(localized: "Allow") }
        guard let total = store.total else { return "–" }
        return total == 0 ? String(localized: "All read") : MailFormat.count(total)
    }
}

// MARK: Panel

struct MailUnreadPanel: View {
    @ObservedObject private var store = MailUnreadStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "envelope.fill").foregroundStyle(Color.dockAccent)
                Text("Unread email").dockFont(.headline)
                Spacer()
                if store.loading { ProgressView().controlSize(.small) }
                Button { store.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Refresh")
                    .disabled(!store.mailRunning || store.loading)
            }
            if !store.mailRunning {
                closed
            } else if store.problem == .notAllowed {
                notAllowed
            } else {
                content
            }
            Divider()
            HStack {
                Button("Open Mail") { store.openMail() }
                Spacer()
                if let updated = store.updated, store.mailRunning {
                    Text("Read at \(updated.formatted(date: .omitted, time: .shortened))")
                        .dockFont(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 340)
        .onAppear { store.attach(panel: true) }
        .onDisappear { store.detach(panel: true) }
    }

    private var closed: some View {
        VStack(spacing: 8) {
            Image(systemName: "envelope.badge.shield.half.filled")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
            Text("Mail is closed.").dockFont(.headline)
            Text("The count comes back as soon as Mail opens; MeuDock doesn't open Mail by itself.")
                .dockFont(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private var notAllowed: some View {
        VStack(spacing: 8) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 28))
                .foregroundStyle(.orange)
            Text("MeuDock can't read Mail.").dockFont(.headline)
            Text("Allow it in System Settings > Privacy & Security > Automation > MeuDock > Mail.")
                .dockFont(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack {
                Button("Open System Settings") { MailUnreadStore.openAutomationSettings() }
                Button("Try again") { store.refresh() }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var content: some View {
        if case .failed(let message) = store.problem {
            Label(message, systemImage: "exclamationmark.triangle")
                .dockFont(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
        }
        if let total = store.total {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(MailFormat.count(total))
                    .dockFont(.system(size: 34, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(total == 1 ? String(localized: "unread in the inbox (one)", defaultValue: "unread in the inbox") : String(localized: "unread in the inbox"))
                    .foregroundStyle(.secondary)
            }
            if store.accounts.count > 1 {
                VStack(spacing: 4) {
                    ForEach(store.accounts) { account in
                        HStack {
                            Text(account.name).lineLimit(1)
                            Spacer()
                            Text("\(account.unread)")
                                .monospacedDigit()
                                .foregroundStyle(account.unread > 0 ? .primary : .secondary)
                        }
                        .dockFont(.callout)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
            }
            if total > 0 {
                if store.messages.isEmpty {
                    if store.loading {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Latest unread").dockFont(.caption).foregroundStyle(.secondary)
                        ForEach(store.messages) { message in
                            MailMessageRow(message: message, showAccount: store.accounts.count > 1) { store.open(message) }
                        }
                    }
                }
            } else {
                Label("Nothing to read.", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, minHeight: 60)
        }
    }
}

private struct MailMessageRow: View {
    let message: MailMessageInfo
    let showAccount: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Circle().fill(Color.dockAccent).frame(width: 7, height: 7).padding(.top, 5)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(message.senderName).dockFont(.callout.weight(.semibold)).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(MailFormat.age(message.received)).dockFont(.caption).foregroundStyle(.secondary)
                    }
                    Text(message.subject).dockFont(.callout).lineLimit(1).foregroundStyle(.secondary)
                    if showAccount, !message.account.isEmpty {
                        Text(message.account).dockFont(.caption2).foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(hovering ? 0.08 : 0)))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open in Mail")
    }
}

// MARK: Settings

struct MailSettingsSection: View {
    @ObservedObject private var store = MailUnreadStore.shared

    var body: some View {
        Section("Unread email") {
            Picker("Refresh every", selection: $store.interval) {
                ForEach(MailUnreadStore.intervals, id: \.self) { seconds in
                    Text(seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min").tag(seconds)
                }
            }
            Toggle("Also read sender and subject", isOn: $store.showSenders)
            Text("The count comes from Mail through AppleScript, only with Mail open; macOS asks once to let MeuDock control Mail. Without reading sender and subject, the list of latest unread only appears with the panel open.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
