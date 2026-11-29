import Foundation
import LedgerDomain

/// `FakeHealthStore` whose `workoutRecord(healthKitUUID:)` answers from a script, one answer per read in order, then
/// `fallback` (F19 S6b's Health retry). Each read is noted, in `reads` and on `readUUIDs` as it begins; a read can be
/// held until the test releases it (`holdsReads`). Every other call is the fake's, and `requestAuthorization`
/// calls are counted.
public actor ScriptedHealthRecords: HealthStore {
    public typealias Answer = Result<HealthWorkoutRecord?, HealthError>

    public let fake: FakeHealthStore
    /// The UUID of each read, as it begins.
    public nonisolated let readUUIDs: AsyncStream<UUID>
    public private(set) var reads: [UUID] = []
    public private(set) var authorizationRequests = 0
    private var script: [Answer]
    private let fallback: Answer
    private var held: Int
    private var release: CheckedContinuation<Void, Never>?
    private let report: AsyncStream<UUID>.Continuation

    /// `holdsReads` reads, from the first, wait for `releaseRead()` before they answer.
    public init(
        _ script: [Answer] = [],
        fallback: Answer = .success(nil),
        holdsReads: Int = 0,
        fake: FakeHealthStore = FakeHealthStore()
    ) {
        self.script = script
        self.fallback = fallback
        held = holdsReads
        self.fake = fake
        (readUUIDs, report) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    /// Lets the held read answer.
    public func releaseRead() {
        release.take()?.resume()
    }

    /// A record of `uuid` with heart rate and energy.
    public static func record(_ uuid: UUID, average: Int = 128, at start: Date = Fixtures.now) -> HealthWorkoutRecord {
        HealthWorkoutRecord(
            healthKitUUID: uuid,
            start: start,
            end: start.addingTimeInterval(3000),
            avgHeartRate: average,
            maxHeartRate: average + 40,
            activeEnergyKcal: 310
        )
    }

    public func workoutRecord(healthKitUUID: UUID) async throws -> HealthWorkoutRecord? {
        reads.append(healthKitUUID)
        report.yield(healthKitUUID)
        let answer = script.isEmpty ? fallback : script.removeFirst()
        if held > 0 {
            held -= 1
            await withCheckedContinuation { release = $0 }
        }
        return try answer.get()
    }

    public func authorization() async -> HealthAuthorization {
        await fake.authorization()
    }

    public func requestAuthorization() async throws -> HealthAuthorization {
        authorizationRequests += 1
        return try await fake.requestAuthorization()
    }

    public nonisolated var events: AsyncStream<HealthSessionEvent> {
        fake.events
    }

    public nonisolated var remoteChannel: any RemoteSessionChannel {
        fake.remoteChannel
    }

    public func startSession(workoutID: WorkoutID, at start: Date) async throws {
        try await fake.startSession(workoutID: workoutID, at: start)
    }

    public func heartRate() async -> AsyncStream<HeartRateSample> {
        await fake.heartRate()
    }

    public func endSession(metadata: HealthWorkoutMetadata, at end: Date) async throws -> HealthWorkoutRecord {
        try await fake.endSession(metadata: metadata, at: end)
    }

    public func discardSession() async throws {
        try await fake.discardSession()
    }

    public func recoverActiveSession() async throws -> Bool {
        await fake.recoverActiveSession()
    }

    public nonisolated func noteStartRequestedByPhone() {
        fake.noteStartRequestedByPhone()
    }

    public func requestWatchStart() async throws {
        try await fake.requestWatchStart()
    }

    public func saveWorkout(
        metadata: HealthWorkoutMetadata,
        start: Date,
        end: Date
    ) async throws -> HealthWorkoutRecord {
        try await fake.saveWorkout(metadata: metadata, start: start, end: end)
    }
}
