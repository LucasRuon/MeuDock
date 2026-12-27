import AppKit
import Combine
import CoreAudio
import SwiftUI

// Per-app volume (F9.1): a Core Audio process tap mutes the app at the output and MeuDock plays its
// sound again, with the chosen gain and the equalizer (F12.2), on the system output or on the chosen
// device (F12.3). A tap exists only for an app with a setting.

// MARK: Gain

/// Per-app volume math (F12.1). Gain goes from 0 to 4 (400%); 1 is the normal volume.
enum AppGain {
    static let maximum: Float = 4
    /// Where the limiter starts holding back the boosted sound.
    static let knee: Float = 0.89

    static func clamped(_ gain: Float) -> Float { gain.isFinite ? min(max(gain, 0), maximum) : 1 }

    /// What shows as "100%" is not saved and needs no tap.
    static func isNormal(_ gain: Float) -> Bool { abs(gain - 1) < 0.005 }

    /// Whether the setting changes the sound: volume other than 100%, a non-flat equalizer that is on, or a
    /// chosen device.
    static func needsTap(gain: Float, equalizer: EQSettings, routed: Bool = false) -> Bool {
        gain != 1 || equalizer.active || routed
    }

    /// Slider position (0 to 1) to gain: the left half goes from 0 to 100%, the right half from 100 to 400%,
    /// with a stop in the middle.
    static func gain(position: Float) -> Float {
        let position = min(max(position, 0), 1)
        if abs(position - 0.5) <= 0.015 { return 1 }
        return position < 0.5 ? position * 2 : 1 + (position - 0.5) * 2 * (maximum - 1)
    }

    static func position(gain: Float) -> Float {
        let gain = clamped(gain)
        return gain <= 1 ? gain / 2 : 0.5 + (gain - 1) / (maximum - 1) / 2
    }

    /// Soft limiter: up to the knee the sample passes unchanged; above it, it approaches 1.0 without passing it.
    /// Adapted from Voulum's `AppTap.render` (MIT, © 2026 Luciano dii Souza; `LICENSE-voulum.txt`).
    static func limit(_ sample: Float) -> Float {
        let level = abs(sample)
        guard level > knee else { return sample }
        let limited = knee + (1 - knee) * tanhf((level - knee) / (1 - knee))
        return sample < 0 ? -limited : limited
    }
}

// MARK: Output

/// Device chosen for an app (F12.3). Stores the UID, which survives disconnecting and restarting, and the
/// name, for the notice when the device is gone.
struct AppOutput: Codable, Equatable {
    var uid: String
    var name: String
}

/// A device that can be chosen.
struct AppOutputChoice: Identifiable, Equatable {
    let uid: String
    let name: String
    let symbol: String
    var id: String { uid }
}

enum AppRoute {
    /// AirPlay doesn't work with a tap; an aggregate can't go inside another aggregate (the tap's).
    static func canChoose(transport: UInt32) -> Bool {
        ![kAudioDeviceTransportTypeAirPlay, kAudioDeviceTransportTypeAggregate,
          kAudioDeviceTransportTypeAutoAggregate].contains(transport)
    }

    /// Where the tap plays, by UID. The chosen device wins; if it is gone, the system output is used.
    /// With no choice: where the app is playing, where it was playing (when idle it doesn't say), or the
    /// system output. `nil`: no tap (no output, or the only one left is AirPlay).
    static func device(chosen: String?, connected: Set<String>, current: String?, remembered: String?,
                       system: String?, airPlay: Set<String>) -> String? {
        let uid: String?
        if let chosen {
            uid = connected.contains(chosen) ? chosen : system
        } else {
            uid = current ?? remembered ?? system
        }
        return uid.flatMap { airPlay.contains($0) ? nil : $0 }
    }
}

// MARK: Permission

/// System audio recording (TCC). Without it the tap delivers only silence, and the tapped app would be mute.
/// There is no public API to query it, so this uses the TCC.framework functions.
enum AudioCapturePermission {
    enum State { case granted, denied, undecided }

    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    static var state: State {
        // Test: "granted" builds the tap without the permission (only silence arrives); "denied" shows the panel
        // notice.
        switch ProcessInfo.processInfo.environment["MEUDOCK_DEBUG_CAPTURE"] {
        case "granted": return .granted
        case "denied": return .denied
        default: break
        }
        guard let symbol = dlsym(handle, "TCCAccessPreflight") else { return .undecided }
        switch unsafeBitCast(symbol, to: Preflight.self)(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .undecided
        }
    }

