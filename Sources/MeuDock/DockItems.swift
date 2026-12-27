import AppKit

/// Several apps in a single icon, with a name.
struct DockGroup: Codable, Equatable {
    var name: String
    var apps: [String] = []
}

/// Shortcut to an address (site or another app's link).
struct DockLink: Codable, Equatable {
    var name: String
    var address: String
}

/// Side of the bar: with the apps (`pinned`) or after the separator, next to the Trash (`folders`).
enum DockSide { case apps, trash }

/// Groups and links go into the same lists as apps and folders as paths that don't exist on disk
/// (like browser profiles), so order, workspaces and dragging work for them. The content is kept
/// here; each workspace has its own (copying a workspace duplicates the records).
enum DockItems {
    private static let groupRoot = "/meudock-group/"
    private static let linkRoot = "/meudock-link/"
    private static let defaults = UserDefaults.standard

    private static var groups: [String: DockGroup] = load("dockGroups") { didSet { store(groups, "dockGroups") } }
    private static var links: [String: DockLink] = load("dockLinks") { didSet { store(links, "dockLinks") } }

    private static func load<T: Decodable>(_ key: String) -> [String: T] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: T].self, from: $0) } ?? [:]
    }

    private static func store<T: Encodable>(_ value: [String: T], _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }

    static func isGroup(_ url: URL) -> Bool { url.path.hasPrefix(groupRoot) }
    static func isLink(_ url: URL) -> Bool { url.path.hasPrefix(linkRoot) }

    static func group(_ url: URL) -> DockGroup? { groups[url.path] }
    static func link(_ url: URL) -> DockLink? { links[url.path] }

    static func add(_ group: DockGroup) -> URL {
        let url = URL(fileURLWithPath: groupRoot + UUID().uuidString, isDirectory: false)
        groups[url.path] = group
        return url
    }

    static func add(_ link: DockLink) -> URL {
        let url = URL(fileURLWithPath: linkRoot + UUID().uuidString, isDirectory: false)
        links[url.path] = link
        return url
    }

    static func set(_ group: DockGroup, at url: URL) { groups[url.path] = group }
    static func set(_ link: DockLink, at url: URL) { links[url.path] = link }

    static func delete(_ url: URL) {
        if isGroup(url) { groups[url.path] = nil }
        if isLink(url) { links[url.path] = nil }
    }

    /// For copying a workspace: group and link get their own record; the rest stays as is.
    static func duplicate(_ path: String) -> String {
        let url = URL(fileURLWithPath: path, isDirectory: false)
        if let group = group(url) { return add(group).path }
        if let link = link(url) { return add(link).path }
        return path
    }

    /// Typed address: without a scheme, becomes https. `file:` and `javascript:` are not accepted.
    static func address(from text: String) -> String? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, !typed.contains(where: \.isWhitespace) else { return nil }
        let hasScheme = typed.contains("://") || typed.lowercased().hasPrefix("mailto:")
        guard let url = URL(string: hasScheme ? typed : "https://" + typed),
              let scheme = url.scheme?.lowercased(), scheme != "file", scheme != "javascript" else { return nil }
        if scheme == "http" || scheme == "https", url.host?.isEmpty != false { return nil }
        return url.absoluteString
    }

    /// Suggested name for an address without a title.
    static func name(forAddress address: String) -> String {
        guard let host = URL(string: address)?.host, !host.isEmpty else { return address }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The site's own icon on a white plate; without it, the name's initial and a globe in the corner.
    static func icon(for link: DockLink) -> NSImage {
        if let site = SiteIcons.shared.icon(for: link.address) {
            return NSImage(size: NSSize(width: 256, height: 256), flipped: false) { rect in
                let plate = rect.insetBy(dx: 24, dy: 24)
                NSColor.white.setFill()
                NSBezierPath(roundedRect: plate, xRadius: 46, yRadius: 46).fill()
                NSGraphicsContext.current?.imageInterpolation = .high
                site.draw(in: plate.insetBy(dx: 30, dy: 30))
                return true
            }
        }
        let letter = String(link.name.first { $0.isLetter || $0.isNumber } ?? "•").uppercased()
        // Color stable across runs (hashValue changes on each launch).
        let hue = CGFloat(link.address.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360
        return NSImage(size: NSSize(width: 256, height: 256), flipped: false) { rect in
            let plate = rect.insetBy(dx: 24, dy: 24)
            let path = NSBezierPath(roundedRect: plate, xRadius: 46, yRadius: 46)
            NSGradient(starting: NSColor(hue: hue, saturation: 0.55, brightness: 0.62, alpha: 1),
                       ending: NSColor(hue: hue, saturation: 0.5, brightness: 0.85, alpha: 1))?.draw(in: path, angle: 90)
            let text = NSAttributedString(string: letter, attributes: [
                .font: NSFont.systemFont(ofSize: 112, weight: .semibold), .foregroundColor: NSColor.white,
            ])
            let size = text.size()
            text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
            let badge = NSRect(x: plate.maxX - 66, y: plate.minY + 10, width: 56, height: 56)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: badge).fill()
            let symbol = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 40, weight: .semibold)
                    .applying(.init(paletteColors: [NSColor(hue: hue, saturation: 0.7, brightness: 0.55, alpha: 1)])))
            symbol?.draw(in: badge.insetBy(dx: 7, dy: 7))
            return true
        }
    }
}

