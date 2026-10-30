import XCTest
@testable import MacRemoteKit

final class WakeOnLANTests: XCTestCase {
    func testMagicPacket() throws {
        let packet = try XCTUnwrap(WakeOnLAN.magicPacket(macAddress: "a4:83:e7:0B:1c:2d"))
        XCTAssertEqual(packet.count, 102)
        XCTAssertEqual(Array(packet.prefix(6)), Array(repeating: 0xFF, count: 6))
        let mac: [UInt8] = [0xA4, 0x83, 0xE7, 0x0B, 0x1C, 0x2D]
        for i in 0..<16 {
            XCTAssertEqual(Array(packet[(6 + i * 6)..<(12 + i * 6)]), mac)
        }
    }

    func testInvalidMACAddresses() {
        XCTAssertNil(WakeOnLAN.magicPacket(macAddress: ""))
        XCTAssertNil(WakeOnLAN.magicPacket(macAddress: "a4:83:e7:0b:1c"))
        XCTAssertNil(WakeOnLAN.magicPacket(macAddress: "a4:83:e7:0b:1c:zz"))
        XCTAssertNil(WakeOnLAN.magicPacket(macAddress: "a4:83:e7:0b:1c:2d:00"))
    }

    func testBroadcastAddress() {
        XCTAssertEqual(WakeOnLAN.broadcastAddress(ipv4: "192.168.178.23", netmask: "255.255.255.0"), "192.168.178.255")
        XCTAssertEqual(WakeOnLAN.broadcastAddress(ipv4: "10.1.2.3", netmask: "255.255.0.0"), "10.1.255.255")
        XCTAssertNil(WakeOnLAN.broadcastAddress(ipv4: "10.1.2", netmask: "255.255.0.0"))
    }

    func testWakeInfoRoundTrip() throws {
        let info = WakeInfo(interfaces: [WakeInterface(macAddress: "a4:83:e7:0b:1c:2d", ipv4: "192.168.178.23", broadcast: "192.168.178.255")])
        let data = try MessageCoder.encode(ControlMessage.wakeInfo(info))
        XCTAssertEqual(try MessageCoder.decode(ControlMessage.self, from: data), .wakeInfo(info))
    }
}
