import AppKit
import SwiftUI

// Pulse widgets: rings (up to three metrics), CPU chart, memory, network, battery and
// storage. All open the same panel, with the metric of the clicked face highlighted.

extension DockWidgetKind {
    /// Metric the Pulse panel shows first when opened from this face.
    var pulseMetric: PulseMetric? {
        switch self {
        case .pulseRings, .pulseCPU: return .cpu
        case .pulseMemory: return .memory
        case .pulseNetwork: return .network
        case .pulseBattery: return .battery
        case .pulseStorage: return .disk
        default: return nil
        }
    }
}

/// Keeps the sampler running while the view is on screen.
private struct PulseAttach: ViewModifier {
    var panel = false
    func body(content: Content) -> some View {
        content
            .onAppear { PulseSampler.shared.attach(panel: panel) }
            .onDisappear { PulseSampler.shared.detach(panel: panel) }
    }
}

extension View {
    fileprivate func pulseAttached(panel: Bool = false) -> some View { modifier(PulseAttach(panel: panel)) }
}

// MARK: Drawings

/// Area chart of one series; `peak` is the top value (1 for fractions).
struct PulseChartShape: Shape {
    var values: [Double]
    var peak: Double = 1
    var capacity = PulseSampler.historyLength
    var closed = true

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard values.count > 1, peak > 0 else { return path }
        let step = rect.width / CGFloat(max(capacity - 1, 1))
        // The newest points are on the right; with fewer points than the capacity, the chart starts in the middle.
        let startX = rect.maxX - step * CGFloat(values.count - 1)
        func point(_ i: Int) -> CGPoint {
            let v = min(max(values[i] / peak, 0), 1)
            return CGPoint(x: startX + step * CGFloat(i), y: rect.maxY - CGFloat(v) * rect.height)
        }
        if closed {
            path.move(to: CGPoint(x: startX, y: rect.maxY))
            path.addLine(to: point(0))
        } else {
            path.move(to: point(0))
        }
        for i in 1..<values.count {
            // Smooth curve between the points (control point halfway).
            let a = point(i - 1), b = point(i)
            let mid = (a.x + b.x) / 2
            path.addCurve(to: b, control1: CGPoint(x: mid, y: a.y), control2: CGPoint(x: mid, y: b.y))
        }
        if closed {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}

struct PulseChart: View {
    var values: [Double]
    var peak: Double = 1
    var color: Color
    var lineWidth: CGFloat = 1.5

    var body: some View {
        ZStack {
            PulseChartShape(values: values, peak: peak)
                .fill(LinearGradient(colors: [color.opacity(0.45), color.opacity(0.05)], startPoint: .top, endPoint: .bottom))
            PulseChartShape(values: values, peak: peak, closed: false)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
        }
    }
}

/// Progress ring with a track.
struct PulseRing: View {
    var value: Double
    var color: Color
    var lineWidth: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.18), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: CGFloat(min(max(value, 0), 1)))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.4), value: value)
        }
    }
}

/// Drawn battery: body, terminal and level; a bolt when charging.
struct PulseBatteryShape: View {
    var level: Double
    var charging: Bool
    var lineWidth: CGFloat

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let capW = w * 0.07
            let bodyW = w - capW
            let radius = h * 0.24
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.55), lineWidth: lineWidth)
                    .frame(width: bodyW, height: h)
                RoundedRectangle(cornerRadius: max(radius - lineWidth * 1.5, 1), style: .continuous)
                    .fill(PulseBatteryShape.tint(level: level, charging: charging))
                    .frame(width: max((bodyW - lineWidth * 4) * CGFloat(min(max(level, 0), 1)), 0), height: h - lineWidth * 4)
                    .padding(.leading, lineWidth * 2)
                RoundedRectangle(cornerRadius: capW * 0.4)
                    .fill(Color.primary.opacity(0.55))
                    .frame(width: capW * 0.7, height: h * 0.36)
                    .offset(x: bodyW + capW * 0.15)
                if charging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: h * 0.62, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.35), radius: 1)
                        .frame(width: bodyW, height: h)
                }
            }
        }
    }

    static func tint(level: Double, charging: Bool) -> Color {
        if charging { return PulseMetric.battery.color }
        if level <= 0.1 { return .red }
        if level <= 0.2 { return .orange }
        return Color.primary.opacity(0.75)
    }
}

