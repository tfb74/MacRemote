import CryptoKit
import Foundation
import Security

/// A device this one is paired with.
public struct PairedPeer: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public let publicKey: Data
    /// Record name of the Mac's presence heartbeat (empty for iPads/iPhones).
    public let presenceRecord: String
    /// iPad side: false until the Mac confirmed the pairing.
    public var confirmed: Bool

    public init(id: String, name: String, publicKey: Data, presenceRecord: String, confirmed: Bool) {
        self.id = id
        self.name = name
        self.publicKey = publicKey
        self.presenceRecord = presenceRecord
        self.confirmed = confirmed
    }
}

/// Persists this device's identity key and its paired peers in the Keychain.
public enum PeerStore {
    private static let service = "com.felixbaumann.macremote"

    public static func identityKey() -> Curve25519.KeyAgreement.PrivateKey {
        if let data = load("identity"), let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data) {
            return key
        }
        let key = Curve25519.KeyAgreement.PrivateKey()
        save(key.rawRepresentation, as: "identity")
        return key
    }

    public static func peers() -> [PairedPeer] {
        guard let data = load("peers") else { return [] }
        return (try? JSONDecoder().decode([PairedPeer].self, from: data)) ?? []
    }

    public static func upsert(_ peer: PairedPeer) {
        var all = peers().filter { $0.id != peer.id }
        all.append(peer)
        store(all)
    }

    public static func remove(id: String) {
        store(peers().filter { $0.id != id })
    }

    /// The Mac's authenticator secret (D13), created on first use.
    public static func totpSecret() -> Data {
        if let secret = load("totp") { return secret }
        return resetTOTPSecret()
    }

    /// Invalidates every authenticator entry made for the old secret.
    @discardableResult
    public static func resetTOTPSecret() -> Data {
        let secret = TOTP.generateSecret()
        save(secret, as: "totp")
        return secret
    }

    /// Small secrets such as the Cloudflare TURN token (D16). Empty string removes the value.
    public static func secret(_ name: String) -> String? {
        load("secret.\(name)").map { String(decoding: $0, as: UTF8.self) }
    }

    public static func setSecret(_ value: String, for name: String) {
        if value.isEmpty {
            SecItemDelete(query("secret.\(name)") as CFDictionary)
        } else {
            save(Data(value.utf8), as: "secret.\(name)")
        }
    }

    private static func store(_ peers: [PairedPeer]) {
        if let data = try? JSONEncoder().encode(peers) { save(data, as: "peers") }
    }

    // MARK: Keychain

    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    private static func load(_ account: String) -> Data? {
        var query = query(account)
        query[kSecReturnData as String] = true
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    private static func save(_ data: Data, as account: String) {
        let base = query(account)
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else {
            if status != errSecSuccess { Log.signaling.error("Keychain update failed: \(status)") }
            return
        }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        if addStatus != errSecSuccess { Log.signaling.error("Keychain add failed: \(addStatus)") }
    }
}
