import CryptoKit
import Foundation

/// Key exchange of the LAN signaling connection (D20), kept free of I/O so it can be tested.
///
/// Three messages, Noise-like:
/// 1. client → host: client ephemeral key
/// 2. host → client: host ephemeral key, host long-term key
/// 3. client → host: client long-term key, encrypted
///
/// The traffic keys mix ee, es and se Diffie-Hellman results, so only the holder of the host's
/// private key can read what the client sends, and only the holder of the client's private key
/// can produce frames the host accepts. Fresh ephemeral keys per connection prevent replays.
public enum LANHandshake {
    public enum HandshakeError: Error, Equatable {
        case malformed
        /// The host's long-term key is not the one of the paired Mac.
        case wrongHost
        case decryptionFailed
    }

    static let keyLength = 32
    private static let salt = Data("macremote-lan-v1".utf8)

    /// Encrypts and decrypts frames after the handshake; nonces are per-direction counters,
    /// so a dropped, replayed or reordered frame fails to open.
    public struct Session {
        let sendKey: SymmetricKey
        let receiveKey: SymmetricKey
        private var sendCounter: UInt64 = 0
        private var receiveCounter: UInt64 = 0

        init(sendKey: SymmetricKey, receiveKey: SymmetricKey) {
            self.sendKey = sendKey
            self.receiveKey = receiveKey
        }

        public mutating func seal(_ plaintext: Data) throws -> Data {
            let box = try ChaChaPoly.seal(plaintext, using: sendKey, nonce: Self.nonce(sendCounter))
            sendCounter += 1
            return Data(box.ciphertext) + box.tag
        }

        public mutating func open(_ frame: Data) throws -> Data {
            guard frame.count >= 16 else { throw HandshakeError.malformed }
            let box = try ChaChaPoly.SealedBox(nonce: Self.nonce(receiveCounter),
                                               ciphertext: frame.dropLast(16), tag: frame.suffix(16))
            let plaintext = try ChaChaPoly.open(box, using: receiveKey)
            receiveCounter += 1
            return plaintext
        }

        private static func nonce(_ counter: UInt64) -> ChaChaPoly.Nonce {
            var bigEndian = counter.bigEndian
            // 12 bytes: 4 zero bytes, then the counter
            return try! ChaChaPoly.Nonce(data: Data(count: 4) + Data(bytes: &bigEndian, count: 8))
        }
    }

    public final class Client {
        private let identity: Curve25519.KeyAgreement.PrivateKey
        private let expectedHostKey: Data?
        private let ephemeral: Curve25519.KeyAgreement.PrivateKey

        /// `expectedHostKey` is the paired Mac's key; nil only while pairing, when the
        /// number comparison checks the key instead.
        public convenience init(identity: Curve25519.KeyAgreement.PrivateKey, expectedHostKey: Data?) {
            self.init(identity: identity, expectedHostKey: expectedHostKey, ephemeral: .init())
        }

        /// Fixed ephemeral key, only for the protocol test vectors (docs/PROTOCOL.md).
        init(identity: Curve25519.KeyAgreement.PrivateKey, expectedHostKey: Data?,
             ephemeral: Curve25519.KeyAgreement.PrivateKey) {
            self.identity = identity
            self.expectedHostKey = expectedHostKey
            self.ephemeral = ephemeral
        }

        public var firstMessage: Data { ephemeral.publicKey.rawRepresentation }

