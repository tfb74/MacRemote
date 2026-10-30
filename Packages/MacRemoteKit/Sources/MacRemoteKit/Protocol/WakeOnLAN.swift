import Foundation

/// One network interface of the Mac that a magic packet can wake.
public struct WakeInterface: Codable, Equatable, Sendable {
    public let macAddress: String
    /// Last known address, for a unicast packet (routers keep the ARP entry for a while).
    public let ipv4: String
    public let broadcast: String?

    public init(macAddress: String, ipv4: String, broadcast: String?) {
        self.macAddress = macAddress
        self.ipv4 = ipv4
        self.broadcast = broadcast
    }
}

/// What the client needs to wake the Mac in the same network; sent at every session start.
public struct WakeInfo: Codable, Equatable, Sendable {
    public let interfaces: [WakeInterface]

    public init(interfaces: [WakeInterface]) {
        self.interfaces = interfaces
    }
}

public enum WakeOnLAN {
    /// UDP port 9 ("discard") is the usual target for magic packets.
    public static let port: UInt16 = 9

    /// 6 × 0xFF followed by the MAC address 16 times.
    public static func magicPacket(macAddress: String) -> Data? {
        let parts = macAddress.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6 else { return nil }
        var mac: [UInt8] = []
        for part in parts {
            guard part.count == 2, let byte = UInt8(part, radix: 16) else { return nil }
            mac.append(byte)
        }
        var packet = Data(repeating: 0xFF, count: 6)
        for _ in 0..<16 { packet.append(contentsOf: mac) }
        return packet
    }

    public static func broadcastAddress(ipv4: String, netmask: String) -> String? {
        let ip = ipv4.split(separator: ".").compactMap { UInt8($0) }
        let mask = netmask.split(separator: ".").compactMap { UInt8($0) }
        guard ip.count == 4, mask.count == 4 else { return nil }
        return zip(ip, mask).map { String($0 | ~$1) }.joined(separator: ".")
    }
}
