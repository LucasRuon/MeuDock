import AppKit
import Combine
import CoreAudio
import SwiftUI

// Volume and brightness Live Activities (F6.3.3): the keys are handled here, with an event tap
// (Accessibility), and the level appears at the dock edge in place of the macOS indicator. A tap that
// doesn't exist holds no key: without the permission, with the option off or with MeuDock closed,
// macOS goes back to handling them on its own.

enum LevelKey {
    case volumeUp, volumeDown, mute, brightnessUp, brightnessDown

    var isVolume: Bool { self == .volumeUp || self == .volumeDown || self == .mute }
    var goesUp: Bool { self == .volumeUp || self == .brightnessUp }

    /// `NX_KEYTYPE_*` of the system events.
    init?(mediaCode: Int) {
        switch mediaCode {
        case 0: self = .volumeUp
        case 1: self = .volumeDown
        case 2: self = .brightnessUp
        case 3: self = .brightnessDown
        case 7: self = .mute
        default: return nil
        }
    }

    /// Some Apple keyboards send brightness as a regular key.
    init?(keyCode: Int64) {
        switch keyCode {
        case 144: self = .brightnessUp
        case 145: self = .brightnessDown
        default: return nil
        }
    }
}

enum LevelStyle: String, CaseIterable, Identifiable {
    case bar, steps, ring
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bar: return String(localized: "Bar")
        case .steps: return String(localized: "Steps")
        case .ring: return String(localized: "Ring")
        }
    }
    var size: CGSize {
        switch self {
        case .bar, .steps: return CGSize(width: 252, height: 44)
        case .ring: return CGSize(width: 118, height: 52)
        }
    }
}

struct LevelItem: Equatable {
    enum Kind: Equatable { case volume, brightness }
    var kind: Kind
    var value: Float
    var muted = false
    /// Symbol of the output, when it isn't the speaker (headphones, TV).
    var deviceSymbol: String?
    /// Changes when a key is pressed with the level already at the end: the capsule gives a jolt.
    var bumps = 0
}

/// Level math, without touching the system.
enum LevelMath {
    /// The next step, on the 1/16 grid (or 1/64 with ⇧⌥), as with the macOS keys.
    static func step(_ value: Float, up: Bool, fine: Bool) -> Float {
        let grid: Float = fine ? 64 : 16
        let position = min(max(value, 0), 1) * grid
        // Tolerance: the device returns the step with a small rounding error.
        let next = up ? floor(position + 0.1) + 1 : ceil(position - 0.1) - 1
        return min(max(next / grid, 0), 1)
    }
}

// MARK: Key tap

/// Tap on its own thread. Lives only once: to change mode, another one is created.
private final class LevelKeyTap {
    struct Config: Equatable {
        var volume: Bool
        var brightness: Bool
        /// Only watch, because another app already handles the keys.
        var observeOnly: Bool
        /// Also the regular brightness keys (needs Input Monitoring).
        var plainKeys: Bool
    }
    struct Press {
        let key: LevelKey
        let fine: Bool
        let shift: Bool
        let isRepeat: Bool
    }

    private static let debug = ProcessInfo.processInfo.environment["MEUDOCK_DEBUG"] != nil
    private let config: Config
    private let onPress: (Press) -> Void
    private let onFailure: () -> Void
    private let lock = NSLock()
    private var port: CFMachPort?
    private var loop: CFRunLoop?
    private var stopped = false
    // Only on the tap thread.
    private var held: Set<Int64> = []
    private var lastRoute: (key: LevelKey, plain: Bool, time: UInt64)?

    init(config: Config, onPress: @escaping (Press) -> Void, onFailure: @escaping () -> Void) {
        self.config = config
        self.onPress = onPress
        self.onFailure = onFailure
    }

    func start() {
        // The thread holds the object until the loop ends.
        let thread = Thread { self.run() }
        thread.name = "MeuDock.levelTap"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        lock.lock()
        stopped = true
        let port = self.port, loop = self.loop
        self.port = nil
        lock.unlock()
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let loop { CFRunLoopStop(loop) }
    }

