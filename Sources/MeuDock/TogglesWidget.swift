import AppKit
import Carbon.HIToolbox
import Combine
import CoreWLAN
import IOKit.pwr_mgt
import SwiftUI

/// The widget's shortcuts: switches (on/off) and one-click actions.
enum DockQuickToggle: String, CaseIterable, Identifiable, Codable {
    case wifi, bluetooth, darkMode, focus, keepAwake, micMute, keyboardLock, lockScreen, sleep

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wifi: return "Wi-Fi"
        case .bluetooth: return "Bluetooth"
        case .darkMode: return String(localized: "Dark mode")
        case .focus: return String(localized: "Focus")
        case .keepAwake: return String(localized: "Keep awake")
        case .keyboardLock: return String(localized: "Lock keyboard")
        case .micMute: return String(localized: "Microphone muted")
        case .lockScreen: return String(localized: "Lock screen")
        case .sleep: return String(localized: "Sleep")
        }
    }

    func symbol(isOn: Bool) -> String {
        switch self {
        case .wifi: return isOn ? "wifi" : "wifi.slash"
        case .bluetooth: return "dot.radiowaves.left.and.right"
        case .darkMode: return isOn ? "moon.fill" : "sun.max.fill"
        case .focus: return "target"
        case .keepAwake: return isOn ? "cup.and.saucer.fill" : "cup.and.saucer"
        case .keyboardLock: return isOn ? "keyboard.fill" : "keyboard"
        case .micMute: return isOn ? "mic.slash.fill" : "mic.fill"
        case .lockScreen: return "lock.fill"
        case .sleep: return "moon.zzz.fill"
        }
    }

    /// Actions have no state: one click does it and that's it.
    var isAction: Bool { self == .lockScreen || self == .sleep }

    static let defaultFace: [DockQuickToggle] = [.wifi, .bluetooth, .darkMode, .keepAwake]
    static let faceLimit = 4

    /// Adds or removes `toggle` from the face selection, without going over the limit (the oldest drops out).
    static func selecting(_ toggle: DockQuickToggle, in current: [DockQuickToggle]) -> [DockQuickToggle] {
        var result = current
        if let index = result.firstIndex(of: toggle) {
            result.remove(at: index)
        } else {
            result.append(toggle)
            if result.count > faceLimit { result.removeFirst(result.count - faceLimit) }
        }
        return allCases.filter(result.contains)
    }
}

// MARK: System

/// Private functions loaded at runtime (without linking the app to private frameworks).
private enum PrivateAPI {
    static func symbol<T>(_ path: String, _ name: String, as type: T.Type) -> T? {
        guard let handle = dlopen(path, RTLD_LAZY), let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }

    typealias GetPower = @convention(c) () -> Int32
    typealias SetPower = @convention(c) (Int32) -> Void
    typealias SetTheme = @convention(c) (Bool) -> Void
    typealias Lock = @convention(c) () -> Void
    typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias SetBrightness = @convention(c) (CGDirectDisplayID, Float) -> Int32

    static let bluetoothPath = "/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth"
    static let getBluetooth = symbol(bluetoothPath, "IOBluetoothPreferenceGetControllerPowerState", as: GetPower.self)
    static let setBluetooth = symbol(bluetoothPath, "IOBluetoothPreferenceSetControllerPowerState", as: SetPower.self)
    static let setTheme = symbol("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", "SLSSetAppearanceThemeLegacy", as: SetTheme.self)
    static let lockScreen = symbol("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", "SACLockScreenImmediate", as: Lock.self)
    static let displayServices = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    static let getBrightness = symbol(displayServices, "DisplayServicesGetBrightness", as: GetBrightness.self)
    static let setBrightness = symbol(displayServices, "DisplayServicesSetBrightness", as: SetBrightness.self)
}

/// State of the shortcuts, read every 2 s while the widget is in the dock.
final class QuickToggleStore: ObservableObject {
    static let shared = QuickToggleStore()

    @Published private(set) var wifiOn: Bool?
    @Published private(set) var wifiName: String?
    @Published private(set) var bluetoothOn: Bool?
    @Published private(set) var darkMode = false
    @Published private(set) var keepAwake = false
    /// Built-in display brightness (nil without a built-in display or without access).
    @Published private(set) var brightness: Float?
    @Published private(set) var face: [DockQuickToggle]
    @Published private(set) var keyboardLocked = false
    @Published var failure: String?

    private var timer: Timer?
    private var awakeAssertion: IOPMAssertionID = 0
    private var themeObserver: NSObjectProtocol?
    private var lastBrightnessSet = Date.distantPast
    private let sound = SoundStore.shared
    private var soundWatch: AnyCancellable?

    private init() {
        let saved = UserDefaults.standard.stringArray(forKey: "quickToggles")
        face = saved.map { $0.compactMap(DockQuickToggle.init(rawValue:)) } ?? DockQuickToggle.defaultFace
    }

