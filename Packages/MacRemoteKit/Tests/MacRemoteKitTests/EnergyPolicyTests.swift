import XCTest
@testable import MacRemoteKit

final class EnergyPolicyTests: XCTestCase {
    private func decide(_ mode: EnergyMode = .automatic, _ change: (inout DeviceConditions) -> Void = { _ in }) -> EnergyDecision {
        var conditions = DeviceConditions()
        change(&conditions)
        return EnergyPolicy.decide(mode: mode, conditions: conditions)
    }

    func testAutomaticTriggers() {
        XCTAssertEqual(decide(), EnergyDecision(usesSaver: false, reason: .none))
        XCTAssertEqual(decide { $0.isLowPowerMode = true }, EnergyDecision(usesSaver: true, reason: .lowPowerMode))
        XCTAssertEqual(decide { $0.thermalState = .serious }, EnergyDecision(usesSaver: true, reason: .thermal))
        XCTAssertEqual(decide { $0.thermalState = .critical }, EnergyDecision(usesSaver: true, reason: .thermal))
        XCTAssertEqual(decide { $0.thermalState = .fair }, EnergyDecision(usesSaver: false, reason: .none))
        XCTAssertEqual(decide { $0.isExpensiveNetwork = true }, EnergyDecision(usesSaver: true, reason: .expensiveNetwork))
        XCTAssertEqual(decide { $0.isConstrainedNetwork = true }, EnergyDecision(usesSaver: true, reason: .expensiveNetwork))
    }

    func testBattery() {
        XCTAssertEqual(decide { $0.batteryLevel = 0.2 }, EnergyDecision(usesSaver: true, reason: .lowBattery))
        XCTAssertEqual(decide { $0.batteryLevel = 0.21 }, EnergyDecision(usesSaver: false, reason: .none))
        XCTAssertEqual(decide { $0.batteryLevel = 0.2; $0.isCharging = true }, EnergyDecision(usesSaver: false, reason: .none))
        XCTAssertEqual(decide { $0.batteryLevel = nil }, EnergyDecision(usesSaver: false, reason: .none))
    }

    func testPriority() {
        let decision = decide { $0.isLowPowerMode = true; $0.isExpensiveNetwork = true; $0.thermalState = .critical }
        XCTAssertEqual(decision.reason, .lowPowerMode)
        XCTAssertEqual(decide { $0.thermalState = .serious; $0.batteryLevel = 0.1 }.reason, .thermal)
    }

    func testUserChoiceWins() {
        let everything: (inout DeviceConditions) -> Void = {
            $0.isLowPowerMode = true; $0.thermalState = .critical; $0.batteryLevel = 0.05; $0.isExpensiveNetwork = true
        }
        XCTAssertEqual(decide(.quality, everything), EnergyDecision(usesSaver: false, reason: .userChoice))
        XCTAssertEqual(decide(.saver), EnergyDecision(usesSaver: true, reason: .userChoice))
    }

    func testLimits() {
        let saver = EnergyDecision(usesSaver: true, reason: .lowPowerMode)
        XCTAssertEqual(saver.limits(screenLongEdge: 2420, isBackground: false), .saver(screenLongEdge: 2420))
        XCTAssertEqual(EnergyDecision(usesSaver: false, reason: .none).limits(screenLongEdge: 2420, isBackground: false), .full)
        XCTAssertTrue(saver.limits(screenLongEdge: 2420, isBackground: true).isPaused)
    }
}