    private func run() {
        var mask = CGEventMask(1) << 14  // NX_SYSDEFINED
        if config.plainKeys {
            mask |= CGEventMask(1) << CGEventType.keyDown.rawValue | CGEventMask(1) << CGEventType.keyUp.rawValue
        }
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            return Unmanaged<LevelKeyTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
        }
        // To only watch, at the event entry point: before the other app's tap, which consumes the key.
        guard let port = CGEvent.tapCreate(
            tap: config.observeOnly ? .cghidEventTap : .cgSessionEventTap, place: .headInsertEventTap,
            options: config.observeOnly ? .listenOnly : .defaultTap,
            eventsOfInterest: mask, callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            NSLog("MeuDock: volume and brightness key tap refused")
            DispatchQueue.main.async { self.onFailure() }
            return
        }
        lock.lock()
        if stopped { lock.unlock(); CFMachPortInvalidate(port); return }
        self.port = port
        loop = CFRunLoopGetCurrent()
        // Scheduled before releasing the lock: a `stop` right after still wakes this loop.
        CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        lock.unlock()
        // In short turns: a `stop` between the lock and the start of the loop is not lost.
        while !isStopped { CFRunLoopRunInMode(.defaultMode, 30, false) }
    }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        let key: LevelKey, isDown: Bool, isRepeat: Bool, plain: Bool, heldID: Int64
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            lock.lock(); let port = self.port; lock.unlock()
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return pass
        case .keyDown, .keyUp:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            guard let found = LevelKey(keyCode: code) else { return pass }
            (key, plain, heldID) = (found, true, 1000 + code)
            isDown = type == .keyDown
            isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        default:
            // subtype 8 (media keys): code in the high 16 bits, state (0xA pressed) and repeat below.
            guard type.rawValue == 14, let system = NSEvent(cgEvent: event), system.subtype.rawValue == 8 else { return pass }
            let code = (system.data1 & 0xFFFF_0000) >> 16
            guard let found = LevelKey(mediaCode: code) else { return pass }
            (key, plain, heldID) = (found, false, Int64(code))
            isDown = (system.data1 & 0xFF00) >> 8 == 0xA
            isRepeat = system.data1 & 1 != 0
        }
        guard key.isVolume ? config.volume : config.brightness else { return pass }
        if !isDown {
            // Only holds the "release" of a key whose "press" stayed here.
            return held.remove(heldID) != nil && !config.observeOnly ? nil : pass
        }
        let flags = event.flags
        let shift = flags.contains(.maskShift), option = flags.contains(.maskAlternate)
        // ⌘ and ⌃ have other uses in the system, and ⌥ alone opens System Settings.
        if flags.contains(.maskCommand) || flags.contains(.maskControl) || (option && !shift) { return pass }
        held.insert(heldID)
        // The same key press can arrive through both paths: the first one counts.
        let now = DispatchTime.now().uptimeNanoseconds
        if let last = lastRoute, last.key == key, last.plain != plain, now - last.time < 80_000_000 {
            return config.observeOnly ? pass : nil
        }
        lastRoute = (key, plain, now)
        if Self.debug { NSLog("MeuDock: level key \(key) plain=\(plain) repeat=\(isRepeat)") }
        let press = Press(key: key, fine: shift && option, shift: shift && !option, isRepeat: isRepeat)
        DispatchQueue.main.async { self.deliver(press) }
        return config.observeOnly ? pass : nil
    }

    private func deliver(_ press: Press) {
        if !isStopped { onPress(press) }
    }
}

// MARK: Brightness

/// Brightness of the displays macOS can adjust (the built-in one and Apple's).
enum DisplayBrightness {
    private typealias Can = @convention(c) (CGDirectDisplayID) -> Bool
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let handle, let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }
    private static let can = symbol("DisplayServicesCanChangeBrightness", as: Can.self)
    private static let get = symbol("DisplayServicesGetBrightness", as: Get.self)
    private static let set = symbol("DisplayServicesSetBrightness", as: Set.self)

    /// The display under the pointer, if it can be adjusted; otherwise the built-in one or the first that can.
    static func target() -> CGDirectDisplayID? {
        guard let can, set != nil else { return nil }
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        let mouse = NSEvent.mouseLocation
        let under = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
        let ids = NSScreen.screens.compactMap { ($0.deviceDescription[key] as? NSNumber)?.uint32Value }.filter { can($0) }
        if let id = (under?.deviceDescription[key] as? NSNumber)?.uint32Value, ids.contains(id) { return id }
        return ids.first { CGDisplayIsBuiltin($0) != 0 } ?? ids.first
    }

    static func read(_ display: CGDirectDisplayID) -> Float? {
        var value: Float = 0
        guard let get, get(display, &value) == 0 else { return nil }
        return value
    }

    @discardableResult
    static func write(_ display: CGDirectDisplayID, _ value: Float) -> Bool {
        guard let set else { return false }
        return set(display, min(max(value, 0), 1)) == 0
    }
}

