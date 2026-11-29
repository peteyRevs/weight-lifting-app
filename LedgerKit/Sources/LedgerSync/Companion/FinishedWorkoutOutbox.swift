import Foundation
import LedgerDomain

/// The watch's half of F19's workout pull-back (S7b; criteria 5, 8): sends the phone every workout that ended on the
/// watch, finished or discarded, until the phone acknowledges it. The session host keeps each one's log in
/// `finished_log` before its save drops it (`LocalWorkoutSessionActor`, `archivesEveryWorkout`); this sends those rows.
///
/// **What a sweep sends.** Every row not yet acknowledged, oldest first (`CompanionStore.unacknowledgedLogs()`), each
/// as `CompanionCodec.delivery(for:)` says: user info up to `CompanionCodec.userInfoLimit` bytes, a
/// `CompanionFile.workoutLog` past it. Sending stops at a row whose Health outcome has not come (see below), so the
/// phone takes them in the order they ended.
///
/// **Health first** (plan Q11). A workout the Health session noted `.following` waits for its `.settled` note, whose
/// HealthKit UUID is stored on its row before it is sent: the phone takes a record once, so a later copy would not
/// bring the UUID. A row no session followed in this process (it ended before a relaunch, or no session ran) waits for
/// nothing, so a Health end that never returns holds a row only until the next launch.
///
/// **When.** At start, at each of the session's activations (`resends`), at each context the watch applied (`cues`)
/// and at each workout settled. Each marks one channel that keeps the newest mark, and one loop sweeps, so a burst
/// costs one or two sweeps. A row the transport took in this process is sent again only by a resend (the launch, an
/// activation), which covers a purged transfer and a phone whose save failed (it then acknowledges nothing).
///
/// **Acknowledged** rows, which the stored context's `acknowledgedWorkoutIDs` names, are marked and compacted at the
/// start of each sweep, and never sent again. `CompanionTransportError.unavailable` ends the sweep, logged; the next
/// trigger tries again.
public actor FinishedWorkoutOutbox {
    private let companion: any CompanionStore
    private let transport: any CompanionTransport
    private let now: @Sendable () -> Date
    private let log: @Sendable (String) -> Void
    /// The workouts noted `.following` and not yet `.settled`.
    private var awaited: Set<WorkoutID> = []
    /// The HealthKit UUIDs settled and not yet stored on their rows.
    private var healthKitUUIDs: [WorkoutID: UUID] = [:]
    /// The workouts the transport took in this process.
    private var inFlight: Set<WorkoutID> = []
    /// Whether the next sweep sends again what is in flight: at start, then after each resend trigger.
    private var isResendDue = true

    /// An outbox of `companion`'s finished logs over `transport`, stamping acknowledgements with `now`.
    public init(
        companion: any CompanionStore,
        transport: any CompanionTransport,
        now: @escaping @Sendable () -> Date,
        log: @escaping @Sendable (String) -> Void = WatchProgramCache.notice
    ) {
        self.companion = companion
        self.transport = transport
        self.now = now
        self.log = log
    }

    /// Sweeps at once and after each of `resends`, `cues` and settled `health` note, until its task is cancelled.
    public func run(
        resends: [AsyncStream<Void>],
        cues: [AsyncStream<Void>],
        health: AsyncStream<WorkoutHealthNote>
    ) async {
        let (marks, mark) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        await withDiscardingTaskGroup { group in
            for trigger in resends {
                group.addTask {
                    for await _ in trigger {
                        await self.dueResend()
                        mark.yield()
                    }
                }
            }
            for cue in cues {
                group.addTask {
                    for await _ in cue {
                        mark.yield()
                    }
                }
            }
            group.addTask {
                for await note in health where await self.take(note) {
                    mark.yield()
                }
            }
            mark.yield()
            for await _ in marks {
                await sweep()
            }
            group.cancelAll()
        }
    }

    func dueResend() {
        isResendDue = true
    }

    /// Takes in `note`; true when it may let a row go.
    func take(_ note: WorkoutHealthNote) -> Bool {
        switch note {
        case let .following(workout):
            awaited.insert(workout)
            return false
        case let .settled(workout, healthKitUUID):
            awaited.remove(workout)
            healthKitUUIDs[workout] = healthKitUUID ?? healthKitUUIDs[workout]
            return true
        }
    }

    /// One pass, as the type's documentation says. `run`'s loop is its one caller.
    func sweep() async {
        let resending = isResendDue
        isResendDue = false
        do {
            for entry in try await pending() {
                let workout = entry.record.workoutID
                guard !awaited.contains(workout) else {
                    break
                }
                if resending || !inFlight.contains(workout) {
                    try await send(entry)
                }
            }
        } catch CompanionTransportError.unavailable {
            log("The phone app is unavailable: finished workouts wait for the next activation")
        } catch {
            log("Finished workouts were not sent: \(error)")
        }
    }

    /// The rows still to acknowledge, after compacting those the stored context acknowledges and storing each
    /// settled HealthKit UUID on its row.
    private func pending() async throws -> [FinishedLogEntry] {
        let acknowledged = try await Set(companion.state().context?.acknowledgedWorkoutIDs ?? [])
        var pending: [FinishedLogEntry] = []
        var done: [WorkoutID] = []
        for var entry in try await companion.unacknowledgedLogs() {
            let workout = entry.record.workoutID
            guard !acknowledged.contains(workout) else {
                done.append(workout)
                continue
            }
            if let uuid = healthKitUUIDs[workout] {
                entry.record.healthKitUUID = uuid
                try await companion.saveFinishedLog(entry.record, createdAt: entry.createdAt)
                healthKitUUIDs[workout] = nil
            }
            pending.append(entry)
        }
        if !done.isEmpty {
            try await companion.acknowledge(done, at: now())
            try await companion.compactAcknowledged()
            inFlight.subtract(done)
        }
        return pending
    }

    private func send(_ entry: FinishedLogEntry) async throws {
        let record = entry.record
        switch try CompanionCodec.delivery(for: record) {
        case .userInfo:
            try await transport.enqueue(record)
        case .file:
            try await transport.transfer(.workoutLog(record))
        }
        inFlight.insert(record.workoutID)
        if entry.enqueuedAt == nil {
            try await companion.markEnqueued([record.workoutID], at: now())
        }
    }
}
