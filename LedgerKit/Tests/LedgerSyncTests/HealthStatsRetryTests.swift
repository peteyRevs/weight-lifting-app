import Foundation
import LedgerDomain
@testable import LedgerSync
import LedgerTestSupport
import Synchronization
import Testing

/// F19 S6b, criterion 9: `HealthStatsRetry` fills in the Health statistics of each watch workout waiting on them,
/// for 24 hours from its log, over in-memory stores and a scripted health store. Tests call `retry()` themselves,
/// so each pass is over when the call returns, or drive `run(requests:)` with a stream they finish.
@Suite("HealthStatsRetry", .tags(.sync), .timeLimit(.minutes(1)))
struct HealthStatsRetryTests {
    static let now = Fixtures.now

    /// What the retry logged.
    final class Logs: Sendable {
        private let lines = Mutex([String]())

        var all: [String] {
            lines.withLock { $0 }
        }

        func append(_ line: String) {
            lines.withLock { $0.append(line) }
        }
    }

    let stores: InMemoryStores
    let logs = Logs()

    init() throws {
        stores = try InMemoryStores(seed: InMemoryStores.Seed(catalog: ExerciseCatalog.seed(), programs: []))
    }

    func retry(_ health: any HealthStore, repository: (any WorkoutHealthRepository)? = nil) -> HealthStatsRetry {
        let noted = logs
        return HealthStatsRetry(
            repository: repository ?? stores.workouts,
            health: health,
            now: { Self.now },
            log: { noted.append($0) }
        )
    }

    /// Workout `number`, finished on the watch and stored in History, its log naming HealthKit UUID `uuid(number)`,
    /// stored `age` seconds before `now`.
    @discardableResult
    func pending(_ number: Int, age: TimeInterval = 0) async throws -> PendingHealth {
        let record = WorkoutPullbackRunTests.record(Self.workout(number))
        let state = try #require(WorkoutReconciler.resolve(record.log))
        try await stores.workouts.materialize(state, slotUpdates: [])
        var stored = record
        stored.healthKitUUID = Self.uuid(number)
        let createdAt = Self.now.addingTimeInterval(-age)
        try await stores.companion.saveFinishedLog(stored, createdAt: createdAt)
        return PendingHealth(workoutID: record.workoutID, healthKitUUID: Self.uuid(number), createdAt: createdAt)
    }

    static func workout(_ number: Int) -> WorkoutID {
        WorkoutID(EventBuilders.uuid(0x5B00 + number))
    }

    static func uuid(_ number: Int) -> UUID {
        Fixtures.uuid(7100 + number)
    }

    static func found(_ number: Int) -> ScriptedHealthRecords.Answer {
        .success(ScriptedHealthRecords.record(uuid(number), average: 120 + number))
    }

    static func stats(_ number: Int) -> WorkoutHealth {
        WorkoutHealth(ScriptedHealthRecords.record(uuid(number), average: 120 + number))
    }

    @Test("A workout Health has nothing for yet stays pending, with no statistics; a later pass saves what it finds")
    func notYetInHealth_staysPending_thenIsSaved() async throws {
        let waiting = try await pending(1)
        let health = ScriptedHealthRecords([.success(nil), Self.found(1)])
        let retry = retry(health)

        await retry.retry()
        #expect(try await stores.workouts.health(of: Self.workout(1)) == nil)
        #expect(try await stores.workouts.pendingHealth() == [waiting])

        await retry.retry()
        #expect(try await stores.workouts.health(of: Self.workout(1)) == Self.stats(1))
        #expect(try await stores.workouts.pendingHealth().isEmpty)
        #expect(await health.reads == [Self.uuid(1), Self.uuid(1)])

        await retry.retry() // nothing pending: nothing read
        #expect(await health.reads.count == 2)
    }

    @Test("Only logs stored at most 24 hours ago are read; an older one stays stored, still pending, unread")
    func window_isTwentyFourHoursFromTheLog() async throws {
        let day = HealthStatsRetry.window
        #expect(day == 86400)
        let expired = try await pending(1, age: day + 1)
        try await pending(2, age: day)
        try await pending(3, age: 0)
        let health = ScriptedHealthRecords(fallback: .success(nil))

        await retry(health).retry()
        #expect(await health.reads == [Self.uuid(2), Self.uuid(3)])
        #expect(try await stores.workouts.pendingHealth().first == expired)
        #expect(try await stores.companion.unacknowledgedLogs().count == 3)
    }

