import Foundation
import LedgerDomain

/// The live transport the session host is connected to (F17 S6; ADR-005 §3): every frame goes out on both the
/// mirrored session and WatchConnectivity, and what either brings in arrives on one `incoming`. The host dedupes by
/// `(device, seq)`, so a frame that comes on both is stored once.
///
/// - `link` is `true` each time either channel comes up, so the host's handshake goes out on each (on mirroring it
///   must lead, `MirroringTransport`), and `false` when neither reaches the peer.
/// - `connection` is what the workout screen shows (criterion 12): `.connected(.mirroring)` while mirroring is up;
///   else, while WatchConnectivity reaches the peer, `.degraded(.mirroring)` when mirroring hung and
///   `.connected(.watchConnectivity)` otherwise; else `.reconnecting` for `reconnectWindow` (30 s) after the peer
///   was last reached; else `.solo`.
///
/// `run()` runs the mirroring transport and reads both channels; the owner runs it for the transport's life. It is
/// the `liveConnection` key's client too (S7b): `states()` gives any number of readers the state shown.
public actor CompositeTransport: LiveWorkoutTransport, LiveConnectionClient {
    /// How long after the peer dropped out of reach the screen says it is reconnecting.
    public static let reconnectWindow = Duration.seconds(30)

    public nonisolated let incoming: AsyncStream<WireFrame>
    public nonisolated let link: AsyncStream<Bool>
    /// The state when made (`.solo`), then each change. One consumer.
    public nonisolated let connection: AsyncStream<LiveConnectionState>

    private let mirroring: MirroringTransport
    private let watchConnectivity: any LiveWorkoutTransport
    private let clock: any Clock<Duration>
    private let incomingSink: AsyncStream<WireFrame>.Continuation
    private let linkSink: AsyncStream<Bool>.Continuation
    private let connectionSink: AsyncStream<LiveConnectionState>.Continuation

    private var isRunning = false
    private var isFinished = false
    /// The readers of `states()`.
    private var watchers: [AsyncStream<LiveConnectionState>.Continuation] = []
    private var mirroringStatus = MirroringTransport.Status.down
    private var isWatchConnectivityUp = false
    private var isReconnecting = false
    private var shown = LiveConnectionState.solo
    /// How many times mirroring hung (became degraded) since the transport was made, for Diagnostics.
    private var mirroringHangs = 0
    /// Ends the reconnect window; cancelled when the peer is reached again, or when `run()` ends.
    private var windowEnd: Task<Void, Never>?
    /// Which drop the open window is for, so a window that ended late closes no later one.
    private var drops = 0

    public init(
        mirroring: MirroringTransport,
        watchConnectivity: any LiveWorkoutTransport,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.mirroring = mirroring
        self.watchConnectivity = watchConnectivity
        self.clock = clock
        (incoming, incomingSink) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
        (link, linkSink) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
        (connection, connectionSink) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
        linkSink.yield(false)
        connectionSink.yield(.solo)
    }

    /// Sends `frame` on both channels at once. Returns when both answered and either took it; otherwise throws
    /// mirroring's error.
    public func send(_ frame: WireFrame) async throws {
        async let onMirroring = Self.result { try await self.mirroring.send(frame) }
        async let onWatchConnectivity = Self.result { try await self.watchConnectivity.send(frame) }
        let (mirrored, boosted) = await (onMirroring, onWatchConnectivity)
        if case .success = boosted {
            return
        }
        try mirrored.get()
    }

    /// Runs the mirroring transport and reads both channels, until the caller's task is cancelled; then ends
    /// `incoming`, `link` and `connection`. Runs once: a second call returns at once.
    public func run() async {
        guard !isRunning else {
            return
        }
        isRunning = true
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.mirroring.run() }
            group.addTask {
                for await status in self.mirroring.status {
                    await self.mirroringChanged(status)
                }
            }
            group.addTask {
                for await isUp in self.watchConnectivity.link {
                    await self.watchConnectivityChanged(isUp)
                }
            }
            group.addTask {
                for await frame in self.mirroring.incoming {
                    self.incomingSink.yield(frame)
                }
            }
            group.addTask {
                for await frame in self.watchConnectivity.incoming {
                    self.incomingSink.yield(frame)
                }
            }
        }
        windowEnd?.cancel()
        incomingSink.finish()
        linkSink.finish()
        connectionSink.finish()
        isFinished = true
        watchers.forEach { $0.finish() }
        watchers = []
    }

    private var isReachable: Bool {
        mirroringStatus == .open || isWatchConnectivityUp
    }

    private func mirroringChanged(_ changed: MirroringTransport.Status) {
        let wasReachable = isReachable
        if changed == .degraded, mirroringStatus != .degraded {
            mirroringHangs += 1
        }
        mirroringStatus = changed
        reached(cameUp: changed == .open, wasReachable: wasReachable)
    }

    private func watchConnectivityChanged(_ isUp: Bool) {
        let wasReachable = isReachable
        let cameUp = isUp && !isWatchConnectivityUp
        isWatchConnectivityUp = isUp
        reached(cameUp: cameUp, wasReachable: wasReachable)
    }

    /// After a channel's change: the link, the reconnect window and what the screen shows.
    private func reached(cameUp: Bool, wasReachable: Bool) {
        if cameUp {
            linkSink.yield(true)
        } else if wasReachable, !isReachable {
            linkSink.yield(false)
        }
        if isReachable {
            isReconnecting = false
            windowEnd?.cancel()
            windowEnd = nil
        } else if wasReachable {
            isReconnecting = true
            drops += 1
            let drop = drops
            windowEnd = Task { [weak self, clock] in
                do {
                    try await clock.sleep(for: Self.reconnectWindow)
                } catch {
                    return // reached again first
                }
                await self?.windowEnded(drop)
            }
        }
        show()
    }

    private func windowEnded(_ drop: Int) {
        guard drop == drops, !isReachable else {
            return
        }
        isReconnecting = false
        windowEnd = nil
        show()
    }

    private func show() {
        let state = derived
        if state != shown {
            shown = state
            connectionSink.yield(state)
            tellWatchers(state)
        }
    }

    /// What the screen shows now.
    private var derived: LiveConnectionState {
        if mirroringStatus == .open {
            return .connected(.mirroring)
        }
        if isWatchConnectivityUp {
            return mirroringStatus == .degraded ? .degraded(.mirroring) : .connected(.watchConnectivity)
        }
        return isReconnecting ? .reconnecting : .solo
    }
}

