import SwiftUI

enum ConverterCategory: String, CaseIterable, Identifiable {
    case length, mass, temperature, volume, area, speed, data, time
    var id: String { rawValue }

    var title: String {
        switch self {
        case .length: return String(localized: "Length")
        case .mass: return String(localized: "Mass")
        case .temperature: return String(localized: "Temperature")
        case .volume: return String(localized: "Volume")
        case .area: return String(localized: "Area")
        case .speed: return String(localized: "Speed")
        case .data: return String(localized: "Data")
        case .time: return String(localized: "Time (unit)", defaultValue: "Time")
        }
    }

    /// The category's units; the first and second are the initial pair.
    var units: [Dimension] {
        switch self {
        case .length:
            return [UnitLength.kilometers, UnitLength.miles, UnitLength.meters, UnitLength.centimeters, UnitLength.millimeters,
                    UnitLength.inches, UnitLength.feet, UnitLength.yards, UnitLength.nauticalMiles]
        case .mass:
            return [UnitMass.kilograms, UnitMass.pounds, UnitMass.grams, UnitMass.milligrams, UnitMass.ounces, UnitMass.metricTons]
        case .temperature:
            return [UnitTemperature.celsius, UnitTemperature.fahrenheit, UnitTemperature.kelvin]
        case .volume:
            return [UnitVolume.liters, UnitVolume.gallons, UnitVolume.milliliters, UnitVolume.cubicMeters, UnitVolume.cups,
                    UnitVolume.fluidOunces, UnitVolume.tablespoons, UnitVolume.teaspoons]
        case .area:
            return [UnitArea.squareMeters, UnitArea.squareFeet, UnitArea.squareCentimeters, UnitArea.squareKilometers,
                    UnitArea.hectares, UnitArea.acres, UnitArea.squareMiles]
        case .speed:
            return [UnitSpeed.kilometersPerHour, UnitSpeed.milesPerHour, UnitSpeed.metersPerSecond, UnitSpeed.knots]
        case .data:
            return [UnitInformationStorage.gigabytes, UnitInformationStorage.megabytes, UnitInformationStorage.terabytes,
                    UnitInformationStorage.kilobytes, UnitInformationStorage.bytes, UnitInformationStorage.gibibytes,
                    UnitInformationStorage.mebibytes]
        case .time:
            // Foundation stops at hours: the day is ours, built on the second.
            return [UnitDuration.hours, UnitDuration.minutes, UnitDuration.seconds, UnitDuration.days]
        }
    }
}

private extension UnitDuration {
    static let days = UnitDuration(symbol: "d", converter: UnitConverterLinear(coefficient: 86_400))
}

/// The last conversion, which the face shows.
final class ConverterStore: ObservableObject {
    static let shared = ConverterStore()

    @Published var category: ConverterCategory {
        didSet {
            guard category != oldValue else { return }
            from = 0
            to = 1
            save()
        }
    }
    @Published var from: Int { didSet { save() } }
    @Published var to: Int { didSet { save() } }
    @Published var input: String { didSet { save() } }

    private init() {
        let defaults = UserDefaults.standard
        let category = defaults.string(forKey: "converterCategory").flatMap(ConverterCategory.init) ?? .length
        let count = category.units.count
        self.category = category
        from = min(max(defaults.object(forKey: "converterFrom") as? Int ?? 0, 0), count - 1)
        to = min(max(defaults.object(forKey: "converterTo") as? Int ?? 1, 0), count - 1)
        input = defaults.string(forKey: "converterValue") ?? "10"
    }

    private func save() {
        let defaults = UserDefaults.standard
        defaults.set(category.rawValue, forKey: "converterCategory")
        defaults.set(from, forKey: "converterFrom")
        defaults.set(to, forKey: "converterTo")
        defaults.set(input, forKey: "converterValue")
    }

    func swap() {
        let result = result.map(Self.plain)
        (from, to) = (to, from)
        if let result { input = result }
    }

    private var units: [Dimension] { category.units }
    var fromUnit: Dimension { units[min(from, units.count - 1)] }
    var toUnit: Dimension { units[min(to, units.count - 1)] }

