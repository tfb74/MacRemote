import Foundation
import Network

/// Messages used to set up a session before the peer connection exists.
public enum SignalMessage: Codable, Equatable, Sendable {
    /// `deviceID` is a stable per-installation ID the host can remember as trusted.
    /// `code` is the current authenticator code, if the user entered one (D13).
    case hello(deviceName: String, deviceID: String, code: String?)
    case accepted
    case rejected
    /// The Mac wants an authenticator code for this session.
    case codeRequired
    /// Refused with a reason to show, e.g. a wrong code or a lockout.
    case denied(reason: String)
    /// After a session authorized by code: lets this device skip the code for a while.
    /// Sent back in `hello` as code `t:<token>`.
    case sessionToken(String)
    case offer(sdp: String)
    case answer(sdp: String)
    case candidate(sdp: String, sdpMLineIndex: Int32, sdpMid: String?)
    case bye
    // Pairing by number comparison in the LAN (D14)
    case pairRequest(deviceName: String, deviceID: String, publicKey: Data)
    case pairInfo(deviceID: String, name: String, publicKey: Data, macID: String)
    case pairConfirmed
    /// Host → client before the offer: extra ICE servers (TURN) and whether to force the relay (D16).
    case iceConfig(servers: [IceServerConfig], relayOnly: Bool)
}

/// Transport for `SignalMessage`s. Bonjour/TCP in the LAN today; CloudKit for
/// internet connections in a later milestone. Callbacks arrive on the main queue.
public protocol SignalingChannel: AnyObject {
    var onMessage: ((SignalMessage) -> Void)? { get set }
    var onClose: (() -> Void)? { get set }
    func start()
    func send(_ message: SignalMessage)
    func close()
}

/// A TCP connection carrying length-prefixed (UInt32, big endian) JSON messages.
public final class FramedConnection: SignalingChannel {
    public var onMessage: ((SignalMessage) -> Void)?
    public var onClose: (() -> Void)?

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "macremote.signaling")
    private var closed = false

    public init(connection: NWConnection) {
        self.connection = connection
    }

    public convenience init(endpoint: NWEndpoint) {
        self.init(connection: NWConnection(to: endpoint, using: .tcp))
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.finish()
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveHeader()
    }

    public func send(_ message: SignalMessage) {
        guard let body = try? MessageCoder.encode(message) else { return }
        var length = UInt32(body.count).bigEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(body)
        connection.send(content: frame, completion: .contentProcessed { _ in })
    }

    public func close() {
        connection.cancel()
    }

    private func receiveHeader() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            guard let data, data.count == 4, error == nil else {
                if isComplete || error != nil { self.finish() }
                return
            }
            let length = data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
            self.receiveBody(length: Int(length))
        }
    }

    private func receiveBody(length: Int) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
            guard let self else { return }
            guard let data, data.count == length, error == nil else {
                self.finish()
                return
            }
            if let message = try? MessageCoder.decode(SignalMessage.self, from: data) {
                DispatchQueue.main.async { self.onMessage?(message) }
            }
            self.receiveHeader()
        }
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        connection.cancel()
        DispatchQueue.main.async { self.onClose?() }
    }
}
