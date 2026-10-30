import XCTest
@testable import MacRemoteKit

/// Signaling that goes nowhere; enough for tests that never connect.
private final class SilentChannel: SignalingChannel {
    var onMessage: ((SignalMessage) -> Void)?
    var onClose: (() -> Void)?
    func start() {}
    func close() {}
    func send(_ message: SignalMessage) {}
}

final class PeerSessionTests: XCTestCase {
    @MainActor
    func testVideoLimitsReachTheEncoder() {
        let host = PeerSession(role: .host, signaling: SilentChannel(), iceServers: [])
        defer { host.close() }
        _ = host.makeVideoSource()
        XCTAssertEqual(host.videoEncodingSnapshot.map(\.bitrate), [20_000_000])

        host.setVideoLimits(.saver(screenLongEdge: 2420))
        XCTAssertEqual(host.videoEncodingSnapshot.map(\.bitrate), [6_000_000])
        XCTAssertEqual(host.videoEncodingSnapshot.map(\.framerate), [15])
        XCTAssertEqual(host.videoEncodingSnapshot.map(\.isActive), [true])

        var paused = VideoLimits.full
        paused.isPaused = true
        host.setVideoLimits(paused)
        XCTAssertEqual(host.videoEncodingSnapshot.map(\.isActive), [false])
        XCTAssertEqual(host.videoEncodingSnapshot.map(\.framerate), [30])
    }

    @MainActor
    func testVideoLimitsWithoutSenderDoNothing() {
        let client = PeerSession(role: .client, signaling: SilentChannel(), iceServers: [])
        defer { client.close() }
        client.setVideoLimits(.full)
        XCTAssertTrue(client.videoEncodingSnapshot.isEmpty)
    }
}