private func pressureColor(_ level: Int) -> Color {
    switch level {
    case 4...: return .red
    case 2...: return .yellow
    default: return PulseMetric.memory.color
    }
}

private func pressureTitle(_ level: Int) -> String {
    switch level {
    case 4...: return String(localized: "critical")
    case 2...: return String(localized: "warning")
    default: return "normal"
    }
}

// MARK: Faces

struct PulseRingsFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var sampler = PulseSampler.shared
    @ObservedObject private var settings = PulseSettings.shared

    var body: some View {
        WidgetCard(size: size) {
            if vertical {
                concentric
            } else {
                HStack(spacing: size * 0.14) {
                    ForEach(settings.rings, id: \.self) { single($0) }
                }
                .frame(width: size * DockWidgetKind.pulseRings.span, height: size)
            }
        }
        .pulseAttached()
    }

    /// No value (GPU that macOS doesn't report, Mac without a battery): a dash, not "0".
    private func number(_ metric: PulseMetric) -> String {
        sampler.hasReading ? sampler.latest.fraction(metric).map { "\(Int(($0 * 100).rounded()))" } ?? "–" : "–"
    }

    /// One ring per metric, side by side.
    private func single(_ metric: PulseMetric) -> some View {
        ZStack {
            PulseRing(value: sampler.latest.fraction(metric) ?? 0, color: metric.color, lineWidth: size * 0.07)
            VStack(spacing: 0) {
                if !FaceText.isCompact(size) { Image(systemName: metric.symbol).font(.system(size: size * 0.11, weight: .semibold)).foregroundStyle(.secondary) }
                Text(number(metric)).faceFont(size * 0.17, weight: .semibold, design: .rounded).monospacedDigit()
            }
        }
        .frame(width: size * 0.64, height: size * 0.64)
    }

    private var concentric: some View {
        ZStack {
            let line = size * 0.075
            ForEach(Array(settings.rings.enumerated()), id: \.element) { index, metric in
                PulseRing(value: sampler.latest.fraction(metric) ?? 0, color: metric.color, lineWidth: line)
                    .padding(size * 0.1 + CGFloat(index) * line * 1.35)
            }
            // The number only goes in if it fits in the inner ring.
            if let first = settings.rings.first, size * (0.8 - 0.2025 * CGFloat(settings.rings.count)) >= 12 {
                Text(number(first))
                    .faceFont(size * (settings.rings.count >= 3 ? 0.15 : 0.19), weight: .semibold, design: .rounded)
                    .monospacedDigit()
                    .foregroundStyle(Color.primary.opacity(0.85))
            }
        }
        .frame(width: size, height: size)
    }
}

struct PulseCPUFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var sampler = PulseSampler.shared

    var body: some View {
        WidgetCard(size: size) {
            ZStack(alignment: .topLeading) {
                PulseChart(values: sampler.history[.cpu] ?? [], color: PulseMetric.cpu.color, lineWidth: max(1, size * 0.025))
                    // On a small icon the chart moves down so it doesn't go over the number.
                    .padding(.top, size * (vertical ? 0.62 : FaceText.isCompact(size) ? 0.75 : 0.38))
                VStack(alignment: .leading, spacing: 0) {
                    Text("CPU")
                        .faceFont(size * 0.13, weight: .semibold, design: .rounded)
                        .foregroundStyle(.secondary)
                    Text(sampler.hasReading ? PulseFormat.percent(sampler.latest.cpu) : "–")
                        .faceFont(size * 0.24, weight: .semibold, design: .rounded)
                        .monospacedDigit()
                        .foregroundStyle(Color.primary.opacity(0.9))
                }
                .padding(.leading, size * 0.12)
                .padding(.top, size * 0.08)
            }
            .frame(width: vertical ? size : size * DockWidgetKind.pulseCPU.span, height: vertical ? size * 2 : size)
        }
        .pulseAttached()
    }
}

struct PulseMemoryFace: View {
    let size: CGFloat
    @ObservedObject private var sampler = PulseSampler.shared

