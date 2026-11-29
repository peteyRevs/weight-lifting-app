import Foundation
import LedgerDomain
@testable import LedgerSync
import LedgerTestSupport
import Testing

/// F19 S6a (criteria 5, 6, 7): `WorkoutPullback.take(_:)`, one record of a workout the watch finished. The phone
/// logs exercise 0's first set and finishes at 100 s; the watch logs exercise 1's and finishes at 200 s
/// (`PullbackRig`).
@Suite("WorkoutPullback", .tags(.sync), .timeLimit(.minutes(1)))
struct WorkoutPullbackTests {
    typealias Rig = PullbackRig

    @Test("A workout new to the phone is saved with its misses, its watch recorded and its record stored")
    func newWorkout_isSaved() async throws {
        let rig = try await Rig()
        await rig.pullback.take(Rig.record(Rig.watchLog))
        let saved = try #require(try await rig.saved())
        #expect(saved.phase == .finished && saved.doneSets == 1 && saved.endedAt == Rig.at(200))
        let slots = try #require(try await rig.stores.programs.active()).days[0].slots
        #expect(slots.allSatisfy { $0.misses == [4] }, "week 5 is missed on every slot of Upper A")
        #expect(rig.notes.peers == [Rig.watch])
        #expect(try await rig.row() == Rig.record(Rig.watchLog))
    }

    @Test("The record is stored before the save as the phone's archive, and as the watch's record once it is saved")
    func record_isStoredBeforeTheSave() async throws {
        let rig = try await Rig()
        await rig.probe.hold(.materialize)
        let taking = Task { await rig.pullback.take(Rig.record(Rig.watchLog)) }
        try await rig.probe.waitUntilHeld()
        #expect(try await rig.row() == Rig.record(Rig.watchLog, device: Rig.phone), "stored, acknowledging nothing")
        #expect(try await rig.saved() == nil)
        await rig.probe.release()
        await taking.value
        #expect(try await rig.saved() != nil)
        #expect(try await rig.row() == Rig.record(Rig.watchLog))
        #expect(rig.notes.taken == 1)
    }

    @Test(
        "A workout the phone saved is merged with its archive: both devices' sets, ending at the earliest finish (R1)"
    )
    func existingWorkout_isMergedNotOverwritten() async throws {
        let rig = try await Rig()
        try await rig.phoneSaved(Rig.phoneLog)
        await rig.pullback.take(Rig.record(Rig.watchLog))
        let saved = try #require(try await rig.saved())
        #expect(saved.doneSets == 2 && saved.endedAt == Rig.at(100))
        let row = try #require(try await rig.row())
        #expect(row.device == Rig.watch && row.log.count == 5, "the union, as the watch's record")
    }

    @Test("A finish beats the phone's discard when the merged workout has a done set (R2)")
    func finish_beatsADiscard() async throws {
        let rig = try await Rig()
        try await rig.archive([Rig.started, Rig.envelope(.discarded(endedAt: Rig.at(30)), Rig.phone, 2, at: 30)])
        await rig.pullback.take(Rig.record(Rig.watchLog))
        let saved = try #require(try await rig.saved())
        #expect(saved.phase == .finished && saved.doneSets == 1)
    }

    @Test("A workout both devices discarded, or one with no done set and a discard, is not saved (R2)")
    func emptyDiscard_isNotSaved() async throws {
        let rig = try await Rig()
        try await rig.archive([Rig.started, Rig.envelope(.discarded(endedAt: Rig.at(30)), Rig.phone, 2, at: 30)])
        await rig.pullback.take(Rig.record([Rig.started, Rig.watchFinish]))
        #expect(try await rig.saved() == nil)
        #expect(try await rig.row()?.device == Rig.watch, "the record is still stored, and acknowledged")
        #expect(rig.notes.taken == 1, "it saves nothing, so it marks the pusher itself")
    }

