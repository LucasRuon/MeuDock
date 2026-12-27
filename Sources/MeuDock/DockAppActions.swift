import AppKit
import ApplicationServices

/// "New window" and "Relaunch" from the app menu.
enum DockAppActions {
    private static let windowTitles = [
        "new window", "nova janela", "new finder window", "nova janela do finder",
        "new viewer window", "nova janela de visualização",
    ]

    /// What opens a new window in the app; nil when there is no clear menu item for that.
    /// The app's menus are read through Accessibility (without it, only Finder has the option).
    static func newWindow(in app: NSRunningApplication) -> (() -> Void)? {
        let item = AXIsProcessTrusted() ? newWindowItem(pid: app.processIdentifier) : nil
        if let item {
            return {
                bringForward(app)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    let error = AXUIElementPerformAction(item, kAXPressAction as CFString)
                    if error != .success { NSLog("MeuDock: new window failed (\(error.rawValue))") }
                }
            }
        }
        guard app.bundleIdentifier == "com.apple.finder" else { return nil }
        return { NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser) }
    }

    /// Finder doesn't quit: it is force-killed and the system opens it again.
    static func relaunch(_ app: NSRunningApplication) {
        let url = app.bundleURL
        app.forceTerminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard let url, let id = app.bundleIdentifier,
                  NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else { return }
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    static func bringForward(_ app: NSRunningApplication) {
        app.unhide()
        app.activate()
        // The one asking isn't the active app, and macOS may ignore `activate`.
        let element = AXUIElementCreateApplication(app.processIdentifier)
        // A hung app can't hang the dock along with it.
        AXUIElementSetMessagingTimeout(element, 0.25)
        AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    private static func newWindowItem(pid: pid_t) -> AXUIElement? {
        let element = AXUIElementCreateApplication(pid)
        // A hung app can't hang the dock along with it.
        AXUIElementSetMessagingTimeout(element, 0.25)
        guard let value = attribute(element, kAXMenuBarAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        var byShortcut: AXUIElement?

        /// The first item with the right name wins; failing that, the ⌘N one that mentions a window or is just
        /// "New".
        func search(_ menu: AXUIElement, depth: Int) -> AXUIElement? {
            for item in children(menu) {
                if let submenu = children(item).first {
                    if depth < 1, let found = search(submenu, depth: depth + 1) { return found }
                    continue
                }
                let title = (attribute(item, kAXTitleAttribute) as? String ?? "")
                    .lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "… "))
                if windowTitles.contains(title) { return item }
                if byShortcut == nil,
                   (attribute(item, kAXMenuItemCmdCharAttribute) as? String)?.uppercased() == "N",
                   (attribute(item, kAXMenuItemCmdModifiersAttribute) as? Int ?? -1) == 0,
                   title.contains("window") || title.contains("janela") || title == "new" || title == "novo" {
                    byShortcut = item
                }
            }
            return nil
        }

        // After the Apple menu and the app menu come File (or Shell) and the next one.
        for barItem in children(value as! AXUIElement).dropFirst(2).prefix(2) {
            if let menu = children(barItem).first, let found = search(menu, depth: 0) { return found }
        }
        return byShortcut
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
}

/// Resize cursor over the separator. MeuDock is never the active app, and the WindowServer only
/// accepts the cursor of a background app with this private property; without it, the arrow stays.
enum ResizeCursor {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    private static let allowed: Void = {
        let skylight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        guard let skylight, let main = dlsym(skylight, "SLSMainConnectionID"),
              let set = dlsym(skylight, "SLSSetConnectionProperty") else { return }
        let connection = unsafeBitCast(main, to: MainConnection.self)()
        _ = unsafeBitCast(set, to: SetProperty.self)(connection, connection, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }()

    static func set(vertical: Bool) {
        _ = allowed
        (vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
    }

    static func reset() { NSCursor.arrow.set() }
}