    var body: some View {
        let s = sampler.latest
        WidgetCard(size: size) {
            ZStack {
                PulseRing(value: s.memory, color: pressureColor(s.memoryPressure), lineWidth: size * 0.08)
                    .padding(size * 0.12)
                VStack(spacing: 0) {
                    Text(sampler.hasReading ? PulseFormat.percent(s.memory) : "–")
                        .faceFont(size * 0.17, weight: .semibold, design: .rounded)
                        .monospacedDigit()
                    if !FaceText.isCompact(size) {
                        Text("MEM")
                            .faceFont(size * 0.1, weight: .semibold, design: .rounded)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: size, height: size)
        }
        .pulseAttached()
    }
}

struct PulseNetworkFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var sampler = PulseSampler.shared
    @ObservedObject private var settings = PulseSettings.shared

    var body: some View {
        let peak = sampler.networkPeak
        WidgetCard(size: size) {
            ZStack(alignment: .topLeading) {
                ZStack {
                    PulseChart(values: sampler.history[.network] ?? [], peak: peak, color: PulseMetric.network.color, lineWidth: max(1, size * 0.022))
                    PulseChartShape(values: sampler.uploadHistory, peak: peak, closed: false)
                        .stroke(PulseMetric.uploadColor, style: StrokeStyle(lineWidth: max(1, size * 0.022), lineCap: .round, lineJoin: .round))
                }
                .padding(.top, size * (vertical ? 0.95 : FaceText.isCompact(size) ? 0.78 : 0.5))
                VStack(alignment: .leading, spacing: size * 0.02) {
                    rate("arrow.down", sampler.latest.download, PulseMetric.network.color)
                    rate("arrow.up", sampler.latest.upload, PulseMetric.uploadColor)
                }
                // Limited width so the text shrinks on a side dock instead of going past the edge.
                .frame(width: (vertical ? size : size * 2) - size * 0.18, alignment: .leading)
                .padding(.leading, size * 0.1)
                .padding(.top, size * 0.08)
            }
            .frame(width: vertical ? size : size * 2, height: vertical ? size * 2 : size)
        }
        .pulseAttached()
    }

    private func rate(_ symbol: String, _ value: Double, _ color: Color) -> some View {
        HStack(spacing: size * 0.04) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.12, weight: .bold))
                .foregroundStyle(color)
            let text = sampler.hasReading ? PulseFormat.rate(value, unit: settings.networkUnit) : "–"
            // In the width of an icon the unit loses the "/s" and then becomes just the letter ("12K").
            let parts = text.replacingOccurrences(of: "/s", with: "").replacingOccurrences(of: "bps", with: "b").split(separator: " ")
            FaceFit(text, parts.joined(separator: " "), parts.count == 2 ? "\(parts[0].prefix { $0 != "," && $0 != "." })\(parts[1].prefix(1))" : text)
                .faceFont(size * 0.15, weight: .semibold, design: .rounded)
                .monospacedDigit()
                .foregroundStyle(Color.primary.opacity(0.9))
        }
    }
}

struct PulseBatteryFace: View {
    let size: CGFloat
    @ObservedObject private var sampler = PulseSampler.shared

    var body: some View {
        WidgetCard(size: size) {
            VStack(spacing: size * 0.06) {
                if let battery = sampler.latest.battery {
                    PulseBatteryShape(level: battery.level, charging: battery.charging, lineWidth: max(1, size * 0.03))
                        .frame(width: size * 0.62, height: size * 0.3)
                    Text(PulseFormat.percent(battery.level))
                        .faceFont(size * 0.2, weight: .semibold, design: .rounded)
                        .monospacedDigit()
                        .foregroundStyle(Color.primary.opacity(0.9))
                } else {
                    Image(systemName: sampler.hasReading ? "powerplug" : "battery.0percent")
                        .font(.system(size: size * 0.36, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(0.7))
                    if sampler.hasReading {
                        FaceFit(String(localized: "plugged in"))
                            .faceFont(size * 0.12, weight: .medium, design: .rounded)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: size, height: size)
        }
        .pulseAttached()
    }
}

struct PulseStorageFace: View {
    let size: CGFloat
    @ObservedObject private var sampler = PulseSampler.shared

    var body: some View {
        let s = sampler.latest
        WidgetCard(size: size) {
            VStack(spacing: size * 0.05) {
                Image(systemName: "internaldrive")
                    .font(.system(size: size * 0.24, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.75))
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.14))
                        Capsule()
                            .fill(s.diskUsed > 0.9 ? Color.red : PulseMetric.disk.color)
                            .frame(width: geo.size.width * CGFloat(s.diskUsed))
                    }
                }
                .frame(width: size * 0.64, height: size * 0.08)
                let free = s.diskTotal > 0 ? PulseFormat.bytes(Double(s.diskFree)) : "–"
                FaceFit(free, free.replacingOccurrences(of: " ", with: ""), free.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "B", with: ""))
                    .faceFont(size * 0.14, weight: .semibold, design: .rounded)
                    .monospacedDigit()
                    .foregroundStyle(Color.primary.opacity(0.9))
                    .padding(.horizontal, size * 0.02)
            }
            .frame(width: size, height: size)
        }
        .pulseAttached()
    }
}

