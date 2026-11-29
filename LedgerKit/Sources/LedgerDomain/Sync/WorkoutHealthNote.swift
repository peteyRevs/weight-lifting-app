import Foundation

/// What the watch's Health session tells the finished-workout outbox (F19 S7b, plan Q11): a workout's record waits
/// for its Health outcome, so the phone learns its HealthKit UUID with the record, which it never takes twice.
public enum WorkoutHealthNote: Hashable, Sendable {
    /// The session follows `workout`, live: the outcome of its end will come.
    case following(WorkoutID)
    /// `workout` ended and Health is done with it: saved as `healthKitUUID`, or nil (discarded, declined, taken over,
    /// failed, or no session ran).
    case settled(WorkoutID, healthKitUUID: UUID?)
}
