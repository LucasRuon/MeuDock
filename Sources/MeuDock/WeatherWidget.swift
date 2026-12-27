import SwiftUI

/// Forecast for a place, in the format MeuDock stores and shows.
struct WeatherReport: Codable, Equatable {
    struct Hour: Codable, Equatable { var time: Date; var temperature: Double; var code: Int; var isDay: Bool; var rainChance: Int }
    struct Day: Codable, Equatable {
        var date: Date; var minimum: Double; var maximum: Double; var code: Int; var rainChance: Int
        /// Optional: a forecast stored by earlier versions does not have them.
        var sunrise: Date?; var sunset: Date?
    }

    var fetched: Date
    var temperature: Double
    var apparent: Double
    var humidity: Int
    var wind: Double
    /// Where the wind comes from, in degrees. Optional: a forecast
    /// stored by earlier versions does not have it.
    var windDirection: Double?
    var gusts: Double?
    var code: Int
    var isDay: Bool
    var hours: [Hour]
    var days: [Day]
    var timeZone: String

    var zone: TimeZone { TimeZone(identifier: timeZone) ?? .current }

    /// The day of `date` at the forecast's place (the stored one may start yesterday).
    func sunDay(at date: Date) -> Day? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return days.first { calendar.isDate($0.date, inSameDayAs: date) } ?? days.first
    }

    func nextSunEvent(after date: Date) -> (time: Date, rising: Bool)? {
        days.lazy.flatMap { [($0.sunrise, true), ($0.sunset, false)] }
            .compactMap { time, rising in time.map { (time: $0, rising: rising) } }
            .first { $0.time > date }
    }

    func clock(_ time: Date) -> String {
        time.formatted(Date.FormatStyle(locale: L10n.locale, timeZone: zone).hour().minute())
    }
}

/// Temperature and wind units. The forecast is stored in °C and
/// km/h; conversion happens when writing it out.
enum WeatherUnits: String, CaseIterable, Identifiable {
    case auto, metric, imperial
    static let key = "weatherUnits"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return String(localized: "Automatic")
        case .metric: return "°C, km/h"
        case .imperial: return "°F, mph"
        }
    }

    static var current: WeatherUnits { UserDefaults.standard.string(forKey: key).flatMap(WeatherUnits.init) ?? .auto }

    /// On automatic, follows the Mac's region.
    static var isImperial: Bool {
        switch current {
        case .auto: return Locale.current.measurementSystem == .us
        case .metric: return false
        case .imperial: return true
        }
    }
}

/// Weather condition from the WMO code that Open-Meteo returns.
enum WeatherCondition {
    static func title(_ code: Int) -> String {
        switch code {
        case 0: return String(localized: "Clear sky")
        case 1: return String(localized: "Mostly clear")
        case 2: return String(localized: "Partly cloudy")
        case 3: return String(localized: "Cloudy")
        case 45, 48: return String(localized: "Fog")
        case 51, 53, 55: return String(localized: "Drizzle")
        case 56, 57: return String(localized: "Freezing drizzle")
        case 61: return String(localized: "Light rain")
        case 63: return String(localized: "Rain")
        case 65: return String(localized: "Heavy rain")
        case 66, 67: return String(localized: "Freezing rain")
        case 71, 73, 75, 77: return String(localized: "Snow")
        case 80, 81: return String(localized: "Rain showers")
        case 82: return String(localized: "Heavy showers")
        case 85, 86: return String(localized: "Snow showers")
        case 95: return String(localized: "Thunderstorm")
        case 96, 99: return String(localized: "Thunderstorm with hail")
        default: return "—"
        }
    }

    static func symbol(_ code: Int, isDay: Bool = true) -> String {
        switch code {
        case 0: return isDay ? "sun.max.fill" : "moon.stars.fill"
        case 1, 2: return isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51, 53, 55, 56, 57: return "cloud.drizzle.fill"
        case 61, 63, 66, 67, 80, 81: return "cloud.rain.fill"
        case 65, 82: return "cloud.heavyrain.fill"
        case 71, 73, 75, 77, 85, 86: return "cloud.snow.fill"
        case 95, 96, 99: return "cloud.bolt.rain.fill"
        default: return "questionmark"
        }
    }
}

