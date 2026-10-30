import CryptoKit
import XCTest
@testable import MacRemoteKit

final class RelaySecurityTests: XCTestCase {
    /// RFC 6238 Appendix B test vectors (SHA1, 8 digits, secret "12345678901234567890").
    func testTOTPMatchesRFCVectors() {
        let totp = TOTP(secret: Data("12345678901234567890".utf8), digits: 8)
        let vectors: [(TimeInterval, String)] = [
            (59, "94287082"), (1_111_111_109, "07081804"), (1_111_111_111, "14050471"),
            (1_234_567_890, "89005924"), (2_000_000_000, "69279037"), (20_000_000_000, "65353130"),
        ]
        for (time, expected) in vectors {
            XCTAssertEqual(totp.code(at: Date(timeIntervalSince1970: time)), expected, "t=\(time)")
        }
    }

    func testTOTPAllowsOneStepDrift() {
        let totp = TOTP(secret: TOTP.generateSecret())
        let now = Date()
        XCTAssertNotNil(totp.matchingStep(for: totp.code(at: now.addingTimeInterval(-30)), at: now))
        XCTAssertNotNil(totp.matchingStep(for: totp.code(at: now.addingTimeInterval(30)), at: now))
        XCTAssertNil(totp.matchingStep(for: totp.code(at: now.addingTimeInterval(-120)), at: now))
    }

    func testGuardRejectsReuseAndLocksOut() {
        let totp = TOTP(secret: TOTP.generateSecret())
        let guardian = TOTPGuard(totp: totp)
        let now = Date()
        let code = totp.code(at: now)
        XCTAssertEqual(guardian.check(code, at: now), .accepted)
        XCTAssertEqual(guardian.check(code, at: now), .reused)

        let wrong = code == "000000" ? "111111" : "000000"
        for _ in 0..<5 { XCTAssertEqual(guardian.check(wrong, at: now), .wrongCode) }
        XCTAssertEqual(guardian.check(totp.code(at: now.addingTimeInterval(30)), at: now), .lockedOut)
        XCTAssertEqual(guardian.check(totp.code(at: now.addingTimeInterval(90)), at: now.addingTimeInterval(90)), .accepted)
    }

    func testBase32RoundTripAndURI() {
        XCTAssertEqual(Base32.encode(Data("foobar".utf8)), "MZXW6YTBOI") // RFC 4648 vector
        let secret = TOTP.generateSecret()
        XCTAssertEqual(Base32.decode(Base32.encode(secret)), secret)
        let uri = TOTP(secret: secret).provisioningURI(account: "MacBook")
        XCTAssertTrue(uri.hasPrefix("otpauth://totp/MacRemote:MacBook?secret="))
    }

    func testPairingCodeNormalization() {
        XCTAssertEqual(PairingCode.normalize("abcd-2345"), "ABCD2345")
        XCTAssertNil(PairingCode.normalize("ABCD-0123")) // 0 and 1 are not in the alphabet
        XCTAssertEqual(PairingCode.display("ABCD2345"), "ABCD-2345")
        XCTAssertNotNil(PairingCode.normalize(PairingCode.generate()))
    }

    func testComparisonCodeDependsOnBothKeys() {
        let host = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        let client = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        let attacker = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        let nonces = RelayCrypto.pairingNonce()
        let code = RelayCrypto.comparisonCode(hostKey: host, clientKey: client, nonces: nonces)
        XCTAssertEqual(code, RelayCrypto.comparisonCode(hostKey: host, clientKey: client, nonces: nonces))
        XCTAssertNotEqual(code, RelayCrypto.comparisonCode(hostKey: host, clientKey: client, nonces: RelayCrypto.pairingNonce()))
        XCTAssertEqual(code.count, 7) // "123 456"
        XCTAssertNotEqual(code, RelayCrypto.comparisonCode(hostKey: attacker, clientKey: client, nonces: nonces))
    }

    func testSessionTokensAreDeviceBoundAndExpire() {
        var tokens = SessionTokens()
        let token = tokens.issue(for: "ipad")
        XCTAssertTrue(tokens.isValid(token, for: "ipad"))
        XCTAssertFalse(tokens.isValid(token, for: "other-device"))
        XCTAssertFalse(tokens.isValid("guess", for: "ipad"))
        XCTAssertFalse(tokens.isValid(token, for: "ipad", at: Date().addingTimeInterval(SessionTokens.lifetime + 1)))
        tokens.revoke(for: "ipad")
        XCTAssertFalse(tokens.isValid(token, for: "ipad"))
    }

    func testBothSidesDeriveTheSameKeyAndStreams() throws {
        let mac = Curve25519.KeyAgreement.PrivateKey()
        let ipad = Curve25519.KeyAgreement.PrivateKey()
        let onMac = try RelayCrypto.sharedKey(myKey: mac, theirPublicKey: ipad.publicKey.rawRepresentation)
        let onIPad = try RelayCrypto.sharedKey(myKey: ipad, theirPublicKey: mac.publicKey.rawRepresentation)
        XCTAssertEqual(RelayCrypto.streamID(key: onMac, senderID: "ipad"), RelayCrypto.streamID(key: onIPad, senderID: "ipad"))
        XCTAssertNotEqual(RelayCrypto.streamID(key: onMac, senderID: "ipad"), RelayCrypto.streamID(key: onMac, senderID: "mac"))

        let box = try RelayCrypto.seal(Data("hi".utf8), key: onIPad, recordName: "m-1")
        XCTAssertEqual(try RelayCrypto.open(box, key: onMac, recordName: "m-1"), Data("hi".utf8))
        XCTAssertThrowsError(try RelayCrypto.open(box, key: onMac, recordName: "m-2"))
    }
}
