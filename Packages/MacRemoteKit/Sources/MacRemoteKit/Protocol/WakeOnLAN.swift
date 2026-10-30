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

    /// Only what a Mac in a private network can really have: a valid MAC, private IPv4
    /// addresses and a subnet broadcast – so a peer cannot make the client send packets to
    /// public hosts, look up names or open many connections (D22).
    public func validated() -> WakeInfo {
        let valid = interfaces.compactMap { interface -> WakeInterface? in
            guard WakeOnLAN.magicPacket(macAddress: interface.macAddress) != nil,
                  WakeOnLAN.isPrivateIPv4(interface.ipv4) else { return nil }
            let broadcast = interface.broadcast.flatMap {
                WakeOnLAN.isPrivateIPv4($0) && $0.split(separator: ".").prefix(2) == interface.ipv4.split(separator: ".").prefix(2) ? $0 : nil
            }
            return WakeInterface(macAddress: interface.macAddress, ipv4: interface.ipv4, broadcast: broadcast)
        }
        return WakeInfo(interfaces: Array(valid.prefix(WakeOnLAN.maxInterfaces)))
    }
}

public enum WakeOnLAN {
    /// UDP port 9 ("discard") is the usual target for magic packets.
    public static let port: UInt16 = 9
    public static let maxInterfaces = 4

    /// Dotted quad in 10/8, 172.16/12, 192.168/16 or 169.254/16 (link-local).
    public static func isPrivateIPv4(_ address: String) -> Bool {
        let parts = address.split(separator: ".", omittingEmptySubsequences: false)
        let octets = parts.compactMap { $0.count <= 3 && $0.allSatisfy(\.isNumber) ? UInt8($0) : nil }
        guard parts.count == 4, octets.count == 4 else { return false }
        switch (octets[0], octets[1]) {
        case (10, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        default: return false
        }
    }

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