// MARK: Center

@MainActor
final class LevelActivityCenter: ObservableObject {
    static let shared = LevelActivityCenter()

    enum KeyStatus: Equatable {
        case off, needsAccessibility, active, observing(String)
    }

    @Published var showVolume: Bool { didSet { save(showVolume, "liveVolume"); update() } }
    @Published var showBrightness: Bool { didSet { save(showBrightness, "liveBrightness"); update() } }
    /// Volume changes made elsewhere (Control Center, headphones, another app).
    @Published var showExternal: Bool { didSet { save(showExternal, "liveVolumeExternal") } }
    /// Show also when MeuNotch or NotchNook handles the keys.
    @Published var showWithNotch: Bool { didSet { save(showWithNotch, "liveLevelsWithNotch"); update() } }
    @Published var style: LevelStyle {
        didSet { UserDefaults.standard.set(style.rawValue, forKey: "liveLevelStyle"); preview() }
    }
    @Published private(set) var status: KeyStatus = .off
    @Published private(set) var item: LevelItem?

    private static let duration: TimeInterval = 1.6
    private let panel = LiveActivityPanel<LevelActivityView>(level: .popUpMenu, clickable: false, fade: 0.12)
    private var tap: LevelKeyTap?
    private var tapConfig: LevelKeyTap.Config?
    private var hideWork: DispatchWorkItem?
    /// Jolts since launch: never goes back to zero, or the reused view would jolt for no reason.
    private var bumpCount = 0
    private var cancellables: Set<AnyCancellable> = []
    private var started = false
    /// Last volume key handled here: the Core Audio notice that comes from it doesn't count as external.
    private var lastVolumeKey = Date.distantPast
    /// Recent targets: with the key held down, the device reading may still be the old one.
    private var volumeTarget: (device: AudioObjectID, value: Float, time: Date)?
    private var brightnessTarget: (display: CGDirectDisplayID, value: Float, time: Date)?
    /// Volume before mute, for outputs without their own mute.
    private var savedVolume: [AudioObjectID: Float] = [:]
    private var feedbackSound: NSSound?

    var isShowing: Bool { item != nil }

    private init() {
        let defaults = UserDefaults.standard
        showVolume = defaults.object(forKey: "liveVolume") as? Bool ?? true
        showBrightness = defaults.object(forKey: "liveBrightness") as? Bool ?? true
        showExternal = defaults.object(forKey: "liveVolumeExternal") as? Bool ?? true
        showWithNotch = defaults.object(forKey: "liveLevelsWithNotch") as? Bool ?? true
        style = LevelStyle(rawValue: defaults.string(forKey: "liveLevelStyle") ?? "") ?? .bar
    }

    private func save(_ value: Bool, _ key: String) { UserDefaults.standard.set(value, forKey: key) }

