import Foundation
import MacRemoteKit
import Network

/// Wakes a sleeping Mac in the same network with magic packets (D19). The Mac tells us its
/// MAC/IP addresses at each session start; they are kept per Mac name.
enum WakeSender {
    private static func key(_ hostName: String) -> String { "wakeInfo-\(hostName)" }

    static func store(_ info: WakeInfo, for hostName: String) {
        guard !info.interfaces.isEmpty, let data = try? MessageCoder.encode(info) else { return }
        UserDefaults.standard.set(data, forKey: key(hostName))
    }

    static func info(for hostName: String) -> WakeInfo? {
        guard let data = UserDefaults.standard.data(forKey: key(hostName)) else { return nil }
        return try? MessageCoder.decode(WakeInfo.self, from: data)
    }

    /// Unicast to the last known address and to the subnet broadcast. iOS may refuse the
    /// broadcast without the multicast entitlement; unicast still reaches a wired Mac or a
    /// Bonjour sleep proxy (Apple TV, HomePod) as long as the router knows the address.
    static func wake(_ info: WakeInfo) {
        for interface in info.interfaces {
            guard let packet = WakeOnLAN.magicPacket(macAddress: interface.macAddress) else { continue }
            for address in [interface.ipv4, interface.broadcast].compactMap({ $0 }) {
                send(packet, to: address)
            }
        }
    }

    private static func send(_ packet: Data, to address: String) {
        let connection = NWConnection(host: NWEndpoint.Host(address), port: NWEndpoint.Port(rawValue: WakeOnLAN.port)!, using: .udp)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                // Three times: UDP may drop one, and Wi-Fi radios wake slowly.
                for _ in 0..<3 {
                    connection.send(content: packet, completion: .contentProcessed { error in
                        if let error { Log.session.info("Wake to \(address, privacy: .public) failed: \(error.localizedDescription, privacy: .public)") }
                    })
                }
                Log.session.info("Wake packet sent to \(address, privacy: .public)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { connection.cancel() }
            case let .failed(error):
                Log.session.info("Wake to \(address, privacy: .public) impossible: \(error.localizedDescription, privacy: .public)")
                connection.cancel()
            default:
                break
            }
        }
        connection.start(queue: .main)
    }
}
