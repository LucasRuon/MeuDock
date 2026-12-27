import AppKit
import Contacts
import os
import SwiftUI

// Contacts: favorite people from the Contacts app in the dock, with message, call, FaceTime and email.
// Favorites are stored by the contact identifier; name, photo and numbers always come from the
// Contacts app, so a change there shows up here.

/// A phone number or email with the Contacts label ("mobile", "home"...).
struct ContactHandle: Hashable {
    let label: String
    let value: String
}

/// Person ready to display.
struct ContactPerson: Identifiable, Equatable {
    let id: String
    let name: String
    let organization: String
    let phones: [ContactHandle]
    let emails: [ContactHandle]
    let image: Data?

    var firstName: String { name.split(separator: " ").first.map(String.init) ?? name }

    var initials: String {
        let parts = name.split(separator: " ").filter { $0.first?.isLetter == true }
        let letters = [parts.first, parts.count > 1 ? parts.last : nil].compactMap { $0?.first }
        return letters.isEmpty ? "?" : String(letters).uppercased()
    }

    /// Phone most likely to have iMessage/FaceTime: the mobile, otherwise the first.
    var mainPhone: ContactHandle? {
        phones.first { $0.label.localizedCaseInsensitiveContains("cel") || $0.label.localizedCaseInsensitiveContains("mobile")
            || $0.label.localizedCaseInsensitiveContains("iphone") } ?? phones.first
    }

    /// For message and FaceTime: the mobile, otherwise the email.
    var messageHandle: String? { mainPhone.map { Self.dialable($0.value) } ?? emails.first?.value }

    var detail: String {
        if let phone = mainPhone { return phone.value }
        if let email = emails.first { return email.value }
        return organization
    }

    static func dialable(_ phone: String) -> String {
        phone.filter { $0.isNumber || $0 == "+" }
    }
}

/// Actions on a person (message, call, FaceTime, email).
enum ContactAction: String, CaseIterable, Identifiable {
    case message, call, facetime, mail
    var id: String { rawValue }

    var title: String {
        switch self {
        case .message: return String(localized: "Message")
        case .call: return String(localized: "Call")
        case .facetime: return "FaceTime"
        case .mail: return "E-mail"
        }
    }

    var symbol: String {
        switch self {
        case .message: return "message.fill"
        case .call: return "phone.fill"
        case .facetime: return "video.fill"
        case .mail: return "envelope.fill"
        }
    }

    var tint: Color {
        switch self {
        case .message, .call, .facetime: return .green
        case .mail: return .blue
        }
    }

    /// Address that macOS opens in the right app (Messages, FaceTime, default email app).
    func url(for person: ContactPerson, handle: String? = nil) -> URL? {
        let value: String?
        switch self {
        case .message, .facetime: value = handle ?? person.messageHandle
        case .call: value = handle ?? person.mainPhone.map { ContactPerson.dialable($0.value) }
        case .mail: value = handle ?? person.emails.first?.value
        }
        guard let value, !value.isEmpty else { return nil }
        let encoded = value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value
        switch self {
        case .message: return URL(string: "imessage:" + encoded)
        case .call: return URL(string: "tel:" + encoded)
        case .facetime: return URL(string: "facetime:" + encoded)
        case .mail: return URL(string: "mailto:" + encoded)
        }
    }

    /// Phone numbers or emails that work for the action (to choose when there is more than one).
    func handles(of person: ContactPerson) -> [ContactHandle] {
        switch self {
        case .message, .facetime: return person.phones.map { ContactHandle(label: $0.label, value: ContactPerson.dialable($0.value)) } + person.emails
        case .call: return person.phones.map { ContactHandle(label: $0.label, value: ContactPerson.dialable($0.value)) }
        case .mail: return person.emails
        }
    }
}

final class ContactsStore: ObservableObject {
    static let shared = ContactsStore()

    enum Access { case unknown, granted, denied }

    @Published private(set) var access: Access = .unknown
    @Published private(set) var favorites: [ContactPerson] = []
    @Published private(set) var results: [ContactPerson] = []
    @Published private(set) var searching = false
    /// The people of the "Contact" faces, by identifier.
    @Published private(set) var chosen: [String: ContactPerson] = [:]
    /// The person of each copy of the "Contact" face, by widget id.
    @Published private var widgetContacts: [String: String] = [:]

