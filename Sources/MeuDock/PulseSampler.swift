import AppKit
import Combine
import Darwin
import IOKit
import IOKit.ps
import SwiftUI

// Pulse: system readings (CPU, memory, GPU, network, disk, battery) for the monitoring widgets. A
// single sampler, which runs while some face or the panel is on screen, pauses while the Mac sleeps
// and keeps the last minute (or more, depending on the interval) of each metric for the charts.

enum PulseMetric: String, CaseIterable, Identifiable, Codable {
    case cpu, memory, gpu, network, disk, battery

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return String(localized: "Memory")
        case .gpu: return "GPU"
        case .network: return String(localized: "Network")
        case .disk: return String(localized: "Disk")
        case .battery: return String(localized: "Battery")
        }
    }

    var short: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "MEM"
        case .gpu: return "GPU"
        case .network: return "REDE"
        case .disk: return "DISCO"
        case .battery: return "BAT"
        }
    }

    var symbol: String {
        switch self {
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .gpu: return "cube.transparent"
        case .network: return "arrow.up.arrow.down"
        case .disk: return "internaldrive"
        case .battery: return "battery.75percent"
        }
    }

    var color: Color {
        switch self {
        case .cpu: return Color(red: 0.36, green: 0.62, blue: 1.0)
        case .memory: return Color(red: 0.72, green: 0.48, blue: 1.0)
        case .gpu: return Color(red: 1.0, green: 0.55, blue: 0.3)
        case .network: return Color(red: 0.25, green: 0.8, blue: 0.75)
        case .disk: return Color(red: 0.98, green: 0.78, blue: 0.25)
        case .battery: return Color(red: 0.35, green: 0.85, blue: 0.45)
        }
    }

    /// Color of the upload line in the network chart (the download one is `color`).
    static let uploadColor = Color(red: 1.0, green: 0.45, blue: 0.6)
}

/// One complete reading. Fractions go from 0 to 1; rates in bytes per second.
struct PulseSnapshot {
    var cpu: Double = 0
    var cpuUser: Double = 0
    var cpuSystem: Double = 0
    var cores: [Double] = []

    var memoryUsed: UInt64 = 0
    var memoryTotal: UInt64 = ProcessInfo.processInfo.physicalMemory
    var memoryApp: UInt64 = 0
    var memoryWired: UInt64 = 0
    var memoryCompressed: UInt64 = 0
    var memoryCached: UInt64 = 0
    var swapUsed: UInt64 = 0
    var swapTotal: UInt64 = 0
    /// 1 normal, 2 warning, 4 critical (kern.memorystatus_vm_pressure_level).
    var memoryPressure: Int = 1

    var gpu: Double?

    var download: Double = 0
    var upload: Double = 0

    var diskTotal: Int64 = 0
    var diskFree: Int64 = 0
    var diskRead: Double = 0
    var diskWrite: Double = 0

    var battery: PulseBattery?

    var memory: Double { memoryTotal > 0 ? Double(memoryUsed) / Double(memoryTotal) : 0 }
    var diskUsed: Double { diskTotal > 0 ? Double(diskTotal - diskFree) / Double(diskTotal) : 0 }

    /// Fraction from 0 to 1 of a metric (network: relative to the history peak, computed outside).
    func fraction(_ metric: PulseMetric) -> Double? {
        switch metric {
        case .cpu: return cpu
        case .memory: return memory
        case .gpu: return gpu
        case .network: return nil
        case .disk: return diskUsed
        case .battery: return battery.map { $0.level }
        }
    }

    /// Sample for the gallery and for tests without real readings.
    static let sample: PulseSnapshot = {
        var s = PulseSnapshot()
        s.cpu = 0.34; s.cpuUser = 0.22; s.cpuSystem = 0.12
        s.cores = [0.5, 0.42, 0.3, 0.28, 0.2, 0.15, 0.1, 0.08, 0.05, 0.04]
        s.memoryTotal = 16 << 30; s.memoryUsed = 11 << 30
        s.memoryApp = 6 << 30; s.memoryWired = 2 << 30; s.memoryCompressed = 3 << 30; s.memoryCached = 4 << 30
        s.swapTotal = 2 << 30; s.swapUsed = 1 << 29
        s.gpu = 0.18
        s.download = 1_250_000; s.upload = 84_000
        s.diskTotal = 994_000_000_000; s.diskFree = 312_000_000_000
        s.battery = PulseBattery(level: 0.8, charging: true, pluggedIn: true, minutesLeft: 42, cycles: 93, health: 0.92, temperature: 31.5)
        return s
    }()
}

