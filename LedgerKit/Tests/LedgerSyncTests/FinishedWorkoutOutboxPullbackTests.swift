import Foundation
import LedgerDomain
@testable import LedgerSync
import LedgerTestSupport
import Testing

/// F19 S7b end to end (criteria 5, 8): a watch whose host archives every workout, with its program cache and outbox,
/// joined by a `FakeCompanionNetwork` to a phone running `WorkoutPullback` beside `ProgramPusher` (`PusherRig`). The
/// test hands the watch each context and runs each sweep itself, so every step is over when its call returns, and
/// waits for the phone's context that acknowledges what it sent.
@Suite("FinishedWorkoutOutbox · to the phone", .tags(.sync), .timeLimit(.minutes(1)))
struct FinishedWorkoutOutboxPullbackTests {
    /// The watch's side, over its own stores, its clock moved by the test.
    struct Watch {
        let stores = InMemoryStores()
        let clock = TestNow(Fixtures.now)
        let host: LocalWorkoutSessionActor
        let cache: WatchProgramCache
        let outbox: FinishedWorkoutOutbox

        init(_ network: FakeCompanionNetwork) {
            let time = clock
            host = LocalWorkoutSessionActor(
                events: stores.events, workouts: stores.workouts, programs: stores.programs,
                device: EventBuilders.watch, companion: stores.companion, archivesEveryWorkout: true,
                now: { time.now }
            )
            cache = WatchProgramCache(
                programs: stores.programs, settings: stores.settings, exercises: stores.exercises,
                companion: stores.companion, transport: network.watch, newID: { EventBuilders.uuid(0xAC) },
                log: { _ in }
            )
            outbox = FinishedWorkoutOutbox(
                companion: stores.companion, transport: network.watch, now: { time.now }, log: { _ in }
            )
        }

        /// Starts and finishes ad-hoc workout `id` on the host, `minute` minutes after `Fixtures.now`.
        func finish(_ id: Int, minute: TimeInterval) async throws -> WorkoutID {
            clock.set(Fixtures.now.addingTimeInterval(minute * 60))
            let workout = WorkoutID(EventBuilders.uuid(0x57B0 + id))
            let session = EventBuilders.session(
                EventBuilders.seedExercises, id: workout, device: EventBuilders.watch, startedAt: clock.now
            )
            try await host.start(session)
            _ = try await host.finish(endedAt: clock.now.addingTimeInterval(30))
            return workout
        }
    }

    static func pullback(_ rig: PusherRig) -> WorkoutPullback {
        WorkoutPullback(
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
    }

    /// Runs the phone's pusher and pull-back around `body`.
    static func phone(_ rig: PusherRig, _ body: () async throws -> Void) async throws {
        let pullback = pullback(rig)
        let pulling = Task { await pullback.run() }
        do {
            try await ProgramPusherRunTests.running(rig, body)
        } catch {
            pulling.cancel()
            throw error
        }
        pulling.cancel()
        await pulling.value
    }

    @Test("A standalone watch workout reaches the phone's history once, is acknowledged, and is never sent again")
    func standalone_arrivesOnceAndIsAcknowledged() async throws {
        let rig = try PusherRig()
        let watch = Watch(rig.network)
        var contexts = rig.network.watch.receivedContext.makeAsyncIterator()
        let workout = try await watch.finish(1, minute: 0)
        try await Self.phone(rig) {
            await watch.outbox.sweep()
            let acknowledging = await ProgramPusherRunTests.next(&contexts) {
                $0.acknowledgedWorkoutIDs.contains(workout)
            }
            try await watch.cache.handle(.context(#require(acknowledging)))
            await watch.outbox.dueResend()
            await watch.outbox.sweep()
        }
        #expect(rig.network.watch.sentRecords.map(\.workoutID) == [workout], "sent again after its acknowledgement")
        #expect(try await watch.stores.companion.unacknowledgedLogs().isEmpty, "the acknowledged row was kept")
        let saved = try await rig.stores.workouts.workout(id: workout)
        #expect(saved?.phase == .finished && saved?.doneSets == 0)
    }

    @Test("Three workouts go in the order they ended, a fourth past 60 000 bytes as a file, and all are acknowledged")
    func ordered_largeAsAFile() async throws {
        let rig = try PusherRig()
        let watch = Watch(rig.network)
        var contexts = rig.network.watch.receivedContext.makeAsyncIterator()
        // Ids out of the order they end in: the outbox sends by end, never by id.
        let ended = try await [watch.finish(3, minute: 0), watch.finish(1, minute: 10), watch.finish(2, minute: 20)]
        var large = WorkoutPullbackRunTests.record(WorkoutID(EventBuilders.uuid(0x57BF)))
        let padding = (3 ... 602).map { seq in
            EventBuilders.envelope(
                .restSkipped, device: EventBuilders.watch, seq: UInt64(seq), at: Fixtures.now,
                workoutID: large.workoutID
            )
        }
        large.log.insert(contentsOf: padding, at: 1)
        try await watch.stores.companion.saveFinishedLog(large, createdAt: Fixtures.now.addingTimeInterval(1800))
        try await Self.phone(rig) {
            await watch.outbox.sweep()
            let acknowledging = await ProgramPusherRunTests.next(&contexts) { $0.acknowledgedWorkoutIDs.count == 4 }
            try await watch.cache.handle(.context(#require(acknowledging)))
            await watch.outbox.sweep()
        }
        #expect(rig.network.watch.sentRecords.map(\.workoutID) == ended)
        #expect(rig.network.watch.sentFiles.map(FakeCompanionTransportTests.workoutID) == [large.workoutID])
        #expect(try await watch.stores.companion.unacknowledgedLogs().isEmpty)
        for workout in ended + [large.workoutID] {
            #expect(try await rig.stores.workouts.workout(id: workout)?.phase == .finished)
        }
    }
}
