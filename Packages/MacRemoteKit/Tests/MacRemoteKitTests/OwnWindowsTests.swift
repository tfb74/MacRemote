import CoreGraphics
import XCTest
@testable import MacRemoteKit

final class OwnWindowsTests: XCTestCase {
    private let own: Int32 = 100
    private let pairingAlert = OwnWindows.Window(number: 1, ownerPID: 100, bounds: CGRect(x: 100, y: 100, width: 400, height: 200), alpha: 1)
    private let curtain = OwnWindows.Window(number: 2, ownerPID: 100, bounds: CGRect(x: 0, y: 0, width: 2000, height: 1200), alpha: 1)

    func testOverlayOfAnotherAppDoesNotHideOurWindow() {
        let overlay = OwnWindows.Window(number: 9, ownerPID: 555, bounds: CGRect(x: 0, y: 0, width: 2000, height: 1200), alpha: 0.01)
        XCTAssertTrue(OwnWindows.covers(CGPoint(x: 200, y: 150), windows: [overlay, pairingAlert, curtain], ownPID: own, passThrough: [2]))
    }

    func testCurtainAndOtherAppsDoNotBlock() {
        XCTAssertFalse(OwnWindows.covers(CGPoint(x: 900, y: 900), windows: [pairingAlert, curtain], ownPID: own, passThrough: [2]))
        let other = OwnWindows.Window(number: 3, ownerPID: 555, bounds: CGRect(x: 800, y: 800, width: 300, height: 300), alpha: 1)
        XCTAssertFalse(OwnWindows.covers(CGPoint(x: 900, y: 900), windows: [other], ownPID: own, passThrough: []))
    }

    func testInvisibleOwnWindowDoesNotBlock() {
        let hidden = OwnWindows.Window(number: 4, ownerPID: 100, bounds: CGRect(x: 0, y: 0, width: 50, height: 50), alpha: 0)
        XCTAssertFalse(OwnWindows.covers(CGPoint(x: 10, y: 10), windows: [hidden], ownPID: own, passThrough: []))
    }
}
