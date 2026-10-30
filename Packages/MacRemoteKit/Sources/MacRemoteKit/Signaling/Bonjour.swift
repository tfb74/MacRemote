import CryptoKit
import Foundation
import Network

public enum Bonjour {
    public static let serviceType = "_macremote._tcp"
}

/// Advertises the host Mac in the local network and hands out incoming connections.
public final class BonjourHostListener {
    public var onConnection: ((SecureConnection) -> Void)?
    public var onStateChange: ((NWListener.State) -> Void)?

    private var listener: NWListener?

    public init() {}

    /// `deviceID` goes into the TXT record so clients can match the LAN entry with the paired Mac;
    /// `identity` proves on every connection that this really is that Mac (D19).
    public func start(name: String, deviceID: String, identity: Curve25519.KeyAgreement.PrivateKey) throws {
        let listener = try NWListener(using: .tcp)
        var txt = NWTXTRecord()
        txt["id"] = deviceID
        listener.service = NWListener.Service(name: name, type: Bonjour.serviceType, txtRecord: txt)
        listener.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async { self?.onStateChange?(state) }
        }
        listener.newConnectionHandler = { [weak self] connection in
            DispatchQueue.main.async { self?.onConnection?(SecureConnection(connection: connection, role: .host(identity: identity))) }
        }
        listener.start(queue: .main)
        self.listener = listener
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }
}

public struct DiscoveredHost: Identifiable, Hashable {
    public let name: String
    public let endpoint: NWEndpoint
    /// The Mac's device ID from the TXT record (nil for older hosts). Public and spoofable:
    /// only the handshake with the paired key proves who answers.
    public let deviceID: String?
    public var id: String { name }
}

/// Finds host Macs in the local network.
public final class BonjourBrowser {
    public var onChange: (([DiscoveredHost]) -> Void)?

    private var browser: NWBrowser?

    public init() {}

    public func start() {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Bonjour.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let hosts = results.compactMap { result -> DiscoveredHost? in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                var deviceID: String?
                if case let .bonjour(txt) = result.metadata { deviceID = txt["id"] }
                return DiscoveredHost(name: name, endpoint: result.endpoint, deviceID: deviceID)
            }
            .sorted { $0.name < $1.name }
            DispatchQueue.main.async { self?.onChange?(hosts) }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    public func stop() {
        browser?.cancel()
        browser = nil
    }
}
