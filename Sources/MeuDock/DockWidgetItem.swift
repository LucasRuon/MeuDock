import Foundation

// A widget placed in the dock: what it is, with which face and which copy. The name stored in the settings
// is "kind[.face][#copy]"; each kind's first face stores only the kind, as before copies existed.

/// Faces beyond each widget's first.
enum WidgetStyle: String, CaseIterable {
    case dayRing, stacked, dial, dayNumber, timeOnly, otherCity, timeAndDay, timeLarge, flip, longDate, timeSeconds, monthDots, yearDots
    case focus, countdown, stopwatch
    case date, week, upNext, nextTwo
    case contact
    case weatherMini, weatherCity, wind, dateWeather, forecast, todayAhead, nextHours, sunTimes
    case cover, lyricsOnly, player, miniPlayer, soundOutput, micMute, waterGlass, waterTimer, waterMini
    case clipHistory, quickCopies
    case screenshotHistory
    case agentSessions, agentLimit, agentLimits, agentToday

    var kind: DockWidgetKind {
        switch self {
        case .focus, .countdown, .stopwatch: return .timers
        case .date, .week, .upNext, .nextTwo: return .calendar
        case .contact: return .contacts
        case .weatherMini, .weatherCity, .wind, .dateWeather, .forecast, .todayAhead, .nextHours, .sunTimes: return .weather
        case .cover, .lyricsOnly, .player, .miniPlayer: return .music
        case .soundOutput, .micMute: return .sound
        case .waterGlass, .waterTimer, .waterMini: return .water
        case .clipHistory, .quickCopies: return .clipboard
        case .screenshotHistory: return .screenshot
        case .agentSessions: return .agents
        case .agentLimit, .agentLimits, .agentToday: return .aiUsage
        default: return .clock
        }
    }

    var title: String {
        switch self {
        case .dayRing: return String(localized: "Day ring")
        case .stacked: return String(localized: "Stacked time")
        case .dial: return String(localized: "Dark dial")
        case .dayNumber: return String(localized: "Day number")
        case .timeOnly: return String(localized: "Time only")
        case .otherCity: return String(localized: "Another city")
        case .timeAndDay: return String(localized: "Time and day")
        case .timeLarge: return String(localized: "Large time")
        case .flip: return String(localized: "Flip clock")
        case .longDate: return String(localized: "Long date")
        case .timeSeconds: return String(localized: "Time with seconds")
        case .monthDots: return String(localized: "Month dots")
        case .yearDots: return String(localized: "Year dots")
        case .focus: return String(localized: "Focus blocks")
        case .countdown: return String(localized: "Countdown")
        case .stopwatch: return String(localized: "Stopwatch")
        case .date: return String(localized: "Date")
        case .week: return String(localized: "Week")
        case .upNext: return String(localized: "Up next")
        case .nextTwo: return String(localized: "Next two")
        case .contact: return String(localized: "Contact")
        case .weatherMini: return String(localized: "Mini weather")
        case .weatherCity: return String(localized: "City weather")
        case .wind: return String(localized: "Wind")
        case .dateWeather: return String(localized: "Date and weather")
        case .forecast: return String(localized: "Forecast")
        case .todayAhead: return String(localized: "Today and next days")
        case .nextHours: return String(localized: "Next hours")
        case .sunTimes: return String(localized: "Sunrise and sunset")
        case .cover: return String(localized: "Cover")
        case .lyricsOnly: return String(localized: "Lyrics only")
        case .player: return "Player"
        case .miniPlayer: return "Mini player"
        case .soundOutput: return String(localized: "Sound output")
        case .micMute: return String(localized: "Mute microphone")
        case .waterGlass: return String(localized: "Full glass")
        case .waterTimer: return String(localized: "Water timer")
        case .waterMini: return String(localized: "Mini water")
        case .clipHistory: return String(localized: "Clipboard")
        case .quickCopies: return String(localized: "Quick copies")
        case .screenshotHistory: return String(localized: "Screenshot history")
        case .agentSessions: return String(localized: "Agent sessions")
        case .agentLimit: return String(localized: "Agent limit")
        case .agentLimits: return String(localized: "Agent limits")
        case .agentToday: return String(localized: "Agent usage today")
        }
    }

