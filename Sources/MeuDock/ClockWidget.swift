import SwiftUI

enum ClockStyle: String, CaseIterable, Identifiable {
    case analog, digital
    var id: String { rawValue }
    var title: String { self == .analog ? String(localized: "Analog (clock face)", defaultValue: "Analog") : String(localized: "Digital (clock face)", defaultValue: "Digital") }
}

struct ClockCity: Codable, Equatable, Identifiable {
    var name: String
    var timeZone: String
    var id: String { name + "|" + timeZone }
    var zone: TimeZone { TimeZone(identifier: timeZone) ?? .current }
}

/// Clock settings and the panel's cities.
final class ClockStore: ObservableObject {
    static let shared = ClockStore()

    @Published var style: ClockStyle { didSet { UserDefaults.standard.set(style.rawValue, forKey: "clockStyle") } }
    @Published var showSeconds: Bool { didSet { UserDefaults.standard.set(showSeconds, forKey: "clockSeconds") } }
    /// Panel (F11.9): dial, slider, best time, working hours and timer tabs.
    @Published var panelAnalog: Bool { didSet { UserDefaults.standard.set(panelAnalog, forKey: "clockPanelAnalog") } }
    @Published var showRuler: Bool { didSet { UserDefaults.standard.set(showRuler, forKey: "clockRuler") } }
    @Published var showBestTime: Bool { didSet { UserDefaults.standard.set(showBestTime, forKey: "clockBestTime") } }
    @Published var showTimerTabs: Bool { didSet { UserDefaults.standard.set(showTimerTabs, forKey: "clockTimerTabs") } }
    @Published var workStart: Int { didSet { UserDefaults.standard.set(workStart, forKey: "clockWorkStart") } }
    @Published var workEnd: Int { didSet { UserDefaults.standard.set(workEnd, forKey: "clockWorkEnd") } }
    @Published private(set) var cities: [ClockCity]
    /// The city of each copy of the "Another city" face, by widget id.
    @Published private var widgetCities: [String: ClockCity]

    private init() {
        let defaults = UserDefaults.standard
        style = ClockStyle(rawValue: defaults.string(forKey: "clockStyle") ?? "") ?? .analog
        showSeconds = defaults.object(forKey: "clockSeconds") as? Bool ?? true
        panelAnalog = defaults.bool(forKey: "clockPanelAnalog")
        showRuler = defaults.object(forKey: "clockRuler") as? Bool ?? true
        showBestTime = defaults.object(forKey: "clockBestTime") as? Bool ?? true
        showTimerTabs = defaults.object(forKey: "clockTimerTabs") as? Bool ?? true
        let start = min(max(defaults.object(forKey: "clockWorkStart") as? Int ?? 9, 0), 23)
        workStart = start
        workEnd = min(max(defaults.object(forKey: "clockWorkEnd") as? Int ?? 18, start + 1), 24)
        widgetCities = defaults.data(forKey: "clockWidgetCities")
            .flatMap { try? JSONDecoder().decode([String: ClockCity].self, from: $0) } ?? [:]
        if let data = defaults.data(forKey: "clockCities"), let saved = try? JSONDecoder().decode([ClockCity].self, from: data) {
            cities = saved
        } else {
            cities = [
                ClockCity(name: String(localized: "Lisbon"), timeZone: "Europe/Lisbon"),
                ClockCity(name: String(localized: "New York"), timeZone: "America/New_York"),
                ClockCity(name: String(localized: "Tokyo"), timeZone: "Asia/Tokyo"),
            ]
        }
    }

    /// With no choice, each copy takes a city from the clock's list, in order.
    func city(for widget: DockWidget) -> ClockCity {
        if let city = widgetCities[widget.id] { return city }
        guard !cities.isEmpty else { return ClockCity(name: GeoSearch.cityName(fromZone: TimeZone.current.identifier), timeZone: TimeZone.current.identifier) }
        return cities[(widget.copy - 1) % cities.count]
    }

    func setCity(_ city: ClockCity, for widget: DockWidget) {
        widgetCities[widget.id] = city
        UserDefaults.standard.set(try? JSONEncoder().encode(widgetCities), forKey: "clockWidgetCities")
    }

    func add(_ place: GeoPlace) {
        let city = ClockCity(name: place.name, timeZone: place.timeZone)
        guard !cities.contains(city) else { return }
        cities.append(city)
        save()
    }

    func remove(_ city: ClockCity) {
        cities.removeAll { $0 == city }
        save()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(cities), forKey: "clockCities")
    }
}

/// Clock face in the dock.
struct ClockFace: View {
    let size: CGFloat
    @ObservedObject private var store = ClockStore.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            WidgetCard(size: size) {
                Group {
                    switch store.style {
                    case .analog:
                        AnalogClock(date: context.date, zone: .current, showSeconds: store.showSeconds)
                            .padding(size * 0.1)
                    case .digital:
                        VStack(spacing: 0) {
                            Text(context.date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                                .faceFont(size * 0.3, weight: .semibold, design: .rounded)
                                .monospacedDigit()
                            FaceFit(context.date.formatted(.dateTime.weekday(.abbreviated).day()).replacingOccurrences(of: ".", with: "").uppercased(),
                                    context.date.formatted(.dateTime.day()))
                                .faceFont(size * 0.15, weight: .medium)
                                .foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                    }
                }
                .frame(width: size, height: size)
            }
        }
    }
}

/// Dial with hands, drawn on a Canvas.
struct AnalogClock: View {
    let date: Date
    let zone: TimeZone
    var showSeconds = true

    var body: some View {
        Canvas { context, canvas in
            let side = min(canvas.width, canvas.height)
            let center = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
            let radius = side / 2
            context.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: side, height: side)),
                         with: .color(.white))
            for tick in 0..<12 {
                let angle = Double(tick) / 12 * 2 * .pi
                let long = tick % 3 == 0
                let outer = radius * 0.9
                let inner = radius * (long ? 0.72 : 0.8)
                var path = Path()
                path.move(to: point(center, angle, inner))
                path.addLine(to: point(center, angle, outer))
                context.stroke(path, with: .color(.black.opacity(long ? 0.85 : 0.4)),
                               style: StrokeStyle(lineWidth: max(1, side * (long ? 0.035 : 0.02)), lineCap: .round))
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let parts = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
            let seconds = Double(parts.second ?? 0)
            let minutes = Double(parts.minute ?? 0) + seconds / 60
            let hours = Double((parts.hour ?? 0) % 12) + minutes / 60
            hand(&context, center, hours / 12, radius * 0.5, side * 0.06, .black)
            hand(&context, center, minutes / 60, radius * 0.75, side * 0.045, .black)
            if showSeconds {
                hand(&context, center, seconds / 60, radius * 0.8, side * 0.02, .orange)
            }
            let dot = side * 0.07
            context.fill(Path(ellipseIn: CGRect(x: center.x - dot / 2, y: center.y - dot / 2, width: dot, height: dot)),
                         with: .color(showSeconds ? .orange : .black))
        }
        .aspectRatio(1, contentMode: .fit)
        .shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5)
    }

    private func point(_ center: CGPoint, _ angle: Double, _ length: CGFloat) -> CGPoint {
        CGPoint(x: center.x + sin(angle) * length, y: center.y - cos(angle) * length)
    }

    private func hand(_ context: inout GraphicsContext, _ center: CGPoint, _ fraction: Double, _ length: CGFloat, _ width: CGFloat, _ color: Color) {
        var path = Path()
        path.move(to: point(center, fraction * 2 * .pi + .pi, length * 0.12))
        path.addLine(to: point(center, fraction * 2 * .pi, length))
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
