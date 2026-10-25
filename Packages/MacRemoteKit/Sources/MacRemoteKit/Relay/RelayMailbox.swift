import CloudKit
import CryptoKit
import Foundation

/// A Mac as announced in the public database under its MacRemote ID.
public struct HostAnnouncement: Equatable, Sendable {
    public let macID: String
    public let deviceID: String
    public let name: String
    public let publicKey: Data
    public let lastSeen: Date
    public let nextPairRequest: Int

    /// Hosts refresh their announcement every minute.
    public var isOnline: Bool { Date().timeIntervalSince(lastSeen) < 150 }
}

/// A pairing request as it arrives on the Mac, already decrypted.
public struct PairRequest: Sendable {
    public let deviceID: String
    public let deviceName: String
    public let publicKey: Data
    /// Authenticator code; empty = confirm on the Mac by number comparison (D14).
    public let code: String
    /// The number the requesting device shows.
    public let comparisonCode: String
}

/// Signaling over the app's public CloudKit database without queries (D13).
///
/// Records, all addressed by ID only:
/// - `host-<MacID>`: name, device ID, public key, lastSeen, next pairing slot – the Mac's announcement
/// - `pairreq-<MacID>-<n>`: client key + sealed {device ID, name, code}
/// - `m-<stream>-<n>`: sealed `Envelope`; one numbered stream per direction and device pair,
///   stream ID = HMAC of the pair's shared key, so only the two devices can find it
///
/// Only the creator may delete a public record, so senders remove their own records after 5 min.
@MainActor
public final class RelayMailbox {
    public enum Role { case host, client }

    public enum Status: Equatable {
        case starting
        case ready
        case unavailable(String)
    }

    public static let containerIdentifier = "iCloud.com.felixbaumann.macremote"

    public let role: Role
    public let deviceID: String
    public private(set) var status: Status = .starting
    public private(set) var peers: [PairedPeer] = PeerStore.peers()
    public private(set) var hosts: [String: HostAnnouncement] = [:]

    public var onStatusChange: ((Status) -> Void)?
    public var onPeersChange: (([PairedPeer]) -> Void)?
    public var onHostsChange: (() -> Void)?
    /// Host: a session hello from a paired device. Set handlers and `start()` the channel;
    /// the hello is delivered right after.
    public var onIncomingSession: ((RelaySignalingChannel) -> Void)?
    /// Host: decide about a pairing request (check the code) and return nil to accept or a reason to deny.
    public var onPairRequest: ((PairRequest) -> String?)?

    /// Host: the ID shown to users, e.g. "K7QMR4XP".
    public private(set) lazy var macID: String = Self.storedMacID()
    /// Name shown to the other side (Mac name or iPad name).
    public var deviceName = "Gerät"
    public var requiresCode = true

    private let identity = PeerStore.identityKey()
    private let container = CKContainer(identifier: RelayMailbox.containerIdentifier)
    private var database: CKDatabase { container.publicCloudDatabase }
    private var links: [String: Link] = [:]
    private var channels: [String: RelaySignalingChannel] = [:]
    private var pairingWaiters: [String: CheckedContinuation<Void, Error>] = [:]
    private var pollTimer: Timer?
    private var fastPollUntil = Date.distantPast
    private var lastPoll = Date.distantPast
    private var lastAnnouncement = Date.distantPast
    private var lastHostRefresh = Date.distantPast
    private var isPolling = false
    private var sendChain: Task<Void, Never>?
    private var pendingDeletes: [(id: CKRecord.ID, after: Date)] = []

    private static let staleAge: TimeInterval = 120
    private static let lookahead = 3

    /// Keys and stream positions for one paired device.
    private struct Link {
        let peer: PairedPeer
        let key: SymmetricKey
        let outStream: String
        let inStream: String
    }

    struct Envelope: Codable {
        let session: String
        let message: SignalMessage
        let sent: Date
    }

    private struct PairPayload: Codable {
        let deviceID: String
        let deviceName: String
        let code: String
    }

    public init(role: Role, deviceID: String = DeviceIdentity.current) {
        self.role = role
        self.deviceID = deviceID
        rebuildLinks()
    }

    public func start() {
        Task { await setUp() }
    }