    func start() {
        guard !started else { return }
        started = true
        SoundStore.shared.onOutputLevel = { [weak self] in
            MainActor.assumeIsolated { self?.outputLevelChanged() }
        }
        // The permission changed in System Settings (the new value only takes effect a moment later).
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { self?.update() } }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
        // Apps without a Dock icon (MeuNotch) don't post the launch notification; the app list does.
        NSWorkspace.shared.publisher(for: \.runningApplications)
            .map { _ in Self.notchApp() }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
            .store(in: &cancellables)
        update()
    }

    /// App that also replaces the macOS indicator, if it is open. Two apps consuming the same key
    /// fight; the one in the notch keeps it and the dock only follows along.
    private nonisolated static func notchApp() -> String? {
        if ProcessInfo.processInfo.environment["MEUDOCK_DEBUG_LEVELS"] == "own" { return nil }
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier else { continue }
            if id == "com.lucasruon.MeuNotch" { return "MeuNotch" }
            if id.hasPrefix("com.getnotchnook") { return "NotchNook" }
        }
        return nil
    }

    /// Turns the tap on, swaps it or turns it off according to the settings, the permission and the other apps.
    func update() {
        guard started else { return }
        let on = LiveActivityCenter.shared.enabled
        if on && showVolume { SoundStore.shared.start() }
        let sound = SoundStore.shared
        let notch = Self.notchApp()
        var config = LevelKeyTap.Config(
            volume: on && showVolume, brightness: on && showBrightness,
            observeOnly: notch != nil, plainKeys: false)
        if notch != nil && !showWithNotch { config.volume = false; config.brightness = false }
        let wanted = config.volume || config.brightness
        // With nothing to adjust (monitor without volume, lid closed), the key stays with macOS.
        if !sound.canSetVolume { config.volume = false }
        if DisplayBrightness.target() == nil { config.brightness = false }
        // The query sometimes says "no" while a tap is being born: after the first "yes", don't swap the tap
        // because of that.
        config.plainKeys = config.brightness && (tapConfig?.plainKeys == true || CGPreflightListenEventAccess())

        let trusted = WindowRegistry.isTrusted
        let next: LevelKeyTap.Config? = trusted && (config.volume || config.brightness) ? config : nil
        if next != tapConfig {
            NSLog("MeuDock: level keys volume=\(next?.volume ?? false) brightness=\(next?.brightness ?? false) observeOnly=\(next?.observeOnly ?? false) plainKeys=\(next?.plainKeys ?? false)")
            tap?.stop()
            tap = nil
            tapConfig = next
            if let next {
                let new = LevelKeyTap(
                    config: next,
                    onPress: { [weak self] press in MainActor.assumeIsolated { self?.pressed(press, observeOnly: next.observeOnly) } },
                    onFailure: { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self, self.tapConfig == next else { return }
                            self.tap = nil
                            self.tapConfig = nil
                            self.status = .needsAccessibility
                        }
                    })
                tap = new
                new.start()
            }
        }
        let status: KeyStatus
        if !wanted { status = .off } else if !trusted { status = .needsAccessibility }
        else if let notch { status = .observing(notch) } else { status = .active }
        if status != self.status { self.status = status }
        if let item, !on || !(item.kind == .volume ? showVolume : showBrightness) { hide() }
    }

    // MARK: Keys

    private func pressed(_ press: LevelKeyTap.Press, observeOnly: Bool) {
        if observeOnly {
            // The other app changes the level; here only the result is read.
            for delay in [0.08, 0.3] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    MainActor.assumeIsolated { self?.showCurrent(press.key.isVolume ? .volume : .brightness) }
                }
            }
            return
        }
        if press.key.isVolume { applyVolume(press) } else { applyBrightness(press) }
    }

    private func applyVolume(_ press: LevelKeyTap.Press) {
        guard let device = CoreAudioHW.defaultDevice(input: false) else { return }
        let now = Date()
        lastVolumeKey = now
        var current = CoreAudioHW.volume(device, input: false) ?? 0
        if let target = volumeTarget, target.device == device, now.timeIntervalSince(target.time) < 0.4 { current = target.value }
        let hardwareMute = CoreAudioHW.isMuted(device, input: false)
        var muted = hardwareMute ?? (savedVolume[device] != nil && current == 0)
        var atLimit = false

        if press.key == .mute {
            if press.isRepeat { return }
            muted.toggle()
            if hardwareMute != nil {
                CoreAudioHW.setMuted(device, input: false, muted)
            } else if muted {
                savedVolume[device] = current
                CoreAudioHW.setVolume(device, input: false, 0)
            } else {
                current = savedVolume.removeValue(forKey: device) ?? current
                CoreAudioHW.setVolume(device, input: false, current)
            }
        } else {
            if hardwareMute == nil, muted { current = savedVolume.removeValue(forKey: device) ?? current }
            let next = LevelMath.step(current, up: press.key.goesUp, fine: press.fine)
            atLimit = next == current && !muted
            if muted && next > 0 {
                CoreAudioHW.setMuted(device, input: false, false)
                muted = false
            }
            CoreAudioHW.setVolume(device, input: false, next)
            current = next
            if !press.isRepeat { playFeedback(inverted: press.shift) }
        }
        volumeTarget = (device, current, now)
        show(volumeItem(value: current, muted: muted), bump: atLimit)
    }

    private func applyBrightness(_ press: LevelKeyTap.Press) {
        guard let display = DisplayBrightness.target(), var current = DisplayBrightness.read(display) else { return }
        let now = Date()
        if let target = brightnessTarget, target.display == display, now.timeIntervalSince(target.time) < 0.4 { current = target.value }
        let next = LevelMath.step(current, up: press.key.goesUp, fine: press.fine)
        DisplayBrightness.write(display, next)
        brightnessTarget = (display, next, now)
        show(LevelItem(kind: .brightness, value: next), bump: next == current)
    }

    /// The macOS "pop" sound when changing the volume, if enabled in System Settings (⇧ inverts it).
    private func playFeedback(inverted: Bool) {
        let on = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["com.apple.sound.beep.feedback"] as? Int == 1
        guard on != inverted else { return }
        if feedbackSound == nil {
            feedbackSound = NSSound(contentsOfFile: "/System/Library/LoginPlugins/BezelServices.loginPlugin/Contents/Resources/volume.aiff", byReference: true)
        }
        feedbackSound?.stop()
        feedbackSound?.play()
    }

    // MARK: Show

    private func volumeItem(value: Float, muted: Bool) -> LevelItem {
        let symbol = SoundStore.shared.output?.symbol
        let plain = ["laptopcomputer", "hifispeaker", "speaker.wave.2"]
        return LevelItem(kind: .volume, value: value, muted: muted, deviceSymbol: symbol.flatMap { plain.contains($0) ? nil : $0 })
    }

    private func showCurrent(_ kind: LevelItem.Kind) {
        switch kind {
        case .volume:
            guard let device = CoreAudioHW.defaultDevice(input: false), let value = CoreAudioHW.volume(device, input: false) else { return }
            show(volumeItem(value: value, muted: CoreAudioHW.isMuted(device, input: false) ?? false))
        case .brightness:
            guard let display = DisplayBrightness.target(), let value = DisplayBrightness.read(display) else { return }
            show(LevelItem(kind: .brightness, value: value))
        }
    }

    /// Core Audio reported that the output volume or mute changed, or that the output is another one.
    private func outputLevelChanged() {
        update()  // new output may have no volume
        guard SoundStore.shared.outputLevelMoved, LiveActivityCenter.shared.enabled, showVolume, showExternal else { return }
        if Self.notchApp() != nil && !showWithNotch { return }
        guard Date().timeIntervalSince(lastVolumeKey) > 0.7 else { return }
        // Whoever is dragging the slider in the sound panel already sees the level.
        if WidgetPanelController.shared.isVisible, WidgetPanelController.shared.kind == .sound { return }
        show(volumeItem(value: SoundStore.shared.volume, muted: SoundStore.shared.muted))
    }

    /// Shows the current level with the style chosen in Settings.
    private func preview() {
        guard started, LiveActivityCenter.shared.enabled, showVolume || showBrightness else { return }
        showCurrent(showVolume ? .volume : .brightness)
    }

    private func show(_ next: LevelItem, bump: Bool = false) {
        var next = next
        if bump { bumpCount += 1 }
        next.bumps = bumpCount
        item = next
        // The agents capsule moves out of the way while the level is shown.
        LiveActivityCenter.shared.levelVisibilityChanged()
        // Always redraws: the style, the place or an open panel may have changed with the same level.
        panel.show(LevelActivityView(item: next, style: style), size: style.size,
                   position: LiveActivityCenter.shared.position, followPointer: true)
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.hide() } }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration, execute: work)
    }

    private func hide() {
        hideWork?.cancel()
        hideWork = nil
        item = nil
        panel.hide()
        LiveActivityCenter.shared.levelVisibilityChanged()
    }

    // MARK: Test

    /// "level-volume-60", "level-brightness-30", "level-mute-60", "level-limit-100": only draws, without
    /// touching the level.
    func debugShow(_ text: String) {
        let parts = text.split(separator: "-")
        guard parts.count == 2, let percent = Float(parts[1]) else { return }
        switch parts[0] {
        case "volume": show(volumeItem(value: percent / 100, muted: false))
        case "mute": show(volumeItem(value: percent / 100, muted: true))
        case "limit": show(volumeItem(value: percent / 100, muted: false), bump: true)
        case "brightness": show(LevelItem(kind: .brightness, value: percent / 100))
        default: break
        }
    }
}

