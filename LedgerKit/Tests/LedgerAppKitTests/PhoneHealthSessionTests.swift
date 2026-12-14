import Foundation
@testable import LedgerAppKit
import LedgerDomain
import LedgerFakes
import LedgerTestSupport
import Testing

/// The phone's Health calls (F20 S2): the sheet at the first start, and a workout logged on the phone alone written
/// to Health with its record stored.
@Suite("Phone Health session", .timeLimit(.minutes(1)))
struct PhoneHealthSessionTests {
    /// The `workout_health` rows saved, in order.
    actor Records: WorkoutHealthRepository {
        private(set) var saved: [(WorkoutID, WorkoutHealth)] = []

        func saveHealth(_ health: WorkoutHealth, of workout: WorkoutID) async throws {
            saved.append((workout, health))
        }

        func health(of workout: WorkoutID) async throws -> WorkoutHealth? {
            saved.last { $0.0 == workout }?.1
        }

        func pendingHealth() async throws -> [PendingHealth] {
            []
        }
    }

    struct Rig {
        let health: FakeHealthStore
        let base = FakeWorkoutSessionClient()
        let records = Records()
        let session: PhoneHealthSession

        init(_ health: FakeHealthStore) {
            self.health = health
            session = PhoneHealthSession(
                base: base,
                health: health,
                programs: InMemoryProgramRepository(),
                records: records,
                logger: .disabled
            )
        }

        /// Starts the seed workout, logs its first set and finishes it; returns the finished workout once its save
        /// to Health has settled.
        func finishOneSet() async throws -> WorkoutState {
            let workout = EventBuilders.seedSession()
            try await session.start(workout)
            let row = workout.exercises[0].sets[0]
            _ = try await session.apply(.setLogged(
                exerciseIndex: 0, setID: row.id, weight: row.weight, reps: row.reps, doneAt: Fixtures.now
            ))
            let ended = try await session.finish(endedAt: Fixtures.now.addingTimeInterval(600))
            await session.savesSettled()
            return ended
        }
    }

    @Test("The first start asks for sharing once, then starts; a later start does not ask again")
    func start_asksOnce() async throws {
        let rig = Rig(FakeHealthStore(authorization: .notDetermined, grant: .denied))
        let workout = EventBuilders.seedSession()
        try await rig.session.start(workout)
        #expect(await rig.health.authorizationRequests == 1)
        #expect(try await rig.session.current()?.id == workout.id)
        try await rig.session.discard(endedAt: Fixtures.now)
        try await rig.session.start(EventBuilders.seedSession())
        // Denied is an answer: the sheet is never shown again.
        #expect(await rig.health.authorizationRequests == 1)
    }

    @Test("An answered status, or no HealthKit, starts without asking", arguments: [
        HealthAuthorization.authorized, .denied, .unavailable
    ])
    func start_answered_doesNotAsk(status: HealthAuthorization) async throws {
        let rig = Rig(FakeHealthStore(authorization: status))
        try await rig.session.start(EventBuilders.seedSession())
        #expect(await rig.health.authorizationRequests == 0)
        #expect(try await rig.session.current() != nil)
    }

    @Test("A workout the phone logged alone is saved to Health, and its record stored")
    func finish_phoneOnly_savesAndStores() async throws {
        let rig = Rig(FakeHealthStore(authorization: .authorized))
        let ended = try await rig.finishOneSet()
        #expect(ended.phase == .finished)
        let metadata = try #require(await rig.health.savedMetadata.first)
        #expect(metadata.workoutID == ended.id)
        #expect(metadata.doneSets == 1)
        #expect(metadata.totalVolume == Weight(grams: ended.volume.gramReps))
        let saved = try #require(await rig.health.saved.first)
        #expect(saved.start == ended.startedAt && saved.end == ended.endedAt)
        #expect(saved.avgHeartRate == nil)
        let stored = await rig.records.saved
        #expect(stored.map(\.0) == [ended.id])
        #expect(stored.first?.1 == WorkoutHealth(saved))
    }

    @Test("A workout a watch took part in is the watch's to save: nothing is written")
    func finish_watchWorkout_writesNothing() async throws {
        let workout = EventBuilders.seedSession()
        let rig = Rig(FakeHealthStore(authorization: .authorized, watchWorkouts: [workout.id]))
        _ = try await rig.finishOneSet()
        #expect(await rig.health.saved.isEmpty)
        #expect(await rig.records.saved.isEmpty)
    }

    @Test("Sharing off: the workout finishes and nothing is written")
    func finish_sharingOff_writesNothing() async throws {
        let rig = Rig(FakeHealthStore(authorization: .denied))
        let ended = try await rig.finishOneSet()
        #expect(ended.phase == .finished)
        #expect(await rig.health.saved.isEmpty)
        #expect(await rig.records.saved.isEmpty)
    }

    @Test("A discarded workout is never saved")
    func discard_writesNothing() async throws {
        let rig = Rig(FakeHealthStore(authorization: .authorized))
        try await rig.session.start(EventBuilders.seedSession())
        try await rig.session.discard(endedAt: Fixtures.now)
        await rig.session.savesSettled()
        #expect(await rig.health.saved.isEmpty)
    }
}
