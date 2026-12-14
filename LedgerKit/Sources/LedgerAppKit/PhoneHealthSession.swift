import Foundation
import LedgerDependencies
import LedgerDomain

/// The phone's workout session with its Health calls (F20 S2): the host's own client, but for two things.
///
/// - **`start`** asks for Health sharing first, when it is not yet answered and this run has not asked: the one
///   sheet, at the first "Start workout", for both devices (`HealthStore.requestAuthorization()`). The lifter's
///   answer, or a request that fails, never stops the start: a failure is logged and the workout starts.
/// - **`finish`** answers as the host does, then saves the finished workout to Health in a task of its own, so
///   the receipt never waits on HealthKit. `saveWorkout` refuses a workout a watch took part in
///   (`watchSavesThisWorkout`, the watch writes it) and one the lifter did not share (`notAuthorized`); neither
///   is a failure. Saved, its record is stored as the workout's `workout_health` row, as the watch stores its own.
///   Any other error is logged: the workout stays in History, and is missing from Health.
///
/// Every other call is the host's. Bound over the host when the app has a health store (`AppComposition.bind`).
actor PhoneHealthSession: WorkoutSessionClient {
    private let base: any WorkoutSessionClient
    private let health: any HealthStore
    private let programs: any ProgramRepository
    private let records: any WorkoutHealthRepository
    private let logger: LedgerLogger
    private var hasAskedForSharing = false
    /// The newest save to Health, for tests to wait on (`savesSettled()`).
    private var saving: Task<Void, Never>?

    init(
        base: any WorkoutSessionClient,
        health: any HealthStore,
        programs: any ProgramRepository,
        records: any WorkoutHealthRepository,
        logger: LedgerLogger = LedgerLogger(category: "health")
    ) {
        self.base = base
        self.health = health
        self.programs = programs
        self.records = records
        self.logger = logger
    }

    func updates() async -> AsyncStream<WorkoutSessionUpdate> {
        await base.updates()
    }

    func current() async throws -> WorkoutState? {
        try await base.current()
    }

    func start(_ initial: WorkoutState) async throws {
        await askForSharingOnce()
        try await base.start(initial)
    }

    func apply(_ event: WorkoutEvent) async throws -> WorkoutState {
        try await base.apply(event)
    }

    func finish(endedAt: Date) async throws -> WorkoutState {
        let ended = try await base.finish(endedAt: endedAt)
        if ended.phase == .finished {
            let previous = saving
            saving = Task {
                await previous?.value
                await self.save(ended)
            }
        }
        return ended
    }

    func discard(endedAt: Date) async throws {
        try await base.discard(endedAt: endedAt)
    }

    /// Returns once every save to Health this session began has ended.
    func savesSettled() async {
        await saving?.value
    }

    private func askForSharingOnce() async {
        guard !hasAskedForSharing, await health.authorization() == .notDetermined else {
            return
        }
        hasAskedForSharing = true
        do {
            _ = try await health.requestAuthorization()
        } catch {
            logger.log.error("Health sharing was not asked for: \(String(describing: error), privacy: .public)")
        }
    }

    private func save(_ workout: WorkoutState) async {
        let program = try? await programs.active()
        let metadata = HealthWorkoutMetadata(workout, activeProgram: program)
        let record: HealthWorkoutRecord
        do {
            record = try await health.saveWorkout(
                metadata: metadata,
                start: workout.startedAt,
                end: workout.endedAt ?? workout.startedAt
            )
        } catch HealthError.watchSavesThisWorkout {
            return
        } catch HealthError.notAuthorized {
            logger.log.notice("Workout not saved to Health: sharing is off")
            return
        } catch {
            logger.log.error("Workout not saved to Health: \(String(describing: error), privacy: .public)")
            return
        }
        do {
            try await records.saveHealth(WorkoutHealth(record), of: workout.id)
        } catch {
            let reason = String(describing: error)
            logger.log.error("The workout's Health record was not stored: \(reason, privacy: .public)")
        }
    }
}
