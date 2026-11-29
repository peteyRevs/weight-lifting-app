#if DEBUG
    import Foundation
    import LedgerDomain
    import Synchronization

    /// `DeviceDirectory` in memory: the watches a test records, as `LocalDevice.recordPeer` records the paired watch.
    public final class InMemoryDeviceDirectory: DeviceDirectory {
        private let stored: Mutex<Set<DeviceID>>

        public init(watches: Set<DeviceID> = []) {
            stored = Mutex(watches)
        }

        /// Records `watch` as a device of the watch kind; recording it again changes nothing.
        public func recordWatch(_ watch: DeviceID) {
            _ = stored.withLock { $0.insert(watch) }
        }

        public func watches() async throws -> Set<DeviceID> {
            stored.withLock { $0 }
        }
    }
#endif
