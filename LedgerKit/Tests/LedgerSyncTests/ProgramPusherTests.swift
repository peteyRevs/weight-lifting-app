import Foundation
import LedgerDomain
@testable import LedgerSync
import LedgerTestSupport
import Testing

/// F19 S5: one `ProgramPusher` pass at a time, over in-memory stores and a `FakeCompanionNetwork` (criteria 1, 10,
/// 12): what is sent, what is not, the revision across a restart, and a refused send that a later pass makes good.
@Suite("ProgramPusher", .tags(.sync), .timeLimit(.minutes(1)))
struct ProgramPusherTests {
    @Test("Criterion 1: a program edit sends the context under a higher revision and the file, once each")
    func programEdit_sendsContextAndFileOnce() async throws {
        let rig = try PusherRig()
        await rig.pusher.push()
        #expect(rig.sent == (1, 1))
        try await rig.rename("Edited")
        await rig.pusher.push()
        await rig.pusher.push()
        #expect(rig.sent == (2, 2))
        let revisions = rig.network.phone.sentContexts.map(\.revision)
        #expect(revisions.count == 2 && revisions[1] > revisions[0])
        #expect(rig.network.phone.sentContexts.last?.programName == "Edited")
        guard case let .program(program, _, _) = rig.network.phone.sentFiles.last else {
            Issue.record("no program file")
            return
        }
        #expect(program.name == "Edited")
    }

    @Test("A pass with nothing changed sends nothing, the clock moved or not")
    func unchanged_sendsNothing() async throws {
        let rig = try PusherRig()
        await rig.pusher.push()
        rig.clock.set(Fixtures.now.addingTimeInterval(60))
        await rig.pusher.push()
        await rig.pusher.push()
        #expect(rig.sent == (1, 1))
    }

    @Test("Criterion 10: a settings change sends only the context, which carries units and buzz")
    func settingsChange_sendsOnlyTheContext() async throws {
        let rig = try PusherRig()
        await rig.pusher.push()
        var settings = Fixtures.settingsKg
        settings.watchBuzz = false
        try await rig.stores.settings.save(settings)
        await rig.pusher.push()
        #expect(rig.sent == (2, 1))
        let received = await FakeLiveWorkoutTransportTests.next(2, of: rig.network.watch.receivedContext)
        #expect(received.last?.settings.units == .kg && received.last?.settings.watchBuzz == false)
    }

    @Test("The revision never goes back across a restart: a stored one ahead of the clock is passed by one")
    func revision_monotonicAcrossRestart() async throws {
        let companion = InMemoryCompanionStore()
        let first = try PusherRig(companion: companion)
        await first.pusher.push()
        let sent = try #require(first.network.phone.sentContexts.first?.revision)
        var state = try await companion.state()
        state.context?.revision = sent + 86_400_000
        try await companion.saveState(state)
        let restarted = try PusherRig(now: Fixtures.now.addingTimeInterval(-3600), companion: companion)
        await restarted.pusher.push()
        #expect(restarted.network.phone.sentContexts.map(\.revision) == [sent + 86_400_001])
        #expect(restarted.sent.files == 0, "the stored digest holds across the restart")
        let later = try PusherRig(now: Fixtures.now.addingTimeInterval(864_000), companion: companion)
        await later.pusher.push()
        let clock = UInt64(Fixtures.now.addingTimeInterval(864_000).timeIntervalSince1970 * 1000)
        #expect(later.network.phone.sentContexts.map(\.revision) == [clock])
    }

    @Test("Each context is stored before the transport takes it, so a crash then cannot make the revision go back")
    func revision_storedBeforeTheSend() async throws {
        let rig = try PusherRig()
        await rig.pusher.push()
        try await rig.rename("Edited")
        await rig.pusher.push()
        let sent = rig.network.phone.sentContexts.map(\.revision)
        #expect(rig.gate.storedAtSend == sent.map(Optional.some))
    }

    @Test("A send refused as unavailable is logged and waits: a later pass sends it, under a higher revision")
    func unavailable_thenALaterPassSucceeds() async throws {
        let rig = try PusherRig()
        rig.gate.setOpen(false)
        await rig.pusher.push()
        #expect(rig.sent == (0, 0), "the file was refused first, and nothing after it was tried")
        rig.gate.setOpen(true)
        await rig.pusher.push()
        #expect(rig.sent == (1, 1))
        rig.gate.setOpen(false)
        try await rig.stores.settings.save(Fixtures.settingsKg)
        await rig.pusher.push()
        let reserved = try #require(try await rig.stores.companion.state().context)
        #expect(rig.sent == (1, 1) && reserved.settings.units == .kg, "the refused context stays stored")
        rig.gate.setOpen(true)
        await rig.pusher.push()
        #expect(rig.sent == (2, 1))
        let resent = try #require(rig.network.phone.sentContexts.last)
        #expect(resent.revision > reserved.revision && resent.settings.units == .kg)
    }

    @Test("Criterion 12: without the watch app nothing is sent and nothing is stored, until it is installed")
    func watchAppNotInstalled_sendsNothing() async throws {
        let rig = try PusherRig(isWatchAppInstalled: false)
        await rig.pusher.push()
        // Without a program no file goes first to be refused: the skip alone keeps the context from being stored.
        try await rig.stores.programs.delete(Fixtures.programID)
        await rig.pusher.push()
        #expect(rig.sent == (0, 0) && rig.gate.storedAtSend.isEmpty)
        #expect(try await rig.stores.companion.state() == .empty)
        rig.network.setWatchAppInstalled(true)
        await rig.pusher.push()
        #expect(rig.sent == (1, 0))
        try await rig.stores.programs.save(Fixtures.seedProgram())
        await rig.pusher.push()
        #expect(rig.sent == (2, 1))
    }

    @Test("The file carries the custom exercise a slot names, which the watch's catalog lacks, and the last lines")
    func file_carriesCustomExercisesAndLastPerformance() async throws {
        let rig = try PusherRig(history: Fixtures.history(weeks: 1))
        let custom = Exercise(
            id: ExerciseID(EventBuilders.uuid(0xC001)),
            name: "Hack Squat",
            shortName: "HACK",
            equipment: .machine,
            primaryMuscle: .quads,
            pattern: .squat,
            defaultStartLoad: [.lb: .pounds(90)],
            isCustom: true
        )
        try await rig.stores.exercises.save(custom)
        _ = try await rig.stores.programs.update(Fixtures.programID) { program in
            var edited = program
            edited.days[1].slots[2].exerciseID = custom.id
            return edited
        }
        await rig.pusher.push()
        guard case let .program(_, customExercises, lastPerformance) = rig.network.phone.sentFiles.first else {
            Issue.record("no program file")
            return
        }
        #expect(customExercises.map(\.id) == [custom.id])
        let bench = Fixtures.CatalogID.benchPress
        let expected = try await rig.stores.stats.lastPerformance(exerciseID: bench)
        #expect(expected != nil && lastPerformance[bench] == expected)
        #expect(lastPerformance[custom.id] == nil)
    }

    @Test("Without a program the digest is forgotten: the same program made active again is sent again")
    func noProgram_forgetsTheDigest() async throws {
        let rig = try PusherRig()
        await rig.pusher.push()
        try await rig.stores.programs.delete(Fixtures.programID)
        await rig.pusher.push()
        #expect(rig.sent == (2, 1) && rig.network.phone.sentContexts.last?.programID == nil)
        #expect(try await rig.stores.companion.state().programFileSHA256 == nil)
        try await rig.stores.programs.save(Fixtures.seedProgram())
        await rig.pusher.push()
        #expect(rig.sent == (3, 2))
    }
}
