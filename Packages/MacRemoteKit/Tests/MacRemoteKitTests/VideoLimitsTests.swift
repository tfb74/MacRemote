import XCTest
@testable import MacRemoteKit

final class VideoLimitsTests: XCTestCase {
    func testProfiles() {
        XCTAssertEqual(VideoLimits.full, VideoLimits(maxFramesPerSecond: 30, maxPixelDimension: 3840, maxBitrateKbps: 20_000, isPaused: false))
        XCTAssertEqual(VideoLimits.saver(screenLongEdge: 2420), VideoLimits(maxFramesPerSecond: 15, maxPixelDimension: 2420, maxBitrateKbps: 6_000, isPaused: false))
    }

    func testClampedUpperBounds() {
        let limits = VideoLimits(maxFramesPerSecond: 1000, maxPixelDimension: 99_999, maxBitrateKbps: 1_000_000, isPaused: true).clamped()
        XCTAssertEqual(limits, VideoLimits(maxFramesPerSecond: 30, maxPixelDimension: 3840, maxBitrateKbps: 20_000, isPaused: true))
    }

    func testClampedLowerBounds() {
        let limits = VideoLimits(maxFramesPerSecond: 0, maxPixelDimension: 0, maxBitrateKbps: 0, isPaused: false).clamped()
        XCTAssertEqual(limits, VideoLimits(maxFramesPerSecond: 5, maxPixelDimension: 960, maxBitrateKbps: 500, isPaused: false))
    }

    func testClampedKeepsValidValues() {
        XCTAssertEqual(VideoLimits.full.clamped(), .full)
        XCTAssertEqual(VideoLimits.saver(screenLongEdge: 2420).clamped(), .saver(screenLongEdge: 2420))
    }

    func testScaledSize() {
        XCTAssertTrue(VideoLimits.scaledSize(width: 3024, height: 1964, maxDimension: 3840) == (3024, 1964))
        XCTAssertTrue(VideoLimits.scaledSize(width: 6016, height: 3384, maxDimension: 3840) == (3840, 2160))
        XCTAssertTrue(VideoLimits.scaledSize(width: 3024, height: 1964, maxDimension: 2420) == (2420, 1570))
    }

    func testScaledSizeIsEven() {
        let size = VideoLimits.scaledSize(width: 1001, height: 603, maxDimension: 3840)
        XCTAssertEqual(size.width % 2, 0)
        XCTAssertEqual(size.height % 2, 0)
    }
}
