import AppKit
import SwiftUI

/// Eyedropper history: colors in "#RRGGBB" (sRGB), newest first.
final class ColorPickerStore: ObservableObject {
    static let shared = ColorPickerStore()
    static let limit = 24
    @Published private(set) var colors: [String]
    @Published var format: ColorFormat {
        didSet { UserDefaults.standard.set(format.rawValue, forKey: "colorFormat") }
    }
    /// The system only shows the loupe while the sampler exists.
    private var sampler: NSColorSampler?

    private init() {
        colors = (UserDefaults.standard.stringArray(forKey: "colorHistory") ?? []).filter { ColorFormat.components($0) != nil }
        format = UserDefaults.standard.string(forKey: "colorFormat").flatMap(ColorFormat.init) ?? .hex
    }

    /// Opens the system loupe (no Screen Recording needed); the chosen color is copied and saved.
    func pick() {
        guard sampler == nil else { return }
        WidgetPanelController.shared.close()
        let sampler = NSColorSampler()
        self.sampler = sampler
        sampler.show { [weak self] color in
            guard let self else { return }
            self.sampler = nil
            guard let color = color?.usingColorSpace(.sRGB) else { return }
            let hex = String(format: "#%02X%02X%02X", Int((color.redComponent * 255).rounded()),
                             Int((color.greenComponent * 255).rounded()), Int((color.blueComponent * 255).rounded()))
            self.add(hex)
            CopyFeedback.copy(self.format.text(hex), kind: .colorPicker, symbol: "eyedropper")
        }
    }

    func add(_ hex: String) {
        colors = Array(([hex] + colors.filter { $0 != hex }).prefix(Self.limit))
        save()
    }

    func remove(_ hex: String) {
        colors.removeAll { $0 == hex }
        save()
    }

    func clear() {
        colors = []
        save()
    }

    private func save() { UserDefaults.standard.set(colors, forKey: "colorHistory") }
}

enum ColorFormat: String, CaseIterable, Identifiable {
    case hex, rgb, hsl, swiftUI
    var id: String { rawValue }
    var title: String { self == .swiftUI ? "SwiftUI" : rawValue.uppercased() }

    static func components(_ hex: String) -> (r: Int, g: Int, b: Int)? {
        guard hex.count == 7, hex.first == "#", let value = Int(hex.dropFirst(), radix: 16) else { return nil }
        return (value >> 16 & 0xFF, value >> 8 & 0xFF, value & 0xFF)
    }

    func text(_ hex: String) -> String {
        guard let (r, g, b) = Self.components(hex) else { return hex }
        switch self {
        case .hex: return hex
        case .rgb: return "rgb(\(r), \(g), \(b))"
        case .hsl:
            let (red, green, blue) = (Double(r) / 255, Double(g) / 255, Double(b) / 255)
            let high = max(red, green, blue), low = min(red, green, blue)
            let light = (high + low) / 2, delta = high - low
            var hue = 0.0, saturation = 0.0
            if delta > 0 {
                saturation = delta / (1 - abs(2 * light - 1))
                if high == red { hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6) }
                else if high == green { hue = (blue - red) / delta + 2 }
                else { hue = (red - green) / delta + 4 }
                hue = (hue * 60 + 360).truncatingRemainder(dividingBy: 360)
            }
            return "hsl(\(Int(hue.rounded()) % 360), \(Int((saturation * 100).rounded()))%, \(Int((light * 100).rounded()))%)"
        case .swiftUI:
            return String(format: "Color(red: %.3f, green: %.3f, blue: %.3f)", locale: Locale(identifier: "en_US_POSIX"),
                          Double(r) / 255, Double(g) / 255, Double(b) / 255)
        }
    }

    static func color(_ hex: String) -> Color {
        let (r, g, b) = components(hex) ?? (128, 128, 128)
        return Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255)
    }
}

/// Copy by a widget: puts it on the clipboard and confirms in a short notice above the dock.
enum CopyFeedback {
    static func copy(_ text: String, kind: DockWidgetKind, symbol: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        DockToast.shared.show(id: "copied", kind: kind, symbol: symbol, tint: .dockAccent,
                              title: String(localized: "Copied"), message: preview(text), actions: [], duration: 1.5)
    }

    /// The notice grows with the text: for a long note only the beginning goes, on one line.
    private static func preview(_ text: String) -> String {
        let line = text.prefix(200).split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > 60 || text.count > 200 ? line.prefix(60) + "…" : line
    }
}

/// Up to four recent colors (click copies) and the loupe button. On a side dock, only the button.
struct ColorPickerFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = ColorPickerStore.shared

    var body: some View {
        WidgetCard(size: size) {
            HStack(spacing: size * 0.18) {
                if !vertical { swatches }
                Image(systemName: "eyedropper")
                    .font(.system(size: size * 0.3, weight: .semibold))
                    .frame(width: size * 0.68, height: size * 0.68)
                    .background(Circle().fill(Color.primary.opacity(0.1)))
                    .faceAction(.pickColor)
            }
            .padding(size * 0.1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var swatches: some View {
        let side = size * 0.35
        return VStack(spacing: size * 0.07) {
            ForEach(0..<2, id: \.self) { row in
                HStack(spacing: size * 0.07) {
                    ForEach(0..<2, id: \.self) { column in
                        swatch(row * 2 + column, side: side)
                    }
                }
            }
        }
    }

    @ViewBuilder private func swatch(_ index: Int, side: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.26, style: .continuous)
        if store.colors.indices.contains(index) {
            let hex = store.colors[index]
            shape.fill(ColorFormat.color(hex))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                .frame(width: side, height: side)
                .faceAction(.copyColor(hex))
        } else {
            shape.fill(Color.primary.opacity(0.08)).frame(width: side, height: side)
        }
    }
}

struct ColorPickerPanel: View {
    @ObservedObject private var store = ColorPickerStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Color picker").dockFont(.headline)
                Spacer()
                Picker("Format", selection: $store.format) {
                    ForEach(ColorFormat.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            Button { store.pick() } label: {
                Label("Pick a color from the screen", systemImage: "eyedropper").frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            if store.colors.isEmpty {
                Text("The colors you pick show up here.")
                    .dockFont(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(store.colors, id: \.self) { row($0) }
                    }
                }
                .frame(height: min(CGFloat(store.colors.count) * 34, 238))
                Button("Clear colors") { store.clear() }
                    .buttonStyle(.plain).dockFont(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(width: 320)
    }

    private func row(_ hex: String) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(ColorFormat.color(hex))
                .frame(width: 26, height: 26)
            Text(store.format.text(hex)).dockFont(.system(.callout, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.7)
            Spacer()
            Button { CopyFeedback.copy(store.format.text(hex), kind: .colorPicker, symbol: "eyedropper") } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.plain).help("Copy")
            Button { store.remove(hex) } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove")
        }
        .frame(height: 30)
        .contentShape(Rectangle())
        .onTapGesture { CopyFeedback.copy(store.format.text(hex), kind: .colorPicker, symbol: "eyedropper") }
    }
}
