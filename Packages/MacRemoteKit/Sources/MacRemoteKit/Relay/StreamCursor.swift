import Foundation

/// Read position in one numbered relay stream (`m-<stream>-<n>`), free of CloudKit so it can be
/// tested. Messages must be read in order, but a number can go missing for good: senders delete
/// their records after five minutes, and a save can fail after taking its number.
struct StreamCursor: Equatable {
    /// Far beyond any real stream; keeps peer-supplied numbers from overflowing `Int` (D27).
    static let maxSequence = 1 << 40
    /// A head further ahead than this is not believed (a peer cannot push us arbitrarily far).
    static let maxHeadJump = 1 << 20

    var next: Int
    /// The missing number we are waiting for, and since when.
    var gapSeq: Int?
    var gapSince: Date?

    init(next: Int) {
        self.next = Self.clamped(next)
    }

    static func clamped(_ sequence: Int) -> Int {
        min(max(sequence, 0), maxSequence)
    }

    /// Returns the numbers to read now, in order, from `present` – the numbers found in the window
    /// `next ..< next + lookahead` fetched this poll. `head` is the sender's next number from its
    /// `h-<stream>` record: everything below it was written, so a missing one is gone, not late.
    mutating func advance(present: Set<Int>, head: Int?, lookahead: Int, gapTimeout: TimeInterval, now: Date) -> [Int] {
        let head = head.flatMap { $0 >= 0 && $0 <= Self.maxSequence && $0 - next <= Self.maxHeadJump ? $0 : nil }
        let windowEnd = next + lookahead
        var read: [Int] = []
        while next < windowEnd {
            if present.contains(next) {
                read.append(next)
                next += 1
                clearGap()
                continue
            }
            let later = (next + 1..<windowEnd).first(where: present.contains)
            if let head, head > next {
                // Written but gone: skip right away, up to the next message we have or the head.
                next = min(head, later ?? windowEnd)
                clearGap()
                continue
            }
            guard let later else { break }
            // Without proof it may still arrive: give it a moment, then go on.
            if gapSeq != next {
                gapSeq = next
                gapSince = now
            }
            guard let since = gapSince, now.timeIntervalSince(since) > gapTimeout else { break }
            next = later
            clearGap()
        }
        // Far behind (away for long): what lies between was deleted or is stale anyway.
        if read.isEmpty, let head, head > windowEnd {
            next = max(next, head - lookahead)
            clearGap()
        }
        return read
    }

    private mutating func clearGap() {
        gapSeq = nil
        gapSince = nil
    }
}
