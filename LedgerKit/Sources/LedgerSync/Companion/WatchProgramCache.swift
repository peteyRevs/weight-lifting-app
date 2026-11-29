import CryptoKit
import Foundation
import LedgerDomain
import os

/// The watch's half of F19's plan sync (S7a; criteria 2, 3, 10): keeps what `ProgramPusher` sends in the watch's
/// stores, and reports what it holds (`WatchReport`) at start, at each of `triggers` and after each file, so the
/// phone sends again what the watch lost. One loop handles one arrival at a time.
/// - **A context** applies only when it supersedes the held one (`CompanionContext.supersedes`). Its settings are
///   saved with `save`, never `switchUnits`: the file brings the program already converted, so the watch converts
///   no stored weight. Once it is stored, `applied` is called: the outbox's cue to compact what it acknowledges (S7b).
/// - **A program file** saves its custom exercises first (a slot naming an unstored exercise is refused), then the
///   program, active, the phone's "Last" lines (`CompanionStatsQueries` reads them), then the SHA-256 of its
///   canonical `CompanionCodec` bytes, as the phone computes it. One with the held digest is not saved again.
/// - **A failure** is logged and dropped; a failed file is not reported, so the phone never resends it in a loop.
public actor WatchProgramCache {
    /// What the loop handles.
    enum Arrival: Sendable {
        case context(CompanionContext)
        case file(CompanionFile)
        case report
    }

    private let programs: any ProgramRepository
    private let settings: any SettingsRepository
    private let exercises: any ExerciseRepository
    private let companion: any CompanionStore
    private let transport: any CompanionTransport
    private let newID: @Sendable () -> UUID
    private let applied: @Sendable () -> Void
    private let log: @Sendable (String) -> Void

    /// A cache in these stores of what arrives over `transport`, its reports' ids from `newID`.
    public init(
        programs: any ProgramRepository,
        settings: any SettingsRepository,
        exercises: any ExerciseRepository,
        companion: any CompanionStore,
        transport: any CompanionTransport,
        newID: @escaping @Sendable () -> UUID,
        applied: @escaping @Sendable () -> Void = {},
        log: @escaping @Sendable (String) -> Void = WatchProgramCache.notice
    ) {
        self.applied = applied
        (self.programs, self.settings, self.exercises, self.companion) = (programs, settings, exercises, companion)
        self.transport = transport
        self.newID = newID
        self.log = log
    }

    /// Handles what arrives and reports after each of `triggers`, until its task is cancelled. It reports at once.
    public func run(triggers: [AsyncStream<Void>]) async {
        let (arrivals, arrive) = AsyncStream<Arrival>.makeStream()
        let received = transport
        await withDiscardingTaskGroup { group in
            group.addTask {
                for await context in received.receivedContext {
                    arrive.yield(.context(context))
                }
            }
            group.addTask {
                for await file in received.receivedFiles {
                    arrive.yield(.file(file))
                }
            }
            for trigger in triggers {
                group.addTask {
                    for await _ in trigger {
                        arrive.yield(.report)
                    }
                }
            }
            arrive.yield(.report)
            for await arrival in arrivals {
                await handle(arrival)
            }
            group.cancelAll()
        }
    }

    /// One arrival. `run(triggers:)`'s loop is its one caller.
    func handle(_ arrival: Arrival) async {
        do {
            switch arrival {
            case let .context(context):
                try await apply(context)
            case let .file(file):
                guard case let .program(program, customExercises, lastPerformance) = file else {
                    log("A workout log sent to the watch was dropped")
                    return
                }
                let digest = try Data(SHA256.hash(data: CompanionCodec.encode(file)))
                try await apply(program, customExercises, lastPerformance, digest: digest)
                try await report()
            case .report:
                try await report()
            }
        } catch CompanionTransportError.unavailable {
            log("The phone app is unavailable: the watch's report waits for the next activation or program file")
        } catch {
            log("A companion arrival was not applied: \(error)")
        }
    }

    private func apply(_ context: CompanionContext) async throws {
        var state = try await companion.state()
        guard context.supersedes(state.context) else {
            return
        }
        let held = try await settings.load()
        let merged = context.settings.applied(to: held)
        if merged != held {
            try await settings.save(merged)
        }
        state.context = context
        try await companion.saveState(state)
        applied()
    }

    /// A program file's contents, whose bytes' SHA-256 is `digest`.
    private func apply(
        _ program: Program,
        _ customExercises: [Exercise],
        _ lastPerformance: [ExerciseID: LastPerformance],
        digest: Data
    ) async throws {
        var state = try await companion.state()
        guard digest != state.programFileSHA256 else {
            return
        }
        for exercise in customExercises {
            try await exercises.save(exercise)
        }
        var active = program
        active.isActive = true
        try await programs.save(active)
        try await companion.replaceLastPerformance(lastPerformance)
        state.programFileSHA256 = digest
        try await companion.saveState(state)
    }

    /// Tells the phone what the watch holds now.
    private func report() async throws {
        let state = try await companion.state()
        try await transport.report(WatchReport(
            programFileSHA256: state.programFileSHA256,
            contextRevision: state.context?.revision,
            id: newID()
        ))
    }

    @Sendable public static func notice(_ message: String) {
        Logger(subsystem: "com.petearevalo.Ledger", category: "sync").notice("\(message, privacy: .public)")
    }
}
