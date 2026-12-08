import CryptoKit
import XCTest
@testable import MacRemoteKit

/// Test vectors for clients in other languages (M6, Windows): every byte a peer has to produce
/// or check, computed from fixed inputs. The file `TestVectors/protocol-v1.json` is the contract;
/// this test fails when the Swift code no longer matches it. Format: docs/PROTOCOL.md.
///
/// Regenerate only on a deliberate protocol change:
/// `MACREMOTE_WRITE_VECTORS=1 swift test --filter ProtocolVectorTests`
final class ProtocolVectorTests: XCTestCase {
    static let fileURL: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { url.deleteLastPathComponent() } // Tests/MacRemoteKitTests/<file>
        return url.appendingPathComponent("TestVectors/protocol-v1.json")
    }()

    func testVectorsMatchFile() throws {
        if ProcessInfo.processInfo.environment["MACREMOTE_WRITE_VECTORS"] == "1" {
            let vectors = try Self.make(envelopePlaintext: try MessageCoder.encode(Self.envelope),
                                        pairPlaintext: try MessageCoder.encode(Self.pairPayload))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(vectors).write(to: Self.fileURL)
            print("Wrote \(Self.fileURL.path)")
        }

        let stored = try JSONDecoder().decode(ProtocolVectors.self, from: Data(contentsOf: Self.fileURL))
        // The sealed plaintexts are kept as bytes (JSON key order is not part of the contract);
        // they must still decode to the expected values.
        let envelopePlain = try XCTUnwrap(Data(hex: stored.relay.envelopePlaintext))
        let pairPlain = try XCTUnwrap(Data(hex: stored.relay.pairRequestPlaintext))
        let envelope = try MessageCoder.decode(RelayMailbox.Envelope.self, from: envelopePlain)
        XCTAssertEqual(envelope.session, Self.envelope.session)
        XCTAssertEqual(envelope.message, Self.envelope.message)
        XCTAssertEqual(envelope.sent, Self.envelope.sent)
        let pair = try MessageCoder.decode(RelayMailbox.PairPayload.self, from: pairPlain)
        XCTAssertEqual([pair.deviceID, pair.deviceName, pair.code],
                       [Self.pairPayload.deviceID, Self.pairPayload.deviceName, Self.pairPayload.code])

        var computed = try Self.make(envelopePlaintext: envelopePlain, pairPlaintext: pairPlain)
        var expected = stored
        // Messages are compared as JSON values below, not as strings.
        computed.messages = []
        expected.messages = []
        XCTAssertEqual(computed, expected)
        try checkMessages(stored.messages)
    }

    /// Every message decodes to its expected value, and Swift's own encoding is the same JSON value.
    private func checkMessages(_ stored: [MessageVector]) throws {
        let samples = Self.messageSamples
        XCTAssertEqual(stored.map(\.name), samples.map(\.name), "message list changed: regenerate the vectors")
        for (vector, sample) in zip(stored, samples) {
            XCTAssertEqual(vector.channel, sample.channel, vector.name)
            let data = Data(vector.json.utf8)
            XCTAssertTrue(try sample.decodes(data), "\(vector.name) does not decode to the expected value")
            let ours = try JSONSerialization.jsonObject(with: try sample.encode(), options: [.fragmentsAllowed]) as AnyObject
            let theirs = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as AnyObject
            XCTAssertTrue(ours.isEqual(theirs), "\(vector.name): Swift encodes a different JSON value")
        }
    }

    // MARK: Fixed inputs

    /// Private keys derived from labels, so anyone can recompute them: SHA-256("macremote-vector:<label>").
    static func key(_ label: String) -> Curve25519.KeyAgreement.PrivateKey {
        try! .init(rawRepresentation: Data(SHA256.hash(data: Data("macremote-vector:\(label)".utf8))))
    }

    static func bytes(_ label: String, count: Int = 32) -> Data {
        Data(SHA256.hash(data: Data("macremote-vector:\(label)".utf8))).prefix(count)
    }

    static let hostDeviceID = "6F1C2B9E-4D3A-4E8B-9C11-2A7F5D0E3B44"
    static let clientDeviceID = "A2D4F6E8-1B3C-4D5E-8F70-9A1B2C3D4E5F"
    static let macID = "K7QX-M4TZ".replacingOccurrences(of: "-", with: "")
    /// 2025-11-28 12:00:00 UTC; JSON dates are seconds since 2001-01-01 (Swift's default).
    static let sentDate = Date(timeIntervalSinceReferenceDate: 786_024_000)

    static var envelope: RelayMailbox.Envelope {
        .init(session: "3B5E7A90-1C2D-4E3F-8A9B-0C1D2E3F4A5B",
              message: .hello(deviceName: "Felix’ PC", deviceID: clientDeviceID, code: "287082"), sent: sentDate)
    }

    static var pairPayload: RelayMailbox.PairPayload {
        .init(deviceID: clientDeviceID, deviceName: "Felix’ PC", code: "287082")
    }

    // MARK: Build

    struct Mismatch: Error {}

    /// Self-check while building: both sides of every exchange must agree.
    static func require(_ ok: Bool) throws {
        guard ok else { throw Mismatch() }
    }

    static func make(envelopePlaintext: Data, pairPlaintext: Data) throws -> ProtocolVectors {
        let names = ["client-identity", "client-ephemeral", "host-identity", "host-ephemeral"]
        let keys = Dictionary(uniqueKeysWithValues: names.map { name -> (String, KeyVector) in
            let k = key(name)
            return (name, KeyVector(privateKey: k.rawRepresentation.hex, publicKey: k.publicKey.rawRepresentation.hex))
        })
        let clientIdentity = key("client-identity"), hostIdentity = key("host-identity")
        let clientPublic = clientIdentity.publicKey.rawRepresentation
        let hostPublic = hostIdentity.publicKey.rawRepresentation

        // LAN handshake and the first frames in both directions.
        let client = LANHandshake.Client(identity: clientIdentity, expectedHostKey: hostPublic,
                                         ephemeral: key("client-ephemeral"))
        let host = LANHandshake.Host(identity: hostIdentity, ephemeral: key("host-ephemeral"))
        let m1 = client.firstMessage
        let m2 = try host.reply(to: m1)
        var (m3, clientSession, _) = try client.finish(m2)
        var (hostSession, clientKey) = try host.finish(m3)
        precondition(clientKey == clientPublic)
        // Fixed bytes: Swift's JSONEncoder does not keep a stable key order, so peers parse JSON
        // and never compare it byte for byte.
        let hello = Data("{\"hello\":{\"deviceName\":\"Felix’ PC\",\"deviceID\":\"\(clientDeviceID)\"}}".utf8)
        try require(try MessageCoder.decode(SignalMessage.self, from: hello)
            == .hello(deviceName: "Felix’ PC", deviceID: clientDeviceID, code: nil))
        var frames: [FrameVector] = []
        for (index, plain) in [hello, Data("{\"bye\":{}}".utf8)].enumerated() {
            let sealed = try clientSession.seal(plain)
            try require(hostSession.open(sealed) == plain)
            frames.append(FrameVector(from: "client", counter: index, plaintext: plain.hex, frame: sealed.hex,
                                      wire: (UInt32(sealed.count).bigEndianData + sealed).hex))
        }
        let accepted = try MessageCoder.encode(SignalMessage.accepted())
        let hostFrame = try hostSession.seal(accepted)
        try require(clientSession.open(hostFrame) == accepted)
        frames.append(FrameVector(from: "host", counter: 0, plaintext: accepted.hex, frame: hostFrame.hex,
                                  wire: (UInt32(hostFrame.count).bigEndianData + hostFrame).hex))
        let lan = LANVector(
            message1: m1.hex, message2: m2.hex, message3: m3.hex,
            message1Wire: (UInt32(m1.count).bigEndianData + m1).hex,
            clientSendKey: clientSession.sendKey.data.hex, clientReceiveKey: clientSession.receiveKey.data.hex,
            frames: frames)

        // Relay: shared key, stream IDs, a sealed message and a pairing request.
        let shared = try RelayCrypto.sharedKey(myKey: clientIdentity, theirPublicKey: hostPublic)
        try require(RelayCrypto.sharedKey(myKey: hostIdentity, theirPublicKey: clientPublic).data == shared.data)
        let clientStream = RelayCrypto.streamID(key: shared, senderID: clientDeviceID)
        let hostStream = RelayCrypto.streamID(key: shared, senderID: hostDeviceID)
        let messageRecord = "m-\(clientStream)-0"
        let pairRecord = "pairreq-\(macID)-0"
        let nonce1 = bytes("relay-nonce-1", count: 12), nonce2 = bytes("relay-nonce-2", count: 12)
        let messageBox = try RelayCrypto.seal(envelopePlaintext, key: shared, recordName: messageRecord,
                                              nonce: try ChaChaPoly.Nonce(data: nonce1))
        let pairBox = try RelayCrypto.seal(pairPlaintext, key: shared, recordName: pairRecord,
                                           nonce: try ChaChaPoly.Nonce(data: nonce2))
        try require(RelayCrypto.open(messageBox, key: shared, recordName: messageRecord) == envelopePlaintext)
        let relay = RelayVector(
            hostDeviceID: hostDeviceID, clientDeviceID: clientDeviceID, macID: macID,
            sharedKey: shared.data.hex, clientStreamID: clientStream, hostStreamID: hostStream,
            messageRecordName: messageRecord, envelopePlaintext: envelopePlaintext.hex, messageBox: messageBox.hex,
            pairRequestRecordName: pairRecord, pairRequestPlaintext: pairPlaintext.hex, pairRequestBox: pairBox.hex)

        // Pairing: commitment and the number on both screens.
        let hostNonce = bytes("host-nonce"), clientNonce = bytes("client-nonce")
        let pairing = PairingVector(
            hostNonce: hostNonce.hex, clientNonce: clientNonce.hex,
            commitment: RelayCrypto.commitment(hostKey: hostPublic, clientKey: clientPublic, nonce: hostNonce).hex,
            lanComparisonCode: RelayCrypto.comparisonCode(hostKey: hostPublic, clientKey: clientPublic, nonces: clientNonce + hostNonce),
            relayComparisonCode: RelayCrypto.comparisonCode(hostKey: hostPublic, clientKey: clientPublic, nonces: hostNonce))

        // TOTP: RFC 6238 secret, cut to 6 digits.
        let secret = Data("12345678901234567890".utf8)
        let totp = TOTP(secret: secret)
        let times: [Double] = [59, 1_111_111_109, 1_234_567_890, 2_000_000_000]
        let totpVector = TOTPVector(
            secret: secret.hex, base32: Base32.encode(secret),
            provisioningURI: totp.provisioningURI(account: macID),
            cases: times.map { TOTPCase(unixTime: Int($0), step: Int(totp.step(at: Date(timeIntervalSince1970: $0))),
                                        code: totp.code(at: Date(timeIntervalSince1970: $0))) })

        let codeInputs = ["k7qx-m4tz", "K7QX M4TZ", "K7QXM4T", "IO01K7QX", "k7qx-m4tz-9"]
        let codes = codeInputs.map { PairingCodeCase(input: $0, normalized: PairingCode.normalize($0)) }

        var hid: [String: UInt16] = [:]
        for usage in 0...0xFF {
            if let code = MacKeyCode.fromHIDUsage(usage) { hid[String(format: "0x%02X", usage)] = code }
        }

        let messages = try messageSamples.map { MessageVector(name: $0.name, channel: $0.channel, json: String(decoding: try $0.encode(), as: UTF8.self)) }

        return ProtocolVectors(
            version: 1,
            note: "Generated by ProtocolVectorTests.swift; format in docs/PROTOCOL.md. Byte strings are lowercase hex.",
            keys: keys, lanHandshake: lan, relay: relay, pairing: pairing, totp: totpVector,
            pairingCodes: codes, hidToMacKeyCode: hid, messages: messages)
    }

    // MARK: Messages

    struct Sample {
        let name: String
        let channel: String
        let encode: () throws -> Data
        let decodes: (Data) throws -> Bool

        init<T: Codable & Equatable>(_ name: String, _ channel: String, _ value: T) {
            self.name = name
            self.channel = channel
            encode = { try MessageCoder.encode(value) }
            decodes = { try MessageCoder.decode(T.self, from: $0) == value }
        }
    }

    static var messageSamples: [Sample] {
        let key = Data(repeating: 0xAB, count: 32)
        let fileID = UUID(uuidString: "0F1E2D3C-4B5A-4978-8796-A5B4C3D2E1F0")!
        let signal: [(String, SignalMessage)] = [
            ("hello", .hello(deviceName: "Felix’ PC", deviceID: clientDeviceID, code: nil)),
            ("hello-code", .hello(deviceName: "Felix’ PC", deviceID: clientDeviceID, code: "287082")),
            ("hello-token", .hello(deviceName: "Felix’ PC", deviceID: clientDeviceID, code: "t:q83vEjRWeJA=")),
            ("accepted", .accepted()),
            ("accepted-mac", .accepted(platform: .mac)),
            ("accepted-windows", .accepted(platform: .windows)),
            ("rejected", .rejected),
            ("codeRequired", .codeRequired),
            ("denied", .denied(reason: "Wrong code.", key: .wrongCode)),
            ("denied-lockedOut", .denied(reason: "Too many failed attempts. Please wait 4 minutes.", key: .lockedOut(minutes: 4))),
            ("denied-old", .denied(reason: "Mac not ready.", key: nil)),
            ("sessionToken", .sessionToken("q83vEjRWeJA=")),
            ("offer", .offer(sdp: "v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\n")),
            ("answer", .answer(sdp: "v=0\r\n")),
            ("candidate", .candidate(sdp: "candidate:1 1 udp 2122260223 192.168.1.20 54321 typ host", sdpMLineIndex: 0, sdpMid: "0")),
            ("bye", .bye),
            ("pairRequest", .pairRequest(deviceName: "Felix’ PC", deviceID: clientDeviceID, publicKey: key, code: "287082")),
            ("pairInfo", .pairInfo(deviceID: hostDeviceID, name: "Felix’ MacBook", publicKey: key, macID: macID, commitment: key)),
            ("pairNonce", .pairNonce(key)),
            ("pairReveal", .pairReveal(key)),
            ("pairConfirmed", .pairConfirmed),
            ("iceConfig", .iceConfig(servers: [IceServerConfig(urls: ["turns:turn.cloudflare.com:443?transport=tcp"], username: "u", credential: "c")], relayOnly: false)),
        ]
        let control: [(String, ControlMessage)] = [
            ("displays", .displays([DisplayInfo(id: 1, name: "Built-in Retina Display", width: 1512, height: 982)], activeID: 1)),
            ("cursorPosition", .cursorPosition(x: 0.5, y: 0.25)),
            ("notice", .notice("Capture failed", key: .captureFailed(detail: "x"))),
            ("info", .info("a.pdf is on the Mac", key: .fileSavedOnMac(name: "a.pdf"))),
            ("textFocus", .textFocus(true)),
            ("wakeInfo", .wakeInfo(WakeInfo(interfaces: [WakeInterface(macAddress: "a4:83:e7:12:34:56", ipv4: "192.168.1.20", broadcast: "192.168.1.255")]))),
            ("screenLocked", .screenLocked(false)),
            ("clipboard", .clipboard("Zeile 1\nZeile 2 – €")),
            ("selectDisplay", .selectDisplay(2)),
            ("pointerMove", .pointerMove(x: 0.25, y: 0.75)),
            ("mouseButton", .mouseButton(.left, isDown: true)),
            ("click", .click(.right, count: 2)),
            ("scroll", .scroll(dx: 0, dy: -12.5)),
            ("key", .key(code: MacKeyCode.returnKey, isDown: true, modifiers: [.command, .shift])),
            ("text", .text("Grüße 👋")),
            ("videoLimits", .videoLimits(.full)),
        ]
        let files: [(String, FileControl)] = [
            ("file-offer", .offer(id: fileID, name: "Bericht.pdf", size: 123_456, purpose: nil)),
            ("file-offer-clipboard", .offer(id: fileID, name: "clipboard.png", size: 2048, purpose: FileTransferManager.clipboardPurpose)),
            ("file-complete", .complete(id: fileID, sha256: String(repeating: "ab", count: 32))),
            ("file-cancel", .cancel(id: fileID)),
        ]
        return signal.map { Sample("signal/\($0.0)", "signaling", $0.1) }
            + control.map { Sample("control/\($0.0)", "control", $0.1) }
            + files.map { Sample("files/\($0.0)", "files", $0.1) }
    }
}

