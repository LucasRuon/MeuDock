import AppKit
import SwiftUI

/// Equalizer page of an app, in place of the sound panel (F12.2).
/// Keyboard: ← → pick the band, ↑ ↓ change 1 dB, 0 zeroes, Space turns on and off, P and ⇧P switch the
/// preset, R restores and ⌫ goes back.
struct AppEqualizerPage: View {
    let row: AppVolumeRow

    @ObservedObject private var mixer = AppVolumeMixer.shared
    @State private var band = 0
    /// The arrow keys' band only shows as marked after the first key press.
    @State private var usingKeys = false

    private var settings: EQSettings { mixer.equalizer(for: row.id) }
    private let sliderHeight: CGFloat = 130

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button { mixer.editing = nil } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Back")
                .accessibilityLabel("Back")
                Text(row.name).dockFont(.headline).lineLimit(1).accessibilityAddTraits(.isHeader)
                Spacer()
                PanelCloseButton()
            }
            Toggle(isOn: Binding(get: { settings.enabled }, set: { on in update { $0.enabled = on } })) {
                Text("Equalizer").dockFont(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityLabel("Equalizer")
            .toggleStyle(.switch)
            .controlSize(.small)
            AppVolumeNotice()
            HStack {
                Menu {
                    ForEach(EQPreset.Category.allCases, id: \.self) { category in
                        Section(category.title) {
                            ForEach(EQPreset.all.filter { $0.category == category }) { preset in
                                Toggle(preset.name, isOn: Binding(get: { settings.preset == preset.id },
                                                                  set: { _ in update { $0.apply(preset) } }))
                            }
                        }
                    }
                } label: {
                    Text(presetName)
                }
                .fixedSize()
                .accessibilityLabel("Preset")
                .accessibilityValue(presetName)
                Spacer()
                Button("Restore") { update { $0.flatten() } }
                    .disabled(settings.isFlat)
            }
            .controlSize(.small)
            bands
            Text("← → band, ↑ ↓ gain, ⌫ back")
                .dockFont(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
        .onAppear { WidgetPanelController.shared.keyHandler = handle }
        // Only with the sound panel still open: on close, the panel already cleans up, and this notice may arrive
        // after another panel has set its own handler.
        .onDisappear { if WidgetPanelController.shared.kind == .sound { WidgetPanelController.shared.keyHandler = nil } }
    }

    private var bands: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .trailing) {
                Text(verbatim: "+12")
                Spacer()
                Text(verbatim: "0")
                Spacer()
                Text(verbatim: "−12")
            }
            .dockFont(.system(size: 9).monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: 20, height: sliderHeight)
            .accessibilityHidden(true)
            ForEach(0..<EQBand.count, id: \.self) { index in
                let gain = settings.gains[index]
                let marked = usingKeys && band == index
                VStack(spacing: 2) {
                    BandSlider(value: gain, label: EQBand.spokenLabel(index), text: Self.decibels(gain)) { value in
                        band = index
                        update { $0.setBand(index, value) }
                    }
                    .frame(width: 24, height: sliderHeight)
                    Group {
                        Text(EQBand.label(index)).dockFont(.system(size: 9, weight: .medium))
                        Text(Self.number(gain)).dockFont(.system(size: 9).monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 5).fill(marked ? Color.primary.opacity(0.1) : .clear))
            }
        }
        .opacity(settings.enabled ? 1 : 0.55)
    }

    private var presetName: String {
        EQPreset.all.first { $0.id == settings.preset }?.name ?? String(localized: "Custom")
    }

    static func number(_ gain: Float) -> String {
        gain == 0 ? "0" : Double(gain).formatted(.number.precision(.fractionLength(0...1)).sign(strategy: .always()).locale(L10n.locale))
    }

    static func decibels(_ gain: Float) -> String { "\(number(gain)) dB" }

    private func update(_ change: (inout EQSettings) -> Void) {
        var value = settings
        change(&value)
        mixer.setEqualizer(value, for: row.id)
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch event.keyCode {
        case 123, 124: // ← →
            if usingKeys { band = min(max(band + (event.keyCode == 124 ? 1 : -1), 0), EQBand.count - 1) }
        case 125, 126: // ↓ ↑
            update { $0.setBand(band, $0.gains[band] + (event.keyCode == 126 ? 1 : -1)) }
        case 51: mixer.editing = nil
        case 49: update { $0.enabled.toggle() }
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "0": update { $0.setBand(band, 0) }
            case "r": update { $0.flatten() }
            case "p":
                let step = event.modifierFlags.contains(.shift) ? -1 : 1
                let index = EQPreset.all.firstIndex { $0.id == settings.preset } ?? (step > 0 ? -1 : 0)
                update { $0.apply(EQPreset.all[(index + step + EQPreset.all.count) % EQPreset.all.count]) }
            default: return false
            }
        }
        usingKeys = true
        return true
    }
}

/// Vertical slider for one band: AppKit's, which VoiceOver already knows how to read and adjust.
private struct BandSlider: NSViewRepresentable {
    let value: Float
    let label: String
    let text: String
    let onChange: (Float) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(value: 0, minValue: Double(EQBand.range.lowerBound), maxValue: Double(EQBand.range.upperBound),
                              target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        slider.isVertical = true
        slider.controlSize = .small
        slider.altIncrementValue = 1
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.onChange = onChange
        if slider.floatValue != value { slider.floatValue = value }
        slider.setAccessibilityLabel(label)
        slider.setAccessibilityValueDescription(text)
    }

    final class Coordinator: NSObject {
        var onChange: ((Float) -> Void)?

        @objc func changed(_ sender: NSSlider) {
            let value = EQBand.snapped(sender.floatValue)
            sender.floatValue = value
            onChange?(value)
        }
    }
}