    @Test("A HealthKit error is logged and leaves the workout pending; the pass goes on, and reads each one once")
    func healthError_leavesThePending_andGoesOn() async throws {
        try await pending(1, age: 20)
        try await pending(2, age: 10)
        let health = ScriptedHealthRecords([.failure(.notAuthorized), Self.found(2), .failure(.unavailable)])
        let retry = retry(health)

        await retry.retry()
        #expect(await health.reads == [Self.uuid(1), Self.uuid(2)])
        #expect(try await stores.workouts.health(of: Self.workout(1)) == nil)
        #expect(try await stores.workouts.health(of: Self.workout(2)) == Self.stats(2))
        #expect(logs.all.count == 1)
        #expect(logs.all.first?.contains("still waiting") == true)

        await retry.retry() // unavailable: still pending
        #expect(try await stores.workouts.pendingHealth().map(\.workoutID) == [Self.workout(1)])
        await retry.retry() // the fallback: nothing yet
        #expect(await health.reads.count == 4)
        #expect(logs.all.count == 2)
    }

    @Test("A workout deleted from History is no longer pending: nothing is read for it")
    func deletedWorkout_isNotRead() async throws {
        try await pending(1)
        try await stores.workouts.delete(id: Self.workout(1))
        let health = ScriptedHealthRecords(fallback: Self.found(1))

        await retry(health).retry()
        #expect(await health.reads.isEmpty)
    }

    @Test("The retry never asks for sharing: a lifter who has not answered is not asked")
    func retry_neverRequestsAuthorization() async throws {
        try await pending(1)
        let health = ScriptedHealthRecords(fake: FakeHealthStore(authorization: .notDetermined))

        await retry(health).retry()
        #expect(await health.reads == [Self.uuid(1)])
        #expect(await health.authorizationRequests == 0)
        #expect(await health.authorization() == .notDetermined)
    }

    @Test("A pending list that cannot be read is logged, and nothing is read from Health")
    func unreadablePending_isLogged() async {
        let health = ScriptedHealthRecords(fallback: Self.found(1))

        await retry(health, repository: FailingHealthRepository()).retry()
        #expect(await health.reads.isEmpty)
        #expect(logs.all.count == 1)
    }

    @Test("A statistics save that fails is logged, and the workout stays pending for the next pass")
    func failedSave_staysPending() async throws {
        let waiting = try await pending(1)
        let health = ScriptedHealthRecords(fallback: Self.found(1))
        let failing = FailingHealthRepository(pending: [waiting])

        await retry(health, repository: failing).retry()
        #expect(await health.reads == [Self.uuid(1)])
        #expect(logs.all.count == 1)
        #expect(try await stores.workouts.pendingHealth() == [waiting])
    }

    @Test("run makes a pass at once, then one after a burst of requests made during a pass, and ends with its stream")
    func run_passesAtOnce_thenOncePerBurst() async throws {
        try await pending(1)
        let health = ScriptedHealthRecords(fallback: .success(nil), holdsReads: 1)
        let (requests, request) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let retry = retry(health)
        var reads = health.readUUIDs.makeAsyncIterator()
        let running = Task { await retry.run(requests: requests) }

        #expect(await reads.next() == Self.uuid(1)) // the launch's pass, held
        for _ in 0 ..< 3 {
            request.yield()
        }
        await health.releaseRead()
        #expect(await reads.next() == Self.uuid(1)) // one pass for the three
        request.finish()
        await running.value
        #expect(await health.reads.count == 2)
    }
}

/// A repository whose pending list is `pending`, or fails when it is nil, and whose saves always fail.
private struct FailingHealthRepository: WorkoutHealthRepository {
    var pending: [PendingHealth]?

    func saveHealth(_: WorkoutHealth, of workout: WorkoutID) async throws {
        throw RepositoryError.missingRow("workout \(workout.rawValue)")
    }

    func health(of _: WorkoutID) async throws -> WorkoutHealth? {
        nil
    }

    func pendingHealth() async throws -> [PendingHealth] {
        guard let pending else {
            throw RepositoryError.missingRow("finished_log")
        }
        return pending
    }
}