    static func request(_ done: @escaping () -> Void) {
        guard let symbol = dlsym(handle, "TCCAccessRequest") else { return }
        unsafeBitCast(symbol, to: Request.self)(service, nil) { _ in DispatchQueue.main.async(execute: done) }
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: Who is playing

/// An app with sound, together with its helper processes (browsers, for example).
struct AudioApp {
    let id: String // bundle identifier
    let url: URL
    let name: String
    var processes: [AudioObjectID] = []
    var playing = false
    /// Device the app plays on, when it isn't the default output.
    var device: AudioObjectID?
}

enum AppVolumeDiscovery {
    static func processObjects() -> [AudioObjectID] {
        objects(CoreAudioHW.system, kAudioHardwarePropertyProcessObjectList)
    }

    static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var addr = CoreAudioHW.address(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var addr = CoreAudioHW.address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr ? value : 0
    }

    /// The "responsible" app for a helper process (Safari for WebKit, the browser for its helper).
    private static let responsiblePID: (@convention(c) (pid_t) -> pid_t)? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: (@convention(c) (pid_t) -> pid_t).self) }

    /// The outermost `.app` in the executable's path.
    private static func bundleURL(pid: pid_t) -> URL? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let parts = String(cString: buffer).components(separatedBy: "/")
        guard let index = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        return URL(fileURLWithPath: parts[...index].joined(separator: "/"), isDirectory: true)
    }

    private static func owner(of pid: pid_t) -> AudioApp? {
        var candidates = [pid]
        if let responsible = responsiblePID?(pid), responsible > 0, responsible != pid { candidates.insert(responsible, at: 0) }
        for candidate in candidates {
            guard let url = bundleURL(pid: candidate), let id = Bundle(url: url)?.bundleIdentifier else { continue }
            let name = NSRunningApplication(processIdentifier: candidate)?.localizedName
                ?? FileManager.default.displayName(atPath: url.path)
            return AudioApp(id: id, url: url, name: (name as NSString).deletingPathExtension)
        }
        return nil // system services, outside an .app
    }

    /// Apps with some audio process. `cache` avoids resolving each process's owner on every read.
    static func apps(cache: inout [AudioObjectID: AudioApp?]) -> [String: AudioApp] {
        let objects = processObjects()
        cache = cache.filter { objects.contains($0.key) }
        var apps: [String: AudioApp] = [:]
        for object in objects {
            let owner: AudioApp?
            if let known = cache[object] {
                owner = known
            } else {
                let pid = pid_t(bitPattern: uint32(object, kAudioProcessPropertyPID))
                owner = pid == getpid() ? nil : self.owner(of: pid)
                cache[object] = owner
            }
            guard let owner, owner.id != Bundle.main.bundleIdentifier else { continue }
            var app = apps[owner.id] ?? owner
            app.processes.append(object)
            if uint32(object, kAudioProcessPropertyIsRunningOutput) != 0 {
                app.playing = true
                app.device = app.device ?? self.objects(object, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput).first
            }
            apps[owner.id] = app
        }
        return apps
    }
}

// MARK: Engine

/// Gain read by the audio thread. `target` is written by the UI; the rest belongs to audio only.
final class TapGain {
    var target: Float
    var current: Float
    var inputPeak: Float = 0
    var outputPeak: Float = 0
    /// Peak for the panel meter (F12.4): reset on each read, without touching the `appvol-stats` ones.
    var meterPeak: Float = 0
    let equalizer = EQProcessor()
    /// Stereo copy of the tap's sound, where the equalizer works; larger frames go in chunks.
    static let chunk = 4096
    let scratch = UnsafeMutablePointer<Float>.allocate(capacity: TapGain.chunk * EQProcessor.channels)

    init(_ value: Float) {
        target = value; current = value
        scratch.initialize(repeating: 0, count: TapGain.chunk * EQProcessor.channels)
    }

    deinit { scratch.deallocate() }
}

/// A tapped app: tap + private aggregate device (the real output and the tap) + the loop that applies gain.
/// If MeuDock crashes, macOS destroys all three and the app goes back to playing on its own.
@available(macOS 14.2, *)
final class AppTapEngine {
    static let uidPrefix = "com.lucasruon.MeuDock.tap."

    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    let gain: TapGain
    /// The equalizer coefficients depend on the aggregate's sample rate.
    private var equalizer: EQSettings
    private var sampleRate: Double = 48_000
    private let queue: DispatchQueue
    private var rateListener: AudioObjectPropertyListenerBlock?