    func start() {
        guard timer == nil else { return }
        sound.start()
        // Microphone mute comes from SoundStore; passes the change on to whoever draws the shortcuts.
        soundWatch = sound.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        KeyboardLock.shared.onChange = { [weak self] locked in self?.keyboardLocked = locked }
        themeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self?.refresh() }
        }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    func refresh() {
        if let interface = CWWiFiClient.shared().interface() {
            wifiOn = interface.powerOn()
            // The network name only comes with Location permission; without it, it just says "On".
            wifiName = wifiOn == true ? interface.ssid() : nil
        } else {
            wifiOn = nil
            wifiName = nil
        }
        refreshBluetooth()
        darkMode = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleInterfaceStyle"] as? String == "Dark"
        // Right after dragging the slider, the reading is still the old one: don't jump back.
        if Date().timeIntervalSince(lastBrightnessSet) > 1.5 { brightness = Self.readBrightness() }
    }

    /// IOBluetooth waits on a semaphore that depends on the main thread (and, the first time, on the
    /// Bluetooth permission): it always runs on its own queue.
    private let bluetoothQueue = DispatchQueue(label: "MeuDock.bluetooth")
    private var bluetoothBusy = false
    /// The Bluetooth read didn't answer: Bluetooth permission is missing (the system prompt is left waiting).
    @Published private(set) var bluetoothWaiting = false

    private func refreshBluetooth() {
        guard let get = PrivateAPI.getBluetooth, !bluetoothBusy else { return }
        bluetoothBusy = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.bluetoothBusy == true && self?.bluetoothOn == nil { self?.bluetoothWaiting = true }
        }
        bluetoothQueue.async { [weak self] in
            let on = get() != 0
            DispatchQueue.main.async {
                self?.bluetoothBusy = false
                self?.bluetoothWaiting = false
                if self?.bluetoothOn != on { self?.bluetoothOn = on }
            }
        }
    }

    func isOn(_ toggle: DockQuickToggle) -> Bool {
        switch toggle {
        case .wifi: return wifiOn == true
        case .bluetooth: return bluetoothOn == true
        case .darkMode: return darkMode
        case .keepAwake: return keepAwake
        case .keyboardLock: return keyboardLocked
        case .micMute: return sound.inputMuted
        case .focus, .lockScreen, .sleep: return false
        }
    }

    func isAvailable(_ toggle: DockQuickToggle) -> Bool {
        switch toggle {
        case .wifi: return wifiOn != nil
        case .bluetooth: return (bluetoothOn != nil && PrivateAPI.setBluetooth != nil) || bluetoothWaiting
        case .micMute: return sound.input != nil
        case .lockScreen: return PrivateAPI.lockScreen != nil
        default: return true
        }
    }

    /// Text below the shortcut name.
    func detail(_ toggle: DockQuickToggle) -> String {
        guard isAvailable(toggle) else {
            switch toggle {
            case .wifi: return String(localized: "No Wi-Fi")
            case .micMute: return String(localized: "No microphone")
            default: return String(localized: "Unavailable")
            }
        }
        switch toggle {
        case .bluetooth where bluetoothOn == nil: return String(localized: "Allow in Settings")
        case .wifi: return wifiOn == true ? (wifiName ?? String(localized: "On")) : String(localized: "Off")
        case .darkMode: return darkMode ? String(localized: "On") : String(localized: "Off")
        case .keepAwake: return keepAwake ? String(localized: "Screen stays on") : String(localized: "Off")
        case .focus: return String(localized: "Via the Shortcuts app")
        case .keyboardLock: return keyboardLocked ? String(localized: "Click to unlock") : String(localized: "Off")
        case .micMute: return sound.inputMuted ? String(localized: "Mute") : (sound.input?.name ?? String(localized: "On"))
        case .lockScreen: return String(localized: "Now")
        case .sleep: return String(localized: "Now")
        default: return isOn(toggle) ? String(localized: "On") : String(localized: "Off")
        }
    }

    func perform(_ toggle: DockQuickToggle) {
        failure = nil
        switch toggle {
        case .wifi:
            guard let interface = CWWiFiClient.shared().interface() else { return }
            do { try interface.setPower(!interface.powerOn()) } catch {
                failure = String(localized: "Couldn't change Wi-Fi: \(error.localizedDescription)")
            }
        case .bluetooth:
            guard let set = PrivateAPI.setBluetooth, let current = bluetoothOn else {
                if bluetoothWaiting, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
                    WidgetPanelController.shared.close()
                    NSWorkspace.shared.open(url)
                }
                return
            }
            bluetoothOn = !current
            bluetoothQueue.async { set(current ? 0 : 1) }
        case .darkMode:
            setDarkMode(!darkMode)
        case .keepAwake:
            setKeepAwake(!keepAwake)
            // Already published. `refresh` would read Wi-Fi and Bluetooth, and the "Keep awake" widget doesn't use
            // them.
            return
        case .focus:
            runFocus()
        case .keyboardLock:
            if keyboardLocked {
                unlockKeyboard()
            } else {
                KeyboardLock.shared.onChange = { [weak self] locked in self?.keyboardLocked = locked }
                // With secure input (password field, Terminal's "Secure Keyboard Entry") the tap doesn't
                // receive the keys: better to refuse than to say it locked.
                if IsSecureEventInputEnabled() {
                    failure = String(localized: "A password field or another app has secure keyboard entry on: the lock would not hold the keys.")
                } else if !KeyboardLock.shared.lock() {
                    failure = String(localized: "To lock the keyboard, allow MeuDock in System Settings › Privacy & Security › Accessibility.")
                }
            }
        case .micMute:
            sound.setInputMuted(!sound.inputMuted)
        case .lockScreen:
            WidgetPanelController.shared.close()
            PrivateAPI.lockScreen?()
        case .sleep:
            WidgetPanelController.shared.close()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            process.arguments = ["sleepnow"]
            try? process.run()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.refresh() }
    }

    func unlockKeyboard() { KeyboardLock.shared.unlock() }

    func releaseKeepAwake() { setKeepAwake(false) }

    // MARK: Focus

    /// macOS doesn't let another app turn on a Focus: a user shortcut with this name turns it on.
    static let focusShortcut = "MeuDock Foco"

    private func runFocus() {
        WidgetPanelController.shared.close()
        let environment = ProcessInfo.processInfo.environment
        let fake = environment["MEUDOCK_DEBUG"] != nil ? environment["MEUDOCK_SHORTCUTS"] : nil
        let tool = URL(fileURLWithPath: fake ?? "/usr/bin/shortcuts")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            func run(_ arguments: [String]) -> (ok: Bool, output: String) {
                let process = Process()
                let pipe = Pipe()
                process.executableURL = tool
                process.arguments = arguments
                process.standardOutput = pipe
                guard (try? process.run()) != nil else { return (false, "") }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return (process.terminationStatus == 0, String(decoding: data, as: UTF8.self))
            }
            let list = run(["list"])
            if list.ok, list.output.split(separator: "\n").contains(Substring(Self.focusShortcut)) {
                if !run(["run", Self.focusShortcut]).ok {
                    DispatchQueue.main.async { self?.failure = String(localized: "The \u{201C}\(Self.focusShortcut)\u{201D} shortcut failed.") }
                }
            } else if fake != nil {
                NSLog("MeuDock: no Focus shortcut, would open Settings")
            } else {
                DispatchQueue.main.async {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Focus-Settings.extension") { NSWorkspace.shared.open(url) }
                }
            }
        }
    }

    private func setDarkMode(_ on: Bool) {
        if let setTheme = PrivateAPI.setTheme {
            setTheme(on)
        } else {
            // Without the SkyLight function: asks System Events (needs the Automation permission).
            let script = "tell application \"System Events\" to tell appearance preferences to set dark mode to \(on)"
            var error: NSDictionary?
            NSAppleScript(source: script)?.executeAndReturnError(&error)
            if error != nil { failure = String(localized: "Couldn't change dark mode.") }
        }
        darkMode = on
    }

    private func setKeepAwake(_ on: Bool) {
        if on {
            guard !keepAwake else { return }
            let status = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "MeuDock: keep awake" as CFString,
                &awakeAssertion
            )
            keepAwake = status == kIOReturnSuccess
            if !keepAwake { failure = String(localized: "Couldn't keep the Mac awake.") }
        } else {
            if keepAwake { IOPMAssertionRelease(awakeAssertion) }
            keepAwake = false
        }
    }

    // MARK: Brightness

    /// Built-in display (external monitor brightness is left out).
    private static var builtInDisplay: CGDirectDisplayID? {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    private static func readBrightness() -> Float? {
        guard let display = builtInDisplay, let get = PrivateAPI.getBrightness else { return nil }
        var value: Float = 0
        return get(display, &value) == 0 ? value : nil
    }

    func setBrightness(_ value: Float) {
        guard let display = Self.builtInDisplay, let set = PrivateAPI.setBrightness else { return }
        let value = min(max(value, 0), 1)
        lastBrightnessSet = Date()
        brightness = value
        _ = set(display, value)
    }

    // MARK: Face

    func toggleOnFace(_ toggle: DockQuickToggle) {
        face = DockQuickToggle.selecting(toggle, in: face)
        UserDefaults.standard.set(face.map(\.rawValue), forKey: "quickToggles")
    }
}

