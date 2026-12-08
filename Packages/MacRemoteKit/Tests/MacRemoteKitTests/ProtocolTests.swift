import XCTest
@testable import MacRemoteKit

final class ProtocolTests: XCTestCase {
    func testControlMessagesRoundTrip() throws {
        let messages: [ControlMessage] = [
            .displays([DisplayInfo(id: 1, name: "Built-in", width: 1512, height: 982)], activeID: 1),
            .selectDisplay(2),
            .pointerMove(x: 0.25, y: 0.75),
            .mouseButton(.left, isDown: true),
            .click(.right, count: 1),
            .scroll(dx: 0, dy: -12.5),
            .key(code: MacKeyCode.returnKey, isDown: true, modifiers: [.command, .shift]),
            .text("Grüße 👋"),
            .videoLimits(.full),
            .screenLocked(true),
            .videoLimits(.saver(screenLongEdge: 2420)),
            .cursorPosition(x: 0.1, y: 0.9),
            .notice("Bildschirmaufnahme fehlgeschlagen"),
            .info("„a.pdf“ liegt am Mac"),
            .notice("Capture failed", key: .captureFailed(detail: "x")),
            .info("a.pdf is on the Mac", key: .fileSavedOnMac(name: "a.pdf")),
            .clipboard("Zeile 1\nZeile 2 – €"),
        ]
        for message in messages {
            let data = try MessageCoder.encode(message)
            XCTAssertEqual(try MessageCoder.decode(ControlMessage.self, from: data), message)
        }
    }

    func testSignalMessagesRoundTrip() throws {
        let messages: [SignalMessage] = [
            .hello(deviceName: "iPad", deviceID: "A1B2", code: "123456"),
            .denied(reason: "Falscher Code"),
            .denied(reason: "Wrong code.", key: .wrongCode),
            .denied(reason: "Locked", key: .lockedOut(minutes: 5)),
            .offer(sdp: "v=0"),
            .candidate(sdp: "candidate:1", sdpMLineIndex: 0, sdpMid: nil),
            .bye,
            .hello(deviceName: "iPhone", deviceID: "X", code: nil),
            .codeRequired,
            .sessionToken("abc"),
            .pairRequest(deviceName: "iPad", deviceID: "A", publicKey: Data([1, 2, 3]), code: "123456"),
            .pairInfo(deviceID: "M", name: "Mac", publicKey: Data([4]), macID: "ABCD2345", commitment: Data([5])),
            .pairNonce(Data([6])),
            .pairReveal(Data([7])),
            .pairConfirmed,
        ]
        for message in messages {
            let data = try MessageCoder.encode(message)
            XCTAssertEqual(try MessageCoder.decode(SignalMessage.self, from: data), message)
        }
    }

    func testHIDMapping() {
        XCTAssertEqual(MacKeyCode.fromHIDUsage(0x04), 0)   // a
        XCTAssertEqual(MacKeyCode.fromHIDUsage(0x1D), 6)   // z
        XCTAssertEqual(MacKeyCode.fromHIDUsage(0x1E), 18)  // 1
        XCTAssertEqual(MacKeyCode.fromHIDUsage(0x27), 29)  // 0
        XCTAssertEqual(MacKeyCode.fromHIDUsage(0x28), MacKeyCode.returnKey)
        XCTAssertEqual(MacKeyCode.fromHIDUsage(0xE3), MacKeyCode.command)
        XCTAssertNil(MacKeyCode.fromHIDUsage(0x99))
    }

    func testCharacterMapping() {
        XCTAssertEqual(MacKeyCode.forCharacter("c"), 8)
        XCTAssertEqual(MacKeyCode.forCharacter("C"), 8)
        XCTAssertEqual(MacKeyCode.forCharacter("5"), 23)
        XCTAssertNil(MacKeyCode.forCharacter("ü"))
    }
}

/// D32: the host's platform in `accepted`, and the ⌘ ↔ ⌃ swap for Windows hosts.
final class HostPlatformTests: XCTestCase {
    func testAcceptedWithoutPlatformStillDecodes() throws {
        let old = Data("{\"accepted\":{}}".utf8)
        XCTAssertEqual(try MessageCoder.decode(SignalMessage.self, from: old), .accepted(platform: nil))
        XCTAssertEqual(try MessageCoder.encode(SignalMessage.accepted()), old)
    }

    func testUnknownPlatformDecodes() throws {
        let newer = Data("{\"accepted\":{\"platform\":\"linux\"}}".utf8)
        guard case let .accepted(platform) = try MessageCoder.decode(SignalMessage.self, from: newer) else {
            return XCTFail("not accepted")
        }
        XCTAssertEqual(platform?.rawValue, "linux")
        XCTAssertFalse(platform!.usesControlForShortcuts)
    }

    func testMacHostKeepsKeys() {
        let (code, modifiers) = HostKeyMapping.adapt(code: 8, modifiers: [.command, .shift], for: .mac)
        XCTAssertEqual(code, 8)
        XCTAssertEqual(modifiers, [.command, .shift])
    }

    func testWindowsHostSwapsCommandAndControl() {
        let (code, modifiers) = HostKeyMapping.adapt(code: 8, modifiers: [.command, .shift], for: .windows)
        XCTAssertEqual(code, 8)
        XCTAssertEqual(modifiers, [.control, .shift])
        XCTAssertEqual(HostKeyMapping.adapt(code: MacKeyCode.command, modifiers: [.command], for: .windows).0, MacKeyCode.control)
        XCTAssertEqual(HostKeyMapping.adapt(code: MacKeyCode.rightControl, modifiers: [.control], for: .windows).0, MacKeyCode.rightCommand)
        XCTAssertEqual(HostKeyMapping.adapt(code: 0, modifiers: [.control], for: .windows).1, [.command])
    }
}
