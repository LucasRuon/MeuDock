import AppKit
import ApplicationServices
import Combine

/// Private HIServices function that returns the CGWindowID of an Accessibility window.
@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// An app window, as seen by Accessibility.
struct DockWindow: Identifiable {
    let id: String
    let windowID: CGWindowID   // 0 when the system doesn't say
    let pid: pid_t
    let title: String
    let isMinimized: Bool
    let isMain: Bool
    let element: AXUIElement
    /// Window on another Space (or in full screen out of view): focusing switches Space.
    var isOnOtherSpace = false
    var isFullscreen = false
    /// "Desktop 2", "Full screen"; nil on the current Space.
    var spaceLabel: String?
}

/// What is needed to find windows outside the current Space, read once per query.
struct OtherSpacesSnapshot {
    let map: SpaceMap
    /// pid → regular windows (layer 0) front to back, across all Spaces.
    let windowsByPID: [pid_t: [(id: CGWindowID, name: String)]]
    /// Position of each window in the global front-to-back order.
    let order: [CGWindowID: Int]

    static func read() -> OtherSpacesSnapshot? {
        guard SkyLight.available,
              let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        var byPID: [pid_t: [(id: CGWindowID, name: String)]] = [:]
        var order: [CGWindowID: Int] = [:]
        for info in list where (info[kCGWindowLayer as String] as? Int ?? 0) == 0 {
            guard let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t else { continue }
            let bounds = CGRect(dictionaryRepresentation: (info[kCGWindowBounds as String] as! CFDictionary?) ?? [:] as CFDictionary) ?? .zero
            guard bounds.width > 40, bounds.height > 40, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            if order[id] == nil { order[id] = order.count }
            byPID[pid, default: []].append((id, info[kCGWindowName as String] as? String ?? ""))
        }
        return OtherSpacesSnapshot(map: SpaceMap.read(), windowsByPID: byPID, order: order)
    }
}

/// Lists and controls app windows (Accessibility). Only sees windows on the current Space
/// and minimized ones; windows on other Spaces are left out.
enum WindowRegistry {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// The app's windows. With `others`, includes those on other Spaces and in full screen out of view.
    /// With `others` and `remote` false, only marks the windows (Accessibility sometimes lists one from
    /// another Space) without looking for the missing ones.
    static func windows(pid: pid_t, others: OtherSpacesSnapshot? = nil, remote: Bool = true) -> [DockWindow] {
        guard isTrusted else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        let list: [AXUIElement] = value(app, kAXWindowsAttribute) ?? []
        let main: AXUIElement? = value(app, kAXMainWindowAttribute)
        var result: [DockWindow] = list.enumerated().compactMap { index, window in
            let subrole: String? = value(window, kAXSubroleAttribute)
            var item = self.window(window, pid: pid, index: index, main: main)
            guard item.isMinimized || subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole else { return nil }
            if let others, !item.isMinimized, item.windowID != 0, let space = others.map.space(of: item.windowID) {
                item.isFullscreen = space.isFullscreen
                if let other = others.map.otherSpace(of: item.windowID) {
                    item.isOnOtherSpace = true
                    item.spaceLabel = other.label
                }
            }
            return item
        }
        guard let others, remote else { return result }

        // Windows the WindowServer knows about and Accessibility didn't list: those on other Spaces.
        let have = Set(result.map(\.windowID))
        var candidates: [CGWindowID: (name: String, space: SpaceMap.Space)] = [:]
        for window in others.windowsByPID[pid] ?? [] where !have.contains(window.id) {
            if let space = others.map.otherSpace(of: window.id) { candidates[window.id] = (window.name, space) }
        }
        guard !candidates.isEmpty else { return result }
        let elements = RemoteWindows.elements(pid: pid, windowIDs: Set(candidates.keys))
        let ordered = candidates.keys.sorted { (others.order[$0] ?? .max) < (others.order[$1] ?? .max) }
        for wid in ordered {
            guard let element = elements[wid], let candidate = candidates[wid] else { continue }
            let subrole: String? = value(element, kAXSubroleAttribute)
            guard subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole else { continue }
            var item = window(element, pid: pid, index: result.count, main: nil)
            guard !item.isMinimized else { continue }
            if item.title.isEmpty, !candidate.name.isEmpty {
                item = DockWindow(id: item.id, windowID: item.windowID, pid: pid, title: candidate.name,
                                  isMinimized: false, isMain: false, element: element)
            }
            item.isOnOtherSpace = true
            item.isFullscreen = candidate.space.isFullscreen
            item.spaceLabel = candidate.space.label
            result.append(item)
        }
        return result
    }

