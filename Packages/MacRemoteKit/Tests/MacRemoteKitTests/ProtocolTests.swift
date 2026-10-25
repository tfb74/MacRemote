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
            .offer(sdp: "v=0"),
            .candidate(sdp: "candidate:1", sdpMLineIndex: 0, sdpMid: nil),
            .bye,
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