/// The icons of the links' sites, requested only from the site itself (no third-party service learns
/// of the links) and stored in `~/Library/Application Support/MeuDock/LinkIcons`. Https only, and only
/// the two usual paths: a site that only declares the icon in its HTML gets the initial.
final class SiteIcons {
    static let shared = SiteIcons()
    private var images: [String: NSImage] = [:]
    /// One request per site in each run, even if it fails.
    private var asked: Set<String> = []
    private let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/MeuDock/LinkIcons", isDirectory: true)
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        return URLSession(configuration: configuration)
    }()

    func icon(for address: String) -> NSImage? {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let site = url.port.map { "\(host):\($0)" } ?? host
        if let image = images[site] { return image }
        let file = folder.appendingPathComponent(site.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "site")
        if let image = NSImage(contentsOf: file) { images[site] = image; return image }
        if asked.insert(site).inserted { fetch(site, to: file) }
        return nil
    }

    private func fetch(_ site: String, to file: URL) {
        Task { @MainActor in
            for path in ["apple-touch-icon.png", "favicon.ico"] {
                guard let url = URL(string: "https://\(site)/\(path)"),
                      let (data, response) = try? await session.data(from: url),
                      (response as? HTTPURLResponse)?.statusCode == 200, data.count < 1_000_000,
                      let image = NSImage(data: data), image.size.width > 0 else { continue }
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? data.write(to: file)
                images[site] = image
                IconStore.shared.changed()
                WidgetLinkStore.shared.iconsChanged()
                return
            }
        }
    }
}

/// Dialogs for adding items. Called from menus and buttons, never from inside a block on the
/// main queue (`runModal` would hold it).
enum DockItemDialogs {
    static func addFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Add")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if url.pathExtension == "app" { DockStore.shared.pin(url) } else { DockStore.shared.addFolder(url) }
        }
    }

    /// New link, or editing the one in `token`.
    static func link(editing token: URL? = nil) {
        let current = token.flatMap(DockItems.link)
        var address = current?.address ?? ""
        var name = current?.name ?? ""
        var invalid = false
        repeat {
            let alert = NSAlert()
            alert.messageText = current == nil ? String(localized: "Add link to the Dock") : String(localized: "Edit link")
            if invalid { alert.informativeText = String(localized: "That address isn't valid.") }
            let addressField = NSTextField(string: address)
            addressField.placeholderString = String(localized: "Address (e.g. example.com)")
            let nameField = NSTextField(string: name)
            nameField.placeholderString = String(localized: "Name (optional)")
            addressField.frame = NSRect(x: 0, y: 32, width: 300, height: 24)
            nameField.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
            addressField.nextKeyView = nameField
            let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 56))
            box.addSubview(addressField)
            box.addSubview(nameField)
            alert.accessoryView = box
            alert.addButton(withTitle: current == nil ? String(localized: "Add") : String(localized: "Save"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            alert.window.initialFirstResponder = addressField
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            address = addressField.stringValue
            name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let valid = DockItems.address(from: address) else { invalid = true; continue }
            let link = DockLink(name: name.isEmpty ? DockItems.name(forAddress: valid) : name, address: valid)
            if let token { DockStore.shared.update(token, link) } else { DockStore.shared.add(link) }
            return
        } while true
    }
}