    /// Accepts a comma or a period for decimals; with both, the last one is the decimal.
    static func number(_ text: String) -> Double? {
        var clean = text.filter { !$0.isWhitespace }
        if let comma = clean.lastIndex(of: ","), let dot = clean.lastIndex(of: ".") {
            clean.removeAll { $0 == (comma > dot ? "." : ",") }
        }
        guard let value = Double(clean.replacingOccurrences(of: ",", with: ".")), value.isFinite else { return nil }
        return value
    }

    var result: Double? {
        guard let value = Self.number(input) else { return nil }
        let base = fromUnit.converter.baseUnitValue(fromValue: value)
        return toUnit.converter.value(fromBaseUnitValue: base)
    }

    /// Up to six significant digits, in the language's format.
    static func format(_ value: Double) -> String {
        value.formatted(.number.precision(.significantDigits(1...(abs(value) >= 1e6 ? 10 : 6))))
    }

    /// The same, without a thousands separator, to go back into a field.
    private static func plain(_ value: Double) -> String {
        value.formatted(.number.precision(.significantDigits(1...10)).grouping(.never))
    }

    static func name(_ unit: Dimension) -> String {
        if unit.symbol == "d" { return String(localized: "days") }
        let formatter = MeasurementFormatter()
        formatter.unitStyle = .long
        formatter.locale = .autoupdatingCurrent
        return formatter.string(from: unit)
    }
}

/// The input on top and the result below.
struct ConverterFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = ConverterStore.shared

    var body: some View {
        WidgetCard(size: size) {
            VStack(alignment: vertical ? .center : .leading, spacing: size * 0.02) {
                if !vertical || !FaceText.isCompact(size) {
                Text("\(ConverterStore.number(store.input).map(ConverterStore.format) ?? "–") \(store.fromUnit.symbol)")
                    .faceFont(size * (vertical ? 0.17 : 0.2), weight: .semibold)
                    .foregroundStyle(.secondary)
                }
                // On the side, a long result loses decimal places until it fits.
                FaceFit(vertical ? (store.result.map(ConverterStore.format) ?? "–")
                                 : "\(store.result.map(ConverterStore.format) ?? "–") \(store.toUnit.symbol)",
                        store.result.map { $0.formatted(.number.precision(.significantDigits(1...3)).locale(L10n.locale)) } ?? "–",
                        store.result.map { $0.formatted(.number.notation(.compactName).locale(L10n.locale)) } ?? "–")
                    .faceFont(size * (vertical ? 0.24 : 0.3), weight: .bold)
                if vertical {
                    Text(store.toUnit.symbol).faceFont(size * 0.17).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .padding(.horizontal, size * (vertical ? 0.06 : 0.18))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: vertical ? .center : .leading)
        }
    }
}

struct ConverterPanel: View {
    @ObservedObject private var store = ConverterStore.shared
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Unit converter").dockFont(.headline)
            Picker("Category", selection: $store.category) {
                ForEach(ConverterCategory.allCases) { Text($0.title).tag($0) }
            }
            HStack(spacing: 8) {
                TextField("Value", text: $store.input)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .frame(width: 110)
                unitPicker("From", $store.from)
            }
            HStack(spacing: 8) {
                Text(store.result.map(ConverterStore.format) ?? "–")
                    .dockFont(.system(.title3, design: .rounded).weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(width: 110, alignment: .leading)
                    .textSelection(.enabled)
                unitPicker("To", $store.to)
            }
            HStack {
                Button { store.swap() } label: { Label(String(localized: "Swap (units)", defaultValue: "Swap"), systemImage: "arrow.up.arrow.down") }
                Spacer()
                Button("Copy result") {
                    guard let result = store.result else { return }
                    CopyFeedback.copy("\(ConverterStore.format(result)) \(store.toUnit.symbol)", kind: .converter,
                                      symbol: "arrow.left.arrow.right")
                }
                .disabled(store.result == nil)
            }
        }
        .frame(width: 300)
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    private func unitPicker(_ label: LocalizedStringKey, _ selection: Binding<Int>) -> some View {
        Picker(label, selection: selection) {
            ForEach(Array(store.category.units.enumerated()), id: \.offset) { index, unit in
                Text(ConverterStore.name(unit)).tag(index)
            }
        }
        .labelsHidden()
        .frame(maxWidth: .infinity)
        // Switching category rebuilds the list: without this the menu keeps the old names.
        .id(store.category)
    }
}
