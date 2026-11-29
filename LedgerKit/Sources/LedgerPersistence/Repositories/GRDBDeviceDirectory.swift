import Foundation
import GRDB
import LedgerDomain

/// `DeviceDirectory` over v001's `device` table, whose rows `LocalDevice` writes.
public struct GRDBDeviceDirectory: DeviceDirectory {
    private let queue: DatabaseQueue

    public init(_ queue: DatabaseQueue) {
        self.queue = queue
    }

    /// A stored id that is not a UUID throws `LedgerPersistenceError.malformedIdentifier`, as `LocalDevice` does.
    public func watches() async throws -> Set<DeviceID> {
        try await queue.read { database in
            let sql = "SELECT id FROM device WHERE kind = ?"
            let ids = try String.fetchAll(database, sql: sql, arguments: [LocalDevice.Kind.watch.rawValue])
            return try Set(ids.map { try ColumnCodec.identifier($0) })
        }
    }
}
