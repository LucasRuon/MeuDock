import AppKit
import ApplicationServices
import SwiftUI

/// Browsers with profiles we know how to read (all Chromium: the profiles are in `Local State`).
struct ChromiumBrowser: Equatable {
    let bundleID: String
    /// Data folder inside Application Support.
    let folder: String
    /// What the browser calls itself in window titles.
    let titleName: String
    let privateFlag: String
    let privateTitle: String

    static let all = [
        ChromiumBrowser(bundleID: "com.google.Chrome", folder: "Google/Chrome", titleName: "Google Chrome",
                        privateFlag: "--incognito", privateTitle: String(localized: "New Incognito Window")),
        ChromiumBrowser(bundleID: "com.microsoft.edgemac", folder: "Microsoft Edge", titleName: "Microsoft Edge",
                        privateFlag: "--inprivate", privateTitle: String(localized: "New InPrivate Window")),
        ChromiumBrowser(bundleID: "com.brave.Browser", folder: "BraveSoftware/Brave-Browser", titleName: "Brave",
                        privateFlag: "--incognito", privateTitle: String(localized: "New Private Window")),
        ChromiumBrowser(bundleID: "org.chromium.Chromium", folder: "Chromium", titleName: "Chromium",
                        privateFlag: "--incognito", privateTitle: String(localized: "New Incognito Window")),
    ]

    static func named(_ bundleID: String) -> ChromiumBrowser? { all.first { $0.bundleID == bundleID } }

    private static var byPath: [String: ChromiumBrowser?] = [:]

    /// The browser installed at `appURL`, if it is one we know. Main thread only.
    static func at(_ appURL: URL) -> ChromiumBrowser? {
        if let cached = byPath[appURL.path] { return cached }
        let found = Bundle(url: appURL)?.bundleIdentifier.flatMap(named)
        byPath[appURL.path] = found
        return found
    }

    var appURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }
    var running: [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) }
}

struct BrowserProfile: Equatable {
    /// Profile folder name ("Default", "Profile 3").
    let directory: String
    let name: String
    /// How the profile may appear in window titles.
    var titleNames: [String]
    let picture: URL?
    let color: NSColor
}

/// A profile pinned to the dock. It lives in the same list as the apps, as a path that does not exist on
/// disk, so that reordering, drag-to-remove and workspaces work with nothing else.
struct BrowserPin: Equatable {
    let browser: ChromiumBrowser
    let directory: String

    private static let root = "/meudock-profile/"

    init(browser: ChromiumBrowser, directory: String) {
        self.browser = browser
        self.directory = directory
    }

    init?(_ url: URL) {
        let path = url.path
        guard path.hasPrefix(Self.root) else { return nil }
        let parts = path.dropFirst(Self.root.count).split(separator: "/")
        guard parts.count == 2, let browser = ChromiumBrowser.named(String(parts[0])) else { return nil }
        self.init(browser: browser, directory: String(parts[1]))
    }

    var url: URL { URL(fileURLWithPath: Self.root + browser.bundleID + "/" + directory) }
}

/// Reads the profiles, opens the browser in one of them and finds each one's windows. Main thread only.
enum BrowserProfiles {
    enum Listing: Equatable {
        case profiles([BrowserProfile])
        /// There is a `Local State`, but macOS did not allow reading it.
        case denied
    }

