import Dependencies
import LedgerDependencies
import LedgerDomain
import LedgerTestSupport
import Testing

/// What a `#Preview` reads (F07 criterion 8's data half): every key's `previewValue` is a fake, the stores seeded
/// with the bundled catalog, the spec's seed program and its history up to `Fixtures.now`.
@Suite("Preview values")
struct PreviewValueTests {
    @Test("In a preview the stores hold the catalog, the seed program, its history and the default settings")
    func previewStores_areSeeded() async throws {
        try await withDependencies {
            $0.context = .preview
        } operation: {
            @Dependency(\.exerciseRepository) var exercises
            @Dependency(\.programRepository) var programs
            @Dependency(\.workoutRepository) var workouts
            @Dependency(\.statsQueries) var stats
            @Dependency(\.settingsRepository) var settings
            @Dependency(\.workoutEventStore) var events
            let (catalog, program, history) = try (
                ExerciseCatalog.seed(),
                Fixtures.seedProgram(),
                Fixtures.history(weeks: 8)
            )
            #expect(try await exercises.all().count == catalog.count)
            #expect(try await programs.active() == program)
            #expect(try await workouts.recent(limit: 100) == history.reversed())
            #expect(try await stats.sessionCount(exerciseID: Fixtures.CatalogID.benchPress) == 8)
            #expect(try await settings.load() == Fixtures.settingsLb)
            #expect(try await events.uncompactedWorkoutIDs().isEmpty)
        }
    }

    @Test("In a preview the device directory is in memory and knows no watch (F19 S9)")
    func previewDeviceDirectory_knowsNoWatch() async throws {
        try await withDependencies {
            $0.context = .preview
        } operation: {
            @Dependency(\.deviceDirectory) var devices
            let watches = try await devices.watches()
            #expect(devices is InMemoryDeviceDirectory)
            #expect(watches.isEmpty)
        }
    }

    @Test("In a preview the workouts' Health statistics are in memory: none stored, none pending (F19 S6b)")
    func previewWorkoutHealth_isEmpty() async throws {
        try await withDependencies {
            $0.context = .preview
        } operation: {
            @Dependency(\.workoutHealthRepository) var health
            let pending = try await health.pendingHealth()
            let stored = try await health.health(of: Fixtures.sessionID)
            #expect(health is InMemoryWorkoutRepository)
            #expect(pending.isEmpty)
            #expect(stored == nil)
        }
    }

    @Test("In a preview the data reset erases stores of its own, never the ones the screens read (F14 S3)")
    func previewDataReset_erasesItsOwnStores() async throws {
        try await withDependencies {
            $0.context = .preview
        } operation: {
            @Dependency(\.dataReset) var reset
            @Dependency(\.workoutRepository) var workouts
            try await reset.eraseAll(restoring: .default)
            #expect(try await workouts.recent(limit: 100).count == Fixtures.history(weeks: 8).count)
        }
    }

    @Test("In a preview the workout session is a fake with no workout (F10 S1 criterion 6)", .timeLimit(.minutes(1)))
    func previewSession_isAFakeWithNoWorkout() async throws {
        try await withDependencies {
            $0.context = .preview
        } operation: {
            @Dependency(\.workoutSession) var session
            #expect(session is FakeWorkoutSessionClient)
            #expect(try await session.current() == nil)
            var updates = await session.updates().makeAsyncIterator()
            #expect(await updates.next() == WorkoutSessionUpdate(state: nil))
            // It is a working session: a preview can start a workout in it and watch it.
            let workout = try Fixtures.seedSession()
            try await session.start(workout)
            #expect(await updates.next() == WorkoutSessionUpdate(state: workout))
            #expect(try await session.current() == workout)
        }
    }

    @Test("In a preview the live connection is a fake that says solo")
    func previewLiveConnection_isSolo() async {
        let connection = withDependencies {
            $0.context = .preview
        } operation: {
            @Dependency(\.liveConnection) var connection
            return connection
        }
        #expect(connection is FakeLiveConnection)
        var states: [LiveConnectionState] = []
        for await state in await connection.states() {
            states.append(state)
        }
        #expect(states == [.solo])
    }

    @Test("In a preview the device keys are fakes and the device id is the fixtures'")
    func previewDevices_areFakes() {
        withDependencies {
            $0.context = .preview
        } operation: {
            @Dependency(\.healthStore) var health
            @Dependency(\.liveWorkoutTransport) var live
            @Dependency(\.companionTransport) var companion
            @Dependency(\.haptics) var haptics
            @Dependency(\.notifications) var notifications
            @Dependency(\.liveActivities) var activities
            @Dependency(\.deviceID) var deviceID
            #expect(health is FakeHealthStore)
            #expect(live is FakeLiveWorkoutTransport)
            #expect(companion is FakeCompanionTransport)
            #expect(haptics is FakeHaptics)
            #expect(notifications is FakeNotifications)
            #expect(activities is FakeLiveActivities)
            #expect(deviceID == Fixtures.deviceID)
        }
    }
}
