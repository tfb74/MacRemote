import Foundation
import MacRemoteKit
import Network

/// Wakes a sleeping Mac in the same network with magic packets (D19). The Mac tells us its
/// MAC/IP addresses at each LAN session start; they are kept per paired Mac ID, never per
/// name, which anyone can copy (D22).
enum WakeSender {
    private static func key(_ macID: String) -> String { "wakeInfo.\(macID)" }

    static func store(_ info: WakeInfo, for macID: String) {
        let info = info.validated()
        guard !info.interfaces.isEmpty, let data = try? MessageCoder.encode(info) else { return }
        UserDefaults.standard.set(data, forKey: key(macID))
    }

    static func info(for macID: String) -> WakeInfo? {
        guard let data = UserDefaults.standard.data(forKey: key(macID)),
              let info = try? MessageCoder.decode(WakeInfo.self, from: data) else { return nil }
        return info.validated()
    }

    static func remove(for macID: String) {
        UserDefaults.standard.removeObject(forKey: key(macID))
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
                        if let error { Log.session.info("Wake packet failed: \(error.localizedDescription, privacy: .public)") }
                    })
                }
                Log.session.info("Wake packet sent")
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { connection.cancel() }
            case let .failed(error):
                Log.session.info("Wake impossible: \(error.localizedDescription, privacy: .public)")
                connection.cancel()
            default:
                break
            }
        }
        connection.start(queue: .main)
    }
}
