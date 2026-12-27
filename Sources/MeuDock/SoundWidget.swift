import AppKit
import AudioToolbox
import Combine
import CoreAudio
import SwiftUI

// MARK: Core Audio

/// Sound device ready to be shown.
struct AudioDeviceInfo: Identifiable, Equatable {
    let id: AudioObjectID
    let name: String
    let symbol: String
}

/// Core Audio (HAL) calls used by the sound widget and by the mute-microphone shortcut.
enum CoreAudioHW {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func scope(input: Bool) -> AudioObjectPropertyScope {
        input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
    }

    private static func get<T>(_ object: AudioObjectID, _ addr: AudioObjectPropertyAddress, _ initial: T) -> T? {
        var addr = addr
        guard AudioObjectHasProperty(object, &addr) else { return nil }
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0) }
        return status == noErr ? value : nil
    }

    @discardableResult
    private static func set<T>(_ object: AudioObjectID, _ addr: AudioObjectPropertyAddress, _ value: T) -> Bool {
        var addr = addr
        guard AudioObjectHasProperty(object, &addr) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(object, &addr, &settable) == noErr, settable.boolValue else { return false }
        var value = value
        let size = UInt32(MemoryLayout<T>.size)
        return withUnsafePointer(to: &value) { AudioObjectSetPropertyData(object, &addr, 0, nil, size, $0) } == noErr
    }

    private static func isSettable(_ object: AudioObjectID, _ addr: AudioObjectPropertyAddress) -> Bool {
        var addr = addr
        guard AudioObjectHasProperty(object, &addr) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(object, &addr, &settable) == noErr && settable.boolValue
    }

    static func allDevices() -> [AudioObjectID] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func defaultDevice(input: Bool) -> AudioObjectID? {
        let selector = input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        guard let id = get(system, address(selector), AudioObjectID(0)), id != kAudioObjectUnknown else { return nil }
        return id
    }

    @discardableResult
    static func setDefault(_ device: AudioObjectID, input: Bool) -> Bool {
        let selector = input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        let ok = set(system, address(selector), device)
        // System sounds follow the chosen output, as in System Settings.
        if ok && !input { set(system, address(kAudioHardwarePropertyDefaultSystemOutputDevice), device) }
        return ok
    }

    /// How many channels the device has in the requested direction.
    static func channelCount(_ device: AudioObjectID, input: Bool) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope(input: input))
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func name(_ device: AudioObjectID) -> String {
        var addr = address(kAudioObjectPropertyName)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &name) == noErr, let name else { return String(localized: "No name") }
        return name.takeRetainedValue() as String
    }

    static func uid(_ device: AudioObjectID) -> String? {
        var addr = address(kAudioDevicePropertyDeviceUID)
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &uid) == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }

    static func transport(_ device: AudioObjectID) -> UInt32 {
        get(device, address(kAudioDevicePropertyTransportType), UInt32(0)) ?? 0
    }

    static func isHidden(_ device: AudioObjectID) -> Bool {
        (get(device, address(kAudioDevicePropertyIsHidden), UInt32(0)) ?? 0) != 0
    }

    /// Current data source (e.g. headphones in the built-in output's jack).
    static func dataSource(_ device: AudioObjectID, input: Bool) -> UInt32? {
        get(device, address(kAudioDevicePropertyDataSource, scope(input: input)), UInt32(0))
    }

    static func symbol(for device: AudioObjectID, name: String, input: Bool) -> String {
        let lower = name.lowercased()
        switch transport(device) {
        case kAudioDeviceTransportTypeBuiltIn:
            if input { return "mic" }
            if dataSource(device, input: false) == 0x6864_706E { return "headphones" } // 'hdpn'
            return "laptopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            if lower.contains("airpods max") { return "airpodsmax" }
            if lower.contains("airpods pro") { return "airpodspro" }
            if lower.contains("airpods") { return "airpods" }
            if lower.contains("beats") { return "beats.headphones" }
            if lower.contains("speaker") || lower.contains("caixa") { return "hifispeaker" }
            return "headphones"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return "tv"
        case kAudioDeviceTransportTypeAirPlay:
            return "airplayaudio"
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless:
            return "iphone"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate:
            return "waveform"
        default:
            if input { return "mic" }
            return lower.contains("phone") || lower.contains("fone") ? "headphones" : "hifispeaker"
        }
    }

    static func devices(input: Bool) -> [AudioDeviceInfo] {
        allDevices()
            // The per-app volume aggregates are private, but this process sees them.
            .filter { channelCount($0, input: input) > 0 && !isHidden($0) && !AppVolumeEngineHost.isOwnDevice($0) }
            .map { id in
                let name = name(id)
                return AudioDeviceInfo(id: id, name: name, symbol: symbol(for: id, name: name, input: input))
            }
    }

    // Volume: the device's "virtual" volume (the same as the volume keys') and, without it,
    // that of the main channel or the average of channels 1 and 2.

    private static func volumeAddresses(_ device: AudioObjectID, input: Bool) -> [AudioObjectPropertyAddress] {
        let scope = scope(input: input)
        let virtual = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope)
        var probe = virtual
        if AudioObjectHasProperty(device, &probe) { return [virtual] }
        let main = address(kAudioDevicePropertyVolumeScalar, scope)
        probe = main
        if AudioObjectHasProperty(device, &probe) { return [main] }
        return [1, 2].map { address(kAudioDevicePropertyVolumeScalar, scope, $0) }.filter { addr in
            var addr = addr
            return AudioObjectHasProperty(device, &addr)
        }
    }

    static func volume(_ device: AudioObjectID, input: Bool) -> Float? {
        let values = volumeAddresses(device, input: input).compactMap { get(device, $0, Float32(0)) }
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Float(values.count)
    }

    static func canSetVolume(_ device: AudioObjectID, input: Bool) -> Bool {
        volumeAddresses(device, input: input).contains { isSettable(device, $0) }
    }

    static func setVolume(_ device: AudioObjectID, input: Bool, _ value: Float) {
        let value = min(max(value, 0), 1)
        for addr in volumeAddresses(device, input: input) { set(device, addr, Float32(value)) }
    }

    private static func muteAddress(_ device: AudioObjectID, input: Bool) -> AudioObjectPropertyAddress? {
        let scope = scope(input: input)
        for element in [kAudioObjectPropertyElementMain, 1] {
            var addr = address(kAudioDevicePropertyMute, scope, element)
            if AudioObjectHasProperty(device, &addr) { return addr }
        }
        return nil
    }

    static func isMuted(_ device: AudioObjectID, input: Bool) -> Bool? {
        guard let addr = muteAddress(device, input: input) else { return nil }
        return get(device, addr, UInt32(0)).map { $0 != 0 }
    }

    /// Turns mute on or off; returns false if the device has no mute.
    @discardableResult
    static func setMuted(_ device: AudioObjectID, input: Bool, _ muted: Bool) -> Bool {
        guard let addr = muteAddress(device, input: input) else { return false }
        return set(device, addr, UInt32(muted ? 1 : 0))
    }
}

