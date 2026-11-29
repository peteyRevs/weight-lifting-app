import Foundation
import LedgerDomain
import LedgerTestSupport
import Testing
import WatchFeatureWorkout

/// F19 S7a, criterion 3: for the same program, moment and calendar, the day the phone's context names as today
/// (`CompanionContextBuilder`) is the day the watch starts (`WatchTodayStart.todaysSource`, its weeks starting on the
/// week start the context's settings bring), in the same program week: across week boundaries, both week starts,
/// the 23- and 25-hour days of New York and London, and the block's end.
@Suite("WeekCalendar parity: phone context and watch start", .tags(.watch))
struct WeekCalendarParityTests {
    /// One moment to compare at.
    struct Fixture {
        let zone: String
        /// The block's first day: year, month, day.
        let start: [Int]
        /// The moment, in `zone`: year, month, day, hour, minute.
        let now: [Int]
        var weekStart: Weekday = .monday
    }

    static let fixtures: [Fixture] = [
        Fixture(zone: "UTC", start: [2026, 8, 17], now: [2026, 9, 16, 5, 20]),
        Fixture(zone: "UTC", start: [2026, 8, 17], now: [2026, 9, 15, 23, 59]),
        Fixture(zone: "UTC", start: [2026, 8, 17], now: [2026, 9, 20, 23, 59]),
        Fixture(zone: "UTC", start: [2026, 8, 17], now: [2026, 9, 21, 0, 0]),
        Fixture(zone: "UTC", start: [2026, 8, 17], now: [2026, 9, 21, 0, 0], weekStart: .sunday),
        Fixture(zone: "UTC", start: [2026, 8, 17], now: [2026, 9, 20, 12, 0], weekStart: .sunday),
        Fixture(zone: "UTC", start: [2026, 8, 17], now: [2026, 10, 9, 18, 0]),
        Fixture(zone: "UTC", start: [2026, 8, 17], now: [2026, 10, 12, 6, 0]),
        Fixture(zone: "America/New_York", start: [2026, 10, 12], now: [2026, 11, 1, 23, 30]),
        Fixture(zone: "America/New_York", start: [2026, 10, 12], now: [2026, 11, 2, 0, 30]),
        Fixture(zone: "America/New_York", start: [2026, 3, 2], now: [2026, 3, 8, 23, 30]),
        Fixture(zone: "America/New_York", start: [2026, 3, 2], now: [2026, 3, 9, 0, 30]),
        Fixture(zone: "America/New_York", start: [2026, 3, 2], now: [2026, 3, 11, 23, 59]),
        Fixture(zone: "Europe/London", start: [2026, 3, 16], now: [2026, 3, 29, 0, 30]),
        Fixture(zone: "Europe/London", start: [2026, 3, 16], now: [2026, 3, 30, 0, 30]),
        Fixture(zone: "Europe/London", start: [2026, 10, 12], now: [2026, 10, 26, 0, 30]),
        Fixture(zone: "Pacific/Auckland", start: [2026, 9, 14], now: [2026, 9, 28, 1, 0])
    ]

    @Test("The day the phone names as today is the day the watch starts, in the same week, at every fixture")
    func phoneTodayIsTheWatchsStart() throws {
        var todays = 0
        for fixture in Self.fixtures {
            let zone = try #require(TimeZone(identifier: fixture.zone))
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            var program = try Fixtures.seedProgram()
            program.startDate = try #require(CivilDate(
                year: fixture.start[0],
                month: fixture.start[1],
                day: fixture.start[2]
            ))
            var settings = Fixtures.settingsLb
            settings.weekStart = fixture.weekStart
            let moment = fixture.now
            let now = Fixtures.date(moment[0], moment[1], moment[2], hour: moment[3], minute: moment[4], in: zone)
            let inputs = try CompanionContextBuilder.Inputs(
                program: program,
                exercises: Dictionary(ExerciseCatalog.seed().map { ($0.id, $0) }) { first, _ in first },
                settings: settings, todaysWorkouts: [], storedLogs: [], device: EventBuilders.phone, now: now,
                calendar: calendar
            )
            let context = CompanionContextBuilder.context(inputs, revision: 1)
            let watch = WatchTodayStart.todaysSource(
                of: program, weekStart: context.settings.weekStart, calendar: calendar, now: now
            )
            let phone = context.nextDay?.isToday == true ? context.nextDay?.dayTemplateID : nil
            let label = "\(fixture.zone) \(fixture.now)"
            #expect(watch?.dayTemplateID == phone, "\(label): the watch starts another day")
            #expect(watch == nil || watch?.weekIndex == context.weekIndex, "\(label): the watch is in another week")
            todays += phone == nil ? 0 : 1
        }
        #expect(todays >= 5 && todays <= Self.fixtures.count - 5, "the fixtures no longer cover both answers")
    }
}
