import Foundation
import LedgerDomain
@testable import LedgerSync
import LedgerTestSupport
import Synchronization
import Testing

/// F19 S7b: `FinishedWorkoutOutbox` over an in-memory companion store and a `FakeCompanionNetwork`'s watch (criteria 5,
/// 8). The sweep tests call `sweep()` and `take(_:)` themselves, so each pass is over when its call returns; the run
/// test waits for what the phone receives.
@Suite("FinishedWorkoutOutbox", .tags(.sync), .timeLimit(.minutes(1)))
struct FinishedWorkoutOutboxTests {
    final class Lines: Sendable {
        private let held = Mutex([String]())

        var all: [String] {
            held.withLock(\.self)
        }

        func append(_ line: String) {
            held.withLock { $0.append(line) }
        }
    }

    let network = FakeCompanionNetwork()
    let companion = InMemoryCompanionStore()
    let lines = Lines()
    let outbox: FinishedWorkoutOutbox

    init(now: Date = Fixtures.now) {
        let noted = lines
        outbox = FinishedWorkoutOutbox(
            companion: companion, transport: network.watch, now: { now }, log: { noted.append($0) }
        )
    }

    /// Stores workout `number`'s row, created `number` seconds after `Fixtures.now`.
    func store(_ number: Int, _ record: FinishedWorkoutRecord? = nil) async throws {
        let row = record ?? FakeCompanionTransportTests.record(number)
        try await companion.saveFinishedLog(row, createdAt: Fixtures.now.addingTimeInterval(TimeInterval(number)))
    }

    /// The workouts sent as user info, in order, as numbers.
    var sent: [WorkoutID] {
        network.watch.sentRecords.map(\.workoutID)
    }

    static func ids(_ numbers: Int...) -> [WorkoutID] {
        numbers.map(FakeCompanionTransportTests.workout)
    }

