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

/// What the Keychain said about one entry.
enum KeychainLookup: Equatable {
    case found(Data)
    case notFound
    /// Locked Keychain, missing entitlement, …: the entry may exist, so it must not be replaced.
    case failed(OSStatus)
}

/// Where `PeerStore` keeps its entries; the Keychain, or a fake in tests.
protocol PeerStoreBacking: AnyObject {
    func load(_ account: String) -> KeychainLookup
    /// Adds a new entry; never replaces one. `errSecDuplicateItem` when it exists.
    func add(_ data: Data, as account: String) -> OSStatus
    /// Replaces an entry, or adds it when there is none.
    func save(_ data: Data, as account: String) -> OSStatus
    func delete(_ account: String)
}

/// Persists this device's identity key and its paired peers in the Keychain.
///
/// New values are only created when the Keychain says an entry does not exist. Any other error
/// (locked Keychain, missing entitlement) never overwrites what is stored: the identity and the
/// authenticator secret are then temporary for this run, and pairings cannot be changed.
public enum PeerStore {
    static var backing: PeerStoreBacking = KeychainBacking()
    private static let lock = NSLock()
    private static var cachedIdentity: Curve25519.KeyAgreement.PrivateKey?

    /// Loaded once per run, so the LAN listener and the relay always use the same key.
    public static func identityKey() -> Curve25519.KeyAgreement.PrivateKey {
        lock.lock()
        defer { lock.unlock() }
        if let cachedIdentity { return cachedIdentity }
        let identity: Curve25519.KeyAgreement.PrivateKey
        switch backing.load("identity") {
        case let .found(data):
            if let stored = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data) {
                identity = stored
            } else {
                // Unusable as a key: nothing can ever use it, so a new one replaces it.
                Log.signaling.error("Stored identity key is malformed, creating a new one")
                identity = Curve25519.KeyAgreement.PrivateKey()
                _ = backing.save(identity.rawRepresentation, as: "identity")
            }
        case .notFound:
            identity = createOnce(Curve25519.KeyAgreement.PrivateKey(), data: \.rawRepresentation, as: "identity",
                                  decode: { try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: $0) })
        case let .failed(status):
            Log.signaling.error("Keychain read of the identity failed (\(status)); using a temporary key for this run")
            identity = Curve25519.KeyAgreement.PrivateKey()
        }
        cachedIdentity = identity
        return identity
    }

    static func forgetCachedIdentity() {
        lock.lock()
        cachedIdentity = nil
        lock.unlock()
    }

    /// The paired devices; empty when the Keychain can't be read (see `upsert`).
    public static func peers() -> [PairedPeer] {
        guard case let .found(data) = backing.load("peers") else { return [] }
        return (try? JSONDecoder().decode([PairedPeer].self, from: data)) ?? []
    }

    /// False when the stored list could not be read: writing would lose the other pairings.
    @discardableResult
    public static func upsert(_ peer: PairedPeer) -> Bool {
        guard var all = storedPeers() else { return false }
        all.removeAll { $0.id == peer.id }
        all.append(peer)
        return store(all)
    }

    @discardableResult
    public static func remove(id: String) -> Bool {
        guard let all = storedPeers() else { return false }
        return store(all.filter { $0.id != id })
    }

    /// The Mac's authenticator secret (D13), created on first use.
    public static func totpSecret() -> Data {
        switch backing.load("totp") {
        case let .found(secret):
            return secret
        case .notFound:
            return createOnce(TOTP.generateSecret(), data: { $0 }, as: "totp", decode: { $0 })
        case let .failed(status):
            // Codes won't match this run, but every authenticator entry stays valid.
            Log.signaling.error("Keychain read of the authenticator secret failed (\(status)); using a temporary one")
            return TOTP.generateSecret()
        }
    }

    /// Invalidates every authenticator entry made for the old secret. `nil` if the Keychain
    /// could not store the new one: the old secret stays valid, also after a restart.
    public static func resetTOTPSecret() -> Data? {
        let secret = TOTP.generateSecret()
        let status = backing.save(secret, as: "totp")
        guard status == errSecSuccess else {
            Log.signaling.error("Keychain save of the new authenticator secret failed (\(status))")
            return nil
        }
        return secret
    }

    /// Small secrets such as the Cloudflare TURN token (D16). Empty string removes the value.
    public static func secret(_ name: String) -> String? {
        guard case let .found(data) = backing.load("secret.\(name)") else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static func setSecret(_ value: String, for name: String) {
        if value.isEmpty {
            backing.delete("secret.\(name)")
        } else {
            _ = backing.save(Data(value.utf8), as: "secret.\(name)")
        }
    }

    /// The stored list, `[]` when there is none, nil when it can't be read or decoded.
    private static func storedPeers() -> [PairedPeer]? {
        switch backing.load("peers") {
        case let .found(data):
            guard let peers = try? JSONDecoder().decode([PairedPeer].self, from: data) else {
                Log.signaling.error("Stored pairings are unreadable; not changing them")
                return nil
            }
            return peers
        case .notFound:
            return []
        case let .failed(status):
            Log.signaling.error("Keychain read of the pairings failed (\(status)); not changing them")
            return nil
        }
    }

    private static func store(_ peers: [PairedPeer]) -> Bool {
        guard let data = try? JSONEncoder().encode(peers) else { return false }
        return backing.save(data, as: "peers") == errSecSuccess
    }

    /// Adds a value that did not exist. If one appeared meanwhile, that one wins.
    private static func createOnce<Value>(_ value: Value, data: (Value) -> Data, as account: String,
                                          decode: (Data) -> Value?) -> Value {
        let status = backing.add(data(value), as: account)
        if status == errSecDuplicateItem, case let .found(stored) = backing.load(account), let existing = decode(stored) {
            return existing
        }
        if status != errSecSuccess { Log.signaling.error("Keychain add of \(account, privacy: .public) failed: \(status)") }
        return value
    }
}

final class KeychainBacking: PeerStoreBacking {
    private let service = "com.felixbaumann.macremote"

    private func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    func load(_ account: String) -> KeychainLookup {
        var query = query(account)
        query[kSecReturnData as String] = true
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { return .failed(errSecDecode) }
            return .found(data)
        case errSecItemNotFound:
            return .notFound
        default:
            return .failed(status)
        }
    }

    func add(_ data: Data, as account: String) -> OSStatus {
        var add = query(account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil)
    }

    func save(_ data: Data, as account: String) -> OSStatus {
        let status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else {
            if status != errSecSuccess { Log.signaling.error("Keychain update failed: \(status)") }
            return status
        }
        let addStatus = add(data, as: account)
        if addStatus != errSecSuccess { Log.signaling.error("Keychain add failed: \(addStatus)") }
        return addStatus
    }

    func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}