enum WeatherAPI {
    private struct Response: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let apparent_temperature: Double
            let relative_humidity_2m: Int
            let wind_speed_10m: Double
            let wind_direction_10m: Double?
            let wind_gusts_10m: Double?
            let weather_code: Int
            let is_day: Int
        }
        struct Hourly: Decodable {
            let time: [String]
            let temperature_2m: [Double]
            let weather_code: [Int]
            let is_day: [Int]
            let precipitation_probability: [Int?]
        }
        struct Daily: Decodable {
            let time: [String]
            let temperature_2m_min: [Double]
            let temperature_2m_max: [Double]
            let weather_code: [Int]
            let precipitation_probability_max: [Int?]
            let sunrise: [String?]
            let sunset: [String?]
        }
        let timezone: String
        let current: Current
        let hourly: Hourly
        let daily: Daily
    }

    static func fetch(_ place: GeoPlace) async throws -> WeatherReport {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(place.latitude)),
            URLQueryItem(name: "longitude", value: String(place.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,relative_humidity_2m,wind_speed_10m,wind_direction_10m,wind_gusts_10m,weather_code,is_day"),
            URLQueryItem(name: "hourly", value: "temperature_2m,weather_code,is_day,precipitation_probability"),
            URLQueryItem(name: "daily", value: "temperature_2m_min,temperature_2m_max,weather_code,precipitation_probability_max,sunrise,sunset"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: "7"),
        ]
        let (data, _) = try await URLSession.shared.data(from: components.url!)
        let r = try JSONDecoder().decode(Response.self, from: data)
        let zone = TimeZone(identifier: r.timezone) ?? .current
        let hourParser = DateFormatter()
        hourParser.dateFormat = "yyyy-MM-dd'T'HH:mm"
        hourParser.timeZone = zone
        hourParser.locale = Locale(identifier: "en_US_POSIX")
        let dayParser = DateFormatter()
        dayParser.dateFormat = "yyyy-MM-dd"
        dayParser.timeZone = zone
        dayParser.locale = Locale(identifier: "en_US_POSIX")
        let now = Date()
        var hours: [WeatherReport.Hour] = []
        for (i, text) in r.hourly.time.enumerated() {
            guard let time = hourParser.date(from: text), time > now.addingTimeInterval(-3600) else { continue }
            hours.append(.init(time: time, temperature: r.hourly.temperature_2m[i], code: r.hourly.weather_code[i],
                               isDay: r.hourly.is_day[i] == 1, rainChance: r.hourly.precipitation_probability[i] ?? 0))
            if hours.count == 12 { break }
        }
        let days: [WeatherReport.Day] = r.daily.time.enumerated().compactMap { i, text in
            guard let date = dayParser.date(from: text) else { return nil }
            return .init(date: date, minimum: r.daily.temperature_2m_min[i], maximum: r.daily.temperature_2m_max[i],
                         code: r.daily.weather_code[i], rainChance: r.daily.precipitation_probability_max[i] ?? 0,
                         sunrise: r.daily.sunrise[i].flatMap(hourParser.date(from:)),
                         sunset: r.daily.sunset[i].flatMap(hourParser.date(from:)))
        }
        return WeatherReport(
            fetched: now, temperature: r.current.temperature_2m, apparent: r.current.apparent_temperature,
            humidity: r.current.relative_humidity_2m, wind: r.current.wind_speed_10m,
            windDirection: r.current.wind_direction_10m, gusts: r.current.wind_gusts_10m,
            code: r.current.weather_code, isDay: r.current.is_day == 1,
            hours: hours, days: days, timeZone: r.timezone
        )
    }
}

/// Chosen place, last forecast (stored to open with data already) and an update every 15 minutes.
@MainActor
final class WeatherStore: ObservableObject {
    static let shared = WeatherStore()

    @Published private(set) var place: GeoPlace?
    @Published private(set) var report: WeatherReport?
    @Published private(set) var loading = false
    @Published private(set) var failed = false
    /// Published so the faces and the panel redraw when the choice changes.
    @Published var units = WeatherUnits.current {
        didSet { UserDefaults.standard.set(units.rawValue, forKey: WeatherUnits.key) }
    }
    private var timer: Timer?
    /// The city of each copy of the "City weather" face, by widget id, and the forecast of each city.
    @Published private var widgetPlaces: [String: GeoPlace]
    @Published private var cityReports: [String: WeatherReport] = [:]
    @Published private var cityFailed: Set<String> = []
    private var cityLoading: Set<String> = []
    private static let placesKey = "weatherWidgetPlaces"

