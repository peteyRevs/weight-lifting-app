import Dependencies
import Foundation
import LedgerDependencies
import LedgerDomain
import LedgerFakes
import LedgerSync
import LedgerTestSupport
@testable import LedgerWatchAppKit
import Testing

/// F17 S7b: the watch's composition builds store → transports → host, binds the host, and runs the health events'
/// broadcast and the phone-start rule. WatchConnectivity is the watch side of a `FakeLiveNetwork`; mirroring runs over
/// a `FakeHealthStore`'s channel.
@MainActor
@Suite("Live sync wiring", .timeLimit(.minutes(1)))
struct LiveSyncWiringTests {
    /// A clock whose waits end at once, so the phone-start rule's 5 s pass with no time gone by. It never sleeps.
    struct InstantClock: Clock {
        var now: ContinuousClock.Instant {
            .now
        }

        var minimumResolution: Duration {
            .zero
        }

        func sleep(until _: ContinuousClock.Instant, tolerance _: Duration?) async throws {
            try Task.checkCancellation()
        }
    }

    @Test("F19 S4: once the database is open, companionTransport is the environment's")
    func bind_companionTransport() {
        let harness = Harness()
        defer { harness.remove() }
        let companion = FakeCompanionTransport()
        let composition = harness.composition(companionTransport: companion)
        composition.boot()
        let bound = withDependencies { composition.bind(&$0) } operation: {
            @Dependency(\.companionTransport) var transport
            return transport
        }
        #expect(bound as? FakeCompanionTransport === companion)
    }

    @Test("F19 S7a: resuming starts the program cache once: it reports, and the phone's program becomes the watch's")
    func resume_startsTheProgramCache() async throws {
        let harness = Harness()
        defer { harness.remove() }
        let network = FakeCompanionNetwork()
        let (activations, activated) = AsyncStream<Void>.makeStream()
        let composition = harness.composition(companionTransport: network.watch, companionTriggers: [activations])
        composition.boot()
        await composition.resume(in: .active)
        let cache = composition.companionSync
        await composition.resume(in: .active)
        #expect(cache != nil && composition.companionSync == cache)
        var reports = network.phone.receivedReports.makeAsyncIterator()
        #expect(await reports.next()?.programFileSHA256 == nil)
        activated.yield()
        #expect(await reports.next()?.programFileSHA256 == nil)
        try await network.phone.transfer(.program(Fixtures.seedProgram(), customExercises: [], lastPerformance: [:]))
        #expect(await reports.next()?.programFileSHA256 != nil)
        #expect(try await composition.stores?.programs.active()?.id == Fixtures.programID)
        let stats = withDependencies { composition.bind(&$0) } operation: {
            @Dependency(\.statsQueries) var stats
            return stats
        }
        #expect(stats is CompanionStatsQueries)
        composition.companionSync?.cancel()
        await composition.companionSync?.value
    }

    @Test("Without a companion transport no program cache starts")
    func resume_noCompanionTransport_noCache() async {
        let harness = Harness()
        defer { harness.remove() }
        let composition = harness.booted()
        await composition.resume(in: .active)
        #expect(composition.companionSync == nil)
    }

    @Test("Resuming builds and binds the host and connects it: an own envelope reaches the phone")
    func resume_connectsTheHost() async throws {
        let harness = Harness()
        defer { harness.remove() }
        let network = FakeLiveNetwork(seed: 19)
        let composition = harness.composition(healthStore: FakeHealthStore(), watchConnectivity: network.watch)
        composition.boot()
        await composition.resume(in: .active)
        let session = try #require(composition.session)
        let bound = withDependencies { composition.bind(&$0) } operation: {
            @Dependency(\.workoutSession) var workoutSession
            @Dependency(\.liveConnection) var liveConnection
            return (workoutSession, liveConnection)
        }
        #expect(bound.0 as? LocalWorkoutSessionActor === session)
        #expect(bound.1 as? CompositeTransport === composition.transport)
        var handed = network.watch.handed.makeAsyncIterator()
        try await session.start(EventBuilders.seedSession())
        guard case let .envelopes(envelopes)? = await handed.next() else {
            Issue.record("the watch's started was not sent")
            return
        }
        #expect(envelopes.map(\.seq) == [1])
    }

