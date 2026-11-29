import CryptoKit
import Foundation
import LedgerDomain
@testable import LedgerSync
import LedgerTestSupport
import Testing

/// F19 S7a: the program-file handshake. The watch reports what it holds (`WatchReport`); `ProgramPusher` sends the
/// file again when the watch holds another, and a new context when it holds an older one, and nothing when the report
/// matches: a reinstalled watch app, another watch, or a file purged before delivery gets what it lacks, with no loop.
@Suite("ProgramPusher handshake", .tags(.sync), .timeLimit(.minutes(1)))
struct ProgramPusherHandshakeTests {
    @Test("A report of another file sends it again, once; a report of the same file sends nothing")
    func report_mismatchResendsOnce_matchSendsNothing() async throws {
        let rig = try PusherRig()
        await rig.pusher.push()
        let held = try await Self.held(rig)
        await rig.pusher.received(Self.report(held.digest, held.revision))
        await rig.pusher.push()
        #expect(rig.sent == (1, 1))
        await rig.pusher.received(Self.report(nil, held.revision))
        await rig.pusher.push()
        await rig.pusher.push()
        #expect(rig.sent == (1, 2))
        await rig.pusher.received(Self.report(Data([1]), held.revision))
        await rig.pusher.push()
        #expect(rig.sent == (1, 3))
    }

    @Test("A report of an older context, or none, sends a new one under a higher revision; the file stays")
    func report_olderContextSendsANewOne() async throws {
        let rig = try PusherRig()
        await rig.pusher.push()
        let held = try await Self.held(rig)
        await rig.pusher.received(Self.report(held.digest, nil))
        await rig.pusher.push()
        #expect(rig.sent == (2, 1))
        let revisions = rig.network.phone.sentContexts.map(\.revision)
        #expect(revisions.count == 2 && revisions[1] > revisions[0])
    }

    @Test("A pass the transport refuses keeps the report: the next pass sends what it asked for")
    func report_refusedPassKeepsIt() async throws {
        let rig = try PusherRig()
        await rig.pusher.push()
        let held = try await Self.held(rig)
        rig.gate.setOpen(false)
        await rig.pusher.received(Self.report(nil, held.revision))
        await rig.pusher.push()
        rig.gate.setOpen(true)
        await rig.pusher.push()
        #expect(rig.sent == (1, 2))
    }

    @Test("A file lost before delivery: the watch's first report brings it, and the watch applies it")
    func run_lostFileIsSentAgainOnTheWatchsReport() async throws {
        let rig = try PusherRig()
        await rig.pusher.push()
        let lost = await FakeLiveWorkoutTransportTests.next(1, of: rig.network.watch.receivedFiles)
        #expect(lost.count == 1, "the file the system purged before the watch read it")
        let watch = try WatchProgramCacheTests()
        let cache = WatchProgramCache(
            programs: watch.stores.programs, settings: watch.stores.settings, exercises: watch.stores.exercises,
            companion: watch.stores.companion,
            transport: rig.network.watch,
            newID: { UUID() },
            log: { _ in }
        )
        var active = watch.stores.programs.observeActive().makeAsyncIterator()
        try await ProgramPusherRunTests.running(rig) {
            let watching = Task { await cache.run(triggers: []) }
            while let program = await active.next() {
                if program?.id == Fixtures.programID {
                    break
                }
            }
            watching.cancel()
            await watching.value
        }
        #expect(rig.sent.files == 2)
    }
}

extension ProgramPusherHandshakeTests {
    /// The digest of the file and the revision of the context the phone stores as sent.
    static func held(_ rig: PusherRig) async throws -> (digest: Data?, revision: UInt64?) {
        let state = try await rig.stores.companion.state()
        return (state.programFileSHA256, state.context?.revision)
    }

    static func report(_ digest: Data?, _ revision: UInt64?) -> WatchReport {
        WatchReport(programFileSHA256: digest, contextRevision: revision, id: UUID())
    }
}
