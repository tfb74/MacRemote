import Foundation
import Network

/// Messages used to set up a session before the peer connection exists.
public enum SignalMessage: Codable, Equatable, Sendable {
    /// `deviceID` is a stable per-installation ID the host can remember as trusted.
    /// `code` is the current authenticator code, if the user entered one (D13).
    case hello(deviceName: String, deviceID: String, code: String?)
    /// `platform` tells the client what it controls, so it can map shortcuts (D32).
    /// Optional: older hosts leave it out (then it is a Mac), older clients ignore it.
    case accepted(platform: HostPlatform? = nil)
    case rejected
    /// The Mac wants an authenticator code for this session.
    case codeRequired
    /// Refused with a reason to show, e.g. a wrong code or a lockout. `reason` is in the Mac's
    /// language (for older clients); `key` lets a newer client word it in its own (D23).
    case denied(reason: String, key: DenialReason? = nil)
    /// After a session authorized by code: lets this device skip the code for a while.
    /// Sent back in `hello` as code `t:<token>`.
    case sessionToken(String)
    case offer(sdp: String)
    case answer(sdp: String)
    case candidate(sdp: String, sdpMLineIndex: Int32, sdpMid: String?)
    case bye
    // Pairing: authenticator code plus number comparison (D14, D20). In the LAN the number comes
    // from a commit-then-reveal exchange, so nobody in the middle can steer both screens to the
    // same number: pairRequest → pairInfo(commitment) → pairNonce → pairReveal.
    case pairRequest(deviceName: String, deviceID: String, publicKey: Data, code: String)
    /// Host → client after the code was accepted; `commitment` binds the host's nonce.
    case pairInfo(deviceID: String, name: String, publicKey: Data, macID: String, commitment: Data)
    /// Client → host: the client's nonce, sent only after the commitment arrived.
    case pairNonce(Data)
    /// Host → client: the committed nonce (LAN), or the host's fresh nonce (relay).
    case pairReveal(Data)
    /// Sent by each side once its user confirmed that both screens show the same number.
    case pairConfirmed
    /// Host → client before the offer: extra ICE servers (TURN) and whether to force the relay (D16).
    case iceConfig(servers: [IceServerConfig], relayOnly: Bool)
}

/// The operating system of the host (D32). A string wrapper, not an enum, so a value from a
/// newer host still decodes and the session goes on; unknown platforms count as a Mac.
public struct HostPlatform: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static let mac = HostPlatform(rawValue: "mac")
    public static let windows = HostPlatform(rawValue: "windows")

    /// Windows hosts take Ctrl where a Mac takes ⌘ (D32).
    public var usesControlForShortcuts: Bool { self == .windows }
}

/// Transport for `SignalMessage`s: `SecureConnection` in the LAN, `RelaySignalingChannel`
/// over iCloud. Callbacks arrive on the main queue.
public protocol SignalingChannel: AnyObject {
    var onMessage: ((SignalMessage) -> Void)? { get set }
    var onClose: (() -> Void)? { get set }
    func start()
    func send(_ message: SignalMessage)
    func close()
    /// Slow channels (CloudKit) get one SDP with every ICE candidate instead of trickle ICE (D11).
    var bundlesCandidates: Bool { get }
}

public extension SignalingChannel {
    var bundlesCandidates: Bool { false }
}
