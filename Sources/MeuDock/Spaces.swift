import AppKit
import ApplicationServices

/// Private SkyLight (the WindowServer) functions, loaded by `dlsym` so the app doesn't break if
/// any vanishes in a new macOS version: without them, everything goes back to seeing just the current Space.
enum SkyLight {
    typealias PSN = ProcessSerialNumber

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopyDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CopySpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias CaptureWindowList = @convention(c) (Int32, UnsafeMutablePointer<UInt32>, Int32, UInt32) -> Unmanaged<CFArray>?
    private typealias SetFrontProcess = @convention(c) (UnsafePointer<PSN>, UInt32, UInt32) -> Int32
    private typealias PostEventRecord = @convention(c) (UnsafePointer<PSN>, UnsafePointer<UInt8>) -> Int32
    private typealias ProcessForPID = @convention(c) (pid_t, UnsafeMutablePointer<PSN>) -> Int32

    private static let skylight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let services = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)

    private static func load<T>(_ handle: UnsafeMutableRawPointer?, _ name: String, as: T.Type) -> T? {
        guard let handle, let symbol = dlsym(handle, name) else { return nil }
        return unsafeBitCast(symbol, to: T.self)
    }

    private static let mainConnection = load(skylight, "SLSMainConnectionID", as: MainConnection.self)
    private static let copyDisplaySpaces = load(skylight, "SLSCopyManagedDisplaySpaces", as: CopyDisplaySpaces.self)
    private static let copySpacesForWindows = load(skylight, "SLSCopySpacesForWindows", as: CopySpacesForWindows.self)
    private static let captureWindowList = load(skylight, "SLSHWCaptureWindowList", as: CaptureWindowList.self)
    private static let setFrontProcess = load(skylight, "_SLPSSetFrontProcessWithOptions", as: SetFrontProcess.self)
    private static let postEventRecord = load(skylight, "SLPSPostEventRecordTo", as: PostEventRecord.self)
    private static let processForPID = load(services, "GetProcessForPID", as: ProcessForPID.self)

    static var connection: Int32 { mainConnection?() ?? 0 }
    static var available: Bool { mainConnection != nil && copyDisplaySpaces != nil && copySpacesForWindows != nil }

    static func displaySpaces() -> [[String: Any]] {
        guard let copyDisplaySpaces, let list = copyDisplaySpaces(connection)?.takeRetainedValue() else { return [] }
        return list as? [[String: Any]] ?? []
    }

    /// Spaces the window is in (empty for inactive tabs and windows the system doesn't show).
    static func spaces(of windowID: CGWindowID) -> [UInt64] {
        guard let copySpacesForWindows,
              let list = copySpacesForWindows(connection, 0x7, [NSNumber(value: windowID)] as CFArray)?.takeRetainedValue()
        else { return [] }
        return (list as? [NSNumber] ?? []).map(\.uint64Value)
    }

    /// Window image straight from the WindowServer; works with the window on another Space.
    static func capture(_ windowID: CGWindowID) -> CGImage? {
        guard let captureWindowList, windowID != 0 else { return nil }
        var id = UInt32(windowID)
        // Ignores the global clip (the off-screen window) and uses nominal resolution (lighter).
        let options: UInt32 = (1 << 11) | (1 << 9)
        guard let list = captureWindowList(connection, &id, 1, options)?.takeRetainedValue() as? [CGImage] else { return nil }
        return list.first
    }

    /// Brings exactly this window to the front, switching to its Space if needed.
    @discardableResult
    static func bringToFront(pid: pid_t, windowID: CGWindowID) -> Bool {
        guard let processForPID, let setFrontProcess, let postEventRecord, windowID != 0 else { return false }
        var psn = ProcessSerialNumber()
        guard processForPID(pid, &psn) == 0 else { return false }
        // 0x200 = user request (the system switches Space as on a click).
        guard setFrontProcess(&psn, UInt32(windowID), 0x200) == 0 else { return false }
        // Event record that makes the window the app's main one (without it the app picks another).
        var record = [UInt8](repeating: 0, count: 0xf8)
        record[0x04] = 0xf8
        record[0x3a] = 0x10
        var id = UInt32(windowID)
        withUnsafeBytes(of: &id) { bytes in
            for (offset, byte) in bytes.enumerated() { record[0x3c + offset] = byte }
        }
        for index in 0x20..<0x30 { record[index] = 0xff }
        record[0x08] = 0x01
        _ = postEventRecord(&psn, record)
        record[0x08] = 0x02
        _ = postEventRecord(&psn, record)
        return true
    }
}

/// Snapshot of the Spaces at one instant: which are showing and the name of each.
struct SpaceMap {
    struct Space { let id: UInt64; let isFullscreen: Bool; let label: String }

    private(set) var current: Set<UInt64> = []
    private(set) var spaces: [UInt64: Space] = [:]

