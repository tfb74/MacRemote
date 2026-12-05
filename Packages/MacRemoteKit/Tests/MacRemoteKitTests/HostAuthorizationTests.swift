import XCTest
@testable import MacRemoteKit

final class HostAuthorizationTests: XCTestCase {
    private let ipadKey = Data(repeating: 1, count: 32)
    private let otherKey = Data(repeating: 2, count: 32)
    private lazy var ipad = PairedPeer(id: "IPAD", name: "iPad", publicKey: ipadKey, presenceRecord: "", confirmed: true)

    // MARK: Who is behind a connection

    func testLANPeerIsProvenByItsKeyNotItsID() {
        let peers = [ipad]
        XCTAssertEqual(HostAuthorization.authenticatedPeer(claimedID: "IPAD", route: .lan(remoteKey: ipadKey), peers: peers), ipad)
        XCTAssertNil(HostAuthorization.authenticatedPeer(claimedID: "IPAD", route: .lan(remoteKey: otherKey), peers: peers))
        XCTAssertNil(HostAuthorization.authenticatedPeer(claimedID: "IPAD", route: .lan(remoteKey: nil), peers: peers))
        XCTAssertNil(HostAuthorization.authenticatedPeer(claimedID: "OTHER", route: .lan(remoteKey: ipadKey), peers: peers))
    }

    func testRelayPeerMustMatchTheChannel() {
        let peers = [ipad]
        XCTAssertEqual(HostAuthorization.authenticatedPeer(claimedID: "IPAD", route: .relay(peerID: "IPAD"), peers: peers), ipad)
        XCTAssertNil(HostAuthorization.authenticatedPeer(claimedID: "IPAD", route: .relay(peerID: "OTHER"), peers: peers))
        XCTAssertNil(HostAuthorization.authenticatedPeer(claimedID: "IPAD", route: .relay(peerID: "IPAD"), peers: []))
    }

    // MARK: hello

    private func hello(peer: PairedPeer?, justPaired: Bool = false, code: String?, requiresCode: Bool = false,
                       tokenValid: Bool = false, codeResult: DenialReason? = nil,
                       file: StaticString = #filePath, line: UInt = #line) -> (HostAuthorization.HelloDecision, codeChecks: Int) {
        var checks = 0
        let decision = HostAuthorization.decideHello(peer: peer, justPaired: justPaired, code: code,
                                                     requiresCodeEachSession: requiresCode,
                                                     tokenIsValid: { _ in tokenValid },
                                                     checkCode: { _ in checks += 1; return codeResult })
        return (decision, checks)
    }

    func testUnpairedDeviceNeverGetsIn() {
        XCTAssertEqual(hello(peer: nil, justPaired: true, code: "123456").0, .notPaired)
        XCTAssertEqual(hello(peer: nil, code: "t:token", tokenValid: true).0, .notPaired)
        XCTAssertEqual(hello(peer: nil, code: nil).0, .notPaired)
    }

    func testNoCodeOnlyWhenTheMacAllowsIt() {
        XCTAssertEqual(hello(peer: ipad, code: nil, requiresCode: true).0, .codeRequired)
        XCTAssertEqual(hello(peer: ipad, code: nil, requiresCode: false).0, .accept(.withoutCode, issueToken: false))
    }

    func testAuthenticatorCodeIsCheckedAndIssuesAToken() {
        let ok = hello(peer: ipad, code: "123456", requiresCode: true)
        XCTAssertEqual(ok.0, .accept(.authenticatorCode, issueToken: true))
        XCTAssertEqual(ok.codeChecks, 1)
        XCTAssertEqual(hello(peer: ipad, code: "000000", requiresCode: true, codeResult: .wrongCode).0, .refused(.wrongCode))
        XCTAssertEqual(hello(peer: ipad, code: "000000", codeResult: .lockedOut(minutes: 5)).0, .refused(.lockedOut(minutes: 5)))
    }

    func testSessionTokenNeedsToBeValidAndIsNotACode() {
        let valid = hello(peer: ipad, code: "t:abc", requiresCode: true, tokenValid: true)
        XCTAssertEqual(valid.0, .accept(.sessionToken, issueToken: false))
        XCTAssertEqual(valid.codeChecks, 0)
        XCTAssertEqual(hello(peer: ipad, code: "t:abc", requiresCode: true, tokenValid: false).0, .sessionExpired)
    }

    func testJustPairedConnectionNeedsNoFurtherCode() {
        let decision = hello(peer: ipad, justPaired: true, code: nil, requiresCode: true)
        XCTAssertEqual(decision.0, .accept(.justPaired, issueToken: true))
        XCTAssertEqual(decision.codeChecks, 0)
    }

    // MARK: Pair request

    private func pairRequest(remoteKey: Data?, claimedKey: Data, alreadyPairing: Bool = false, taken: Bool = false,
                             dialogOpen: Bool = false, codeResult: DenialReason? = nil) -> (HostAuthorization.PairRequestDecision, Int) {
        var checks = 0
        let decision = HostAuthorization.decidePairRequest(remoteKey: remoteKey, claimedKey: claimedKey,
                                                           alreadyPairing: alreadyPairing, deviceIDTaken: taken,
                                                           dialogOpen: dialogOpen,
                                                           checkCode: { checks += 1; return codeResult })
        return (decision, checks)
    }

