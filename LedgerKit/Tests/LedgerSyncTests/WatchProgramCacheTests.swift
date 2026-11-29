import CryptoKit
import Foundation
import LedgerDomain
@testable import LedgerSync
import LedgerTestSupport
import Testing

/// F19 S7a: `WatchProgramCache` over in-memory stores holding the bundled catalog and a `FakeCompanionNetwork`'s watch
/// (criteria 2, 3, 10): a context applied only above the held revision, its settings saved without converting a
/// weight, a program file's custom exercises saved before its program, and each file applied reported to the phone.
@Suite("WatchProgramCache", .tags(.sync), .timeLimit(.minutes(1)))
struct WatchProgramCacheTests {
    let network = FakeCompanionNetwork()
    let stores: InMemoryStores
    let cache: WatchProgramCache

    init() throws {
        try self.init(programs: [])
    }

    init(programs: [Program]) throws {
        stores = try InMemoryStores(seed: InMemoryStores.Seed(
            catalog: ExerciseCatalog.seed(), programs: programs, settings: Fixtures.settingsLb
        ))
        cache = WatchProgramCache(
            programs: stores.programs, settings: stores.settings, exercises: stores.exercises,
            companion: stores.companion,
            transport: network.watch,
            newID: { EventBuilders.uuid(0xAB) },
            log: { _ in }
        )
    }

    @Test("Criterion 2: a context applies only above the held revision; one as old or older changes nothing")
    func context_appliesOnlyAboveTheHeldRevision() async throws {
        await cache.handle(.context(Self.context(10, units: .kg)))
        await cache.handle(.context(Self.context(9, units: .lb)))
        await cache.handle(.context(Self.context(10, units: .lb)))
        #expect(try await stores.settings.load().units == .kg)
        #expect(try await stores.companion.state().context?.revision == 10)
        await cache.handle(.context(Self.context(11, units: .lb)))
        #expect(try await stores.settings.load().units == .lb)
    }

    @Test("F19 S7b: each context stored cues the outbox once; one not applied cues nothing")
    func context_appliedCuesTheOutbox() async {
        let (cues, cue) = AsyncStream<Void>.makeStream()
        let cueing = WatchProgramCache(
            programs: stores.programs, settings: stores.settings, exercises: stores.exercises,
            companion: stores.companion, transport: network.watch, newID: { EventBuilders.uuid(0xAB) },
            applied: { cue.yield() }, log: { _ in }
        )
        await cueing.handle(.context(Self.context(4, units: .lb)))
        await cueing.handle(.context(Self.context(3, units: .lb)))
        await cueing.handle(.context(Self.context(5, units: .lb)))
        cue.finish()
        #expect(await cues.reduce(0) { count, _ in count + 1 } == 2)
    }

    @Test("Criterion 10: a context's settings are saved over the watch's own, and no stored weight is converted")
    func context_settingsSavedWithoutConverting() async throws {
        let rig = try Self(programs: [Fixtures.seedProgram()])
        var held = Fixtures.settingsLb
        held.plateMathEnabled.toggle()
        try await rig.stores.settings.save(held)
        let before = try await rig.stores.programs.active()
        var context = Self.context(5, units: .kg)
        context.settings.watchBuzz = false
        context.settings.weekStart = .sunday
        await rig.cache.handle(.context(context))
        let saved = try await rig.stores.settings.load()
        #expect(saved.units == .kg && !saved.watchBuzz && saved.weekStart == .sunday)
        #expect(saved.plateMathEnabled == held.plateMathEnabled, "a setting the phone keeps to itself changed")
        let unconverted = try await rig.stores.programs.active() == before
        #expect(unconverted, "the watch converted its program's weights")
    }

