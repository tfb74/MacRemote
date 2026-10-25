import CryptoKit
import Foundation

/// Short-lived tokens that let a device reconnect without the authenticator code (12 h).
/// In memory only: a restart of the Mac app asks for the code again.
public struct SessionTokens {
    public static let lifetime: TimeInterval = 12 * 60 * 60

    private var tokens: [String: (hash: Data, expires: Date)] = [:]

    public init() {}

    public mutating func issue(for deviceID: String) -> String {
        let token = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }).base64EncodedString()
        tokens[deviceID] = (Self.hash(token), Date().addingTimeInterval(Self.lifetime))
        return token
    }

    /// A token only works for the device it was issued to; the relay authenticates the device.
    public func isValid(_ token: String, for deviceID: String, at date: Date = Date()) -> Bool {
        guard let entry = tokens[deviceID], entry.expires > date else { return false }
        return entry.hash == Self.hash(token)
    }

    public mutating func revoke(for deviceID: String) {
        tokens[deviceID] = nil
    }

    private static func hash(_ token: String) -> Data {
        Data(SHA256.hash(data: Data(token.utf8)))
    }
}
