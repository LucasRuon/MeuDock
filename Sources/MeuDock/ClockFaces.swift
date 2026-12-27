import SwiftUI

// The faces beyond each widget's first (the clock and timer ones live here). On a side dock, the wide ones
// become a square with the essentials.

struct StyledWidgetFace: View {
    let widget: DockWidget
    let style: WidgetStyle
    let size: CGFloat
    let vertical: Bool

    var body: some View {
        WidgetCard(size: size) {
            Group {
                switch style {
                case .focus, .countdown, .stopwatch: TimerStyleFace(style: style, size: size, vertical: vertical)
                case .date, .week, .upNext, .nextTwo: CalendarStyleFace(style: style, size: size, vertical: vertical)
                case .contact: SingleContactFace(widget: widget, size: size, vertical: vertical)
                case .weatherMini, .weatherCity, .wind, .dateWeather, .forecast, .todayAhead, .nextHours, .sunTimes:
                    WeatherStyleFace(widget: widget, style: style, size: size, vertical: vertical)
                case .cover, .lyricsOnly, .player, .miniPlayer: MusicStyleFace(style: style, size: size, vertical: vertical)
                case .soundOutput, .micMute: SoundStyleFace(style: style, size: size, vertical: vertical)
                case .waterGlass, .waterTimer, .waterMini: WaterStyleFace(style: style, size: size, vertical: vertical)
                case .clipHistory, .quickCopies: ClipboardIconFace(style: style, size: size)
                case .screenshotHistory: ScreenshotHistoryFace(size: size)
                case .agentSessions: AgentSessionsFace(size: size)
                case .agentLimit: AgentLimitFace(size: size)
                case .agentLimits: AgentLimitsFace(size: size, vertical: vertical)
                case .agentToday: AgentTodayFace(size: size, vertical: vertical)
                case .timeSeconds: TimelineView(.periodic(from: .now, by: 1)) { clock($0.date) }
                default: TimelineView(.everyMinute) { clock($0.date) }
                }
            }
            .lineLimit(1)
            // At 9 pt, "18:53" is 28 pt wide: on a 32 icon the normal margin doesn't let the time fit.
            .padding(.horizontal, size * (FaceText.isCompact(size) ? 0.02 : 0.06))
            .frame(width: vertical ? size : size * style.span, height: size)
        }
    }

