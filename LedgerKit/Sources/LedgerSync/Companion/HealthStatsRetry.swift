import Foundation
import LedgerDomain

/// The phone's HealthKit statistics for the workouts the watch finished (F19 S6b, criterion 9): fills in each one's
/// `workout_health` row once Health has the workout the watch saved.
///
/// The watch's record names the workout's HealthKit UUID, but Health syncs the workout itself to the phone later,
/// so the first read often finds nothing. **Each pass** reads `WorkoutHealthRepository.pendingHealth()` (the live
/// workouts whose finished log names a UUID and that have no statistics yet) and, for each one whose log was
/// stored at most `window` before `now`, reads `HealthStore.workoutRecord(healthKitUUID:)` and saves what it finds.
/// - Nothing found yet: the workout stays pending, for the next pass.
/// - A HealthKit error (not authorized, unavailable) or a save that fails is logged, and the workout stays pending
///   too; the pass goes on with the next one. Nothing is read twice in a pass, and no pass starts another.
/// - Older than `window`: no longer read. The row is not deleted here: the 14-day `pruneArchives` alone deletes.
/// - Sharing is never asked for: this path reads only, and a lifter who has not answered is asked at "Start
///   workout".
///
/// **When.** `run(requests:)` makes one pass at once (the launch), then one after each request; the composition
/// requests on each return to the foreground and after each record `WorkoutPullback` took. Its stream keeps only
/// the newest request, and one loop makes the passes, so a burst costs one or two passes and never two at a time.
/// Nothing waits on a clock.
public actor HealthStatsRetry {
    /// How long after a workout's log is stored its statistics are still looked for.
    public static let window: TimeInterval = 24 * 60 * 60

    private let repository: any WorkoutHealthRepository
    private let health: any HealthStore
    private let now: @Sendable () -> Date
    private let log: @Sendable (String) -> Void

    /// A retry that reads `health` and stores into `repository`, the moment from `now`.
    public init(
        repository: any WorkoutHealthRepository,
        health: any HealthStore,
        now: @escaping @Sendable () -> Date,
        log: @escaping @Sendable (String) -> Void = ProgramPusher.notice
    ) {
        self.repository = repository
        self.health = health
        self.now = now
        self.log = log
    }

    /// One pass now, then one after each of `requests`, until it ends or its task is cancelled.
    public func run(requests: AsyncStream<Void>) async {
        await retry()
        for await _ in requests {
            await retry()
        }
    }

    /// One pass, as the type's documentation says. `run(requests:)`'s loop is its one caller in the app.
    func retry() async {
        let pending: [PendingHealth]
        do {
            pending = try await repository.pendingHealth()
        } catch {
            log("The workouts waiting for Health statistics could not be read: \(error)")
            return
        }
        let cutoff = now().addingTimeInterval(-Self.window)
        for workout in pending where workout.createdAt >= cutoff {
            await fill(workout)
        }
    }

    private func fill(_ workout: PendingHealth) async {
        let id = workout.workoutID.rawValue
        do {
            guard let record = try await health.workoutRecord(healthKitUUID: workout.healthKitUUID) else {
                return
            }
            try await repository.saveHealth(WorkoutHealth(record), of: workout.workoutID)
        } catch {
            log("Health statistics of \(id) were not filled in: \(error); still waiting")
        }
    }
}
