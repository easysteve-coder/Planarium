import XCTest
import PlanariumControllerCore

/// E0 (Owner 18.11.2026): the controller's battery in the stage header.
final class ControllerBatteryTests: XCTestCase {
    func testLevelsChargeStatesAndLowWarning() {
        let cases: [(Double, ControllerBattery.Charge, String, String, Bool)] = [
            (0.87, .discharging, "battery.100", "87 %", false),
            (0.45, .discharging, "battery.25", "45 %", false),
            (0.19, .discharging, "battery.0", "19 %", true),
            (0.19, .unknown, "battery.0", "19 %", true),
            (0.19, .charging, "battery.100.bolt", "19 % · charging", false),
            (1.0, .full, "battery.100.bolt", "Full", false),
            (0.2, .discharging, "battery.25", "20 %", false),
        ]
        for (level, charge, symbol, text, low) in cases {
            let battery = ControllerBattery(level: level, charge: charge)
            XCTAssertEqual(battery.symbol, symbol, "\(level) \(charge)")
            XCTAssertEqual(battery.text, text, "\(level) \(charge)")
            XCTAssertEqual(battery.isLow, low, "\(level) \(charge)")
        }
    }

    func testOutOfRangeAndNonFiniteLevelsAreClamped() {
        XCTAssertEqual(ControllerBattery(level: 1.4, charge: .discharging).percent, 100)
        XCTAssertEqual(ControllerBattery(level: -0.2, charge: .discharging).percent, 0)
        XCTAssertEqual(ControllerBattery(level: .nan, charge: .unknown).percent, 0)
        XCTAssertEqual(ControllerBattery(level: 0.999, charge: .discharging).percent, 99, "100 % only when really full")
    }
}
