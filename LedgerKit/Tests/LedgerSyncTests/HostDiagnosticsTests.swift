import Foundation
import LedgerDomain
import LedgerSync
import LedgerTestSupport
import Testing

/// F20 S1: what the session host tells the Diagnostics page — the live workout, its contiguous vector, the open logs
/// and the handshakes counted each way.
@Suite("LocalWorkoutSessionActor · diagnostics", .tags(.sync), .timeLimit(.minutes(1)))
struct HostDiagnosticsTests {
    static let workout = Sample.session.id

    @Test("A new host: no workout, no vector, no open log, no handshake")
    func newHost_showsNothing() async throws {
        let subject = Subject()
        #expect(try await subject.host.diagnostics() == SessionHostDiagnostics(device: Subject.device))
    }

    @Test("A live workout shows its contiguous vector, which stops below a hole, and one open log")
    func liveWorkout_showsItsVector() async throws {
        let subject = Subject()
        try await subject.host.start(Sample.session)
        _ = try await subject.host.apply(Sample.logged(0, 0))
        try await subject.host.receive([Peer.set(0, 1, seq: 1), Peer.set(0, 2, seq: 3)]) // the watch's 2 is lost
        let diagnostics = try await subject.host.diagnostics()
        #expect(diagnostics.workout == Self.workout)
        #expect(diagnostics.contiguousSeq == [Subject.device: 2, Peer.device: 1])
        #expect(diagnostics.openLogs == 1)
    }

    @Test("A finished workout leaves no live workout, no vector and no open log")
    func finished_leavesNothingOpen() async throws {
        let subject = Subject()
        try await subject.host.start(Sample.session)
        _ = try await subject.host.apply(Sample.logged(0, 0))
        _ = try await subject.host.finish(endedAt: Sample.at(600))
        let diagnostics = try await subject.host.diagnostics()
        #expect(diagnostics.workout == nil)
        #expect(diagnostics.contiguousSeq.isEmpty)
        #expect(diagnostics.openLogs == 0)
    }

    @Test("Handshakes are counted each way, with the time of the last")
    func handshakes_areCountedEachWay() async throws {
        let subject = Subject()
        let network = FakeLiveNetwork(seed: 20)
        var handed = network.phone.handed.makeAsyncIterator()
        try await subject.host.start(Sample.session)
        await subject.host.connect(network.phone, clock: ManualClock()) // the link is up: one handshake out
        while let frame = await handed.next() {
            if case .handshake = frame {
                break
            }
        }
        var diagnostics = try await subject.host.diagnostics()
        #expect(diagnostics.handshakesSent == 1)
        #expect(diagnostics.handshakesReceived == 0)
        #expect(diagnostics.lastHandshakeAt == Sample.at(0))

        subject.clock.set(Sample.at(5)) // within 10 s of its own: received, and not answered with another
        try await subject.host.receive(.handshake(workoutID: Self.workout, contiguousSeq: [:]))
        diagnostics = try await subject.host.diagnostics()
        #expect(diagnostics.handshakesSent == 1)
        #expect(diagnostics.handshakesReceived == 1)
        #expect(diagnostics.lastHandshakeAt == Sample.at(5))

        subject.clock.set(Sample.at(20)) // past 10 s: answered with this host's own
        try await subject.host.receive(.handshake(workoutID: Self.workout, contiguousSeq: [:]))
        diagnostics = try await subject.host.diagnostics()
        #expect(diagnostics.handshakesSent == 2)
        #expect(diagnostics.handshakesReceived == 2)
        #expect(diagnostics.lastHandshakeAt == Sample.at(20))
    }

    @Test("A host with no transport counts the handshakes it receives and none it could not send")
    func noTransport_countsNoSends() async throws {
        let subject = Subject()
        try await subject.host.start(Sample.session)
        try await subject.host.receive(.handshake(workoutID: Self.workout, contiguousSeq: [:]))
        let diagnostics = try await subject.host.diagnostics()
        #expect(diagnostics.handshakesSent == 0)
        #expect(diagnostics.handshakesReceived == 1)
    }
}
