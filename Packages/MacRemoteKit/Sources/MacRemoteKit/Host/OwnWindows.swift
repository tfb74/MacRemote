import CoreGraphics

// Window numbers are `CGWindowID` (UInt32) on macOS; that type is macOS-only.

/// MacRemote's own windows take local input only (D27).
public enum OwnWindows {
    public struct Window: Equatable, Sendable {
        public let number: UInt32
        public let ownerPID: Int32
        public let bounds: CGRect
        public let alpha: Double
        public init(number: UInt32, ownerPID: Int32, bounds: CGRect, alpha: Double) {
            self.number = number
            self.ownerPID = ownerPID
            self.bounds = bounds
            self.alpha = alpha
        }
    }

    /// True if one of our visible windows covers `point`, whatever lies above it. Checking only
    /// the topmost window would let a click-through overlay from another app hide ours.
    /// - Parameter passThrough: our windows that never take clicks (curtain, badge in pass-through mode).
    public static func covers(_ point: CGPoint, windows: [Window], ownPID: Int32, passThrough: Set<UInt32>) -> Bool {
        windows.contains {
            $0.ownerPID == ownPID && !passThrough.contains($0.number) && $0.alpha > 0 && $0.bounds.contains(point)
        }
    }
}
