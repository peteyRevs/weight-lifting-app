#if DEBUG
    import Foundation
    import IssueReporting
    import LedgerDomain

    /// The in-memory stores, linked where one database links them: the stats read the workouts' history, and the
    /// workouts' pending health the companion store's finished logs; a
    /// materialised workout's slot updates and program updates reach the programs in the same step, and its
    /// event log is dropped in that step when the save is asked to
    /// (`WorkoutRepository.materialize(_:slotUpdates:droppingLog:)`); and a program saved with a slot naming an
    /// exercise the exercise store does not hold is refused (`unknownExercise`), as the slot's foreign key
    /// refuses it; and a switch of units converts the live programs with the settings
    /// (`SettingsRepository.switchUnits(_:)`). Built from a `Seed`, which is
    /// stored state: kept as given, without a save's checks (like a database restored as it was). A seed whose
    /// programs name exercises its catalog lacks is a state no database can hold (the slots' foreign key), so it
    /// reports an issue naming them, which fails the test that made it (finding F7-10).
    public struct InMemoryStores: Sendable {
        /// What the stores hold when they are built.
        public struct Seed: Sendable {
            /// Seeded as the bundled catalog is, at `catalogVersion`.
            public var catalog: [Exercise]
            public var catalogVersion: Int
            public var programs: [Program]
            /// Finished workouts; any other is left out.
            public var workouts: [WorkoutState]
            public var settings: Settings
            public var envelopes: [EventEnvelope]

            public init(
                catalog: [Exercise] = [],
                catalogVersion: Int = ExerciseCatalog.version,
                programs: [Program] = [],
                workouts: [WorkoutState] = [],
                settings: Settings = .default,
                envelopes: [EventEnvelope] = []
            ) {
                self.catalog = catalog
                self.catalogVersion = catalogVersion
                self.programs = programs
                self.workouts = workouts
                self.settings = settings
                self.envelopes = envelopes
            }

            /// The exercises the programs' slots name that `catalog` lacks: none for a seed a database could hold.
            public var missingExercises: Set<ExerciseID> {
                let named = Set(programs.flatMap(\.days).flatMap(\.slots).map(\.exerciseID))
                return named.subtracting(catalog.map(\.id))
            }

            /// Nothing stored: a first launch before seeding.
            public static let empty = Seed()

            /// What previews show: the bundled catalog, the spec's seed program (active), eight weeks of its
            /// history up to `Fixtures.now`, and the default settings in pounds.
            public static func preview() throws -> Seed {
                try Seed(
                    catalog: ExerciseCatalog.seed(),
                    programs: [Fixtures.seedProgram()],
                    workouts: Fixtures.history(weeks: 8),
                    settings: Fixtures.settingsLb
                )
            }
        }

        public let exercises: InMemoryExerciseRepository
        public let programs: InMemoryProgramRepository
        public let workouts: InMemoryWorkoutRepository
        public let stats: InMemoryStatsQueries
        public let settings: InMemorySettingsRepository
        public let events: InMemoryWorkoutEventStore
        /// The companion tables (F19), whose finished logs the workouts' pending health reads.
        public let companion: InMemoryCompanionStore
        /// The devices by kind (F19 S9): no watch until a test records one.
        public let devices = InMemoryDeviceDirectory()

        /// "Delete all data" over these stores (F14 S3), seeding the bundled catalog.
        public var reset: InMemoryDataReset {
            InMemoryDataReset(self)
        }

        /// - Parameter now: the stats' current time, which says which week is the current one.
        public init(seed: Seed = .empty, now: @escaping @Sendable () -> Date = { Fixtures.now }) {
            if !seed.missingExercises.isEmpty {
                let missing = seed.missingExercises.map(\.rawValue.uuidString).sorted().joined(separator: ", ")
                reportIssue("InMemoryStores: the seed's programs name exercises its catalog lacks: \(missing)")
            }
            exercises = InMemoryExerciseRepository(catalog: seed.catalog, version: seed.catalogVersion)
            programs = InMemoryProgramRepository(programs: seed.programs, exercises: exercises)
            events = InMemoryWorkoutEventStore(seed.envelopes)
            companion = InMemoryCompanionStore()
            workouts = InMemoryWorkoutRepository(
                programs: programs,
                workouts: seed.workouts,
                events: events,
                companion: companion
            )
            stats = InMemoryStatsQueries(workouts, now: now)
            settings = InMemorySettingsRepository(seed.settings, programs: programs)
        }
    }
#endif
