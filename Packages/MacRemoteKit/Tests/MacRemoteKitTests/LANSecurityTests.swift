import CryptoKit
import XCTest
@testable import MacRemoteKit

final class LANSecurityTests: XCTestCase {
    private typealias Key = Curve25519.KeyAgreement.PrivateKey

    /// Runs the three handshake messages between a client and a host in memory.
    private func handshake(client clientKey: Key, host hostKey: Key, expectedHostKey: Data?)
        throws -> (client: LANHandshake.Session, host: LANHandshake.Session, seenClientKey: Data, seenHostKey: Data) {
        let client = LANHandshake.Client(identity: clientKey, expectedHostKey: expectedHostKey)
        let host = LANHandshake.Host(identity: hostKey)
        let reply = try host.reply(to: client.firstMessage)
        let (third, clientSession, seenHostKey) = try client.finish(reply)
        let (hostSession, seenClientKey) = try host.finish(third)
        return (clientSession, hostSession, seenClientKey, seenHostKey)
    }

    func testHandshakeAgreesOnKeysAndIdentities() throws {
        let clientKey = Key(), hostKey = Key()
        var (client, host, seenClient, seenHost) = try handshake(client: clientKey, host: hostKey,
                                                                 expectedHostKey: hostKey.publicKey.rawRepresentation)
        XCTAssertEqual(seenClient, clientKey.publicKey.rawRepresentation)
        XCTAssertEqual(seenHost, hostKey.publicKey.rawRepresentation)

        let toHost = try client.seal(Data("hello".utf8))
        XCTAssertEqual(try host.open(toHost), Data("hello".utf8))
        let toClient = try host.seal(Data("accepted".utf8))
        XCTAssertEqual(try client.open(toClient), Data("accepted".utf8))
        XCTAssertFalse(toHost.contains(Data("hello".utf8)), "frames must not carry plain text")
    }

    /// A rogue Bonjour service with the paired Mac's TXT id but its own key gets nothing.
    func testClientRejectsUnexpectedHostKey() {
        let paired = Key(), rogue = Key()
        XCTAssertThrowsError(try handshake(client: Key(), host: rogue, expectedHostKey: paired.publicKey.rawRepresentation)) {
            XCTAssertEqual($0 as? LANHandshake.HandshakeError, .wrongHost)
        }
    }

    /// A recorded handshake of a paired iPad cannot be replayed on a new connection.
    func testRecordedHandshakeCannotBeReplayed() throws {
        let iPad = Key(), mac = Key()
        let recorded = LANHandshake.Client(identity: iPad, expectedHostKey: nil)
        let (third, _, _) = try recorded.finish(try LANHandshake.Host(identity: mac).reply(to: recorded.firstMessage))

        let fresh = LANHandshake.Host(identity: mac)
        _ = try fresh.reply(to: recorded.firstMessage) // fresh host ephemeral key
        XCTAssertThrowsError(try fresh.finish(third))
    }

    /// Frames only open with the keys of the private key holders: a session of the same host
    /// with another client cannot read or inject.
    func testFramesDoNotOpenInAnotherSession() throws {
        let mac = Key()
        var (iPad, _, _, _) = try handshake(client: Key(), host: mac, expectedHostKey: nil)
        var (_, other, _, _) = try handshake(client: Key(), host: mac, expectedHostKey: nil)
        XCTAssertThrowsError(try other.open(try iPad.seal(Data("hello".utf8))))
    }

    func testTamperedReplayedAndReorderedFramesFail() throws {
        var (client, host, _, _) = try handshake(client: Key(), host: Key(), expectedHostKey: nil)
        let first = try client.seal(Data("one".utf8))
        let second = try client.seal(Data("two".utf8))

        var tampered = first
        tampered[0] ^= 1
        var copy = host
        XCTAssertThrowsError(try copy.open(tampered))
        copy = host
        XCTAssertThrowsError(try copy.open(second), "out of order")

        XCTAssertEqual(try host.open(first), Data("one".utf8))
        XCTAssertThrowsError(try host.open(first), "replayed")
    }