    init?(processes: [AudioObjectID], deviceUID: String, gain value: Float, equalizer: EQSettings, queue: DispatchQueue) {
        gain = TapGain(value)
        self.equalizer = equalizer
        self.queue = queue
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.name = "MeuDock"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped // muted only while this loop reads the tap
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr else { return nil }

        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MeuDock",
            kAudioAggregateDeviceUIDKey: Self.uidPrefix + description.uuid.uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: deviceUID,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: deviceUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
            kAudioAggregateDeviceTapAutoStartKey: true,
        ]
        guard AudioHardwareCreateAggregateDevice(config as CFDictionary, &aggregate) == noErr else { stop(); return nil }
        watchSampleRate()

        let gain = self.gain
        let status = AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregate, nil) { _, input, _, output, _ in
            Self.render(input, output, gain)
        }
        guard status == noErr, ioProc != nil else { stop(); return nil }
        useOnlyTapInput()
        guard AudioDeviceStart(aggregate, ioProc) == noErr else { stop(); return nil }
    }

    func setEqualizer(_ value: EQSettings) {
        guard value != equalizer else { return }
        equalizer = value
        gain.equalizer.update(value, sampleRate: sampleRate)
    }

    private func watchSampleRate() {
        var addr = CoreAudioHW.address(kAudioDevicePropertyNominalSampleRate)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.readSampleRate() }
        if AudioObjectAddPropertyListenerBlock(aggregate, &addr, queue, block) == noErr { rateListener = block }
        readSampleRate()
    }

    private func readSampleRate() {
        guard aggregate != kAudioObjectUnknown else { return }
        var addr = CoreAudioHW.address(kAudioDevicePropertyNominalSampleRate)
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        if AudioObjectGetPropertyData(aggregate, &addr, 0, nil, &size, &rate) == noErr, rate > 0 { sampleRate = rate }
        gain.equalizer.update(equalizer, sampleRate: sampleRate)
        if equalizer.active { NSLog("MeuDock: equalizer at \(Int(sampleRate)) Hz") }
    }

    /// Runs on the audio thread: no allocation and no lock that waits.
    static func render(_ input: UnsafePointer<AudioBufferList>, _ output: UnsafeMutablePointer<AudioBufferList>, _ gain: TapGain) {
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outputs = UnsafeMutableAudioBufferListPointer(output)
        for buffer in outputs { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }
        // The tap is the last input (the earlier ones are the device's own), in interleaved stereo.
        guard let tap = inputs.last, let source = tap.mData?.assumingMemoryBound(to: Float32.self), tap.mNumberChannels > 0 else { return }
        let sourceChannels = Int(tap.mNumberChannels)
        let frames = Int(tap.mDataByteSize) / (MemoryLayout<Float32>.size * sourceChannels)
        var totalChannels = 0
        for buffer in outputs { totalChannels += Int(buffer.mNumberChannels) }

        // Ramp up to the requested gain, so it doesn't click when the slider moves.
        let start = gain.current, end = gain.target
        let step = frames > 0 ? (end - start) / Float(frames) : 0
        gain.equalizer.sync()
        // The limiter only kicks in with boost or the equalizer (a cut can also raise a peak):
        // without them, from 0 to 100% the output is the same as before.
        let limiting = max(start, end) > 1 || gain.equalizer.isActive
        var inputPeak: Float = 0, outputPeak: Float = 0
        let scratch = gain.scratch
        var offset = 0
        while offset < frames {
            let length = min(frames - offset, TapGain.chunk)
            for frame in 0..<length {
                for side in 0..<EQProcessor.channels {
                    let value = source[(offset + frame) * sourceChannels + min(side, sourceChannels - 1)]
                    let sample = value.isFinite ? value : 0
                    scratch[frame * EQProcessor.channels + side] = sample
                    inputPeak = max(inputPeak, abs(sample))
                }
            }
            gain.equalizer.process(scratch, frames: length)
            var firstChannel = 0
            for buffer in outputs {
                let channels = Int(buffer.mNumberChannels)
                defer { firstChannel += channels }
                guard channels > 0, let target = buffer.mData?.assumingMemoryBound(to: Float32.self) else { continue }
                let count = min(length, Int(buffer.mDataByteSize) / (MemoryLayout<Float32>.size * channels) - offset)
                for channel in 0..<channels where firstChannel + channel < EQProcessor.channels {
                    let side = firstChannel + channel
                    for frame in 0..<max(0, count) {
                        var sample = scratch[frame * EQProcessor.channels + side]
                        // Single-channel output: mixes both sides.
                        if totalChannels == 1 { sample = (sample + scratch[frame * EQProcessor.channels + 1]) / 2 }
                        var value = sample * (start + step * Float(offset + frame))
                        if limiting { value = AppGain.limit(value) }
                        target[(offset + frame) * channels + channel] = value
                        outputPeak = max(outputPeak, abs(value))
                    }
                }
            }
            offset += length
        }
        gain.current = end
        gain.inputPeak = max(gain.inputPeak, inputPeak)
        gain.outputPeak = max(gain.outputPeak, outputPeak)
        gain.meterPeak = max(gain.meterPeak, outputPeak)
    }

    /// Turns off the device's own inputs: reading a headset's microphone would light the indicator
    /// and, over Bluetooth, would degrade the sound quality.
    private func useOnlyTapInput() {
        guard let ioProc else { return }
        var addr = CoreAudioHW.address(kAudioDevicePropertyIOProcStreamUsage, kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(aggregate, &addr, 0, nil, &size) == noErr, size > 0 else { return }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { raw.deallocate() }
        let usage = raw.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
        usage.pointee.mIOProc = unsafeBitCast(ioProc, to: UnsafeMutableRawPointer.self)
        guard AudioObjectGetPropertyData(aggregate, &addr, 0, nil, &size, raw) == noErr else { return }
        let count = Int(usage.pointee.mNumberStreams)
        guard count > 1, let offset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn) else { return }
        let flags = raw.advanced(by: offset).assumingMemoryBound(to: UInt32.self)
        for index in 0..<count { flags[index] = index == count - 1 ? 1 : 0 }
        AudioObjectSetPropertyData(aggregate, &addr, 0, nil, size, raw)
    }

    func stop() {
        if let ioProc {
            AudioDeviceStop(aggregate, ioProc)
            AudioDeviceDestroyIOProcID(aggregate, ioProc)
            self.ioProc = nil
        }
        if let rateListener {
            var addr = CoreAudioHW.address(kAudioDevicePropertyNominalSampleRate)
            AudioObjectRemovePropertyListenerBlock(aggregate, &addr, queue, rateListener)
            self.rateListener = nil
        }
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate); aggregate = AudioObjectID(kAudioObjectUnknown) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap); tap = AudioObjectID(kAudioObjectUnknown) }
    }
}

