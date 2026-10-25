import Foundation
import Network

public enum Bonjour {
    public static let serviceType = "_macremote._tcp"
}

/// Advertises the host Mac in the local network and hands out incoming connections.
public final class BonjourHostListener {
    public var onConnection: ((FramedConnection) -> Void)?
    public var onStateChange: ((NWListener.State) -> Void)?

    private var listener: NWListener?

    public init() {}

    public func start(name: String) throws {
        let listener = try NWListener(using: .tcp)
        listener.service = NWListener.Service(name: name, type: Bonjour.serviceType)
        listener.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async { self?.onStateChange?(state) }
        }
        listener.newConnectionHandler = { [weak self] connection in
            DispatchQueue.main.async { self?.onConnection?(FramedConnection(connection: connection)) }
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
    public var id: String { name }
}

/// Finds host Macs in the local network.
public final class BonjourBrowser {
    public var onChange: (([DiscoveredHost]) -> Void)?

    private var browser: NWBrowser?

    public init() {}

    public func start() {
        let browser = NWBrowser(for: .bonjour(type: Bonjour.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let hosts = results.compactMap { result -> DiscoveredHost? in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                return DiscoveredHost(name: name, endpoint: result.endpoint)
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
