import SwiftUI

// The weather faces besides "Current weather". On a side dock, the wide ones become a square with the
// essentials.

struct WeatherStyleFace: View {
    let widget: DockWidget
    let style: WidgetStyle
    let size: CGFloat
    let vertical: Bool
    @ObservedObject private var store = WeatherStore.shared
    @Environment(\.isGalleryFace) private var isGalleryFace

    /// Only "City weather" has its own city; the others follow the main weather.
    private var own: DockWidget? { style == .weatherCity ? widget : nil }
    private var report: WeatherReport? { store.report(for: own) }
    private var city: String { store.place(for: own)?.name ?? String(localized: "Weather") }

    var body: some View {
        content
            .faceService { store.start() }
            // The own city isn't on the main weather timer: it updates while the face is on screen.
            .task(id: own.flatMap { store.place(for: $0)?.id }) {
                guard let own, !isGalleryFace else { return }
                while !Task.isCancelled {
                    store.refreshIfStale(for: own)
                    try? await Task.sleep(for: .seconds(60))
                }
            }
    }

    @ViewBuilder private var content: some View {
        if vertical { compact } else {
            switch style {
            case .weatherCity: cityCard
            case .wind: wind
            case .dateWeather: dateWeather
            case .forecast: forecast
            case .todayAhead: todayAhead
            case .nextHours: nextHours
            case .sunTimes: SunArcFace(report: report, size: size)
            default: compact
            }
        }
    }

    /// Condition and temperature in a square: "Mini weather" and the side form of the wide ones.
    @ViewBuilder private var compact: some View {
        switch style {
        case .wind:
            VStack(spacing: 0) {
                arrow(size * 0.3)
                value(report.map { "\(windValue($0.wind))" } ?? "--", 0.3)
                if !FaceText.isCompact(size) { caption(windUnit) }
            }
        case .dateWeather:
            VStack(spacing: 0) {
                FaceFit(format(Date(), .dateTime.weekday(.abbreviated).day()), format(Date(), .dateTime.day()))
                    .faceFont(size * 0.15, weight: .medium).foregroundStyle(.secondary)
                symbol(report?.code, isDay: report?.isDay ?? true, 0.28)
                value(temperature(report?.temperature), 0.24)
            }
        case .sunTimes:
            sunCompact
        default:
            VStack(spacing: size * 0.02) {
                symbol(report?.code, isDay: report?.isDay ?? true, 0.38)
                value(temperature(report?.temperature), 0.28)
                if style == .weatherCity, !FaceText.isCompact(size) { caption(city) }
            }
        }
    }

    /// On a side dock, whichever of the two comes next: sunrise or sunset.
    private var sunCompact: some View {
        TimelineView(.everyMinute) { context in
            let next = report?.nextSunEvent(after: context.date)
            VStack(spacing: size * 0.04) {
                Image(systemName: next?.rising == true ? "sunrise.fill" : "sunset.fill")
                    .symbolRenderingMode(.multicolor)
                    .font(.system(size: size * 0.36))
                let time = next.map { report?.clock($0.time) ?? "" } ?? "--:--"
                // "6:53 PM" doesn't fit in a small icon: drop the period.
                FaceFit(time, time.components(separatedBy: .whitespaces).first ?? time)
                    .faceFont(size * 0.24, weight: .semibold, design: .rounded).monospacedDigit()
            }
        }
    }

