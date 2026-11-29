import Foundation
import LedgerDomain
@testable import LedgerSync
import LedgerTestSupport
import Synchronization
import Testing

/// A `WorkoutPullback` over in-memory stores holding the bundled catalog and the active seed program, its workout
/// repository behind a `StoreProbe` (F19 S6a). It notes each peer recorded, each line logged and each record
/// taken. Tests call
/// `take(_:)` themselves: each record is then taken by the time the call returns.
struct PullbackRig {
    /// What the pull-back told the rig.
    final class Notes: Sendable {
        private let held = Mutex((peers: [DeviceID](), logs: [String](), taken: 0))

        /// How often the pull-back called `taken`.
        var taken: Int {
            held.withLock(\.taken)
        }

        var peers: [DeviceID] {
            held.withLock(\.peers)
        }

        var logs: [String] {
            held.withLock(\.logs)
        }

        func peer(_ id: DeviceID) {
            held.withLock { $0.peers.append(id) }
        }

        func log(_ line: String) {
            held.withLock { $0.logs.append(line) }
        }

        func take() {
            held.withLock { $0.taken += 1 }
        }
    }

    static let phone = EventBuilders.phone
    static let watch = EventBuilders.watch
    static let start = Fixtures.now

    let stores: InMemoryStores
    let probed: ProbedStores
    let notes = Notes()
    let pullback: WorkoutPullback

    var probe: StoreProbe {
        probed.probe
    }

    init() async throws {
        let seed = try InMemoryStores.Seed(catalog: ExerciseCatalog.seed(), programs: [Fixtures.seedProgram()])
        let memory = InMemoryStores(seed: seed)
        try await memory.programs.setActive(Fixtures.programID)
        let wrapped = ProbedStores(events: memory.events, workouts: memory.workouts, programs: memory.programs)
        let noted = notes
        stores = memory
        probed = wrapped
        pullback = WorkoutPullback(
            stores: WorkoutPullback.Stores(
                workouts: wrapped.workouts,
                programs: memory.programs,
                companion: memory.companion
            ),
            transport: FakeCompanionTransport(),
            device: Self.phone,
            recordPeer: { noted.peer($0) },
            now: { Self.start },
            taken: { noted.take() },
            log: { noted.log($0) }
        )
    }

    /// A `ProgramPusher` over the rig's stores and `network`'s phone. Tests call `push()` themselves.
    func pusher(_ network: FakeCompanionNetwork) -> ProgramPusher {
        ProgramPusher(
            stores: ProgramPusher.Stores(
                programs: stores.programs,
                settings: stores.settings,
                exercises: stores.exercises,
                workouts: stores.workouts,
                stats: stores.stats,
                companion: stores.companion
            ),
            transport: network.phone,
            device: Self.phone,
            now: { Self.start },
            calendar: Fixtures.calendar,
            log: { _ in }
        )
    }

    /// The stored row of `workout`, if any.
    func row(_ workout: WorkoutID = Fixtures.sessionID) async throws -> FinishedWorkoutRecord? {
        try await stores.companion.unacknowledgedLogs().first { $0.record.workoutID == workout }?.record
    }

    /// History's copy of `workout`.
    func saved(_ workout: WorkoutID = Fixtures.sessionID) async throws -> WorkoutState? {
        try await stores.workouts.workout(id: workout)
    }

    /// How often the pull-back saved to history.
    func saves() async -> Int {
        await probe.calls.count { $0 == .materialize }
    }

    /// What the phone saved of `log` before the record came, with its archive row, as `archived(_:)` leaves them.
    func phoneSaved(_ log: [EventEnvelope]) async throws {
        let state = try #require(WorkoutReconciler.resolve(log))
        try await stores.workouts.materialize(state, slotUpdates: [])
        try await archive(log)
    }

    /// The phone's archive of `log`, with no save.
    func archive(_ log: [EventEnvelope]) async throws {
        try await stores.companion.saveFinishedLog(Self.record(log, device: Self.phone), createdAt: Self.start)
    }
}

/// The seed session (Upper A, week 5 of the active seed program) as the phone and the watch log it.
extension PullbackRig {
    static let session = (try? Fixtures.seedSession()) ?? EventBuilders.seedSession()

    static func record(_ log: [EventEnvelope], device: DeviceID = watch) -> FinishedWorkoutRecord {
        FinishedWorkoutRecord(
            workoutID: session.id,
            log: log,
            healthKitUUID: nil,
            finishedAt: start.addingTimeInterval(200),
            device: device
        )
    }

    static func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    static func envelope(
        _ event: WorkoutEvent,
        _ device: DeviceID,
        _ seq: UInt64,
        at seconds: TimeInterval
    ) -> EventEnvelope {
        EventBuilders.envelope(event, device: device, seq: seq, at: at(seconds), workoutID: session.id)
    }

    /// Set `set` of exercise `exercise` logged as prescribed.
    static func logged(_ exercise: Int, _ set: Int, at seconds: TimeInterval) -> WorkoutEvent {
        let row = session.exercises[exercise].sets[set]
        return .setLogged(
            exerciseIndex: exercise,
            setID: row.id,
            weight: row.weight,
            reps: row.reps,
            doneAt: at(seconds)
        )
    }

    /// The phone's `started`, which the watch holds too.
    static let started = envelope(.started(session), phone, 1, at: 0)
    /// The phone logs exercise 0's first set and finishes at 100 s.
    static let phoneLog = [started, envelope(logged(0, 0, at: 10), phone, 2, at: 10), phoneFinish]
    static let phoneFinish = envelope(.finished(endedAt: at(100)), phone, 3, at: 100)
    /// The watch logs exercise 1's first set and finishes at 200 s.
    static let watchLog = [started, envelope(logged(1, 0, at: 20), watch, 1, at: 20), watchFinish]
    static let watchFinish = envelope(.finished(endedAt: at(200)), watch, 2, at: 200)
}
