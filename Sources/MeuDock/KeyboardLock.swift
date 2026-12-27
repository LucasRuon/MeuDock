import AppKit

/// Locks the keyboard by swallowing keys in an "event tap", to clean the keyboard without typing anything.
/// The mouse stays free. The tap dies with the process, and if the main thread stalls the system
/// disables it: in neither case does the keyboard stay stuck.
final class KeyboardLock {
    static let shared = KeyboardLock()

    /// Mark on test keys (see `testSeconds`).
    static let testMark: Int64 = 0x4D44

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var expiry: Timer?
    private var observers: [NSObjectProtocol] = []
    var onChange: ((Bool) -> Void)?

    /// Test: with `MEUDOCK_DEBUG_KEYLOCK=<seconds>` only the marked synthetic keys are swallowed
    /// (real ones pass) and the lock releases after that time.
    private let testSeconds: TimeInterval? = {
        let environment = ProcessInfo.processInfo.environment
        guard environment["MEUDOCK_DEBUG"] != nil else { return nil }
        return environment["MEUDOCK_DEBUG_KEYLOCK"].flatMap(TimeInterval.init)
    }()

    /// False without the Accessibility permission.
    func lock() -> Bool {
        guard tap == nil else { return true }
        guard AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) else { return false }
        // Keys, modifiers and the special keys (volume, brightness, media: NX_SYSDEFINED).
        let types = [CGEventType.keyDown.rawValue, CGEventType.keyUp.rawValue, CGEventType.flagsChanged.rawValue, 14]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, info in
                let lock = Unmanaged<KeyboardLock>.fromOpaque(info!).takeUnretainedValue()
                return lock.swallows(type, event) ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        let expiry = Timer(timeInterval: testSeconds ?? 300, repeats: false) { [weak self] _ in self?.unlock() }
        RunLoop.main.add(expiry, forMode: .common)
        self.expiry = expiry
        // On the lock screen and in sleep the password needs the keyboard.
        observers = [
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in self?.unlock() },
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.unlock() },
        ]
        onChange?(true)
        return true
    }

    func unlock() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(tap)
        self.tap = nil
        source = nil
        expiry?.invalidate()
        expiry = nil
        observers.forEach {
            DistributedNotificationCenter.default().removeObserver($0)
            NSWorkspace.shared.notificationCenter.removeObserver($0)
        }
        observers = []
        onChange?(false)
    }

    private func swallows(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        if type == .tapDisabledByUserInput { return false }
        if testSeconds != nil, event.getIntegerValueField(.eventSourceUserData) != Self.testMark { return false }
        // Of the system events, only the special key ones (subtype 8).
        if type.rawValue == 14 { return NSEvent(cgEvent: event)?.subtype.rawValue == 8 }
        return true
    }
}