/// Creates, adjusts and tears down the engines on its own queue (Core Audio can be slow to respond).
final class AppVolumeEngineHost {
    struct Want: Equatable {
        var processes: [AudioObjectID]
        var deviceUID: String
        var gain: Float
        var equalizer: EQSettings
    }

    private let queue = DispatchQueue(label: "com.lucasruon.MeuDock.appvolume")
    private var engines: [String: (want: Want, engine: AnyObject)] = [:]

    private static let lock = NSLock()
    private static var building = false
    /// An aggregate device is being built: asking anything about it can hang whoever asks.
    static var isBuilding: Bool {
        get { lock.lock(); defer { lock.unlock() }; return building }
        set { lock.lock(); building = newValue; lock.unlock() }
    }

    func apply(_ wants: [String: Want], failed: @escaping (Bool) -> Void) {
        queue.async { [self] in
            guard #available(macOS 14.2, *) else { return }
            var failure = false
            defer { Self.isBuilding = false }
            for (id, running) in engines {
                let want = wants[id]
                if want?.processes != running.want.processes || want?.deviceUID != running.want.deviceUID {
                    (running.engine as? AppTapEngine)?.stop()
                    engines[id] = nil
                }
            }
            for (id, want) in wants {
                if let running = engines[id] {
                    (running.engine as? AppTapEngine)?.gain.target = want.gain
                    (running.engine as? AppTapEngine)?.setEqualizer(want.equalizer)
                    engines[id]?.want = want
                    continue
                }
                Self.isBuilding = true
                if let engine = AppTapEngine(processes: want.processes, deviceUID: want.deviceUID, gain: want.gain,
                                              equalizer: want.equalizer, queue: queue) {
                    engines[id] = (want, engine)
                    NSLog("MeuDock: per-app volume on for \(id), gain \(want.gain), \(want.processes.count) process(es), output \(want.deviceUID)")
                } else {
                    failure = true
                    NSLog("MeuDock: could not create the tap for \(id)")
                }
            }
            DispatchQueue.main.async { failed(failure) }
        }
    }

