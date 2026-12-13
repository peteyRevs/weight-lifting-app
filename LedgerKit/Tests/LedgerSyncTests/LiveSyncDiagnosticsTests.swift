import Foundation
import LedgerDomain
import LedgerSync
import LedgerTestSupport
import Testing

/// F20 S1: the "Live sync" section's lines, as the device protocol reads them.
@Suite("LiveSyncDiagnostics", .tags(.sync), .timeLimit(.minutes(1)))
struct LiveSyncDiagnosticsTests {
    static let now = Sample.at(100)

    /// Each line's value, by its key.
    static func values(_ diagnostics: LiveSyncDiagnostics) -> [String: String] {
        Dictionary(uniqueKeysWithValues: diagnostics.lines(now: now).map { ($0.key, $0.value) })
    }

    static func short(_ device: DeviceID) -> String {
        String(device.rawValue.uuidString.prefix(8))
    }

    @Test("Before the database opens and with no transport, the section says so")
    func nothing_saysSo() {
        let lines = LiveSyncDiagnostics().lines(now: Self.now)
        #expect(lines.map(\.label) == ["Connection", "Mirroring degraded", "Live workout"])
        #expect(lines.map(\.value) == ["No transport", "No transport", "Not open"])
    }

    @Test("A store that cannot be read shows why, in the live workout's line")
    func failure_showsWhy() {
        let values = Self.values(LiveSyncDiagnostics(failure: "disk I/O error"))
        #expect(values["workout"] == "disk I/O error")
    }

    @Test("Each connection reads as the screen's state and its channel", arguments: [
        (LiveConnectionState.solo, "Solo"),
        (.connected(.mirroring), "Connected · mirroring"),
        (.connected(.watchConnectivity), "Connected · WatchConnectivity"),
        (.reconnecting, "Reconnecting"),
        (.degraded(.mirroring), "Degraded · mirroring")
    ])
    func connection_reads(_ state: LiveConnectionState, _ label: String) {
        let transport = CompositeTransport.Diagnostics(connection: state)
        #expect(Self.values(LiveSyncDiagnostics(transport: transport))["connection"] == label)
    }

    @Test("Mirroring degraded: now, and the hangs since launch once there was one")
    func mirroringDegraded_countsHangs() {
        func value(_ degraded: Bool, _ hangs: Int) -> String? {
            let transport = CompositeTransport.Diagnostics(
                connection: .solo, isMirroringDegraded: degraded, mirroringHangs: hangs
            )
            return Self.values(LiveSyncDiagnostics(transport: transport))["mirroringDegraded"]
        }
        #expect(value(false, 0) == "No")
        #expect(value(true, 1) == "Yes · hung 1× since launch")
        #expect(value(false, 2) == "No · hung 2× since launch")
    }

    @Test("A live workout: its id's 8 digits, one seq line per device with this one first, and the counts")
    func liveWorkout_readsInFull() {
        let host = SessionHostDiagnostics(
            device: Peer.device, // this host is the watch: the phone's line comes after its own
            workout: Sample.session.id,
            contiguousSeq: [Subject.device: 7, Peer.device: 4],
            openLogs: 1,
            handshakesSent: 3,
            handshakesReceived: 2,
            lastHandshakeAt: Sample.at(88.6)
        )
        let lines = LiveSyncDiagnostics(host: host).lines(now: Self.now)
        #expect(lines.map(\.key) == [
            "connection", "mirroringDegraded", "workout", "seq.this", "seq.\(Self.short(Subject.device))",
            "openLogs", "handshakes", "lastHandshake"
        ])
        #expect(lines[3].label == "Seq · this device (\(Self.short(Peer.device)))")
        #expect(lines[4].label == "Seq · other device (\(Self.short(Subject.device)))")
        #expect(lines.map(\.value) == [
            "No transport", "No transport", String(Sample.session.id.rawValue.uuidString.prefix(8)), "4", "7",
            "1", "3 sent · 2 received", "11 s ago"
        ])
    }

    @Test("No live workout: one seq line of None, no handshake yet reads Never, a clock behind reads 0 s ago")
    func idle_readsNone() {
        let idle = LiveSyncDiagnostics(host: SessionHostDiagnostics(device: Subject.device))
        let values = Self.values(idle)
        #expect(values["workout"] == "None")
        #expect(values["seq"] == "None")
        #expect(values["openLogs"] == "0")
        #expect(values["lastHandshake"] == "Never")
        let later = SessionHostDiagnostics(device: Subject.device, lastHandshakeAt: Sample.at(130))
        let ahead = LiveSyncDiagnostics(host: later)
        #expect(Self.values(ahead)["lastHandshake"] == "0 s ago")
    }

    @Test("read: the host's half and the transport's, each nil when there is none")
    func read_takesBothHalves() async throws {
        let subject = Subject()
        try await subject.host.start(Sample.session)
        let read = await LiveSyncDiagnostics.read(host: subject.host, transport: nil)
        #expect(read.host?.workout == Sample.session.id)
        #expect(read.transport == nil)
        #expect(read.failure == nil)
        let none = await LiveSyncDiagnostics.read(host: nil, transport: nil)
        #expect(none == LiveSyncDiagnostics())
    }
}
