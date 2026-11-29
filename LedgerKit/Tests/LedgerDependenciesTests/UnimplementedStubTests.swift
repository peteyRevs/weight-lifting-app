import Foundation
@testable import LedgerDependencies
import LedgerDomain
import LedgerTestSupport
import Testing

/// The live values the composition root has not bound yet: each store stub throws
/// `LedgerDependencyError.unimplemented` naming its key from every method, and its `observe…()` ends at once.
@Suite("Unimplemented stubs")
struct UnimplementedStubTests {
    /// Every call `calls` makes throws `unimplemented(key:)`.
    static func expectUnimplemented(
        _ key: String,
        _ calls: [@Sendable () async throws -> Void],
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        for call in calls {
            await #expect(throws: LedgerDependencyError.unimplemented(key: key), sourceLocation: sourceLocation) {
                try await call()
            }
        }
    }

    static func isEmpty(_ stream: AsyncStream<some Any>) async -> Bool {
        var iterator = stream.makeAsyncIterator()
        return await iterator.next() == nil
    }

    static let workout = WorkoutID(Fixtures.uuid(1))

    @Test("The exercise repository's stub throws from every method; observeAll ends at once")
    func exerciseRepository() async {
        let stub = ExerciseRepositoryKey.liveValue
        await Self.expectUnimplemented("exerciseRepository", [
            { _ = try await stub.all() },
            { _ = try await stub.exercise(id: Fixtures.CatalogID.benchPress) },
            { _ = try await stub.search("", equipment: nil, muscle: nil) },
            { try await stub.save(Fixtures.benchPress) },
            { try await stub.seedIfNeeded([], version: 1) }
        ])
        #expect(await Self.isEmpty(stub.observeAll()))
    }

    @Test("The program repository's stub throws from every method; observeActive ends at once")
    func programRepository() async {
        let stub = ProgramRepositoryKey.liveValue
        await Self.expectUnimplemented("programRepository", [
            { _ = try await stub.active() },
            { try await stub.save(Fixtures.seedProgram()) },
            { _ = try await stub.update(Fixtures.programID) { $0 } },
            { try await stub.setActive(Fixtures.programID) },
            { try await stub.delete(Fixtures.programID) }
        ])
        #expect(await Self.isEmpty(stub.observeActive()))
    }

    @Test("The workout repository's stub throws from every method; observeRecent ends at once")
    func workoutRepository() async throws {
        let stub = WorkoutRepositoryKey.liveValue
        let session = try Fixtures.seedSession()
        await Self.expectUnimplemented("workoutRepository", [
            { try await stub.materialize(session, slotUpdates: []) },
            { _ = try await stub.workout(id: Self.workout) },
            { _ = try await stub.recent(limit: 1) },
            { _ = try await stub.workouts(in: .distantPast ..< .distantFuture) },
            { try await stub.updateSets(workoutExerciseID: session.exercises[0].id, sets: []) },
            { try await stub.updateSets([:], of: session.id) },
            { try await stub.delete(id: Self.workout) },
            { _ = try await stub.historyEntries() }
        ])
        #expect(await Self.isEmpty(stub.observeRecent(limit: 1)))
        #expect(await Self.isEmpty(stub.observeHistoryEntries()))
        #expect(await Self.isEmpty(stub.observeWorkout(id: Self.workout)))
    }

    @Test("The settings repository's stub throws from every method; observe ends at once")
    func settingsRepository() async {
        let stub = SettingsRepositoryKey.liveValue
        await Self.expectUnimplemented("settingsRepository", [
            { _ = try await stub.load() },
            { try await stub.save(.default) },
            { try await stub.seedIfAbsent(.default) }
        ])
        #expect(await Self.isEmpty(stub.observe()))
    }

    @Test("The data reset's stub throws (F14 S3)")
    func dataReset() async {
        let stub = DataResetKey.liveValue
        await Self.expectUnimplemented("dataReset", [
            { try await stub.eraseAll(restoring: .default) }
        ])
    }

    @Test("The event store's stub throws from every method")
    func workoutEventStore() async {
        let stub = WorkoutEventStoreKey.liveValue
        await Self.expectUnimplemented("workoutEventStore", [
            { _ = try await stub.append([]) },
            { _ = try await stub.envelopes(for: Self.workout) },
            { _ = try await stub.unreadableCount(for: Self.workout) },
            { _ = try await stub.highestSeq(for: Self.workout, device: Fixtures.deviceID) },
            { _ = try await stub.uncompactedWorkoutIDs() },
            { _ = try await stub.newestWallClock() },
            { try await stub.compact(workout: Self.workout) }
        ])
    }

    @Test("The stats queries' stub throws from every query; its two observations end at once")
    func statsQueries() async throws {
        let stub = StatsQueriesKey.liveValue
        let bench = Fixtures.CatalogID.benchPress
        let program = try Fixtures.seedProgram()
        let calendar = WeekCalendar(startDate: program.startDate, weekStart: .monday, calendar: Fixtures.calendar)
        let session = try Fixtures.seedSession()
        let all = Date.distantPast ..< Date.distantFuture
        await Self.expectUnimplemented("statsQueries", [
            { _ = try await stub.lastPerformance(exerciseID: bench) },
            { _ = try await stub.bestSet(exerciseID: bench) },
            { _ = try await stub.bestSets() },
            { _ = try await stub.exerciseSessions(exerciseID: bench) },
            { _ = try await stub.bestE1RM(exerciseID: bench) },
            { _ = try await stub.e1RMByWeek(exerciseID: bench, lastWeeks: 8, calendar: calendar) },
            { _ = try await stub.weeklyVolume(in: all) },
            { _ = try await stub.sessionsCompleted(in: all) },
            { _ = try await stub.sessionCount(exerciseID: bench) },
            { _ = try await stub.personalRecords(exerciseID: bench) },
            { _ = try await stub.bests(before: session, for: [bench]) },
            { _ = try await stub.recentlyLogged(limit: 3) }
        ])
        #expect(await Self.isEmpty(stub.observeExerciseSessions(exerciseID: bench)))
        #expect(await Self.isEmpty(stub.observeLibraryStats(recentLimit: 5)))
    }

    @Test(
        "The workout session's stub throws from every method; updates ends at once (F10 S1 criterion 6)",
        .timeLimit(.minutes(1))
    )
    func workoutSession() async throws {
        let stub = WorkoutSessionKey.liveValue
        let session = try Fixtures.seedSession()
        #expect(stub is UnimplementedWorkoutSession)
        await Self.expectUnimplemented("workoutSession", [
            { _ = try await stub.current() },
            { try await stub.start(session) },
            { try await stub.apply(.restSkipped) },
            { _ = try await stub.finish(endedAt: Fixtures.now) },
            { try await stub.discard(endedAt: Fixtures.now) }
        ])
        #expect(await Self.isEmpty(stub.updates()))
    }

    @Test("Until the composition root binds it, the live device id is the nil UUID, which no device row holds")
    func deviceID_liveValue_isTheNilUUID() {
        #expect(DeviceIDKey.liveValue.rawValue == UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)))
    }

    @Test("The device keys' live values are their stubs, and the logger's logs under the app's subsystem")
    func deviceKeys_liveValues() {
        #expect(HealthStoreKey.liveValue is UnimplementedHealthStore)
        #expect(LiveWorkoutTransportKey.liveValue is UnimplementedLiveWorkoutTransport)
        #expect(CompanionTransportKey.liveValue is UnimplementedCompanionTransport)
        #expect(HapticsKey.liveValue is UnimplementedHaptics)
        #expect(NotificationsKey.liveValue is UnimplementedNotifications)
        #expect(LiveActivitiesKey.liveValue is UnimplementedLiveActivities)
        #expect(LoggerKey.liveValue.isEnabled)
        #expect(LedgerLogger.subsystem == "com.petearevalo.Ledger")
    }
}

