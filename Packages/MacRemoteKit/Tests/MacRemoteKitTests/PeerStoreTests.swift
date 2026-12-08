import Security
import XCTest
@testable import MacRemoteKit

private final class FakeBacking: PeerStoreBacking {
    var items: [String: Data] = [:]
    /// Accounts whose reads fail, as with a locked Keychain.
    var failing: Set<String> = []
    var writes: [String] = []

    func load(_ account: String) -> KeychainLookup {
        if failing.contains(account) { return .failed(errSecInteractionNotAllowed) }
        return items[account].map { .found($0) } ?? .notFound
    }

    func add(_ data: Data, as account: String) -> OSStatus {
        writes.append(account)
        if failing.contains(account) { return errSecInteractionNotAllowed }
        guard items[account] == nil else { return errSecDuplicateItem }
        items[account] = data
        return errSecSuccess
    }

    func save(_ data: Data, as account: String) -> OSStatus {
        writes.append(account)
        if failing.contains(account) { return errSecInteractionNotAllowed }
        items[account] = data
        return errSecSuccess
    }

    func delete(_ account: String) { items[account] = nil }
}

final class PeerStoreTests: XCTestCase {
    private var fake: FakeBacking!
    private var original: PeerStoreBacking!

    override func setUp() {
        original = PeerStore.backing
        fake = FakeBacking()
        PeerStore.backing = fake
        PeerStore.forgetCachedIdentity()
    }

    override func tearDown() {
        PeerStore.backing = original
        PeerStore.forgetCachedIdentity()
    }

    private func peer(_ id: String) -> PairedPeer {
        PairedPeer(id: id, name: id, publicKey: Data(id.utf8), presenceRecord: "", confirmed: true)
    }

    func testIdentityIsCreatedOnlyWhenMissingAndLoadedOnce() {
        let first = PeerStore.identityKey()
        XCTAssertEqual(fake.items["identity"], first.rawRepresentation)
        fake.items["identity"] = nil  // whatever happens later in this run, the key stays
        XCTAssertEqual(PeerStore.identityKey().rawRepresentation, first.rawRepresentation)
    }

    func testUnreadableKeychainNeverReplacesTheIdentity() {
        let stored = Data(repeating: 5, count: 32)
        fake.items["identity"] = stored
        fake.failing = ["identity"]
        let key = PeerStore.identityKey()
        XCTAssertNotEqual(key.rawRepresentation, stored)
        XCTAssertEqual(fake.items["identity"], stored)
        XCTAssertFalse(fake.writes.contains("identity"))
        // The LAN listener and the relay get the same temporary key.
        XCTAssertEqual(PeerStore.identityKey().rawRepresentation, key.rawRepresentation)
    }

    func testUnreadableKeychainNeverReplacesTheAuthenticatorSecret() {
        let stored = Data(repeating: 6, count: 20)
        fake.items["totp"] = stored
        fake.failing = ["totp"]
        XCTAssertNotEqual(PeerStore.totpSecret(), stored)
        XCTAssertEqual(fake.items["totp"], stored)
        fake.failing = []
        XCTAssertEqual(PeerStore.totpSecret(), stored)
    }

    func testAuthenticatorSecretIsCreatedOnceWhenMissing() {
        let secret = PeerStore.totpSecret()
        XCTAssertEqual(PeerStore.totpSecret(), secret)
        XCTAssertEqual(fake.writes, ["totp"])
    }

    func testUnreadablePairingsAreNotOverwritten() throws {
        XCTAssertTrue(PeerStore.upsert(peer("A")))
        XCTAssertTrue(PeerStore.upsert(peer("B")))
        let stored = fake.items["peers"]
        fake.failing = ["peers"]
        XCTAssertEqual(PeerStore.peers(), [])
        XCTAssertFalse(PeerStore.upsert(peer("C")))
        XCTAssertFalse(PeerStore.remove(id: "A"))
        fake.failing = []
        XCTAssertEqual(fake.items["peers"], stored)
        XCTAssertEqual(PeerStore.peers().map(\.id), ["A", "B"])
    }

    func testCorruptPairingsAreNotOverwritten() {
        fake.items["peers"] = Data("not json".utf8)
        XCTAssertFalse(PeerStore.upsert(peer("A")))
        XCTAssertEqual(fake.items["peers"], Data("not json".utf8))
    }

    func testUpsertReplacesAndRemoveDeletes() {
        PeerStore.upsert(peer("A"))
        var renamed = peer("A")
        renamed.name = "New"
        PeerStore.upsert(renamed)
        XCTAssertEqual(PeerStore.peers().map(\.name), ["New"])
        PeerStore.remove(id: "A")
        XCTAssertEqual(PeerStore.peers(), [])
    }

    func testFailedSaveKeepsTheOldAuthenticatorSecret() {
        let old = PeerStore.totpSecret()
        fake.failing = ["totp"]
        XCTAssertNil(PeerStore.resetTOTPSecret())
        fake.failing = []
        XCTAssertEqual(fake.items["totp"], old)
        XCTAssertNotNil(PeerStore.resetTOTPSecret())
        XCTAssertNotEqual(fake.items["totp"], old)
    }

    func testFailedRemoveReportsFailure() {
        PeerStore.upsert(peer("A"))
        fake.failing = ["peers"]
        XCTAssertFalse(PeerStore.remove(id: "A"))
        fake.failing = []
        XCTAssertEqual(PeerStore.peers().map(\.id), ["A"])
    }
}
