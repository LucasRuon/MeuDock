import Foundation
import Testing
@testable import MeuDock

@Suite struct ClockTests {
    private let saoPaulo = TimeZone(identifier: "America/Sao_Paulo")!
    private let newYork = TimeZone(identifier: "America/New_York")!
    private let london = TimeZone(identifier: "Europe/London")!
    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = saoPaulo
        return calendar
    }

    private var midnight: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 23))! }

    @Test func percentOfDay() {
        #expect(ClockMath.dayProgress(midnight, calendar: calendar) == 0)
        #expect(ClockMath.dayProgress(midnight.addingTimeInterval(16 * 3600 + 4 * 60), calendar: calendar) * 100 > 66)
        #expect(ClockMath.dayProgress(midnight.addingTimeInterval(16 * 3600 + 4 * 60), calendar: calendar) * 100 < 67)
    }

    @Test func bestTimeBetweenTwoCities() {
        // In December New York is 2 h behind São Paulo: 9–18 in both is 11–18 here.
        let flags = ClockMath.working(from: midnight, zones: [saoPaulo, newYork], hours: 9..<18)
        let run = ClockMath.longestRun(flags)
        #expect(run?.start == 11)
        #expect(run?.length == 7)
    }

    @Test func noCommonTime() {
        let flags = ClockMath.working(from: midnight, zones: [saoPaulo, newYork, london, tokyo], hours: 9..<18)
        #expect(ClockMath.longestRun(flags) == nil)
    }

    @Test func halfHourZoneCountsTheWholeHour() {
        // Kolkata is 8 h 30 ahead: 00:00 here is 08:30 there, an hour that starts outside working hours.
        let india = TimeZone(identifier: "Asia/Kolkata")!
        #expect(!ClockMath.isWorking(midnight, zone: india, hours: 9..<18))
        #expect(ClockMath.isWorking(midnight.addingTimeInterval(3600), zone: india, hours: 9..<18))
    }

    @Test func spanThatWrapsAround() {
        var flags = Array(repeating: false, count: 24)
        for hour in [22, 23, 0, 1, 2, 10, 11] { flags[hour] = true }
        let run = ClockMath.longestRun(flags)
        #expect(run?.start == 22)
        #expect(run?.length == 5)
        #expect(ClockMath.longestRun(Array(repeating: true, count: 24))?.length == 24)
    }
}
