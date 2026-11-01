import XCTest
@testable import MacRemoteKit

/// Checks for values the other side controls (D27).
final class HardeningTests: XCTestCase {
    func testDisplayNameDropsInvisibleAndDirectionCharacters() {
        XCTAssertEqual(DisplayName.sanitized("Felix’ iPad"), "Felix’ iPad")
        XCTAssertEqual(DisplayName.sanitized("iPad\n\nClick “Numbers match”"), "iPad Click “Numbers match”")
        XCTAssertEqual(DisplayName.sanitized("evil\u{202E}dapi"), "evil dapi")
        XCTAssertEqual(DisplayName.sanitized("a\u{200B}b\u{0007}c"), "a b c")
        XCTAssertEqual(DisplayName.sanitized("   \n\t "), "?")
        let long = DisplayName.sanitized(String(repeating: "x", count: 500))
        XCTAssertEqual(long.count, DisplayName.maxLength)
        XCTAssertTrue(long.hasSuffix("…"))
    }

    func testOnlyCloudflareIceServersAreTrusted() {
        let servers = [
            IceServerConfig(urls: ["turn:turn.cloudflare.com:3478?transport=udp", "turns:turn.cloudflare.com:5349?transport=tcp",
                                   "turn:192.168.1.1:22", "turn:evil.example.com:3478", "http://turn.cloudflare.com",
                                   "turn:cloudflare.com.evil.example:3478"],
                            username: "u", credential: "c"),
            IceServerConfig(urls: ["stun:10.0.0.1:3478"]),
        ]
        let trusted = IceServerConfig.trusted(servers)
        XCTAssertEqual(trusted, [IceServerConfig(urls: ["turn:turn.cloudflare.com:3478?transport=udp",
                                                        "turns:turn.cloudflare.com:5349?transport=tcp"],
                                                 username: "u", credential: "c")])
        XCTAssertTrue(IceServerConfig.trusted(Array(repeating: servers[0], count: 50)).count <= 4)
        // Malformed URLs from a malicious Mac must not crash the iPad.
        let junk = IceServerConfig(urls: ["turn:?", "turn::", "turn:", ":", "", "?", "turn:?:", "stun:::::"])
        XCTAssertEqual(IceServerConfig.trusted([junk]), [])
    }

    /// A restart must keep the lockout and never make a used code valid again.
    func testGuardStateSurvivesRestart() {
        let totp = TOTP(secret: TOTP.generateSecret())
        let now = Date()
        let first = TOTPGuard(totp: totp)
        XCTAssertEqual(first.check(totp.code(at: now), for: .session, at: now), .accepted)
        let wrong = totp.code(at: now) == "000000" ? "111111" : "000000"
        for _ in 0..<5 { _ = first.check(wrong, for: .pairing, at: now) }

        let restarted = TOTPGuard(totp: totp, state: first.state)
        XCTAssertEqual(restarted.check(totp.code(at: now), for: .session, at: now), .reused)
        XCTAssertEqual(restarted.check(totp.code(at: now), for: .pairing, at: now), .lockedOut)
        XCTAssertEqual(restarted.lockoutRemaining(for: .pairing, at: now), 60, accuracy: 0.001)
        XCTAssertEqual(TOTPGuard(totp: totp, state: Data("garbage".utf8)).check(totp.code(at: now), at: now), .accepted)
    }
}