    /// Peak of what each tap played since the meter's last read.
    func readMeters(_ done: @escaping ([String: Float]) -> Void) {
        queue.async { [self] in
            var peaks: [String: Float] = [:]
            if #available(macOS 14.2, *) {
                for (id, running) in engines {
                    guard let gain = (running.engine as? AppTapEngine)?.gain else { continue }
                    peaks[id] = gain.meterPeak
                    gain.meterPeak = 0
                }
            }
            DispatchQueue.main.async { done(peaks) }
        }
    }

    /// Peaks since the last read: what the tap delivered and what was played (for testing).
    func logPeaks() {
        queue.async { [self] in
            guard #available(macOS 14.2, *) else { return }
            if engines.isEmpty { NSLog("MeuDock: per-app volume has no tap on") }
            for (id, running) in engines {
                guard let gain = (running.engine as? AppTapEngine)?.gain else { continue }
                NSLog("MeuDock: \(id) input=\(gain.inputPeak) output=\(gain.outputPeak) gain=\(gain.target) device=\(running.want.deviceUID)")
                gain.inputPeak = 0; gain.outputPeak = 0
            }
        }
    }

    static func isOwnDevice(_ device: AudioObjectID) -> Bool {
        guard #available(macOS 14.2, *) else { return false }
        return CoreAudioHW.uid(device)?.hasPrefix(AppTapEngine.uidPrefix) == true
    }
}

// MARK: State

struct AppVolumeRow: Identifiable, Equatable {
    let id: String
    let url: URL
    let name: String
    var volume: Float
    var muted: Bool
    var playing: Bool
    var equalized: Bool
    /// Chosen device; `nil` is the system output.
    var output: AppOutput?
    /// The chosen device isn't connected: the app plays on the system output until it returns.
    var outputMissing: Bool
}

final class AppVolumeMixer: ObservableObject {
    static let shared = AppVolumeMixer()