    func testFrameLengthLimit() {
        XCTAssertTrue(SecureConnection.isAcceptableFrameLength(1))
        XCTAssertTrue(SecureConnection.isAcceptableFrameLength(SecureConnection.maxFrameSize))
        XCTAssertFalse(SecureConnection.isAcceptableFrameLength(0))
        XCTAssertFalse(SecureConnection.isAcceptableFrameLength(Int(UInt32.max)))
    }

    // MARK: Pairing number

    /// The Mac cannot swap its nonce after seeing the iPad's, and a commitment made for other
    /// keys does not fit – the checks the iPad runs on `pairReveal`.
    func testCommitmentBindsNonceAndKeys() {
        let mac = Key().publicKey.rawRepresentation, iPad = Key().publicKey.rawRepresentation
        let nonce = RelayCrypto.pairingNonce()
        let commitment = RelayCrypto.commitment(hostKey: mac, clientKey: iPad, nonce: nonce)
        XCTAssertEqual(commitment, RelayCrypto.commitment(hostKey: mac, clientKey: iPad, nonce: nonce))
        XCTAssertNotEqual(commitment, RelayCrypto.commitment(hostKey: mac, clientKey: iPad, nonce: RelayCrypto.pairingNonce()))
        XCTAssertNotEqual(commitment, RelayCrypto.commitment(hostKey: Key().publicKey.rawRepresentation, clientKey: iPad, nonce: nonce))
        XCTAssertNotEqual(commitment, RelayCrypto.commitment(hostKey: mac, clientKey: Key().publicKey.rawRepresentation, nonce: nonce))
    }

    /// With both nonces in, the number is spread evenly: a fixed pair of keys does not pin it.
    func testComparisonNumberDependsOnBothNonces() {
        let mac = Key().publicKey.rawRepresentation, iPad = Key().publicKey.rawRepresentation
        let hostNonce = RelayCrypto.pairingNonce()
        let numbers = Set((0..<50).map { _ in
            RelayCrypto.comparisonCode(hostKey: mac, clientKey: iPad, nonces: RelayCrypto.pairingNonce() + hostNonce)
        })
        XCTAssertGreaterThan(numbers.count, 45)
    }

    // MARK: TOTPGuard

    func testLockoutDoublesWithEveryRound() {
        let totp = TOTP(secret: TOTP.generateSecret())
        let guardian = TOTPGuard(totp: totp)
        var now = Date()
        let wrong = totp.code(at: now) == "000000" ? "111111" : "000000"
        var expected: TimeInterval = 60
        for _ in 0..<8 {
            for _ in 0..<5 { XCTAssertEqual(guardian.check(wrong, for: .pairing, at: now), .wrongCode) }
            XCTAssertEqual(guardian.check(wrong, for: .pairing, at: now), .lockedOut)
            XCTAssertEqual(guardian.lockoutRemaining(for: .pairing, at: now), expected, accuracy: 0.001)
            now = now.addingTimeInterval(expected)
            expected = min(expected * 2, 3600)
        }
    }

    func testPairingFailuresDoNotLockSessions() {
        let totp = TOTP(secret: TOTP.generateSecret())
        let guardian = TOTPGuard(totp: totp)
        let now = Date()
        let wrong = totp.code(at: now) == "000000" ? "111111" : "000000"
        for _ in 0..<5 { _ = guardian.check(wrong, for: .pairing, at: now) }
        XCTAssertEqual(guardian.check(totp.code(at: now), for: .pairing, at: now), .lockedOut)
        XCTAssertEqual(guardian.check(totp.code(at: now), for: .session, at: now), .accepted)
        // One-time use holds across purposes.
        let later = now.addingTimeInterval(60)
        XCTAssertEqual(guardian.check(totp.code(at: later), for: .session, at: later), .accepted)
        XCTAssertEqual(guardian.check(totp.code(at: later), for: .pairing, at: later), .reused)
    }
}