        /// Takes message 2; returns message 3, the session and the host's long-term key.
        public func finish(_ reply: Data) throws -> (message: Data, session: Session, hostKey: Data) {
            guard reply.count == 2 * keyLength else { throw HandshakeError.malformed }
            let hostEphemeral = reply.prefix(keyLength)
            let hostKey = Data(reply.suffix(keyLength))
            if let expectedHostKey, expectedHostKey != hostKey { throw HandshakeError.wrongHost }

            let ee = try dh(ephemeral, hostEphemeral)
            let es = try dh(ephemeral, hostKey)
            let transcript = firstMessage + hostEphemeral + hostKey
            let staticKey = SymmetricKey(data: derive(ee + es, info: transcript, count: keyLength))
            let identityKey = identity.publicKey.rawRepresentation
            let sealed = try ChaChaPoly.seal(identityKey, using: staticKey, nonce: zeroNonce, authenticating: transcript)

            let se = try dh(identity, hostEphemeral)
            let keys = derive(ee + es + se, info: transcript + identityKey, count: 2 * keyLength)
            let session = Session(sendKey: SymmetricKey(data: keys.prefix(keyLength)),
                                  receiveKey: SymmetricKey(data: keys.suffix(keyLength)))
            return (Data(sealed.ciphertext) + sealed.tag, session, hostKey)
        }
    }

    public final class Host {
        private let identity: Curve25519.KeyAgreement.PrivateKey
        private let ephemeral: Curve25519.KeyAgreement.PrivateKey
        private var clientEphemeral: Data?

        public convenience init(identity: Curve25519.KeyAgreement.PrivateKey) {
            self.init(identity: identity, ephemeral: .init())
        }

        /// Fixed ephemeral key, only for the protocol test vectors (docs/PROTOCOL.md).
        init(identity: Curve25519.KeyAgreement.PrivateKey, ephemeral: Curve25519.KeyAgreement.PrivateKey) {
            self.identity = identity
            self.ephemeral = ephemeral
        }

        /// Takes message 1, returns message 2.
        public func reply(to first: Data) throws -> Data {
            guard first.count == keyLength else { throw HandshakeError.malformed }
            clientEphemeral = first
            return ephemeral.publicKey.rawRepresentation + identity.publicKey.rawRepresentation
        }

        /// Takes message 3; returns the session and the client's long-term key. The key is only
        /// proven once a frame from the client opens with this session.
        public func finish(_ third: Data) throws -> (session: Session, clientKey: Data) {
            guard let clientEphemeral, third.count == keyLength + 16 else { throw HandshakeError.malformed }
            let ee = try dh(ephemeral, clientEphemeral)
            let es = try dh(identity, clientEphemeral)
            let transcript = clientEphemeral + ephemeral.publicKey.rawRepresentation + identity.publicKey.rawRepresentation
            let staticKey = SymmetricKey(data: derive(ee + es, info: transcript, count: keyLength))
            let clientKey: Data
            do {
                let box = try ChaChaPoly.SealedBox(nonce: zeroNonce, ciphertext: third.prefix(keyLength),
                                                   tag: third.suffix(16))
                clientKey = try ChaChaPoly.open(box, using: staticKey, authenticating: transcript)
            } catch {
                throw HandshakeError.decryptionFailed
            }

            let se = try dh(ephemeral, clientKey)
            let keys = derive(ee + es + se, info: transcript + clientKey, count: 2 * keyLength)
            let session = Session(sendKey: SymmetricKey(data: keys.suffix(keyLength)),
                                  receiveKey: SymmetricKey(data: keys.prefix(keyLength)))
            return (session, clientKey)
        }
    }

    private static let zeroNonce = try! ChaChaPoly.Nonce(data: Data(count: 12))

    private static func dh(_ key: Curve25519.KeyAgreement.PrivateKey, _ publicKey: Data) throws -> Data {
        do {
            let theirs = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey)
            let secret = try key.sharedSecretFromKeyAgreement(with: theirs).withUnsafeBytes { Data($0) }
            // A low-order public key yields an all-zero secret; refuse it outright.
            guard secret.contains(where: { $0 != 0 }) else { throw HandshakeError.malformed }
            return secret
        } catch {
            throw HandshakeError.malformed
        }
    }

    private static func derive(_ material: Data, info: Data, count: Int) -> Data {
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: material), salt: salt,
                                         info: info, outputByteCount: count)
        return key.withUnsafeBytes { Data($0) }
    }
}
