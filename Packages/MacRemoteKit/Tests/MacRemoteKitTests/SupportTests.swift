import CloudKit
import XCTest
@testable import MacRemoteKit

final class SupportTests: XCTestCase {
    func testMoveUniqueNeverOverwrites() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("ziel")

        func incoming(_ content: String) throws -> URL {
            let folder = root.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("Bericht.pdf")
            try Data(content.utf8).write(to: url)
            return url
        }

        let first = try FileNames.moveUnique(incoming("1"), into: target, name: "Bericht.pdf")
        let second = try FileNames.moveUnique(incoming("2"), into: target, name: "Bericht.pdf")
        XCTAssertEqual(first.lastPathComponent, "Bericht.pdf")
        XCTAssertEqual(second.lastPathComponent, "Bericht 2.pdf")
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "1")
        XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "2")
    }

    /// Older senders (or future ones) may omit `purpose`; decoding must not fail.
    func testFileOfferWithoutPurposeDecodes() throws {
        let id = UUID()
        let json = #"{"offer":{"id":"\#(id.uuidString)","name":"a.txt","size":3}}"#
        let control = try MessageCoder.decode(FileControl.self, from: Data(json.utf8))
        XCTAssertEqual(control, .offer(id: id, name: "a.txt", size: 3, purpose: nil))
    }

    func testHostAnnouncementMapping() throws {
        let record = CKRecord(recordType: "Host", recordID: CKRecord.ID(recordName: "host-ABCD2345"))
        record["name"] = "MacBook"
        record["deviceID"] = "dev-1"
        record["publicKey"] = Data([9, 9])
        record["lastSeen"] = Date()
        record["nextPairRequest"] = 4
        let host = try XCTUnwrap(RelayMailbox.host(from: record, macID: "ABCD2345"))
        XCTAssertEqual(host.deviceID, "dev-1")
        XCTAssertEqual(host.nextPairRequest, 4)
        XCTAssertTrue(host.isOnline)

        record["lastSeen"] = Date.distantPast // what a quitting Mac writes
        XCTAssertFalse(try XCTUnwrap(RelayMailbox.host(from: record, macID: "ABCD2345")).isOnline)

        record["publicKey"] = nil
        XCTAssertNil(RelayMailbox.host(from: record, macID: "ABCD2345"))
    }
}

final class TurnTests: XCTestCase {
    /// Shape of Cloudflare's documented response; port 53 entries are dropped.
    func testParsesCloudflareResponse() throws {
        let json = """
        {"iceServers":[{"urls":["stun:stun.cloudflare.com:3478"]},
         {"urls":["turn:turn.cloudflare.com:3478?transport=udp","turn:turn.cloudflare.com:53?transport=udp",
                  "turns:turn.cloudflare.com:443?transport=tcp"],"username":"u","credential":"c"}]}
        """
        let servers = try CloudflareTurn.parse(Data(json.utf8))
        XCTAssertEqual(servers.count, 2)
        XCTAssertEqual(servers[1].urls, ["turn:turn.cloudflare.com:3478?transport=udp",
                                         "turns:turn.cloudflare.com:443?transport=tcp"])
        XCTAssertEqual(servers[1].username, "u")
        XCTAssertThrowsError(try CloudflareTurn.parse(Data("{}".utf8)))
    }

    func testIceConfigRoundTrip() throws {
        let message = SignalMessage.iceConfig(servers: [IceServerConfig(urls: ["turns:x:443"], username: "u", credential: "c")],
                                              relayOnly: true)
        XCTAssertEqual(try MessageCoder.decode(SignalMessage.self, from: MessageCoder.encode(message)), message)
    }
}
