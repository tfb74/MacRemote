import Foundation
import MacRemoteKit
import Network
#if canImport(UIKit)
import UIKit
#else
import IOKit.ps
#endif

/// Watches what the automatic energy mode depends on: Low Power Mode, heat, battery and
/// whether the network is cellular/hotspot or in Low Data Mode (D18). Runs only during a session.
@MainActor
final class DeviceConditionsMonitor {
    private(set) var conditions = DeviceConditions()
    private var onChange: ((DeviceConditions) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var pathMonitor: NWPathMonitor?

    func start(onChange: @escaping (DeviceConditions) -> Void) {
        stop()
        self.onChange = onChange
        let center = NotificationCenter.default
        var names = [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification]
        #if canImport(UIKit)
        UIDevice.current.isBatteryMonitoringEnabled = true
        names += [UIDevice.batteryLevelDidChangeNotification, UIDevice.batteryStateDidChangeNotification]
        #else
        // A Mac has no battery notification; re-read the power source every minute.
        batteryTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        #endif
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let expensive = path.isExpensive, constrained = path.isConstrained
            DispatchQueue.main.async {
                guard let self else { return }
                self.network = (expensive, constrained)
                self.refresh()
            }
        }
        monitor.start(queue: DispatchQueue(label: "macremote.path"))
        pathMonitor = monitor
        refresh()
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        pathMonitor?.cancel()
        pathMonitor = nil
        onChange = nil
        #if canImport(UIKit)
        UIDevice.current.isBatteryMonitoringEnabled = false
        #else
        batteryTimer?.invalidate()
        batteryTimer = nil
        #endif
    }

    #if !canImport(UIKit)
    private var batteryTimer: Timer?

    /// Internal battery of a MacBook; nil on desktops.
    private static func macBattery() -> (level: Float, charging: Bool)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let max = description[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            let charging = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            return (Float(current) / Float(max), charging)
        }
        return nil
    }
    #endif

    private var network = (expensive: false, constrained: false)

    private func refresh() {
        var new = DeviceConditions()
        new.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        new.thermalState = ProcessInfo.processInfo.thermalState
        #if canImport(UIKit)
        let device = UIDevice.current
        new.batteryLevel = device.batteryLevel < 0 ? nil : device.batteryLevel
        new.isCharging = device.batteryState == .charging || device.batteryState == .full
        #else
        let macBattery = Self.macBattery()
        new.batteryLevel = macBattery?.level
        new.isCharging = macBattery?.charging ?? true
        #endif
        new.isExpensiveNetwork = network.expensive
        new.isConstrainedNetwork = network.constrained
        guard new != conditions else { return }
        conditions = new
        let battery = new.batteryLevel.map { "\(Int($0 * 100)) %" } ?? "?"
        Log.session.info("Device: battery \(battery, privacy: .public)\(new.isCharging ? " charging" : ""), thermal \(new.thermalState.rawValue), low power \(new.isLowPowerMode), expensive \(new.isExpensiveNetwork), constrained \(new.isConstrainedNetwork)")
        onChange?(new)
    }
}
