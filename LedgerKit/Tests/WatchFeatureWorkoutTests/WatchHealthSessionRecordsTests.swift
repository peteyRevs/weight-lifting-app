import Foundation
import LedgerDomain
import LedgerTestSupport
import Synchronization
import Testing
@testable import WatchFeatureWorkout

/// F19 S8 (criterion 9, F18 S3's deferral): a finished workout's Health statistics become its own `workout_health`
/// row before it is settled for the outbox, and sharing not yet answered is asked for at the first workout's start,
/// once. Each test follows the updates one at a time, as `run` does, so every step is over when the next is taken.
extension WatchHealthSessionTests {
    /// One of `Steps`: a note, or a row stored.
    enum Step: Equatable, Sendable {
        case note(WorkoutHealthNote)
        case row(WorkoutID)
    }

    /// What happened, in order: the notes and the rows stored.
    final nonisolated class Steps: Sendable {
        private let held = Mutex([Step]())

        var all: [Step] {
            held.withLock(\.self)
        }

        func append(_ step: Step) {
            held.withLock { $0.append(step) }
        }
    }

    /// The scene's workouts, each row it stores recorded in `steps` once stored.
    struct RecordingRows: WorkoutHealthRepository {
        let base: any WorkoutHealthRepository
        let steps: Steps

        func saveHealth(_ health: WorkoutHealth, of workout: WorkoutID) async throws {
            try await base.saveHealth(health, of: workout)
            steps.append(.row(workout))
        }

        func health(of workout: WorkoutID) async throws -> WorkoutHealth? {
            try await base.health(of: workout)
        }

        func pendingHealth() async throws -> [PendingHealth] {
            try await base.pendingHealth()
        }
    }

    static func recording(
        _ health: FakeHealthStore, _ scene: Scene, into steps: Steps, saved: Bool = true
    ) -> WatchHealthSession {
        WatchHealthSession(
            health: health, workouts: ScriptedSession(), programs: scene.stores.programs,
            records: saved ? RecordingRows(base: scene.stores.workouts, steps: steps) : nil, logger: .disabled,
            note: { steps.append(.note($0)) }
        )
    }

    /// `workout` live, then finished with its sets of `rows` logged, saved to the scene's history as the host saves
    /// it before it publishes the end; the heart rate `beats` in between.
    static func finish(
        _ session: WatchHealthSession, _ health: FakeHealthStore, in scene: Scene, beats: [Int] = [],
        stored: Bool = true
    ) async throws -> WorkoutState {
        let live = try Scene.lowerA()
        await session.follow(live)
        await health.simulateHeartRate(beats.map(Self.beat))
        let ended = Self.ended(WatchSample.logging([(0, 0)], in: live), .finished)
        if stored {
            _ = try await scene.stores.workouts.materialize(ended, slotUpdates: [], droppingLog: false)
        }
        await session.follow(ended)
        return ended
    }

    @Test("F19 S8: a saved workout's AVG BPM, max and UUID become its workout_health row, then it is settled")
    func save_storesTheRowThenSettles() async throws {
        let steps = Steps()
        let scene = try Scene()
        let health = FakeHealthStore(authorization: .authorized, activeEnergyKcal: 212)
        let session = Self.recording(health, scene, into: steps)
        let ended = try await Self.finish(session, health, in: scene, beats: [131, 138, 152])
        let row = try await scene.stores.workouts.health(of: ended.id)
        #expect(row == WorkoutHealth(
            healthKitUUID: Fixtures.uuid(7001), avgHeartRate: 140, maxHeartRate: 152, activeEnergyKcal: 212
        ))
        #expect(steps.all == [
            .note(.following(ended.id)), .row(ended.id), .note(.settled(ended.id, healthKitUUID: Fixtures.uuid(7001)))
        ])
    }

    @Test("F19 S8: a row that cannot be stored still settles the workout with its UUID; a discard stores none")
    func failedRow_stillSettles() async throws {
        let steps = Steps()
        let scene = try Scene()
        let health = FakeHealthStore(authorization: .authorized)
        let session = Self.recording(health, scene, into: steps)
        let ended = try await Self.finish(session, health, in: scene, beats: [120], stored: false)
        #expect(try await scene.stores.workouts.health(of: ended.id) == nil)
        #expect(steps.all == [
            .note(.following(ended.id)),
            .note(.settled(ended.id, healthKitUUID: Fixtures.uuid(7001)))
        ])
        let next = try Scene.session(day: 1, id: WorkoutID(Fixtures.uuid(4601)))
        await session.follow(next)
        await session.follow(Self.ended(next, .discarded))
        #expect(!steps.all.contains(.row(next.id)) && !steps.all.contains(.row(ended.id)))
    }

    @Test(
        "F19 S8: sharing already answered is never asked for; not yet answered, it is asked at the start, once",
        arguments: [HealthAuthorization.authorized, .denied, .notDetermined]
    )
    func sharing_askedOnceWhenNotDetermined(status: HealthAuthorization) async throws {
        let steps = Steps()
        let scene = try Scene()
        // A lifter who dismisses the question leaves it unanswered: it is still not asked again.
        let health = FakeHealthStore(authorization: status, grant: .notDetermined)
        let session = Self.recording(health, scene, into: steps)
        #expect(await health.authorizationRequests == 0)
        _ = try await Self.finish(session, health, in: scene)
        let next = try Scene.session(day: 1, id: WorkoutID(Fixtures.uuid(4602)))
        await session.follow(next)
        #expect(await health.authorizationRequests == (status == .notDetermined ? 1 : 0))
    }

    @Test("F19 S8: sharing granted at the first start starts that workout's session")
    func sharing_grantedStartsTheSession() async throws {
        let scene = try Scene()
        let health = FakeHealthStore(authorization: .notDetermined, grant: .authorized)
        let session = Self.recording(health, scene, into: Steps())
        let live = try Scene.lowerA()
        await session.follow(live)
        #expect(await health.authorizationRequests == 1)
        #expect(await health.activeSession?.workoutID == live.id)
    }

    @Test("F19 S8: sharing denied at the first Start leaves the workout logging, with no session")
    func sharing_deniedDoesNotBlockTheStart() async throws {
        let health = FakeHealthStore(authorization: .notDetermined, grant: .denied)
        let scene = try Scene(health: health)
        let (store, task) = await scene.running()
        #expect(await health.authorizationRequests == 0, "launch asks nothing")
        store.send(.start)
        await observed("set-ready, Health denied") { store.mode == .ready && store.health == .denied }
        store.send(.logSet)
        await observed("the set logged") { store.workout?.doneSets == 1 }
        #expect(await health.authorizationRequests == 1)
        #expect(await health.activeSession == nil)
        task.cancel()
    }
}
