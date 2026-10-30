import Foundation

/// Limits the client asks the host to apply to the video stream (energy saving).
/// The host clamps them with `clamped()` and never exceeds `VideoLimits.full`.
public struct VideoLimits: Codable, Equatable, Sendable {
    public var maxFramesPerSecond: Int
    /// Longest edge of the stream in pixels.
    public var maxPixelDimension: Int
    public var maxBitrateKbps: Int
    /// When true the host stops sending video (client in background).
    public var isPaused: Bool

    public init(maxFramesPerSecond: Int, maxPixelDimension: Int, maxBitrateKbps: Int, isPaused: Bool) {
        self.maxFramesPerSecond = maxFramesPerSecond
        self.maxPixelDimension = maxPixelDimension
        self.maxBitrateKbps = maxBitrateKbps
        self.isPaused = isPaused
    }

    /// Today's behavior: native resolution up to 3840 px, 30 fps, 20 Mbit/s.
    public static let full = VideoLimits(maxFramesPerSecond: 30, maxPixelDimension: 3840, maxBitrateKbps: 20_000, isPaused: false)

    /// 15 fps at the client's own pixel size, 6 Mbit/s.
    public static func saver(screenLongEdge: Int) -> VideoLimits {
        VideoLimits(maxFramesPerSecond: 15, maxPixelDimension: screenLongEdge, maxBitrateKbps: 6_000, isPaused: false)
    }

    /// Forces the values into the range the host is willing to serve.
    public func clamped() -> VideoLimits {
        VideoLimits(
            maxFramesPerSecond: min(max(maxFramesPerSecond, 5), Self.full.maxFramesPerSecond),
            maxPixelDimension: min(max(maxPixelDimension, 960), Self.full.maxPixelDimension),
            maxBitrateKbps: min(max(maxBitrateKbps, 500), Self.full.maxBitrateKbps),
            isPaused: isPaused
        )
    }

    /// Scales so the longest edge is at most `maxDimension`; results are even (encoders need that).
    public static func scaledSize(width: Int, height: Int, maxDimension: Int) -> (width: Int, height: Int) {
        var w = Double(width)
        var h = Double(height)
        let longest = max(w, h)
        if longest > Double(maxDimension) {
            let factor = Double(maxDimension) / longest
            w *= factor
            h *= factor
        }
        return (Int(w) & ~1, Int(h) & ~1)
    }
}
