import CoreGraphics
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import MacRemoteKit

/// Keeps the Mac reachable (D19): no idle sleep while on power if the user wants that,
/// display on during a session, and the data the iPad needs for Wake-on-LAN.
@MainActor
final class PowerManager {
    private static let keepAwakeKey = "keepAwakeOnPower"

    var keepsAwake: Bool {
        get { UserDefaults.standard.object(forKey: Self.keepAwakeKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.keepAwakeKey)
            update()
        }
    }

    private var systemAssertion: IOPMAssertionID = 0
    private var activityAssertion: IOPMAssertionID = 0
    private var lastActivity = Date.distantPast
    private var powerSource: CFRunLoopSource?

    func start() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let manager = Unmanaged<PowerManager>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { manager.update() }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSource = source
        }
        update()
    }

    var isOnACPower: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return true }
        return (type as String) == kIOPMACPowerKey
    }

    /// Shown by `pmset -g assertions`; a technical label, not localized.
    private static let systemAssertionName = "MacRemote: staying reachable"
    private static let activityAssertionName = "MacRemote: remote access"

    /// Idle sleep off while on power; the display may still turn off.
    private func update() {
        let wanted = keepsAwake && isOnACPower
        if wanted, systemAssertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        Self.systemAssertionName as CFString, &systemAssertion)
            Log.session.info("Keep awake: on")
        } else if !wanted, systemAssertion != 0 {
            IOPMAssertionRelease(systemAssertion)
            systemAssertion = 0
            Log.session.info("Keep awake: off")
        }
    }

    /// Session start: turn the display on.
    func beginSession() {
        declareActivity()
    }

    /// Remote input counts as the user being active, like local input. Nothing holds the display
    /// on beyond that, so an idle or forgotten session lets the Mac dim, start the screen saver
    /// and lock as configured (D22).
    func noteRemoteInput() {
        guard Date().timeIntervalSince(lastActivity) > 10 else { return }
        declareActivity()
    }

    func endSession() {
        lastActivity = .distantPast
    }

    private func declareActivity() {
        lastActivity = Date()
        IOPMAssertionDeclareUserActivity(Self.activityAssertionName as CFString, kIOPMUserActiveLocal, &activityAssertion)
    }

    /// The login window cannot be captured; the iPad gets a hint instead of a black picture.
    /// No session info (fast user switching, login window) counts as locked.
    var isScreenLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// „Bei Netzwerkzugriff aufwachen“ (pmset womp), needed for Wake-on-LAN.
    var wakesForNetworkAccess: Bool? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g"]
        let pipe = Pipe()
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard let line = output.split(separator: "\n").first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("womp") }) else { return nil }
        return line.split(separator: " ").last == "1"
    }

    /// Display sleep of the active power source in minutes (`pmset -g displaysleep`); 0 = never.
    var displaySleepMinutes: Int? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g"]
        let pipe = Pipe()
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard let line = output.split(separator: "\n").first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("displaysleep") }),
              let value = line.split(separator: " ").dropFirst().first(where: { Int($0) != nil }) else { return nil }
        return Int(value)
    }

    /// MAC and IPv4 of every active Ethernet/Wi-Fi interface.
    func wakeInfo() -> WakeInfo {
        var macs: [String: String] = [:]
        var addresses: [(name: String, ip: String, mask: String)] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return WakeInfo(interfaces: []) }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            let name = String(cString: entry.ifa_name)
            guard name.hasPrefix("en"), let address = entry.ifa_addr else { continue }
            switch Int32(address.pointee.sa_family) {
            case AF_LINK:
                address.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { link in
                    let length = Int(link.pointee.sdl_alen)
                    guard length == 6 else { return }
                    let offset = Int(link.pointee.sdl_nlen)
                    withUnsafeBytes(of: link.pointee.sdl_data) { bytes in
                        guard bytes.count >= offset + length else { return }
                        macs[name] = bytes[offset..<(offset + length)].map { String(format: "%02x", $0) }.joined(separator: ":")
                    }
                }
            case AF_INET:
                if let ip = Self.string(address), let maskAddress = entry.ifa_netmask, let mask = Self.string(maskAddress) {
                    addresses.append((name, ip, mask))
                }
            default:
                break
            }
        }
        let interfaces = addresses.compactMap { entry -> WakeInterface? in
            guard let mac = macs[entry.name] else { return nil }
            return WakeInterface(macAddress: mac, ipv4: entry.ip,
                                 broadcast: WakeOnLAN.broadcastAddress(ipv4: entry.ip, netmask: entry.mask))
        }
        return WakeInfo(interfaces: interfaces)
    }

    private static func string(_ address: UnsafeMutablePointer<sockaddr>) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        return String(cString: host)
    }
}
