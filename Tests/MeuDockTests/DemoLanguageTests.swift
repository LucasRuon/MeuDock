import Foundation
import Testing
@testable import MeuDock

private let repository = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// The test process has no translations in `Bundle.main`, so each language is loaded from `Resources`.
private func interface(_ language: String) throws -> Bundle {
    try #require(Bundle(url: repository.appendingPathComponent("Resources/\(language).lproj")))
}

/// Portuguese letters and words that must not appear in anything shown in English.
private func portuguese(in text: String) -> [String] {
    let pattern = PortugueseSamples.pattern
    let regex = try! NSRegularExpression(pattern: pattern)
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        .map { String(text[Range($0.range, in: text)!]) }
}

/// Every file below `folder`, by relative path.
private func contents(of folder: URL) throws -> [String: Data] {
    var files: [String: Data] = [:]
    for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
        var isDirectory: ObjCBool = false
        let file = folder.appendingPathComponent(path)
        FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory)
        if !isDirectory.boolValue { files[path] = try Data(contentsOf: file) }
    }
    return files
}

private let bundledExamples = repository.appendingPathComponent("Resources/WidgetExamples")

@MainActor
@Suite struct DemoLanguageTests {
    @Test("The About text says the project is independent")
    func about() throws {
        let english = AboutSettingsSection.about(bundle: try interface("en"))
        #expect(english == "An independent project inspired by dock apps for macOS, not affiliated with any of them. "
                + "Uses SwiftTerm (MIT), mediaremote-adapter (BSD-3), code adapted from Voulum (MIT) and OFL fonts; "
                + "their licenses ship inside the app.")
        let translated = AboutSettingsSection.about(bundle: try interface("pt"))
        #expect(translated != english)
        #expect(translated.hasPrefix(PortugueseSamples.aboutPrefix))
        for name in ["SwiftTerm (MIT)", "mediaremote-adapter (BSD-3)", "Voulum (MIT)", "OFL"] {
            #expect(translated.contains(name))
        }
        #expect(!translated.contains("Magic " + "Dock"))
    }

    @Test("Install examples copies the examples in the interface language")
    func examples() throws {
        let expected = [
            "en": (countdown: "Countdown", actions: "Repository Actions", dates: "en-US"),
            "pt": (countdown: PortugueseSamples.countdown, actions: PortugueseSamples.repositoryActions, dates: "pt-BR"),
        ]
        for (language, names) in expected {
            let folder = TestFolder()
            let destination = folder.url.appendingPathComponent("Widgets")
            CustomWidgetLibrary.installExamples(from: bundledExamples, into: destination, language: language)

            #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).sorted()
                    == ["contagem", "github-actions"])
            for (name, id, title) in [("contagem", "contagem", names.countdown),
                                      ("github-actions", "actions-do-repositorio", names.actions)] {
                let example = destination.appendingPathComponent(name)
                let manifest = object(try String(contentsOf: example.appendingPathComponent("widget.json"), encoding: .utf8))
                #expect(manifest["id"] as? String == id)
                #expect(manifest["name"] as? String == title)
                for key in ["entry", "panel", "command"] {
                    guard let file = manifest[key] as? String else { continue }
                    #expect(FileManager.default.fileExists(atPath: example.appendingPathComponent(file).path), "\(name): \(file)")
                }
                if manifest["command"] != nil {
                    let command = example.appendingPathComponent(manifest["command"] as! String)
                    #expect(FileManager.default.isExecutableFile(atPath: command.path))
                }
            }

            let files = try contents(of: destination).mapValues { String(decoding: $0, as: UTF8.self) }
            let dates = files.values.filter { $0.contains("toLocaleDateString(") }
            #expect(!dates.isEmpty)
            #expect(dates.allSatisfy { $0.contains("toLocaleDateString('\(names.dates)'") })
            // Every script a page loads was copied with it.
            for (path, text) in files where path.hasSuffix(".html") {
                for part in text.components(separatedBy: "<script src=\"").dropFirst() {
                    let script = String(part.prefix { $0 != "\"" })
                    let folderName = String(path.prefix { $0 != "/" })
                    #expect(files["\(folderName)/\(script)"] != nil, "\(path): \(script)")
                }
            }
            if language == "en" {
                for (path, text) in files {
                    // The ids stay as they were in both languages.
                    let shown = text.split(separator: "\n").filter { !$0.contains("\"id\":") }.joined(separator: "\n")
                    #expect(portuguese(in: shown) == [], "\(path)")
                }
            }
        }
    }

    @Test("Install examples leaves an existing example folder untouched")
    func existingExample() throws {
        for language in ["en", "pt"] {
            for (existing, missing) in [("contagem", "github-actions"), ("github-actions", "contagem")] {
                let folder = TestFolder()
                folder.write(["{ \"id\": \"mine\" }"], to: "\(existing)/widget.json")
                folder.write(["my notes"], to: "\(existing)/notes/mine.txt")
                let kept = folder.url.appendingPathComponent(existing)
                let before = try contents(of: kept)

                CustomWidgetLibrary.installExamples(from: bundledExamples, into: folder.url, language: language)

                #expect(try contents(of: kept) == before)
                #expect(try contents(of: folder.url.appendingPathComponent(missing))
                        == contents(of: bundledExamples.appendingPathComponent("\(language)/\(missing)")))
            }
        }
    }

    @Test("Sample data follows the interface language")
    func samples() throws {
        let english = try shown(in: interface("en"))
        let translated = try shown(in: interface("pt"))

        // What the demo showed before English became the source language.
        let before = PortugueseSamples.demoTexts
        // The same demo in English. People's names and real service addresses do not change.
        let after: [String: [String]] = [
            "calendar": ["Home", "Work",
                         "Product meeting", "Work", "Room 2", "Lunch with Ana", "Home", "Review MeuDock", "Work",
                         "Pedro's birthday", "Birthdays", "Dentist", "Home", "120 Augusta Street", "Planning", "Work",
                         "Movies", "Home", "Trip", "Home"],
            "meeting": ["Team daily", "Work", "https://meet.google.com/abc-defg-hij",
                        "Plan review with Ana", "Work", "https://example.zoom.us/j/123456789",
                        "Dentist", "Personal",
                        "1:1 with Bruno", "Work", "https://teams.microsoft.com/l/meetup-join/19%3ameeting/0?context=x"],
            "reminders": ["Reminders", "Groceries",
                          "Pay the electricity bill", "Reminders", "Call the accountant", "Reminders", "Buy coffee", "Groceries",
                          "Take the car in for service", "Reminders", "Read chapter 3", "Reminders", "From the Swift book"],
            "contacts": ["Ana Souza", "mobile", "home", "ana@example.com", "Bruno Lima", "mobile",
                         "Carla Mendes", "Mendes Studio", "home", "carla@example.com",
                         "Diego Rocha", "mobile", "home", "diego@example.com", "Eduarda Alves", "mobile",
                         "Felipe Nogueira", "mobile", "home", "felipe@example.com"],
            "mail": ["iCloud", "Work",
                     "Ana Souza <ana@example.com>", "Revised proposal for Thursday", "Work",
                     "GitHub <noreply@github.com>", "[MeuDock] PR opened: F5.3", "iCloud",
                     "Bank <alerts@bank.com>", "Your statement is ready", "iCloud",
                     "Bruno <bruno@example.com>", "Re: meeting time", "Work"],
            "github": ["example", "example/app", "example/site", "example/api",
                       "CI", "Fix email sign-in", "main", "CI", "New settings screen", "new-phase",
                       "Release", "v2.4.0", "main",
                       "Deploy", "Update the pricing page", "new-phase", "Deploy", "New photos", "main",
                       "Tests", "Query cache", "main", "Tests", "Per-client limit", "new-phase"],
            "ai": ["5 h session", "Week", "Week · Opus",
                   "From the last Codex use, 30 min ago.", "Week",
                   "Monthly plan", "US$ 5.40 of US$ 20.00",
                   "Premium requests", "24 of 300"],
            "agents": ["Add a search field to the sidebar", "Command", "Fix the footer",
                       "Done: the footer now sits flush at the bottom.",
                       "Which color for the main button?", "Color", "Blue", "The system accent color",
                       "Green", "Matches the logo"],
        ]
        #expect(Set(translated.keys) == Set(before.keys))
        #expect(Set(english.keys) == Set(before.keys))
        for (set, texts) in before {
            #expect(translated[set] == texts, "\(set)")
            #expect(english[set] == after[set], "\(set)")
            #expect(english[set]?.count == texts.count, "\(set)")
            #expect(english[set] != texts, "\(set)")
            for text in english[set] ?? [] {
                #expect(portuguese(in: text) == [], "\(set): \(text)")
            }
        }
        #expect(english["calendar"]?.contains("Product meeting") == true)
        // The agents' demo names no plan file and no phase number, in either language.
        for language in ["en", "pt"] {
            let agents = AgentStore.sampleData(bundle: try interface(language))
            let texts = agents.sessions.flatMap { [$0.project, $0.prompt, $0.tool, $0.detail].compactMap { $0 } }
                + agents.requests.map { "\($0.payload)" }
            #expect(texts.count == 10)
            for text in texts {
                #expect(text.range(of: #"(?i)plano?\.md|\bF[0-9]+|\b(phase|fase)\s+[0-9]"#, options: .regularExpression) == nil, "\(text)")
            }
        }
    }

    @Test("Demo mode shows sample agent sessions and starts no integration")
    func demoAgents() {
        // Each store has its own preferences, a fake for the real integrations (hook server, hooks,
        // ~/.codex) and a fake for the alert (sound, toast, notification).
        let defaults = TestDefaults()
        var integrations = 0
        var alerts: [AgentPrompt.Kind] = []
        func store() -> AgentStore {
            let store = AgentStore(defaults: defaults.store)
            store.requestAlert = { prompt, _ in alerts.append(prompt.kind) }
            return store
        }

        for value in ["1", ""] {
            let demo = store()
            demo.start(environment: ["MEUDOCK_DEBUG_SAMPLE": value], integrations: { integrations += 1 })
            #expect(demo.sessions.map(\.id).sorted() == ["sample-a", "sample-b", "sample-c"])
            #expect(demo.prompts.map(\.kind) == [.approval, .question])
            #expect(demo.prompts.allSatisfy { demo.canAnswer($0) })
            #expect(integrations == 0)
            #expect(alerts.isEmpty)
        }

        for environment in [[:], ["MEUDOCK_DEBUG": "1"]] {
            integrations = 0
            let normal = store()
            normal.start(environment: environment, integrations: { integrations += 1 })
            #expect(integrations == 1)
            #expect(normal.sessions.isEmpty)
            #expect(normal.prompts.isEmpty)
        }

        // The `agents-sample` debug notification still alerts.
        store().debugSample()
        #expect(alerts == [.approval, .question])
    }

    /// The texts of the eight demo sets, in the order the widgets hold them.
    private func shown(in bundle: Bundle) throws -> [String: [String]] {
        let now = Date()
        var sets: [String: [String]] = [:]

        sets["calendar"] = CalendarStore.sampleCalendars(bundle: bundle).map(\.title)
            + CalendarStore.makeSamples(bundle: bundle).flatMap { [$0.title, $0.calendar] + [$0.location].compactMap { $0 } }
        sets["meeting"] = MeetingStore.sampleMeetings(bundle: bundle)
            .flatMap { [$0.title, $0.calendar] + [$0.link?.absoluteString].compactMap { $0 } }
        sets["reminders"] = RemindersStore.sampleLists(bundle: bundle).map(\.title)
            + RemindersStore.makeSamples(bundle: bundle).flatMap { [$0.title, $0.list] + [$0.notes].compactMap { $0 } }
        sets["contacts"] = ContactsStore.makeSamples(bundle: bundle).flatMap { person in
            [person.name] + [person.organization].filter { !$0.isEmpty }
                + person.phones.map(\.label) + person.emails.flatMap { [$0.label, $0.value] }
        }
        let mail = MailUnreadStore.sampleData(bundle: bundle, now: now)
        sets["mail"] = mail.accounts.map(\.name) + mail.messages.flatMap { [$0.sender, $0.subject, $0.account] }
        let github = GitHubStore.sampleData(bundle: bundle)
        sets["github"] = [github.user] + github.repos + github.repos.flatMap { repo in
            (github.runs[repo]?.runs ?? []).flatMap { [$0.workflow, $0.title, $0.branch] }
        }
        let usage = AIUsageStore.sampleUsage(bundle: bundle, now: now)
        sets["ai"] = [AIProvider.claude, .codex, .cursor, .copilot].compactMap { usage[$0] }.flatMap { provider in
            [provider.note].compactMap { $0 } + provider.windows.flatMap { [$0.label] + [$0.detail].compactMap { $0 } }
        }
        let agents = AgentStore.sampleData(bundle: bundle, now: now)
        let working = agents.sessions[0], done = agents.sessions[1]
        let questions = try #require((agents.requests[1].payload["tool_input"] as? [String: Any])?["questions"] as? [[String: Any]])
        sets["agents"] = [working.prompt, working.tool, done.prompt, done.detail].compactMap { $0 }
            + questions.flatMap { question -> [String] in
                let options = question["options"] as? [[String: String]] ?? []
                return [question["question"] as? String, question["header"] as? String].compactMap { $0 }
                    + options.flatMap { [$0["label"], $0["description"]].compactMap { $0 } }
            }
        return sets
    }
}
