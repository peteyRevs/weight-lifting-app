import Foundation
import GRDB
@testable import LedgerAppKit
import LedgerDomain
import LedgerFakes
import LedgerTestSupport
import Testing

/// F19 S6a: the phone's composition runs the workout pull-back beside the program pusher, over the open database.
@MainActor
@Suite("Workout pull-back wiring", .timeLimit(.minutes(1)))
struct WorkoutPullbackWiringTests {
    @Test("Resuming starts the pull-back once: a watch's record is saved, its watch recorded, and acknowledged")
    func resume_startsTheWorkoutPullback() async throws {
        let harness = Harness()
        defer { harness.remove() }
        let network = FakeCompanionNetwork()
        let composition = harness.composition(companionTransport: network.phone)
        composition.boot()
        await composition.resume(in: .active)
        let pullback = composition.workoutPullback
        await composition.resume(in: .active)
        #expect(pullback != nil && composition.workoutPullback == pullback)

        let watch = EventBuilders.watch
        let session = EventBuilders.seedSession()
        let end = session.startedAt.addingTimeInterval(600)
        let record = FinishedWorkoutRecord(
            workoutID: session.id,
            log: [
                EventBuilders.envelope(.started(session), device: watch, seq: 1, at: session.startedAt),
                EventBuilders.envelope(.finished(endedAt: end), device: watch, seq: 2, at: end)
            ],
            healthKitUUID: nil,
            finishedAt: end,
            device: watch
        )
        var contexts = network.watch.receivedContext.makeAsyncIterator()
        try await network.watch.enqueue(record)
        while let context = await contexts.next(), !context.acknowledgedWorkoutIDs.contains(session.id) {}

        let stores = try #require(composition.stores)
        #expect(try await stores.workouts.workout(id: session.id)?.phase == .finished)
        let kinds = try await stores.queue
            .read { try String.fetchAll($0, sql: "SELECT kind FROM device ORDER BY kind") }
        #expect(kinds == ["phone", "watch"])
        for task in [composition.programPusher, composition.workoutPullback] {
            task?.cancel()
            await task?.value
        }
    }

    @Test("A watch's discard, which saves nothing to History, is still acknowledged: the pull-back marks the pusher")
    func discard_isAcknowledged() async throws {
        let harness = Harness()
        defer { harness.remove() }
        let network = FakeCompanionNetwork()
        let composition = harness.composition(companionTransport: network.phone)
        composition.boot()
        await composition.resume(in: .active)

        let watch = EventBuilders.watch
        let session = EventBuilders.seedSession()
        let end = session.startedAt.addingTimeInterval(60)
        let record = FinishedWorkoutRecord(
            workoutID: session.id,
            log: [
                EventBuilders.envelope(.started(session), device: watch, seq: 1, at: session.startedAt),
                EventBuilders.envelope(.discarded(endedAt: end), device: watch, seq: 2, at: end)
            ],
            healthKitUUID: nil,
            finishedAt: end,
            device: watch
        )
        var contexts = network.watch.receivedContext.makeAsyncIterator()
        try await network.watch.enqueue(record)
        while let context = await contexts.next(), !context.acknowledgedWorkoutIDs.contains(session.id) {}

        let stores = try #require(composition.stores)
        #expect(try await stores.workouts.workout(id: session.id) == nil)
        for task in [composition.programPusher, composition.workoutPullback] {
            task?.cancel()
            await task?.value
        }
    }
}