struct PulseBattery {
    var level: Double
    var charging: Bool
    var pluggedIn: Bool
    /// Minutes until empty (on battery) or until full (charging); nil while macOS is calculating.
    var minutesLeft: Int?
    var cycles: Int?
    /// Current maximum capacity over the factory one.
    var health: Double?
    /// Degrees Celsius.
    var temperature: Double?
}

// MARK: Settings

enum PulseNetworkUnit: String, CaseIterable, Identifiable {
    case bytes, bits
    var id: String { rawValue }
    var title: String { self == .bytes ? String(localized: "Bytes (MB/s)") : String(localized: "Bits (Mbps)") }
}

final class PulseSettings: ObservableObject {
    static let shared = PulseSettings()
    private let store = UserDefaults.standard

    /// Seconds between readings with the panel closed (open, it is always 1 s).
    @Published var interval: Int { didSet { store.set(interval, forKey: "pulseInterval"); PulseSampler.shared.restartIfNeeded(force: true) } }
    @Published var networkUnit: PulseNetworkUnit { didSet { store.set(networkUnit.rawValue, forKey: "pulseNetworkUnit") } }
    /// Ring metrics, from outside in (up to three).
    @Published var rings: [PulseMetric] { didSet { store.set(rings.map(\.rawValue), forKey: "pulseRings") } }

    static let intervals = [1, 2, 3, 5, 10]
    static let ringChoices: [PulseMetric] = [.cpu, .memory, .gpu, .disk, .battery]

    private init() {
        store.register(defaults: [
            "pulseInterval": 2, "pulseNetworkUnit": PulseNetworkUnit.bytes.rawValue,
            "pulseRings": [PulseMetric.cpu.rawValue, PulseMetric.memory.rawValue, PulseMetric.gpu.rawValue],
        ])
        interval = min(max(store.integer(forKey: "pulseInterval"), 1), 60)
        networkUnit = PulseNetworkUnit(rawValue: store.string(forKey: "pulseNetworkUnit") ?? "") ?? .bytes
        let saved = (store.stringArray(forKey: "pulseRings") ?? []).compactMap(PulseMetric.init(rawValue:))
        rings = Array(saved.filter { Self.ringChoices.contains($0) }.prefix(3))
    }

    func toggleRing(_ metric: PulseMetric) {
        if let index = rings.firstIndex(of: metric) {
            guard rings.count > 1 else { return }
            rings.remove(at: index)
        } else {
            if rings.count >= 3 { rings.removeLast() }
            // Keeps the order of the list of choices, so the rings don't swap places.
            rings = Self.ringChoices.filter { rings.contains($0) || $0 == metric }
        }
    }
}

// MARK: Sampler

final class PulseSampler: ObservableObject {
    static let shared = PulseSampler()

    /// Points kept per metric.
    static let historyLength = 60

    @Published private(set) var latest = PulseSnapshot()
    @Published private(set) var history: [PulseMetric: [Double]] = [:]
    /// Upload (download is in `history[.network]`).
    @Published private(set) var uploadHistory: [Double] = []
    /// Bytes received and sent since the sampler started.
    @Published private(set) var totals: (down: UInt64, up: UInt64) = (0, 0)
    @Published private(set) var hasReading = false

