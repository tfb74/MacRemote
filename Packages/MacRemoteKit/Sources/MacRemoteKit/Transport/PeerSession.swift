import Foundation
import WebRTC

public struct ConnectionStats: Equatable {
    public var roundTripMs: Double?
    public var framesPerSecond: Double?
    public var bitrateKbps: Double?
    /// ICE candidate type of the active route: "host" (LAN), "srflx"/"prflx" (P2P via NAT), "relay" (TURN).
    public var route: String?

    public init() {}
}

@MainActor
public protocol PeerSessionDelegate: AnyObject {
    func peerSession(_ session: PeerSession, didChangeState state: PeerSession.State)
    func peerSession(_ session: PeerSession, didReceive message: ControlMessage)
    func peerSession(_ session: PeerSession, didReceiveRemoteVideoTrack track: RTCVideoTrack)
}

public extension PeerSessionDelegate {
    func peerSession(_ session: PeerSession, didReceiveRemoteVideoTrack track: RTCVideoTrack) {}
}

/// One WebRTC connection between host and client: a screen video track
/// (host -> client) and a reliable "control" data channel (both directions).
/// The host creates the offer; signaling messages are fed in via `handle(_:)`.
public final class PeerSession: NSObject {
    public enum Role { case host, client }

    public enum State: Equatable {
        case connecting
        /// The data channel is open and input can flow.
        case connected
        case disconnected
        case failed
    }

    public weak var delegate: PeerSessionDelegate?
    /// File transfers in both directions, on their own channel so big files never delay input.
    public let files = FileTransferManager()
    public private(set) var state: State = .connecting

    public let role: Role
    private let signaling: SignalingChannel
    private var peerConnection: RTCPeerConnection!
    private var dataChannel: RTCDataChannel?
    private var videoSender: RTCRtpSender?
    private var pendingCandidates: [RTCIceCandidate] = []
    private var hasRemoteDescription = false
    private var lastStatsSample: (time: Date, bytes: Double)?
    /// From the channel: slow signaling (CloudKit) sends one SDP with all candidates.
    private let bundlesCandidates: Bool
    private var gatheringComplete = false
    private var gatheringWaiters: [() -> Void] = []
    /// The bundled SDP went out; candidates found after that are sent one by one.
    private var sentBundledDescription = false

