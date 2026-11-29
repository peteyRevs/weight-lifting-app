import Foundation
import LedgerDomain
@testable import LedgerSync
import LedgerTestSupport
import Testing

/// When the phone acknowledges a record the watch sent (fix/F19-sync-ack-after-save): only once History holds what
/// it resolves to, or it resolved to nothing to save, since the watch compacts what is acknowledged. The pusher
/// passes are the test's own (`push()`), each made at a moment the test picks.
@Suite("WorkoutPullback · acknowledgement", .tags(.sync), .timeLimit(.minutes(1)))
struct WorkoutPullbackAcknowledgementTests {
    typealias Rig = PullbackRig

    /// What the last context the phone sent acknowledges; nil before the first.
    static func acknowledged(_ network: FakeCompanionNetwork) -> [WorkoutID]? {
        network.phone.sentContexts.last?.acknowledgedWorkoutIDs
    }

    @Test("A context pushed while the save is under way does not acknowledge the record; the next after it does")
    func noAcknowledgement_beforeTheSaveReturns() async throws {
        let rig = try await Rig()
        let network = FakeCompanionNetwork()
        let pusher = rig.pusher(network)
        await rig.probe.hold(.materialize)
        let taking = Task { await rig.pullback.take(Rig.record(Rig.watchLog)) }
        try await rig.probe.waitUntilHeld()
        await pusher.push()
        #expect(Self.acknowledged(network) == [])
        await rig.probe.release()
        await taking.value
        await pusher.push()
        #expect(Self.acknowledged(network) == [Rig.session.id])
    }

    @Test("A save that fails is never acknowledged, mid-save or after; the record sent again is saved, then is")
    func failedSave_isAcknowledgedOnlyOnceTheResendSaves() async throws {
        let rig = try await Rig()
        let network = FakeCompanionNetwork()
        let pusher = rig.pusher(network)
        await rig.probe.hold(.materialize)
        await rig.probe.fail(.materialize)
        let taking = Task { await rig.pullback.take(Rig.record(Rig.watchLog)) }
        try await rig.probe.waitUntilHeld()
        await pusher.push()
        await rig.probe.release()
        await taking.value
        await pusher.push()
        let anyAcknowledged = network.phone.sentContexts.contains { !$0.acknowledgedWorkoutIDs.isEmpty }
        #expect(!anyAcknowledged, "no context the phone sent acknowledged the record")
        #expect(try await rig.row() == Rig.record(Rig.watchLog, device: Rig.phone), "kept, acknowledging nothing")
        #expect(try await rig.saved() == nil)

        await rig.pullback.take(Rig.record(Rig.watchLog))
        #expect(await rig.saves() == 2, "the resend saved again")
        #expect(try await rig.saved()?.doneSets == 1)
        await pusher.push()
        #expect(Self.acknowledged(network) == [Rig.session.id])
    }

    @Test("A record that resolves to a discard saves nothing, marks the pusher, and its next pass acknowledges it")
    func discard_marksThePusher() async throws {
        let rig = try await Rig()
        let network = FakeCompanionNetwork()
        let discard = Rig.envelope(.discarded(endedAt: Rig.at(30)), Rig.watch, 1, at: 30)
        await rig.pullback.take(Rig.record([Rig.started, discard]))
        #expect(await rig.saves() == 0)
        #expect(rig.notes.taken == 1)
        await rig.pusher(network).push()
        #expect(Self.acknowledged(network) == [Rig.session.id])
    }

    @Test("A record History already holds saves nothing, marks the pusher, and its next pass acknowledges it")
    func historyHolds_marksThePusher() async throws {
        let rig = try await Rig()
        let network = FakeCompanionNetwork()
        let state = try #require(WorkoutReconciler.resolve(Rig.phoneLog))
        try await rig.stores.workouts.materialize(state, slotUpdates: [])
        await rig.pullback.take(Rig.record(Rig.watchLog))
        #expect(await rig.saves() == 0)
        #expect(rig.notes.taken == 1)
        await rig.pusher(network).push()
        #expect(Self.acknowledged(network) == [Rig.session.id])
    }

    @Test("A copy whose log adds nothing but which now carries a HealthKit UUID stores the UUID, saving nothing again")
    func lateHealthKitUUID_isStored() async throws {
        let rig = try await Rig()
        await rig.pullback.take(Rig.record(Rig.watchLog))
        var later = Rig.record(Rig.watchLog)
        later.healthKitUUID = EventBuilders.uuid(0x4EA)
        await rig.pullback.take(later)
        #expect(try await rig.row()?.healthKitUUID == EventBuilders.uuid(0x4EA))
        #expect(try await rig.row()?.device == Rig.watch)
        #expect(await rig.saves() == 1)
        #expect(rig.notes.taken == 2)
    }
}