// MARK: Visual

struct LevelActivityView: View {
    let item: LevelItem
    let style: LevelStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var push: CGFloat = 0

    private var shown: CGFloat { item.muted ? 0 : CGFloat(min(max(item.value, 0), 1)) }
    private var tint: Color { item.kind == .brightness ? .yellow : (item.muted ? .secondary : Color.dockAccent) }

    var body: some View {
        Group {
            switch style {
            case .bar, .steps:
                HStack(spacing: 10) {
                    icon.frame(width: 26)
                    if style == .bar { bar } else { steps }
                    number.frame(width: 36, alignment: .trailing)
                }
                .padding(.leading, 12)
                .padding(.trailing, 14)
            case .ring:
                HStack(spacing: 10) {
                    ring
                    number.frame(width: 36, alignment: .leading)
                }
                .padding(.leading, 8)
                .padding(.trailing, 10)
            }
        }
        // Volume and brightness are separate drawings: one doesn't turn into the other mid-animation.
        .id(item.kind)
        .transition(.identity)
        .frame(width: style.size.width - 4, height: style.size.height - 4)
        .dockThemed()
        .background(DockGlass(cornerRadius: (style.size.height - 4) / 2))
        .dockOutline(Color.primary.opacity(0.12), cornerRadius: (style.size.height - 4) / 2)
        .scaleEffect(x: 1 + push * 0.012, y: 1 - push * 0.05)
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.85), value: shown)
        .onChange(of: item.bumps) { _, _ in
            guard !reduceMotion else { return }
            push = 1
            withAnimation(.spring(response: 0.3, dampingFraction: 0.4)) { push = 0 }
        }
        .frame(width: style.size.width, height: style.size.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.kind == .volume ? "Volume" : "Brightness")
        .accessibilityValue(item.muted ? "Mute" : "\(Int((item.value * 100).rounded()))%")
    }

    private var symbol: String {
        switch item.kind {
        case .brightness: return item.value < 0.5 ? "sun.min.fill" : "sun.max.fill"
        case .volume:
            if item.muted || item.value <= 0 { return "speaker.slash.fill" }
            if let device = item.deviceSymbol { return device }
            return item.value < 0.34 ? "speaker.wave.1.fill" : item.value < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        }
    }

    private var icon: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(item.muted ? Color.secondary : Color.primary)
            .contentTransition(.symbolEffect(.replace))
    }

    private var number: some View {
        Text(item.muted ? "Mute" : "\(Int((item.value * 100).rounded()))%")
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
    }

    private var bar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.14))
                Capsule().fill(tint).frame(width: shown == 0 ? 0 : max(geo.size.width * shown, 7))
            }
        }
        .frame(height: 7)
    }

    /// The 16 steps of the keys; with ⇧⌥ the last one lights partially.
    private var steps: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<16, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.primary.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 1.5).fill(tint)
                            .opacity(min(max(Double(shown) * 16 - Double(index), 0), 1))
                    )
            }
        }
        .frame(height: 12)
    }

    private var ring: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.14), lineWidth: 3.5)
            Circle().trim(from: 0, to: shown)
                .stroke(tint, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            icon.scaleEffect(0.85)
        }
        .padding(2)
        .frame(width: 36, height: 36)
    }
}