    public static let defaultIceServers = [
        RTCIceServer(urlStrings: ["stun:stun.l.google.com:19302", "stun:stun.cloudflare.com:3478"]),
    ]

    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        let encoderFactory = RTCDefaultVideoEncoderFactory()
        // H.264 is hardware accelerated on every Apple device and handles screen content well.
        if let h264 = RTCDefaultVideoEncoderFactory.supportedCodecs().first(where: { $0.name == kRTCVideoCodecH264Name }) {
            encoderFactory.preferredCodec = h264
        }
        return RTCPeerConnectionFactory(encoderFactory: encoderFactory, decoderFactory: RTCDefaultVideoDecoderFactory())
    }()

    public init(role: Role, signaling: SignalingChannel,
                iceServers: [RTCIceServer] = PeerSession.defaultIceServers) {
        self.role = role
        self.signaling = signaling
        self.bundlesCandidates = signaling.bundlesCandidates
        super.init()

        let config = RTCConfiguration()
        config.iceServers = iceServers
        config.sdpSemantics = .unifiedPlan
        // Continual gathering never reports "complete", which bundling waits for.
        config.continualGatheringPolicy = bundlesCandidates ? .gatherOnce : .gatherContinually
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        peerConnection = Self.factory.peerConnection(with: config, constraints: constraints, delegate: self)

        if role == .host {
            let channelConfig = RTCDataChannelConfiguration()
            channelConfig.isOrdered = true
            dataChannel = peerConnection.dataChannel(forLabel: "control", configuration: channelConfig)
            dataChannel?.delegate = self
            if let filesChannel = peerConnection.dataChannel(forLabel: "files", configuration: channelConfig) {
                files.attach(filesChannel)
            }
        }
    }

    // MARK: Host

    /// Adds the screen video track. Feed frames into the returned source.
    public func makeVideoSource() -> RTCVideoSource {
        let source = Self.factory.videoSource(forScreenCast: true)
        let track = Self.factory.videoTrack(with: source, trackId: "screen")
        videoSender = peerConnection.add(track, streamIds: ["screen"])
        if let sender = videoSender {
            let parameters = sender.parameters
            for encoding in parameters.encodings {
                encoding.maxBitrateBps = NSNumber(value: 20_000_000)
                encoding.maxFramerate = NSNumber(value: 60)
            }
            // Sharp text matters more than smooth motion for remote desktop use.
            parameters.degradationPreference = NSNumber(value: RTCDegradationPreference.maintainResolution.rawValue)
            sender.parameters = parameters
        }
        return source
    }

    /// Energy saving (D18): caps bitrate and frame rate of the screen video, or pauses it.
    /// No renegotiation; without a video sender (client side) this does nothing.
    public func setVideoLimits(_ limits: VideoLimits) {
        guard let sender = videoSender else {
            Log.peer.info("Video limits ignored: no video sender")
            return
        }
        let parameters = sender.parameters
        for encoding in parameters.encodings {
            encoding.maxBitrateBps = NSNumber(value: limits.maxBitrateKbps * 1000)
            encoding.maxFramerate = NSNumber(value: limits.maxFramesPerSecond)
            encoding.isActive = !limits.isPaused
        }
        sender.parameters = parameters
    }

    /// The encoder settings as WebRTC holds them, for tests.
    var videoEncodingSnapshot: [(bitrate: Int?, framerate: Int?, isActive: Bool)] {
        videoSender?.parameters.encodings.map { ($0.maxBitrateBps?.intValue, $0.maxFramerate?.intValue, $0.isActive) } ?? []
    }

    public func startAsOfferer() {
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        peerConnection.offer(for: constraints) { [weak self] sdp, error in
            guard let self, let sdp, error == nil else {
                self?.fail()
                return
            }
            self.peerConnection.setLocalDescription(sdp) { error in
                guard error == nil else { return self.fail() }
                self.sendLocalDescription { .offer(sdp: $0) }
            }
        }
    }

    // MARK: Both

    public func handle(_ message: SignalMessage) {
        switch message {
        case let .offer(sdp):
            let description = RTCSessionDescription(type: .offer, sdp: sdp)
            peerConnection.setRemoteDescription(description) { [weak self] error in
                guard let self else { return }
                guard error == nil else { return self.fail() }
                self.remoteDescriptionSet()
                let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
                self.peerConnection.answer(for: constraints) { answer, error in
                    guard let answer, error == nil else { return self.fail() }
                    self.peerConnection.setLocalDescription(answer) { error in
                        guard error == nil else { return self.fail() }
                        self.sendLocalDescription { .answer(sdp: $0) }
                    }
                }
            }
        case let .answer(sdp):
            let description = RTCSessionDescription(type: .answer, sdp: sdp)
            peerConnection.setRemoteDescription(description) { [weak self] error in
                guard error == nil else { self?.fail(); return }
                self?.remoteDescriptionSet()
            }
        case let .candidate(sdp, index, mid):
            let candidate = RTCIceCandidate(sdp: sdp, sdpMLineIndex: index, sdpMid: mid)
            DispatchQueue.main.async {
                if self.hasRemoteDescription {
                    self.peerConnection.add(candidate) { _ in }
                } else {
                    self.pendingCandidates.append(candidate)
                }
            }
        case let .iceConfig(servers, relayOnly):
            // Client: must be applied before the offer, i.e. before gathering starts. The host never
            // takes ICE servers from the other side, and the client only Cloudflare's (D27).
            guard role == .client else { return }
            applyIceConfig(servers: IceServerConfig.trusted(servers), relayOnly: relayOnly)
        case .hello, .accepted, .rejected, .codeRequired, .denied, .sessionToken, .bye, .pairRequest, .pairInfo, .pairNonce, .pairReveal, .pairConfirmed:
            break
        }
    }

    /// Adds TURN servers and optionally forces all traffic through them (for testing VPN setups).
    public func applyIceConfig(servers: [IceServerConfig], relayOnly: Bool) {
        let config = peerConnection.configuration
        config.iceServers = Self.defaultIceServers + servers.map(\.rtcServer)
        config.iceTransportPolicy = relayOnly ? .relay : .all
        if !peerConnection.setConfiguration(config) {
            Log.peer.error("Could not apply ICE configuration")
        }
        Log.peer.info("ICE config: \(servers.count) extra server(s), relay only: \(relayOnly)")
    }

    @discardableResult
    public func send(_ message: ControlMessage) -> Bool {
        guard let dataChannel, dataChannel.readyState == .open,
              let data = try? MessageCoder.encode(message) else { return false }
        return dataChannel.sendData(RTCDataBuffer(data: data, isBinary: true))
    }

    /// Live connection figures for the stats overlay. Completion runs on the main queue.
    public func fetchStats(_ completion: @escaping (ConnectionStats) -> Void) {
        peerConnection.statistics { [weak self] report in
            var stats = ConnectionStats()
            var bytes: Double?
            var localCandidateID: String?
            for entry in report.statistics.values {
                let values = entry.values
                switch entry.type {
                case "inbound-rtp" where values["kind"] as? String == "video":
                    stats.framesPerSecond = (values["framesPerSecond"] as? NSNumber)?.doubleValue
                    bytes = (values["bytesReceived"] as? NSNumber)?.doubleValue
                case "outbound-rtp" where values["kind"] as? String == "video":
                    stats.framesPerSecond = (values["framesPerSecond"] as? NSNumber)?.doubleValue
                    bytes = (values["bytesSent"] as? NSNumber)?.doubleValue
                case "candidate-pair" where (values["nominated"] as? NSNumber)?.boolValue == true
                    && values["state"] as? String == "succeeded":
                    stats.roundTripMs = (values["currentRoundTripTime"] as? NSNumber).map { $0.doubleValue * 1000 }
                    localCandidateID = values["localCandidateId"] as? String
                default:
                    break
                }
            }
            if let localCandidateID {
                stats.route = report.statistics[localCandidateID]?.values["candidateType"] as? String
            }
            DispatchQueue.main.async {
                guard let self else { return }
                let now = Date()
                if let bytes, let last = self.lastStatsSample {
                    let seconds = now.timeIntervalSince(last.time)
                    if seconds > 0 { stats.bitrateKbps = (bytes - last.bytes) * 8 / 1000 / seconds }
                }
                if let bytes { self.lastStatsSample = (now, bytes) }
                completion(stats)
            }
        }
    }

    public func close() {
        files.close()
        dataChannel?.close()
        peerConnection.close()
        update(.disconnected)
    }

    // MARK: Private

    private func remoteDescriptionSet() {
        DispatchQueue.main.async {
            self.hasRemoteDescription = true
            for candidate in self.pendingCandidates {
                self.peerConnection.add(candidate) { _ in }
            }
            self.pendingCandidates.removeAll()
        }
    }

    /// Sends the local SDP right away, or – when bundling – once ICE gathering has finished,
    /// so the SDP already contains every candidate. Gives up waiting after 3 s.
    private func sendLocalDescription(_ makeMessage: @escaping (String) -> SignalMessage) {
        let send = { [weak self] in
            guard let self, let sdp = self.peerConnection.localDescription?.sdp else { return }
            self.signaling.send(makeMessage(sdp))
            self.sentBundledDescription = self.bundlesCandidates
        }
        guard bundlesCandidates else { return send() }
        DispatchQueue.main.async {
            if self.gatheringComplete { return send() }
            self.gatheringWaiters.append(send)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.flushGatheringWaiters() }
        }
    }

    private func flushGatheringWaiters() {
        let waiters = gatheringWaiters
        gatheringWaiters.removeAll()
        waiters.forEach { $0() }
    }

    private func fail() {
        update(.failed)
    }

    private func update(_ newState: State) {
        DispatchQueue.main.async {
            guard self.state != newState, self.state != .disconnected else { return }
            Log.peer.info("\(String(describing: self.role), privacy: .public) session: \(String(describing: self.state), privacy: .public) → \(String(describing: newState), privacy: .public)")
            self.state = newState
            MainActor.assumeIsolated {
                self.delegate?.peerSession(self, didChangeState: newState)
            }
        }
    }
}