    /// Fetch soon and keep polling every second for a while, e.g. while a session is set up.
    public func pollFast(for seconds: TimeInterval = 45) {
        fastPollUntil = max(fastPollUntil, Date().addingTimeInterval(seconds))
    }

    public func refresh() {
        lastHostRefresh = .distantPast
        Task { await poll() }
    }

    // MARK: Client: pairing

    public enum PairingError: LocalizedError {
        case unknownMac
        case denied(String)
        case timeout
        case unavailable

        public var errorDescription: String? {
            switch self {
            case .unknownMac: return "Keinen Mac mit dieser MacRemote-ID gefunden."
            case let .denied(reason): return reason
            case .timeout: return "Der Mac hat nicht geantwortet. Läuft MacRemote Host dort?"
            case .unavailable: return "iCloud ist auf diesem Gerät nicht verfügbar."
            }
        }
    }

    /// Pairs with the Mac `macID`, either with the current authenticator `code` or – with an
    /// empty code – by number comparison: `onComparisonCode` gets the number to show while
    /// someone confirms it on the Mac (D14).
    public func pair(macID: String, code: String,
                     onComparisonCode: ((String) -> Void)? = nil) async throws -> PairedPeer {
        guard status == .ready else { throw PairingError.unavailable }
        guard let host = try await fetchHost(macID: macID) else { throw PairingError.unknownMac }
        if code.isEmpty {
            onComparisonCode?(RelayCrypto.comparisonCode(hostKey: host.publicKey, clientKey: publicKey))
        }

        let key = try RelayCrypto.sharedKey(myKey: identity, theirPublicKey: host.publicKey)
        let payload = try MessageCoder.encode(PairPayload(deviceID: deviceID, deviceName: deviceName, code: code))
        var slot = host.nextPairRequest
        var saved = false
        for _ in 0..<10 where !saved {
            let name = "pairreq-\(macID)-\(slot)"
            let record = CKRecord(recordType: "PairRequest", recordID: CKRecord.ID(recordName: name))
            record["clientKey"] = identity.publicKey.rawRepresentation
            record["box"] = try RelayCrypto.seal(payload, key: key, recordName: name)
            do {
                _ = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged)
                scheduleDelete(record.recordID)
                saved = true
            } catch {
                slot += 1 // slot taken by another device
            }
        }
        guard saved else { throw PairingError.timeout }

