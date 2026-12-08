import XCTest
@testable import MacRemoteKit

final class FileSealTests: XCTestCase {
    func testUnchangedFileIsIntact() {
        let data = Data("[1,2]".utf8)
        XCTAssertTrue(FileSeal.isIntact(data: data, storedDigest: FileSeal.digest(data)))
    }

    func testChangedOrDeletedFileIsNoticed() {
        let digest = FileSeal.digest(Data("[1,2]".utf8))
        XCTAssertFalse(FileSeal.isIntact(data: Data("[1]".utf8), storedDigest: digest))
        XCTAssertFalse(FileSeal.isIntact(data: nil, storedDigest: digest))
    }

    func testSecurityLogNamePerApp() {
        let release = "com.felixbaumann.macremote.host"
        XCTAssertEqual(FileSeal.securityLogName(bundleID: release, releaseBundleID: release), "security-log.json")
        XCTAssertEqual(FileSeal.securityLogName(bundleID: nil, releaseBundleID: release), "security-log.json")
        XCTAssertEqual(FileSeal.securityLogName(bundleID: "", releaseBundleID: release), "security-log.json")
        XCTAssertEqual(FileSeal.securityLogName(bundleID: release + ".dev", releaseBundleID: release),
                       "security-log-com.felixbaumann.macremote.host.dev.json")
        XCTAssertEqual(FileSeal.securityLogName(bundleID: "a/../b", releaseBundleID: release), "security-log-a..b.json")
    }

    func testNeverSealedFileIsTrusted() {
        XCTAssertTrue(FileSeal.isIntact(data: Data("x".utf8), storedDigest: nil))
        XCTAssertTrue(FileSeal.isIntact(data: nil, storedDigest: nil))
    }
}

final class TOTPGuardLockoutTests: XCTestCase {
    func testOwnerCanLiftAPairingLockout() {
        let guardian = TOTPGuard(totp: TOTP(secret: Data(repeating: 1, count: 20)))
        let now = Date()
        for _ in 0..<guardian.maxFailures { _ = guardian.check("000000", for: .pairing, at: now) }
        XCTAssertGreaterThan(guardian.lockoutRemaining(for: .pairing, at: now), 0)
        guardian.clearLockout(for: .pairing)
        XCTAssertEqual(guardian.lockoutRemaining(for: .pairing, at: now), 0)
        XCTAssertEqual(guardian.check(TOTP(secret: Data(repeating: 1, count: 20)).code(at: now), for: .pairing, at: now), .accepted)
    }
}