    /// Builds the `DockWindow` from an Accessibility window element.
    static func window(_ window: AXUIElement, pid: pid_t, index: Int = 0, main: AXUIElement? = nil) -> DockWindow {
        // CFBoolean doesn't convert to Bool in a generic cast; read it as NSNumber.
        let minimized = (value(window, kAXMinimizedAttribute) as NSNumber?)?.boolValue ?? false
        var wid: CGWindowID = 0
        _ = _AXUIElementGetWindow(window, &wid)
        let title: String = value(window, kAXTitleAttribute) ?? ""
        return DockWindow(
            id: wid != 0 ? "w\(wid)" : "p\(pid)-\(index)",
            windowID: wid,
            pid: pid,
            title: title,
            isMinimized: minimized,
            isMain: main.map { CFEqual($0, window) } ?? false,
            element: window
        )
    }

    /// Window frame in AppKit coordinates (origin at the bottom, on the main screen).
    static func frame(_ window: AXUIElement) -> NSRect? {
        guard let primary = NSScreen.screens.first,
              let posValue: AXValue = value(window, kAXPositionAttribute),
              let sizeValue: AXValue = value(window, kAXSizeAttribute) else { return nil }
        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posValue, .cgPoint, &pos), AXValueGetValue(sizeValue, .cgSize, &size),
              size.width > 1, size.height > 1 else { return nil }
        return NSRect(x: pos.x, y: primary.frame.maxY - pos.y - size.height, width: size.width, height: size.height)
    }

    /// Brings the window to the front (unminimizes if needed) and activates the app.
    static func focus(_ window: DockWindow) {
        guard let app = NSRunningApplication(processIdentifier: window.pid) else { return }
        if app.isHidden { app.unhide() }
        if window.isOnOtherSpace, !window.isMinimized, SkyLight.bringToFront(pid: window.pid, windowID: window.windowID) {
            // The WindowServer switches Space and activates the app with this window in front; Accessibility
            // only confirms (activating through AppKit could pull up another of the app's windows on the current
            // Space).
            AXUIElementSetAttributeValue(window.element, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
            return
        }
        if window.isMinimized {
            AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        AXUIElementSetAttributeValue(window.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
        app.activate()
        // Activating the app may bring another of its windows on top; raise the chosen one again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
        }
    }

    static func minimize(_ window: DockWindow) {
        AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
    }

    static func close(_ window: DockWindow) {
        guard let button: AXUIElement = value(window.element, kAXCloseButtonAttribute) else { return }
        AXUIElementPerformAction(button, kAXPressAction as CFString)
    }

    static func value<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success, let raw else { return nil }
        return raw as? T
    }
}

/// Reads the badges (the red number) of Apple's Dock items, which keeps running hidden.
final class BadgeStore: ObservableObject {
    static let shared = BadgeStore()

    /// App path → badge text.
    @Published private(set) var badges: [String: String] = [:]
    private var timer: Timer?
    private var tick = 0
    private let queue = DispatchQueue(label: "MeuDock.badges", qos: .utility)

    private init() {
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.tick += 1
            if !PowerSaver.skips(self.tick) { self.refresh() }
        }
        refresh()
    }

    func refresh() {
        guard DockSettings.shared.showBadges, WindowRegistry.isTrusted else {
            if !badges.isEmpty { badges = [:] }
            return
        }
        queue.async { [weak self] in
            let result = Self.read()
            DispatchQueue.main.async {
                guard let self, result != self.badges else { return }
                self.badges = result
            }
        }
    }

    private static func read() -> [String: String] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return [:] }
        let root = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.5)
        var result: [String: String] = [:]
        // Debugging: MEUDOCK_DEBUG_BADGE="/Applications/App.app=3" simulates a badge.
        if let fake = ProcessInfo.processInfo.environment["MEUDOCK_DEBUG_BADGE"],
           let sep = fake.lastIndex(of: "=") {
            result[URL(fileURLWithPath: String(fake[..<sep])).standardizedFileURL.path] = String(fake[fake.index(after: sep)...])
        }
        let lists: [AXUIElement] = WindowRegistry.value(root, kAXChildrenAttribute) ?? []
        for list in lists {
            let items: [AXUIElement] = WindowRegistry.value(list, kAXChildrenAttribute) ?? []
            for item in items {
                guard let label: String = WindowRegistry.value(item, "AXStatusLabel"), !label.isEmpty,
                      let url: URL = WindowRegistry.value(item, kAXURLAttribute) else { continue }
                result[url.standardizedFileURL.path] = label
            }
        }
        return result
    }
}