extension UnimplementedStubTests {
    @Test("The health store's stub throws from every method that can, reads as unavailable, and ends every stream")
    func healthStore() async {
        let stub = HealthStoreKey.liveValue
        let metadata = HealthWorkoutMetadata(
            workoutID: Self.workout, programName: nil, dayName: nil, totalVolume: .zero, doneSets: 0
        )
        await Self.expectUnimplemented("healthStore", [
            { _ = try await stub.requestAuthorization() },
            { try await stub.startSession(workoutID: Self.workout, at: Fixtures.now) },
            { _ = try await stub.endSession(metadata: metadata, at: Fixtures.now) },
            { try await stub.discardSession() },
            { _ = try await stub.recoverActiveSession() },
            { try await stub.requestWatchStart() },
            { _ = try await stub.saveWorkout(metadata: metadata, start: Fixtures.now, end: Fixtures.now) },
            { _ = try await stub.workoutRecord(healthKitUUID: Fixtures.uuid(1)) },
            { try await stub.remoteChannel.send(Data()) }
        ])
        #expect(await stub.authorization() == .unavailable)
        stub.noteStartRequestedByPhone() // logs, and reports nothing: its stream is empty
        #expect(await Self.isEmpty(stub.events))
        #expect(await Self.isEmpty(stub.heartRate()))
        #expect(await Self.isEmpty(stub.remoteChannel.connection))
        #expect(await Self.isEmpty(stub.remoteChannel.incoming))
    }
}

