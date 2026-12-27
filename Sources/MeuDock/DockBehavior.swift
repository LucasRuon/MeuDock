import AppKit
import IOKit.ps
import SwiftUI

/// Style of the open-app indicator. "Theme" uses the dock theme's indicator.
enum IndicatorStyle: String, CaseIterable, Identifiable {
    case theme, dot, dash, line, glow
    var id: String { rawValue }
    var title: String {
        switch self {
        case .theme: return String(localized: "Theme")
        case .dot: return String(localized: "Dot")
        case .dash: return String(localized: "Dash")
        case .line: return String(localized: "Line")
        // Own key: "Brilho" is already the screen one ("Brightness").
        case .glow: return String(localized: "indicator.glow", defaultValue: "Glow")
        }
    }
}

/// Ready-made indicator colors, besides "the theme's" and the color picker.
enum IndicatorColor {
    static let presets = ["#FFFFFF", "#FF5C5C", "#FF9D3D", "#FFD04A", "#3CC48F", "#3A9BFF", "#9A72FF", "#FF74BC"]

    static func color(_ hex: String) -> Color? {
        guard hex.hasPrefix("#"), hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return Color(hex: value)
    }

    static func hex(_ color: Color) -> String {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return "" }
        return String(format: "#%02X%02X%02X", Int((rgb.redComponent * 255).rounded()),
                      Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
    }
}

/// On battery or in Low Power Mode, whatever updates by itself does so less often.
enum PowerSaver {
    /// Posted when the answer of `active` may have changed.
    static let changed = Notification.Name("MeuDock.powerChanged")

    static var onBattery: Bool {
        // Debugging: MEUDOCK_DEBUG_BATTERY=1 fakes battery power.
        if ProcessInfo.processInfo.environment["MEUDOCK_DEBUG_BATTERY"] != nil { return true }
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return source as String == kIOPMBatteryPowerKey
    }

    static var active: Bool {
        DockSettings.shared.saveEnergy && (ProcessInfo.processInfo.isLowPowerModeEnabled || onBattery)
    }

    /// What to multiply the intervals by.
    static var factor: Int { active ? 3 : 1 }

    /// For fixed-interval clocks: when saving power, only one tick in three counts.
    static func skips(_ tick: Int) -> Bool { tick % factor != 0 }

    static func watch() {
        NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { _ in NotificationCenter.default.post(name: changed, object: nil) }
        let source = IOPSNotificationCreateRunLoopSource({ _ in
            NotificationCenter.default.post(name: PowerSaver.changed, object: nil)
        }, nil)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode) }
    }
}

/// How many windows each open app has, for one indicator per window (up to three). Needs
/// Accessibility; without it, or before the first read, each open app shows one indicator.
final class RunningWindowStore: ObservableObject {
    static let shared = RunningWindowStore()
    static let limit = 3

    @Published private(set) var counts: [pid_t: Int] = [:]
    private var timer: Timer?
    private var tick = 0
    private var reading = false
    private let queue = DispatchQueue(label: "MeuDock.windowCounts", qos: .utility)

    private init() {
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.tick += 1
            if !PowerSaver.skips(self.tick) { self.refresh() }
        }
        refresh()
    }

    func refresh() {
        guard DockSettings.shared.showIndicators, WindowRegistry.isTrusted else {
            if !counts.isEmpty { counts = [:] }
            return
        }
        guard !reading else { return }
        reading = true
        let pids = DockStore.shared.allEntries.compactMap { $0.app?.pid }.filter { $0 != getpid() }
        queue.async { [weak self] in
            var result: [pid_t: Int] = [:]
            for pid in pids {
                let count = Self.count(pid: pid)
                if count > 1 { result[pid] = min(count, Self.limit) }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.reading = false
                if result != self.counts { self.counts = result }
            }
        }
    }

    private static func count(pid: pid_t) -> Int {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        let windows: [AXUIElement] = WindowRegistry.value(app, kAXWindowsAttribute) ?? []
        return windows.filter { window in
            let subrole: String? = WindowRegistry.value(window, kAXSubroleAttribute)
            return subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole
        }.count
    }

    /// Does the app have a window on screen now? Needs no permission.
    static func hasWindowOnScreen(pid: pid_t) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { info in
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid, (info[kCGWindowLayer as String] as? Int) == 0,
                  let raw = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary) else { return false }
            return bounds.width > 40 && bounds.height > 40
        }
    }
}

/// Shrinks the icons when the bar doesn't fit on screen; with room, they return to the chosen size.
enum DockFit {
    static let minimum: CGFloat = 16

