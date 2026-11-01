import XCTest
@testable import MacRemoteKit

/// Reading order of a relay stream when messages go missing.
final class StreamCursorTests: XCTestCase {
    private let now = Date()

    private func advance(_ cursor: inout StreamCursor, _ present: Set<Int>, head: Int? = nil, at offset: TimeInterval = 0) -> [Int] {
        cursor.advance(present: present, head: head, lookahead: 5, gapTimeout: 10, now: now.addingTimeInterval(offset))
    }

    func testReadsInOrder() {
        var cursor = StreamCursor(next: 3)
        XCTAssertEqual(advance(&cursor, [3, 4]), [3, 4])
        XCTAssertEqual(cursor.next, 5)
    }

    /// Without proof that it was written, a missing message gets 10 s to show up.
    func testWaitsForGapThenSkips() {
        var cursor = StreamCursor(next: 0)
        XCTAssertEqual(advance(&cursor, [1, 2]), [])
        XCTAssertEqual(advance(&cursor, [1, 2], at: 5), [])
        XCTAssertEqual(cursor.next, 0)
        XCTAssertEqual(advance(&cursor, [1, 2], at: 11), [1, 2])
        XCTAssertEqual(cursor.next, 3)
    }

    /// A gap at another number starts its own timer.
    func testNewGapGetsFreshTimer() {
        var cursor = StreamCursor(next: 0)
        XCTAssertEqual(advance(&cursor, [1]), [])
        XCTAssertEqual(advance(&cursor, [0, 2], at: 9), [0])
        XCTAssertEqual(cursor.next, 1)
        XCTAssertEqual(advance(&cursor, [2], at: 12), [], "gap at 1 is new, must not reuse the old timestamp")
        XCTAssertEqual(advance(&cursor, [2], at: 23), [2])
    }

    /// The head proves the numbers below it were written: missing ones are gone, skip at once.
    func testHeadSkipsDeletedRightAway() {
        var cursor = StreamCursor(next: 0)
        XCTAssertEqual(advance(&cursor, [3], head: 4), [3])
        XCTAssertEqual(cursor.next, 4)
    }

    /// Present messages are never skipped, even when the sender is far ahead.
    func testHeadNeverDropsPresentMessages() {
        var cursor = StreamCursor(next: 10)
        XCTAssertEqual(advance(&cursor, [10, 11, 12, 13, 14], head: 40), [10, 11, 12, 13, 14])
        XCTAssertEqual(cursor.next, 15)
    }

    /// Away for long: jump close to the head instead of crawling through deleted numbers.
    func testFarBehindJumpsToHead() {
        var cursor = StreamCursor(next: 10)
        XCTAssertEqual(advance(&cursor, [], head: 500), [])
        XCTAssertEqual(cursor.next, 495)
    }

    /// A malicious peer's head near Int.max must neither crash us nor push us arbitrarily far.
    func testAbsurdHeadIsIgnored() {
        var cursor = StreamCursor(next: 10)
        XCTAssertEqual(advance(&cursor, [], head: Int.max), [])
        XCTAssertEqual(cursor.next, 10)
        XCTAssertEqual(advance(&cursor, [], head: -5), [])
        XCTAssertEqual(cursor.next, 10)
        XCTAssertEqual(StreamCursor(next: Int.max).next, StreamCursor.maxSequence)
        XCTAssertEqual(StreamCursor(next: -3).next, 0)
        var far = StreamCursor(next: StreamCursor.maxSequence)
        XCTAssertEqual(advance(&far, [], head: StreamCursor.maxSequence), [])
    }

    func testNothingNewStaysPut() {
        var cursor = StreamCursor(next: 7)
        XCTAssertEqual(advance(&cursor, [], head: 7), [])
        XCTAssertEqual(cursor.next, 7)
    }
}
