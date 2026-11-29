import Dependencies
import Foundation
import LedgerDependencies
import LedgerDomain
import LedgerPersistence
import LedgerSync

/// The watch's half of F19's companion sync in the composition: the transport bound, the program cache and the outbox
/// run, and the stats that read the phone's "Last" lines.
extension WatchComposition {
    /// Binds the environment's companion transport, when it has one (F19).
    func bindCompanion(_ values: inout DependencyValues) {
        if let companion = environment.companionTransport {
            values.companionTransport = companion
        }
    }

    /// The watch's stats: its own history's, with the phone's "Last" lines where they are newer (F19 S7a).
    static func stats(_ stores: LedgerStores) -> CompanionStatsQueries {
        CompanionStatsQueries(base: stores.stats, companion: stores.companion)
    }

    /// Starts the program cache (F19 S7a) and the finished-workout outbox (S7b), once, over the open database and the
    /// environment's companion transport, from `resume(in:)` once the catalog is seeded (a program's slots name catalog
    /// exercises) and before the session is activated; without a transport, or before the database opens, nothing.
    /// Each of the environment's triggers reaches both: the cache reports, the outbox sends again what is not
    /// acknowledged. Each context the cache applies cues the outbox, and the Health session's notes hold each record
    /// until its outcome is known.
    func startCompanionSync() {
        guard companionSync == nil, let stores, let companion = environment.companionTransport else {
            return
        }
        let (applied, apply) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let cache = WatchProgramCache(
            programs: stores.programs, settings: stores.settings, exercises: stores.exercises,
            companion: stores.companion,
            transport: companion,
            newID: environment.newID,
            applied: { apply.yield() }
        )
        let outbox = FinishedWorkoutOutbox(companion: stores.companion, transport: companion, now: environment.now)
        let triggers = environment.companionTriggers
        let notes = healthNotes ?? AsyncStream { $0.finish() }
        let (reports, report) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let (resends, resend) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        companionSync = Task {
            await withDiscardingTaskGroup { group in
                for trigger in triggers {
                    group.addTask {
                        for await _ in trigger {
                            report.yield()
                            resend.yield()
                        }
                    }
                }
                group.addTask { await cache.run(triggers: [reports]) }
                group.addTask { await outbox.run(resends: [resends], cues: [applied], health: notes) }
            }
        }
    }
}
