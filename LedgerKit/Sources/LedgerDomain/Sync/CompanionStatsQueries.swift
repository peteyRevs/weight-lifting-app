import Foundation

/// The watch's `StatsQueries` (F19 S7a, criterion 4): `base`'s, with each "Last" line the newer of the watch's own
/// and the one the phone sent in its program file (`LastPerformance.newer(own:cached:)`), which `companion` caches.
/// A workout the watch starts so prefills from the phone's history too. Every other query is `base`'s alone.
public struct CompanionStatsQueries: StatsQueries {
    public let base: any StatsQueries
    public let companion: any CompanionStore

    public init(base: any StatsQueries, companion: any CompanionStore) {
        self.base = base
        self.companion = companion
    }

    public func lastPerformance(exerciseID: ExerciseID) async throws -> LastPerformance? {
        try await LastPerformance.newer(
            own: base.lastPerformance(exerciseID: exerciseID),
            cached: companion.lastPerformance()[exerciseID]
        )
    }

    public func bestSet(exerciseID: ExerciseID) async throws -> (weight: Weight, reps: Reps)? {
        try await base.bestSet(exerciseID: exerciseID)
    }

    public func bestSets() async throws -> [ExerciseID: BestSet] {
        try await base.bestSets()
    }

    public func bestE1RM(exerciseID: ExerciseID) async throws -> Weight? {
        try await base.bestE1RM(exerciseID: exerciseID)
    }

    public func e1RMByWeek(
        exerciseID: ExerciseID, lastWeeks: Int, calendar: WeekCalendar
    ) async throws -> [WeekKey: Weight] {
        try await base.e1RMByWeek(exerciseID: exerciseID, lastWeeks: lastWeeks, calendar: calendar)
    }

    public func weeklyVolume(in range: Range<Date>) async throws -> Volume {
        try await base.weeklyVolume(in: range)
    }

    public func sessionsCompleted(in range: Range<Date>) async throws -> Int {
        try await base.sessionsCompleted(in: range)
    }

    public func sessionCount(exerciseID: ExerciseID) async throws -> Int {
        try await base.sessionCount(exerciseID: exerciseID)
    }

    public func personalRecords(exerciseID: ExerciseID) async throws -> [PersonalRecord] {
        try await base.personalRecords(exerciseID: exerciseID)
    }

    public func bests(
        before workout: WorkoutState, for exerciseIDs: Set<ExerciseID>
    ) async throws -> PersonalRecords.Bests {
        try await base.bests(before: workout, for: exerciseIDs)
    }

    public func recentlyLogged(limit: Int) async throws -> [ExerciseID] {
        try await base.recentlyLogged(limit: limit)
    }

    public func exerciseSessions(exerciseID: ExerciseID) async throws -> [ExerciseSession] {
        try await base.exerciseSessions(exerciseID: exerciseID)
    }

    public func observeExerciseSessions(exerciseID: ExerciseID) -> AsyncStream<[ExerciseSession]> {
        base.observeExerciseSessions(exerciseID: exerciseID)
    }

    public func observeLibraryStats(recentLimit: Int) -> AsyncStream<LibraryStats> {
        base.observeLibraryStats(recentLimit: recentLimit)
    }
}
