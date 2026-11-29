@testable import FeatureToday
import Foundation
import LedgerDomain
import LedgerTestSupport
import Testing

/// F19 criteria 7 and 12: the Logged card of a workout started on Apple Watch says so, and no other says anything of
/// a watch. A workout's origin is a watch when its device is one `TodayInput.watches` names.
nonisolated extension TodayPresentationTests {
    static let watch = DeviceID(Fixtures.uuid(9100))

    /// The Logged card of today's Lower A started on `origin`, with `watches` as the watches the database knows.
    static func loggedCard(origin: DeviceID, watches: Set<DeviceID>) throws -> TodayModel.Logged {
        let program = try TodayFixtures.program()
        var workout = try finishedSession(
            of: program,
            weekIndex: 0,
            dayIndex: TodayFixtures.DayIndex.lowerA,
            startedAt: Fixtures.date(2026, 9, 16, hour: 4)
        )
        workout.originDevice = origin
        var input = try TodayFixtures.input(program: program, now: Fixtures.now)
        input.weekWorkouts = [workout]
        input.watches = watches
        return try #require(TodayPresentation.make(input).card.logged)
    }

    @Test("A workout started on Apple Watch says so under its numbers, and the rest of its card is unchanged")
    func logged_startedOnTheWatch_saysSo() throws {
        let card = try Self.loggedCard(origin: Self.watch, watches: [Self.watch])
        #expect(card.source == "Logged on Apple Watch")
        let phone = try Self.loggedCard(origin: Fixtures.deviceID, watches: [Self.watch])
        #expect(card.eyebrow == phone.eyebrow)
        #expect(card.title == phone.title)
        #expect(card.stats == phone.stats)
        #expect(card.action == phone.action)
        #expect(card.next == phone.next)
    }

    @Test("A workout started on the phone says nothing of a watch, whether or not the phone knows one")
    func logged_startedOnThePhone_hasNoSource() throws {
        #expect(try Self.loggedCard(origin: Fixtures.deviceID, watches: [Self.watch]).source == nil)
        #expect(try Self.loggedCard(origin: Fixtures.deviceID, watches: []).source == nil)
    }

    @Test("An origin that is no watch the phone knows says nothing (criterion 12: no watch, no line)")
    func logged_unknownOrigin_hasNoSource() throws {
        #expect(try Self.loggedCard(origin: Self.watch, watches: []).source == nil)
        #expect(try Self.loggedCard(origin: Self.watch, watches: [Fixtures.deviceID]).source == nil)
    }
}
