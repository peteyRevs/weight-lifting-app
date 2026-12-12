import Foundation
import LedgerDomain
import LedgerFakes
import LedgerSync
import LedgerTestSupport
import Testing

/// F20 S1: what the transport tells the Diagnostics page — the state shown, and mirroring's hangs.
extension CompositeTransportTests {
    @Test("Diagnostics: the state shown, mirroring not degraded and never hung, until a mirrored send hangs")
    func diagnostics_followTheChannels() async throws {
        var rig = await Rig()
        #expect(await rig.transport.diagnostics() == CompositeTransport.Diagnostics(connection: .solo))
        #expect(await rig.next() == .connected(.watchConnectivity))
        rig.channel.connect(true)
        #expect(await rig.next() == .connected(.mirroring))
        #expect(await rig.transport.diagnostics() == CompositeTransport.Diagnostics(connection: .connected(.mirroring)))

        rig.channel.script(.hang)
        let subject = Subject()
        await subject.host.connect(rig.transport, clock: ManualClock())
        try await subject.host.start(Sample.session)
        #expect(await rig.clock.nextSleep(skipping: .zero) == MirroringTransport.batchWindow)
        rig.clock.advance(by: MirroringTransport.batchWindow)
        #expect(await rig.clock.nextSleep(skipping: MirroringTransport.batchWindow) == MirroringTransport.watchdog)
        rig.clock.advance(by: MirroringTransport.watchdog)
        #expect(await rig.next() == .degraded(.mirroring))
        #expect(await rig.transport.diagnostics() == CompositeTransport.Diagnostics(
            connection: .degraded(.mirroring), isMirroringDegraded: true, mirroringHangs: 1
        ))
        await rig.stop()
    }
}
