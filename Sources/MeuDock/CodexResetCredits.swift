import SwiftUI

// Card for the Codex reset credits, in the Limits tab of advanced mode (F10.10.4). Off by
// default: without the setting, `codex` isn't even called. Spending a credit asks for confirmation.

@MainActor
final class CodexResetStore: ObservableObject {
    static let shared = CodexResetStore()

    @Published var allowed: Bool {
        didSet {
            UserDefaults.standard.set(allowed, forKey: "codexResetAllowed")
            if !allowed { confirming = false; credits = nil; loadedAt = nil; message = nil; problem = nil }
        }
    }
    @Published private(set) var credits: CodexResetCredits?
    @Published private(set) var loading = false
    @Published private(set) var resetting = false
    @Published private(set) var confirming = false
    @Published private(set) var message: String?
    /// What went wrong on the last read: cleared when the next one succeeds.
    @Published private(set) var problem: String?
    private var loadedAt: Date?

    private init() {
        allowed = UserDefaults.standard.bool(forKey: "codexResetAllowed")
    }

    /// Attempt with unknown outcome: retrying with the same key (and the same credit) doesn't spend another.
    private var pending: [String: String]? {
        get { UserDefaults.standard.dictionary(forKey: "codexResetAttempt") as? [String: String] }
        set {
            if let newValue { UserDefaults.standard.set(newValue, forKey: "codexResetAttempt") }
            else { UserDefaults.standard.removeObject(forKey: "codexResetAttempt") }
        }
    }

    var canAsk: Bool { allowed && !resetting && !loading && ((credits?.available ?? 0) > 0 || pending != nil) }

    func load(force: Bool = false) {
        guard allowed, !loading, !resetting else { return }
        if !force, let loadedAt, Date().timeIntervalSince(loadedAt) < 300 { return }
        loading = true
        Task.detached(priority: .utility) {
            let result = Result { try CodexAppServer.read() }
            await MainActor.run {
                self.loading = false
                guard self.allowed else { return }
                self.loadedAt = Date()
                switch result {
                case .success(let value):
                    self.credits = value
                    self.problem = value == nil ? String(localized: "The account reported no reset credits.") : nil
                case .failure(let error):
                    self.credits = nil
                    self.problem = Self.text(error)
                }
            }
        }
    }

    func refresh() {
        message = nil
        load(force: true)
    }

    func ask() {
        guard canAsk else { return }
        message = nil
        confirming = true
    }

    func cancel() { confirming = false }

    /// Only valid after `ask`: there is no path that spends a credit without confirmation.
    func consume() {
        guard confirming, canAsk else { return }
        confirming = false
        resetting = true
        let attempt = pending ?? ["key": UUID().uuidString, "credit": credits?.next?.id ?? ""]
        // Written before sending: it holds even if the app crashes midway.
        pending = attempt
        let key = attempt["key"] ?? UUID().uuidString
        let credit = attempt["credit"].flatMap { $0.isEmpty ? nil : $0 }
        Task.detached(priority: .userInitiated) {
            let result = Result { try CodexAppServer.consume(creditID: credit, key: key) }
            await MainActor.run {
                self.resetting = false
                switch result {
                case .success(let outcome):
                    self.pending = nil
                    self.message = Self.text(outcome)
                    self.load(force: true)
                    AIUsageStore.shared.refresh()
                case .failure(let error):
                    // With no `codex` to call, nothing left this machine.
                    switch error as? CodexAppServerError {
                    case .blocked, .notInstalled:
                        self.pending = nil
                        self.message = Self.text(error)
                    default:
                        self.message = String(localized: "Couldn't reach Codex. Try again: no second credit is used.")
                    }
                }
            }
        }
    }

    nonisolated private static func text(_ outcome: CodexResetOutcome) -> String {
        switch outcome {
        case .reset: return String(localized: "Limits reset. One credit was used.")
        case .nothingToReset: return String(localized: "Nothing to reset right now. No credit was used.")
        case .noCredit: return String(localized: "No reset credits available.")
        case .alreadyRedeemed: return String(localized: "This reset had already been applied.")
        }
    }

    nonisolated private static func text(_ error: Error) -> String {
        switch error as? CodexAppServerError {
        case .blocked: return String(localized: "In test mode, the real Codex is never called.")
        case .notInstalled: return String(localized: "Install the Codex CLI and sign in.")
        default: return String(localized: "Couldn't reach Codex.")
        }
    }
}

struct CodexResetCreditsRow: View {
    @ObservedObject private var store = CodexResetStore.shared

    var body: some View {
        if store.allowed {
            VStack(alignment: .leading, spacing: 5) {
                Divider()
                HStack(alignment: .firstTextBaseline) {
                    Text("Reset credits").dockFont(.callout.weight(.medium))
                    Spacer()
                    if store.loading || store.resetting { ProgressView().controlSize(.small) }
                    if let credits = store.credits {
                        Text("Available: \(credits.available)").dockFont(.callout.weight(.semibold)).monospacedDigit()
                    }
                    Button { store.refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                        .help("Refresh")
                        .disabled(store.loading || store.resetting)
                }
                if let expires = store.credits?.next?.expiresAt {
                    Text("The next one expires on \(expires.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(L10n.locale))).")
                        .dockFont(.caption).foregroundStyle(.secondary)
                }
                if store.confirming {
                    Text("Use 1 credit to reset Codex's limits now? This can't be undone.")
                        .dockFont(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    // Cancel sits where the first button was: a double click doesn't confirm.
                    HStack {
                        Button("Cancel") { store.cancel() }
                        Spacer()
                        Button("Use 1 credit") { store.consume() }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                    }
                    .controlSize(.small)
                } else {
                    Button("Reset the limits now…") { store.ask() }
                        .controlSize(.small)
                        .disabled(!store.canAsk)
                }
                if let message = store.message ?? store.problem {
                    Text(message).dockFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .onAppear { store.load() }
            .onDisappear { store.cancel() }
        }
    }
}
