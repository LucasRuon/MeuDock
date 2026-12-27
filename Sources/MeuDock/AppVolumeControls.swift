import AppKit
import Carbon.HIToolbox
import SwiftUI

// Level meter and global shortcuts for per-app volume (F12.4).

// MARK: Math

enum AppMeter {
    /// Bottom of the bar: what is 60 dB below maximum does not show.
    static let floor: Float = -60
    /// How much the bar may fall between two readings.
    static let fall: Float = 0.1
    static let interval: TimeInterval = 1.0 / 15

    /// Peak (0 to 1) to bar length (0 to 1), in decibels.
    static func level(peak: Float) -> Float {
        guard peak.isFinite, peak > 0 else { return 0 }
        return min(max(1 - 20 * log10(peak) / floor, 0), 1)
    }

    /// Rises at once and falls gradually, down to zero on silence.
    static func next(previous: Float, peak: Float) -> Float {
        let value = max(level(peak: peak), previous - fall)
        return value < 0.001 ? 0 : value
    }
}

enum AppVolumeKeys {
    /// Shortcut step, in percentage points.
    static let step: Float = 5

    /// The next multiple of 5 points, from 0 to 400%: this way the shortcuts always pass through 100%.
    static func stepped(_ gain: Float, up: Bool) -> Float {
        let position = AppGain.clamped(gain) * 100 / step
        // Tolerance: 0.55 * 20 does not give exactly 11.
        let next = up ? Foundation.floor(position + 0.01) + 1 : ceil(position - 0.01) - 1
        return AppGain.clamped(next * step / 100)
    }

    /// Which app the shortcuts act on, among those playing (with the moment each started): the frontmost
    /// one; if it is not playing, the one that started last. On a tie, the first identifier.
    static func target(playing: [String: Date], front: String?) -> String? {
        if let front, playing[front] != nil { return front }
        return playing.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key
    }
}

// MARK: Meter

/// Level of each app with a tap. Kept outside `AppVolumeMixer` so only the bars redraw.
final class AppLevels: ObservableObject {
    static let shared = AppLevels()

    @Published private(set) var levels: [String: Float] = [:]
    private var timer: Timer?
    private var reading = false

    /// Reads only between `start` and `stop` (sound panel open).
    func start(read: @escaping (@escaping ([String: Float]) -> Void) -> Void) {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: AppMeter.interval, repeats: true) { [weak self] _ in
            // The engine queue may take a while setting up a device: don't pile up readings.
            guard let self, !self.reading else { return }
            self.reading = true
            read { peaks in
                self.reading = false
                if self.timer != nil { self.take(peaks) }
            }
        }
        RunLoop.main.add(timer, forMode: .common) // keeps going while the slider is dragged
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        levels = [:]
    }

    private func take(_ peaks: [String: Float]) {
        var next: [String: Float] = [:]
        for (id, peak) in peaks { next[id] = AppMeter.next(previous: levels[id] ?? 0, peak: peak) }
        if next != levels { levels = next }
    }
}

/// The bar of an app with a tap; without a tap there is nothing
/// to measure, and the row only says if it plays.
struct AppLevelBar: View {
    let id: String
    let name: String
    @ObservedObject private var meter = AppLevels.shared

    var body: some View {
        if let level = meter.levels[id] {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule().fill(Color.dockAccent).frame(width: geo.size.width * CGFloat(level))
                }
            }
            .frame(height: 3)
            .accessibilityElement()
            .accessibilityLabel("\(name) level")
            .accessibilityValue("\(Int((level * 100).rounded()))%")
        }
    }
}

// MARK: Shortcuts

/// The three global shortcuts. They ship with no keys, that is, turned off.
final class AppVolumeShortcuts: ObservableObject, HotKeyStore {
    static let shared = AppVolumeShortcuts()

    enum Action: String, CaseIterable, Identifiable {
        case up, down, mute
        var id: String { rawValue }
        var title: String {
            switch self {
            case .up: return String(localized: "Turn the app up")
            case .down: return String(localized: "Turn the app down")
            case .mute: return String(localized: "Mute the app")
            }
        }
    }

