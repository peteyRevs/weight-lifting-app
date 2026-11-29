import Foundation

/// What the watch tells the phone it holds (F19 S7a; the watch's own `updateApplicationContext`, only the latest
/// counts), so `ProgramPusher` sends again what a reinstalled app, another paired watch or a purged transfer lacks.
/// The watch reports when its session activates and after each program file, never in answer to a context, so a
/// report and a send never ping-pong. It travels as versioned `CompanionCodec` bytes.
public struct WatchReport: Hashable, Codable, Sendable {
    /// The SHA-256 of the `CompanionCodec` bytes of the program file the watch applied, nil when it holds none.
    public var programFileSHA256: Data?
    /// The revision of the context the watch applied, nil when it holds none.
    public var contextRevision: UInt64?
    /// Fresh for every report, so the system delivers one that says what the last one said (an application context
    /// equal to the one before is not sent again), and the phone acts on each once.
    public var id: UUID

    public init(programFileSHA256: Data?, contextRevision: UInt64?, id: UUID) {
        self.programFileSHA256 = programFileSHA256
        self.contextRevision = contextRevision
        self.id = id
    }
}

extension WatchReport: CompanionPayload {
    public static var byteLimit: Int? {
        CompanionCodec.contextLimit
    }
}
