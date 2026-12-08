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
    /// Authenticator code; required together with the number comparison on the Mac (D20).
    public let code: String
    /// The number the requesting device shows.
    public let comparisonCode: String
}

/// Signaling over the app's public CloudKit database without queries (D13).
///
/// Records, all addressed by ID only:
/// - `host-<MacID>`: placeholder name, device ID, public key, lastSeen, next pairing slot – the Mac's announcement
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
    /// Host: decide about a pairing request (check code, confirm on the Mac) and return nil to
    /// accept or a reason to deny. The device is only stored once accepted.
    /// `reveal` sends the Mac's nonce to the device; call it once the code is accepted, before the
    /// number comparison, so strangers without a code cause no replies beyond a refusal (D27).
    public var onPairRequest: ((PairRequest, _ reveal: () -> Void) -> DenialReason?)?
    /// Pairing requests anyone with the MacRemote ID can file; more than this per window are
    /// dropped without a reply, so junk cannot flood this Mac's iCloud traffic.
    private static let maxPairRequests = 10
    private static let pairRequestWindow: TimeInterval = 10 * 60
    private var pairRequestTimes: [Date] = []

    /// Host: the ID shown to users, e.g. "K7QMR4XP".
    public private(set) lazy var macID: String = Self.storedMacID()
    /// Name shown to the other side (Mac name or iPad name).
    public var deviceName = "Device"

    private let identity = PeerStore.identityKey()
    private let container = CKContainer(identifier: RelayMailbox.containerIdentifier)
    private var database: CKDatabase { container.publicCloudDatabase }
    private var links: [String: Link] = [:]
    private var channels: [String: RelaySignalingChannel] = [:]
    private var pairingWaiters: [String: PairingWaiter] = [:]
    private var pollTimer: Timer?
    private var fastPollUntil = Date.distantPast
    private var lastPoll = Date.distantPast
    private var lastAnnouncement = Date.distantPast
    private var lastHostRefresh = Date.distantPast
    private var lastOnlineCheck = Date.distantPast
    private var isPolling = false
    private var sendChain: Task<Void, Never>?
    private var pendingDeletes: [(id: CKRecord.ID, after: Date)] = []

    private static let staleAge: TimeInterval = 120
    private static let lookahead = 5
    /// Pairing slots someone may have filled with junk ahead of time; the host reads past them.
    private static let pairLookahead = 10
    /// A missing message this long, with later ones present, is given up (deleted or never written).
    private static let gapTimeout: TimeInterval = 10
    /// Gap state per incoming stream; the read position itself is persisted.
    private var cursors: [String: StreamCursor] = [:]
    /// The head record is a hint for receivers that fell behind; written at most this often.
    private static let headInterval: TimeInterval = 30
    private var lastHeadWrite: [String: Date] = [:]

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
        /// The Mac's name, only in its replies to a pairing request: the public `host-` record
        /// carries a placeholder, so only a device that passed the code check learns the name.
        /// Optional: older clients ignore it, older Macs leave it out.
        var hostName: String? = nil
    }

    /// What `host-<MacID>` shows as name. The record is readable with the public API token,
    /// so it must not say anything about the Mac; the real name follows sealed in `Envelope.hostName`.
    static let publicHostName = "Mac"

    /// Only `pairReveal` and `accepted` follow a successful code check; a `denied` (wrong code,
    /// lockout) goes to anyone who knows the MacRemote ID and must not name the Mac.
    nonisolated static func revealsName(_ message: SignalMessage, role: Role, session: String) -> Bool {
        guard role == .host, session == "pairing" else { return false }
        switch message {
        case .pairReveal, .accepted: return true
        default: return false
        }
    }

    /// A client's pairing in progress, waiting for the Mac's nonce and decision.
    private struct PairingWaiter {
        let attempt: UUID
        let continuation: CheckedContinuation<Void, Error>
        let onNonce: (Data) -> Void
        let onHostName: (String) -> Void
    }

    /// Sealed content of a `pairreq-<MacID>-<n>` record (internal for the protocol test vectors).
    struct PairPayload: Codable {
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
        /// `key` is the Mac's reason as a key (shown in this device's language); `fallback` is the
        /// Mac's own text, used when the Mac is older or sent a key this version does not know.
        case denied(DenialReason?, fallback: String)
        case timeout
        case unavailable

        public var errorDescription: String? {
            switch self {
            case .unknownMac:
                return String(localized: "No Mac found with this MacRemote ID.", bundle: KitLocalization.bundle)
            case let .denied(key, fallback): return key.displayText(fallback: fallback)
            case .timeout:
                return String(localized: "The Mac did not respond. Is MacRemote Host running there?", bundle: KitLocalization.bundle)
            case .unavailable:
                return String(localized: "iCloud is not available on this device.", bundle: KitLocalization.bundle)
            }
        }
    }

    /// Pairs with the Mac `macID` using the current authenticator `code`; the Mac then shows a
    /// number that someone there compares with `onComparisonCode`'s and confirms (D14, D20).
    /// The number includes a nonce the Mac picks after receiving our key, so a requesting device
    /// cannot search for a key that yields a chosen number. The Mac itself is identified by its
    /// `host-<MacID>` record, which only its creator can write.
    public func pair(macID: String, code: String,
                     onComparisonCode: ((String) -> Void)? = nil) async throws -> PairedPeer {
        guard status == .ready else { throw PairingError.unavailable }
        guard let host = try await fetchHost(macID: macID) else { throw PairingError.unknownMac }
        let existing = peers.first { $0.id == host.deviceID }
        if let existing, existing.publicKey != host.publicKey {
            throw PairingError.denied(nil, fallback: String(localized: "Another Mac with the same ID is already paired. Please remove it first.",
                                                            bundle: KitLocalization.bundle))
        }

        let key = try RelayCrypto.sharedKey(myKey: identity, theirPublicKey: host.publicKey)
        let payload = try MessageCoder.encode(PairPayload(deviceID: deviceID, deviceName: deviceName, code: code))
        var slot = host.nextPairRequest
        var saved = false
        for _ in 0..<30 where !saved {
            let name = "pairreq-\(macID)-\(slot)"
            let record = CKRecord(recordType: "PairRequest", recordID: CKRecord.ID(recordName: name))
            record["clientKey"] = identity.publicKey.rawRepresentation
            record["box"] = try RelayCrypto.seal(payload, key: key, recordName: name)
            do {
                try await save(record)
                scheduleDelete(record.recordID)
                saved = true
            } catch let error as CKError where error.code == .serverRecordChanged || error.code == .permissionFailure {
                slot += 1 // slot taken by another device
            }
        }
        guard saved else { throw PairingError.timeout }

        let peer = PairedPeer(id: host.deviceID, name: host.name, publicKey: host.publicKey,
                              presenceRecord: "host-\(macID)", confirmed: false)
        // The reply arrives over the pair's stream, which needs a link; an existing pairing stays as it is.
        if existing == nil { addPeer(peer) }
        hosts[host.deviceID] = host
        pollFast(for: 180)

        let clientKey = publicKey
        let attempt = UUID()
        var revealedName: String?
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                // A newer attempt for the same Mac replaces an older one, which must not hang.
                pairingWaiters[peer.id]?.continuation.resume(throwing: PairingError.timeout)
                pairingWaiters[peer.id] = PairingWaiter(attempt: attempt, continuation: continuation, onNonce: { nonce in
                    onComparisonCode?(RelayCrypto.comparisonCode(hostKey: host.publicKey, clientKey: clientKey, nonces: nonce))
                }, onHostName: { name in
                    revealedName = DisplayName.sanitized(name)
                })
                // Someone at the Mac compares the numbers and confirms.
                DispatchQueue.main.asyncAfter(deadline: .now() + 180) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.pairingWaiters[peer.id]?.attempt == attempt else { return }
                        self.pairingWaiters.removeValue(forKey: peer.id)?.continuation.resume(throwing: PairingError.timeout)
                    }
                }
            }
        } catch {
            pairingWaiters[peer.id] = nil
            if existing == nil { removePeer(id: peer.id) }
            throw error
        }
        var confirmed = peer
        confirmed.confirmed = true
        if let revealedName { confirmed.name = revealedName }
        addPeer(confirmed)
        return confirmed
    }

    /// This device's public key, shared during pairing.
    public var publicKey: Data { identity.publicKey.rawRepresentation }

    /// Stores a peer paired outside the relay, e.g. in the LAN (D14). Refuses to replace a pairing
    /// with the same ID but another key, so nobody can take over a paired device's slot.
    @discardableResult
    public func addPairedPeer(_ peer: PairedPeer) -> Bool {
        guard !conflicts(id: peer.id, publicKey: peer.publicKey), addPeer(peer) else { return false }
        if role == .client { refresh() }
        return true
    }

    /// True if `id` is already paired with a different key.
    public func conflicts(id: String, publicKey: Data) -> Bool {
        peers.contains { $0.id == id && $0.publicKey != publicKey }
    }

    /// `false` if the Keychain could not be changed; the device then stays paired.
    @discardableResult
    public func removePeer(id: String) -> Bool {
        let removed = PeerStore.remove(id: id)
        if !removed { Log.signaling.error("Keychain update failed; pairing not removed") }
        reloadPeers()
        return removed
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
        guard let link = links[peerID] else {
            Log.signaling.error("Relay send without pairing")
            return
        }
        send(message, over: link, session: session)
    }

    private func send(_ message: SignalMessage, over link: Link, session: String) {
        pollFast()
        let envelope = Envelope(session: session, message: message, sent: Date(), hostName: Self.revealsName(message, role: role, session: session) ? deviceName : nil)
        let previous = sendChain
        // One after another: sequence numbers must be gapless and in order.
        sendChain = Task {
            await previous?.value
            let seqKey = "relay.out.\(link.outStream)"
            for _ in 0..<3 {
                let seq = UserDefaults.standard.integer(forKey: seqKey)
                let name = "m-\(link.outStream)-\(seq)"
                do {
                    let record = CKRecord(recordType: "Message", recordID: CKRecord.ID(recordName: name))
                    record["box"] = try RelayCrypto.seal(try MessageCoder.encode(envelope), key: link.key, recordName: name)
                    try await save(record)
                    UserDefaults.standard.set(seq + 1, forKey: seqKey)
                    scheduleDelete(record.recordID)
                    // Lets a receiver skip deleted messages instead of waiting for them. Lagging
                    // behind is harmless: it only ever claims numbers that were written.
                    // Pairing replies go to devices that may never be paired: no head for them.
                    if session != "pairing",
                       Date().timeIntervalSince(lastHeadWrite[link.outStream] ?? .distantPast) > Self.headInterval {
                        lastHeadWrite[link.outStream] = Date()
                        let head = CKRecord(recordType: "Head", recordID: CKRecord.ID(recordName: "h-\(link.outStream)"))
                        head["next"] = seq + 1
                        _ = try? await database.modifyRecords(saving: [head], deleting: [], savePolicy: .allKeys)
                    }
                    Log.signaling.info("Relay sent message \(seq)")
                    return
                } catch let error as CKError where error.code == .serverRecordChanged {
                    // The number is taken (e.g. an earlier save went through unnoticed): use the next one.
                    UserDefaults.standard.set(seq + 1, forKey: seqKey)
                } catch {
                    Log.signaling.error("Relay send failed: \(String(describing: error), privacy: .public)")
                    return
                }
            }
            Log.signaling.error("Relay send failed: sequence numbers taken")
        }
    }

    /// Saves a new record; fails if one with that name exists. Per-record errors are thrown,
    /// not just reported in the results.
    private func save(_ record: CKRecord) async throws {
        let (results, _) = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged)
        if case let .failure(error)? = results[record.recordID] { throw error }
    }

    // MARK: Setup

    private func setUp() async {
        update(.starting)
        do {
            guard try await container.accountStatus() == .available else {
                update(.unavailable(String(localized: "No iCloud account signed in.", bundle: .module, comment: "Status shown when the Mac or iPad is not signed in to iCloud.")))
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
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Common modes: signaling for running sessions goes on while a pairing dialog is open.
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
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
        // "Online" expires with time, not only when a record changes: let the list recheck it.
        if role == .client, now.timeIntervalSince(lastOnlineCheck) > 30 {
            lastOnlineCheck = now
            onHostsChange?()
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
        record["name"] = Self.publicHostName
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
        // Written by whoever owns the record: clean the name, bound the slot number (D27).
        return HostAnnouncement(macID: macID, deviceID: deviceID, name: DisplayName.sanitized(name), publicKey: publicKey,
                                lastSeen: lastSeen,
                                nextPairRequest: StreamCursor.clamped(record["nextPairRequest"] as? Int ?? 0))
    }

    // MARK: Polling

    private func poll() async {
        guard status == .ready, !isPolling else { return }
        isPolling = true
        lastPoll = Date()
        defer { isPolling = false }

        var ids: [CKRecord.ID] = []
        for link in links.values {
            let next = StreamCursor.clamped(UserDefaults.standard.integer(forKey: "relay.in.\(link.inStream)"))
            ids += (next..<next + Self.lookahead).map { CKRecord.ID(recordName: "m-\(link.inStream)-\($0)") }
            ids.append(CKRecord.ID(recordName: "h-\(link.inStream)"))
        }
        if role == .host {
            ids += (nextPairRequest..<nextPairRequest + Self.pairLookahead).map {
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
        let stored = StreamCursor.clamped(UserDefaults.standard.integer(forKey: key))
        var cursor = cursors[link.inStream].flatMap { $0.next == stored ? $0 : nil } ?? StreamCursor(next: stored)
        let present = Set((stored..<stored + Self.lookahead).filter { records["m-\(link.inStream)-\($0)"] != nil })
        let read = cursor.advance(present: present, head: records["h-\(link.inStream)"]?["next"] as? Int,
                                  lookahead: Self.lookahead, gapTimeout: Self.gapTimeout, now: Date())
        cursors[link.inStream] = cursor
        UserDefaults.standard.set(cursor.next, forKey: key)
        if cursor.next != stored + read.count { Log.signaling.info("Relay skipped missing messages, now at \(cursor.next)") }
        for seq in read {
            guard let record = records["m-\(link.inStream)-\(seq)"] else { continue }
            Log.signaling.info("Relay received message \(seq)")
            guard let box = record["box"] as? Data,
                  let data = try? RelayCrypto.open(box, key: link.key, recordName: record.recordID.recordName),
                  let envelope = try? MessageCoder.decode(Envelope.self, from: data),
                  Date().timeIntervalSince(envelope.sent) < Self.staleAge else { continue }
            deliver(envelope, from: link.peer)
        }
    }

    private func deliver(_ envelope: Envelope, from peer: PairedPeer) {
        if envelope.session == "pairing" {
            if let name = envelope.hostName { pairingWaiters[peer.id]?.onHostName(name) }
            switch envelope.message {
            case let .pairReveal(nonce):
                pairingWaiters[peer.id]?.onNonce(nonce)
            case let .denied(reason, key):
                pairingWaiters.removeValue(forKey: peer.id)?.continuation.resume(throwing: PairingError.denied(key, fallback: reason))
            case .accepted:
                pairingWaiters.removeValue(forKey: peer.id)?.continuation.resume()
            default:
                break
            }
        } else if let channel = channels[envelope.session] {
            // A session belongs to one device: another paired device cannot inject into it.
            guard channel.peerID == peer.id else { return }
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
            let now = Date()
            pairRequestTimes.removeAll { now.timeIntervalSince($0) > Self.pairRequestWindow }
            guard pairRequestTimes.count < Self.maxPairRequests else {
                Log.signaling.error("Pairing request dropped: too many requests")
                continue
            }
            pairRequestTimes.append(now)

            // A nonce picked only now, after the client's key is fixed, goes into the number.
            let nonce = RelayCrypto.pairingNonce()
            let name = DisplayName.sanitized(payload.deviceName)
            let request = PairRequest(deviceID: payload.deviceID, deviceName: name,
                                      publicKey: clientKey, code: payload.code,
                                      comparisonCode: RelayCrypto.comparisonCode(hostKey: publicKey, clientKey: clientKey, nonces: nonce))
            let peer = PairedPeer(id: payload.deviceID, name: name, publicKey: clientKey,
                                  presenceRecord: "", confirmed: true)
            // The reply goes over a link of its own: the device is only stored once accepted,
            // so a denied or undecided request never counts as paired.
            let reply = makeLink(for: peer, key: key)
            // Decided after this poll: the decision may show a modal dialog for minutes, and
            // polling must go on meanwhile (`isPolling` is reset when this poll returns).
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.decide(request, peer: peer, reply: reply, nonce: nonce)
                }
            }
        }
        if announceNeeded { await announce() }
    }

    private func decide(_ request: PairRequest, peer: PairedPeer, reply: Link, nonce: Data) {
        let reason: DenialReason?
        if conflicts(id: peer.id, publicKey: peer.publicKey) {
            reason = .deviceIDTaken
        } else if let decide = onPairRequest {
            reason = decide(request) { self.send(.pairReveal(nonce), over: reply, session: "pairing") }
        } else {
            reason = .macNotReady
        }
        if let reason {
            // The text is in this Mac's language (older iPads show it); the key lets newer ones translate.
            Log.signaling.info("Pairing denied: \(reason.text, privacy: .public)")
            send(.denied(reason: reason.text, key: reason), over: reply, session: "pairing")
        } else if addPeer(peer) {
            Log.signaling.info("Paired with \(request.deviceName, privacy: .public)")
            send(.accepted(platform: .mac), over: reply, session: "pairing")
        } else {
            Log.signaling.error("Pairing could not be stored")
            send(.denied(reason: DenialReason.macNotReady.text, key: .macNotReady), over: reply, session: "pairing")
        }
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

    @discardableResult
    private func addPeer(_ peer: PairedPeer) -> Bool {
        let stored = PeerStore.upsert(peer)
        reloadPeers()
        return stored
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
            links[peer.id] = makeLink(for: peer, key: key)
        }
    }

    private func makeLink(for peer: PairedPeer, key: SymmetricKey) -> Link {
        Link(peer: peer, key: key,
             outStream: RelayCrypto.streamID(key: key, senderID: deviceID),
             inStream: RelayCrypto.streamID(key: key, senderID: peer.id))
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
    /// Each CloudKit message takes 0.5–2 s, so candidates travel inside the SDP (D11).
    public var bundlesCandidates: Bool { true }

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
