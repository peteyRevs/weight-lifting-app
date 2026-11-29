import Foundation
import LedgerDomain
import LedgerTestSupport
import Synchronization
import Testing
@testable import WatchFeatureWorkout

/// What the session notes for the finished-workout outbox (F19 S7b): each workout seen live, and each settled once
/// Health is done with it, followed one update at a time as `run` follows them.
extension WatchHealthSessionTests {
    final nonisolated class Notes: Sendable {
        private let held = Mutex([WorkoutHealthNote]())

        var all: [WorkoutHealthNote] {
            held.withLock(\.self)
        }

        func append(_ note: WorkoutHealthNote) {
            held.withLock { $0.append(note) }
        }
    }

    static func noting(_ health: FakeHealthStore, into notes: Notes) throws -> WatchHealthSession {
        try WatchHealthSession(
            health: health, workouts: ScriptedSession(), programs: Scene().stores.programs, logger: .disabled,
            note: { notes.append($0) }
        )
    }

    static func ended(_ workout: WorkoutState, _ phase: WorkoutPhase) -> WorkoutState {
        var ended = workout
        ended.phase = phase
        ended.endedAt = Fixtures.now.addingTimeInterval(1800)
        return ended
    }

    @Test("F19 S7b: each workout seen live is noted once, and settled at its end, replaced, discarded or unfollowed")
    func notes_followAndSettle() async throws {
        let notes = Notes()
        let session = try Self.noting(FakeHealthStore(authorization: .authorized), into: notes)
        let (first, second, third, fourth) = try (
            Scene.session(day: 0, id: WorkoutID(Fixtures.uuid(4501))),
            Scene.session(day: 1, id: WorkoutID(Fixtures.uuid(4502))),
            Scene.session(day: 1, id: WorkoutID(Fixtures.uuid(4503))),
            Scene.session(day: 1, id: WorkoutID(Fixtures.uuid(4504)))
        )
        await session.follow(first)
        await session.follow(first)
        await session.follow(Self.ended(first, .finished))
        await session.follow(second)
        await session.follow(third)
        await session.follow(Self.ended(third, .discarded))
        await session.follow(Self.ended(fourth, .finished))
        #expect(notes.all == [
            .following(first.id), .settled(first.id, healthKitUUID: Fixtures.uuid(7001)),
            .following(second.id), .settled(second.id, healthKitUUID: nil), .following(third.id),
            .settled(third.id, healthKitUUID: nil), .settled(fourth.id, healthKitUUID: nil)
        ])
    }

    @Test("F19 S7b: a workout whose save to Health fails is settled with no UUID")
    func notes_failedSaveSettlesWithoutUUID() async throws {
        let notes = Notes()
        let session = try Self.noting(FakeHealthStore(authorization: .denied), into: notes)
        let workout = try Scene.lowerA()
        await session.follow(workout)
        await session.handle(.recovered)
        await session.follow(Self.ended(workout, .finished))
        #expect(notes.all == [.following(workout.id), .settled(workout.id, healthKitUUID: nil)])
    }
}