    static let maxFavorites = 12

    private let store = CNContactStore()
    private let queue = DispatchQueue(label: "MeuDock.contacts", qos: .userInitiated)
    private var started = false
    private var searchID = 0
    /// Last search requested, also read off the main queue to drop searches already stale.
    private let latestSearch = OSAllocatedUnfairLock(initialState: 0)
    private var lastQuery = ""
    private var samples: [ContactPerson] = []

    /// With `MEUDOCK_DEBUG_SAMPLE`, sample people and nothing from the Contacts app.
    private var sample: Bool { EventHub.sample }

    private(set) var favoriteIDs: [String] {
        get { UserDefaults.standard.stringArray(forKey: sample ? "contactFavoritesSample" : "contactFavorites") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: sample ? "contactFavoritesSample" : "contactFavorites") }
    }

    private static var keys: [CNKeyDescriptor] {
        [CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
         CNContactOrganizationNameKey as CNKeyDescriptor, CNContactPhoneNumbersKey as CNKeyDescriptor,
         CNContactEmailAddressesKey as CNKeyDescriptor, CNContactThumbnailImageDataKey as CNKeyDescriptor,
         CNContactImageDataAvailableKey as CNKeyDescriptor, CNContactTypeKey as CNKeyDescriptor]
    }

    func start() {
        refreshAccess()
        guard !started else { return }
        started = true
        widgetContacts = UserDefaults.standard.dictionary(forKey: choicesKey) as? [String: String] ?? [:]
        if sample { samples = Self.makeSamples() }
        NotificationCenter.default.addObserver(forName: .CNContactStoreDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.loadFavorites()
            if let self, !self.lastQuery.isEmpty { self.search(self.lastQuery) }
        }
        loadFavorites()
    }

    func refreshAccess() {
        if sample { access = .granted; return }
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .notDetermined: access = .unknown
        case .denied, .restricted: access = .denied
        default: access = .granted // .authorized and .limited
        }
    }

    func requestAccess() {
        refreshAccess()
        guard access == .unknown else { loadFavorites(); return }
        NSApp.activate(ignoringOtherApps: true)
        store.requestAccess(for: .contacts) { _, _ in
            DispatchQueue.main.async {
                self.refreshAccess()
                self.loadFavorites()
            }
        }
    }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts") {
            NSWorkspace.shared.open(url)
        }
        WidgetPanelController.shared.close()
    }

    func loadFavorites() {
        let ids = favoriteIDs
        let wanted = Array(Set(ids + widgetContacts.values))
        if sample {
            apply(samples.filter { wanted.contains($0.id) }, favoriteOrder: ids)
            return
        }
        guard access == .granted, !wanted.isEmpty else { favorites = []; chosen = [:]; return }
        queue.async {
            let predicate = CNContact.predicateForContacts(withIdentifiers: wanted)
            let found: [CNContact]?
            do { found = try self.store.unifiedContacts(matching: predicate, keysToFetch: Self.keys) } catch { found = nil }
            let people = (found ?? []).map(Self.person)
            DispatchQueue.main.async {
                // The list as of now, not as of when the read started; whoever was marked in the meantime
                // did not come in the query and stays visible.
                self.apply(people + self.favorites.filter { !ids.contains($0.id) }, favoriteOrder: self.favoriteIDs)
                // If the query succeeded, whoever disappeared from Contacts also leaves the stored favorites
                // (otherwise they would take up a slot). Whoever was marked after the query wasn't in it and stays.
                if found != nil {
                    let kept = self.favoriteIDs.filter { id in !ids.contains(id) || people.contains { $0.id == id } }
                    if kept != self.favoriteIDs { self.favoriteIDs = kept }
                }
            }
        }
    }

    private func apply(_ people: [ContactPerson], favoriteOrder ids: [String]) {
        // In the order they were marked; whoever disappeared from Contacts leaves the list.
        favorites = ids.compactMap { id in people.first { $0.id == id } }
        let mine = Set(widgetContacts.values)
        chosen = Dictionary(people.filter { mine.contains($0.id) }.map { ($0.id, $0) }) { a, _ in a }
    }

    // MARK: Person of a copy

    private var choicesKey: String { sample ? "contactWidgetChoicesSample" : "contactWidgetChoices" }

    func person(for widget: DockWidget) -> ContactPerson? { widgetContacts[widget.id].flatMap { chosen[$0] } }

    /// Who appears on a face: a favorite or the person of a copy of the "Contact" widget.
    func person(id: String) -> ContactPerson? { favorites.first { $0.id == id } ?? chosen[id] }

    /// Opens the message ready in Messages; the user is the one who sends it.
    func send(_ files: [URL], to person: ContactPerson) {
        let environment = ProcessInfo.processInfo.environment
        if environment["MEUDOCK_DEBUG"] != nil, environment["MEUDOCK_DEBUG_SHARE"] != nil {
            NSLog("MeuDock: send %@ to %@", files.map(\.lastPathComponent).joined(separator: ", "), person.name)
            return
        }
        guard let handle = person.messageHandle, let service = NSSharingService(named: .composeMessage) else { return NSSound.beep() }
        service.recipients = [handle]
        guard service.canPerform(withItems: files) else { return NSSound.beep() }
        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: files)
    }

    func setPerson(_ person: ContactPerson?, for widget: DockWidget) {
        start()
        widgetContacts[widget.id] = person?.id
        UserDefaults.standard.set(widgetContacts, forKey: choicesKey)
        if let person { chosen[person.id] = person }
    }

    func copyChoice(from old: DockWidget, to new: DockWidget) {
        start()
        // With no person on the original, the copy gets none too: the number may be that of an already
        // removed copy.
        widgetContacts[new.id] = widgetContacts[old.id]
        UserDefaults.standard.set(widgetContacts, forKey: choicesKey)
    }

    func isFavorite(_ person: ContactPerson) -> Bool { favoriteIDs.contains(person.id) }

    func toggleFavorite(_ person: ContactPerson) {
        var ids = favoriteIDs
        if let index = ids.firstIndex(of: person.id) {
            ids.remove(at: index)
            favorites.removeAll { $0.id == person.id }
        } else {
            guard ids.count < Self.maxFavorites else { return }
            ids.append(person.id)
            favorites.append(person)
        }
        favoriteIDs = ids
    }

    /// Changes the position of a favorite (−1 to the left, +1 to the right).
    func moveFavorite(_ person: ContactPerson, by offset: Int) {
        // Swaps with the visible neighbor, and the same two identifiers in the stored list.
        guard let a = favorites.firstIndex(where: { $0.id == person.id }) else { return }
        let b = min(max(a + offset, 0), favorites.count - 1)
        guard a != b else { return }
        let other = favorites[b].id
        var ids = favoriteIDs
        if let i = ids.firstIndex(of: person.id), let j = ids.firstIndex(of: other) { ids.swapAt(i, j) }
        favoriteIDs = ids
        favorites.swapAt(a, b)
    }

    /// Searches by name, company, email or number (ignoring accents and case), up to 30 people.
    func search(_ text: String) {
        let query = text.trimmingCharacters(in: .whitespaces)
        lastQuery = query
        searchID += 1
        let id = searchID
        latestSearch.withLock { $0 = id }
        guard !query.isEmpty else { results = []; searching = false; return }
        if sample {
            results = samples.filter { Self.matches($0, Self.fold(query)) }
            return
        }
        guard access == .granted else { results = []; return }
        searching = true
        queue.async {
            let needle = Self.fold(query)
            var found: [ContactPerson] = []
            let request = CNContactFetchRequest(keysToFetch: Self.keys)
            request.sortOrder = .userDefault
            try? self.store.enumerateContacts(with: request) { contact, stop in
                // Another letter was typed: this scan is no longer useful.
                if self.latestSearch.withLock({ $0 }) != id { stop.pointee = true; return }
                let person = Self.person(contact)
                if Self.matches(person, needle) { found.append(person) }
                if found.count >= 30 { stop.pointee = true }
            }
            DispatchQueue.main.async {
                guard id == self.searchID else { return }
                self.results = found
                self.searching = false
            }
        }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func matches(_ person: ContactPerson, _ needle: String) -> Bool {
        let words = needle.split(separator: " ").map(String.init)
        let haystack = fold([person.name, person.organization].joined(separator: " ")
            + " " + person.emails.map(\.value).joined(separator: " "))
        if words.allSatisfy({ haystack.contains($0) }) { return true }
        let digits = needle.filter(\.isNumber)
        guard digits.count >= 3 else { return false }
        return person.phones.contains { $0.value.filter(\.isNumber).contains(digits) }
    }

    private static func person(_ contact: CNContact) -> ContactPerson {
        let formatted = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
        let name = formatted.isEmpty ? (contact.organizationName.isEmpty ? String(localized: "No name") : contact.organizationName) : formatted
        func label(_ raw: String?) -> String {
            guard let raw else { return "" }
            return CNLabeledValue<NSString>.localizedString(forLabel: raw)
        }
        return ContactPerson(
            id: contact.identifier,
            name: name,
            organization: contact.organizationName,
            phones: contact.phoneNumbers.map { ContactHandle(label: label($0.label), value: $0.value.stringValue) },
            emails: contact.emailAddresses.map { ContactHandle(label: label($0.label), value: $0.value as String) },
            image: contact.imageDataAvailable ? contact.thumbnailImageData : nil
        )
    }

    // MARK: Actions

    func perform(_ action: ContactAction, on person: ContactPerson, handle: String? = nil) {
        guard let url = action.url(for: person, handle: handle) else { return }
        WidgetPanelController.shared.close()
        if sample {
            NSLog("MeuDock contacts (sample): %@", url.absoluteString)
            return
        }
        NSWorkspace.shared.open(url)
    }

    func openInContacts(_ person: ContactPerson) {
        WidgetPanelController.shared.close()
        if let url = URL(string: "addressbook://" + person.id), !sample {
            NSWorkspace.shared.open(url)
        } else {
            EventHub.openApp("com.apple.AddressBook")
        }
    }

    func openContactsApp() { EventHub.openApp("com.apple.AddressBook") }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func makeSamples(bundle: Bundle = .main) -> [ContactPerson] {
        let mobile = String(localized: "mobile", bundle: bundle)
        let home = String(localized: "home", bundle: bundle)
        let domain = String(localized: "example.com", bundle: bundle)
        func p(_ id: String, _ name: String, _ phone: String?, _ user: String?, org: String = "") -> ContactPerson {
            ContactPerson(id: id, name: name, organization: org,
                          phones: phone.map { [ContactHandle(label: mobile, value: $0)] } ?? [],
                          emails: user.map { [ContactHandle(label: home, value: "\($0)@\(domain)")] } ?? [], image: nil)
        }
        return [
            p("s1", "Ana Souza", "+55 11 98765-4321", "ana"),
            p("s2", "Bruno Lima", "+55 21 99876-5432", nil),
            p("s3", "Carla Mendes", nil, "carla", org: String(localized: "Mendes Studio", bundle: bundle)),
            p("s4", "Diego Rocha", "+55 31 91234-5678", "diego"),
            p("s5", "Eduarda Alves", "+55 48 99999-0000", nil),
            p("s6", "Felipe Nogueira", "+55 11 97777-1234", "felipe"),
        ]
    }
}