    /// Test: `MEUDOCK_BROWSER_HOME` replaces Application Support, and the browser opens with that data folder.
    private static let testHome = ProcessInfo.processInfo.environment["MEUDOCK_BROWSER_HOME"]
    private static var home: URL {
        if let testHome { return URL(fileURLWithPath: testHome, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    private static func dataFolder(_ browser: ChromiumBrowser) -> URL {
        home.appendingPathComponent(browser.folder, isDirectory: true)
    }

    private static var cache: [String: (date: Date, listing: Listing)] = [:]
    /// When macOS refused the read: each new attempt is another block (and may be another prompt).
    private static var deniedAt: [String: Date] = [:]

    /// Reread only when `Local State` changes; if refused, wait a minute before trying again.
    static func listing(_ browser: ChromiumBrowser) -> Listing {
        if let denied = deniedAt[browser.bundleID], -denied.timeIntervalSinceNow < 60 { return .denied }
        let file = dataFolder(browser).appendingPathComponent("Local State")
        let listing: Listing
        let date: Date
        do {
            date = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date ?? .distantPast
            if let cached = cache[browser.bundleID], cached.date == date { return cached.listing }
            listing = .profiles(parse(try Data(contentsOf: file), folder: dataFolder(browser)))
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            NSLog("MeuDock: macOS did not allow reading the profiles of \(browser.titleName)")
            deniedAt[browser.bundleID] = Date()
            return .denied
        } catch {
            return .profiles([])
        }
        let wasDenied = deniedAt.removeValue(forKey: browser.bundleID) != nil
        // The pinned icon's photo and name may have changed (or show "?" for lack of permission).
        // Outside this cycle: the read may come from within the dock's drawing.
        if wasDenied || cache[browser.bundleID].map({ $0.listing != listing }) == true {
            DispatchQueue.main.async { IconStore.shared.changed() }
        }
        cache[browser.bundleID] = (date, listing)
        return listing
    }

    static func profiles(_ browser: ChromiumBrowser) -> [BrowserProfile] {
        if case .profiles(let list) = listing(browser) { return list }
        return []
    }

    static func profile(_ pin: BrowserPin) -> BrowserProfile? {
        profiles(pin.browser).first { $0.directory == pin.directory }
    }

    private static func parse(_ data: Data, folder: URL) -> [BrowserProfile] {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let section = json["profile"] as? [String: Any],
              let info = section["info_cache"] as? [String: [String: Any]] else { return [] }
        let order = section["profiles_order"] as? [String] ?? []
        var profiles: [BrowserProfile] = info.compactMap { directory, entry in
            // Becomes a command-line argument and part of a path.
            guard !directory.contains("/"), !directory.hasPrefix("."), entry["is_ephemeral"] as? Bool != true
            else { return nil }
            let name = entry["name"] as? String ?? directory
            let given = entry["gaia_given_name"] as? String ?? ""
            let usesDefaultName = entry["is_using_default_name"] as? Bool ?? false
            var titles = [name]
            if !given.isEmpty {
                titles.append("\(given) (\(name))")
                if usesDefaultName { titles.append(given) }
            }
            let fileName = entry["gaia_picture_file_name"] as? String ?? "Google Profile Picture.png"
            let picture = folder.appendingPathComponent(directory).appendingPathComponent(fileName)
            let usesPicture = entry["use_gaia_picture"] as? Bool == true || entry["is_using_default_avatar"] as? Bool == true
            // The seed is the color chosen for the profile; the others are theme shades (almost black in dark mode).
            let argb = (entry["profile_color_seed"] ?? entry["profile_highlight_color"]
                ?? entry["default_avatar_fill_color"]) as? Int
            return BrowserProfile(
                directory: directory,
                name: usesDefaultName && !given.isEmpty ? given : name,
                titleNames: titles,
                picture: usesPicture && !fileName.contains("/") && FileManager.default.fileExists(atPath: picture.path)
                    ? picture : nil,
                color: argb.map(color) ?? .systemGray)
        }
        // A name that fits two profiles identifies neither one's window.
        let uses = Dictionary(profiles.flatMap { Set($0.titleNames) }.map { ($0, 1) }, uniquingKeysWith: +)
        for index in profiles.indices { profiles[index].titleNames.removeAll { uses[$0, default: 0] > 1 } }
        return profiles.sorted {
            let a = order.firstIndex(of: $0.directory) ?? .max
            let b = order.firstIndex(of: $1.directory) ?? .max
            if a != b { return a < b }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private static func color(_ argb: Int) -> NSColor {
        let value = UInt32(truncatingIfNeeded: argb)
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    // MARK: Windows

    /// Chrome puts the profile after its own name ("Page - Google Chrome: Work"); Edge, before it
    /// ("Page - Work - Microsoft Edge"). With a single profile, the title does not say which it is.
    static func title(_ title: String, belongsTo profile: BrowserProfile, of browser: ChromiumBrowser, only: Bool) -> Bool {
        // Edge writes its own name with a zero-width space.
        let title = title.replacingOccurrences(of: "\u{200B}", with: "")
        guard let brand = title.range(of: browser.titleName, options: .backwards) else { return false }
        let separators = CharacterSet(charactersIn: " -–—:")
        let after = String(title[brand.upperBound...]).trimmingCharacters(in: separators)
        // An incognito window does not say which profile it belongs to.
        if after.hasPrefix("(") { return false }
        if only { return true }
        if profile.titleNames.contains(after) { return true }
        guard after.isEmpty else { return false }
        let before = String(title[..<brand.lowerBound]).trimmingCharacters(in: separators)
        return profile.titleNames.contains { before == $0 || before.hasSuffix(" - " + $0) }
    }

    /// Windows of the profile, from all browser instances. Needs Accessibility.
    static func windows(_ pin: BrowserPin, others: OtherSpacesSnapshot? = nil) -> [DockWindow] {
        let all = pin.browser.running.flatMap { WindowRegistry.windows(pid: $0.processIdentifier, others: others) }
        return filter(all, pin: pin)
    }

    static func filter(_ windows: [DockWindow], pin: BrowserPin) -> [DockWindow] {
        let profiles = profiles(pin.browser)
        guard let profile = profiles.first(where: { $0.directory == pin.directory }) else { return [] }
        return windows.filter { title($0.title, belongsTo: profile, of: pin.browser, only: profiles.count == 1) }
    }

    // MARK: Open

    /// Click on the profile icon: brings its window forward; with no window, opens one.
    static func activate(_ pin: BrowserPin, completion: (() -> Void)? = nil) {
        let windows = windows(pin, others: OtherSpacesSnapshot.read())
        if let window = windows.first(where: { !$0.isMinimized && !$0.isOnOtherSpace })
            ?? windows.first(where: { !$0.isMinimized }) ?? windows.first {
            WindowMinimizer.shared.bringBack(window)
            completion?()
            return
        }
        open(pin, completion: completion)
    }

    /// Tells the browser to open in the profile (new window, unless files are passed).
    static func open(_ pin: BrowserPin, extra: [String] = [], completion: (() -> Void)? = nil) {
        // Asking for a profile that no longer exists would make the browser create an empty one.
        if case .profiles(let list) = listing(pin.browser), !list.contains(where: { $0.directory == pin.directory }) {
            DockToast.shared.show(id: "browser-profile", kind: nil, symbol: "person.crop.circle.badge.xmark",
                                  tint: .orange, title: String(localized: "Profile not found"),
                                  message: String(localized: "This profile no longer exists in the browser."), actions: [], duration: 3)
            completion?()
            return
        }
        launch(pin.browser, arguments: ["--profile-directory=\(pin.directory)"] + extra, completion: completion)
    }

    static func launch(_ browser: ChromiumBrowser, arguments: [String], completion: (() -> Void)? = nil) {
        guard let appURL = browser.appURL else { completion?(); return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        // With the browser already open, macOS discards the arguments; a new instance hands them
        // to the running process and quits.
        config.createsNewApplicationInstance = true
        var arguments = arguments
        if testHome != nil {
            arguments += ["--user-data-dir=\(dataFolder(browser).path)", "--no-first-run", "--no-default-browser-check"]
        }
        config.arguments = arguments
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, error in
            if let error { NSLog("MeuDock: failed to open the browser profile: \(error.localizedDescription)") }
            DispatchQueue.main.async { completion?() }
        }
    }

    // MARK: Icon

    /// Browser icon with the profile photo (or the initial in its color) in the corner.
    static func icon(_ pin: BrowserPin) -> NSImage {
        let base = pin.browser.appURL.map { IconCache.shared.icon(for: $0, size: 256) }
            ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil) ?? NSImage()
        let profile = profile(pin)
        let picture = profile?.picture.flatMap { NSImage(contentsOf: $0) }
        return NSImage(size: NSSize(width: 256, height: 256), flipped: false) { rect in
            base.draw(in: rect)
            let badge = NSRect(x: rect.maxX - 134, y: 6, width: 128, height: 128)
            NSColor.white.setFill()
            NSBezierPath(ovalIn: badge).fill()
            let inner = badge.insetBy(dx: 7, dy: 7)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(ovalIn: inner).addClip()
            if let picture {
                picture.draw(in: inner)
            } else {
                (profile?.color ?? .systemGray).setFill()
                inner.fill()
                let initial = String(profile?.name.first.map(String.init) ?? "?").uppercased() as NSString
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 70, weight: .semibold),
                    .foregroundColor: (profile?.color.isLight ?? false) ? NSColor.black : NSColor.white,
                ]
                let size = initial.size(withAttributes: attributes)
                initial.draw(at: NSPoint(x: inner.midX - size.width / 2, y: inner.midY - size.height / 2),
                             withAttributes: attributes)
            }
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
    }

    // MARK: Menus

    /// Profile items in the browser's own menu.
    static func addBrowserItems(to menu: NSMenu, browser: ChromiumBrowser, after appURL: URL) {
        switch listing(browser) {
        case .denied:
            menu.addItem(ClosureMenuItem(String(localized: "Allow reading profiles…"), symbol: "lock.shield") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                    NSWorkspace.shared.open(url)
                }
            })
        case .profiles(let profiles):
            if profiles.count > 1 {
                let open = NSMenu()
                let pins = NSMenu()
                for profile in profiles {
                    let pin = BrowserPin(browser: browser, directory: profile.directory)
                    open.addItem(ClosureMenuItem(profile.name) { activate(pin) })
                    let toggle = ClosureMenuItem(profile.name) {
                        let store = DockStore.shared
                        if store.isPinned(pin.url) { store.unpin(pin.url) } else { store.pin(pin.url, after: appURL) }
                    }
                    toggle.state = DockStore.shared.isPinned(pin.url) ? .on : .off
                    pins.addItem(toggle)
                }
                for (title, submenu) in [(String(localized: "Open Profile"), open), (String(localized: "Profiles in Dock"), pins)] {
                    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                    item.submenu = submenu
                    menu.addItem(item)
                }
            }
        }
        menu.addItem(ClosureMenuItem(String(localized: "New Window"), symbol: "macwindow.badge.plus") { launch(browser, arguments: ["--new-window"]) })
        menu.addItem(ClosureMenuItem(browser.privateTitle, symbol: "eyeglasses") { launch(browser, arguments: [browser.privateFlag]) })
        menu.addItem(.separator())
    }

    /// Menu of the pinned profile.
    static func menu(_ pin: BrowserPin) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let windows = windows(pin, others: OtherSpacesSnapshot.read())
        for window in windows {
            var title = window.title
            if let space = window.spaceLabel { title += " — \(space)" }
            let item = ClosureMenuItem(title, symbol: "macwindow") { WindowMinimizer.shared.bringBack(window) }
            if window.isMinimized { item.state = .mixed }
            menu.addItem(item)
        }
        if windows.isEmpty { menu.addItem(ClosureMenuItem(String(localized: "Open"), symbol: "arrow.up.forward.square") { activate(pin) }) }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(String(localized: "New Window"), symbol: "macwindow.badge.plus") { open(pin, extra: ["--new-window"]) })
        menu.addItem(ClosureMenuItem(pin.browser.privateTitle, symbol: "eyeglasses") { open(pin, extra: [pin.browser.privateFlag]) })
        menu.addItem(.separator())
        if let appURL = pin.browser.appURL {
            menu.addItem(ClosureMenuItem(String(localized: "Show in Finder"), symbol: "folder") { NSWorkspace.shared.activateFileViewerSelecting([appURL]) })
        }
        menu.addItem(ClosureMenuItem(String(localized: "Remove from Dock"), symbol: "pin.slash") { DockStore.shared.unpin(pin.url) })
        return menu
    }
}

