import Foundation

/// The Mac's decisions on who gets in (D13, D20, D27), free of UI and networking so they can be
/// tested. `HostController` asks these and only carries out the answer.
public enum HostAuthorization {

    /// How a connection reached the Mac, with what it proves about the device.
    public enum Route: Equatable, Sendable {
        /// Relay: the channel is bound to the paired device by its encryption.
        case relay(peerID: String)
        /// LAN: the key the handshake proved, if any.
        case lan(remoteKey: Data?)
    }

    /// The paired device behind a connection, as proven by its key – never by the claimed ID.
    public static func authenticatedPeer(claimedID: String, route: Route, peers: [PairedPeer]) -> PairedPeer? {
        guard let peer = peers.first(where: { $0.id == claimedID }) else { return nil }
        switch route {
        case let .relay(peerID):
            return peerID == peer.id ? peer : nil
        case let .lan(remoteKey):
            guard let remoteKey else { return nil }
            return remoteKey == peer.publicKey ? peer : nil
        }
    }

    public enum HowAuthorized: Equatable, Sendable {
        case justPaired, withoutCode, sessionToken, authenticatorCode
    }

    public enum HelloDecision: Equatable, Sendable {
        case accept(HowAuthorized, issueToken: Bool)
        case notPaired
        case sessionExpired
        case codeRequired
        case refused(DenialReason)
    }

    /// - Parameters:
    ///   - peer: from `authenticatedPeer`; nil means not paired.
    ///   - justPaired: this very connection just finished a pairing (code and approval proven).
    ///   - code: the hello's code; `t:` marks a session token.
    ///   - tokenIsValid: checks a session token for this device.
    ///   - checkCode: checks an authenticator code; nil means accepted. Called only when a code is sent.
    public static func decideHello(peer: PairedPeer?, justPaired: Bool, code: String?,
                                   requiresCodeEachSession: Bool,
                                   tokenIsValid: (String) -> Bool,
                                   checkCode: (String) -> DenialReason?) -> HelloDecision {
        guard peer != nil else { return .notPaired }
        if justPaired { return .accept(.justPaired, issueToken: true) }
        if let code, code.hasPrefix("t:") {
            return tokenIsValid(String(code.dropFirst(2))) ? .accept(.sessionToken, issueToken: false) : .sessionExpired
        }
        if let code {
            // The paired key is the first factor, the code the second.
            if let reason = checkCode(code) { return .refused(reason) }
            return .accept(.authenticatorCode, issueToken: true)
        }
        return requiresCodeEachSession ? .codeRequired : .accept(.withoutCode, issueToken: false)
    }

    public enum PairRequestDecision: Equatable, Sendable {
        case proceed
        /// nil: refuse without a reason (malformed or out of order).
        case refuse(DenialReason?)
    }

    /// A LAN pairing request. The code is checked last, so a busy Mac or a taken ID never uses
    /// up one of the few attempts.
    /// - Parameters:
    ///   - remoteKey: the key the LAN handshake proved; nil over the relay (pairing runs through pairing records there).
    ///   - claimedKey: the key inside the request; must be the proven one.
    public static func decidePairRequest(remoteKey: Data?, claimedKey: Data, alreadyPairing: Bool,
                                         deviceIDTaken: Bool, dialogOpen: Bool,
                                         checkCode: () -> DenialReason?) -> PairRequestDecision {
        guard let remoteKey, remoteKey == claimedKey, !alreadyPairing else { return .refuse(nil) }
        if deviceIDTaken { return .refuse(.deviceIDTaken) }
        if dialogOpen { return .refuse(.pairingBusy) }
        if let reason = checkCode() { return .refuse(reason) }
        return .proceed
    }
}

/// One LAN pairing on one connection (D20). The steps only count in this order: the Mac sent its
/// commitment → the device sends its nonce → the Mac reveals its own → both people confirm the
/// number → paired.
public final class LANPairingFlow {
    public let peer: PairedPeer
    /// Committed in `pairInfo`, revealed only after the device sent its own nonce.
    public let nonce: Data
    public private(set) var deviceNonce: Data?
    public private(set) var macConfirmed = false
    public private(set) var deviceConfirmed = false

    public init(peer: PairedPeer, nonce: Data = RelayCrypto.pairingNonce()) {
        self.peer = peer
        self.nonce = nonce
    }

    public var revealed: Bool { deviceNonce != nil }
    public var isComplete: Bool { macConfirmed && deviceConfirmed }

    /// The device's nonce. False when it comes twice or is malformed: refuse the connection.
    public func receiveDeviceNonce(_ nonce: Data) -> Bool {
        guard deviceNonce == nil, nonce.count == 32 else { return false }
        deviceNonce = nonce
        return true
    }

    /// The number both screens show; nil before the device's nonce.
    public func comparisonCode(hostKey: Data) -> String? {
        guard let deviceNonce else { return nil }
        return RelayCrypto.comparisonCode(hostKey: hostKey, clientKey: peer.publicKey, nonces: deviceNonce + nonce)
    }

    /// False before the reveal: nobody could have seen the number yet.
    public func confirmOnMac() -> Bool {
        guard revealed else { return false }
        macConfirmed = true
        return true
    }

    /// False before the reveal: the device could not have shown the number yet.
    public func confirmOnDevice() -> Bool {
        guard revealed else { return false }
        deviceConfirmed = true
        return true
    }
}

/// Limits for connections that have not sent their hello yet. Anyone in the LAN can open them.
public enum PendingConnectionLimits {
    public struct Entry<Key: Hashable>: Sendable where Key: Sendable {
        public let key: Key
        public let address: String?
        public let since: Date
        public init(key: Key, address: String?, since: Date) {
            self.key = key
            self.address = address
            self.since = since
        }
    }

    /// Which waiting connections to close to make room for a new one from `newAddress`. A flood
    /// from one address only pushes out its own connections; floods from many addresses meet the
    /// overall limit.
    public static func evictions<Key>(waiting: [Entry<Key>], newAddress: String?,
                                      maxTotal: Int, maxPerAddress: Int) -> [Key] {
        var remaining = waiting
        var evicted: [Key] = []
        func evictOldest(of entries: [Entry<Key>]) {
            guard let oldest = entries.min(by: { $0.since < $1.since }) else { return }
            evicted.append(oldest.key)
            remaining.removeAll { $0.key == oldest.key }
        }
        if let newAddress {
            let same = remaining.filter { $0.address == newAddress }
            if same.count >= maxPerAddress { evictOldest(of: same) }
        }
        if remaining.count >= maxTotal { evictOldest(of: remaining) }
        return evicted
    }
}