    private init() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: "weatherPlace") { place = try? JSONDecoder().decode(GeoPlace.self, from: data) }
        if let data = defaults.data(forKey: "weatherReport") { report = try? JSONDecoder().decode(WeatherReport.self, from: data) }
        widgetPlaces = defaults.data(forKey: Self.placesKey)
            .flatMap { try? JSONDecoder().decode([String: GeoPlace].self, from: $0) } ?? [:]
        // Forecast stored from before sunrise and sunset existed: show it, but fetch again at the first chance.
        if report?.days.first?.sunrise == nil { report?.fetched = .distantPast }
    }

    // MARK: City of a copy

    /// With no city of its own (or no widget), the main weather's.
    func place(for widget: DockWidget?) -> GeoPlace? { widget.flatMap { widgetPlaces[$0.id] } ?? place }

    func report(for widget: DockWidget?) -> WeatherReport? {
        guard let own = widget.flatMap({ widgetPlaces[$0.id] }) else { return report }
        return cityReports[own.id]
    }

    func failed(for widget: DockWidget?) -> Bool {
        guard let own = widget.flatMap({ widgetPlaces[$0.id] }) else { return failed }
        return cityFailed.contains(own.id)
    }

    func choose(_ place: GeoPlace, for widget: DockWidget?) {
        guard let widget else { choose(place); return }
        guard place.latitude != 0 || place.longitude != 0 else { return }
        widgetPlaces[widget.id] = place
        Self.save(widgetPlaces)
        refresh(for: widget)
    }

    /// The copy in a duplicated workspace takes the city. Written directly to settings, so the main store does
    /// not have to be created on the wrong thread.
    nonisolated static func copyChoice(from old: DockWidget, to new: DockWidget) {
        MainActor.assumeIsolated {
            // With no city of its own on the original, the copy also follows the
            // main one: the number may be that of a copy already removed.
            shared.widgetPlaces[new.id] = shared.widgetPlaces[old.id]
            save(shared.widgetPlaces)
        }
    }

    private static func save(_ places: [String: GeoPlace]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(places), forKey: placesKey)
    }

    func refreshIfStale(for widget: DockWidget?) {
        guard let own = widget.flatMap({ widgetPlaces[$0.id] }) else { refreshIfStale(); return }
        if let report = cityReports[own.id], Date().timeIntervalSince(report.fetched) <= Self.maxAge { return }
        refresh(for: widget)
    }

    func refresh(for widget: DockWidget?) {
        guard let own = widget.flatMap({ widgetPlaces[$0.id] }) else { refresh(); return }
        guard !cityLoading.contains(own.id) else { return }
        cityLoading.insert(own.id)
        Task {
            do {
                cityReports[own.id] = try await WeatherAPI.fetch(own)
                cityFailed.remove(own.id)
            } catch {
                NSLog("MeuDock: weather failed: \(error)")
                cityFailed.insert(own.id)
            }
            cityLoading.remove(own.id)
        }
    }

    private static var maxAge: TimeInterval { Double(15 * 60 * PowerSaver.factor) }

    /// Starts updating (called when the widget appears; with no
    /// widget in the dock, nothing goes to the network).
    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshIfStale() }
        }
        refreshIfStale()
    }

    func refreshIfStale() {
        guard let report else { refresh(); return }
        if Date().timeIntervalSince(report.fetched) > Self.maxAge { refresh() }
    }

    func refresh() {
        guard !loading else { return }
        loading = true
        Task {
            if place == nil { await guessPlace() }
            guard let place else { loading = false; failed = true; return }
            do {
                let report = try await WeatherAPI.fetch(place)
                self.report = report
                failed = false
                UserDefaults.standard.set(try? JSONEncoder().encode(report), forKey: "weatherReport")
            } catch {
                NSLog("MeuDock: weather failed: \(error)")
                failed = true
            }
            loading = false
        }
    }

    func choose(_ place: GeoPlace) {
        // An offline search result has no coordinates: it is no good for a forecast.
        guard place.latitude != 0 || place.longitude != 0 else { return }
        self.place = place
        report = nil
        UserDefaults.standard.set(try? JSONEncoder().encode(place), forKey: "weatherPlace")
        UserDefaults.standard.removeObject(forKey: "weatherReport")
        loading = false
        refresh()
    }

    /// With no place chosen, uses the city of the Mac's time zone (does not ask for Location).
    private func guessPlace() async {
        let city = GeoSearch.cityName(fromZone: TimeZone.current.identifier)
        let found = await GeoSearch.search(city)
        if let first = found.first(where: { $0.timeZone == TimeZone.current.identifier }) ?? found.first,
           first.latitude != 0 || first.longitude != 0 {
            place = first
            UserDefaults.standard.set(try? JSONEncoder().encode(first), forKey: "weatherPlace")
        }
    }
}