    @Test("The launch sweep sends every unacknowledged row as user info, oldest first, and stamps each enqueued")
    func launch_sendsEveryRowInOrder() async throws {
        for number in [3, 1, 2] {
            try await store(number)
        }
        await outbox.sweep()
        #expect(sent == Self.ids(1, 2, 3))
        #expect(try await companion.unacknowledgedLogs().map(\.enqueuedAt) == [
            Fixtures.now,
            Fixtures.now,
            Fixtures.now
        ])
    }

    @Test("A row past 60 000 bytes goes as a workout file, whole")
    func large_goesAsAFile() async throws {
        var large = FakeCompanionTransportTests.record(1)
        large.log = (1 ... 600).map { seq in
            EventBuilders.envelope(.restSkipped, device: EventBuilders.watch, seq: UInt64(seq), at: EventBuilders.start)
        }
        try await store(1, large)
        await outbox.sweep()
        #expect(sent.isEmpty)
        let whole = network.watch.sentFiles == [.workoutLog(large)]
        #expect(whole, "the large record did not go whole as a file")
    }

    @Test("A followed workout waits for its Health outcome and carries its UUID; the rows after it wait behind it")
    func followed_waitsForHealth() async throws {
        let first = FakeCompanionTransportTests.workout(1)
        #expect(await !outbox.take(.following(first)))
        try await store(1)
        try await store(2)
        await outbox.sweep()
        #expect(sent.isEmpty)
        let uuid = EventBuilders.uuid(0x4EA1)
        #expect(await outbox.take(.settled(first, healthKitUUID: uuid)))
        await outbox.sweep()
        #expect(sent == Self.ids(1, 2))
        #expect(network.watch.sentRecords.map(\.healthKitUUID) == [uuid, nil])
        #expect(try await companion.unacknowledgedLogs().first?.record.healthKitUUID == uuid)
    }

    @Test("A workout settled with no Health record goes without one, and a later nil keeps the UUID settled first")
    func settledWithoutRecord_goes() async throws {
        let first = FakeCompanionTransportTests.workout(1)
        let uuid = EventBuilders.uuid(0x4EA2)
        _ = await outbox.take(.following(first))
        _ = await outbox.take(.settled(first, healthKitUUID: uuid))
        _ = await outbox.take(.settled(first, healthKitUUID: nil))
        try await store(1)
        await outbox.sweep()
        #expect(network.watch.sentRecords.map(\.healthKitUUID) == [uuid])
    }

    @Test("Only a resend sends again what is in flight; an acknowledged row is compacted and never sent again")
    func resendAndAcknowledgement() async throws {
        try await store(1)
        await outbox.sweep()
        try await store(2)
        await outbox.sweep()
        #expect(sent == Self.ids(1, 2), "a cue sends only what is not in flight")
        await outbox.dueResend()
        await outbox.sweep()
        #expect(sent == Self.ids(1, 2, 1, 2))
        var context = FakeCompanionTransportTests.context(7)
        context.acknowledgedWorkoutIDs = Self.ids(1)
        try await companion.saveState(CompanionState(context: context, programFileSHA256: nil))
        await outbox.dueResend()
        await outbox.sweep()
        #expect(sent == Self.ids(1, 2, 1, 2, 2))
        #expect(try await companion.unacknowledgedLogs().map(\.record.workoutID) == Self.ids(2))
        await outbox.dueResend()
        await outbox.sweep()
        #expect(sent.count(where: { $0 == Self.ids(1)[0] }) == 2, "an acknowledged row was sent again")
    }

    @Test("Without the phone app a sweep stops, logged once; nothing is in flight, so the next cue sends it all")
    func unavailable_stopsTheSweep() async throws {
        network.setWatchAppInstalled(false)
        try await store(1)
        try await store(2)
        await outbox.sweep()
        #expect(sent.isEmpty && lines.all.count == 1)
        #expect(try await companion.unacknowledgedLogs().allSatisfy { $0.enqueuedAt == nil })
        network.setWatchAppInstalled(true)
        await outbox.sweep()
        #expect(sent == Self.ids(1, 2))
    }

    @Test("A store that refuses ends the sweep, logged")
    func storeFailure_endsTheSweep() async throws {
        let rig = Self(now: Date(timeIntervalSinceReferenceDate: .infinity))
        try await rig.store(1)
        try await rig.store(2)
        await rig.outbox.sweep()
        #expect(rig.sent == Self.ids(1), "the second row went after the store refused the first's stamp")
        #expect(rig.lines.all.count == 1)
    }

    @Test("run sends at once, again at each resend, and a settled workout's row without resending what is in flight")
    func run_followsItsTriggers() async throws {
        let (resends, resend) = AsyncStream<Void>.makeStream()
        let (cues, cue) = AsyncStream<Void>.makeStream()
        let (health, note) = AsyncStream<WorkoutHealthNote>.makeStream()
        var arrived = network.phone.receivedRecords.makeAsyncIterator()
        try await store(1)
        let run = Task { [outbox] in await outbox.run(resends: [resends], cues: [cues], health: health) }
        #expect(await arrived.next()?.workoutID == Self.ids(1)[0])
        resend.yield()
        #expect(await arrived.next()?.workoutID == Self.ids(1)[0])
        let second = FakeCompanionTransportTests.workout(2)
        note.yield(.following(second))
        try await store(2)
        note.yield(.settled(second, healthKitUUID: EventBuilders.uuid(0x4EA3)))
        let settled = await arrived.next()
        #expect(settled?.workoutID == second && settled?.healthKitUUID == EventBuilders.uuid(0x4EA3))
        var context = FakeCompanionTransportTests.context(7)
        context.acknowledgedWorkoutIDs = Self.ids(1)
        try await companion.saveState(CompanionState(context: context, programFileSHA256: nil))
        cue.yield()
        resend.yield()
        #expect(await arrived.next()?.workoutID == second, "the acknowledged row went again")
        run.cancel()
        await run.value
    }
}
