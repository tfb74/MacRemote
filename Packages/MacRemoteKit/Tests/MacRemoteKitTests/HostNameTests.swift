import XCTest
@testable import MacRemoteKit

/// The Mac's name stays out of the public `host-` record and reaches only a device whose
/// pairing code was accepted, sealed in the reply envelope.
final class HostNameTests: XCTestCase {
    func testOnlyRepliesAfterTheCodeCheckNameTheMac() {
        XCTAssertTrue(RelayMailbox.revealsName(.pairReveal(Data([1])), role: .host, session: "pairing"))
        XCTAssertTrue(RelayMailbox.revealsName(.accepted(platform: .mac), role: .host, session: "pairing"))
        // A wrong code or a lockout reaches anyone who knows the MacRemote ID.
        XCTAssertFalse(RelayMailbox.revealsName(.denied(reason: "x", key: .wrongCode), role: .host, session: "pairing"))
        XCTAssertFalse(RelayMailbox.revealsName(.accepted(), role: .host, session: UUID().uuidString))
        XCTAssertFalse(RelayMailbox.revealsName(.pairReveal(Data([1])), role: .client, session: "pairing"))
    }

    func testEnvelopeWithoutNameKeepsTheOldFormat() throws {
        let envelope = RelayMailbox.Envelope(session: "pairing", message: .accepted(), sent: Date(timeIntervalSinceReferenceDate: 0))
        let json = try XCTUnwrap(String(data: MessageCoder.encode(envelope), encoding: .utf8))
        XCTAssertFalse(json.contains("hostName"))
        let old = Data(#"{"session":"pairing","message":{"accepted":{}},"sent":0}"#.utf8)
        XCTAssertNil(try MessageCoder.decode(RelayMailbox.Envelope.self, from: old).hostName)
    }

    func testEnvelopeCarriesTheName() throws {
        let envelope = RelayMailbox.Envelope(session: "pairing", message: .accepted(), sent: Date(), hostName: "Felix' MacBook")
        let decoded = try MessageCoder.decode(RelayMailbox.Envelope.self, from: MessageCoder.encode(envelope))
        XCTAssertEqual(decoded.hostName, "Felix' MacBook")
    }

    func testPublicPlaceholderSaysNothing() {
        XCTAssertEqual(RelayMailbox.publicHostName, "Mac")
    }
}
