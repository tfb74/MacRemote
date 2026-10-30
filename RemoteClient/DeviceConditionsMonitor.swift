import MacRemoteKit
import Network
import UIKit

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
        UIDevice.current.isBatteryMonitoringEnabled = true
        let center = NotificationCenter.default
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange,
                     ProcessInfo.thermalStateDidChangeNotification,
                     UIDevice.batteryLevelDidChangeNotification,
                     UIDevice.batteryStateDidChangeNotification] {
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
        UIDevice.current.isBatteryMonitoringEnabled = false
    }

    private var network = (expensive: false, constrained: false)

    private func refresh() {
        var new = DeviceConditions()
        new.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        new.thermalState = ProcessInfo.processInfo.thermalState
        let device = UIDevice.current
        new.batteryLevel = device.batteryLevel < 0 ? nil : device.batteryLevel
        new.isCharging = device.batteryState == .charging || device.batteryState == .full
        new.isExpensiveNetwork = network.expensive
        new.isConstrainedNetwork = network.constrained
        guard new != conditions else { return }
        conditions = new
        let battery = new.batteryLevel.map { "\(Int($0 * 100)) %" } ?? "?"
        Log.session.info("Device: battery \(battery, privacy: .public)\(new.isCharging ? " charging" : ""), thermal \(new.thermalState.rawValue), low power \(new.isLowPowerMode), expensive \(new.isExpensiveNetwork), constrained \(new.isConstrainedNetwork)")
        onChange?(new)
    }
}