extension PeerSession: RTCPeerConnectionDelegate {
    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    public func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    public func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    public func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        guard newState == .complete else { return }
        DispatchQueue.main.async {
            self.gatheringComplete = true
            self.flushGatheringWaiters()
        }
    }
    public func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}

    public func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        Log.peer.info("ICE state: \(newState.rawValue)")
        switch newState {
        case .failed: update(.failed)
        case .closed: update(.disconnected)
        default: break
        }
    }

    public func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        let message = SignalMessage.candidate(sdp: candidate.sdp, sdpMLineIndex: candidate.sdpMLineIndex, sdpMid: candidate.sdpMid)
        guard bundlesCandidates else { return signaling.send(message) }
        // Found after the 3 s wait: not in the SDP that went out, so it must travel on its own.
        // One found just before may arrive twice; adding a candidate twice is harmless.
        DispatchQueue.main.async {
            guard self.sentBundledDescription, !self.gatheringComplete else { return }
            self.signaling.send(message)
        }
    }

    public func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        // Client side: the host created the channels.
        if dataChannel.label == "files" {
            files.attach(dataChannel)
            return
        }
        DispatchQueue.main.async {
            self.dataChannel = dataChannel
            dataChannel.delegate = self
            if dataChannel.readyState == .open { self.update(.connected) }
        }
    }

    public func peerConnection(_ peerConnection: RTCPeerConnection, didAdd rtpReceiver: RTCRtpReceiver, streams mediaStreams: [RTCMediaStream]) {
        guard let track = rtpReceiver.track as? RTCVideoTrack else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.delegate?.peerSession(self, didReceiveRemoteVideoTrack: track)
            }
        }
    }
}

extension PeerSession: RTCDataChannelDelegate {
    public func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        switch dataChannel.readyState {
        case .open: update(.connected)
        case .closed: update(.disconnected)
        default: break
        }
    }

    public func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard let message = try? MessageCoder.decode(ControlMessage.self, from: buffer.data) else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.delegate?.peerSession(self, didReceive: message)
            }
        }
    }
}
