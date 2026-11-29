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
        let pullback = WorkoutPullback(
            stores: WorkoutPullback.Stores(
                workouts: rig.stores.workouts,
                programs: rig.stores.programs,
                companion: rig.stores.companion
            ),
            transport: rig.network.phone,
            device: EventBuilders.phone,
            recordPeer: { _ in },
            now: { Fixtures.now },
            log: { _ in }
        )
        let byInfo = Self.record(WorkoutID(EventBuilders.uuid(0xF1B)))
        let byFile = Self.record(WorkoutID(EventBuilders.uuid(0xF1C)))
        var contexts = rig.network.watch.receivedContext.makeAsyncIterator()
        let pulling = Task { await pullback.run() }
        try await ProgramPusherRunTests.running(rig) {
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
}