// MARK: State

/// Current sound output and input, tracked through Core Audio notifications.
final class SoundStore: ObservableObject {
    static let shared = SoundStore()

    @Published private(set) var outputs: [AudioDeviceInfo] = []
    @Published private(set) var inputs: [AudioDeviceInfo] = []
    @Published private(set) var output: AudioDeviceInfo?
    @Published private(set) var input: AudioDeviceInfo?
    @Published private(set) var volume: Float = 0
    @Published private(set) var muted = false
    @Published private(set) var canSetVolume = false
    @Published private(set) var inputVolume: Float = 0
    @Published private(set) var inputMuted = false
    @Published private(set) var canSetInputVolume = false

    private var running = false
    private var systemListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var deviceListeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var refreshPending = false
    /// Microphone volume before "mute", for input devices with no mute of their own.
    private var savedInputVolume: [AudioObjectID: Float] = [:]

    /// Called after each read (volume Live Activity).
    var onOutputLevel: (() -> Void)?
    /// On the last read, the volume or mute changed on the same output.
    private(set) var outputLevelMoved = false
    private var lastLevel: (device: AudioObjectID, volume: Float, muted: Bool)?
    /// Until when to ignore changes: a newly chosen device is still settling its own volume.
    private var levelSettles = Date.distantPast

    private init() {}