    static var isAvailable: Bool { if #available(macOS 14.2, *) { return true } else { return false } }

    @Published private(set) var rows: [AppVolumeRow] = []
    @Published private(set) var permission = AudioCapturePermission.State.undecided
    @Published private(set) var outputUnsupported = false
    @Published private(set) var tapFailed = false

    /// Volume by identifier; an app at 100% is not saved.
    private var volumes: [String: Float]
    private var mutes: Set<String>
    /// Equalizer by identifier; one left at its defaults is not saved.
    @Published private(set) var equalizers: [String: EQSettings]
    /// App with the equalizer open in the sound panel.
    @Published var editing: String?
    /// Chosen device by identifier; an app that follows the system output is not saved.
    private var routes: [String: AppOutput]
    /// Devices that can be chosen now.
    @Published private(set) var outputs: [AppOutputChoice] = []
    /// Test (`appout-hide:`): UID treated as disconnected.
    var debugHiddenOutput: String? { didSet { refresh() } }

    private let host = AppVolumeEngineHost()
    private var running = false
    private var visible = false
    private var systemListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var processListeners: [AudioObjectID: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)]] = [:]
    private var refreshPending = false
    private var owners: [AudioObjectID: AudioApp?] = [:]
    private var lastPlayed: [String: Date] = [:]
    private var playing: Set<String> = []
    /// When each playing app started, for the shortcuts (F12.4).
    private var startedPlaying: [String: Date] = [:]
    /// Device the app was playing on, when it wasn't the default output: when idle, it reports none.
    private var ownDevices: [String: AudioObjectID] = [:]
    private var wanted: Set<String> = []
    private var asking = false
    /// Re-read scheduled for the end of the waiting time (only one).
    private var expiry: DispatchWorkItem?
    /// After playback stops, the tap stays for a while: between two tracks the app doesn't jump back to 100%.
    private let grace: TimeInterval = 10

    private init() {
        volumes = (UserDefaults.standard.dictionary(forKey: "appVolumes") as? [String: Double] ?? [:]).mapValues { AppGain.clamped(Float($0)) }
        mutes = Set(UserDefaults.standard.stringArray(forKey: "appMutes") ?? [])
        let stored = UserDefaults.standard.data(forKey: "appEqualizers")
            .flatMap { try? JSONDecoder().decode([String: EQSettings].self, from: $0) }
        equalizers = (stored ?? [:]).mapValues(\.sanitized)
        routes = UserDefaults.standard.data(forKey: "appOutputs")
            .flatMap { try? JSONDecoder().decode([String: AppOutput].self, from: $0) } ?? [:]
    }

    /// At app launch: only follows the sound if there is a saved setting.
    func startIfNeeded() {
        if hasAdjustments { start() }
    }

    private var hasAdjustments: Bool {
        !volumes.isEmpty || !mutes.isEmpty || !routes.isEmpty || equalizers.values.contains(where: \.active)
    }

    func equalizer(for id: String) -> EQSettings { equalizers[id] ?? EQSettings() }

    private func start() {
        guard Self.isAvailable, !running else { return }
        running = true
        for selector in [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDefaultOutputDevice,
                         kAudioHardwarePropertyDevices] {
            var addr = CoreAudioHW.address(selector)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                if selector == kAudioHardwarePropertyDevices { self?.devicesChanged() } else { self?.scheduleRefresh() }
            }
            if AudioObjectAddPropertyListenerBlock(CoreAudioHW.system, &addr, .main, block) == noErr {
                systemListeners.append((addr, block))
            }
        }
        refresh()
    }

    /// Starts following who is playing, without creating a tap for apps with no setting.
    func watch() { start() }

    /// The app the shortcuts act on, from a fresh read.
    func shortcutTarget() -> AppVolumeRow? {
        refresh()
        let id = AppVolumeKeys.target(playing: startedPlaying, front: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        return rows.first { $0.id == id }
    }

    func becameVisible() {
        visible = true
        start()
        refresh()
        AppLevels.shared.start { [host] in host.readMeters($0) }
    }

    func becameHidden() {
        visible = false
        AppLevels.shared.stop()
        editing = nil
        refresh()
    }

    private func scheduleRefresh(after delay: TimeInterval = 0.1) {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.refreshPending = false
            self?.refresh()
        }
    }

    /// The taps' aggregates also fire the device notification: only re-read if the selectable ones changed,
    /// otherwise a tap that fails after creating the aggregate would be retried endlessly.
    private func devicesChanged() {
        if AppVolumeEngineHost.isBuilding {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.devicesChanged() }
        } else if outputChoices() != outputs {
            scheduleRefresh()
        }
    }

    /// Listens for when each process starts and stops playing.
    private func watchProcesses(_ objects: [AudioObjectID]) {
        processListeners = processListeners.filter { objects.contains($0.key) } // the process is gone, and so is the listener
        for object in objects where processListeners[object] == nil {
            processListeners[object] = [kAudioProcessPropertyIsRunning, kAudioProcessPropertyIsRunningOutput, kAudioProcessPropertyDevices].compactMap { selector in
                // The device list notification is sent on the output or input scope: a global listener doesn't get it.
                var addr = CoreAudioHW.address(selector, kAudioObjectPropertyScopeWildcard)
                let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.scheduleRefresh() }
                return AudioObjectAddPropertyListenerBlock(object, &addr, .main, block) == noErr ? (addr, block) : nil
            }
        }
    }

    private func refresh() {
        guard running else { return }
        let apps = AppVolumeDiscovery.apps(cache: &owners)
        watchProcesses(Array(owners.keys))
        permission = AudioCapturePermission.state

        let now = Date()
        // An app playing at the previous read stopped now: the wait counts from here, not from when it started.
        for app in apps.values where app.playing || playing.contains(app.id) { lastPlayed[app.id] = now }
        playing = Set(apps.values.filter(\.playing).map(\.id))
        startedPlaying = Dictionary(uniqueKeysWithValues: playing.map { ($0, startedPlaying[$0] ?? now) })
        lastPlayed = lastPlayed.filter { apps[$0.key] != nil }

        let output = CoreAudioHW.defaultDevice(input: false)
        outputUnsupported = output.map { CoreAudioHW.transport($0) == kAudioDeviceTransportTypeAirPlay } ?? false

        for app in apps.values where app.playing {
            if let device = app.device { ownDevices[app.id] = device == output ? nil : device }
        }
        ownDevices = ownDevices.filter { apps[$0.key] != nil }

        // With an aggregate being built, asking about devices can hang: the last list stays.
        if AppVolumeEngineHost.isBuilding {
            scheduleRefresh()
        } else {
            let list = outputChoices()
            if list != outputs { outputs = list }
        }
        let connected = Set(outputs.map(\.uid))
        let system = output.flatMap(CoreAudioHW.uid)

        var wants: [String: AppVolumeEngineHost.Want] = [:]
        var expires: TimeInterval?
        for app in apps.values {
            let gain: Float = mutes.contains(app.id) ? 0 : volumes[app.id] ?? 1
            let equalizer = equalizer(for: app.id)
            // With no setting, a running tap is only removed when the panel closes, so the slider doesn't toggle it.
            let chosen = routes[app.id]?.uid
            guard AppGain.needsTap(gain: gain, equalizer: equalizer, routed: chosen != nil) || (visible && wanted.contains(app.id)),
                  permission == .granted,
                  let played = lastPlayed[app.id], now.timeIntervalSince(played) < grace else { continue }
            let own = [app.device, ownDevices[app.id], output].compactMap { $0 }
            let airPlay = Set(own.filter { CoreAudioHW.transport($0) == kAudioDeviceTransportTypeAirPlay }
                .compactMap(CoreAudioHW.uid))
            // A remembered device that is gone no longer has a UID: go back to the default output.
            guard let uid = AppRoute.device(chosen: chosen, connected: connected,
                                            current: app.device.flatMap(CoreAudioHW.uid),
                                            remembered: ownDevices[app.id].flatMap(CoreAudioHW.uid),
                                            system: system, airPlay: airPlay) else { continue }
            wants[app.id] = .init(processes: app.processes.sorted(), deviceUID: uid, gain: gain, equalizer: equalizer)
            if !app.playing { expires = min(expires ?? .infinity, grace - now.timeIntervalSince(played)) }
        }
        wanted = Set(wants.keys)
        host.apply(wants) { [weak self] failed in self?.tapFailed = failed }
        expiry?.cancel()
        expiry = expires.map { delay in
            let item = DispatchWorkItem { [weak self] in self?.refresh() }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.1, execute: item)
            return item
        }

        rows = apps.values
            .filter { lastPlayed[$0.id] != nil || volumes[$0.id] != nil || mutes.contains($0.id) || equalizers[$0.id] != nil
                || routes[$0.id] != nil }
            .map { AppVolumeRow(id: $0.id, url: $0.url, name: $0.name, volume: volumes[$0.id] ?? 1, muted: mutes.contains($0.id), playing: $0.playing,
                                equalized: equalizers[$0.id]?.active == true, output: routes[$0.id],
                                outputMissing: routes[$0.id].map { !connected.contains($0.uid) } ?? false) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func setVolume(_ value: Float, for id: String) {
        let value = AppGain.clamped(value)
        volumes[id] = AppGain.isNormal(value) ? nil : value
        if value > 0 { mutes.remove(id) }
        changed()
    }

    func toggleMute(_ id: String) {
        if mutes.remove(id) == nil { mutes.insert(id) }
        changed()
    }

    private func outputChoices() -> [AppOutputChoice] {
        CoreAudioHW.devices(input: false).compactMap { device in
            guard AppRoute.canChoose(transport: CoreAudioHW.transport(device.id)),
                  let uid = CoreAudioHW.uid(device.id), uid != debugHiddenOutput else { return nil }
            return AppOutputChoice(uid: uid, name: device.name, symbol: device.symbol)
        }
    }

    /// `nil` returns the app to the system output.
    func setOutput(_ value: AppOutput?, for id: String) {
        guard routes[id] != value else { return }
        routes[id] = value
        changed()
    }

    func setEqualizer(_ value: EQSettings, for id: String) {
        let value = value == EQSettings() ? nil : value
        guard equalizers[id] != value else { return }
        equalizers[id] = value
        changed()
    }

    private func changed() {
        UserDefaults.standard.set(volumes.mapValues { Double($0) }, forKey: "appVolumes")
        UserDefaults.standard.set(mutes.sorted(), forKey: "appMutes")
        UserDefaults.standard.set(try? JSONEncoder().encode(equalizers), forKey: "appEqualizers")
        UserDefaults.standard.set(try? JSONEncoder().encode(routes), forKey: "appOutputs")
        start()
        refresh()
        askPermissionIfNeeded()
    }

    private func askPermissionIfNeeded() {
        guard permission == .undecided, !asking, hasAdjustments else { return }
        asking = true
        AudioCapturePermission.request { [weak self] in
            self?.asking = false
            self?.refresh()
        }
    }

    func logPeaks() {
        NSLog("MeuDock: per-app volume permission=\(AudioCapturePermission.state) apps=\(rows.map { "\($0.id):\($0.muted ? 0 : $0.volume)\($0.playing ? " playing" : "")\($0.equalized ? " eq=\(equalizer(for: $0.id).gains)" : "")\($0.output.map { " output=\($0.uid)" } ?? "")\($0.outputMissing ? " (disconnected)" : "")" }) devices=\(outputs.map(\.uid))")
        host.logPeaks()
    }
}

