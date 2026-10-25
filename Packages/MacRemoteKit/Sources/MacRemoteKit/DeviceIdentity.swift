import Foundation

/// Stable random ID of this installation. Used as trust key on the host and as
/// mailbox address in CloudKit signaling.
public enum DeviceIdentity {
    private static let key = "deviceID"

    public static var current: String {
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }
}