    @ViewBuilder private func clock(_ date: Date) -> some View {
        switch style {
        case .dayRing: dayRing(date)
        case .stacked:
            VStack(spacing: -size * 0.04) {
                digits(String(time(date).prefix(2)), 0.34)
                digits(String(time(date).suffix(2)), 0.34).foregroundStyle(.secondary)
            }
        case .dial: DarkDial(date: date).padding(size * 0.08)
        case .dayNumber:
            VStack(spacing: 0) {
                digits(format(date, .dateTime.day()), 0.44)
                small(format(date, .dateTime.month(.abbreviated)))
            }
        case .timeOnly: digits(time(date), 0.34)
        case .otherCity: OtherCityFace(widget: widget, date: date, size: size)
        case .timeAndDay: timeAndDate(date, time: 0.32)
        case .timeLarge: timeAndDate(date, time: 0.44)
        case .flip: flip(date)
        case .longDate:
            VStack(alignment: vertical ? .center : .leading, spacing: 0) {
                FaceFit(format(date, .dateTime.weekday(vertical ? .abbreviated : .wide)), format(date, .dateTime.weekday(.abbreviated)))
                    .faceFont(size * 0.19, weight: .medium)
                FaceFit(format(date, vertical ? .dateTime.day() : .dateTime.day().month(.wide)),
                        format(date, .dateTime.day().month(.abbreviated)), format(date, .dateTime.day()))
                    .faceFont(size * 0.25, weight: .semibold)
            }
        case .timeSeconds:
            if vertical {
                VStack(spacing: 0) {
                    digits(time(date), 0.28)
                    digits(String(format: "%02d", Calendar.current.component(.second, from: date)), 0.22).foregroundStyle(.secondary)
                }
            } else {
                digits(format(date, .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)), 0.34)
            }
        case .monthDots: monthDots(date)
        case .yearDots: yearDots(date)
        default: EmptyView() // timers, calendar, contact and weather have their own view
        }
    }

    private func format(_ date: Date, _ style: Date.FormatStyle) -> String {
        date.formatted(style.locale(L10n.locale)).replacingOccurrences(of: ".", with: "")
    }

    /// In the same 12 or 24 h format as the seconds, the other city and the panel.
    private func time(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: L10n.locale).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    private func digits(_ text: String, _ factor: CGFloat) -> some View {
        Text(text).faceFont(size * factor, weight: .semibold, design: .rounded).monospacedDigit()
    }

    private func small(_ text: String) -> some View {
        Text(text).faceFont(size * 0.16, weight: .medium).foregroundStyle(.secondary)
    }

    private func timeAndDate(_ date: Date, time factor: CGFloat) -> some View {
        VStack(spacing: 0) {
            digits(time(date), vertical ? 0.3 : factor)
            FaceFit(format(date, vertical ? .dateTime.weekday(.abbreviated).day() : .dateTime.weekday(.abbreviated).day().month(.abbreviated)),
                    format(date, .dateTime.weekday(.abbreviated).day()), format(date, .dateTime.day()))
                .faceFont(size * 0.16, weight: .medium)
                .foregroundStyle(.secondary)
        }
    }

    private func dayRing(_ date: Date) -> some View {
        let passed = date.timeIntervalSince(Calendar.current.startOfDay(for: date)) / 86_400
        let fraction = min(max(passed, 0), 1)
        return ZStack {
            Circle().stroke(Color.primary.opacity(0.12), lineWidth: size * 0.08)
            Circle().trim(from: 0, to: fraction)
                .stroke(Color.primary.opacity(0.85), style: StrokeStyle(lineWidth: size * 0.08, lineCap: .round))
                .rotationEffect(.degrees(-90))
            // The ring of a small icon fits the digits, without the "%".
            digits(FaceText.isCompact(size) ? String(Int(fraction * 100))
                   : fraction.formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down).locale(L10n.locale)), 0.19)
        }
        .padding(size * (FaceText.isCompact(size) ? 0.06 : 0.12))
    }

    private func flip(_ date: Date) -> some View {
        let text = time(date)
        let plate = { (value: Substring) in
            Text(value)
                .faceFont(size * (vertical ? 0.3 : 0.4), weight: .bold, design: .rounded)
                .monospacedDigit()
                .foregroundStyle(.white)
                .frame(width: size * (vertical ? 0.72 : 0.82), height: size * (vertical ? 0.36 : 0.66))
                .background(RoundedRectangle(cornerRadius: size * 0.1, style: .continuous).fill(Color.black.opacity(0.72)))
                .overlay(Color.black.opacity(0.45).frame(height: 1))
        }
        let layout = vertical ? AnyLayout(VStackLayout(spacing: size * 0.06)) : AnyLayout(HStackLayout(spacing: size * 0.14))
        return layout {
            plate(text.prefix(2))
            plate(text.suffix(2))
        }
    }

    private func monthDots(_ date: Date) -> some View {
        let calendar = Calendar.current
        let day = calendar.component(.day, from: date)
        let days = calendar.range(of: .day, in: .month, for: date)?.count ?? 30
        return dots(total: days, lit: day, columns: 11, fraction: Double(day) / Double(days),
                    label: format(date, .dateTime.month(vertical ? .abbreviated : .wide)))
    }

    private func yearDots(_ date: Date) -> some View {
        let calendar = Calendar.current
        let day = calendar.ordinality(of: .day, in: .year, for: date) ?? 1
        let days = calendar.range(of: .day, in: .year, for: date)?.count ?? 365
        return dots(total: 52, lit: min((day + 6) / 7, 52), columns: 13, fraction: Double(day) / Double(days),
                    label: String(calendar.component(.year, from: date)))
    }

    @ViewBuilder private func dots(total: Int, lit: Int, columns: Int, fraction: Double, label: String) -> some View {
        let percent = fraction.formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down).locale(L10n.locale))
        if vertical {
            VStack(spacing: 0) {
                digits(percent, 0.28)
                small(label)
            }
        } else {
            let rows = (total + columns - 1) / columns
            let step = min(size * 0.17, size * 0.54 / CGFloat(rows))
            VStack(spacing: size * 0.05) {
                Canvas { context, _ in
                    for index in 0..<total {
                        let rect = CGRect(x: CGFloat(index % columns) * step, y: CGFloat(index / columns) * step,
                                          width: step * 0.72, height: step * 0.72)
                        context.fill(Path(ellipseIn: rect), with: .color(index < lit ? Color.dockAccent : Color.primary.opacity(0.18)))
                    }
                }
                .frame(width: CGFloat(columns) * step, height: CGFloat(rows) * step)
                HStack {
                    FaceFit(label, String(label.prefix(3)))
                        .faceFont(size * 0.16, weight: .medium)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(percent).faceFont(size * 0.16, weight: .semibold)
                }
                .frame(width: max(CGFloat(columns) * step, size * 1.6))
            }
        }
    }
}