    func testPairRequestNeedsTheProvenKey() {
        XCTAssertEqual(pairRequest(remoteKey: ipadKey, claimedKey: ipadKey).0, .proceed)
        XCTAssertEqual(pairRequest(remoteKey: ipadKey, claimedKey: otherKey).0, .refuse(nil))
        XCTAssertEqual(pairRequest(remoteKey: nil, claimedKey: ipadKey).0, .refuse(nil))
        XCTAssertEqual(pairRequest(remoteKey: ipadKey, claimedKey: ipadKey, alreadyPairing: true).0, .refuse(nil))
    }

    func testCodeIsCheckedLastSoRefusalsDoNotUseUpAttempts() {
        let taken = pairRequest(remoteKey: ipadKey, claimedKey: ipadKey, taken: true)
        XCTAssertEqual(taken.0, .refuse(.deviceIDTaken))
        XCTAssertEqual(taken.1, 0)
        let busy = pairRequest(remoteKey: ipadKey, claimedKey: ipadKey, dialogOpen: true)
        XCTAssertEqual(busy.0, .refuse(.pairingBusy))
        XCTAssertEqual(busy.1, 0)
        let wrong = pairRequest(remoteKey: ipadKey, claimedKey: ipadKey, codeResult: .wrongCode)
        XCTAssertEqual(wrong.0, .refuse(.wrongCode))
        XCTAssertEqual(wrong.1, 1)
    }

    // MARK: Pairing steps

    func testConfirmationsCountOnlyAfterTheReveal() {
        let flow = LANPairingFlow(peer: ipad, nonce: Data(repeating: 9, count: 32))
        XCTAssertNil(flow.comparisonCode(hostKey: otherKey))
        XCTAssertFalse(flow.confirmOnDevice(), "pairConfirmed before the reveal")
        XCTAssertFalse(flow.confirmOnMac())
        XCTAssertFalse(flow.isComplete)

        XCTAssertTrue(flow.receiveDeviceNonce(Data(repeating: 7, count: 32)))
        XCTAssertNotNil(flow.comparisonCode(hostKey: otherKey))
        XCTAssertTrue(flow.confirmOnDevice())
        XCTAssertFalse(flow.isComplete, "the Mac has not confirmed yet")
        XCTAssertTrue(flow.confirmOnMac())
        XCTAssertTrue(flow.isComplete)
    }

    func testNonceOnlyOnceAndWellFormed() {
        let flow = LANPairingFlow(peer: ipad)
        XCTAssertFalse(flow.receiveDeviceNonce(Data(repeating: 7, count: 31)))
        XCTAssertFalse(flow.revealed)
        XCTAssertTrue(flow.receiveDeviceNonce(Data(repeating: 7, count: 32)))
        XCTAssertFalse(flow.receiveDeviceNonce(Data(repeating: 8, count: 32)), "a second nonce would change the number")
    }

    func testComparisonCodeMatchesTheDeviceSide() {
        let hostKey = otherKey
        let deviceNonce = Data(repeating: 7, count: 32), macNonce = Data(repeating: 9, count: 32)
        let flow = LANPairingFlow(peer: ipad, nonce: macNonce)
        _ = flow.receiveDeviceNonce(deviceNonce)
        XCTAssertEqual(flow.comparisonCode(hostKey: hostKey),
                       RelayCrypto.comparisonCode(hostKey: hostKey, clientKey: ipadKey, nonces: deviceNonce + macNonce))
    }

    // MARK: Pending connections

    private func entry(_ key: Int, _ address: String?, _ age: TimeInterval) -> PendingConnectionLimits.Entry<Int> {
        .init(key: key, address: address, since: Date(timeIntervalSince1970: 1000 - age))
    }

    func testFloodFromOneAddressOnlyPushesOutItsOwn() {
        let waiting = [entry(1, "10.0.0.5", 9), entry(2, "10.0.0.6", 30), entry(3, "10.0.0.5", 5)]
        XCTAssertEqual(PendingConnectionLimits.evictions(waiting: waiting, newAddress: "10.0.0.5", maxTotal: 8, maxPerAddress: 2), [1])
    }

    func testOverallLimitClosesTheOldest() {
        let waiting = (1...8).map { entry($0, "10.0.0.\($0)", TimeInterval($0)) }
        XCTAssertEqual(PendingConnectionLimits.evictions(waiting: waiting, newAddress: "10.0.0.99", maxTotal: 8, maxPerAddress: 2), [8])
    }

    func testBelowTheLimitsNothingCloses() {
        let waiting = [entry(1, "10.0.0.5", 9), entry(2, nil, 30)]
        XCTAssertEqual(PendingConnectionLimits.evictions(waiting: waiting, newAddress: nil, maxTotal: 8, maxPerAddress: 2), [])
    }
}