// MARK: Panel

/// Notices that apply to the app list and to the equalizer.
struct AppVolumeNotice: View {
    @ObservedObject private var mixer = AppVolumeMixer.shared

    var body: some View {
        if mixer.permission == .denied {
            note(String(localized: "MeuDock isn't allowed to capture system audio, and without that it can't change a single app's volume."))
            Button("Open Privacy Settings…") { AudioCapturePermission.openSettings() }
                .buttonStyle(.borderless)
                .dockFont(.callout)
        } else if mixer.outputUnsupported {
            note(mixer.rows.contains { $0.output != nil }
                 ? String(localized: "With AirPlay as the system output, only apps with another device chosen are adjusted.")
                 : String(localized: "Paused: per-app volume doesn't work with AirPlay outputs."))
        } else if mixer.tapFailed {
            note(String(localized: "Couldn't capture an app's sound; it stays at normal volume."))
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).dockFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// The sound panel's "Per-app volume" section.
struct AppVolumeSection: View {
    @ObservedObject private var mixer = AppVolumeMixer.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Volume per app").dockFont(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            AppVolumeNotice()
            // On AirPlay, the apps with another chosen device remain, so they can still be adjusted.
            if mixer.permission != .denied && (!mixer.outputUnsupported || !rows.isEmpty) {
                if rows.isEmpty {
                    Text("No app is playing sound.").dockFont(.caption).foregroundStyle(.secondary)
                }
                // Many apps: the list scrolls, so the panel doesn't go past the screen.
                if rows.count > 5 {
                    ScrollView { list }.frame(height: 5 * 41)
                } else {
                    list
                }
            }
        }
    }

