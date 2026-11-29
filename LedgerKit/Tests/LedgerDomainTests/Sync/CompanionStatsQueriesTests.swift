import Foundation
import LedgerDomain
import LedgerTestSupport
import Testing

/// F19 S7a (criterion 4): the watch's stats read each "Last" line as the newer of its own history's and the phone's
/// cached one, and every other query as its own history's.
@Suite("CompanionStatsQueries", .tags(.domain))
struct CompanionStatsQueriesTests {
    typealias Seed = LedgerFakes.Fixtures

    @Test("The Last line is the newer of the watch's own and the phone's cached one; with neither, none")
    func lastPerformance_newerOfOwnAndCached() async throws {
        let stores = try InMemoryStores(seed: InMemoryStores.Seed(
            catalog: ExerciseCatalog.seed(), programs: [Seed.seedProgram()], workouts: Seed.history(weeks: 1)
        ))
        let stats = CompanionStatsQueries(base: stores.stats, companion: stores.companion)
        let bench = Seed.CatalogID.benchPress
        let own = try #require(try await stores.stats.lastPerformance(exerciseID: bench))
        let newer = LastPerformance(date: own.date.addingTimeInterval(86400), sets: 1, reps: 1, load: own.load)
        let older = LastPerformance(date: own.date.addingTimeInterval(-86400), sets: 2, reps: 2, load: own.load)
        #expect(try await stats.lastPerformance(exerciseID: bench) == own)
        try await stores.companion.replaceLastPerformance([bench: newer])
        #expect(try await stats.lastPerformance(exerciseID: bench) == newer)
        try await stores.companion.replaceLastPerformance([bench: older, Seed.CatalogID.backSquat: older])
        #expect(try await stats.lastPerformance(exerciseID: bench) == own)
        #expect(try await stats.lastPerformance(exerciseID: Seed.CatalogID.backSquat) == older)
        #expect(try await stats.lastPerformance(exerciseID: ExerciseID(EventBuilders.uuid(0xEE))) == nil)
    }

    @Test("Every other query is the watch's own history's")
    func otherQueries_areTheBase() async throws {
        let history = try Seed.history(weeks: 2)
        let stores = try InMemoryStores(seed: InMemoryStores.Seed(
            catalog: ExerciseCatalog.seed(), programs: [Seed.seedProgram()], workouts: history
        ))
        let base = stores.stats
        let stats = CompanionStatsQueries(base: base, companion: stores.companion)
        let bench = Seed.CatalogID.benchPress
        let all = Seed.date(2026, 1, 1) ..< Seed.date(2027, 1, 1)
        let weeks = try WeekCalendar(
            startDate: Seed.seedProgram().startDate,
            weekStart: .monday,
            calendar: Seed.calendar
        )
        let latest = try #require(history.last)
        var same: [String: Bool] = [:]
        same["bestSet"] = try await stats.bestSet(exerciseID: bench)?.weight == base.bestSet(exerciseID: bench)?.weight
        same["bestSets"] = try await stats.bestSets() == base.bestSets()
        same["bestE1RM"] = try await stats.bestE1RM(exerciseID: bench) == base.bestE1RM(exerciseID: bench)
        same["e1RMByWeek"] = try await stats.e1RMByWeek(exerciseID: bench, lastWeeks: 4, calendar: weeks)
            == base.e1RMByWeek(exerciseID: bench, lastWeeks: 4, calendar: weeks)
        same["weeklyVolume"] = try await stats.weeklyVolume(in: all) == base.weeklyVolume(in: all)
        same["sessionsCompleted"] = try await stats.sessionsCompleted(in: all) == base.sessionsCompleted(in: all)
        same["sessionCount"] = try await stats.sessionCount(exerciseID: bench) == base.sessionCount(exerciseID: bench)
        same["personalRecords"] = try await stats.personalRecords(exerciseID: bench)
            == base.personalRecords(exerciseID: bench)
        same["bests"] = try await stats.bests(before: latest, for: [bench]) == base.bests(before: latest, for: [bench])
        same["recentlyLogged"] = try await stats.recentlyLogged(limit: 3) == base.recentlyLogged(limit: 3)
        let sessions = try await base.exerciseSessions(exerciseID: bench)
        same["exerciseSessions"] = try await stats.exerciseSessions(exerciseID: bench) == sessions
        var observed = stats.observeExerciseSessions(exerciseID: bench).makeAsyncIterator()
        same["observeExerciseSessions"] = await observed.next() == sessions
        var library = stats.observeLibraryStats(recentLimit: 3).makeAsyncIterator()
        var baseLibrary = base.observeLibraryStats(recentLimit: 3).makeAsyncIterator()
        same["observeLibraryStats"] = await library.next() == baseLibrary.next()
        #expect(same.count == 13)
        #expect(same.filter { !$0.value }.keys.sorted() == [])
    }
}