    private let readers = PulseReaders()
    private let queue = DispatchQueue(label: "MeuDock.pulse", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var currentInterval: Int = 0
    private var viewers = 0
    private var panelViewers = 0
    private var isAsleep = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        // Before observing the settings: `PulseSettings`' `register` notifies
        // immediately, and the notification would come back to its `shared` while
        // still being created (crash on launch with a Pulse widget in the dock).
        _ = PulseSettings.shared
        let center = NSWorkspace.shared.notificationCenter
        observers.append(NotificationCenter.default.addObserver(forName: PowerSaver.changed, object: nil, queue: .main) { [weak self] _ in
            self?.restartIfNeeded(force: false)
        })
        // The "Save energy on battery" setting also changes the interval.
        observers.append(NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.restartIfNeeded(force: false)
        })
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isAsleep = true
            self?.restartIfNeeded(force: false)
        })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isAsleep = false
            self?.restartIfNeeded(force: true)
        })
        // With MEUDOCK_DEBUG_SAMPLE the widgets show the fixed sample (screenshots without personal data).
        if ProcessInfo.processInfo.environment["MEUDOCK_DEBUG_SAMPLE"] != nil {
            latest = .sample
            hasReading = true
            for metric in PulseMetric.allCases {
                history[metric] = (0..<Self.historyLength).map { i in
                    let wave = 0.5 + 0.35 * sin(Double(i) / 5 + Double(metric.rawValue.count))
                    return metric == .network ? wave * 1_500_000 : wave * (metric == .battery ? 0.3 : 0.6) + 0.1
                }
            }
            uploadHistory = (0..<Self.historyLength).map { 60_000 + 40_000 * cos(Double($0) / 4) }
            totals = (1_840_000_000, 212_000_000)
        }
    }

    private var isFrozen: Bool { ProcessInfo.processInfo.environment["MEUDOCK_DEBUG_SAMPLE"] != nil }

    /// A face (or the panel) appeared: the sampler runs while someone is watching.
    func attach(panel: Bool = false) {
        viewers += 1
        if panel { panelViewers += 1 }
        restartIfNeeded(force: panel)
    }

    func detach(panel: Bool = false) {
        viewers = max(0, viewers - 1)
        if panel { panelViewers = max(0, panelViewers - 1) }
        restartIfNeeded(force: false)
    }

    func restartIfNeeded(force: Bool) {
        let wanted = (viewers > 0 && !isAsleep && !isFrozen) ? (panelViewers > 0 ? 1 : PulseSettings.shared.interval * PowerSaver.factor) : 0
        guard force || wanted != currentInterval else { return }
        timer?.cancel()
        timer = nil
        currentInterval = wanted
        guard wanted > 0 else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .seconds(wanted), leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in self?.sample() }
        timer.resume()
        self.timer = timer
    }

    /// Runs on the sampler queue.
    private func sample() {
        // The first reading only stores the counters: CPU, network and disk are differences between two readings.
        guard let snapshot = readers.read() else { return }
        let network = readers.lastNetworkDelta
        DispatchQueue.main.async { [weak self] in
            self?.record(snapshot, network: network)
        }
    }

    private func record(_ snapshot: PulseSnapshot, network: (down: UInt64, up: UInt64)) {
        func push(_ metric: PulseMetric, _ value: Double?) {
            guard let value else { return }
            var list = history[metric] ?? []
            list.append(value)
            if list.count > Self.historyLength { list.removeFirst(list.count - Self.historyLength) }
            history[metric] = list
        }
        push(.cpu, snapshot.cpu)
        push(.memory, snapshot.memory)
        push(.gpu, snapshot.gpu)
        push(.network, snapshot.download)
        push(.disk, snapshot.diskRead + snapshot.diskWrite)
        push(.battery, snapshot.battery?.level)
        uploadHistory.append(snapshot.upload)
        if uploadHistory.count > Self.historyLength { uploadHistory.removeFirst(uploadHistory.count - Self.historyLength) }
        totals = (totals.down &+ network.down, totals.up &+ network.up)
        latest = snapshot
        hasReading = true
    }

    /// Highest download or upload value in the history (network chart scale), at least 64 KB/s.
    var networkPeak: Double {
        max((history[.network] ?? []).max() ?? 0, uploadHistory.max() ?? 0, 64_000)
    }
}

// MARK: Readers

/// Reads the system counters. Keeps the last value of the cumulative counters for the rates.
/// Used only on the sampler queue.
final class PulseReaders {
    private var previousCPUTicks: [[UInt32]] = []
    private var previousNetwork: (down: UInt64, up: UInt64, at: TimeInterval)?
    private var previousDisk: (read: UInt64, write: UInt64, at: TimeInterval)?
    private(set) var lastNetworkDelta: (down: UInt64, up: UInt64) = (0, 0)
    private var batteryDetailsAt: TimeInterval = 0
    private var batteryDetails: (cycles: Int?, health: Double?, temperature: Double?) = (nil, nil, nil)
    private var diskSpaceAt: TimeInterval = 0
    private var diskSpace: (total: Int64, free: Int64) = (0, 0)

    /// nil on the first call (no previous reading yet for the differences).
    func read() -> PulseSnapshot? {
        let primed = !previousCPUTicks.isEmpty
        var s = PulseSnapshot()
        readCPU(into: &s)
        readMemory(into: &s)
        s.gpu = Self.gpuUtilization()
        readNetwork(into: &s)
        readDisk(into: &s)
        s.battery = readBattery()
        return primed ? s : nil
    }

