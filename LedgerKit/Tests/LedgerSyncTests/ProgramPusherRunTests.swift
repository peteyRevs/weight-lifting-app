import Foundation
import LedgerDomain
@testable import LedgerSync
import LedgerTestSupport
import Testing

/// F19 S5: `ProgramPusher.run(triggers:)`, the triggers: the stores' observations (program, settings, history), the
/// day's change and the session's (the watch app installed). Each test waits for what the watch receives.
@Suite("ProgramPusher triggers", .tags(.sync), .timeLimit(.minutes(1)))
struct ProgramPusherRunTests {
    @Test("A program edit and a settings change each push as they happen: the file once, the context each time")
    func observers_pushEachChange() async throws {
        let rig = try PusherRig()
        var contexts = rig.network.watch.receivedContext.makeAsyncIterator()
        var files = rig.network.watch.receivedFiles.makeAsyncIterator()
        try await Self.running(rig) {
            #expect(await contexts.next()?.programName == "Upper / Lower")
            #expect(await Self.programName(files.next()) == "Upper / Lower")
            try await rig.rename("Edited")
            #expect(await Self.programName(files.next()) == "Edited")
            #expect(await Self.next(&contexts) { $0.programName == "Edited" } != nil)
            try await rig.stores.settings.save(Fixtures.settingsKg)
            #expect(await Self.next(&contexts) { $0.settings.units == .kg } != nil)
        }
        #expect(rig.sent == (3, 2))
    }

    @Test("A finished workout pushes a new file: the last performance of its exercises moved")
    func history_finishedWorkoutPushesTheFile() async throws {
        let rig = try PusherRig()
        var files = rig.network.watch.receivedFiles.makeAsyncIterator()
        let workout = try #require(try Fixtures.history(weeks: 1).last)
        let squat = Fixtures.CatalogID.backSquat
        try await Self.running(rig) {
            #expect(await Self.lastPerformance(files.next()).isEmpty)
            try await rig.stores.workouts.materialize(workout, slotUpdates: [])
            let moved = await Self.lastPerformance(files.next())
            #expect(!moved.isEmpty && moved[squat] == nil, "Upper A's exercises have a last line, Lower A's none")
        }
    }

    @Test("The day trigger moves the next day: past midnight Tuesday's next session is today's")
    func dayChange_movesTheNextDay() async throws {
        let rig = try PusherRig(now: Fixtures.date(2026, 9, 15, hour: 22))
        let (days, day) = AsyncStream<Void>.makeStream()
        var contexts = rig.network.watch.receivedContext.makeAsyncIterator()
        try await Self.running(rig, triggers: [days]) {
            let tuesday = await contexts.next()?.nextDay
            #expect(tuesday?.weekday == .wednesday && tuesday?.isToday == false)
            rig.clock.set(Fixtures.date(2026, 9, 16, minute: 5))
            day.yield()
            #expect(await Self.next(&contexts) { $0.nextDay?.isToday == true }?.nextDay?.weekday == .wednesday)
        }
        #expect(rig.sent == (2, 1))
    }

    @Test("The session's trigger after the watch app is installed sends what nothing before could")
    func installTrigger_sendsOnceInstalled() async throws {
        let rig = try PusherRig(isWatchAppInstalled: false)
        let (changes, change) = AsyncStream<Void>.makeStream()
        var contexts = rig.network.watch.receivedContext.makeAsyncIterator()
        try await Self.running(rig, triggers: [changes]) {
            rig.network.setWatchAppInstalled(true)
            change.yield()
            #expect(await contexts.next()?.programID == Fixtures.programID)
        }
        #expect(rig.sent == (1, 1))
    }

    @Test("dayChanges yields at a change of day and of time zone, posted on its centre")
    func dayChanges_followTheCentre() async {
        let center = NotificationCenter()
        var changes = ProgramPusher.dayChanges(in: center).makeAsyncIterator()
        center.post(name: .NSCalendarDayChanged, object: nil)
        #expect(await changes.next() != nil)
        center.post(name: .NSSystemTimeZoneDidChange, object: nil)
        #expect(await changes.next() != nil)
    }
}

extension ProgramPusherRunTests {
    /// Runs `rig`'s pusher with `triggers` while `body` runs, then cancels it and waits for it to end.
    static func running(
        _ rig: PusherRig,
        triggers: [AsyncStream<Void>] = [],
        _ body: () async throws -> Void
    ) async throws {
        let run = Task { await rig.pusher.run(triggers: triggers) }
        do {
            try await body()
        } catch {
            run.cancel()
            throw error
        }
        run.cancel()
        await run.value
    }

    /// The next of `contexts` that `matches`, past those that do not; nil when the stream ends first.
    static func next(
        _ contexts: inout AsyncStream<CompanionContext>.Iterator,
        where matches: (CompanionContext) -> Bool
    ) async -> CompanionContext? {
        while let context = await contexts.next() {
            if matches(context) {
                return context
            }
        }
        return nil
    }

    static func programName(_ file: CompanionFile?) -> String? {
        guard case let .program(program, _, _) = file else {
            return nil
        }
        return program.name
    }

    static func lastPerformance(_ file: CompanionFile?) -> [ExerciseID: LastPerformance] {
        guard case let .program(_, _, lines) = file else {
            return [:]
        }
        return lines
    }
}