    static func iconSize(entries: [DockEntry], screen: NSScreen) -> CGFloat {
        let settings = DockSettings.shared
        let wanted = CGFloat(settings.iconSize)
        guard settings.shrinkToFit, !entries.isEmpty else { return wanted }
        let (units, fixed, length) = measure(entries, screen)
        guard units > 0 else { return wanted }
        return max(minimum, min(wanted, ((length - fixed) / units).rounded(.down)))
    }

    /// How much of the screen's length the dock takes at the chosen size, and how many icons still fit.
    static func usage(entries: [DockEntry], screen: NSScreen) -> (fraction: Double, more: Int) {
        let wanted = CGFloat(DockSettings.shared.iconSize)
        let (units, fixed, length) = measure(entries, screen)
        guard length > 0 else { return (0, 0) }
        let used = units * wanted + fixed
        return (Double(used / length), max(0, Int((length - used) / (wanted + DockMetrics.spacing))))
    }

    /// Widths in multiples of the icon, what doesn't change with its size, and the available length.
    private static func measure(_ entries: [DockEntry], _ screen: NSScreen) -> (units: CGFloat, fixed: CGFloat, length: CGFloat) {
        let settings = DockSettings.shared
        let frame = screen.frame
        // On the side the bar is centered on screen: the menu bar counts on both sides.
        let length = settings.edge(for: screen).isVertical ? frame.height - 2 * (frame.maxY - screen.visibleFrame.maxY) : frame.width
        var units: CGFloat = 0
        var separators: CGFloat = 0
        for entry in entries {
            if entry.kind == .separator { separators += 1 }
            else { units += entry.widget?.span(vertical: settings.edge(for: screen).isVertical) ?? 1 }
        }
        // Magnification widens the bar by about 2.4 icons times how much the icon grows.
        if settings.magnify { units += 2.4 * max(0, CGFloat(settings.magnifiedSize) / CGFloat(settings.iconSize) - 1) }
        let fixed = DockMetrics.padding * 2 + DockMetrics.margin * 4 + separators * DockMetrics.separatorSlot
            + DockMetrics.spacing * CGFloat(max(entries.count - 1, 0))
        return (units, fixed, length)
    }
}

/// Sound for removing a widget from the dock (a macOS sound, read from where it lives).
enum RemoveSound {
    private static let sound = NSSound(
        contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/dock/poof item off dock.aif",
        byReference: true
    )

    static func play() {
        guard DockSettings.shared.removeSound, let sound else { return }
        sound.stop()
        sound.play()
    }
}

// MARK: Settings

struct IndicatorSettingsSection: View {
    @ObservedObject var settings: DockSettings
    @ObservedObject private var workspaces = WorkspaceStore.shared

    var body: some View {
        Section("Running App Indicator") {
            Toggle("Show indicators for open apps", isOn: $settings.showIndicators)
            Group {
                IndicatorPicker(style: $settings.indicatorStyle, color: $settings.indicatorColor)
                Text("One mark per window, up to three. Counting windows needs Accessibility.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if workspaces.active.indicator != nil {
                    Text("The active set uses its own indicator.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .disabled(!settings.showIndicators)
        }
    }
}

/// Indicator style and color, in the general settings and in a workspace with its own indicator.
struct IndicatorPicker: View {
    @Binding var style: IndicatorStyle
    @Binding var color: String

    var body: some View {
        HStack(spacing: 6) {
            ForEach(IndicatorStyle.allCases) { card($0) }
        }
        LabeledContent("Color") {
            HStack(spacing: 5) {
                Button("Theme") { color = "" }
                    .buttonStyle(.bordered)
                    .tint(color.isEmpty ? .accentColor : nil)
                ForEach(IndicatorColor.presets, id: \.self) { hex in swatch(hex) }
                ColorPicker("Any color", selection: Binding(
                    get: { IndicatorColor.color(color) ?? .white },
                    set: { color = IndicatorColor.hex($0) }
                ), supportsOpacity: false)
                .labelsHidden()
            }
        }
    }

    private func card(_ option: IndicatorStyle) -> some View {
        let selected = style == option
        return Button {
            style = option
        } label: {
            VStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.15))
                    .frame(width: 22, height: 22)
                DockIndicator(style: option, color: IndicatorColor.color(color), count: 2,
                              dimmed: false, vertical: false)
                    .frame(height: 8)
                Text(option.title).font(.caption)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func swatch(_ hex: String) -> some View {
        Button {
            color = hex
        } label: {
            Circle().fill(IndicatorColor.color(hex) ?? .white)
                .frame(width: 15, height: 15)
                .overlay(Circle().strokeBorder(color == hex ? Color.accentColor : Color.primary.opacity(0.2),
                                               lineWidth: color == hex ? 2.5 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hex)
    }
}
