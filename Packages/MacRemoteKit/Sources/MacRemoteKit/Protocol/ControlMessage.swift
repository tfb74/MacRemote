import Foundation

/// A display of the host Mac as announced to the client.
public struct DisplayInfo: Codable, Equatable, Identifiable, Sendable {
    public let id: UInt32
    public let name: String
    /// Size in points; the client uses it for the aspect ratio of the video.
    public let width: Double
    public let height: Double

    public init(id: UInt32, name: String, width: Double, height: Double) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
    }

    public var aspectRatio: Double { height > 0 ? width / height : 16.0 / 9.0 }
}

public enum MouseButton: String, Codable, Sendable {
    case left, right
}

public struct KeyModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let shift = KeyModifiers(rawValue: 1 << 0)
    public static let control = KeyModifiers(rawValue: 1 << 1)
    public static let option = KeyModifiers(rawValue: 1 << 2)
    public static let command = KeyModifiers(rawValue: 1 << 3)
}

/// Messages exchanged over the WebRTC data channel once a session is up.
/// Pointer coordinates are normalized to 0...1 relative to the active display.
public enum ControlMessage: Codable, Equatable, Sendable {
    // Host -> client
    case displays([DisplayInfo], activeID: UInt32)
    /// The real cursor position, so the trackpad mode starts where the Mac cursor is.
    case cursorPosition(x: Double, y: Double)
    /// A problem on the Mac the user should know about, e.g. screen capture failed.
    /// The text is in the Mac's language; `key` lets a newer client word it itself (D23).
    case notice(String, key: HostNotice? = nil)
    /// Neutral information, e.g. where a received file was saved. `key` as for `notice`.
    case info(String, key: HostNotice? = nil)
    /// Whether the focused element on the Mac takes text, so the client can show its keyboard.
    case textFocus(Bool)
    /// Network data so the client can wake the Mac later with Wake-on-LAN.
    case wakeInfo(WakeInfo)
    /// The Mac's screen got locked or unlocked; the client shows a banner while locked.
    case screenLocked(Bool)

    // Both directions
    /// Copied text; at most `ControlMessage.clipboardLimit` characters.
    case clipboard(String)

    // Client -> host
    case selectDisplay(UInt32)
    case pointerMove(x: Double, y: Double)
    case mouseButton(MouseButton, isDown: Bool)
    /// A complete press/release; `count` is the click state (2 = double click).
    case click(MouseButton, count: Int)
    case scroll(dx: Double, dy: Double)
    /// `code` is a macOS virtual key code (see `MacKeyCode`).
    case key(code: UInt16, isDown: Bool, modifiers: KeyModifiers)
    case text(String)
    /// Energy saving: the limits the host should apply to capture and encoder.
    case videoLimits(VideoLimits)
}

public extension ControlMessage {
    /// WebRTC data channel messages must stay well below 256 KiB.
    static let clipboardLimit = 100_000
}

public enum MessageCoder {
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        try encoder.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decoder.decode(type, from: data)
    }
}