    @Test("Criterion 8's wiring: the phone asks, its workout does not come within 5 s, the watch starts its own")
    func phoneStartRequest_withNoPhoneWorkout_startsOwn() async {
        let harness = Harness()
        defer { harness.remove() }
        let (started, startedSink) = AsyncStream<Void>.makeStream()
        let health = FakeHealthStore()
        let composition = harness.composition(
            healthStore: health,
            watchConnectivity: FakeLiveWorkoutTransport(),
            syncClock: InstantClock(),
            startOwnWorkout: { startedSink.yield() }
        )
        composition.boot()
        await composition.resume(in: .active)
        health.noteStartRequestedByPhone() // as WatchAppDelegate.handle(_:) reports it
        var starts = started.makeAsyncIterator()
        #expect(await starts.next() != nil)
    }

    @Test("F18 S3: the Health session runs with the live sync, so a workout the host starts starts the session")
    func healthSession_followsTheHost() async throws {
        let harness = Harness()
        defer { harness.remove() }
        let health = FakeHealthStore(authorization: .authorized)
        let composition = harness.composition(healthStore: health, watchConnectivity: FakeLiveWorkoutTransport())
        composition.boot()
        // A reader subscribed before the broadcast runs hears the launch's every event.
        let events = try #require(await composition.healthEvents?.subscribe())
        await composition.resume(in: .active)
        let session = try #require(composition.session)
        let started = try EventBuilders.seedSession()
        try await session.start(started)
        var heard = events.makeAsyncIterator()
        while let event = await heard.next(), event != .running(since: started.startedAt) {}
        #expect(await health.activeSession?.workoutID == started.id)
        try await session.discard(endedAt: started.startedAt.addingTimeInterval(60))
        while let event = await heard.next(), event != .ended(Fixtures.now) {}
        #expect(await health.discarded)
        #expect(await health.activeSession == nil)
    }

    @Test("Without a WatchConnectivity channel the host is still built and bound, and nothing is connected")
    func noChannel_hostOnly() async {
        let harness = Harness()
        defer { harness.remove() }
        let composition = harness.composition(healthStore: FakeHealthStore())
        composition.boot()
        await composition.resume(in: .active)
        #expect(composition.session != nil)
        #expect(composition.transport == nil)
    }
}

extension LiveSyncWiringTests {
    /// F18 S2b, as the phone's composition binds its own (F10 S6): `withDependencies` starts from the live values, as
    /// the app does, so a composition that left the key unbound would hand back the stub and fail this test.
    @Test("With the database open the composition binds the watch's haptics; before that it binds nothing")
    func boot_bindsTheWatchHaptics() async {
        let harness = Harness()
        defer { harness.remove() }
        func bound(by composition: WatchComposition) -> any HapticsClient {
            withDependencies {
                $0.context = .live
                composition.bind(&$0)
            } operation: {
                @Dependency(\.haptics) var haptics
                return haptics
            }
        }
        let composition = harness.composition()
        #expect(!(bound(by: composition) is WatchHaptics))
        composition.boot()
        let haptics = bound(by: composition)
        #expect(haptics is WatchHaptics)
        // Each haptic is played, or passed over, without a trap, on a simulator that has no Taptic Engine.
        for haptic in Haptic.allCases {
            await haptics.play(haptic)
        }
    }
}

extension LiveSyncWiringTests {
    @Test("F19 S7b: a workout finished on the watch goes to the phone with its Health UUID, and again at an activation")
    func resume_startsTheOutbox() async throws {
        let harness = Harness()
        defer { harness.remove() }
        let network = FakeCompanionNetwork()
        let (activations, activated) = AsyncStream<Void>.makeStream()
        let composition = harness.composition(
            healthStore: FakeHealthStore(authorization: .authorized), watchConnectivity: FakeLiveWorkoutTransport(),
            companionTransport: network.watch, companionTriggers: [activations]
        )
        composition.boot()
        await composition.resume(in: .active)
        let session = try #require(composition.session)
        var records = network.phone.receivedRecords.makeAsyncIterator()
        let workout = try EventBuilders.seedSession()
        try await session.start(workout)
        _ = try await session.finish(endedAt: workout.startedAt.addingTimeInterval(60))
        let sent = await records.next()
        #expect(sent?.workoutID == workout.id && sent?.healthKitUUID == Fixtures.uuid(7001))
        // F19 S8: the watch's own workout_health row is stored before the record is let go.
        let row = try await composition.stores?.workouts.health(of: workout.id)
        #expect(row?.healthKitUUID == Fixtures.uuid(7001))
        activated.yield()
        #expect(await records.next()?.workoutID == workout.id)
        composition.companionSync?.cancel()
        await composition.companionSync?.value
    }
}