    func start() {
        guard !running else { return }
        running = true
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice] {
            var addr = CoreAudioHW.address(selector)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.scheduleRefresh() }
            if AudioObjectAddPropertyListenerBlock(CoreAudioHW.system, &addr, .main, block) == noErr {
                systemListeners.append((addr, block))
            }
        }
        refresh()
    }

    /// Several notifications arrive together (e.g. switching output); merges them into a single read.
    private func scheduleRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.refreshPending = false
            self?.refresh()
        }
    }

    func refresh() {
        // Per-app volume setting up its device: read later, without holding up the main thread.
        if AppVolumeEngineHost.isBuilding { scheduleRefresh(); return }
        outputs = CoreAudioHW.devices(input: false)
        inputs = CoreAudioHW.devices(input: true)
        let outID = CoreAudioHW.defaultDevice(input: false)
        let inID = CoreAudioHW.defaultDevice(input: true)
        output = outID.map { id in outputs.first { $0.id == id } ?? AudioDeviceInfo(id: id, name: CoreAudioHW.name(id), symbol: "speaker.wave.2") }
        input = inID.map { id in inputs.first { $0.id == id } ?? AudioDeviceInfo(id: id, name: CoreAudioHW.name(id), symbol: "mic") }
        if let outID {
            volume = CoreAudioHW.volume(outID, input: false) ?? 1
            muted = CoreAudioHW.isMuted(outID, input: false) ?? false
            canSetVolume = CoreAudioHW.canSetVolume(outID, input: false)
        } else {
            volume = 0; muted = false; canSetVolume = false
        }
        if let inID {
            inputVolume = CoreAudioHW.volume(inID, input: true) ?? 1
            inputMuted = CoreAudioHW.isMuted(inID, input: true) ?? (savedInputVolume[inID] != nil && inputVolume == 0)
            canSetInputVolume = CoreAudioHW.canSetVolume(inID, input: true)
        } else {
            inputVolume = 0; inputMuted = false; canSetInputVolume = false
        }
        watchDevices(output: outID, input: inID)
        noteOutputLevel(device: outID)
    }

    private func noteOutputLevel(device: AudioObjectID?) {
        let last = lastLevel
        lastLevel = device.map { ($0, volume, muted) }
        if last?.device != device { levelSettles = Date().addingTimeInterval(1.5) }
        outputLevelMoved = last != nil && last?.device == device && Date() > levelSettles
            && (abs((last?.volume ?? 0) - volume) > 0.004 || last?.muted != muted)
        onOutputLevel?()
    }

    /// Listens to volume and mute on the current devices (swaps listeners when they change).
    private func watchDevices(output: AudioObjectID?, input: AudioObjectID?) {
        let wanted = [output, input].compactMap { $0 }
        if Set(deviceListeners.map(\.0)) == Set(wanted) && !deviceListeners.isEmpty { return }
        for (device, addr, block) in deviceListeners {
            var addr = addr
            AudioObjectRemovePropertyListenerBlock(device, &addr, .main, block)
        }
        deviceListeners.removeAll()
        for (device, isInput) in [(output, false), (input, true)] {
            guard let device else { continue }
            let scope = CoreAudioHW.scope(input: isInput)
            let selectors: [(AudioObjectPropertySelector, AudioObjectPropertyElement)] = [
                (kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain),
                (kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain),
                (kAudioDevicePropertyVolumeScalar, 1),
                (kAudioDevicePropertyMute, kAudioObjectPropertyElementMain),
                (kAudioDevicePropertyDataSource, kAudioObjectPropertyElementMain),
            ]
            for (selector, element) in selectors {
                var addr = CoreAudioHW.address(selector, scope, element)
                guard AudioObjectHasProperty(device, &addr) else { continue }
                let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.scheduleRefresh() }
                if AudioObjectAddPropertyListenerBlock(device, &addr, .main, block) == noErr {
                    deviceListeners.append((device, addr, block))
                }
            }
        }
    }

    func setVolume(_ value: Float) {
        guard let id = output?.id else { return }
        volume = value
        if muted && value > 0 { CoreAudioHW.setMuted(id, input: false, false); muted = false }
        CoreAudioHW.setVolume(id, input: false, value)
    }

    func toggleMute() {
        guard let id = output?.id else { return }
        let target = !muted
        if CoreAudioHW.setMuted(id, input: false, target) { muted = target }
    }

    func setInputVolume(_ value: Float) {
        guard let id = input?.id else { return }
        inputVolume = value
        savedInputVolume[id] = nil
        if inputMuted && value > 0 { CoreAudioHW.setMuted(id, input: true, false); inputMuted = false }
        CoreAudioHW.setVolume(id, input: true, value)
    }

    /// Muted microphone: uses the device's mute and, if it has none, sets the volume to zero and keeps the
    /// previous one.
    func setInputMuted(_ target: Bool) {
        guard let id = input?.id else { return }
        if CoreAudioHW.setMuted(id, input: true, target) {
            inputMuted = target
            return
        }
        if target {
            savedInputVolume[id] = CoreAudioHW.volume(id, input: true) ?? 1
            CoreAudioHW.setVolume(id, input: true, 0)
        } else {
            CoreAudioHW.setVolume(id, input: true, savedInputVolume[id] ?? 0.75)
            savedInputVolume[id] = nil
        }
        inputMuted = target
        scheduleRefresh()
    }

    func select(_ device: AudioDeviceInfo, input: Bool) {
        CoreAudioHW.setDefault(device.id, input: input)
        scheduleRefresh()
    }

    /// Speaker symbol according to the volume.
    var speakerSymbol: String {
        if muted || volume == 0 { return "speaker.slash.fill" }
        return "speaker.wave.3.fill"
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: Face on the dock

struct SoundFace: View {
    let size: CGFloat
    @ObservedObject private var store = SoundStore.shared

    var body: some View {
        WidgetCard(size: size) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.12), lineWidth: size * 0.07)
                Circle()
                    .trim(from: 0, to: CGFloat(store.muted ? 0 : store.volume))
                    .stroke(store.muted ? Color.secondary : Color.dockAccent,
                            style: StrokeStyle(lineWidth: size * 0.07, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.15), value: store.volume)
                Image(systemName: store.muted ? "speaker.slash.fill" : (store.output?.symbol ?? "speaker.wave.2.fill"))
                    .font(.system(size: size * 0.28, weight: .medium))
                    .foregroundStyle(store.muted ? Color.secondary : Color.primary)
            }
            .padding(size * 0.14)
            .frame(width: size, height: size)
        }
        .onAppear { store.start() }
    }
}