// MARK: File format

struct ProtocolVectors: Codable, Equatable {
    var version: Int
    var note: String
    var keys: [String: KeyVector]
    var lanHandshake: LANVector
    var relay: RelayVector
    var pairing: PairingVector
    var totp: TOTPVector
    var pairingCodes: [PairingCodeCase]
    var hidToMacKeyCode: [String: UInt16]
    var messages: [MessageVector]
}

struct KeyVector: Codable, Equatable { var privateKey: String; var publicKey: String }

struct LANVector: Codable, Equatable {
    var message1, message2, message3, message1Wire: String
    var clientSendKey, clientReceiveKey: String
    var frames: [FrameVector]
}

struct FrameVector: Codable, Equatable {
    var from: String
    var counter: Int
    var plaintext, frame, wire: String
}

struct RelayVector: Codable, Equatable {
    var hostDeviceID, clientDeviceID, macID: String
    var sharedKey, clientStreamID, hostStreamID: String
    var messageRecordName, envelopePlaintext, messageBox: String
    var pairRequestRecordName, pairRequestPlaintext, pairRequestBox: String
}

struct PairingVector: Codable, Equatable {
    var hostNonce, clientNonce, commitment, lanComparisonCode, relayComparisonCode: String
}

struct TOTPVector: Codable, Equatable {
    var secret, base32, provisioningURI: String
    var cases: [TOTPCase]
}

struct TOTPCase: Codable, Equatable { var unixTime: Int; var step: Int; var code: String }
struct PairingCodeCase: Codable, Equatable { var input: String; var normalized: String? }
struct MessageVector: Codable, Equatable { var name: String; var channel: String; var json: String }

// MARK: Helpers

private extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }

    init?(hex: String) {
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        self = data
    }
}

private extension UInt32 {
    var bigEndianData: Data { withUnsafeBytes(of: bigEndian) { Data($0) } }
}

private extension SymmetricKey {
    var data: Data { withUnsafeBytes { Data($0) } }
}