    // CPU: ticks of each core (user, system, idle, nice); the
    // fraction is the difference since the last reading.
    private func readCPU(into s: inout PulseSnapshot) {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        let states = Int(CPU_STATE_MAX)
        var ticks: [[UInt32]] = []
        for core in 0..<Int(count) {
            ticks.append((0..<states).map { UInt32(bitPattern: info[core * states + $0]) })
        }
        defer { previousCPUTicks = ticks }
        guard previousCPUTicks.count == ticks.count else { return }
        var cores: [Double] = []
        var user: UInt64 = 0, system: UInt64 = 0, total: UInt64 = 0
        for (now, before) in zip(ticks, previousCPUTicks) {
            let d = (0..<states).map { UInt64(now[$0] &- before[$0]) }
            let u = d[Int(CPU_STATE_USER)] + d[Int(CPU_STATE_NICE)]
            let sy = d[Int(CPU_STATE_SYSTEM)]
            let all = d.reduce(0, +)
            cores.append(all > 0 ? Double(u + sy) / Double(all) : 0)
            user += u; system += sy; total += all
        }
        s.cores = cores
        if total > 0 {
            s.cpuUser = Double(user) / Double(total)
            s.cpuSystem = Double(system) / Double(total)
            s.cpu = min(1, s.cpuUser + s.cpuSystem)
        }
    }