/// Light hands on a dark dial, without seconds.
private struct DarkDial: View {
    let date: Date

    var body: some View {
        Canvas { context, canvas in
            let side = min(canvas.width, canvas.height)
            let center = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
            context.fill(Path(ellipseIn: CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)),
                         with: .color(Color(white: 0.1)))
            func point(_ fraction: Double, _ length: CGFloat) -> CGPoint {
                CGPoint(x: center.x + sin(fraction * 2 * .pi) * length, y: center.y - cos(fraction * 2 * .pi) * length)
            }
            func line(_ from: CGPoint, _ to: CGPoint, _ width: CGFloat, _ color: Color) {
                var path = Path()
                path.move(to: from)
                path.addLine(to: to)
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
            for hour in 0..<12 {
                let at = Double(hour) / 12
                line(point(at, side * 0.38), point(at, side * 0.43), max(1, side * 0.025), .white.opacity(0.45))
            }
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            let minutes = Double(parts.minute ?? 0)
            let hours = Double((parts.hour ?? 0) % 12) + minutes / 60
            let gold = Color(red: 0.95, green: 0.76, blue: 0.3)
            line(center, point(hours / 12, side * 0.23), side * 0.07, gold)
            line(center, point(minutes / 60, side * 0.35), side * 0.045, .white)
            context.fill(Path(ellipseIn: CGRect(x: center.x - side * 0.045, y: center.y - side * 0.045,
                                                width: side * 0.09, height: side * 0.09)), with: .color(gold))
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

// MARK: Another city

private struct OtherCityFace: View {
    let widget: DockWidget
    let date: Date
    let size: CGFloat
    @ObservedObject private var store = ClockStore.shared

    var body: some View {
        let city = store.city(for: widget)
        VStack(spacing: 0) {
            Text(date.formatted(Date.FormatStyle(locale: L10n.locale, timeZone: city.zone).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                .faceFont(size * 0.3, weight: .semibold, design: .rounded)
                .monospacedDigit()
            Text(city.name)
                .faceFont(size * 0.16, weight: .medium)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: Timers

private struct TimerStyleFace: View {
    let style: WidgetStyle
    let size: CGFloat
    let vertical: Bool
    @ObservedObject private var store = TimersStore.shared
    /// When stopped, the focus face shows the duration from Settings, and nothing else would redraw it on
    /// change.
    @ObservedObject private var settings = TimerSettings.shared

    var body: some View {
        content.faceService { store.start() }
    }

    @ViewBuilder private var content: some View {
        let now = store.now
        switch style {
        case .countdown:
            let remaining = store.timerRemaining(at: now)
            let total = store.isTimerActive ? store.timerLength : max(remaining, 1)
            ring(remaining / total, .orange, TimersStore.short(remaining), dimmed: !store.isTimerRunning)
        case .stopwatch:
            let elapsed = store.stopwatchElapsed(at: now)
            ring(elapsed.truncatingRemainder(dividingBy: 60) / 60, .blue, TimersStore.short(elapsed), dimmed: !store.isStopwatchRunning)
        default:
            let tint: Color = store.state.focusBreak ? .green : .red
            HStack(spacing: size * 0.18) {
                VStack(spacing: 0) {
                    Text(store.state.focusBreak ? String(localized: "Break") : String(localized: "Focus"))
                        .faceFont(size * 0.17, weight: .semibold)
                        .foregroundStyle(tint)
                    Text(TimersStore.short(store.focusRemaining(at: now)))
                        .faceFont(size * (vertical ? 0.26 : 0.34), weight: .semibold, design: .rounded)
                        .monospacedDigit()
                }
                if !vertical {
                    Image(systemName: store.state.focusPaused != nil ? "pause.fill" : "brain.head.profile")
                        .font(.system(size: size * 0.26, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func ring(_ progress: Double, _ tint: Color, _ text: String, dimmed: Bool) -> some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.12), lineWidth: size * 0.07)
            Circle().trim(from: 0, to: max(0, min(progress, 1)))
                .stroke(tint.opacity(dimmed ? 0.45 : 1), style: StrokeStyle(lineWidth: size * 0.07, lineCap: .round))
                .rotationEffect(.degrees(-90))
            FaceFit(text, String(text.prefix { $0 != ":" }))
                .faceFont(size * (text.count > 4 ? 0.17 : 0.2), weight: .semibold, design: .rounded)
                .monospacedDigit()
                .padding(.horizontal, size * (FaceText.isCompact(size) ? 0.02 : 0.08))
        }
        .padding(size * (FaceText.isCompact(size) ? 0.04 : 0.1))
    }
}