    private var cityCard: some View {
        HStack(spacing: size * 0.1) {
            VStack(alignment: .leading, spacing: 0) {
                Text(city).faceFont(size * 0.21, weight: .semibold)
                caption(report.map { WeatherCondition.title($0.code) } ?? "—")
                if !FaceText.isCompact(size) {
                    FaceFit(extremes, report?.days.first.map { "\(temperatureText($0.maximum)) / \(temperatureText($0.minimum))" } ?? " ")
                        .faceFont(size * 0.15, weight: .medium).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            symbol(report?.code, isDay: report?.isDay ?? true, 0.3)
            value(temperature(report?.temperature), 0.38)
        }
        .padding(.horizontal, size * 0.1)
    }

    private var extremes: String {
        guard let day = report?.days.first else { return " " }
        return String(localized: "High \(temperatureText(day.maximum))  Low \(temperatureText(day.minimum))")
    }

    private var wind: some View {
        HStack(spacing: size * 0.14) {
            ZStack {
                Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 1)
                // On a small icon the compass rose letters would land on top of the arrow.
                ForEach(FaceText.isCompact(size) ? [] : Array([String(localized: "N"), String(localized: "E"), String(localized: "S"), String(localized: "W")].enumerated()), id: \.offset) { index, letter in
                    let angle = Double(index) * .pi / 2
                    Text(letter)
                        .faceFont(size * 0.11, weight: .semibold)
                        .foregroundStyle(.secondary)
                        .offset(x: sin(angle) * size * 0.3, y: -cos(angle) * size * 0.3)
                }
                arrow(size * 0.3)
            }
            .frame(width: size * 0.82, height: size * 0.82)
            VStack(alignment: .leading, spacing: 0) {
                value(report.map { windText($0.wind) } ?? "-- \(windUnit)", 0.24)
                FaceFit(report?.windDirection.map { String(localized: "Wind from \(Self.compass($0))") } ?? String(localized: "Wind"),
                        report?.windDirection.map(Self.compass) ?? "")
                    .faceFont(size * 0.15, weight: .medium).foregroundStyle(.secondary)
                if !FaceText.isCompact(size) {
                    FaceFit(report?.gusts.map { String(localized: "Gusts of \(windText($0))") } ?? " ",
                            report?.gusts.map { String(localized: "Gusts \(windText($0))", comment: "Wind gusts, abbreviated") } ?? " ",
                            report?.gusts.map(windText) ?? " ")
                        .faceFont(size * 0.15, weight: .medium).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, size * 0.08)
    }

    /// The arrow points where the wind is going, the opposite of where it comes from.
    private func arrow(_ side: CGFloat) -> some View {
        Image(systemName: "location.north.fill")
            .font(.system(size: side))
            .rotationEffect(.degrees((report?.windDirection ?? 180) + 180))
            .opacity(report?.windDirection == nil ? 0.3 : 1)
    }

    static func compass(_ degrees: Double) -> String {
        let names = [String(localized: "N"), String(localized: "NE"), String(localized: "E"), String(localized: "SE"),
                     String(localized: "S"), String(localized: "SW"), String(localized: "W"), String(localized: "NW")]
        return names[Int((degrees / 45).rounded()) % 8]
    }

    private var dateWeather: some View {
        TimelineView(.everyMinute) { context in
            HStack(spacing: size * 0.1) {
                VStack(alignment: .leading, spacing: 0) {
                    caption(format(context.date, .dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                    value(context.date.formatted(Date.FormatStyle(locale: L10n.locale).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)), 0.34)
                }
                Spacer(minLength: 0)
                VStack(spacing: 0) {
                    symbol(report?.code, isDay: report?.isDay ?? true, 0.28)
                    value(temperature(report?.temperature), 0.24)
                }
            }
            .padding(.horizontal, size * 0.14)
        }
    }

    private var forecast: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                value(temperature(report?.temperature), 0.4)
                caption(city)
            }
            .frame(maxWidth: size * 1.2, alignment: .leading)
            Spacer(minLength: 0)
            days(1...3)
        }
        .padding(.horizontal, size * 0.12)
    }

    private var todayAhead: some View {
        HStack(spacing: 0) {
            VStack(spacing: size * 0.02) {
                symbol(report?.code, isDay: report?.isDay ?? true, 0.3)
                value(temperature(report?.temperature), 0.32)
            }
            .frame(maxWidth: .infinity)
            days(1...2)
        }
        .padding(.horizontal, size * 0.08)
    }

    /// Columns for the following days: weekday, condition and high.
    private func days(_ range: ClosedRange<Int>) -> some View {
        let zone = report.flatMap { TimeZone(identifier: $0.timeZone) } ?? .current
        return ForEach(Array(range), id: \.self) { index in
            let day = report.flatMap { $0.days.indices.contains(index) ? $0.days[index] : nil }
            let date = day?.date ?? Date().addingTimeInterval(Double(index) * 86_400)
            column(format(date, Date.FormatStyle(timeZone: zone).weekday(.abbreviated)), day?.code, isDay: true, day?.maximum)
        }
    }

    private var nextHours: some View {
        let zone = report.flatMap { TimeZone(identifier: $0.timeZone) } ?? .current
        return HStack(spacing: 0) {
            ForEach(0..<4, id: \.self) { index in
                let hour = report.flatMap { $0.hours.indices.contains(index) ? $0.hours[index] : nil }
                let time = hour?.time ?? Date().addingTimeInterval(Double(index) * 3600)
                column(index == 0 ? (FaceText.isCompact(size) ? String(localized: "Now (short)", defaultValue: "Now") : String(localized: "Now")) : time.formatted(Date.FormatStyle(timeZone: zone).hour(.twoDigits(amPM: .omitted))),
                       hour?.code, isDay: hour?.isDay ?? true, hour?.temperature)
            }
        }
        .padding(.horizontal, size * 0.08)
    }

    private func column(_ title: String, _ code: Int?, isDay: Bool, _ degrees: Double?) -> some View {
        VStack(spacing: size * 0.04) {
            caption(title)
            symbol(code, isDay: isDay, 0.22).frame(height: size * 0.24)
            value(temperature(degrees), 0.19)
        }
        .frame(maxWidth: .infinity)
    }

    private func temperature(_ degrees: Double?) -> String { degrees.map(temperatureText) ?? "--°" }

    private func format(_ date: Date, _ style: Date.FormatStyle) -> String {
        date.formatted(style.locale(L10n.locale)).replacingOccurrences(of: ".", with: "")
    }

    private func symbol(_ code: Int?, isDay: Bool, _ factor: CGFloat) -> some View {
        Image(systemName: code.map { WeatherCondition.symbol($0, isDay: isDay) } ?? "cloud")
            .symbolRenderingMode(.multicolor)
            .font(.system(size: size * factor))
    }

    private func value(_ text: String, _ factor: CGFloat) -> some View {
        Text(text).faceFont(size * factor, weight: .semibold, design: .rounded).monospacedDigit()
    }

    private func caption(_ text: String) -> some View {
        Text(text).faceFont(size * 0.15, weight: .medium).foregroundStyle(.secondary)
    }
}

/// The day's arc: the sun travels from sunrise to sunset; at night, the moon sits in the middle.
struct SunArcFace: View {
    let report: WeatherReport?
    let size: CGFloat

