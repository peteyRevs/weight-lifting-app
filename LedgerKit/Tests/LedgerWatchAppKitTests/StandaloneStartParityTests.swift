import Foundation
import LedgerDomain
import LedgerFakes
@testable import LedgerSync
import LedgerTestSupport
import Testing
import WatchFeatureWorkout

/// F19 criterion 4 (S8): the watch starting today's day with no phone builds it from what the program file brought
/// (`WatchProgramCache`): the program with its misses, its custom exercises and the phone's "Last" lines, read as the
/// composition reads them (`CompanionStatsQueries`). Its loads are the ones the phone's own start builds for the same
/// day, so a workout started on the wrist is the phone's workout.
@Suite("Standalone start parity", .timeLimit(.minutes(1)))
struct StandaloneStartParityTests {
    /// What a start prescribes for one exercise, ids aside.
    struct Prescribed: Equatable {
        let exercise: ExerciseID
        let name: String
        let target: [Int]
        let load: Weight
        let last: LastPerformance?
        let sets: [String]

        init(_ exercise: WorkoutExercise) {
            self.exercise = exercise.exerciseID
            name = exercise.name
            target = [exercise.targetSets, exercise.targetReps]
            load = exercise.targetLoad
            last = exercise.lastPerformance
            sets = exercise.sets.map { "\($0.weight) × \($0.reps.value) \($0.kind)" }
        }
    }

    /// The seed program with Lower A (today's day) opening on a custom exercise and its second slot held by misses.
    static func program() throws -> Program {
        var program = try Fixtures.seedProgram()
        program.days[1].slots[0].exerciseID = CatalogSeedFixture.custom.id
        program.days[1].slots[1].misses = [2, 3]
        return program
    }

    /// The phone's stores: the bundled catalog, the custom exercise, `program` and eight weeks of its history.
    static func phone(_ program: Program) async throws -> InMemoryStores {
        let phone = try InMemoryStores(seed: .init(
            catalog: ExerciseCatalog.seed() + [CatalogSeedFixture.custom], programs: [program],
            workouts: Fixtures.history(weeks: 8), settings: Fixtures.settingsLb
        ))
        // Seeding stores a catalog's exercises: the lifter's own is saved as the library saves it.
        try await phone.exercises.save(CatalogSeedFixture.custom)
        return phone
    }

    /// The program file the phone sends (`ProgramPusher`): with the custom exercises and the "Last" lines.
    static func file(_ program: Program, from phone: InMemoryStores) async throws -> CompanionFile? {
        var lastPerformance: [ExerciseID: LastPerformance] = [:]
        for id in CompanionContextBuilder.exerciseIDs(of: program) {
            lastPerformance[id] = try await phone.stats.lastPerformance(exerciseID: id)
        }
        let exercises = try await Dictionary(phone.exercises.all().map { ($0.id, $0) }) { first, _ in first }
        return CompanionContextBuilder.programFile(program, exercises: exercises, lastPerformance: lastPerformance)
    }

    @Test("The watch's start from the cached program file prescribes what the phone's start does for the same day")
    func standaloneStart_prescribesAsThePhone() async throws {
        let program = try Self.program()
        let phone = try await Self.phone(program)
        let file = try #require(try await Self.file(program, from: phone))
        let watch = try InMemoryStores(seed: .init(catalog: ExerciseCatalog.seed(), settings: Fixtures.settingsLb))
        let cache = WatchProgramCache(
            programs: watch.programs, settings: watch.settings, exercises: watch.exercises, companion: watch.companion,
            transport: FakeCompanionTransport(), newID: { Fixtures.uuid(4800) }, log: { _ in }
        )
        await cache.handle(.file(file))
        let session = FakeWorkoutSessionClient()
        await WatchTodayStart(
            session: session, programs: watch.programs, exercises: watch.exercises,
            stats: CompanionStatsQueries(base: watch.stats, companion: watch.companion), settings: watch.settings,
            device: Fixtures.deviceID, calendar: Fixtures.calendar, now: { Fixtures.now },
            newID: { Fixtures.uuid(4801) }, logger: .disabled
        ).startOwnWorkout()
        let onWatch = try #require(await session.current())
        let source = try #require(onWatch.source)
        let started = try await StartWorkoutUseCase(
            session: FakeWorkoutSessionClient(), programs: phone.programs, exercises: phone.exercises,
            stats: phone.stats, settings: phone.settings, device: Fixtures.deviceID, now: { Fixtures.now },
            newID: { Fixtures.uuid(4801) }
        ).start(source)
        guard case let .started(onPhone) = started else {
            Issue.record("the phone did not start the day")
            return
        }
        let (watchPlan, phonePlan) = (onWatch.exercises.map(Prescribed.init), onPhone.exercises.map(Prescribed.init))
        #expect(watchPlan.count == phonePlan.count && !watchPlan.isEmpty)
        let differing = zip(watchPlan, phonePlan).enumerated().first { $0.element.0 != $0.element.1 }?.offset
        #expect(differing == nil, "the first exercise the watch prescribes otherwise")
        #expect(source.dayTemplateID == program.days[1].id && source.weekIndex == 4, "Wednesday of week 5: Lower A")
        #expect(watchPlan.first?.name == CatalogSeedFixture.custom.name, "the custom exercise came with the file")
        #expect(watchPlan.dropFirst().allSatisfy { $0.last != nil }, "the phone's Last lines came with the file")
    }
}