// MARK: Panel

struct PulsePanel: View {
    let focus: PulseMetric
    @ObservedObject private var sampler = PulseSampler.shared
    @ObservedObject private var settings = PulseSettings.shared
    @State private var selected: PulseMetric?

    private var current: PulseMetric { selected ?? focus }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                PanelTitle(fallback: String(localized: "System"))
                Spacer()
                Button {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
                    WidgetPanelController.shared.close()
                } label: {
                    Label("Activity Monitor", systemImage: "arrow.up.forward.app")
                        .dockFont(.callout)
                }
                .buttonStyle(.borderless)
                .help("Open Activity Monitor")
                PanelCloseButton()
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(PulseMetric.allCases) { tile($0) }
            }
            detail
                .frame(width: 368, alignment: .topLeading)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
            Text(sampler.hasReading
                 ? "Refreshes every second with the panel open and every \(settings.interval) s on the dock."
                 : "Reading…")
                .dockFont(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(width: 392)
        .pulseAttached(panel: true)
    }

    // One small tile per metric: current value and a history line. Clicking shows the details.
    private func tile(_ metric: PulseMetric) -> some View {
        let active = metric == current
        return Button {
            withAnimation(.easeOut(duration: 0.15)) { selected = metric }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Image(systemName: metric.symbol).font(.system(size: 10, weight: .semibold))
                    Text(metric.title).dockFont(.caption.weight(.semibold))
                }
                .foregroundStyle(active ? metric.color : .secondary)
                Text(tileValue(metric))
                    .dockFont(.system(size: 15, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                tileChart(metric)
                    .frame(height: 18)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(active ? 0.1 : 0.04)))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(active ? metric.color.opacity(0.8) : Color.clear, lineWidth: 1.2)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func tileValue(_ metric: PulseMetric) -> String {
        guard sampler.hasReading else { return "–" }
        let s = sampler.latest
        switch metric {
        case .cpu: return PulseFormat.percent(s.cpu)
        case .memory: return PulseFormat.percent(s.memory)
        case .gpu: return s.gpu.map(PulseFormat.percent) ?? "–"
        case .network: return "↓ " + PulseFormat.rate(s.download, unit: settings.networkUnit)
        case .disk: return PulseFormat.bytes(Double(s.diskFree)) + String(localized: " free")
        case .battery: return s.battery.map { PulseFormat.percent($0.level) } ?? String(localized: "No battery")
        }
    }

    @ViewBuilder private func tileChart(_ metric: PulseMetric) -> some View {
        switch metric {
        case .network:
            PulseChart(values: sampler.history[.network] ?? [], peak: sampler.networkPeak, color: metric.color, lineWidth: 1)
        case .disk:
            let values = sampler.history[.disk] ?? []
            PulseChart(values: values, peak: max(values.max() ?? 0, 1_000_000), color: metric.color, lineWidth: 1)
        default:
            PulseChart(values: sampler.history[metric] ?? [], color: metric.color, lineWidth: 1)
        }
    }

    // MARK: Details

    @ViewBuilder private var detail: some View {
        let s = sampler.latest
        switch current {
        case .cpu:
            VStack(alignment: .leading, spacing: 10) {
                bigValue(PulseFormat.percent(s.cpu), caption: String(localized: "in use"))
                PulseChart(values: sampler.history[.cpu] ?? [], color: PulseMetric.cpu.color)
                    .frame(height: 70)
                rows([(String(localized: "User"), PulseFormat.percent(s.cpuUser)), (String(localized: "System"), PulseFormat.percent(s.cpuSystem)),
                      (String(localized: "Idle"), PulseFormat.percent(1 - s.cpu)), (String(localized: "Cores"), "\(s.cores.count)")])
                if !s.cores.isEmpty { cores(s.cores) }
            }
        case .memory:
            VStack(alignment: .leading, spacing: 10) {
                bigValue(PulseFormat.memory(s.memoryUsed), caption: String(localized: "of \(PulseFormat.memory(s.memoryTotal)) in use"))
                PulseChart(values: sampler.history[.memory] ?? [], color: pressureColor(s.memoryPressure))
                    .frame(height: 70)
                rows([(String(localized: "App memory"), PulseFormat.memory(s.memoryApp)), (String(localized: "Wired"), PulseFormat.memory(s.memoryWired)),
                      (String(localized: "Compressed"), PulseFormat.memory(s.memoryCompressed)), (String(localized: "Cached files"), PulseFormat.memory(s.memoryCached)),
                      (String(localized: "Swap"), s.swapTotal > 0 ? String(localized: "\(PulseFormat.memory(s.swapUsed)) of \(PulseFormat.memory(s.swapTotal))") : String(localized: "not in use")),
                      (String(localized: "Pressure"), pressureTitle(s.memoryPressure))])
            }
        case .gpu:
            VStack(alignment: .leading, spacing: 10) {
                bigValue(s.gpu.map(PulseFormat.percent) ?? "–", caption: s.gpu == nil ? String(localized: "macOS doesn't report GPU usage") : String(localized: "in use"))
                PulseChart(values: sampler.history[.gpu] ?? [], color: PulseMetric.gpu.color)
                    .frame(height: 70)
            }
        case .network:
            let peak = sampler.networkPeak
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 18) {
                    labeledRate(String(localized: "Receiving"), s.download, PulseMetric.network.color)
                    labeledRate(String(localized: "Sending"), s.upload, PulseMetric.uploadColor)
                }
                ZStack {
                    PulseChart(values: sampler.history[.network] ?? [], peak: peak, color: PulseMetric.network.color)
                    PulseChartShape(values: sampler.uploadHistory, peak: peak, closed: false)
                        .stroke(PulseMetric.uploadColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
                .frame(height: 70)
                .overlay(alignment: .topTrailing) {
                    Text(PulseFormat.rate(peak, unit: settings.networkUnit))
                        .dockFont(.caption2)
                        .foregroundStyle(.secondary)
                }
                rows([(String(localized: "Received since launch"), PulseFormat.bytes(Double(sampler.totals.down))),
                      (String(localized: "Sent since launch"), PulseFormat.bytes(Double(sampler.totals.up)))]
                     + (PulseNetworkInfo.current().map { [(String(localized: "Interface"), $0.name), (String(localized: "Address"), $0.address)] } ?? []))
            }
        case .disk:
            VStack(alignment: .leading, spacing: 10) {
                bigValue(PulseFormat.bytes(Double(s.diskFree)), caption: String(localized: "free of \(PulseFormat.bytes(Double(s.diskTotal)))"))
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.12))
                        Capsule().fill(s.diskUsed > 0.9 ? Color.red : PulseMetric.disk.color)
                            .frame(width: geo.size.width * CGFloat(s.diskUsed))
                    }
                }
                .frame(height: 10)
                let values = sampler.history[.disk] ?? []
                PulseChart(values: values, peak: max(values.max() ?? 0, 1_000_000), color: PulseMetric.disk.color)
                    .frame(height: 50)
                rows([(String(localized: "In use"), PulseFormat.percent(s.diskUsed)), (String(localized: "Reading"), PulseFormat.bytes(s.diskRead) + "/s"),
                      (String(localized: "Writing"), PulseFormat.bytes(s.diskWrite) + "/s")])
            }
        case .battery:
            if let b = s.battery {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 14) {
                        PulseBatteryShape(level: b.level, charging: b.charging, lineWidth: 2)
                            .frame(width: 64, height: 28)
                        bigValue(PulseFormat.percent(b.level), caption: batteryState(b))
                    }
                    PulseChart(values: sampler.history[.battery] ?? [], color: PulseMetric.battery.color)
                        .frame(height: 50)
                    // Only what this Mac reports (not every model exposes the temperature).
                    rows([b.cycles.map { (String(localized: "Cycles"), String($0)) },
                          b.health.map { (String(localized: "Health (maximum capacity)"), PulseFormat.percent($0)) },
                          b.temperature.map { (String(localized: "Temperature"), "\(PulseFormat.number($0)) °C") },
                          (String(localized: "Low Power Mode"), ProcessInfo.processInfo.isLowPowerModeEnabled ? String(localized: "on") : String(localized: "off"))]
                        .compactMap { $0 })
                }
            } else {
                bigValue(String(localized: "No battery"), caption: String(localized: "this Mac is always plugged in"))
            }
        }
    }

    private func batteryState(_ b: PulseBattery) -> String {
        if b.charging {
            return b.minutesLeft.map { String(localized: "charging · full in \(PulseFormat.duration(minutes: $0))") } ?? String(localized: "charging")
        }
        if b.pluggedIn { return b.level >= 0.99 ? String(localized: "charged, plugged in") : String(localized: "plugged in, not charging") }
        return b.minutesLeft.map { String(localized: "on battery · \(PulseFormat.duration(minutes: $0)) left") } ?? String(localized: "on battery · calculating")
    }

    private func bigValue(_ value: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .dockFont(.system(size: 28, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(caption).dockFont(.callout).foregroundStyle(.secondary)
        }
    }

    private func labeledRate(_ title: String, _ value: Double, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(PulseFormat.rate(value, unit: settings.networkUnit))
                .dockFont(.system(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit()
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(title).dockFont(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func rows(_ items: [(String, String)]) -> some View {
        VStack(spacing: 5) {
            ForEach(items, id: \.0) { item in
                HStack {
                    Text(item.0).foregroundStyle(.secondary)
                    Spacer()
                    Text(item.1).monospacedDigit()
                }
                .dockFont(.callout)
            }
        }
    }

    // One bar per core, in system order.
    private func cores(_ values: [Double]) -> some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(0.1))
                    RoundedRectangle(cornerRadius: 2)
                        .fill(PulseMetric.cpu.color)
                        .frame(height: 30 * CGFloat(min(max(value, 0), 1)))
                }
                .frame(height: 30)
            }
        }
        .animation(.easeOut(duration: 0.3), value: values)
    }
}

