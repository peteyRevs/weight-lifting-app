import Foundation
import LedgerDomain

/// The "Live sync" section of Debug's Diagnostics page on either device (F20 S1): what the device protocol reads
/// after each step. Both compositions read it the same way and draw its lines. Not localised, as
/// `HealthAuthorization.diagnosticsLabel` is not: Diagnostics is Debug-only.
public struct LiveSyncDiagnostics: Equatable, Sendable {
    /// One line of the section: its label, its value, and the key its identifier ends in.
    public struct Line: Equatable, Sendable {
        public let label: String
        public let value: String
        public let key: String

        public init(_ label: String, _ value: String, key: String) {
            (self.label, self.value, self.key) = (label, value, key)
        }
    }

    /// The host's half: nil before the database opens, or when its store could not be read (`failure`).
    public var host: SessionHostDiagnostics?
    /// Why the host's half could not be read.
    public var failure: String?
    /// The transport's half: nil when the app runs without one (no watch channels, a test host).
    public var transport: CompositeTransport.Diagnostics?

    public init(
        host: SessionHostDiagnostics? = nil,
        failure: String? = nil,
        transport: CompositeTransport.Diagnostics? = nil
    ) {
        (self.host, self.failure, self.transport) = (host, failure, transport)
    }

    /// Reads both halves now.
    public static func read(
        host: LocalWorkoutSessionActor?,
        transport: CompositeTransport?
    ) async -> LiveSyncDiagnostics {
        var diagnostics = await LiveSyncDiagnostics(transport: transport?.diagnostics())
        do {
            diagnostics.host = try await host?.diagnostics()
        } catch {
            diagnostics.failure = String(describing: error)
        }
        return diagnostics
    }

    /// The section's lines, the last handshake's age counted to `now`:
    /// - Connection: what the workout screen is shown, or "No transport";
    /// - Mirroring degraded: now, and how many times it hung since launch;
    /// - Live workout: the first 8 digits of its id, or "None";
    /// - one "Seq" line per device in the live workout's vector, this device first, each named by the first 8 digits
    ///   of its id (the App section's Device line has this one's whole), or one "Seq" line of "None";
    /// - Open logs, Handshakes (sent · received) and Last handshake ("12 s ago", or "Never").
    public func lines(now: Date) -> [Line] {
        var lines = [
            Line("Connection", transport.map { Self.label($0.connection) } ?? "No transport", key: "connection"),
            Line("Mirroring degraded", transport.map(Self.degradedLabel) ?? "No transport", key: "mirroringDegraded")
        ]
        guard let host else {
            let reason = failure ?? "Not open"
            return lines + [Line("Live workout", reason, key: "workout")]
        }
        lines.append(Line("Live workout", host.workout.map { Self.short($0.rawValue) } ?? "None", key: "workout"))
        lines += Self.seqLines(host)
        let handshakes = "\(host.handshakesSent) sent · \(host.handshakesReceived) received"
        let lastHandshake = host.lastHandshakeAt.map { Self.age(of: $0, at: now) } ?? "Never"
        lines += [
            Line("Open logs", String(host.openLogs), key: "openLogs"),
            Line("Handshakes", handshakes, key: "handshakes"),
            Line("Last handshake", lastHandshake, key: "lastHandshake")
        ]
        return lines
    }

    static func label(_ connection: LiveConnectionState) -> String {
        switch connection {
        case .solo: "Solo"
        case let .connected(channel): "Connected · \(label(channel))"
        case .reconnecting: "Reconnecting"
        case let .degraded(channel): "Degraded · \(label(channel))"
        }
    }

    static func label(_ channel: Channel) -> String {
        switch channel {
        case .mirroring: "mirroring"
        case .watchConnectivity: "WatchConnectivity"
        }
    }

    static func degradedLabel(_ transport: CompositeTransport.Diagnostics) -> String {
        let now = transport.isMirroringDegraded ? "Yes" : "No"
        return transport.mirroringHangs == 0 ? now : "\(now) · hung \(transport.mirroringHangs)× since launch"
    }

    /// This device's line first, then the others' by id; the key names the device as "this", or by its 8 digits.
    static func seqLines(_ host: SessionHostDiagnostics) -> [Line] {
        guard !host.contiguousSeq.isEmpty else {
            return [Line("Seq", "None", key: "seq")]
        }
        let devices = host.contiguousSeq.keys.sorted { lhs, rhs in
            lhs == host.device || (rhs != host.device && lhs.rawValue.uuidString < rhs.rawValue.uuidString)
        }
        return devices.map { device in
            let digits = short(device.rawValue)
            let isThis = device == host.device
            return Line(
                isThis ? "Seq · this device (\(digits))" : "Seq · other device (\(digits))",
                String(host.contiguousSeq[device] ?? 0),
                key: isThis ? "seq.this" : "seq.\(digits)"
            )
        }
    }

    static func short(_ id: UUID) -> String {
        String(id.uuidString.prefix(8))
    }

    /// Whole seconds since `date`, never below 0 ("0 s ago").
    static func age(of date: Date, at now: Date) -> String {
        "\(max(0, Int(now.timeIntervalSince(date)))) s ago"
    }
}
