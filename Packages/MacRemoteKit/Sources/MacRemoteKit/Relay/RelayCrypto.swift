import CryptoKit
import Foundation

/// Short codes shown on the Mac and typed on the iPad. No 0/O/1/I to avoid typos.
public enum PairingCode {
    static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    public static let length = 8

    public static func generate() -> String {
        String((0..<length).map { _ in alphabet.randomElement()! })
    }

    /// Accepts any case and separators ("abcd-2345" → "ABCD2345"); nil if not a valid code.
    public static func normalize(_ input: String) -> String? {
        let code = input.uppercased().filter { alphabet.contains($0) }
        return code.count == length ? code : nil
    }

    /// "ABCD2345" → "ABCD-2345"
    public static func display(_ code: String) -> String {
        code.count == length ? "\(code.prefix(4))-\(code.suffix(4))" : code
    }
}

/// Key agreement and encryption between two paired devices (D13).
public enum RelayCrypto {
    /// Shared symmetric key of a device pair, identical on both sides.
    public static func sharedKey(myKey: Curve25519.KeyAgreement.PrivateKey, theirPublicKey: Data) throws -> SymmetricKey {
        let theirs = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: theirPublicKey)
        let secret = try myKey.sharedSecretFromKeyAgreement(with: theirs)
        return secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("macremote".utf8),
                                              sharedInfo: Data("relay-v1".utf8), outputByteCount: 32)
    }

    /// The number both screens show during pairing (D14). Derived from both public keys, so a
    /// man in the middle – who has to swap keys – produces different numbers on the two devices.
    public static func comparisonCode(hostKey: Data, clientKey: Data) -> String {
        let digest = SHA256.hash(data: Data("compare-v1".utf8) + hostKey + clientKey)
        let value = digest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000
        let digits = String(format: "%06d", value)
        return "\(digits.prefix(3)) \(digits.suffix(3))"
    }

    /// Secret, unguessable ID of the message stream a device writes to its peer.
    public static func streamID(key: SymmetricKey, senderID: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("stream:\(senderID)".utf8), using: key)
        return Data(mac).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The record name is authenticated too, so a box cannot be replayed under another sequence number.
    public static func seal(_ plaintext: Data, key: SymmetricKey, recordName: String) throws -> Data {
        try ChaChaPoly.seal(plaintext, using: key, authenticating: Data(recordName.utf8)).combined
    }

    public static func open(_ box: Data, key: SymmetricKey, recordName: String) throws -> Data {
        try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: box), using: key, authenticating: Data(recordName.utf8))
    }
}