/// Main interface (the first en* with IPv4) and its local address.
enum PulseNetworkInfo {
    static func current() -> (name: String, address: String)? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var candidates: [(name: String, address: String)] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let addr = entry.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  (entry.ifa_flags & UInt32(IFF_UP)) != 0, (entry.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            let name = String(cString: entry.ifa_name)
            guard name.hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                candidates.append((name, String(cString: host)))
            }
        }
        // Self-assigned address (169.254.x.x, no DHCP) goes last.
        return candidates.sorted {
            let a = $0.address.hasPrefix("169.254."), b = $1.address.hasPrefix("169.254.")
            return a != b ? !a : $0.name < $1.name
        }.first
    }
}

// MARK: Settings

struct PulseSettingsSection: View {
    @ObservedObject var settings = PulseSettings.shared

    var body: some View {
        Section("Pulse") {
            Picker("Refresh every", selection: $settings.interval) {
                ForEach(PulseSettings.intervals, id: \.self) { Text("\($0) s").tag($0) }
            }
            Picker("Network speed in", selection: $settings.networkUnit) {
                ForEach(PulseNetworkUnit.allCases) { Text($0.title).tag($0) }
            }
            LabeledContent("Rings") {
                HStack(spacing: 6) {
                    ForEach(PulseSettings.ringChoices) { metric in
                        let on = settings.rings.contains(metric)
                        Button { settings.toggleRing(metric) } label: {
                            Text(metric.title)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(on ? metric.color.opacity(0.3) : Color.primary.opacity(0.06)))
                                .overlay(Capsule().strokeBorder(on ? metric.color : Color.clear, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Text("The widgets only read the system while on screen, and stop while the Mac sleeps. With the panel open, they read every second. The rings show up to three metrics; the number in the middle is the first.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
