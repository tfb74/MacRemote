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

    /// A peer must not make the iPad send packets to public hosts, resolve names or flood.
    func testValidatedKeepsOnlyPrivateAddresses() {
        let good = WakeInterface(macAddress: "a4:83:e7:0b:1c:2d", ipv4: "192.168.178.23", broadcast: "192.168.178.255")
        let info = WakeInfo(interfaces: [
            good,
            WakeInterface(macAddress: "a4:83:e7:0b:1c:2d", ipv4: "8.8.8.8", broadcast: nil),
            WakeInterface(macAddress: "a4:83:e7:0b:1c:2d", ipv4: "evil.example.com", broadcast: nil),
            WakeInterface(macAddress: "zz", ipv4: "10.0.0.2", broadcast: nil),
            WakeInterface(macAddress: "a4:83:e7:0b:1c:2d", ipv4: "10.0.0.2", broadcast: "255.255.255.255"),
            WakeInterface(macAddress: "a4:83:e7:0b:1c:2d", ipv4: "172.32.0.1", broadcast: nil),
        ])
        XCTAssertEqual(info.validated().interfaces, [
            good,
            WakeInterface(macAddress: "a4:83:e7:0b:1c:2d", ipv4: "10.0.0.2", broadcast: nil),
        ])
        let many = WakeInfo(interfaces: Array(repeating: good, count: 1000))
        XCTAssertEqual(many.validated().interfaces.count, WakeOnLAN.maxInterfaces)
        XCTAssertTrue(WakeOnLAN.isPrivateIPv4("172.20.1.1"))
        XCTAssertTrue(WakeOnLAN.isPrivateIPv4("169.254.3.4"))
        XCTAssertFalse(WakeOnLAN.isPrivateIPv4("192.169.0.1"))
        XCTAssertFalse(WakeOnLAN.isPrivateIPv4("10.0.0.256"))
    }
}