extension UnimplementedStubTests {
    @Test("The live connection's stub ends its stream at once")
    func liveConnection() async {
        #expect(await Self.isEmpty(LiveConnectionKey.liveValue.states()))
    }

    @Test("The live transport's stub throws from send and ends both streams")
    func liveWorkoutTransport() async {
        let stub = LiveWorkoutTransportKey.liveValue
        let frame = WireFrame.handshake(workoutID: Self.workout, contiguousSeq: [:])
        await Self.expectUnimplemented("liveWorkoutTransport", [{ try await stub.send(frame) }])
        #expect(await Self.isEmpty(stub.incoming))
        #expect(await Self.isEmpty(stub.link))
    }

    @Test("The companion transport's stub throws from every send, ends every stream and reads as unpaired")
    func companionTransport() async {
        let stub = CompanionTransportKey.liveValue
        let context = CompanionContext(
            revision: 1, programID: nil, programName: nil, weekIndex: 0, weekCount: 0, isDeload: false,
            nextDay: nil, settings: WatchSettings(Fixtures.settingsLb), acknowledgedWorkoutIDs: []
        )
        let record = FinishedWorkoutRecord(
            workoutID: Self.workout, log: [], healthKitUUID: nil, finishedAt: Fixtures.now, device: Fixtures.deviceID
        )
        await Self.expectUnimplemented("companionTransport", [
            { try await stub.updateContext(context) },
            { try await stub.transfer(.workoutLog(record)) },
            { try await stub.enqueue(record) },
            { try await stub.report(WatchReport(programFileSHA256: nil, contextRevision: nil, id: Fixtures.uuid(1))) }
        ])
        #expect(await Self.isEmpty(stub.receivedContext))
        #expect(await Self.isEmpty(stub.receivedFiles))
        #expect(await Self.isEmpty(stub.receivedRecords))
        #expect(await Self.isEmpty(stub.receivedReports))
        #expect(await stub.isPaired == false)
        #expect(await stub.isWatchAppInstalled == false)
    }
}

/// F19 S6b's key, beside the stores' (the suite's body is at its length limit).
extension UnimplementedStubTests {
    @Test("The workout health repository's stub throws from every method (F19 S6b)")
    func workoutHealthRepository() async {
        let stub = WorkoutHealthRepositoryKey.liveValue
        let health = WorkoutHealth(
            healthKitUUID: Fixtures.uuid(2),
            avgHeartRate: nil,
            maxHeartRate: nil,
            activeEnergyKcal: nil
        )
        await Self.expectUnimplemented("workoutHealthRepository", [
            { try await stub.saveHealth(health, of: Self.workout) },
            { _ = try await stub.health(of: Self.workout) },
            { _ = try await stub.pendingHealth() }
        ])
    }
}

extension UnimplementedStubTests {
    @Test("The device directory's stub throws from its method (F19 S9)")
    func deviceDirectory() async {
        let stub = DeviceDirectoryKey.liveValue
        await Self.expectUnimplemented("deviceDirectory", [
            { _ = try await stub.watches() }
        ])
    }
}