/// "Sound output" and "Mute microphone".
struct SoundStyleFace: View {
    let style: WidgetStyle
    let size: CGFloat
    let vertical: Bool
    @ObservedObject private var store = SoundStore.shared

    var body: some View {
        content.faceService { store.start() }
    }

    @ViewBuilder private var content: some View {
        if style == .micMute { mic } else { output }
    }

    private var mic: some View {
        let muted = store.inputMuted
        return Image(systemName: muted ? "mic.slash.fill" : "mic.fill")
            .font(.system(size: size * 0.34, weight: .medium))
            .foregroundStyle(muted ? Color.white : Color.primary.opacity(store.input == nil ? 0.35 : 0.9))
            .frame(width: size * 0.7, height: size * 0.7)
            .background(Circle().fill(muted ? Color.red : Color.primary.opacity(0.08)))
            .frame(width: size * 0.88, height: size * 0.88)
            .faceAction(.micMute)
    }

    @ViewBuilder private var output: some View {
        let symbol = Image(systemName: store.muted ? "speaker.slash.fill" : (store.output?.symbol ?? "speaker.wave.2.fill"))
        let percent = store.muted ? String(localized: "Mute") : "\(Int((store.volume * 100).rounded()))%"
        if vertical {
            VStack(spacing: size * 0.05) {
                symbol.font(.system(size: size * 0.32, weight: .medium))
                Text(percent).faceFont(size * 0.18, weight: .semibold, design: .rounded).monospacedDigit()
            }
        } else {
            HStack(spacing: size * 0.16) {
                symbol.font(.system(size: size * 0.36, weight: .medium)).frame(width: size * 0.5)
                VStack(alignment: .leading, spacing: size * 0.08) {
                    Text(store.output?.name ?? String(localized: "No sound output"))
                        .faceFont(size * 0.18, weight: .semibold)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.14))
                            Capsule().fill(store.muted ? Color.secondary : Color.dockAccent)
                                .frame(width: geo.size.width * CGFloat(store.muted ? 0 : store.volume))
                        }
                    }
                    .frame(height: size * 0.08)
                }
            }
            .padding(.horizontal, size * 0.14)
        }
    }
}

