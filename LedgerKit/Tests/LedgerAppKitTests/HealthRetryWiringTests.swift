import Dependencies
import Foundation
import GRDB
@testable import LedgerAppKit
import LedgerDependencies
import LedgerDomain
import LedgerFakes
import LedgerPersistence
import LedgerTestSupport
import Testing

/// F19 S6b: the phone's composition runs the Health statistics retry beside the pull-back, over the open database:
/// a pass at launch, one on each return to the foreground and one after each record the watch sends. Each test
/// waits for the read it expects (`ScriptedHealthRecords.readUUIDs`), then for the statistics row to be written.
@MainActor
@Suite("Health retry wiring", .timeLimit(.minutes(1)))
struct HealthRetryWiringTests {
    static let uuid = Fixtures.uuid(7201)
    static let record = ScriptedHealthRecords.record(uuid)

    /// A finished workout of the watch's, its record naming `healthKitUUID`.
    static func watchRecord(healthKitUUID: UUID?) -> FinishedWorkoutRecord {
        let watch = EventBuilders.watch
        let session = EventBuilders.seedSession()
        let end = session.startedAt.addingTimeInterval(600)
        return FinishedWorkoutRecord(
            workoutID: session.id,
            log: [
                EventBuilders.envelope(.started(session), device: watch, seq: 1, at: session.startedAt),
                EventBuilders.envelope(.finished(endedAt: end), device: watch, seq: 2, at: end)
            ],
            healthKitUUID: healthKitUUID,
            finishedAt: end,
            device: watch
        )
    }

    /// Waits until `stores` hold a statistics row.
    static func statisticsWritten(in stores: LedgerStores) async throws {
        let rows = ValueObservation.tracking { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM workout_health") }
        for try await count in rows.values(in: stores.queue) where count == 1 {
            return
        }
    }

    static func stop(_ composition: AppComposition) async {
        for task in [composition.programPusher, composition.workoutPullback, composition.healthRetry?.task] {
            task?.cancel()
            await task?.value
        }
    }

    @Test("The launch reads a pending workout; Health has nothing yet, so the return to the foreground reads it again")
    func launchThenForeground_fillInTheStatistics() async throws {
        let harness = Harness()
        defer { harness.remove() }
        let health = ScriptedHealthRecords([.success(nil)], fallback: .success(Self.record))
        let network = FakeCompanionNetwork()
        let composition = harness.composition(healthStore: health, companionTransport: network.phone)
        composition.boot()
        let stores = try #require(composition.stores)
        let watchWorkout = Self.watchRecord(healthKitUUID: Self.uuid)
        try await stores.workouts.materialize(#require(WorkoutReconciler.resolve(watchWorkout.log)), slotUpdates: [])
        try await stores.companion.saveFinishedLog(watchWorkout, createdAt: Harness.now)
        var reads = health.readUUIDs.makeAsyncIterator()

        await composition.resume(in: .active)
        #expect(await reads.next() == Self.uuid) // the launch's pass: nothing yet
        let retry = composition.healthRetry?.task
        await composition.resume(in: .inactive)
        await composition.resume(in: .active)
        #expect(retry != nil && composition.healthRetry?.task == retry)
        #expect(await reads.next() == Self.uuid) // the foreground's pass
        try await Self.statisticsWritten(in: stores)

        let saved = try await withDependencies { composition.bind(&$0) } operation: {
            @Dependency(\.workoutHealthRepository) var repository
            return try await repository.health(of: watchWorkout.workoutID)
        }
        #expect(saved == WorkoutHealth(Self.record))
        #expect(await health.reads.count == 2)
        #expect(await health.authorizationRequests == 0)
        await Self.stop(composition)
    }

    @Test("A record that arrives with its HealthKit UUID is read at once, with no return to the foreground")
    func arrival_fillsInTheStatistics() async throws {
        let harness = Harness()
        defer { harness.remove() }
        let health = ScriptedHealthRecords(fallback: .success(Self.record))
        let network = FakeCompanionNetwork()
        let composition = harness.composition(healthStore: health, companionTransport: network.phone)
        composition.boot()
        await composition.resume(in: .active)
        var reads = health.readUUIDs.makeAsyncIterator()

        let watchWorkout = Self.watchRecord(healthKitUUID: Self.uuid)
        try await network.watch.enqueue(watchWorkout)
        #expect(await reads.next() == Self.uuid)
        let stores = try #require(composition.stores)
        try await Self.statisticsWritten(in: stores)
        #expect(try await stores.workouts.health(of: watchWorkout.workoutID) == WorkoutHealth(Self.record))
        await Self.stop(composition)
    }

    @Test("Without a companion transport (a UI test's app) or a health store, no retry runs")
    func noTransportOrHealthStore_runsNoRetry() async {
        let harness = Harness()
        let other = Harness("noTransportOrHealthStore_runsNoRetry_noHealth")
        defer {
            harness.remove()
            other.remove()
        }
        let noTransport = harness.composition(healthStore: ScriptedHealthRecords())
        noTransport.boot()
        await noTransport.resume(in: .active)
        #expect(noTransport.healthRetry == nil)

        let network = FakeCompanionNetwork()
        let noHealth = other.composition(companionTransport: network.phone)
        noHealth.boot()
        await noHealth.resume(in: .active)
        #expect(noHealth.healthRetry == nil)
        await Self.stop(noHealth)
    }
}