    @Published private(set) var shortcuts: [String: WorkspaceShortcut]
    /// Actions whose shortcut the system refused.
    @Published private(set) var refused: Set<String> = []
    private var hotKeys: [GlobalHotKey] = []
    private let defaults: UserDefaults
    static let toastID = "appvolume"
    private static let key = "appVolumeShortcuts"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        shortcuts = defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([String: WorkspaceShortcut].self, from: $0) } ?? [:]
    }

    func registerHotKeys() {
        hotKeys = []
        var refused: Set<String> = []
        for action in Action.allCases {
            guard let shortcut = shortcuts[action.id] else { continue }
            if let key = GlobalHotKey(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers,
                                      handler: { [weak self] in self?.perform(action) }) {
                hotKeys.append(key)
            } else {
                refused.insert(action.id)
            }
        }
        if refused != self.refused { self.refused = refused }
        // To know who started playing last, you need to be tracking before the shortcut.
        if !shortcuts.isEmpty { AppVolumeMixer.shared.watch() }
    }

    func suspendHotKeys() { hotKeys = [] }

    /// Which of these shortcuts uses the keys.
    func owner(of shortcut: WorkspaceShortcut, except id: String? = nil) -> String? {
        Action.allCases.first { $0.id != id && shortcut.sameKeys(as: shortcuts[$0.id]) }?.title
    }

    @discardableResult
    func setShortcut(_ shortcut: WorkspaceShortcut?, for id: String) -> String? {
        if let shortcut, let owner = owner(of: shortcut, except: id) ?? WorkspaceStore.shared.owner(of: shortcut) { return owner }
        shortcuts[id] = shortcut
        defaults.set(try? JSONEncoder().encode(shortcuts), forKey: Self.key)
        registerHotKeys()
        return nil
    }

    /// Changes the volume of the current target app and shows its name and the new value.
    func perform(_ action: Action) {
        guard AppVolumeMixer.isAvailable else { return }
        let mixer = AppVolumeMixer.shared
        mixer.watch()
        guard let row = mixer.shortcutTarget() else {
            announce(title: String(localized: "Volume per app"), message: String(localized: "No app is playing sound."),
                     symbol: "speaker.slash")
            return
        }
        if mixer.permission == .denied {
            announce(title: row.name, message: String(localized: "No permission to capture system audio."),
                     symbol: "exclamationmark.triangle.fill")
            return
        }
        if mixer.outputUnsupported && row.output == nil {
            announce(title: row.name, message: String(localized: "Paused: per-app volume doesn't work with AirPlay outputs."),
                     symbol: "airplayaudio")
            return
        }
        let muted: Bool, volume: Float
        switch action {
        case .mute:
            mixer.toggleMute(row.id)
            (muted, volume) = (!row.muted, row.volume)
        case .up, .down:
            volume = AppVolumeKeys.stepped(row.volume, up: action == .up)
            mixer.setVolume(volume, for: row.id)
            muted = row.muted && volume == 0
        }
        let value = muted ? String(localized: "Mute") : "\(Int((volume * 100).rounded()))%"
        announce(title: row.name, message: value,
                 symbol: muted || volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
        NSLog("MeuDock: volume shortcut \(action.rawValue) on \(row.id): \(value)")
    }

    /// Does not take the place of another alert (an agent's request, for example).
    private func announce(title: String, message: String, symbol: String) {
        let toast = DockToast.shared
        guard toast.currentID == nil || toast.currentID == Self.toastID else { return }
        toast.show(id: Self.toastID, kind: .sound, symbol: symbol, tint: .accentColor, title: title, message: message,
                   actions: [], duration: 1.6)
    }
}

// MARK: Settings

struct AppVolumeShortcutsSection: View {
    @ObservedObject private var store = AppVolumeShortcuts.shared

    var body: some View {
        Section("Per-app volume shortcuts") {
            ForEach(AppVolumeShortcuts.Action.allCases) { action in
                ShortcutRow(label: action.title, id: action.id, shortcut: store.shortcuts[action.id],
                            removable: true, store: store)
            }
            Text("They act on the app that is playing: the frontmost one or, if it is silent, the one that started last. Each press changes 5 points.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
