import Foundation
import LedgerDomain

/// The phone's archive (F19 S6a; plan Q6/7): its own log of an ended workout the watch took part in, kept in
/// `finished_log` so that the watch's record of the same workout, which may come days later, is merged with it
/// rather than replacing what the phone logged (`WorkoutPullback`).
extension LocalWorkoutSessionActor {
    /// Archives the log of `ended` and returns the workout to save, before its save drops the log:
    /// - with no companion store, or when no other device took part (`hasWatchParticipant(_:)`) and the host does
    ///   not archive every workout (the watch's outbox does, F19 S7b), nothing is archived and `ended` is saved, as
    ///   before F19;
    /// - otherwise the stored row becomes the union of this log and the row's (`WorkoutReconciler.merge`). A row
    ///   the watch's record made keeps its device and HealthKit UUID, so its acknowledgement stands; without one
    ///   the row is the phone's own. When the watch's record came first, the workout saved is what the union
    ///   resolves to (rulings R1, R2), so the save keeps the watch's sets too.
    ///
    /// A row that cannot be merged (`MergeError`) is left as it is and `ended` is saved. A store that fails
    /// throws: the log is kept, and the end is retried as any failed save is.
    func archived(_ ended: WorkoutState) async throws -> WorkoutState {
        guard let companion else {
            return ended
        }
        if !archivesEveryWorkout, await !hasWatchParticipant(ended.id) {
            return ended
        }
        let own = try await events.envelopes(for: ended.id)
        let stored = try await companion.unacknowledgedLogs().first { $0.record.workoutID == ended.id }?.record
        let merged: [EventEnvelope]
        do {
            merged = try WorkoutReconciler.merge(local: own, remote: stored?.log ?? [])
        } catch {
            logger.error("Log \(ended.id.rawValue, privacy: .public) not archived: \(String(describing: error))")
            return ended
        }
        var record = stored ?? FinishedWorkoutRecord(
            workoutID: ended.id,
            log: [],
            healthKitUUID: nil,
            finishedAt: ended.endedAt ?? now(),
            device: device
        )
        record.log = merged
        try await companion.saveFinishedLog(record, createdAt: now())
        guard stored != nil, let joined = WorkoutReconciler.resolve(merged), joined.phase != .live else {
            return ended
        }
        return joined
    }
}