    var body: some View {
        TimelineView(.everyMinute) { context in
            let day = report?.sunDay(at: context.date)
            let rise = day?.sunrise, set = day?.sunset
            let progress: Double? = if let rise, let set, set > rise { context.date.timeIntervalSince(rise) / set.timeIntervalSince(rise) } else { nil }
            GeometryReader { geo in
                let width = geo.size.width, height = geo.size.height
                let start = CGPoint(x: width * 0.09, y: height * 0.68)
                let end = CGPoint(x: width * 0.91, y: height * 0.68)
                // Control point in the middle: x moves linearly with time and the top of the arc is at 14% of the height.
                let control = CGPoint(x: width * 0.5, y: height * -0.40)
                let arc = Path { path in
                    path.move(to: start)
                    path.addQuadCurve(to: end, control: control)
                }
                ZStack {
                    arc.stroke(Color.primary.opacity(0.22), style: StrokeStyle(lineWidth: max(1, size * 0.025), lineCap: .round))
                    if let progress, (0...1).contains(progress) {
                        arc.trimmedPath(from: 0, to: progress)
                            .stroke(Color.yellow.opacity(0.8), style: StrokeStyle(lineWidth: max(1, size * 0.025), lineCap: .round))
                        let t = CGFloat(progress)
                        Image(systemName: "sun.max.fill")
                            .font(.system(size: size * 0.2))
                            .foregroundStyle(.yellow)
                            .position(x: start.x + (end.x - start.x) * t,
                                      y: (1 - t) * (1 - t) * start.y + 2 * (1 - t) * t * control.y + t * t * end.y)
                    } else if progress != nil {
                        Image(systemName: "moon.stars.fill")
                            .font(.system(size: size * 0.2))
                            .foregroundStyle(.secondary)
                            .position(x: width * 0.5, y: height * 0.46)
                    }
                    HStack {
                        Text(rise.flatMap { report?.clock($0) } ?? "--:--")
                        Spacer()
                        Text(set.flatMap { report?.clock($0) } ?? "--:--")
                    }
                    .faceFont(size * 0.16, weight: .semibold)
                    .monospacedDigit()
                    .padding(.horizontal, size * 0.14)
                    .position(x: width * 0.5, y: height * 0.84)
                }
            }
        }
    }
}
