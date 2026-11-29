import Foundation
import LedgerDomain
@testable import LedgerSync
import LedgerTestSupport
import Synchronization

/// A `ProgramPusher` over in-memory stores holding the bundled catalog and the spec's seed program, a
/// `FakeCompanionNetwork`'s phone (through `GateTransport`, which can refuse) and a clock the test sets (F19 S5).
struct PusherRig {
    let stores: InMemoryStores
    let network: FakeCompanionNetwork
    let gate: GateTransport
    let clock: TestNow
    let pusher: ProgramPusher

    /// A rig at `now`, sharing `companion` (a store that outlives a "restart") when given one.
    init(
        now: Date = Fixtures.now,
        history: [WorkoutState] = [],
        isWatchAppInstalled: Bool = true,
        companion: InMemoryCompanionStore? = nil
    ) throws {
        let time = TestNow(now)
        let held = try InMemoryStores(
            seed: InMemoryStores.Seed(
                catalog: ExerciseCatalog.seed(),
                programs: [Fixtures.seedProgram()],
                workouts: history,
                settings: Fixtures.settingsLb
            ),
            now: { time.now }
        )
        let pair = FakeCompanionNetwork(isWatchAppInstalled: isWatchAppInstalled)
        let store = companion ?? held.companion
        stores = held
        network = pair
        gate = GateTransport(pair.phone, store: store)
        clock = time
        pusher = ProgramPusher(
            stores: ProgramPusher.Stores(
                programs: held.programs,
                settings: held.settings,
                exercises: held.exercises,
                workouts: held.workouts,
                stats: held.stats,
                companion: store
            ),
            transport: gate,
            device: EventBuilders.phone,
            now: { time.now },
            calendar: Fixtures.calendar,
            log: { _ in }
        )
    }

    /// The contexts and files the phone sent, as counts.
    var sent: (contexts: Int, files: Int) {
        (network.phone.sentContexts.count, network.phone.sentFiles.count)
    }

    /// The seed program, renamed `name` through the repository.
    func rename(_ name: String) async throws {
        _ = try await stores.programs.update(Fixtures.programID) { program in
            var renamed = program
            renamed.name = name
            return renamed
        }
    }
}

extension PusherRig {
    /// A `WorkoutPullback` over the rig's stores and phone, wired as the app wires it (F19 S6a and the ack fix): each
    /// record it takes marks `taken`, which the test passes to the pusher as a trigger.
    func pullback() -> (pullback: WorkoutPullback, taken: AsyncStream<Void>) {
        let (taken, mark) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let pullback = WorkoutPullback(
            stores: WorkoutPullback.Stores(
                workouts: stores.workouts,
                programs: stores.programs,
                companion: stores.companion
            ),
            transport: network.phone,
            device: EventBuilders.phone,
            recordPeer: { _ in },
            now: { Fixtures.now },
            taken: { mark.yield() },
            log: { _ in }
        )
        return (pullback, taken)
    }
}

/// A moment a test sets.
final class TestNow: Sendable {
    private let date: Mutex<Date>

    init(_ date: Date) {
        self.date = Mutex(date)
    }

    var now: Date {
        date.withLock { $0 }
    }

    func set(_ new: Date) {
        date.withLock { $0 = new }
    }
}

/// The phone's transport, refusing every send with `unavailable` while `isOpen` is false although the watch app reads
/// as installed (the watch went away between the check and the send). It notes, at each context it is handed, the
/// revision the store held then: what a crash at that moment would leave.
final class GateTransport: CompanionTransport {
    private let base: FakeCompanionTransport
    private let store: any CompanionStore
    private let state = Mutex((isOpen: true, storedAtSend: [UInt64?]()))

    init(_ base: FakeCompanionTransport, store: any CompanionStore) {
        self.base = base
        self.store = store
    }

    var receivedContext: AsyncStream<CompanionContext> {
        base.receivedContext
    }

    var receivedFiles: AsyncStream<CompanionFile> {
        base.receivedFiles
    }

    var receivedRecords: AsyncStream<FinishedWorkoutRecord> {
        base.receivedRecords
    }

    var receivedReports: AsyncStream<WatchReport> {
        base.receivedReports
    }

    var isPaired: Bool {
        base.isPaired
    }

    var isWatchAppInstalled: Bool {
        base.isWatchAppInstalled
    }

    /// The stored context's revision at each context handed over, refused ones included.
    var storedAtSend: [UInt64?] {
        state.withLock(\.storedAtSend)
    }

    func setOpen(_ isOpen: Bool) {
        state.withLock { $0.isOpen = isOpen }
    }

    func updateContext(_ context: CompanionContext) async throws {
        let stored = try await store.state().context?.revision
        try state.withLock { state in
            state.storedAtSend.append(stored)
            guard state.isOpen else {
                throw CompanionTransportError.unavailable
            }
        }
        try await base.updateContext(context)
    }

    func transfer(_ file: CompanionFile) async throws {
        try checkOpen()
        try await base.transfer(file)
    }

    func enqueue(_ record: FinishedWorkoutRecord) async throws {
        try checkOpen()
        try await base.enqueue(record)
    }

    func report(_ report: WatchReport) async throws {
        try checkOpen()
        try await base.report(report)
    }

    private func checkOpen() throws {
        guard state.withLock(\.isOpen) else {
            throw CompanionTransportError.unavailable
        }
    }
}