// MARK: Panel

struct SoundPanel: View {
    @ObservedObject private var store = SoundStore.shared
    @ObservedObject private var mixer = AppVolumeMixer.shared

    var body: some View {
        Group {
            if let row = mixer.rows.first(where: { $0.id == mixer.editing }) {
                AppEqualizerPage(row: row)
            } else {
                main
            }
        }
        .frame(width: 300)
        .onAppear {
            store.start(); store.refresh()
            if AppVolumeMixer.isAvailable { mixer.becameVisible() }
        }
        .onDisappear { if AppVolumeMixer.isAvailable { mixer.becameHidden() } }
    }

    private var main: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                PanelTitle(fallback: String(localized: "Sound"))
                Spacer()
                Text(store.muted ? "Mute" : "\(Int((store.volume * 100).rounded()))%")
                    .dockFont(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                PanelCloseButton()
            }
            VolumeRow(
                symbol: store.speakerSymbol,
                muteHelp: store.muted ? String(localized: "Unmute") : String(localized: "Mute"),
                value: store.volume,
                muted: store.muted,
                enabled: store.canSetVolume,
                onMute: { store.toggleMute() },
                onChange: { store.setVolume($0) }
            )
            if !store.canSetVolume && store.output != nil {
                Text("This output doesn't allow changing volume from the Mac.")
                    .dockFont(.caption)
                    .foregroundStyle(.secondary)
            }
            DeviceSection(title: String(localized: "Output"), devices: store.outputs, current: store.output?.id) { store.select($0, input: false) }
            if AppVolumeMixer.isAvailable {
                Divider()
                AppVolumeSection()
            }
            Divider()
            HStack {
                Text("Input").dockFont(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
            }
            VolumeRow(
                symbol: store.inputMuted ? "mic.slash.fill" : "mic.fill",
                muteHelp: store.inputMuted ? String(localized: "Unmute microphone") : String(localized: "Mute microphone"),
                value: store.inputVolume,
                muted: store.inputMuted,
                enabled: store.canSetInputVolume,
                onMute: { store.setInputMuted(!store.inputMuted) },
                onChange: { store.setInputVolume($0) }
            )
            DeviceSection(title: nil, devices: store.inputs, current: store.input?.id) { store.select($0, input: true) }
            Divider()
            HStack {
                Spacer()
                Button("Sound Settings…") { SoundStore.openSettings() }
                    .buttonStyle(.borderless)
                    .dockFont(.callout)
            }
        }
    }
}

/// Mute button + volume slider.
private struct VolumeRow: View {
    let symbol: String
    let muteHelp: String
    let value: Float
    let muted: Bool
    let enabled: Bool
    let onMute: () -> Void
    let onChange: (Float) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onMute) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(muted ? Color.primary.opacity(0.1) : Color.dockAccent))
                    .foregroundStyle(muted ? Color.primary : Color.white)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(muteHelp)
            Slider(value: Binding(get: { Double(muted ? 0 : value) }, set: { onChange(Float($0)) }), in: 0...1)
                .controlSize(.small)
                .disabled(!enabled)
        }
    }
}

/// Device list; a click chooses.
private struct DeviceSection: View {
    let title: String?
    let devices: [AudioDeviceInfo]
    let current: AudioObjectID?
    let onPick: (AudioDeviceInfo) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title {
                Text(title).dockFont(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 2)
            }
            if devices.isEmpty {
                Text("No devices.").dockFont(.callout).foregroundStyle(.secondary)
            }
            ForEach(devices) { device in
                DeviceRow(device: device, selected: device.id == current) { onPick(device) }
            }
        }
    }
}

private struct DeviceRow: View {
    let device: AudioDeviceInfo
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: device.symbol)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(selected ? Color.dockAccent : Color.primary.opacity(0.08)))
                    .foregroundStyle(selected ? Color.white : Color.primary)
                Text(device.name).dockFont(.callout).lineLimit(1)
                Spacer(minLength: 4)
                if selected {
                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Color.dockAccent)
                }
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(hovering ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