// MARK: Dock face

struct TogglesFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = QuickToggleStore.shared

    var body: some View {
        WidgetCard(size: size) {
            let items = Array(store.face.prefix(DockQuickToggle.faceLimit))
            Group {
                if vertical {
                    LazyVGrid(columns: [GridItem(.fixed(size * 0.3), spacing: size * 0.08), GridItem(.fixed(size * 0.3))], spacing: size * 0.08) {
                        ForEach(items) { dot($0, size * 0.3) }
                    }
                    .frame(width: size, height: size)
                } else {
                    HStack(spacing: size * 0.1) {
                        ForEach(items) { dot($0, size * 0.56).faceAction(.toggle($0)) }
                        // The rest of the face opens the panel, with all the shortcuts and brightness.
                        Image(systemName: "ellipsis")
                            .rotationEffect(.degrees(90))
                            .font(.system(size: size * 0.2, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: size * 0.16)
                    }
                    .frame(width: size * DockWidgetKind.toggles.span, height: size)
                }
            }
        }
        .faceService { store.start() }
    }

    private func dot(_ toggle: DockQuickToggle, _ side: CGFloat) -> some View {
        let on = store.isOn(toggle)
        return Image(systemName: toggle.symbol(isOn: on))
            .font(.system(size: side * 0.46, weight: .semibold))
            .frame(width: side, height: side)
            .background(Circle().fill(on ? Color.dockAccent : Color.primary.opacity(0.12)))
            .foregroundStyle(on ? Color.white : Color.primary.opacity(store.isAvailable(toggle) ? 0.85 : 0.35))
    }
}

