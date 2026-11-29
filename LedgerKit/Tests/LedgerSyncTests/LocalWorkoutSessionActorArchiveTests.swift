import Foundation
import LedgerDomain
@testable import LedgerSync
import LedgerTestSupport
import Testing

/// F19 S6a (plan Q6/7): the phone host's archive. A workout the watch took part in leaves the phone's log in
/// `finished_log` before its save drops the log; when the watch's record came first, the save joins the two.
@Suite("LocalWorkoutSessionActor · archive", .tags(.sync), .timeLimit(.minutes(1)))
struct LocalWorkoutSessionActorArchiveTests {
    static let workout = EventBuilders.seedSession()
    static let watch = EventBuilders.watch

    /// A phone host with a companion store, over in-memory stores behind a probe; or the watch's, which archives
    /// every workout (F19 S7b).
    struct Rig {
        let stores = InMemoryStores()
        let probed: ProbedStores
        let host: LocalWorkoutSessionActor

        init(onTheWatch: Bool = false) {
            probed = ProbedStores(events: stores.events, workouts: stores.workouts, programs: stores.programs)
            host = LocalWorkoutSessionActor(
                events: probed.events,
                workouts: probed.workouts,
                programs: probed.programs,
                device: onTheWatch ? EventBuilders.watch : EventBuilders.phone,
                companion: stores.companion,
                archivesEveryWorkout: onTheWatch,
                now: { EventBuilders.start }
            )
        }

        func rows() async throws -> [FinishedWorkoutRecord] {
            try await stores.companion.unacknowledgedLogs().map(\.record)
        }
    }

    /// Set `set` of exercise `exercise`, logged as prescribed by the watch as its `seq`.
    static func fromWatch(_ exercise: Int, _ set: Int, seq: UInt64) -> EventEnvelope {
        let row = workout.exercises[exercise].sets[set]
        let event = WorkoutEvent.setLogged(
            exerciseIndex: exercise,
            setID: row.id,
            weight: row.weight,
            reps: row.reps,
            doneAt: EventBuilders.start
        )
        return EventBuilders.envelope(event, device: watch, seq: seq, at: EventBuilders.start)
    }

    @Test("A workout only the phone logged leaves no archive")
    func phoneOnly_archivesNothing() async throws {
        let rig = Rig()
        try await rig.host.start(Self.workout)
        _ = try await rig.host.finish(endedAt: EventBuilders.start.addingTimeInterval(60))
        #expect(try await rig.rows().isEmpty)
        #expect(try await rig.stores.workouts.workout(id: Self.workout.id) != nil)
    }

    @Test("A workout the watch took part in is archived, its whole log as the phone's, before the save")
    func watchInvolved_isArchivedBeforeTheSave() async throws {
        let rig = Rig()
        try await rig.host.start(Self.workout)
        try await rig.host.receive([Self.fromWatch(0, 0, seq: 1)])
        await rig.probed.probe.hold(.materialize)
        let finishing = Task { try await rig.host.finish(endedAt: EventBuilders.start.addingTimeInterval(60)) }
        try await rig.probed.probe.waitUntilHeld()
        let row = try #require(try await rig.rows().first)
        #expect(row.device == EventBuilders.phone && row.log.count == 3 && row.healthKitUUID == nil)
        await rig.probed.probe.release()
        _ = try await finishing.value
        #expect(try await rig.stores.workouts.workout(id: Self.workout.id)?.doneSets == 1)
    }

    @Test("A discard of a workout the watch took part in is archived too, for the watch's finish to beat (R2)")
    func watchInvolvedDiscard_isArchived() async throws {
        let rig = Rig()
        try await rig.host.start(Self.workout)
        try await rig.host.receive([Self.fromWatch(0, 0, seq: 1)])
        try await rig.host.discard(endedAt: EventBuilders.start.addingTimeInterval(60))
        #expect(try await rig.rows().map(\.log.count) == [3])
        #expect(try await rig.stores.workouts.workout(id: Self.workout.id) == nil)
    }

    @Test("When the watch's record came first, the save holds both devices' sets and the row stays the watch's")
    func recordFirst_saveJoinsBoth() async throws {
        let rig = Rig()
        let finish = EventBuilders.start.addingTimeInterval(200)
        let record = FinishedWorkoutRecord(
            workoutID: Self.workout.id,
            log: [
                Self.fromWatch(0, 0, seq: 1),
                Self.fromWatch(1, 0, seq: 2),
                EventBuilders.envelope(.finished(endedAt: finish), device: Self.watch, seq: 3, at: finish)
            ],
            healthKitUUID: EventBuilders.uuid(0xAB),
            finishedAt: finish,
            device: Self.watch
        )
        try await rig.stores.companion.saveFinishedLog(record, createdAt: EventBuilders.start)
        try await rig.host.start(Self.workout)
        try await rig.host.receive([Self.fromWatch(0, 0, seq: 1)])
        _ = try await rig.host.finish(endedAt: EventBuilders.start.addingTimeInterval(60))
        let saved = try #require(try await rig.stores.workouts.workout(id: Self.workout.id))
        #expect(saved.doneSets == 2 && saved.endedAt == EventBuilders.start.addingTimeInterval(60))
        let row = try #require(try await rig.rows().first)
        #expect(row.device == Self.watch && row.healthKitUUID == record.healthKitUUID && row.log.count == 5)
    }

    @Test("A stored row that conflicts with the phone's log is left as it is, and the phone's workout is saved")
    func conflictingRow_isKept() async throws {
        let rig = Rig()
        let reused = EventBuilders.envelope(.restSkipped, seq: 1, at: EventBuilders.start)
        let record = FinishedWorkoutRecord(
            workoutID: Self.workout.id,
            log: [reused],
            healthKitUUID: nil,
            finishedAt: EventBuilders.start,
            device: Self.watch
        )
        try await rig.stores.companion.saveFinishedLog(record, createdAt: EventBuilders.start)
        try await rig.host.start(Self.workout)
        try await rig.host.receive([Self.fromWatch(0, 0, seq: 1)])
        _ = try await rig.host.finish(endedAt: EventBuilders.start.addingTimeInterval(60))
        #expect(try await rig.stores.workouts.workout(id: Self.workout.id)?.doneSets == 1)
        #expect(try await rig.rows() == [record])
    }

    @Test("F19 S7b: the watch archives every workout it ends, finished or discarded, as its own record")
    func watch_archivesEveryWorkout() async throws {
        let rig = Rig(onTheWatch: true)
        try await rig.host.start(Self.workout)
        _ = try await rig.host.finish(endedAt: EventBuilders.start.addingTimeInterval(60))
        let other = EventBuilders.session(EventBuilders.seedExercises, id: WorkoutID(EventBuilders.uuid(0x57B)))
        try await rig.host.start(other)
        try await rig.host.discard(endedAt: EventBuilders.start.addingTimeInterval(90))
        let rows = try await rig.rows()
        #expect(Set(rows.map(\.workoutID)) == [Self.workout.id, other.id])
        #expect(rows.allSatisfy { $0.device == Self.watch && $0.log.count == 2 && $0.healthKitUUID == nil })
        #expect(try await rig.stores.workouts.workout(id: Self.workout.id) != nil)
    }
}