    static func read() -> SpaceMap {
        var map = SpaceMap()
        let displays = SkyLight.displaySpaces()
        for display in displays {
            if let current = display["Current Space"] as? [String: Any],
               let id = (current["ManagedSpaceID"] as? NSNumber)?.uint64Value {
                map.current.insert(id)
            }
            var desktop = 0
            for space in display["Spaces"] as? [[String: Any]] ?? [] {
                guard let id = (space["ManagedSpaceID"] as? NSNumber)?.uint64Value else { continue }
                let type = (space["type"] as? NSNumber)?.intValue ?? 0
                if type == 4 {
                    map.spaces[id] = Space(id: id, isFullscreen: true, label: String(localized: "Full screen"))
                } else {
                    desktop += 1
                    map.spaces[id] = Space(id: id, isFullscreen: false, label: String(localized: "Desktop \(desktop)"))
                }
            }
        }
        return map
    }

    /// The screen is showing a full screen app.
    static func showsFullScreen(_ screen: NSScreen) -> Bool {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return false }
        let id = CFUUIDCreateString(nil, uuid) as String
        let displays = SkyLight.displaySpaces()
        // Without "Displays have separate Spaces", there is a single entry, called "Main".
        let display = displays.first { $0["Display Identifier"] as? String == id }
            ?? displays.first { $0["Display Identifier"] as? String == "Main" }
        guard let current = display?["Current Space"] as? [String: Any],
              (current["type"] as? NSNumber)?.intValue == 4 else { return false }
        // An app quit in full screen may leave the Space registered, without the window: then it doesn't count.
        let tiles = (current["TileLayoutManager"] as? [String: Any])?["TileSpaces"] as? [[String: Any]] ?? []
        let windows = tiles.compactMap { ($0["fs_wid"] as? NSNumber)?.uint32Value }
        return windows.isEmpty || windows.contains { wid in
            let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, wid) as? [[String: Any]]
            return info?.isEmpty == false
        }
    }

    /// Which Space the window is in, if it is a known Space different from the one showing.
    func otherSpace(of windowID: CGWindowID) -> Space? {
        let ids = SkyLight.spaces(of: windowID)
        guard !ids.isEmpty, ids.allSatisfy({ !current.contains($0) }) else { return nil }
        return ids.lazy.compactMap { spaces[$0] }.first
    }

    func space(of windowID: CGWindowID) -> Space? {
        SkyLight.spaces(of: windowID).lazy.compactMap { spaces[$0] }.first
    }
}

@_silgen_name("_AXUIElementCreateWithRemoteToken")
private func createWithRemoteToken(_ token: CFData) -> Unmanaged<AXUIElement>?

/// Finds through Accessibility the windows that are on other Spaces. An app's `kAXWindows` only
/// returns those of the current Space, but a window element can be recreated from a "token"
/// (pid + element number): walks through the numbers until it finds the wanted CGWindowIDs.
enum RemoteWindows {
    private static let lock = NSLock()
    /// pid → window → element already found.
    private static var found: [pid_t: [CGWindowID: AXUIElement]] = [:]
    /// Windows searched for without success, so as not to scan again on every call.
    private static var missed: [CGWindowID: Date] = [:]

    static func elements(pid: pid_t, windowIDs: Set<CGWindowID>) -> [CGWindowID: AXUIElement] {
        lock.lock()
        var known = (found[pid] ?? [:]).filter { windowIDs.contains($0.key) }
        let now = Date()
        let wanted = windowIDs.filter { known[$0] == nil && now.timeIntervalSince(missed[$0] ?? .distantPast) > 5 }
        lock.unlock()
        guard !wanted.isEmpty else { return known }

        var remaining = Set(wanted)
        var token = Data(count: 20)
        token.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: Int32(pid), toByteOffset: 0, as: Int32.self)
            raw.storeBytes(of: Int32(0), toByteOffset: 4, as: Int32.self)
            raw.storeBytes(of: Int32(0x636f_636f), toByteOffset: 8, as: Int32.self)
        }
        let deadline = Date().addingTimeInterval(0.12)
        for elementID in UInt64(0)..<2000 {
            if remaining.isEmpty || Date() > deadline { break }
            token.withUnsafeMutableBytes { $0.storeBytes(of: elementID, toByteOffset: 12, as: UInt64.self) }
            guard let element = createWithRemoteToken(token as CFData)?.takeRetainedValue() else { continue }
            var wid: CGWindowID = 0
            guard _AXUIElementGetWindow(element, &wid) == .success, remaining.contains(wid) else { continue }
            AXUIElementSetMessagingTimeout(element, 0.4)
            known[wid] = element
            remaining.remove(wid)
        }

        lock.lock()
        var cache = found[pid] ?? [:]
        for (wid, element) in known { cache[wid] = element }
        found[pid] = cache
        for wid in remaining { missed[wid] = now }
        if missed.count > 500 { missed = missed.filter { now.timeIntervalSince($0.value) < 30 } }
        lock.unlock()
        return known
    }

    static func forget(pid: pid_t) {
        lock.lock(); found[pid] = nil; lock.unlock()
    }
}
