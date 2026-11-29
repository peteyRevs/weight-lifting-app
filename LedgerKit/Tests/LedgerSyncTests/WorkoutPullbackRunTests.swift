import Foundation
import LedgerDomain
@testable import LedgerSync
import LedgerTestSupport
import Testing

/// F19 S6a: `WorkoutPullback.run()` beside a running `ProgramPusher`, over one phone (`PusherRig`). The watch sends
/// a record as user info and another as a file; each test waits for the context that acknowledges it.
@Suite("WorkoutPullback · run", .tags(.sync), .timeLimit(.minutes(1)))
struct WorkoutPullbackRunTests {
    /// A finished ad-hoc workout `id` as the watch logged it.
    static func record(_ id: WorkoutID) -> FinishedWorkoutRecord {
        let session = EventBuilders.session(EventBuilders.seedExercises, id: id, device: EventBuilders.watch)
        let end = Fixtures.now
        let log = [
            EventBuilders.envelope(
                .started(session),
                device: EventBuilders.watch,
                seq: 1,
                at: session.startedAt,
                workoutID: id
            ),
            EventBuilders.envelope(.finished(endedAt: end), device: EventBuilders.watch, seq: 2, at: end, workoutID: id)
        ]
        return FinishedWorkoutRecord(
            workoutID: id,
            log: log,
            healthKitUUID: nil,
            finishedAt: end,
            device: EventBuilders.watch
        )
    }

    @Test("A record and a workout file from the watch are saved, and the next contexts acknowledge each")
    func recordsAndFiles_areAcknowledged() async throws {
        let rig = try PusherRig()
        let (pullback, taken) = rig.pullback()
        let byInfo = Self.record(WorkoutID(EventBuilders.uuid(0xF1B)))
        let byFile = Self.record(WorkoutID(EventBuilders.uuid(0xF1C)))
        var contexts = rig.network.watch.receivedContext.makeAsyncIterator()
        let pulling = Task { await pullback.run() }
        try await ProgramPusherRunTests.running(rig, triggers: [taken]) {
            #expect(await contexts.next()?.acknowledgedWorkoutIDs == [])
            try await rig.network.watch.enqueue(byInfo)
            let first = await ProgramPusherRunTests.next(&contexts) { !$0.acknowledgedWorkoutIDs.isEmpty }
            #expect(first?.acknowledgedWorkoutIDs == [byInfo.workoutID])
            try await rig.network.watch.transfer(.workoutLog(byFile))
            let second = await ProgramPusherRunTests.next(&contexts) { $0.acknowledgedWorkoutIDs.count == 2 }
            #expect(Set(second?.acknowledgedWorkoutIDs ?? []) == [byInfo.workoutID, byFile.workoutID])
        }
        pulling.cancel()
        await pulling.value
        #expect(try await rig.stores.workouts.workout(id: byFile.workoutID)?.phase == .finished)
    }

    @Test("Records that save nothing, a discard and one History holds, are acknowledged with no other change")
    func unsavedRecords_areAcknowledged() async throws {
        let held = Self.record(WorkoutID(EventBuilders.uuid(0xF1D)))
        let rig = try PusherRig(history: [#require(WorkoutReconciler.resolve(held.log))])
        var discard = Self.record(WorkoutID(EventBuilders.uuid(0xF1E)))
        discard.log[1] = EventBuilders.envelope(
            .discarded(endedAt: Fixtures.now), device: EventBuilders.watch, seq: 2, at: Fixtures.now,
            workoutID: discard.workoutID
        )
        let (pullback, taken) = rig.pullback()
        var contexts = rig.network.watch.receivedContext.makeAsyncIterator()
        let pulling = Task { await pullback.run() }
        try await ProgramPusherRunTests.running(rig, triggers: [taken]) {
            #expect(await contexts.next()?.acknowledgedWorkoutIDs == [])
            try await rig.network.watch.enqueue(discard)
            try await rig.network.watch.enqueue(held)
            let both = await ProgramPusherRunTests.next(&contexts) { $0.acknowledgedWorkoutIDs.count == 2 }
            #expect(Set(both?.acknowledgedWorkoutIDs ?? []) == [discard.workoutID, held.workoutID])
        }
        pulling.cancel()
        await pulling.value
        #expect(try await rig.stores.workouts.workout(id: discard.workoutID) == nil)
    }
}
