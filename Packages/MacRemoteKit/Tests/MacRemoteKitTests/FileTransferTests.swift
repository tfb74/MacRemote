import XCTest
@testable import MacRemoteKit

/// Signaling between two sessions in the same process.
private final class LoopbackChannel: SignalingChannel {
    var onMessage: ((SignalMessage) -> Void)?
    var onClose: (() -> Void)?
    weak var peer: LoopbackChannel?

    func start() {}
    func close() {}

    func send(_ message: SignalMessage) {
        DispatchQueue.main.async { self.peer?.onMessage?(message) }
    }

    static func pair() -> (LoopbackChannel, LoopbackChannel) {
        let a = LoopbackChannel(), b = LoopbackChannel()
        a.peer = b
        b.peer = a
        return (a, b)
    }
}

@MainActor
private final class StateWatcher: PeerSessionDelegate {
    var onConnected: (() -> Void)?
    func peerSession(_ session: PeerSession, didChangeState state: PeerSession.State) {
        if state == .connected { onConnected?() }
    }
    func peerSession(_ session: PeerSession, didReceive message: ControlMessage) {}
}

final class FileTransferTests: XCTestCase {
    /// Real WebRTC data channels over loopback: both directions, checksum verified, bytes compared.
    @MainActor
    func testFilesTravelBothWaysOverRealDataChannels() throws {
        let (hostSignal, clientSignal) = LoopbackChannel.pair()
        let host = PeerSession(role: .host, signaling: hostSignal, iceServers: [])
        let client = PeerSession(role: .client, signaling: clientSignal, iceServers: [])
        hostSignal.onMessage = { host.handle($0) }
        clientSignal.onMessage = { client.handle($0) }

        let hostWatcher = StateWatcher(), clientWatcher = StateWatcher()
        host.delegate = hostWatcher
        client.delegate = clientWatcher
        let connected = expectation(description: "connected")
        connected.expectedFulfillmentCount = 2
        hostWatcher.onConnected = { connected.fulfill() }
        clientWatcher.onConnected = { connected.fulfill() }
        let started = Date()
        host.startAsOfferer()
        wait(for: [connected], timeout: 15)
        print("⏱ connect: \(String(format: "%.2f", Date().timeIntervalSince(started))) s")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        host.files.receiveDirectory = dir.appendingPathComponent("host-in")
        client.files.receiveDirectory = dir.appendingPathComponent("client-in")

        // 3 MB = ~46 chunks of 64 KB, enough to exercise backpressure and ordering.
        let big = Data((0..<3_000_000).map { _ in UInt8.random(in: .min ... .max) })
        let bigURL = dir.appendingPathComponent("gross.bin")
        try big.write(to: bigURL)
        let small = Data("Grüße vom iPad 👋".utf8) + Data(repeating: 7, count: 300_000)
        let smallURL = dir.appendingPathComponent("klein.txt")
        try small.write(to: smallURL)

        let toClient = expectation(description: "client received")
        let toHost = expectation(description: "host received")
        var clientGot: (URL, String)?
        var hostGot: (URL, String)?
        client.files.onReceived = { clientGot = ($0, $1); toClient.fulfill() }
        host.files.onReceived = { hostGot = ($0, $1); toHost.fulfill() }
        host.files.onFailed = { XCTFail("host: \($0)") }
        client.files.onFailed = { XCTFail("client: \($0)") }

        let sendStart = Date()
        host.files.send(fileAt: bigURL)
        client.files.send(fileAt: smallURL)
        wait(for: [toClient, toHost], timeout: 30)
        print("⏱ transfer 3.3 MB: \(String(format: "%.2f", Date().timeIntervalSince(sendStart))) s")

        XCTAssertEqual(clientGot?.1, "gross.bin")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(clientGot?.0)), big)
        XCTAssertEqual(hostGot?.1, "klein.txt")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(hostGot?.0)), small)

        host.close()
        client.close()
    }

    func testChunkIDRoundTrip() {
        let id = UUID()
        XCTAssertEqual(FileTransferManager.uuid(FileTransferManager.idData(id)), id)
        XCTAssertNil(FileTransferManager.uuid(Data([1, 2, 3])))
    }
}