extension CompositeTransport {
    /// A new stream of the state shown now, then each change, as `connection`; it ends when `run()` does.
    public func states() -> AsyncStream<LiveConnectionState> {
        let (stream, continuation) = AsyncStream<LiveConnectionState>.makeStream(bufferingPolicy: .unbounded)
        continuation.yield(shown)
        if isFinished {
            continuation.finish()
        } else {
            watchers.append(continuation)
        }
        return stream
    }

    /// `state` to every reader of `states()`; one that stopped reading is dropped.
    private func tellWatchers(_ state: LiveConnectionState) {
        watchers = watchers.filter { watcher in
            if case .terminated = watcher.yield(state) {
                return false
            }
            return true
        }
    }

    private static func result(_ send: @Sendable () async throws -> Void) async -> Result<Void, any Error> {
        do {
            try await send()
            return .success(())
        } catch {
            return .failure(error)
        }
    }
}

public extension CompositeTransport {
    /// What Debug's Diagnostics page shows of the channels (F20 S1).
    struct Diagnostics: Equatable, Sendable {
        /// What the workout screen is shown (`states()`).
        public var connection: LiveConnectionState
        /// Whether mirroring is degraded now: a send hung and nothing more goes on it for this workout.
        public var isMirroringDegraded: Bool
        /// How many times mirroring hung since launch, so a hang that has since cleared is still counted
        /// (R1 §2.5 #2: the protocol records whether it happened on every run).
        public var mirroringHangs: Int

        public init(connection: LiveConnectionState, isMirroringDegraded: Bool = false, mirroringHangs: Int = 0) {
            self.connection = connection
            self.isMirroringDegraded = isMirroringDegraded
            self.mirroringHangs = mirroringHangs
        }
    }

    /// The channels now, for the Diagnostics page.
    func diagnostics() -> Diagnostics {
        Diagnostics(
            connection: shown,
            isMirroringDegraded: mirroringStatus == .degraded,
            mirroringHangs: mirroringHangs
        )
    }
}
