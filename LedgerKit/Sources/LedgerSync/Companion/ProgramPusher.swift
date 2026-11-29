import CryptoKit
import Foundation
import LedgerDomain
import os

/// The phone's half of F19's plan sync (S5; criteria 1, 10, 12): keeps the watch's context and program file
/// current with what the phone stores, over `CompanionTransport`'s queued calls.
///
/// **When.** `run(triggers:)` pushes after every change of the active program, the settings, the exercises or the
/// history (a workout finished, edited or deleted moves the last performance and the "logged today" mark), and
/// after each of `triggers`: the composition's day changes (midnight, a new time zone), the session's state
/// changes (activation, the watch app installed) and each record `WorkoutPullback` took (its acknowledgement).
/// Every change marks one channel that keeps only the newest mark, and one loop pushes, so a burst of changes
/// costs one or two passes and never two at a time; nothing waits on a clock.
///
/// **What.** Each pass reads the stores again and builds both payloads (`CompanionContextBuilder`):
/// - Nothing at all while the watch app is not installed (criterion 12).
/// - The program file only when the SHA-256 of its `CompanionCodec` bytes, which are canonical, differs from the one
///   last sent (`CompanionState.programFileSHA256`), so an identical save sends no file (criterion 1). The digest
///   is stored once the transport has taken the file: a pass that fails sends it again. With no program the
///   digest is forgotten, so the same program made active again is sent again.
/// - The context only when it differs, revision aside, from the last one the transport took in this process; the
///   first pass of a launch always sends one.
/// - **Again when the watch reports holding other** (S7a; each report is a change too): a report whose digest is
///   not this pass's file brings the file again, one whose context revision is not the stored one a new context, so
///   a reinstalled watch app, another paired watch or a purged transfer gets what it lacks. A matching report sends
///   nothing, and a pass that sent what a report asked for forgets it: the watch reports only on activation and
///   after a file, so no loop.
///
/// **The revision never goes back** (criterion 2). It is `CompanionContextBuilder.revision(after:now:)`: above the
/// stored context's, and at least the clock's milliseconds. The context is stored with it *before* it is handed
/// to the transport, so a crash between the two leaves a stored revision at or above every one sent, and the next
/// is higher still, whatever the clock then says. A context the transport refused stays stored, unsent; the next
/// pass sends a newer one.
///
/// **Failures wait for the next change.** `CompanionTransportError.unavailable` (no watch app to send to), a store
/// that cannot be read and a payload the codec refuses are logged, and the pass ends; nothing is retried on a
/// timer.
public actor ProgramPusher {
    /// What a pass reads.
    public struct Stores: Sendable {
        public var programs: any ProgramRepository
        public var settings: any SettingsRepository
        public var exercises: any ExerciseRepository
        public var workouts: any WorkoutRepository
        public var stats: any StatsQueries
        public var companion: any CompanionStore

        public init(
            programs: any ProgramRepository,
            settings: any SettingsRepository,
            exercises: any ExerciseRepository,
            workouts: any WorkoutRepository,
            stats: any StatsQueries,
            companion: any CompanionStore
        ) {
            self.programs = programs
            self.settings = settings
            self.exercises = exercises
            self.workouts = workouts
            self.stats = stats
            self.companion = companion
        }
    }

    private let stores: Stores
    private let transport: any CompanionTransport
    private let device: DeviceID
    private let now: @Sendable () -> Date
    private let calendar: Calendar
    private let log: @Sendable (String) -> Void
    /// The last context the transport took in this process, with revision 0; nil before the first.
    private var delivered: CompanionContext?
    /// The watch's newest report that no pass has yet answered.
    private var report: WatchReport?

    /// A pusher of what `stores` hold over `transport`, for the phone `device`, reading the moment from `now` and the
    /// day from `calendar`'s time zone.
    public init(
        stores: Stores,
        transport: any CompanionTransport,
        device: DeviceID,
        now: @escaping @Sendable () -> Date,
        calendar: Calendar,
        log: @escaping @Sendable (String) -> Void = ProgramPusher.notice
    ) {
        self.stores = stores
        self.transport = transport
        self.device = device
        self.now = now
        self.calendar = calendar
        self.log = log
    }

    /// Pushes after every change and every value of each of `triggers`, until its task is cancelled. The stores'
    /// observations each begin with what they hold, so the first pass runs at once.
    public func run(triggers: [AsyncStream<Void>]) async {
        let (marks, mark) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let sources = stores
        await withDiscardingTaskGroup { group in
            group.addTask { await Self.forward(sources.programs.observeActive(), to: mark) }
            group.addTask { await Self.forward(sources.settings.observe(), to: mark) }
            group.addTask { await Self.forward(sources.exercises.observeAll(), to: mark) }
            group.addTask { await Self.forward(sources.workouts.observeHistoryEntries(), to: mark) }
            let reports = transport.receivedReports
            group.addTask {
                for await sent in reports {
                    await self.received(sent)
                    mark.yield()
                }
            }
            for trigger in triggers {
                group.addTask { await Self.forward(trigger, to: mark) }
            }
            for await _ in marks {
                await push()
            }
            group.cancelAll()
        }
    }

    private static func forward(_ values: AsyncStream<some Sendable>, to mark: AsyncStream<Void>.Continuation) async {
        for await _ in values {
            mark.yield()
        }
    }

    /// Holds `report` for the next pass.
    func received(_ report: WatchReport) {
        self.report = report
    }

    /// One pass: what the stores hold now, sent as far as it changed or the watch reported it lacks.
    /// `run(triggers:)`'s loop is its one caller, so two passes never overlap.
    func push() async {
        guard await transport.isWatchAppInstalled else {
            return
        }
        do {
            let (inputs, file) = try await read()
            var state = try await stores.companion.state()
            let answering = report
            let watchHolds: Data?? = answering.map(\.programFileSHA256)
            try await send(file, &state, watchHolds: watchHolds)
            if let answering, answering.contextRevision != state.context?.revision {
                delivered = nil
            }
            try await send(CompanionContextBuilder.context(inputs, revision: 0), &state)
            if report == answering {
                report = nil
            }
        } catch CompanionTransportError.unavailable {
            log("The watch app is unavailable: the companion context waits for the next change")
        } catch {
            log("The companion context was not pushed: \(error)")
        }
    }

    /// Sends `file` unless the watch was sent the same bytes and does not report holding others (`watchHolds`, nil
    /// without a report), and stores its digest once the transport took it.
    private func send(_ file: CompanionFile?, _ state: inout CompanionState, watchHolds: Data??) async throws {
        let digest = try file.map { try Data(SHA256.hash(data: CompanionCodec.encode($0))) }
        guard digest != state.programFileSHA256 || (watchHolds.map { $0 != digest } ?? false) else {
            return
        }
        if let file {
            try await transport.transfer(file)
        }
        state.programFileSHA256 = digest
        try await stores.companion.saveState(state)
    }

    /// Sends `built` (revision 0) under the next revision unless it is the one last sent, storing it first.
    private func send(_ built: CompanionContext, _ state: inout CompanionState) async throws {
        guard built != delivered else {
            return
        }
        var context = built
        context.revision = CompanionContextBuilder.revision(after: state.context?.revision, now: now())
        state.context = context
        try await stores.companion.saveState(state)
        try await transport.updateContext(context)
        delivered = built
    }

    /// What the stores hold now: the builder's inputs, and the program file.
    private func read() async throws -> (CompanionContextBuilder.Inputs, CompanionFile?) {
        let program = try await stores.programs.active()
        let settings = try await stores.settings.load()
        var exercises: [ExerciseID: Exercise] = [:]
        var lastPerformance: [ExerciseID: LastPerformance] = [:]
        for id in program.map(CompanionContextBuilder.exerciseIDs(of:)) ?? [] {
            exercises[id] = try await stores.exercises.exercise(id: id)
            lastPerformance[id] = try await stores.stats.lastPerformance(exerciseID: id)
        }
        let instant = now()
        var todaysWorkouts: [WorkoutState] = []
        if let today = CompanionContextBuilder.day(of: instant, calendar: calendar) {
            todaysWorkouts = try await stores.workouts.workouts(in: today)
        }
        let inputs = try await CompanionContextBuilder.Inputs(
            program: program,
            exercises: exercises,
            settings: settings,
            todaysWorkouts: todaysWorkouts,
            storedLogs: stores.companion.unacknowledgedLogs(),
            device: device,
            now: instant,
            calendar: calendar
        )
        let file = CompanionContextBuilder.programFile(program, exercises: exercises, lastPerformance: lastPerformance)
        return (inputs, file)
    }
}

public extension ProgramPusher {
    /// Yields whenever `center` posts a change of calendar day or of the system's time zone: the day trigger
    /// (midnight moves `NextDay`). The system posts the day's change on waking too, once however many days passed.
    /// The observers are registered before it returns and stay for `center`'s life: the app's, for the default.
    static func dayChanges(in center: NotificationCenter = .default) -> AsyncStream<Void> {
        let (changes, sink) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange] {
            _ = center.addObserver(forName: name, object: nil, queue: nil) { _ in sink.yield() }
        }
        return changes
    }

    @Sendable static func notice(_ message: String) {
        Logger(subsystem: "com.petearevalo.Ledger", category: "sync").notice("\(message, privacy: .public)")
    }
}