/// Which pinned profiles have an open window, for the dock indicator.
/// Accessibility only lists the current Space: a window already seen stays valid while it exists.
final class BrowserWindowWatcher {
    private var seen: [String: (pid: pid_t, windows: Set<CGWindowID>)] = [:]

    /// Profile path → process that owns the window.
    func openPins(_ pins: [BrowserPin]) -> [String: pid_t] {
        guard !pins.isEmpty, WindowRegistry.isTrusted else { seen = [:]; return [:] }
        var listed: [String: [DockWindow]] = [:]
        var existing: Set<CGWindowID>?
        var result: [String: pid_t] = [:]
        for pin in pins {
            let running = pin.browser.running
            if running.isEmpty { seen[pin.url.path] = nil; continue }
            let windows = listed[pin.browser.bundleID]
                ?? running.flatMap { WindowRegistry.windows(pid: $0.processIdentifier) }
            listed[pin.browser.bundleID] = windows
            let matching = BrowserProfiles.filter(windows, pin: pin)
            let key = pin.url.path
            if let first = matching.first {
                let kept = seen[key]?.windows ?? []
                seen[key] = (first.pid, kept.union(matching.map(\.windowID)).subtracting([0]))
                result[key] = first.pid
            } else if let old = seen[key] {
                if existing == nil {
                    let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                        as? [[String: Any]] ?? []
                    existing = Set(list.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
                }
                // A window that Accessibility still lists, but no longer belongs to this profile, does not count.
                let windows = old.windows.intersection(existing ?? []).subtracting(windows.map(\.windowID))
                if windows.isEmpty { seen[key] = nil } else { seen[key] = (old.pid, windows); result[key] = old.pid }
            }
        }
        return result
    }
}

private extension NSColor {
    var isLight: Bool {
        guard let rgb = usingColorSpace(.sRGB) else { return false }
        return 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent > 0.65
    }
}
