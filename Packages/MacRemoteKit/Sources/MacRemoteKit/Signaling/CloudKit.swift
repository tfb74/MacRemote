import CloudKit
import Foundation

/// A device of the same Apple ID, as announced in CloudKit.
public struct CloudDevice: Identifiable, Equatable, Hashable, Sendable {
    public enum Kind: String, Sendable { case mac, mobile }

    public let id: String
    public let name: String
    public let kind: Kind
    public let lastSeen: Date

    /// Hosts refresh their presence every minute.
    public var isOnline: Bool { Date().timeIntervalSince(lastSeen) < 150 }
}

/// Signaling over the user's private CloudKit database – no own server needed (D2).
///
/// Layout: custom zone "MacRemote" with
/// - `Device` records (recordName = device ID): name, kind, lastSeen – presence heartbeat
/// - `Signal` records: to, from, session, payload (JSON `SignalMessage`) – deleted by the recipient
///
/// Changes arrive via a database subscription (silent push) and, as fallback, polling:
/// every second while a session is being set up, otherwise every 15 s.
@MainActor
public final class CloudKitMailbox {
    public enum Status: Equatable {
        case starting
        case ready
        case unavailable(String)
    }

    public static let containerIdentifier = "iCloud.com.felixbaumann.macremote"

    public let deviceID: String
    public private(set) var status: Status = .starting
    public private(set) var devices: [String: CloudDevice] = [:]

    public var onStatusChange: ((Status) -> Void)?
    public var onDevicesChange: (([CloudDevice]) -> Void)?
    /// Host side: a `hello` for an unknown session arrived. Set the channel's handlers and
    /// `start()` it; the `hello` is delivered right after this returns.
    public var onIncomingSession: ((CloudKitSignalingChannel) -> Void)?

    private let container: CKContainer
    private var database: CKDatabase { container.privateCloudDatabase }
    private let zoneID = CKRecordZone.ID(zoneName: "MacRemote", ownerName: CKCurrentUserDefaultName)
    private var presence: (name: String, kind: CloudDevice.Kind)?
    private var changeToken: CKServerChangeToken?
    private var channels: [String: CloudKitSignalingChannel] = [:]
    private var pollTimer: Timer?
    private var fastPollUntil = Date.distantPast
    private var lastFetch = Date.distantPast
    private var lastPresence = Date.distantPast
    private var isFetching = false
    private var fetchAgain = false
    private var sendChain: Task<Void, Never>?

    private static let staleSignalAge: TimeInterval = 120

    public init(deviceID: String = DeviceIdentity.current) {
        self.deviceID = deviceID
        container = CKContainer(identifier: Self.containerIdentifier)
    }

