import CryptoKit
import Foundation
import Network

/// LAN signaling over TCP: length-prefixed (UInt32, big endian) frames, encrypted and mutually
/// authenticated with the devices' long-term keys (D20). Nothing is sent in plain text but the
/// handshake's public keys.
public final class SecureConnection: SignalingChannel {
    public enum Role {
        case host(identity: Curve25519.KeyAgreement.PrivateKey)
        /// `expectedHostKey`: the paired Mac's key; nil only while pairing.
        case client(identity: Curve25519.KeyAgreement.PrivateKey, expectedHostKey: Data?)
    }

    public enum Failure: Equatable {
        /// The other side is not the paired Mac.
        case wrongHost
        case handshake
    }

    /// Signaling messages are small; this keeps an unauthenticated peer from making us buffer gigabytes.
    public static let maxFrameSize = 256 * 1024
    static let handshakeTimeout: TimeInterval = 10

    public var onMessage: ((SignalMessage) -> Void)?
    public var onClose: (() -> Void)?
    /// The other side's long-term public key once the handshake is done (main queue). On the
    /// host it is proven by the first message that arrives, as only those decrypt.
    public private(set) var remoteKey: Data?
    /// Why the connection closed, if the handshake went wrong (main queue).
    public private(set) var failure: Failure?

    private let connection: NWConnection
    private let role: Role
    private let queue = DispatchQueue(label: "macremote.signaling")
    // State below is only touched on `queue`.
    private var client: LANHandshake.Client?
    private var host: LANHandshake.Host?
    private var session: LANHandshake.Session?
    private var outbox: [SignalMessage] = []
    private var hostRepliedOnce = false
    private var closing = false
    private var closed = false

    public init(connection: NWConnection, role: Role) {
        self.connection = connection
        self.role = role
    }

    /// The other side's address, for per-sender limits. IPv6 counts per /64 network, as one
    /// device can pick many addresses inside its own.
    public var remoteHost: String? {
        guard case let .hostPort(host, _) = connection.endpoint else { return nil }
        if case let .ipv6(address) = host {
            return address.rawValue.prefix(8).map { String(format: "%02x", $0) }.joined()
        }
        return "\(host)"
    }

    public convenience init(endpoint: NWEndpoint, role: Role) {
        self.init(connection: NWConnection(to: endpoint, using: .tcp), role: role)
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.finish(.handshake)
            default:
                break
            }
        }
        connection.start(queue: queue)
        queue.async { [self] in
            switch role {
            case let .client(identity, expectedHostKey):
                let client = LANHandshake.Client(identity: identity, expectedHostKey: expectedHostKey)
                self.client = client
                sendFrame(client.firstMessage)
            case let .host(identity):
                host = LANHandshake.Host(identity: identity)
            }
            receiveHeader()
        }
        queue.asyncAfter(deadline: .now() + Self.handshakeTimeout) { [weak self] in
            guard let self, self.session == nil else { return }
            self.finish(.handshake)
        }
    }

    /// Messages sent before the handshake is done wait until it is.
    public func send(_ message: SignalMessage) {
        queue.async { [self] in
            guard !closed else { return }
            guard session != nil else { return outbox.append(message) }
            seal(message)
        }
    }

    /// Lets queued messages (e.g. a refusal with its reason) go out before the connection closes.
    public func close() {
        queue.async { [self] in
            guard !closed else { return }
            // A refusal is final: nothing that arrives from now on is handed out.
            closing = true
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { [weak self] _ in self?.connection.cancel() })
            queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.connection.cancel() }
        }
    }

    // MARK: Frames

    static func isAcceptableFrameLength(_ length: Int) -> Bool {
        length > 0 && length <= maxFrameSize
    }

    private func seal(_ message: SignalMessage) {
        guard let body = try? MessageCoder.encode(message), let frame = try? session?.seal(body) else { return }
        guard Self.isAcceptableFrameLength(frame.count) else {
            Log.signaling.error("Signaling message too large: \(frame.count) bytes")
            return
        }
        sendFrame(frame)
    }

    private func sendFrame(_ body: Data) {
        var length = UInt32(body.count).bigEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(body)
        connection.send(content: frame, completion: .contentProcessed { _ in })
    }

    private func receiveHeader() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            guard let data, data.count == 4, error == nil else { return self.finish(nil) }
            let length = Int(data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
            guard Self.isAcceptableFrameLength(length) else { return self.finish(.handshake) }
            self.receiveBody(length: length)
        }
    }

    private func receiveBody(length: Int) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
            guard let self else { return }
            guard let data, data.count == length, error == nil else { return self.finish(nil) }
            self.handleFrame(data)
            if !self.closed { self.receiveHeader() }
        }
    }

    private func handleFrame(_ frame: Data) {
        guard !closing else { return }
        do {
            if session != nil {
                let body = try session!.open(frame)
                let message = try MessageCoder.decode(SignalMessage.self, from: body)
                DispatchQueue.main.async { if !self.isClosedOnMain { self.onMessage?(message) } }
            } else if let client {
                let (reply, session, hostKey) = try client.finish(frame)
                sendFrame(reply)
                established(session, remoteKey: hostKey)
            } else if let host {
                if !hostRepliedOnce {
                    hostRepliedOnce = true
                    sendFrame(try host.reply(to: frame))
                } else {
                    let (session, clientKey) = try host.finish(frame)
                    established(session, remoteKey: clientKey)
                }
            }
        } catch LANHandshake.HandshakeError.wrongHost {
            Log.signaling.error("LAN host failed to prove the paired key")
            finish(.wrongHost)
        } catch {
            // A frame that does not open is an attack or corruption; never skip it.
            finish(.handshake)
        }
    }

    private func established(_ session: LANHandshake.Session, remoteKey: Data) {
        self.session = session
        client = nil
        host = nil
        DispatchQueue.main.async { self.remoteKey = remoteKey }
        let waiting = outbox
        outbox = []
        waiting.forEach(seal)
    }

    // MARK: Close

    /// Mirrors `closed` for callbacks already queued on the main queue.
    private var isClosedOnMain = false

    private func finish(_ failure: Failure?) {
        guard !closed else { return }
        closed = true
        connection.cancel()
        let reason = session == nil ? failure : nil
        DispatchQueue.main.async {
            self.isClosedOnMain = true
            if self.failure == nil { self.failure = reason }
            self.onClose?()
        }
    }
}