    var summary: String {
        switch self {
        case .dayRing: return String(localized: "A ring showing how much of the day has passed.")
        case .stacked: return String(localized: "Hours on top, minutes below.")
        case .dial: return String(localized: "Light hands on a dark dial.")
        case .dayNumber: return String(localized: "The day of the month, up front.")
        case .timeOnly: return String(localized: "The time in digits and nothing else.")
        case .otherCity: return String(localized: "The time in a city; each copy can have its own.")
        case .timeAndDay: return String(localized: "The time with the weekday and date below.")
        case .timeLarge: return String(localized: "The time in large digits, with the date.")
        case .flip: return String(localized: "Hours and minutes on flaps, like an airport clock.")
        case .longDate: return String(localized: "The weekday and the date in words.")
        case .timeSeconds: return String(localized: "The time with seconds.")
        case .monthDots: return String(localized: "One dot per day of the month, lit for days gone by.")
        case .yearDots: return String(localized: "One dot per week of the year and how much of it has passed.")
        case .focus: return String(localized: "The current focus or break block, with the time left.")
        case .countdown: return String(localized: "The timer with the time left in a ring.")
        case .stopwatch: return String(localized: "The stopwatch running in the Dock.")
        case .date: return String(localized: "The weekday and the day of the month.")
        case .week: return String(localized: "The seven days of the week, with today highlighted.")
        case .upNext: return String(localized: "The next event in Calendar.")
        case .nextTwo: return String(localized: "The next two events in Calendar.")
        case .contact: return String(localized: "One person from Contacts; each copy can have its own.")
        case .weatherMini: return String(localized: "Condition and temperature in a single icon.")
        case .weatherCity: return String(localized: "The weather in one city; each copy can have its own.")
        case .wind: return String(localized: "Wind direction, speed and gusts.")
        case .dateWeather: return String(localized: "Date, time and weather together.")
        case .forecast: return String(localized: "Current weather and the next three days.")
        case .todayAhead: return String(localized: "Today and the two days after.")
        case .nextHours: return String(localized: "Weather now and over the next three hours.")
        case .sunTimes: return String(localized: "The sun’s path through the day, with the time it rises and sets.")
        case .cover: return String(localized: "The artwork of what’s playing, in a single icon.")
        case .lyricsOnly: return String(localized: "The lyric line being sung and the one after it.")
        case .player: return String(localized: "Cover, track and previous, play and next buttons on the widget itself.")
        case .miniPlayer: return String(localized: "The track and a play button.")
        case .soundOutput: return String(localized: "Where the sound comes out and how loud.")
        case .micMute: return String(localized: "One click mutes or unmutes the microphone.")
        case .waterGlass: return String(localized: "The card fills with water toward your goal, with a button to add a glass.")
        case .waterTimer: return String(localized: "Time left until the next reminder, with a button to add a glass.")
        case .waterMini: return String(localized: "The vessel and the count in a single icon.")
        case .clipHistory: return String(localized: "One icon that opens the whole history, with search, filters and categories.")
        case .quickCopies: return String(localized: "One icon that opens a short list of your latest copies.")
        case .screenshotHistory: return String(localized: "One icon that opens the screenshots in your folder, to copy or drag.")
        case .agentSessions: return String(localized: "One icon with how many sessions are working; opens the list.")
        case .agentLimit: return String(localized: "A ring with what’s left of the limit chosen in Settings.")
        case .agentLimits: return String(localized: "A provider’s limit windows as bars, with what’s left.")
        case .agentToday: return String(localized: "Today’s estimated cost and tokens in Claude Code and Codex.")
        }
    }

    /// Width in multiples of the icon.
    var span: CGFloat {
        switch self {
        case .dayRing, .stacked, .dial, .dayNumber, .countdown, .stopwatch, .date, .weatherMini, .cover, .micMute, .waterMini,
             .clipHistory, .quickCopies, .screenshotHistory, .agentSessions, .agentLimit: return 1
        case .timeOnly, .otherCity: return 1.7
        case .timeAndDay: return 2
        case .timeLarge, .flip, .longDate: return 2.2
        case .timeSeconds: return 2.4
        case .monthDots, .focus, .upNext, .waterGlass, .waterTimer, .agentToday: return 2.6
        case .yearDots, .weatherCity, .wind, .soundOutput, .miniPlayer: return 3
        case .contact, .dateWeather, .todayAhead, .sunTimes: return 3.2
        case .forecast: return 3.4
        case .nextTwo: return 3.5
        case .week, .agentLimits: return 3.6
        case .lyricsOnly: return 4
        case .nextHours: return 4.2
        case .player: return 4.4
        }
    }

    /// Identical copies only make sense when each keeps a choice of its own.
    var allowsCopies: Bool { self == .otherCity || self == .contact || self == .weatherCity }
}

struct DockWidget: Hashable, Identifiable {
    let kind: DockWidgetKind
    var style: WidgetStyle?
    var copy = 1

    init(_ kind: DockWidgetKind, copy: Int = 1) {
        self.kind = kind
        self.copy = copy
    }

    init(_ style: WidgetStyle, copy: Int = 1) {
        kind = style.kind
        self.style = style
        self.copy = copy
    }

    init?(rawValue: String) {
        var name = Substring(rawValue)
        if let mark = name.lastIndex(of: "#") {
            guard let number = Int(name[name.index(after: mark)...]), number > 1 else { return nil }
            copy = number
            name = name[..<mark]
        }
        if let dot = name.firstIndex(of: ".") {
            guard let style = WidgetStyle(rawValue: String(name[name.index(after: dot)...])),
                  style.kind.rawValue == name[..<dot] else { return nil }
            self.style = style
            kind = style.kind
        } else {
            guard let kind = DockWidgetKind(rawValue: String(name)) else { return nil }
            self.kind = kind
        }
    }

    var rawValue: String {
        kind.rawValue + (style.map { "." + $0.rawValue } ?? "") + (copy > 1 ? "#\(copy)" : "")
    }

    /// Reads a stored list, without duplicates (each dock item's id has to be unique).
    static func list(_ names: [String]) -> [DockWidget] {
        var seen = Set<DockWidget>()
        return names.compactMap(DockWidget.init(rawValue:)).filter { seen.insert($0).inserted }
    }

    var id: String { rawValue }
    var entryID: String { "widget:" + rawValue }
    /// The clipboard's first face has its own name: the widget's name is that of the history icon.
    var title: String { style?.title ?? (kind == .clipboard ? String(localized: "Last copy") : kind.title) }
    var summary: String { style?.summary ?? kind.summary }
    var span: CGFloat { style?.span ?? kind.span }
    /// Identical copies only make sense when each keeps a choice of its own.
    var allowsCopies: Bool { style?.allowsCopies ?? (kind == .shortcutRunner) }

    /// On a side dock the new faces fit in a single square, with the essentials; the first ones have their own
    /// height.
    func span(vertical: Bool) -> CGFloat {
        guard vertical else { return span }
        return style == nil ? kind.verticalSpan : 1
    }

    /// Whether the two are the same widget with the same face, in any copies.
    func sameFace(as other: DockWidget) -> Bool { kind == other.kind && style == other.style }
}
