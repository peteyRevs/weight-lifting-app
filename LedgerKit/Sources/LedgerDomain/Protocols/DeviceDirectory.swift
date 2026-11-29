import Foundation

/// The devices a database knows by kind (decision B4): this install's own row, and on the phone each Apple Watch a
/// finished workout arrived from (`LocalDevice.recordPeer`, F19 S6a), recorded before that workout is saved. Today
/// reads it to say that a workout was logged on Apple Watch (F19 criterion 7).
public protocol DeviceDirectory: Sendable {
    /// The ids of the stored devices of the watch kind. A workout whose `originDevice` is one of them was started on
    /// Apple Watch; an origin no row names (a fixture's) is no watch.
    func watches() async throws -> Set<DeviceID>
}