// MARK: Settings

/// Volume and brightness rows inside the "Live Activities" section.
struct LevelActivitySettingsRows: View {
    @ObservedObject private var levels = LevelActivityCenter.shared

    var body: some View {
        Toggle("Volume", isOn: $levels.showVolume)
        Toggle("Volume changed outside the keys", isOn: $levels.showExternal).disabled(!levels.showVolume)
        Toggle("Brightness", isOn: $levels.showBrightness)
        Picker("Volume and brightness style", selection: $levels.style) {
            ForEach(LevelStyle.allCases) { Text($0.title).tag($0) }
        }
        .disabled(!levels.showVolume && !levels.showBrightness)
        Toggle("Also show with MeuNotch or NotchNook open", isOn: $levels.showWithNotch)
        note
            .font(.caption)
            .onAppear { levels.update() }
    }

    @ViewBuilder private var note: some View {
        switch levels.status {
        case .needsAccessibility:
            Text("Accessibility is missing (in the Permissions pane): without it the keys stay with macOS, which shows its own indicator. Volume changed elsewhere still shows up.")
                .foregroundStyle(.orange)
        case .observing(let app):
            Text("\(app) is open and handles the keys: its indicator stays, and the dock only follows along. Without it, the dock replaces the macOS indicator.")
                .foregroundStyle(.secondary)
        case .active, .off:
            Text("Volume and brightness from the keys show on the dock instead of the macOS indicator; turning one off brings back the macOS one. ⇧⌥ moves a quarter step. On a monitor without volume or brightness control, the key stays with macOS.")
                .foregroundStyle(.secondary)
        }
    }
}