    private var rows: [AppVolumeRow] {
        mixer.outputUnsupported ? mixer.rows.filter { $0.output != nil } : mixer.rows
    }

    private var list: some View {
        VStack(spacing: 4) {
            ForEach(rows) { AppVolumeRowView(row: $0) }
        }
    }

}

private struct AppVolumeRowView: View {
    let row: AppVolumeRow

    private var mixer: AppVolumeMixer { .shared }

    var body: some View {
        HStack(spacing: 10) {
            Button { mixer.toggleMute(row.id) } label: {
                Image(nsImage: IconStore.shared.image(for: row.url) ?? NSWorkspace.shared.icon(forFile: row.url.path))
                    .resizable()
                    .frame(width: 30, height: 30)
                    .opacity(row.muted ? 0.35 : 1)
                    .overlay {
                        if row.muted {
                            Image(systemName: "speaker.slash.fill").font(.system(size: 13, weight: .bold))
                        }
                    }
            }
            .buttonStyle(.plain)
            .help(row.muted ? "Unmute \(row.name)" : "Mute \(row.name)")
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(row.name).dockFont(.caption).lineLimit(1)
                    if row.playing {
                        Image(systemName: "waveform")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color.dockAccent)
                            .accessibilityLabel("Playing")
                    }
                    Spacer(minLength: 4)
                    Text(row.muted ? "Mute" : "\(Int((row.volume * 100).rounded()))%")
                        .dockFont(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(value: Binding(get: { Double(AppGain.position(gain: row.muted ? 0 : row.volume)) },
                                      set: { mixer.setVolume(AppGain.gain(position: Float($0)), for: row.id) }), in: 0...1)
                    .controlSize(.mini)
                    // The 100% mark, in the middle of the slider.
                    .background { Capsule().fill(.tertiary).frame(width: 2, height: 12) }
                    .accessibilityLabel("\(row.name) volume")
                    .accessibilityValue("\(Int(((row.muted ? 0 : row.volume) * 100).rounded()))%")
                AppLevelBar(id: row.id, name: row.name)
                if let output = row.output {
                    Text(row.outputMissing ? String(localized: "\(output.name) disconnected: using system output")
                                           : "→ \(output.name)")
                        .dockFont(.caption2)
                        .foregroundStyle(row.outputMissing ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            outputMenu
            Button { mixer.editing = row.id } label: {
                Image(systemName: "slider.vertical.3")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(row.equalized ? Color.dockAccent : Color.primary.opacity(0.08)))
                    .foregroundStyle(row.equalized ? Color.white : Color.primary)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("\(row.name) equalizer")
            .accessibilityLabel("\(row.name) equalizer")
            .accessibilityValue(row.equalized ? String(localized: "On") : String(localized: "Off"))
        }
    }

    private var outputMenu: some View {
        let chosen = mixer.outputs.first { $0.uid == row.output?.uid }
        let symbol = row.outputMissing ? "exclamationmark.triangle.fill" : chosen?.symbol ?? "arrow.triangle.branch"
        let value = row.output?.name ?? String(localized: "System output")
        return Menu {
            Toggle("System output", isOn: choice(nil))
            Divider()
            ForEach(mixer.outputs) { device in
                Toggle(device.name, isOn: choice(AppOutput(uid: device.uid, name: device.name)))
            }
            // A device that is gone stays in the list, so the choice remains visible.
            if row.outputMissing, let output = row.output {
                Toggle(String(localized: "\(output.name) (disconnected)"), isOn: choice(output))
            }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 24)
                .background(Circle().fill(row.output != nil && !row.outputMissing ? Color.dockAccent : Color.primary.opacity(0.08)))
                .foregroundStyle(row.outputMissing ? Color.orange : row.output != nil ? Color.white : Color.primary)
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("\(row.name) output")
        .accessibilityLabel("\(row.name) output")
        .accessibilityValue(value)
    }

    private func choice(_ output: AppOutput?) -> Binding<Bool> {
        Binding(get: { row.output?.uid == output?.uid }, set: { _ in mixer.setOutput(output, for: row.id) })
    }
}
