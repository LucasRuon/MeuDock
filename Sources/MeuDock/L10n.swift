import AppKit
import SwiftUI

/// English source strings are translated by `Resources/pt.lproj`.
/// macOS selects the interface language from system languages or the app's AppleLanguages override.
enum L10n {
    static let language = Bundle.main.preferredLocalizations.first?.hasPrefix("pt") == true ? "pt" : "en"
    static let isEnglish = language == "en"

    /// Map a saved language override to its picker row without accessing preferences.
    static func pickerTag(for languages: [String]?) -> String {
        // The first English or Portuguese entry is the one macOS picks; none means no row.
        guard let first = languages?.first(where: { $0.hasPrefix("en") || $0.hasPrefix("pt") }) else { return "" }
        return first.hasPrefix("en") ? "en" : "pt-BR"
    }

    /// For dates and numbers written in the interface: the user's region when its language is the
    /// interface's; otherwise, the language's default region.
    static let locale: Locale = {
        let code = language
        if Locale.current.language.languageCode?.identifier == code { return .current }
        return Locale(identifier: isEnglish ? "en_US" : "pt_BR")
    }()

    /// Language chosen only for MeuDock ("" = the system's).
    static var override: String {
        get {
            guard let id = Bundle.main.bundleIdentifier,
                  let list = UserDefaults.standard.persistentDomain(forName: id)?["AppleLanguages"] as? [String] else { return "" }
            return pickerTag(for: list)
        }
        set {
            if newValue.isEmpty { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
            else { UserDefaults.standard.set([newValue], forKey: "AppleLanguages") }
        }
    }

    /// The choice in effect in this run: read only once, before the picker changes it.
    static let overrideAtLaunch = override

    /// Closes and reopens: the language only takes effect from launch. `open` waits for the current
    /// process to exit, after giving back the Apple Dock.
    static func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "while kill -0 \"$0\" 2>/dev/null; do sleep 0.2; done; open \"$1\"",
                          String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        guard (try? task.run()) != nil else { return }
        NSApp.terminate(nil)
    }
}

struct LanguageSettingsSection: View {
    @State private var choice: String

    init() {
        _ = L10n.overrideAtLaunch
        _choice = State(initialValue: L10n.override)
    }

    var body: some View {
        Section("Language") {
            Picker("Interface language", selection: $choice) {
                Text("Same as system").tag("")
                Text(verbatim: "Português (Brasil)").tag("pt-BR")
                Text(verbatim: "English").tag("en")
            }
            .onChange(of: choice) { _, value in L10n.override = value }
            if choice != L10n.overrideAtLaunch {
                HStack {
                    Text("Applies after MeuDock reopens.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Reopen now") { L10n.relaunch() }
                }
            }
        }
    }
}