    // Memory like Activity Monitor: used = app memory + wired + compressed.
    private func readMemory(into s: inout PulseSnapshot) {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            var pageSize: vm_size_t = 0
            host_page_size(mach_host_self(), &pageSize)
            let page = UInt64(pageSize)
            let internalPages = UInt64(stats.internal_page_count)
            let purgeable = UInt64(stats.purgeable_count)
            s.memoryApp = (internalPages > purgeable ? internalPages - purgeable : 0) * page
            s.memoryWired = UInt64(stats.wire_count) * page
            s.memoryCompressed = UInt64(stats.compressor_page_count) * page
            s.memoryCached = (UInt64(stats.external_page_count) + purgeable) * page
            s.memoryUsed = min(s.memoryApp + s.memoryWired + s.memoryCompressed, s.memoryTotal)
        }
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            s.swapUsed = swap.xsu_used
            s.swapTotal = swap.xsu_total
        }
        var level: Int32 = 1
        size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 {
            s.memoryPressure = Int(level)
        }
    }

    // GPU: "Device Utilization %" from the accelerator statistics (the highest, if there is more than one).
    static func gpuUtilization() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var best: Double?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let stats = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
                let value = (stats["Device Utilization %"] ?? stats["GPU Activity(%)"]) as? NSNumber else { continue }
            best = max(best ?? 0, min(1, value.doubleValue / 100))
        }
        return best
    }

    // Network: 64-bit counters of each physical interface (en*, pdp_ip*), from the NET_RT_IFLIST2 table.
    // Tunnels (utun, VPN) are left out so traffic is not counted twice.
    private func readNetwork(into s: inout PulseSnapshot) {
        lastNetworkDelta = (0, 0)
        guard let counters = Self.interfaceCounters() else { return }
        let now = ProcessInfo.processInfo.systemUptime
        defer { previousNetwork = (counters.down, counters.up, now) }
        guard let before = previousNetwork, now > before.at else { return }
        // A counter that went backwards (interface restarted) does not become a negative rate.
        let down = counters.down >= before.down ? counters.down - before.down : 0
        let up = counters.up >= before.up ? counters.up - before.up : 0
        let dt = now - before.at
        s.download = Double(down) / dt
        s.upload = Double(up) / dt
        lastNetworkDelta = (down, up)
    }

    static func interfaceCounters() -> (down: UInt64, up: UInt64)? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, u_int(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, u_int(mib.count), &buffer, &length, nil, 0) == 0 else { return nil }
        var down: UInt64 = 0, up: UInt64 = 0
        var offset = 0
        var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
        buffer.withUnsafeBytes { raw in
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.load(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    if if_indextoname(UInt32(message.ifm_index), &name) != nil {
                        let interface = String(cString: name)
                        if interface.hasPrefix("en") || interface.hasPrefix("pdp_ip") {
                            down &+= message.ifm_data.ifi_ibytes
                            up &+= message.ifm_data.ifi_obytes
                        }
                    }
                }
                offset += Int(header.ifm_msglen)
            }
        }
        return (down, up)
    }

    // Disk: space on the startup volume (reread every 30 s) and bytes read/written by the
    // storage drivers (IOBlockStorageDriver › Statistics).
    private func readDisk(into s: inout PulseSnapshot) {
        let now = ProcessInfo.processInfo.systemUptime
        if now - diskSpaceAt > 30 || diskSpace.total == 0 {
            let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
            if let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
               let total = values.volumeTotalCapacity {
                diskSpace = (Int64(total), values.volumeAvailableCapacityForImportantUsage ?? 0)
                diskSpaceAt = now
            }
        }
        s.diskTotal = diskSpace.total
        s.diskFree = diskSpace.free

        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        var read: UInt64 = 0, write: UInt64 = 0
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let stats = IORegistryEntryCreateCFProperty(entry, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            read &+= (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            write &+= (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        defer { previousDisk = (read, write, now) }
        guard let before = previousDisk, now > before.at else { return }
        let dt = now - before.at
        s.diskRead = read >= before.read ? Double(read - before.read) / dt : 0
        s.diskWrite = write >= before.write ? Double(write - before.write) / dt : 0
    }

    // Battery: level and state from IOPowerSources; cycles, health and temperature from AppleSmartBattery
    // (every minute).
    private func readBattery() -> PulseBattery? {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let list = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  (description[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            let charging = description[kIOPSIsChargingKey] as? Bool ?? false
            let plugged = (description[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            let minutesKey = charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey
            let minutes = (description[minutesKey] as? Int).flatMap { $0 > 0 ? $0 : nil }
            let now = ProcessInfo.processInfo.systemUptime
            if now - batteryDetailsAt > 60 || batteryDetailsAt == 0 {
                batteryDetails = Self.smartBatteryDetails()
                batteryDetailsAt = now
            }
            return PulseBattery(
                level: min(1, Double(current) / Double(maximum)),
                charging: charging,
                pluggedIn: plugged,
                minutesLeft: (plugged && !charging) ? nil : minutes,
                cycles: batteryDetails.cycles,
                health: batteryDetails.health,
                temperature: batteryDetails.temperature
            )
        }
        return nil
    }

    private static func smartBatteryDetails() -> (cycles: Int?, health: Double?, temperature: Double?) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return (nil, nil, nil) }
        defer { IOObjectRelease(service) }
        func number(_ key: String) -> Int? {
            (IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
        }
        // On recent Apple Silicon Macs the capacities only show up inside "BatteryData".
        let data = IORegistryEntryCreateCFProperty(service, "BatteryData" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any] ?? [:]
        func value(_ key: String) -> Int? { number(key) ?? (data[key] as? NSNumber)?.intValue }
        let cycles = value("CycleCount")
        var health: Double?
        if let maxCapacity = value("AppleRawMaxCapacity") ?? value("NominalChargeCapacity"),
           let design = value("DesignCapacity"), design > 0 {
            health = min(1, Double(maxCapacity) / Double(design))
        }
        // Hundredths of a degree Celsius.
        let temperature = value("Temperature").map { Double($0) / 100 }
        return (cycles, health, temperature)
    }
}

// MARK: Formats

enum PulseFormat {
    private static let decimal: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = L10n.locale
        f.numberStyle = .decimal
        f.maximumFractionDigits = 1
        f.minimumFractionDigits = 0
        return f
    }()

    static func number(_ value: Double, digits: Int = 1) -> String {
        decimal.maximumFractionDigits = digits
        return decimal.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func percent(_ fraction: Double) -> String {
        "\(Int((min(max(fraction, 0), 1) * 100).rounded()))%"
    }

    /// Size in decimal units (like Finder): 512 KB, 1.2 GB.
    static func bytes(_ value: Double) -> String {
        scaled(max(value, 0), units: ["B", "KB", "MB", "GB", "TB"])
    }

    /// Divides by 1000 until it fits the unit; 999.7 KB becomes 1 MB (not "1,000 KB").
    private static func scaled(_ value: Double, units: [String]) -> String {
        var v = value
        var i = 0
        func digits() -> Int { (i == 0 || v >= 99.95) ? 0 : 1 }
        while i < units.count - 1 {
            let shown = (v * pow(10, Double(digits()))).rounded() / pow(10, Double(digits()))
            guard shown >= 1000 else { break }
            v /= 1000; i += 1
        }
        return "\(number(v, digits: digits())) \(units[i])"
    }

    /// Memory in binary GB, like Activity Monitor.
    static func memory(_ value: UInt64) -> String {
        let gb = Double(value) / Double(1 << 30)
        return gb >= 1 ? "\(number(gb, digits: 1)) GB" : "\(number(Double(value) / Double(1 << 20), digits: 0)) MB"
    }

    /// Rate per second, in bytes or bits according to the setting.
    static func rate(_ bytesPerSecond: Double, unit: PulseNetworkUnit = PulseSettings.shared.networkUnit) -> String {
        if unit == .bits {
            return scaled(max(bytesPerSecond * 8, 0), units: ["bps", "Kbps", "Mbps", "Gbps"])
        }
        return bytes(bytesPerSecond) + "/s"
    }

    static func duration(minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        return h > 0 ? "\(h) h \(String(format: "%02d", m)) min" : "\(m) min"
    }
}
