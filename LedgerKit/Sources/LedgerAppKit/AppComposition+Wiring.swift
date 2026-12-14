import Dependencies
import LedgerDependencies
import LedgerDomain
import LedgerPersistence
import LedgerSync

extension AppComposition {
    /// The database is open and `host` built: makes the health store with the host's answers (`HealthHooks`), the
    /// host with the phone's Health calls over it (F20 S2), and the transport over the health store's mirrored channel
    /// and the environment's WatchConnectivity channel (F17 S7b).
    func makeLiveSync(over host: LocalWorkoutSessionActor, stores: LedgerStores) {
        let hooks = HealthHooks(
            watchTookPart: { workout in await host.hasWatchParticipant(workout) },
            onMirrorStart: { [weak self] _ in await self?.connectLiveSync() }
        )
        healthStore = environment.makeHealthStore(hooks)
        if let healthStore, environment.asksForHealth {
            healthSession = PhoneHealthSession(
                base: host,
                health: healthStore,
                programs: stores.programs,
                records: stores.workouts
            )
        }
        if let healthStore, let watchConnectivity = environment.watchConnectivity {
            transport = CompositeTransport(
                mirroring: MirroringTransport(channel: healthStore.remoteChannel, clock: environment.syncClock),
                watchConnectivity: watchConnectivity,
                clock: environment.syncClock
            )
        }
    }

    /// Connects the host to the transport and runs the transport, once (F17 S7b): from `resume(in:)`, after the
    /// recovery and before WatchConnectivity is activated, and from each mirrored start (`HealthHooks`), since a
    /// background launch that mirroring made may connect no scene. The host's link-up handshakes recover first, so a
    /// launch in the background resumes its workout too. Without a transport, or before the database opens, nothing.
    func connectLiveSync() async {
        guard liveSync == nil, let session, let transport else {
            return
        }
        liveSync = Task { await transport.run() }
        await session.connect(transport, clock: environment.syncClock)
    }

    /// The companion's tasks, from `resume(in:)` once the companion session is activated: the pusher, then the Health
    /// retry (`isForeground` asks a running one for a pass), then the pull-back, which marks both.
    func startCompanion(isForeground: Bool) {
        startProgramPusher()
        startHealthRetry(isForeground: isForeground)
        startWorkoutPullback()
    }

    /// Starts the program pusher (F19 S5), once, over the open database and the environment's companion transport,
    /// from `resume(in:)` after the companion session is activated; without a transport, or before the database opens,
    /// nothing. The phone alone pushes: the watch's composition has no pusher.
    func startProgramPusher() {
        guard programPusher == nil, let stores, let transport = environment.companionTransport else {
            return
        }
        let pusher = ProgramPusher(
            stores: ProgramPusher.Stores(
                programs: stores.programs,
                settings: stores.settings,
                exercises: stores.exercises,
                workouts: stores.workouts,
                stats: stores.stats,
                companion: stores.companion
            ),
            transport: transport,
            device: stores.deviceID,
            now: environment.now,
            calendar: .autoupdatingCurrent
        )
        let triggers = environment.companionTriggers + [workoutsTaken.stream]
        programPusher = Task { await pusher.run(triggers: triggers) }
    }

    /// Starts the workout pull-back (F19 S6a), once, as `startProgramPusher()` starts the pusher: it takes in each
    /// workout the watch finished and marks the pusher (`workoutsTaken`), whose next pass acknowledges it, and the
    /// Health retry, started just before it, whose next pass reads the workout's statistics. Without a transport,
    /// nothing.
    func startWorkoutPullback() {
        guard workoutPullback == nil, let stores, let transport = environment.companionTransport else {
            return
        }
        let now = environment.now
        let marks = workoutsTaken.continuation
        let retries = healthRetry?.requests
        let pullback = WorkoutPullback(
            stores: WorkoutPullback.Stores(
                workouts: stores.workouts,
                programs: stores.programs,
                companion: stores.companion
            ),
            transport: transport,
            device: stores.deviceID,
            recordPeer: { watch in try LocalDevice.recordPeer(watch, kind: .watch, in: stores.queue, now: now()) },
            now: now,
            taken: {
                marks.yield()
                retries?.yield()
            }
        )
        workoutPullback = Task { await pullback.run() }
    }

    /// Starts the Health statistics retry (F19 S6b), once, over the open database and the health store, beside the
    /// pull-back whose workouts it fills in: its first pass is the launch's. Once it runs, a call `isForeground`
    /// asks it for another pass, as does each record the pull-back takes. Its requests keep only the newest, so a
    /// burst costs one pass. Without a companion transport (a UI test's app) or a health store, nothing: no watch
    /// workout can arrive to wait on Health.
    func startHealthRetry(isForeground: Bool) {
        if let healthRetry {
            if isForeground {
                healthRetry.requests.yield()
            }
            return
        }
        guard let stores, let healthStore, environment.companionTransport != nil else {
            return
        }
        let retry = HealthStatsRetry(repository: stores.workouts, health: healthStore, now: environment.now)
        let (requests, request) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        healthRetry = (Task { await retry.run(requests: requests) }, request)
    }

    /// Binds the six stores (the workouts also as their Health statistics, F19 S6b), this device's id, the live
    /// workout's host (with the phone's Health calls when there is a health store, F20 S2), the haptics its cover
    /// plays and the announcements it makes (F10 S6, S7), the health store (F16 S3a), the live connection (F17 S7b)
    /// and the companion transport (F19); binds nothing until the database is open.
    /// The app binds once, process-wide, through `prepareDependencies`; the logger and the other device keys keep
    /// their live values (stubs until F20–F23).
    public func bind(_ values: inout DependencyValues) {
        if let stores {
            Self.bind(stores, into: &values)
            if let healthStore {
                values.healthStore = healthStore
            }
            if let transport {
                values.liveConnection = transport
            }
            if let companion = environment.companionTransport {
                values.companionTransport = companion
            }
        }
        if let session {
            // The phone's Health calls ride on the host's start and finish (F20 S2).
            let client: any WorkoutSessionClient = healthSession ?? session
            values.workoutSession = client
            #if DEBUG
                if let failures = environment.failedFinishes {
                    // A UI test's failing save (`UITestSaveFailures`).
                    values.workoutSession = UITestFailingFinishSession(base: client, failures: failures)
                }
            #endif
            values.haptics = LiveHaptics()
            values.announcements = LiveAnnouncements()
        }
    }

    static func bind(_ stores: LedgerStores, into values: inout DependencyValues) {
        values.exerciseRepository = stores.exercises
        values.programRepository = stores.programs
        values.workoutRepository = stores.workouts
        values.workoutHealthRepository = stores.workouts
        values.workoutEventStore = stores.events
        values.settingsRepository = stores.settings
        values.statsQueries = stores.stats
        values.dataReset = stores.reset
        values.deviceDirectory = stores.devices
        values.deviceID = stores.deviceID
    }
}
