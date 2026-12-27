import AppKit
import SwiftUI

struct EmojiEntry: Identifiable, Hashable {
    let emoji: String
    /// Name in lowercase and without accents, for search.
    let name: String
    var id: String { emoji }
}

/// The system emojis, built from Unicode properties, with the name in the Mac's language.
enum EmojiCatalog {
    static let all: [EmojiEntry] = {
        let names = localizedNames()
        var result: [EmojiEntry] = []
        var seen = Set<String>()
        func add(_ emoji: String, _ fallback: String) {
            guard seen.insert(emoji).inserted else { return }
            let bare = String(String.UnicodeScalarView(emoji.unicodeScalars.filter { $0.value != 0xFE0F }))
            let name = names[emoji] ?? names[bare] ?? fallback
            result.append(EmojiEntry(emoji: emoji, name: fold(name)))
        }
        // Faces and gestures first, then people, animals, food, objects and symbols.
        let ranges: [ClosedRange<UInt32>] = [0x1F600...0x1F64F, 0x1F910...0x1F93F, 0x1F970...0x1F97F, 0x1FAE0...0x1FAFF,
                                              0x1F440...0x1F4FF, 0x1F300...0x1F43F, 0x1F950...0x1F96F, 0x1F980...0x1F9FF,
                                              0x1F500...0x1F5FF, 0x1F680...0x1F6FF, 0x1FA70...0x1FADF, 0x1F7E0...0x1F7F0,
                                              0x2600...0x27BF, 0x2300...0x23FF, 0x2B00...0x2BFF, 0x1F000...0x1F2FF]
        for range in ranges {
            for value in range {
                guard let scalar = Unicode.Scalar(value) else { continue }
                let properties = scalar.properties
                // Skin tones and lone regional indicators are not pickable emojis.
                guard properties.isEmoji, !(0x1F3FB...0x1F3FF).contains(value), !(0x1F1E6...0x1F1FF).contains(value) else { continue }
                add(properties.isEmojiPresentation ? String(scalar) : String(scalar) + "\u{FE0F}", properties.name ?? "")
            }
        }
        for region in Locale.Region.isoRegions where region.identifier.count == 2 {
            let letters = region.identifier.unicodeScalars.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 65) }
            let flag = String(String.UnicodeScalarView(letters))
            // Only the pairs the system draws as a flag have a name.
            guard names[flag] != nil else { continue }
            let country = Locale.current.localizedString(forRegionCode: region.identifier) ?? ""
            add(flag, "bandeira flag \(country)")
        }
        return result
    }()

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Names macOS itself uses (read from the system at runtime); without them, search stays in English.
    private static func localizedNames() -> [String: String] {
        let base = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/CoreEmoji.framework/Resources")
        let language = L10n.language == "en" ? "en" : "pt_BR"
        let url = base.appendingPathComponent("\(language).lproj/AppleName.strings")
        return NSDictionary(contentsOf: url) as? [String: String] ?? [:]
    }

    static func search(_ query: String) -> [EmojiEntry] {
        let words = fold(query).split(separator: " ")
        guard !words.isEmpty else { return all }
        return all.filter { entry in words.allSatisfy { entry.name.contains($0) } || entry.emoji == query }
    }

    /// A text of a single emoji (typed or pasted).
    static func isEmoji(_ text: String) -> Bool {
        guard text.count == 1, let first = text.unicodeScalars.first else { return false }
        return first.properties.isEmojiPresentation || (first.properties.isEmoji && text.unicodeScalars.count > 1)
    }
}

/// The emojis chosen for the widget face.
final class EmojiStore: ObservableObject {
    static let shared = EmojiStore()
    static let limit = 9
    static let initial = ["😀", "👍", "❤️", "🎉", "🔥", "✅", "🚀", "👀", "🙏"]
    @Published private(set) var chosen: [String]

    private init() {
        chosen = Array((UserDefaults.standard.stringArray(forKey: "emojiFace") ?? Self.initial).prefix(Self.limit))
    }

    /// Goes in at the start; with the face full, the last one leaves.
    func add(_ emoji: String) {
        guard !chosen.contains(emoji) else { return }
        chosen = Array(([emoji] + chosen).prefix(Self.limit))
        save()
    }

    func remove(_ emoji: String) {
        chosen.removeAll { $0 == emoji }
        save()
    }

    private func save() { UserDefaults.standard.set(chosen, forKey: "emojiFace") }
}

/// The chosen ones in two rows and the "+" (opens the panel). Clicking an emoji copies it.
struct EmojiFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = EmojiStore.shared

    var body: some View {
        WidgetCard(size: size) {
            Group {
                if vertical {
                    Text(store.chosen.first ?? "🙂").faceFont(size * 0.5)
                } else {
                    VStack(spacing: size * 0.04) {
                        ForEach(0..<2, id: \.self) { row in
                            HStack(spacing: size * 0.07) {
                                ForEach(0..<5, id: \.self) { column in
                                    cell(row * 5 + column)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private func cell(_ index: Int) -> some View {
        let side = size * 0.44
        if store.chosen.indices.contains(index) {
            Text(store.chosen[index])
                .faceFont(size * 0.33)
                .frame(width: side, height: side)
                .faceAction(.copyEmoji(store.chosen[index]))
        } else {
            // The "+" is not a face button: the click falls on the widget and opens the panel.
            Image(systemName: "plus")
                .font(.system(size: size * 0.2, weight: .semibold))
                .foregroundStyle(.secondary)
                .opacity(index == store.chosen.count ? 1 : 0)
                .frame(width: side, height: side)
        }
    }
}

struct EmojiPanel: View {
    @ObservedObject private var store = EmojiStore.shared
    @State private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        let results = EmojiCatalog.search(query)
        VStack(alignment: .leading, spacing: 8) {
            Text("Emoji").dockFont(.headline)
            TextField("Search for an emoji", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit {
                    // Return puts the typed or first found emoji in the widget, and copies it.
                    let typed = query.trimmingCharacters(in: .whitespaces)
                    guard let emoji = EmojiCatalog.isEmoji(typed) ? typed : (typed.isEmpty ? nil : results.first?.emoji) else { return }
                    store.add(emoji)
                    copy(emoji)
                    query = ""
                }
            if !store.chosen.isEmpty {
                Text("On the widget").dockFont(.caption).foregroundStyle(.secondary)
                HStack(spacing: 2) {
                    ForEach(store.chosen, id: \.self) { button($0, chosen: true) }
                }
            }
            Divider()
            if results.isEmpty {
                Text("No emoji with that name.").dockFont(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 216)
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 2), count: 9), spacing: 2) {
                        ForEach(results) { button($0.emoji, chosen: store.chosen.contains($0.emoji)) }
                    }
                }
                .frame(height: 216)
            }
            Text("Click copies. Right-click adds to the widget or removes.").dockFont(.caption).foregroundStyle(.secondary)
        }
        .frame(width: 322)
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private func button(_ emoji: String, chosen: Bool) -> some View {
        Button { copy(emoji) } label: {
            Text(emoji).dockFont(.system(size: 22)).frame(width: 34, height: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if chosen {
                Button("Remove from widget") { store.remove(emoji) }
            } else {
                Button("Add to widget") { store.add(emoji) }
            }
        }
    }

    private func copy(_ emoji: String) {
        CopyFeedback.copy(emoji, kind: .emoji, symbol: "face.smiling")
    }
}