func temperatureText(_ celsius: Double) -> String {
    "\(Int((WeatherUnits.isImperial ? celsius * 9 / 5 + 32 : celsius).rounded()))°"
}

var windUnit: String { WeatherUnits.isImperial ? "mph" : "km/h" }
func windValue(_ kmh: Double) -> Int { Int((WeatherUnits.isImperial ? kmh / 1.609344 : kmh).rounded()) }
func windText(_ kmh: Double) -> String { "\(windValue(kmh)) \(windUnit)" }

/// Weather face in the dock: condition icon, temperature and place.
struct WeatherFace: View {
    let size: CGFloat
    var vertical = false
    @ObservedObject private var store = WeatherStore.shared

    var body: some View {
        WidgetCard(size: size) {
            if vertical { column } else { row }
        }
        .faceService { store.start() }
    }

    private var symbol: String {
        store.report.map { WeatherCondition.symbol($0.code, isDay: $0.isDay) } ?? "cloud.sun"
    }

    private var column: some View {
        VStack(spacing: size * 0.06) {
            Image(systemName: symbol)
                .symbolRenderingMode(.multicolor)
                .font(.system(size: size * 0.42))
            Text(store.report.map { temperatureText($0.temperature) } ?? "--°")
                .faceFont(size * 0.3, weight: .semibold, design: .rounded)
                .monospacedDigit()
            Text(store.place?.name ?? String(localized: "Weather"))
                .faceFont(size * 0.14, weight: .medium)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(size * 0.08)
        .frame(width: size, height: size * 2)
    }

    private var row: some View {
            HStack(spacing: size * 0.08) {
                Image(systemName: symbol)
                    .symbolRenderingMode(.multicolor)
                    .font(.system(size: size * 0.42))
                    .frame(width: size * 0.6)
                VStack(alignment: .leading, spacing: 0) {
                    Text(store.report.map { temperatureText($0.temperature) } ?? "--°")
                        .faceFont(size * 0.34, weight: .semibold, design: .rounded)
                        .monospacedDigit()
                    Text(store.place?.name ?? String(localized: "Weather"))
                        .faceFont(size * 0.16, weight: .medium)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, size * 0.12)
            .frame(width: size * 2, height: size)
    }
}

/// Weather panel: now, next hours and the week.
struct WeatherPanel: View {
    /// The "City weather" copy that opened the panel; nil is the main weather.
    var widget: DockWidget?
    @ObservedObject private var store = WeatherStore.shared
    @State private var choosing = false

    private var report: WeatherReport? { store.report(for: widget) }
    private var place: GeoPlace? { store.place(for: widget) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let report {
                Divider()
                hours(report)
                Divider()
                days(report)
            } else if store.failed(for: widget) {
                Text("No forecast right now. Check the connection and try again.")
                    .dockFont(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
            Divider()
            footer
        }
        .frame(width: 340)
        .onAppear { store.start(); store.refreshIfStale(for: widget) }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(place?.name ?? String(localized: "Weather")).dockFont(.title3.weight(.semibold))
                if let report {
                    Text(temperatureText(report.temperature))
                        .dockFont(.system(size: 44, weight: .light, design: .rounded))
                    Text(WeatherCondition.title(report.code)).dockFont(.callout)
                    if let today = report.days.first {
                        Text("High \(temperatureText(today.maximum))  Low \(temperatureText(today.minimum))")
                            .dockFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let sun = report.sunDay(at: Date()), let rise = sun.sunrise, let set = sun.sunset {
                        HStack(spacing: 10) {
                            Label(report.clock(rise), systemImage: "sunrise.fill").help("Sunrise")
                            Label(report.clock(set), systemImage: "sunset.fill").help("Sunset")
                        }
                        .labelStyle(.titleAndIcon)
                        .dockFont(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            if let report {
                VStack(alignment: .trailing, spacing: 6) {
                    Image(systemName: WeatherCondition.symbol(report.code, isDay: report.isDay))
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 44))
                    Group {
                        Text("Feels like \(temperatureText(report.apparent))")
                        Text("Humidity \(report.humidity)%")
                        Text("Wind \(windText(report.wind))")
                    }
                    .dockFont(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func hours(_ report: WeatherReport) -> some View {
        let zone = TimeZone(identifier: report.timeZone) ?? .current
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(Array(report.hours.enumerated()), id: \.offset) { index, hour in
                    VStack(spacing: 6) {
                        Text(index == 0 ? String(localized: "Now") : hour.time.formatted(Date.FormatStyle(timeZone: zone).hour(.twoDigits(amPM: .omitted))) + "h")
                            .dockFont(.caption)
                            .foregroundStyle(.secondary)
                        Image(systemName: WeatherCondition.symbol(hour.code, isDay: hour.isDay))
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 18))
                            .frame(height: 22)
                        Text(temperatureText(hour.temperature)).dockFont(.callout.weight(.medium)).monospacedDigit()
                        Text(hour.rainChance >= 20 ? "\(hour.rainChance)%" : " ")
                            .dockFont(.caption2)
                            .foregroundStyle(.cyan)
                    }
                }
            }
        }
    }

    private func days(_ report: WeatherReport) -> some View {
        let zone = TimeZone(identifier: report.timeZone) ?? .current
        let low = report.days.map(\.minimum).min() ?? 0
        let high = report.days.map(\.maximum).max() ?? 1
        return VStack(spacing: 6) {
            ForEach(Array(report.days.enumerated()), id: \.offset) { index, day in
                HStack(spacing: 10) {
                    Text(index == 0 ? String(localized: "Today") : day.date.formatted(Date.FormatStyle(timeZone: zone).weekday(.abbreviated)).capitalizedFirst)
                        .frame(width: 44, alignment: .leading)
                    Image(systemName: WeatherCondition.symbol(day.code))
                        .symbolRenderingMode(.multicolor)
                        .frame(width: 24)
                    Text(day.rainChance >= 20 ? "\(day.rainChance)%" : "")
                        .dockFont(.caption2)
                        .foregroundStyle(.cyan)
                        .frame(width: 30, alignment: .leading)
                    Text(temperatureText(day.minimum)).foregroundStyle(.secondary).frame(width: 32, alignment: .trailing)
                    TemperatureBar(low: low, high: high, minimum: day.minimum, maximum: day.maximum)
                        .frame(height: 5)
                    Text(temperatureText(day.maximum)).frame(width: 32, alignment: .trailing)
                }
                .dockFont(.callout)
                .monospacedDigit()
            }
        }
    }

    private var footer: some View {
        Group {
            if choosing {
                CitySearchField(prompt: String(localized: "Search city")) { place in
                    store.choose(place, for: widget)
                    choosing = false
                }
            } else {
                HStack {
                    Button {
                        choosing = true
                    } label: {
                        Label("Change city", systemImage: "location")
                    }
                    Spacer()
                    // No time in a forecast stored by an earlier version (see `init`).
                    if let report, report.fetched != .distantPast {
                        Text(String(localized: "Updated at ") + report.fetched.formatted(.dateTime.hour().minute()))
                            .dockFont(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    Button {
                        store.refresh(for: widget)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .help("Refresh")
                    .disabled(store.loading)
                }
                .buttonStyle(.borderless)
                .dockFont(.callout)
            }
        }
    }
}

/// Range from the day's low to high within the week's range.
struct TemperatureBar: View {
    let low: Double
    let high: Double
    let minimum: Double
    let maximum: Double

    var body: some View {
        GeometryReader { geo in
            let span = max(high - low, 1)
            let start = (minimum - low) / span * geo.size.width
            let end = (maximum - low) / span * geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule()
                    .fill(LinearGradient(colors: [.cyan, .yellow, .orange], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(end - start, 5))
                    .offset(x: start)
            }
        }
    }
}

/// Weather settings: the units. The city is changed in the widget's panel.
struct WeatherSettingsSection: View {
    @ObservedObject private var store = WeatherStore.shared

    var body: some View {
        Section("Units") {
            Picker("Temperature and wind", selection: $store.units) {
                ForEach(WeatherUnits.allCases) { Text(verbatim: $0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }
}