    /// Announces this device (if `name` is given) and starts receiving.
    public func start(name: String?, kind: CloudDevice.Kind) {
        if let name { presence = (name, kind) }
        // Signing in or out of iCloud while the app runs.
        NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Log.signaling.info("iCloud account changed")
                self.changeToken = nil
                Task { await self.setUp() }
            }
        }
        Task { await setUp() }
    }

    /// Call from the app delegate when a (silent) push arrives.
    public func handleRemoteNotification() {
        Task { await fetchChanges() }
    }

    /// Fetch soon and keep polling fast for a while, e.g. while a session is set up.
    public func pollFast(for seconds: TimeInterval = 45) {
        fastPollUntil = max(fastPollUntil, Date().addingTimeInterval(seconds))
    }

    public func refresh() {
        Task { await fetchChanges() }
    }

    // MARK: Channels

    func register(_ channel: CloudKitSignalingChannel) {
        channels[channel.sessionID] = channel
        pollFast()
    }

    func unregister(_ channel: CloudKitSignalingChannel) {
        if channels[channel.sessionID] === channel { channels[channel.sessionID] = nil }
    }

    func send(_ message: SignalMessage, to peerID: String, session: String) {
        guard let payload = try? MessageCoder.encode(message) else { return }
        let record = CKRecord(recordType: "Signal", recordID: CKRecord.ID(recordName: UUID().uuidString, zoneID: zoneID))
        record["to"] = peerID
        record["from"] = deviceID
        record["session"] = session
        record["payload"] = payload
        pollFast()
        // Saves run one after another so the peer sees them in order.
        let previous = sendChain
        sendChain = Task {
            await previous?.value
            do {
                _ = try await database.modifyRecords(saving: [record], deleting: [])
            } catch {
                Log.signaling.error("CloudKit send failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: Setup

    private func setUp() async {
        update(.starting)
        do {
            let account = try await container.accountStatus()
            guard account == .available else {
                Log.signaling.info("iCloud account status: \(account.rawValue)")
                update(.unavailable(account == .noAccount ? "Kein iCloud-Account angemeldet." : "iCloud gerade nicht verfügbar."))
                return retrySetUpLater()
            }
            // Same value on two devices = same Apple ID, i.e. same private database.
            if let user = try? await container.userRecordID() {
                Log.signaling.info("iCloud user: \(user.recordName, privacy: .public)")
            }
            _ = try await database.modifyRecordZones(saving: [CKRecordZone(zoneID: zoneID)], deleting: [])
            let subscription = CKDatabaseSubscription(subscriptionID: "macremote-changes")
            let info = CKSubscription.NotificationInfo()
            info.shouldSendContentAvailable = true
            subscription.notificationInfo = info
            _ = try await database.modifySubscriptions(saving: [subscription], deleting: [])
            update(.ready)
            await publishPresence()
            await fetchChanges()
            startPolling()
        } catch {
            Log.signaling.error("CloudKit setup failed: \(error.localizedDescription, privacy: .public)")
            update(.unavailable(error.localizedDescription))
            retrySetUpLater()
        }
    }

    /// Offline at launch, a freshly created container that is not live yet, or no account
    /// (the account notification usually arrives, but not reliably in every case).
    private func retrySetUpLater() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, self.status != .ready else { return }
            Task { await self.setUp() }
        }
    }

    private func update(_ newStatus: Status) {
        guard status != newStatus else { return }
        status = newStatus
        Log.signaling.info("CloudKit status: \(String(describing: newStatus), privacy: .public)")
        onStatusChange?(newStatus)
    }

    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollTick() }
        }
    }

    private func pollTick() {
        let now = Date()
        if presence != nil, now.timeIntervalSince(lastPresence) > 60 {
            Task { await publishPresence() }
        }
        if now < fastPollUntil || now.timeIntervalSince(lastFetch) > 15 {
            Task { await fetchChanges() }
        }
    }

    private func publishPresence() async {
        guard let presence else { return }
        lastPresence = Date()
        let record = CKRecord(recordType: "Device", recordID: CKRecord.ID(recordName: deviceID, zoneID: zoneID))
        record["name"] = presence.name
        record["kind"] = presence.kind.rawValue
        record["lastSeen"] = Date()
        do {
            _ = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
        } catch {
            Log.signaling.error("Presence update failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Receiving

    private func fetchChanges() async {
        guard status == .ready else { return }
        guard !isFetching else {
            fetchAgain = true
            return
        }
        isFetching = true
        lastFetch = Date()
        defer { isFetching = false }

        var signals: [CKRecord] = []
        var devicesChanged = false
        do {
            var moreComing = true
            while moreComing {
                let changes = try await database.recordZoneChanges(inZoneWith: zoneID, since: changeToken)
                for case let .success(modification) in changes.modificationResultsByID.values {
                    let record = modification.record
                    switch record.recordType {
                    case "Signal": signals.append(record)
                    case "Device": devicesChanged = apply(device: record) || devicesChanged
                    default: break
                    }
                }
                changeToken = changes.changeToken
                moreComing = changes.moreComing
            }
        } catch let error as CKError where error.code == .changeTokenExpired {
            changeToken = nil
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            changeToken = nil
            Task { await setUp() }
            return
        } catch {
            Log.signaling.error("CloudKit fetch failed: \(String(describing: error), privacy: .public)")
        }

        if devicesChanged { onDevicesChange?(Array(devices.values)) }
        await process(signals)

        if fetchAgain {
            fetchAgain = false
            await fetchChanges()
        }
    }

    private func apply(device record: CKRecord) -> Bool {
        guard record.recordID.recordName != deviceID,
              let device = Self.device(from: record) else { return false }
        devices[device.id] = device
        return true
    }

    private func process(_ records: [CKRecord]) async {
        let mine = records
            .filter { $0["to"] as? String == deviceID }
            .sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }
        guard !mine.isEmpty else { return }

        for record in mine {
            guard let signal = Self.signal(from: record),
                  Date().timeIntervalSince(record.creationDate ?? Date()) < Self.staleSignalAge else { continue }
            if let channel = channels[signal.session] {
                channel.deliver(signal.message)
            } else if case .hello = signal.message {
                let channel = CloudKitSignalingChannel(sessionID: signal.session, peerID: signal.from, mailbox: self)
                onIncomingSession?(channel)
                channel.deliver(signal.message)
            }
        }
        // Delivered or stale: either way the recipient cleans up.
        do {
            _ = try await database.modifyRecords(saving: [], deleting: mine.map(\.recordID))
        } catch {
            Log.signaling.error("Deleting signals failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Record mapping (static for tests)

    struct Signal: Equatable {
        let from: String
        let session: String
        let message: SignalMessage
    }

    nonisolated static func signal(from record: CKRecord) -> Signal? {
        guard let from = record["from"] as? String,
              let session = record["session"] as? String,
              let payload = record["payload"] as? Data,
              let message = try? MessageCoder.decode(SignalMessage.self, from: payload) else { return nil }
        return Signal(from: from, session: session, message: message)
    }

    nonisolated static func device(from record: CKRecord) -> CloudDevice? {
        guard let name = record["name"] as? String,
              let kind = (record["kind"] as? String).flatMap(CloudDevice.Kind.init(rawValue:)),
              let lastSeen = record["lastSeen"] as? Date else { return nil }
        return CloudDevice(id: record.recordID.recordName, name: name, kind: kind, lastSeen: lastSeen)
    }
}

/// One signaling session with one peer over the CloudKit mailbox.
public final class CloudKitSignalingChannel: SignalingChannel {
    public var onMessage: ((SignalMessage) -> Void)?
    public var onClose: (() -> Void)?

    public let sessionID: String
    public let peerID: String
    private weak var mailbox: CloudKitMailbox?
    private var closed = false

    @MainActor
    public init(sessionID: String = UUID().uuidString, peerID: String, mailbox: CloudKitMailbox) {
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

    private func onMain(_ action: @escaping @MainActor (CloudKitMailbox) -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let mailbox = self.mailbox else { return }
                action(mailbox)
            }
        }
    }
}