// MARK: Avatar

/// Contact photo or the initials in a circle with a fixed color for each person.
struct ContactAvatar: View {
    let person: ContactPerson
    let size: CGFloat

    private static let palette: [Color] = [.blue, .green, .orange, .pink, .purple, .teal, .indigo, .red, .mint, .brown]

    private var color: Color {
        let sum = person.id.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return Self.palette[abs(sum) % Self.palette.count]
    }

    var body: some View {
        Group {
            if let data = person.image, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [color.opacity(0.75), color], startPoint: .top, endPoint: .bottom)
                    // A tiny avatar fits one letter.
                    Text(size < 22 ? String(person.initials.prefix(1)) : person.initials)
                        .faceFont(size * 0.38, weight: .semibold, design: .rounded)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

// MARK: Face

/// "Favorite people": up to four with the first name; with no favorites, the symbol.
struct ContactsFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = ContactsStore.shared

    var body: some View {
        WidgetCard(size: size) {
            Group {
                if store.favorites.isEmpty || store.access != .granted {
                    VStack(spacing: size * 0.04) {
                        Image(systemName: "person.2.fill")
                            .font(.system(size: size * 0.32))
                            .foregroundStyle(.secondary)
                        FaceFit(String(localized: "Favorites"))
                            .faceFont(size * 0.14, weight: .medium)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    let people = Array(store.favorites.prefix(vertical ? 2 : 4))
                    let layout = vertical ? AnyLayout(VStackLayout(spacing: size * 0.06)) : AnyLayout(HStackLayout(spacing: size * 0.08))
                    layout {
                        ForEach(people) { person in
                            VStack(spacing: size * 0.04) {
                                ContactAvatar(person: person, size: size * (people.count > 2 ? 0.46 : 0.5))
                                if !FaceText.isCompact(size) {
                                    Text(person.firstName)
                                        .faceFont(size * 0.12, weight: .medium)
                                        .lineLimit(1)
                                        .frame(maxWidth: size * 0.56)
                                }
                            }
                            .faceAction(.sendTo(person.id))
                        }
                    }
                }
            }
            .frame(width: vertical ? size : size * DockWidgetKind.contacts.span,
                   height: vertical ? size * DockWidgetKind.contacts.verticalSpan : size)
        }
        .onAppear { store.start() }
    }
}

/// "Contact": the person chosen in that copy.
struct SingleContactFace: View {
    let widget: DockWidget
    let size: CGFloat
    let vertical: Bool
    @ObservedObject private var store = ContactsStore.shared

    var body: some View {
        let person = store.access == .granted ? store.person(for: widget) : nil
        HStack(spacing: size * 0.14) {
            if let person {
                ContactAvatar(person: person, size: size * 0.66)
            } else {
                Image(systemName: "person.crop.circle.badge.plus")
                    .font(.system(size: size * 0.42))
                    .foregroundStyle(.secondary)
            }
            if !vertical {
                VStack(alignment: .leading, spacing: 0) {
                    Text(person?.name ?? String(localized: "Choose contact"))
                        .faceFont(size * 0.19, weight: .semibold)
                    if let person, !person.detail.isEmpty {
                        Text(person.detail)
                            .faceFont(size * 0.15, weight: .medium)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, vertical ? 0 : size * 0.1)
        .background {
            if let person {
                Color.clear.frame(width: vertical ? size : size * WidgetStyle.contact.span, height: size).faceAction(.sendTo(person.id))
            }
        }
        .onAppear { store.start() }
    }
}

// MARK: Panel

struct ContactsPanel: View {
    @ObservedObject private var store = ContactsStore.shared
    @State private var query = ""
    @State private var selected: String?
    @FocusState private var searchFocused: Bool

    private let columns = Array(repeating: GridItem(.fixed(72), spacing: 8), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Contacts").dockFont(.title3.weight(.semibold))
                Spacer()
                if store.access == .granted {
                    Button("Open Contacts") { store.openContactsApp() }
                        .buttonStyle(.borderless)
                        .dockFont(.callout)
                }
            }
            switch store.access {
            case .granted: content
            case .unknown: askPrompt
            case .denied: deniedPrompt
            }
        }
        .frame(width: 330)
        .onAppear {
            store.start()
            // The panel must be on screen for the field to receive focus.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { searchFocused = true }
        }
    }

    @ViewBuilder private var content: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search someone to add to favorites", text: $query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onChange(of: query) { _, value in store.search(value) }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))

        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            favoritesGrid
        } else {
            resultsList
        }
    }

    @ViewBuilder private var favoritesGrid: some View {
        if store.favorites.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "star").font(.system(size: 26)).foregroundStyle(.secondary)
                Text("No favorites yet.").dockFont(.callout)
                Text("Search for someone above and tap the star.")
                    .dockFont(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
        } else {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                ForEach(store.favorites) { person in
                    favoriteTile(person)
                }
            }
            if let person = store.favorites.first(where: { $0.id == selected }) {
                actionsBar(person)
            } else {
                Text("Click a person to message, call, FaceTime or email.")
                    .dockFont(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func favoriteTile(_ person: ContactPerson) -> some View {
        let isSelected = selected == person.id
        return Button {
            withAnimation(.easeOut(duration: 0.15)) { selected = isSelected ? nil : person.id }
        } label: {
            VStack(spacing: 5) {
                ContactAvatar(person: person, size: 48)
                    .overlay(Circle().strokeBorder(Color.dockAccent, lineWidth: isSelected ? 2.5 : 0).padding(-3))
                Text(person.firstName)
                    .dockFont(.caption)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: 72)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(person.name)
        .contextMenu { personMenu(person) }
    }

    /// Round buttons for the four actions of the chosen person.
    private func actionsBar(_ person: ContactPerson) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(person.name).dockFont(.callout.weight(.semibold)).lineLimit(1)
                Text(person.detail).dockFont(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack(spacing: 10) {
                ForEach(ContactAction.allCases) { action in
                    ContactActionButton(action: action, person: person, store: store)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    @ViewBuilder private var resultsList: some View {
        if store.results.isEmpty {
            Text(store.searching ? "Searching…" : "No one found.")
                .dockFont(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        } else {
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(store.results) { person in
                        resultRow(person)
                    }
                }
            }
            .frame(height: min(CGFloat(store.results.count) * 50, 300))
        }
    }

    private func resultRow(_ person: ContactPerson) -> some View {
        let favorite = store.isFavorite(person)
        let full = !favorite && store.favorites.count >= ContactsStore.maxFavorites
        return HStack(spacing: 10) {
            ContactAvatar(person: person, size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(person.name).dockFont(.callout).lineLimit(1)
                Text(person.detail).dockFont(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            ForEach([ContactAction.message, .call]) { action in
                Button { store.perform(action, on: person) } label: {
                    Image(systemName: action.symbol).font(.system(size: 12))
                }
                .buttonStyle(.borderless)
                .disabled(action.url(for: person) == nil)
                .help(action.title)
            }
            Button { store.toggleFavorite(person) } label: {
                Image(systemName: favorite ? "star.fill" : "star")
                    .font(.system(size: 15))
                    .foregroundStyle(favorite ? Color.yellow : Color.secondary)
            }
            .buttonStyle(.plain)
            .disabled(full)
            .help(favorite ? String(localized: "Remove from favorites (contact)", defaultValue: "Remove from favorites") : (full ? String(localized: "Up to \(ContactsStore.maxFavorites) favorites") : String(localized: "Add to favorites (contact)", defaultValue: "Add to favorites")))
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .contextMenu { personMenu(person) }
    }

    @ViewBuilder private func personMenu(_ person: ContactPerson) -> some View {
        ForEach(ContactAction.allCases) { action in
            let handles = action.handles(of: person)
            if handles.count > 1 {
                Menu(action.title) {
                    ForEach(handles, id: \.self) { handle in
                        Button(handle.label.isEmpty ? handle.value : "\(handle.label): \(handle.value)") {
                            store.perform(action, on: person, handle: handle.value)
                        }
                    }
                }
            } else {
                Button(action.title) { store.perform(action, on: person) }
                    .disabled(handles.isEmpty)
            }
        }
        Divider()
        if let phone = person.mainPhone { Button("Copy phone") { store.copy(phone.value) } }
        if let email = person.emails.first { Button("Copy email") { store.copy(email.value) } }
        Button("Open in Contacts") { store.openInContacts(person) }
        Divider()
        if store.isFavorite(person) {
            if store.favorites.first?.id != person.id { Button("Move left") { store.moveFavorite(person, by: -1) } }
            if store.favorites.last?.id != person.id { Button("Move right") { store.moveFavorite(person, by: 1) } }
            Button(String(localized: "Remove from favorites (contact)", defaultValue: "Remove from favorites")) {
                if selected == person.id { selected = nil }
                store.toggleFavorite(person)
            }
        } else {
            Button(String(localized: "Add to favorites (contact)", defaultValue: "Add to favorites")) { store.toggleFavorite(person) }
                .disabled(store.favorites.count >= ContactsStore.maxFavorites)
        }
    }

    private var askPrompt: some View {
        VStack(spacing: 10) {
            Image(systemName: "person.crop.circle.badge.questionmark").font(.system(size: 34)).foregroundStyle(.secondary)
            Text("Your favorite people, one click away.")
                .dockFont(.headline)
                .multilineTextAlignment(.center)
            Button(String(localized: "Allow access to Contacts (short)", defaultValue: "Allow access to Contacts")) { store.requestAccess() }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    private var deniedPrompt: some View {
        VStack(spacing: 10) {
            Image(systemName: "person.crop.circle.badge.exclamationmark").font(.system(size: 34)).foregroundStyle(.secondary)
            Text("MeuDock doesn't have access to Contacts.").dockFont(.headline)
            Text("Allow it in System Settings > Privacy & Security > Contacts.")
                .dockFont(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Open System Settings") { ContactsStore.openPrivacySettings() }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}

/// Round button for an action; with more than one number or email, opens the list to choose.
struct ContactActionButton: View {
    let action: ContactAction
    let person: ContactPerson
    @ObservedObject var store: ContactsStore

    var body: some View {
        let handles = action.handles(of: person)
        VStack(spacing: 4) {
            // A regular button (a Menu would lose the circle); with more than one number or email,
            // click uses the main one and right-click lets you choose.
            Button { store.perform(action, on: person) } label: { circle(enabled: !handles.isEmpty) }
                .buttonStyle(.plain)
                .disabled(handles.isEmpty)
                .contextMenu {
                    if handles.count > 1 {
                        ForEach(handles, id: \.self) { handle in
                            Button(handle.label.isEmpty ? handle.value : "\(handle.label): \(handle.value)") {
                                store.perform(action, on: person, handle: handle.value)
                            }
                        }
                    }
                }
            Text(action.title)
                .dockFont(.caption2)
                .foregroundStyle(handles.isEmpty ? .tertiary : .secondary)
        }
        .frame(width: 66)
        .help(handles.isEmpty ? String(localized: "\(person.firstName) has no \(action == .mail ? String(localized: "email") : String(localized: "phone number"))")
              : handles.count > 1 ? String(localized: "\(action.title) (right-click to choose)") : action.title)
    }

    private func circle(enabled: Bool) -> some View {
        Image(systemName: action.symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 38, height: 38)
            .background(Circle().fill(enabled ? action.tint : Color.secondary.opacity(0.4)))
    }
}

/// Panel of the "Contact" face: the chosen person's actions, or the search to choose one.
struct ContactPanel: View {
    let widget: DockWidget
    @ObservedObject private var store = ContactsStore.shared
    @State private var query = ""
    @State private var changing = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Contact").dockFont(.title3.weight(.semibold))
            switch store.access {
            case .granted:
                if let person = store.person(for: widget), !changing { actions(person) } else { picker }
            case .unknown:
                Button("Allow access to Contacts") { store.requestAccess() }
                    .buttonStyle(.borderedProminent)
            case .denied:
                Text("Allow it in System Settings > Privacy & Security > Contacts.")
                    .dockFont(.callout)
                    .foregroundStyle(.secondary)
                Button("Open System Settings") { ContactsStore.openPrivacySettings() }
            }
        }
        .frame(width: 300)
        .onAppear { store.start() }
    }

    private func actions(_ person: ContactPerson) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ContactAvatar(person: person, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(person.name).dockFont(.callout.weight(.semibold)).lineLimit(1)
                    Text(person.detail).dockFont(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            HStack(spacing: 10) {
                ForEach(ContactAction.allCases) { ContactActionButton(action: $0, person: person, store: store) }
            }
            HStack {
                Button("Change person") { changing = true; query = "" }
                Spacer()
                Button("Open in Contacts") { store.openInContacts(person) }
            }
            .buttonStyle(.borderless)
            .dockFont(.callout)
        }
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search people", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .onChange(of: query) { _, value in store.search(value) }
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                if store.results.isEmpty {
                    Text(store.searching ? "Searching…" : "No one found.")
                        .dockFont(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    list(store.results)
                }
            } else if !store.favorites.isEmpty {
                list(store.favorites)
            }
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { searchFocused = true }
        }
    }

    private func list(_ people: [ContactPerson]) -> some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(people) { person in
                    Button {
                        store.setPerson(person, for: widget)
                        changing = false
                    } label: {
                        HStack(spacing: 10) {
                            ContactAvatar(person: person, size: 30)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(person.name).dockFont(.callout).lineLimit(1)
                                Text(person.detail).dockFont(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(height: min(CGFloat(people.count) * 42, 260))
    }
}
