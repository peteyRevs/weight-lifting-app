import Dependencies
@testable import FeatureToday
import Foundation
import LedgerDomain
import LedgerTestSupport
import Testing

/// F19 criterion 7: a workout the watch finished reaches Today as the phone's pull-back stores it, its watch recorded
/// first (`LocalDevice.recordPeer`), then the workout. Waits by observing the store, never by time.
@MainActor
@Suite("TodayStore: logged on Apple Watch", .tags(.feature), .timeLimit(.minutes(1)))
struct TodayStoreWatchTests {
    static let watch = DeviceID(Fixtures.uuid(9100))

    /// Today's Lower A, finished, started on `origin`.
    static func lowerA(_ number: Int, origin: DeviceID) throws -> WorkoutState {
        var workout = try TodayStoreTests.finishedLowerA(number, startedAt: Fixtures.date(2026, 9, 16, hour: 4))
        workout.originDevice = origin
        return workout
    }

    @Test("A workout from the watch stored while Today is open flips the card to Logged, on Apple Watch")
    func watchWorkoutArrives_showsLoggedOnAppleWatch() async throws {
        let scene = try TodayScene()
        let task = await scene.running()
        #expect(scene.store.model?.card.kind == "upNext")
        let done = try Self.lowerA(60, origin: Self.watch)
        scene.stores.devices.recordWatch(Self.watch)
        try await scene.stores.workouts.materialize(done, slotUpdates: [])
        await eventually { scene.store.model?.card.kind == "logged" }
        #expect(scene.store.model?.card.logged?.source == "Logged on Apple Watch")
        #expect(scene.store.model?.card.logged?.action.route == .openWorkout(done.id))
        task.cancel()
    }

    @Test("A workout from the phone shows Logged with no watch line, though the phone knows a watch")
    func phoneWorkout_showsNoWatchLine() async throws {
        let scene = try TodayScene()
        scene.stores.devices.recordWatch(Self.watch)
        let task = await scene.running()
        try await scene.stores.workouts.materialize(Self.lowerA(61, origin: Fixtures.deviceID), slotUpdates: [])
        await eventually { scene.store.model?.card.kind == "logged" }
        #expect(scene.store.model?.card.logged?.source == nil)
        task.cancel()
    }

    @Test("A watch that cannot be read shows the failure, as any read of Today's does")
    func watchesUnreadable_fails() async throws {
        let scene = try TodayScene { $0.deviceDirectory = UnreadableDevices() }
        let task = await scene.running()
        #expect(scene.store.isFailed)
        task.cancel()
    }
}

/// A device directory whose read always fails.
private struct UnreadableDevices: DeviceDirectory {
    struct Unreadable: Error {}

    func watches() async throws -> Set<DeviceID> {
        throw Unreadable()
    }
}