    @Test("A copy of a record already taken saves nothing again")
    func copy_isIgnored() async throws {
        let rig = try await Rig()
        await rig.pullback.take(Rig.record(Rig.watchLog))
        await rig.pullback.take(Rig.record(Rig.watchLog))
        #expect(await rig.saves() == 1)
        #expect(rig.notes.taken == 2, "each copy marks the pusher")
    }

    @Test("A save that fails leaves the union as the phone's archive, unacknowledged; the record sent again is saved")
    func failedSave_isRetriedByTheNextCopy() async throws {
        let rig = try await Rig()
        await rig.probe.fail(.materialize)
        await rig.pullback.take(Rig.record(Rig.watchLog))
        #expect(try await rig.saved() == nil)
        let stored = try await rig.stores.companion.unacknowledgedLogs()
        #expect(stored.map(\.record.device) == [Rig.phone], "the phone's own row, which acknowledges nothing")
        #expect(rig.notes.taken == 0)
        await rig.pullback.take(Rig.record(Rig.watchLog))
        #expect(try await rig.saved()?.doneSets == 1)
        #expect(try await rig.row()?.device == Rig.watch)
    }

    @Test("A conflicting or mixed record is logged and dropped; the stored workout and its archive stay")
    func badRecords_leaveTheStoredWorkout() async throws {
        let rig = try await Rig()
        try await rig.phoneSaved(Rig.phoneLog)
        let reused = Rig.envelope(.restSkipped, Rig.phone, 2, at: 15)
        await rig.pullback.take(Rig.record([Rig.started, reused, Rig.watchFinish]))
        var mixed = Rig.record(Rig.watchLog)
        mixed.log.append(EventBuilders.envelope(.restSkipped, device: Rig.watch, seq: 9, at: Rig.at(50)))
        await rig.pullback.take(mixed)
        #expect(rig.notes.logs.count { $0.contains("dropped") } == 2)
        #expect(try await rig.saved()?.doneSets == 1)
        #expect(await rig.saves() == 0)
        #expect(try await rig.row() == Rig.record(Rig.phoneLog, device: Rig.phone))
    }

    @Test("A workout History holds with no archive keeps History's version; the record is stored")
    func noArchive_keepsHistory() async throws {
        let rig = try await Rig()
        let state = try #require(WorkoutReconciler.resolve(Rig.phoneLog))
        try await rig.stores.workouts.materialize(state, slotUpdates: [])
        await rig.pullback.take(Rig.record(Rig.watchLog))
        #expect(try await rig.saved()?.doneSets == 1)
        #expect(await rig.saves() == 0)
        #expect(try await rig.row()?.device == Rig.watch)
        #expect(rig.notes.taken == 1)
    }

    @Test("A record that names this phone as its watch is dropped: its row would acknowledge nothing")
    func ownDevice_isDropped() async throws {
        let rig = try await Rig()
        await rig.pullback.take(Rig.record(Rig.watchLog, device: Rig.phone))
        #expect(try await rig.row() == nil)
        #expect(try await rig.saved() == nil)
        #expect(rig.notes.peers.isEmpty)
    }

    @Test("Two workouts of the same day, one from each device, are both kept (R3)")
    func sameDay_bothKept() async throws {
        let rig = try await Rig()
        let other = EventBuilders.session(
            EventBuilders.seedExercises,
            id: WorkoutID(EventBuilders.uuid(0xF1A)),
            startedAt: Rig.at(-7200)
        )
        let earlier = try #require(WorkoutReconciler.resolve([
            EventBuilders.envelope(.started(other), seq: 1, at: Rig.at(-7200), workoutID: other.id),
            EventBuilders.envelope(.finished(endedAt: Rig.at(-3600)), seq: 2, at: Rig.at(-3600), workoutID: other.id)
        ]))
        try await rig.stores.workouts.materialize(earlier, slotUpdates: [])
        await rig.pullback.take(Rig.record(Rig.watchLog))
        #expect(try await Set(rig.stores.workouts.recent(limit: 5).map(\.id)) == [Rig.session.id, other.id])
    }
}