    @Test("A program file saves its custom exercise, then the program, active though the file's is not, and its digest")
    func file_savesExercisesThenTheProgramActive() async throws {
        let rig = try Self()
        let file = try Self.file()
        var reports = rig.network.phone.receivedReports.makeAsyncIterator()
        await rig.cache.handle(.file(file))
        #expect(try await rig.stores.programs.active()?.id == Fixtures.programID)
        #expect(try await rig.stores.exercises.exercise(id: Self.custom.id)?.isCustom == true)
        #expect(try await rig.stores.companion.lastPerformance() == [Self.custom.id: Self.line])
        let digest = try Self.digest(file)
        #expect(try await rig.stores.companion.state().programFileSHA256 == digest)
        #expect(await reports.next()?.programFileSHA256 == digest)
    }

    @Test("A file the watch cannot save stores and reports nothing; the same digest again is not saved again")
    func file_failureReportsNothing_sameDigestSkipped() async throws {
        let unknown = ExerciseID(EventBuilders.uuid(0xEE))
        guard case let .program(program, _, lines) = try Self.file() else {
            Issue.record("no program file")
            return
        }
        var broken = program
        broken.days[0].slots[0].exerciseID = unknown
        await cache.handle(.file(.program(broken, customExercises: [], lastPerformance: lines)))
        #expect(network.watch.sentReports.isEmpty)
        #expect(try await stores.companion.state().programFileSHA256 == nil)
        let file = try Self.file()
        await cache.handle(.file(file))
        try await stores.programs.delete(Fixtures.programID)
        await cache.handle(.file(file))
        #expect(try await stores.programs.active() == nil)
        #expect(network.watch.sentReports.count == 2)
        await cache.handle(.file(.workoutLog(FakeCompanionTransportTests.record(1))))
        #expect(network.watch.sentReports.count == 2)
    }

    @Test("run reports at once and at each trigger, and handles a context and a file in the order they arrive")
    func run_reportsAndAppliesInOrder() async throws {
        let (triggers, trigger) = AsyncStream<Void>.makeStream()
        var reports = network.phone.receivedReports.makeAsyncIterator()
        let run = Task { [cache] in await cache.run(triggers: [triggers]) }
        let first = await reports.next()
        #expect(first?.programFileSHA256 == nil && first?.contextRevision == nil)
        let file = try Self.file()
        try await network.phone.updateContext(Self.context(5, units: .lb))
        try await network.phone.transfer(file)
        let applied = await reports.next()
        #expect(try applied?.programFileSHA256 == Self.digest(file) && applied?.contextRevision == 5)
        trigger.yield()
        #expect(await reports.next()?.contextRevision == 5)
        run.cancel()
        await run.value
    }
}

extension WatchProgramCacheTests {
    static let custom = Exercise(
        id: ExerciseID(EventBuilders.uuid(0xC001)), name: "Custom 1", shortName: "C1", equipment: .machine,
        primaryMuscle: .chest, pattern: .horizontalPush, defaultStartLoad: [.lb: .pounds(50)], isCustom: true
    )
    static let line = LastPerformance(date: EventBuilders.start, sets: 3, reps: 8, load: .pounds(50))

    /// A context of `revision` in `units`, with no program.
    static func context(_ revision: UInt64, units: Units) -> CompanionContext {
        var context = FakeCompanionTransportTests.context(revision)
        context.settings.units = units
        return context
    }

    /// The seed program, inactive, with Upper A's first slot on `custom`, as the phone builds its file.
    static func file() throws -> CompanionFile {
        var program = try Fixtures.seedProgram()
        program.isActive = false
        program.days[0].slots[0].exerciseID = custom.id
        var exercises = try Dictionary(ExerciseCatalog.seed().map { ($0.id, $0) }) { first, _ in first }
        exercises[custom.id] = custom
        let file = CompanionContextBuilder.programFile(
            program, exercises: exercises, lastPerformance: [custom.id: line]
        )
        return try #require(file)
    }

    static func digest(_ file: CompanionFile) throws -> Data {
        try Data(SHA256.hash(data: CompanionCodec.encode(file)))
    }
}
