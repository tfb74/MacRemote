import CloudKit
import XCTest
@testable import MacRemoteKit

final class CloudKitMappingTests: XCTestCase {
    private let zoneID = CKRecordZone.ID(zoneName: "MacRemote", ownerName: CKCurrentUserDefaultName)

    func testSignalRecordRoundTrip() throws {
        let record = CKRecord(recordType: "Signal", recordID: CKRecord.ID(recordName: "1", zoneID: zoneID))
        record["from"] = "ipad"
        record["session"] = "s1"
        record["payload"] = try MessageCoder.encode(SignalMessage.offer(sdp: "v=0"))

        let signal = try XCTUnwrap(CloudKitMailbox.signal(from: record))
        XCTAssertEqual(signal, .init(from: "ipad", session: "s1", message: .offer(sdp: "v=0")))
    }

    func testSignalRecordWithGarbagePayloadIsIgnored() {
        let record = CKRecord(recordType: "Signal", recordID: CKRecord.ID(recordName: "2", zoneID: zoneID))
        record["from"] = "ipad"
        record["session"] = "s1"
        record["payload"] = Data("nope".utf8)
        XCTAssertNil(CloudKitMailbox.signal(from: record))
    }

    func testDeviceRecordAndOnlineState() throws {
        let record = CKRecord(recordType: "Device", recordID: CKRecord.ID(recordName: "mac-1", zoneID: zoneID))
        record["name"] = "MacBook"
        record["kind"] = "mac"
        record["lastSeen"] = Date().addingTimeInterval(-30)

        let device = try XCTUnwrap(CloudKitMailbox.device(from: record))
        XCTAssertEqual(device.id, "mac-1")
        XCTAssertEqual(device.kind, .mac)
        XCTAssertTrue(device.isOnline)

        record["lastSeen"] = Date().addingTimeInterval(-600)
        XCTAssertFalse(try XCTUnwrap(CloudKitMailbox.device(from: record)).isOnline)
    }
}