// MARK: Panel

struct TogglesPanel: View {
    @ObservedObject private var store = QuickToggleStore.shared
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Shortcuts").dockFont(.title3.weight(.semibold))
                Spacer()
                Button(editing ? "OK" : "Choose") { withAnimation(.easeOut(duration: 0.15)) { editing.toggle() } }
                    .buttonStyle(.borderless)
                    .dockFont(.callout)
                    .help("Choose the shortcuts shown on the dock")
            }
            if editing {
                editor
            } else {
                grid
                if let brightness = store.brightness {
                    BrightnessRow(value: brightness) { store.setBrightness($0) }
                }
                Text("Focus runs the \u{201C}\(QuickToggleStore.focusShortcut)\u{201D} shortcut from the Shortcuts app; without it, Focus settings open. A locked keyboard releases itself after 5 minutes.")
                    .dockFont(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let failure = store.failure {
                Text(failure).dockFont(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: 344)
        .onAppear { store.start(); store.refresh() }
    }

    private var grid: some View {
        let switches = DockQuickToggle.allCases.filter { !$0.isAction }
        let actions = DockQuickToggle.allCases.filter(\.isAction)
        return VStack(spacing: 8) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                ForEach(switches) { toggle in
                    ToggleTile(toggle: toggle, on: store.isOn(toggle), enabled: store.isAvailable(toggle), detail: store.detail(toggle)) {
                        store.perform(toggle)
                    }
                }
            }
            HStack(spacing: 8) {
                ForEach(actions) { toggle in
                    ToggleTile(toggle: toggle, on: false, enabled: store.isAvailable(toggle), detail: store.detail(toggle)) {
                        store.perform(toggle)
                    }
                }
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Up to \(DockQuickToggle.faceLimit) shortcuts appear in the dock widget.")
                .dockFont(.caption)
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)
            ForEach(DockQuickToggle.allCases) { toggle in
                let chosen = store.face.contains(toggle)
                Button { store.toggleOnFace(toggle) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(chosen ? Color.dockAccent : Color.secondary)
                        Image(systemName: toggle.symbol(isOn: true)).frame(width: 20)
                        Text(toggle.title)
                        Spacer()
                    }
                    .dockFont(.callout)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Card-shaped shortcut: a circle with the symbol (filled when on), name and state.
private struct ToggleTile: View {
    let toggle: DockQuickToggle
    let on: Bool
    let enabled: Bool
    let detail: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: toggle.symbol(isOn: on))
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(on ? Color.dockAccent : Color.primary.opacity(0.1)))
                    .foregroundStyle(on ? Color.white : Color.primary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(toggle.title).dockFont(.callout.weight(.medium)).lineLimit(1)
                    Text(detail).dockFont(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(hovering ? 0.1 : 0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .onHover { hovering = $0 }
        .help(toggle.title)
    }
}

private struct BrightnessRow: View {
    let value: Float
    let onChange: (Float) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sun.min.fill").foregroundStyle(.secondary)
            Slider(value: Binding(get: { Double(value) }, set: { onChange(Float($0)) }), in: 0...1)
                .controlSize(.small)
            Image(systemName: "sun.max.fill").foregroundStyle(.secondary)
        }
        .dockFont(.system(size: 12))
        .padding(.horizontal, 4)
        .help("Built-in display brightness")
    }
}