        let peer = PairedPeer(id: host.deviceID, name: host.name, publicKey: host.publicKey,
                              presenceRecord: "host-\(macID)", confirmed: false)
        addPeer(peer)
        hosts[host.deviceID] = host
        pollFast(for: code.isEmpty ? 180 : 90)

        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor in
                    try await withCheckedThrowingContinuation { self.pairingWaiters[peer.id] = $0 }
                }
                group.addTask {
                    // A person confirming on the Mac needs longer than a code check.
                    try await Task.sleep(nanoseconds: code.isEmpty ? 180_000_000_000 : 60_000_000_000)
                    throw PairingError.timeout
                }
                try await group.next()
                group.cancelAll()
            }
        } catch {
            pairingWaiters[peer.id] = nil
            removePeer(id: peer.id)
            throw error
        }
        var confirmed = peer
        confirmed.confirmed = true
        addPeer(confirmed)
        return confirmed
    }

    /// This device's public key, shared during pairing.
    public var publicKey: Data { identity.publicKey.rawRepresentation }

    /// Stores a peer paired outside the relay, e.g. by number comparison in the LAN (D14).
    public func addPairedPeer(_ peer: PairedPeer) {
        addPeer(peer)
        if role == .client { refresh() }
    }

    public func removePeer(id: String) {
        PeerStore.remove(id: id)
        reloadPeers()
    }

    // MARK: Channels

    func register(_ channel: RelaySignalingChannel) {
        channels[channel.sessionID] = channel
        pollFast()
    }

    func unregister(_ channel: RelaySignalingChannel) {
        if channels[channel.sessionID] === channel { channels[channel.sessionID] = nil }
    }

    func send(_ message: SignalMessage, to peerID: String, session: String) {
        Log.signaling.info("Relay send to \(peerID, privacy: .public), session \(session, privacy: .public)")
        guard let link = links[peerID] else {
            Log.signaling.error("No pairing with \(peerID, privacy: .public)")
            return
        }
        pollFast()
        let envelope = Envelope(session: session, message: message, sent: Date())
        let previous = sendChain
        // One after another: sequence numbers must be gapless and in order.
        sendChain = Task {
            await previous?.value
            let seqKey = "relay.out.\(link.outStream)"
            let seq = UserDefaults.standard.integer(forKey: seqKey)
            let name = "m-\(link.outStream)-\(seq)"
            do {
                let record = CKRecord(recordType: "Message", recordID: CKRecord.ID(recordName: name))
                record["box"] = try RelayCrypto.seal(try MessageCoder.encode(envelope), key: link.key, recordName: name)
                _ = try await database.modifyRecords(saving: [record], deleting: [])
                UserDefaults.standard.set(seq + 1, forKey: seqKey)
                scheduleDelete(record.recordID)
                Log.signaling.info("Relay sent \(name, privacy: .public)")
            } catch {
                Log.signaling.error("Relay send failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    // MARK: Setup

    private func setUp() async {
        update(.starting)
        do {
            guard try await container.accountStatus() == .available else {
                update(.unavailable("Kein iCloud-Account angemeldet."))
                return retryLater()
            }
            update(.ready)
            if role == .host { await announce() }
            await poll()
            startPolling()
        } catch {
            Log.signaling.error("Relay setup failed: \(String(describing: error), privacy: .public)")
            update(.unavailable(error.localizedDescription))
            retryLater()
        }
    }

    private func retryLater() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, self.status != .ready else { return }
            Task { await self.setUp() }
        }
    }

    private func update(_ newStatus: Status) {
        guard status != newStatus else { return }
        status = newStatus
        Log.signaling.info("Relay status: \(String(describing: newStatus), privacy: .public)")
        onStatusChange?(newStatus)
    }

    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func tick() {
        let now = Date()
        if role == .host, now.timeIntervalSince(lastAnnouncement) > 60 {
            Task { await announce() }
        }
        // Hosts must notice new sessions quickly; clients only listen while they talk.
        let idleInterval: TimeInterval = role == .host ? 3 : 10
        if now < fastPollUntil || now.timeIntervalSince(lastPoll) > idleInterval {
            Task { await poll() }
        }
        flushDeletes()
    }

    // MARK: Host announcement

    private static func storedMacID() -> String {
        if let id = UserDefaults.standard.string(forKey: "relay.macID") { return id }
        let id = PairingCode.generate()
        UserDefaults.standard.set(id, forKey: "relay.macID")
        return id
    }

    private var nextPairRequest: Int {
        get { UserDefaults.standard.integer(forKey: "relay.nextPairRequest") }
        set { UserDefaults.standard.set(newValue, forKey: "relay.nextPairRequest") }
    }

    /// Host: mark the Mac offline right away (on quit), instead of after the heartbeat times out.
    public func goOffline() async {
        guard role == .host, status == .ready else { return }
        pollTimer?.invalidate()
        await announce(lastSeen: .distantPast)
    }

    private func announce(lastSeen: Date = Date()) async {
        lastAnnouncement = Date()
        let record = CKRecord(recordType: "Host", recordID: CKRecord.ID(recordName: "host-\(macID)"))
        record["name"] = deviceName
        record["deviceID"] = deviceID
        record["publicKey"] = identity.publicKey.rawRepresentation
        record["lastSeen"] = lastSeen
        record["nextPairRequest"] = nextPairRequest
        do {
            _ = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
        } catch let error as CKError where error.code == .permissionFailure || error.code == .serverRecordChanged {
            // Another Mac owns this ID (practically impossible, but cheap to handle).
            Log.signaling.error("MacRemote ID taken, picking a new one")
            UserDefaults.standard.removeObject(forKey: "relay.macID")
            macID = Self.storedMacID()
            await announce()
        } catch {
            Log.signaling.error("Announcement failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func fetchHost(macID: String) async throws -> HostAnnouncement? {
        let id = CKRecord.ID(recordName: "host-\(macID)")
        guard case let .success(record)? = try await database.records(for: [id])[id] else { return nil }
        return Self.host(from: record, macID: macID)
    }

    nonisolated static func host(from record: CKRecord, macID: String) -> HostAnnouncement? {
        guard let name = record["name"] as? String,
              let deviceID = record["deviceID"] as? String,
              let publicKey = record["publicKey"] as? Data,
              let lastSeen = record["lastSeen"] as? Date else { return nil }
        return HostAnnouncement(macID: macID, deviceID: deviceID, name: name, publicKey: publicKey,
                                lastSeen: lastSeen, nextPairRequest: record["nextPairRequest"] as? Int ?? 0)
    }

    // MARK: Polling

    private func poll() async {
        guard status == .ready, !isPolling else { return }
        isPolling = true
        lastPoll = Date()
        defer { isPolling = false }

        var ids: [CKRecord.ID] = []
        for link in links.values {
            let next = UserDefaults.standard.integer(forKey: "relay.in.\(link.inStream)")
            ids += (next..<next + Self.lookahead).map { CKRecord.ID(recordName: "m-\(link.inStream)-\($0)") }
        }
        if role == .host {
            ids += (nextPairRequest..<nextPairRequest + Self.lookahead).map {
                CKRecord.ID(recordName: "pairreq-\(macID)-\($0)")
            }
        }
        let refreshHosts = role == .client && Date().timeIntervalSince(lastHostRefresh) > 15
        if refreshHosts {
            lastHostRefresh = Date()
            ids += peers.filter { !$0.presenceRecord.isEmpty }.map { CKRecord.ID(recordName: $0.presenceRecord) }
        }
        guard !ids.isEmpty else { return }

        let results: [CKRecord.ID: Result<CKRecord, Error>]
        do {
            results = try await database.records(for: ids)
        } catch {
            Log.signaling.error("Relay poll failed: \(String(describing: error), privacy: .public)")
            return
        }
        var records: [String: CKRecord] = [:]
        for case let (id, .success(record)) in results { records[id.recordName] = record }

        for link in Array(links.values) { receive(on: link, from: records) }
        if role == .host { await receivePairRequests(from: records) }
        if refreshHosts { updateHosts(from: records) }
    }

    private func receive(on link: Link, from records: [String: CKRecord]) {
        let key = "relay.in.\(link.inStream)"
        var next = UserDefaults.standard.integer(forKey: key)
        while let record = records["m-\(link.inStream)-\(next)"] {
            next += 1
            UserDefaults.standard.set(next, forKey: key)
            Log.signaling.info("Relay received \(record.recordID.recordName, privacy: .public)")
            guard let box = record["box"] as? Data,
                  let data = try? RelayCrypto.open(box, key: link.key, recordName: record.recordID.recordName),
                  let envelope = try? MessageCoder.decode(Envelope.self, from: data),
                  Date().timeIntervalSince(envelope.sent) < Self.staleAge else { continue }
            deliver(envelope, from: link.peer)
        }
    }

    private func deliver(_ envelope: Envelope, from peer: PairedPeer) {
        if envelope.session == "pairing" {
            let waiter = pairingWaiters.removeValue(forKey: peer.id)
            if case let .denied(reason) = envelope.message {
                waiter?.resume(throwing: PairingError.denied(reason))
            } else {
                waiter?.resume()
            }
        } else if let channel = channels[envelope.session] {
            channel.deliver(envelope.message)
        } else if case .hello = envelope.message, role == .host {
            let channel = RelaySignalingChannel(sessionID: envelope.session, peerID: peer.id, mailbox: self)
            onIncomingSession?(channel)
            channel.deliver(envelope.message)
        }
    }

    private func receivePairRequests(from records: [String: CKRecord]) async {
        var announceNeeded = false
        while let record = records["pairreq-\(macID)-\(nextPairRequest)"] {
            nextPairRequest += 1
            announceNeeded = true
            guard let clientKey = record["clientKey"] as? Data,
                  let box = record["box"] as? Data,
                  let key = try? RelayCrypto.sharedKey(myKey: identity, theirPublicKey: clientKey),
                  let data = try? RelayCrypto.open(box, key: key, recordName: record.recordID.recordName),
                  let payload = try? MessageCoder.decode(PairPayload.self, from: data),
                  Date().timeIntervalSince(record.creationDate ?? Date()) < Self.staleAge else { continue }

            let request = PairRequest(deviceID: payload.deviceID, deviceName: payload.deviceName,
                                      publicKey: clientKey, code: payload.code,
                                      comparisonCode: RelayCrypto.comparisonCode(hostKey: publicKey, clientKey: clientKey))
            let peer = PairedPeer(id: payload.deviceID, name: payload.deviceName, publicKey: clientKey,
                                  presenceRecord: "", confirmed: true)
            // The reply needs a link even when the request is denied.
            addPeer(peer)
            if let reason = onPairRequest?(request) {
                Log.signaling.info("Pairing denied for \(payload.deviceName, privacy: .public): \(reason, privacy: .public)")
                send(.denied(reason: reason), to: peer.id, session: "pairing")
                let peerID = peer.id
                // Keep the link until the reply is out, then forget the device.
                let chain = sendChain
                Task {
                    await chain?.value
                    self.removePeer(id: peerID)
                }
            } else {
                Log.signaling.info("Paired with \(payload.deviceName, privacy: .public)")
                send(.accepted, to: peer.id, session: "pairing")
            }
        }
        if announceNeeded { await announce() }
    }

    private func updateHosts(from records: [String: CKRecord]) {
        var changed = false
        for peer in peers where !peer.presenceRecord.isEmpty {
            guard let record = records[peer.presenceRecord],
                  let host = Self.host(from: record, macID: String(peer.presenceRecord.dropFirst(5))) else { continue }
            if hosts[peer.id] != host {
                hosts[peer.id] = host
                changed = true
            }
        }
        if changed { onHostsChange?() }
    }

    // MARK: Peers

    private func addPeer(_ peer: PairedPeer) {
        PeerStore.upsert(peer)
        reloadPeers()
    }

    private func reloadPeers() {
        peers = PeerStore.peers()
        rebuildLinks()
        onPeersChange?(peers)
    }

    private func rebuildLinks() {
        links = [:]
        for peer in peers {
            guard let key = try? RelayCrypto.sharedKey(myKey: identity, theirPublicKey: peer.publicKey) else { continue }
            links[peer.id] = Link(peer: peer, key: key,
                                  outStream: RelayCrypto.streamID(key: key, senderID: deviceID),
                                  inStream: RelayCrypto.streamID(key: key, senderID: peer.id))
        }
    }

    // MARK: Cleanup

    private func scheduleDelete(_ id: CKRecord.ID) {
        pendingDeletes.append((id, Date().addingTimeInterval(300)))
    }

    private func flushDeletes() {
        let now = Date()
        let due = pendingDeletes.filter { $0.after < now }.map(\.id)
        guard !due.isEmpty else { return }
        pendingDeletes.removeAll { $0.after < now }
        Task { _ = try? await database.modifyRecords(saving: [], deleting: due) }
    }
}

/// One signaling session with one paired device over the relay.
public final class RelaySignalingChannel: SignalingChannel {
    public var onMessage: ((SignalMessage) -> Void)?
    public var onClose: (() -> Void)?

    public let sessionID: String
    public let peerID: String
    private weak var mailbox: RelayMailbox?
    private var closed = false

    @MainActor
    public init(sessionID: String = UUID().uuidString, peerID: String, mailbox: RelayMailbox) {
        self.sessionID = sessionID
        self.peerID = peerID
        self.mailbox = mailbox
    }

    public func start() {
        onMain { $0.register(self) }
    }

    /// May be called from WebRTC threads; hops to the main actor in call order.
    public func send(_ message: SignalMessage) {
        onMain { $0.send(message, to: self.peerID, session: self.sessionID) }
    }

    public func close() {
        onMain { mailbox in
            guard !self.closed else { return }
            self.closed = true
            mailbox.unregister(self)
            self.onClose?()
        }
    }

    @MainActor
    func deliver(_ message: SignalMessage) {
        guard !closed else { return }
        onMessage?(message)
    }

    private func onMain(_ action: @escaping @MainActor (RelayMailbox) -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let mailbox = self.mailbox else { return }
                action(mailbox)
            }
        }
    }
}
