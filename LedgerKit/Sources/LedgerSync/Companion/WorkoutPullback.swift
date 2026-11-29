import Foundation
import LedgerDomain
import os

/// The phone's half of F19's workout pull-back (S6a; criteria 5, 6, 7): takes in each workout the watch finished,
/// whether its record came as user info or as a `CompanionFile.workoutLog`, into the phone's history.
///
/// **Each record**, in the order it arrives (`take(_:)`):
/// 1. The watch it names is recorded as the paired device (`recordPeer`), so the workout's origin names a known kind.
/// 2. Its log is merged with the row `finished_log` holds for the workout (`WorkoutReconciler.merge`): the phone's
///    own archive (`LocalWorkoutSessionActor.archived(_:)`), or an earlier copy of the record.
/// 3. The union is stored, as the phone's own archive, *before* anything is saved to history, so what arrived is
///    durable however the save ends. The phone's own row acknowledges nothing.
/// 4. What the union resolves to (`WorkoutReconciler.resolve`, rulings R1 and R2) is saved, when it is finished,
///    with its misses on the program as stored now (`MissTracking`), as the host's save does. The save is an
///    upsert: a workout the phone already saved is saved again with both devices' sets. It drops no log: a log
///    in the phone's event store belongs to the session host.
/// 5. Only then is the row stored as the watch's record: the row is what the phone acknowledges
///    (`CompanionContext.acknowledgedWorkoutIDs` lists the rows whose device is not the phone), so the watch,
///    which compacts what is acknowledged, never lets go of a workout History does not hold. The row is merged
///    with what is stored by then, so a log the host archived meanwhile stays. Nothing here deletes a row: the
///    14-day `pruneArchives` alone does, after S6b's HealthKit retry has had its time.
/// 6. `taken` is called, which marks `ProgramPusher` for the pass that sends the acknowledgement: a record that
///    saves nothing (a discard, a copy, a workout History already holds) changes no history to mark it.
///
/// **Nothing is taken twice.** A record whose log adds nothing to the watch's row is not saved again, so a copy
/// delivered again neither saves again nor undoes an edit made in History since; a HealthKit UUID the row lacks is
/// stored. A row still the phone's (its save failed) is no such copy: the record is saved again. A workout History
/// holds with no row to merge with (its archive pruned, or the phone never learned the watch took part) keeps
/// History's version: the record is stored and acknowledged, but cannot be told from a subset of what the phone
/// saved.
///
/// **Failures drop the record, never what is stored.** A record of another workout's envelopes or one that
/// conflicts with the row (`MergeError`) is logged and dropped, and the stored workout and row stay as they were.
/// A save that fails leaves the union stored as the phone's own archive, which acknowledges nothing, so the
/// watch sends the record again (its outbox resends every unacknowledged record at each launch and activation)
/// and this retries the save. Nothing waits or loops: each arrival is one pass.
public actor WorkoutPullback {
    /// What a record is taken into.
    public struct Stores: Sendable {
        public var workouts: any WorkoutRepository
        public var programs: any ProgramRepository
        public var companion: any CompanionStore

        public init(workouts: any WorkoutRepository, programs: any ProgramRepository, companion: any CompanionStore) {
            self.workouts = workouts
            self.programs = programs
            self.companion = companion
        }
    }

    private let stores: Stores
    private let transport: any CompanionTransport
    private let device: DeviceID
    private let recordPeer: @Sendable (DeviceID) async throws -> Void
    private let now: @Sendable () -> Date
    private let taken: @Sendable () -> Void
    private let log: @Sendable (String) -> Void

    /// A pull-back into `stores` of what `transport` receives, for the phone `device`. `recordPeer` stores the
    /// watch a record names (`LocalDevice.recordPeer` in the app); `taken` is called after each record taken, saved
    /// or not (one of the pusher's triggers in the app).
    public init(
        stores: Stores,
        transport: any CompanionTransport,
        device: DeviceID,
        recordPeer: @escaping @Sendable (DeviceID) async throws -> Void,
        now: @escaping @Sendable () -> Date,
        taken: @escaping @Sendable () -> Void = {},
        log: @escaping @Sendable (String) -> Void = ProgramPusher.notice
    ) {
        self.stores = stores
        self.transport = transport
        self.device = device
        self.recordPeer = recordPeer
        self.now = now
        self.taken = taken
        self.log = log
    }

    /// Takes every record and every workout file that arrives, until its task is cancelled. Of the files, only
    /// `.workoutLog` is the phone's to take.
    public func run() async {
        let records = transport.receivedRecords
        let files = transport.receivedFiles
        await withDiscardingTaskGroup { group in
            group.addTask {
                for await record in records {
                    await self.take(record)
                }
            }
            group.addTask {
                for await file in files {
                    if case let .workoutLog(record) = file {
                        await self.take(record)
                    }
                }
            }
        }
    }

    /// One record, as the type's documentation says. Logs and returns on every failure.
    func take(_ record: FinishedWorkoutRecord) async {
        let workout = record.workoutID
        do {
            guard record.device != device else {
                log("A record of \(workout.rawValue) names this phone as its watch; dropped")
                return
            }
            if let stray = record.log.first(where: { $0.workoutID != workout }) {
                let both = [workout, stray.workoutID].sorted { $0.rawValue < $1.rawValue }
                throw WorkoutReconciler.MergeError.mixedWorkouts(both)
            }
            try await merge(record)
            taken()
        } catch let error as WorkoutReconciler.MergeError {
            log("The watch's record of \(workout.rawValue) was dropped: \(error)")
        } catch {
            log("The watch's record of \(workout.rawValue) was not taken: \(error)")
        }
    }

    private func merge(_ record: FinishedWorkoutRecord) async throws {
        try await recordPeer(record.device)
        let stored = try await row(of: record.workoutID)
        var kept = record
        kept.log = try WorkoutReconciler.merge(local: stored?.log ?? [], remote: record.log)
        kept.healthKitUUID = record.healthKitUUID ?? stored?.healthKitUUID
        if let stored, stored.device == record.device, stored.log == kept.log {
            if stored.healthKitUUID != kept.healthKitUUID {
                try await stores.companion.saveFinishedLog(kept, createdAt: now())
            }
            return
        }
        if stored == nil, try await stores.workouts.workout(id: record.workoutID) != nil {
            log("History already holds \(record.workoutID.rawValue), with no log to merge the watch's with; kept")
            try await stores.companion.saveFinishedLog(kept, createdAt: now())
            return
        }
        var archive = kept
        archive.device = device
        try await stores.companion.saveFinishedLog(archive, createdAt: now())
        try await save(kept.log)
        try await storeForAcknowledgement(kept)
    }

    /// Stores `record` as the watch's, merged with the row as it is now: the host may have archived its log since.
    private func storeForAcknowledgement(_ record: FinishedWorkoutRecord) async throws {
        let current = try await row(of: record.workoutID)
        var kept = record
        kept.log = try WorkoutReconciler.merge(local: current?.log ?? [], remote: record.log)
        kept.healthKitUUID = record.healthKitUUID ?? current?.healthKitUUID
        try await stores.companion.saveFinishedLog(kept, createdAt: now())
    }

    private func row(of workout: WorkoutID) async throws -> FinishedWorkoutRecord? {
        try await stores.companion.unacknowledgedLogs().first { $0.record.workoutID == workout }?.record
    }

    /// Saves what `log` resolves to, when it is finished, with its misses.
    private func save(_ log: [EventEnvelope]) async throws {
        guard let resolved = WorkoutReconciler.resolve(log), resolved.phase == .finished else {
            self.log("A record resolves to no finished workout; nothing saved")
            return
        }
        let program = resolved.source == nil ? nil : try await stores.programs.active()
        let slots = MissTracking.slotUpdates(for: resolved, in: program)
        _ = try await stores.workouts.materialize(resolved, slotUpdates: slots, droppingLog: false)
    }
}
