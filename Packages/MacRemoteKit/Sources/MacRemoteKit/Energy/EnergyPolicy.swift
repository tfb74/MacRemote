import Foundation

/// What the user picked in the session bar.
public enum EnergyMode: String, CaseIterable, Identifiable, Sendable {
    case automatic, quality, saver

    public var id: String { rawValue }
}

/// The device state the automatic mode looks at.
public struct DeviceConditions: Equatable, Sendable {
    public var isLowPowerMode = false
    public var thermalState: ProcessInfo.ThermalState = .nominal
    /// 0...1, nil when unknown (simulator, monitoring off).
    public var batteryLevel: Float?
    public var isCharging = false
    /// Cellular or personal hotspot.
    public var isExpensiveNetwork = false
    /// Low Data Mode.
    public var isConstrainedNetwork = false

    public init() {}
}

public enum EnergyReason: Equatable, Sendable {
    case userChoice, lowPowerMode, thermal, lowBattery, expensiveNetwork, none
}

public struct EnergyDecision: Equatable, Sendable {
    public var usesSaver: Bool
    public var reason: EnergyReason

    public init(usesSaver: Bool, reason: EnergyReason) {
        self.usesSaver = usesSaver
        self.reason = reason
    }

    /// The limits to send to the host; in the background the video is paused.
    public func limits(screenLongEdge: Int, isBackground: Bool) -> VideoLimits {
        var limits = usesSaver ? VideoLimits.saver(screenLongEdge: screenLongEdge) : .full
        limits.isPaused = isBackground
        return limits
    }
}

/// Decides between the full and the energy-saving profile (D18).
public enum EnergyPolicy {
    public static let lowBatteryThreshold: Float = 0.2

    public static func decide(mode: EnergyMode, conditions: DeviceConditions) -> EnergyDecision {
        switch mode {
        case .quality: return EnergyDecision(usesSaver: false, reason: .userChoice)
        case .saver: return EnergyDecision(usesSaver: true, reason: .userChoice)
        case .automatic: break
        }
        if conditions.isLowPowerMode { return EnergyDecision(usesSaver: true, reason: .lowPowerMode) }
        if conditions.thermalState == .serious || conditions.thermalState == .critical {
            return EnergyDecision(usesSaver: true, reason: .thermal)
        }
        if let level = conditions.batteryLevel, level <= lowBatteryThreshold, !conditions.isCharging {
            return EnergyDecision(usesSaver: true, reason: .lowBattery)
        }
        if conditions.isExpensiveNetwork || conditions.isConstrainedNetwork {
            return EnergyDecision(usesSaver: true, reason: .expensiveNetwork)
        }
        return EnergyDecision(usesSaver: false, reason: .none)
    }
}
