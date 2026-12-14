import Foundation
import LedgerDependencies
import LedgerDomain
import LedgerPersistence
import LedgerSync
import SwiftUI

extension AppComposition {
    /// What the launch touches outside itself, so a test runs it on a temporary directory with stand-ins.
    struct Environment {
        var databaseURL: URL
        var now: @Sendable () -> Date
        var newID: @Sendable () -> UUID
        var logger: LedgerLogger
        /// Receives each `LaunchEvent` as it happens.
        var record: (LaunchEvent) -> Void
        var assignMirroringHandler: () -> Void
        var activateCompanionSession: () -> Void
        /// Whether opening the database binds the keys process-wide (`prepareDependencies`): the app only. A
        /// test binds with `withDependencies { composition.bind(&$0) }`.
        var preparesDependencies: Bool
        /// When this process started (`ProcessStart`), where launch-to-first-frame begins.
        var processStart: Date?
        /// The seconds `now` and `processStart` are moved by, when a UI test asked for a date (`UITestClock`).
        var clockOffset: TimeInterval?
        /// How many calls of the session's `finish` fail, when a UI test asked for that (`UITestSaveFailures`).
        var failedFinishes: Int?
        /// Whether a UI test asked for the seed program (`UITestProgram`).
        var seedsUITestProgram = false
        /// The weeks of the seed program's workouts a UI test asked for (`UITestHistory`), saved after it.
        var uiTestHistoryWeeks: Int?
        /// What a new install's settings start from (decision #15): the region's in the app, a US iPhone's under a UI
        /// test (`UITestRegion`). Nil seeds nothing, so a test's composition keeps `Settings.default` unless it asks
        /// for a region.
        var regionalSettings: LedgerDomain.Settings?
        /// The appearance a UI test asked for (`UITestAppearance`); nil follows the device.
        var colorScheme: ColorScheme?
        /// Makes the phone's HealthKit store over the mirroring handler's sessions (F16 S3a), once, when the
        /// database opens, with the host's answers (F17 S7b); nil binds none.
        var makeHealthStore: (HealthHooks) -> (any HealthStore)? = { _ in nil }
        /// The live workout's WatchConnectivity channel (the activator's transport); nil connects no live sync.
        var watchConnectivity: (any LiveWorkoutTransport)?
        /// The companion payloads over WatchConnectivity (the activator's `companion`, F19); nil binds none.
        var companionTransport: (any CompanionTransport)?
        /// What makes the program pusher push again besides the stores' changes (F19 S5): the session's state changes
        /// and the day's.
        var companionTriggers: [AsyncStream<Void>] = []
        /// The live transports' and the host's timers.
        var syncClock: any Clock<Duration> = ContinuousClock()
        /// Whether the phone's start asks for Health sharing and its finish saves to Health (F20 S2): not under a UI
        /// test, whose simulator would show HealthKit's sheet over every first start.
        var asksForHealth = true

        /// The app's database, or a new one in a temporary directory for each UI-test launch.
        static func databaseURL(isUITest: Bool) -> URL {
            isUITest
                ? URL.temporaryDirectory.appending(path: "LedgerUITest-\(UUID().uuidString)/ledger.sqlite")
                : LedgerStores.defaultURL
        }

        static func live(arguments: [String]) -> Environment {
            let launchLogger = LedgerLogger(category: "launch")
            let health = liveHealth()
            let isUITest = arguments.contains("-LEDGER_UITEST")
            #if canImport(WatchConnectivity)
                let activator = CompanionSessionActivator()
                let liveChannel: (any LiveWorkoutTransport)? = activator.transport
                // A UI test's app never sends to a real watch: no transport, so no pusher, and the key keeps its stub,
                // which reads as unpaired (F19 S5).
                let (companion, triggers): ((any CompanionTransport)?, [AsyncStream<Void>]) =
                    (isUITest ? nil : activator.companion, [activator.stateChanges, ProgramPusher.dayChanges()])
            #else
                let liveChannel: (any LiveWorkoutTransport)? = nil
                let (companion, triggers): ((any CompanionTransport)?, [AsyncStream<Void>]) = (nil, [])
            #endif
            let offset = UITestClock.liveOffset(arguments: arguments)
            return Environment(
                databaseURL: databaseURL(isUITest: isUITest),
                now: { Date().addingTimeInterval(offset ?? 0) },
                newID: { UUID() },
                logger: launchLogger,
                record: { event in launchLogger.log.debug("Launch: \(String(describing: event), privacy: .public)") },
                assignMirroringHandler: health.assignHandler,
                activateCompanionSession: {
                    #if canImport(WatchConnectivity)
                        activator.activate()
                    #endif
                },
                preparesDependencies: true,
                processStart: ProcessStart.date()?.addingTimeInterval(offset ?? 0),
                clockOffset: offset,
                failedFinishes: UITestSaveFailures.liveCount(arguments: arguments),
                seedsUITestProgram: UITestProgram.liveSeeds(arguments: arguments),
                uiTestHistoryWeeks: UITestHistory.liveWeeks(arguments: arguments),
                regionalSettings: UITestRegion.liveSettings(isUITest: isUITest),
                colorScheme: UITestAppearance.liveColorScheme(arguments: arguments),
                makeHealthStore: health.makeStore,
                watchConnectivity: liveChannel,
                companionTransport: companion,
                companionTriggers: triggers,
                asksForHealth: !isUITest
            )
        }
    }
}
