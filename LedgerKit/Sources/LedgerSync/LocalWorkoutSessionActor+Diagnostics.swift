import Foundation
import LedgerDomain

/// What the session host tells Debug's Diagnostics page about live sync (F20 S1): what the device protocol compares
/// between the two devices after each step.
public struct SessionHostDiagnostics: Equatable, Sendable {
    /// This install's device: every envelope the host creates names it.
    public var device: DeviceID
    /// The live workout, nil when there is none.
    public var workout: WorkoutID?
    /// For the live workout, the highest `n` such that the store holds `1 ... n` of each device: what a handshake
    /// carries. Two devices that show the same vector have nothing to replay to each other.
    public var contiguousSeq: [DeviceID: UInt64]
    /// How many workouts' logs the store still holds: live, ended and not yet saved, or waiting for their `started`.
    /// 0 between the protocol's scenarios.
    public var openLogs: Int
    /// Handshakes this host sent, and received, since it was built.
    public var handshakesSent: Int
    public var handshakesReceived: Int
    /// When the last handshake was sent or received, nil before the first.
    public var lastHandshakeAt: Date?

    public init(
        device: DeviceID,
        workout: WorkoutID? = nil,
        contiguousSeq: [DeviceID: UInt64] = [:],
        openLogs: Int = 0,
        handshakesSent: Int = 0,
        handshakesReceived: Int = 0,
        lastHandshakeAt: Date? = nil
    ) {
        self.device = device
        self.workout = workout
        self.contiguousSeq = contiguousSeq
        self.openLogs = openLogs
        self.handshakesSent = handshakesSent
        self.handshakesReceived = handshakesReceived
        self.lastHandshakeAt = lastHandshakeAt
    }
}

public extension LocalWorkoutSessionActor {
    /// What the host holds now, for the Diagnostics page. It does not queue (`inTurn`), so an operation that hangs
    /// never hides the page; the workout read is the one readers were last told, which recovery may not have
    /// resumed yet. Throws what the store throws.
    func diagnostics() async throws -> SessionHostDiagnostics {
        let workout = live?.id
        var vector: [DeviceID: UInt64] = [:]
        if let workout {
            vector = try await contiguousSeq(of: workout)
        }
        let openLogs = try await events.uncompactedWorkoutIDs().count
        return SessionHostDiagnostics(
            device: device,
            workout: workout,
            contiguousSeq: vector,
            openLogs: openLogs,
            handshakesSent: connection.handshakesSent,
            handshakesReceived: connection.handshakesReceived,
            lastHandshakeAt: connection.lastHandshakeAt
        )
    }
}

extension LocalWorkoutSessionActor {
    /// Counts a handshake for the Diagnostics page, sent or received, at `now()`.
    func noteHandshake(sent: Bool) {
        if sent {
            connection.handshakesSent += 1
        } else {
            connection.handshakesReceived += 1
        }
        connection.lastHandshakeAt = now()
    }
}
