import Foundation
import LedgerDomain
import LedgerTestSupport
import Testing
@testable import WatchFeatureWorkout

/// F19 S8: the screen before a workout reads the phone's context as the watch stores it, so a day the phone logged
/// today shows "Logged earlier today" and offers no Start; a context from another day, or of another program, says
/// nothing. The contexts are the phone's own (`CompanionContextBuilder`), at `Fixtures.now`: Lower A's Wednesday.
@MainActor
@Suite("Watch idle: the phone's context", .tags(.watch), .timeLimit(.minutes(1)))
struct WatchIdleContextTests {
    /// The context the phone sends at `Fixtures.now`, after logging Lower A then when `logged`.
    static func context(logged: Bool = true, revision: UInt64 = 1) throws -> CompanionContext {
        let inputs = try CompanionContextBuilder.Inputs(
            program: Fixtures.seedProgram(), exercises: WatchSample.catalog(), settings: Fixtures.settingsLb,
            todaysWorkouts: logged ? [WatchSample.loggedLowerA(.pounds(100), reps: 5)] : [], storedLogs: [],
            device: Fixtures.deviceID, now: Fixtures.now, calendar: Fixtures.calendar
        )
        return CompanionContextBuilder.context(inputs, revision: revision)
    }

    static func isLogged(_ context: CompanionContext?, at now: Date = Fixtures.now) throws -> Bool {
        try WatchPresentation.isLogged(
            today: Fixtures.seedProgram(), context: context, settings: Fixtures.settingsLb, now: now,
            calendar: Fixtures.calendar
        )
    }

    @Test("The phone's context says today's day is logged only for today's day, of the watch's program")
    func isLogged_onlyForToday() throws {
        let logged = try Self.context()
        #expect(logged.nextDay?.isLoggedToday == true, "the fixture logs today's day")
        #expect(try Self.isLogged(logged))
        #expect(try !Self.isLogged(nil))
        #expect(try !Self.isLogged(Self.context(logged: false)))
        var other = logged
        other.programID = ProgramID(Fixtures.uuid(4701))
        #expect(try !Self.isLogged(other), "another program's day")
        let week = 7 * 86400.0
        #expect(try !Self.isLogged(logged, at: Fixtures.now.addingTimeInterval(week)), "a week later, the same weekday")
        #expect(try !Self.isLogged(logged, at: Fixtures.now.addingTimeInterval(86400)), "the next day, a rest day")
        var otherWeekday = logged
        otherWeekday.nextDay?.weekday = .tuesday
        #expect(try !Self.isLogged(otherWeekday), "a context of another weekday")
    }

    @Test("Idle follows the stored context: Start until the phone logs today's day, then Logged earlier today")
    func idle_followsTheStoredContext() async throws {
        let scene = try WatchStoreScene()
        try await scene.stores.companion.saveState(CompanionState(
            context: Self.context(logged: false), programFileSHA256: nil
        ))
        let (store, task) = await scene.running()
        await observed("the context") { store.context != nil }
        #expect(store.idle.flatMap(Self.plan)?.start == WatchWorkoutCopy.start)
        try await scene.stores.companion.saveState(CompanionState(
            context: Self.context(revision: 2), programFileSHA256: nil
        ))
        await observed("logged on the phone") { store.idle.flatMap(Self.plan)?.start == nil }
        #expect(store.idle.flatMap(Self.plan)?.planLine == WatchWorkoutCopy.loggedEarlierToday)
        task.cancel()
    }

    static func plan(_ model: WatchIdleModel) -> WatchIdleModel.Plan? {
        guard case let .plan(plan) = model else {
            return nil
        }
        return plan
    }
}
