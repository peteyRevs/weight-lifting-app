import Dependencies
import Foundation
import LedgerDependencies
import LedgerDomain
import LedgerPersistence
import LedgerSync

/// The watch's half of F19's companion sync in the composition: the transport bound, the program cache run, and the
/// stats that read the phone's "Last" lines.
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

    /// Starts the program cache (F19 S7a), once, over the open database and the environment's companion transport,
    /// from `resume(in:)` once the catalog is seeded (a program's slots name catalog exercises) and before the session
    /// is activated; without a transport, or before the database opens, nothing.
    func startProgramCache() {
        guard programCache == nil, let stores, let companion = environment.companionTransport else {
            return
        }
        let cache = WatchProgramCache(
            programs: stores.programs, settings: stores.settings, exercises: stores.exercises,
            companion: stores.companion,
            transport: companion,
            newID: environment.newID
        )
        let triggers = environment.companionTriggers
        programCache = Task { await cache.run(triggers: triggers) }
    }
}
