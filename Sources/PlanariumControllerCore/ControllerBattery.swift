import Foundation

/// The game controller's battery as the device reports it. Device status only:
/// it never reaches the musical path and never releases or starts anything.
public struct ControllerBattery: Equatable, Sendable {
    public enum Charge: Equatable, Sendable { case discharging, charging, full, unknown }
    /// 0…1 as reported; clamped.
    public let level: Double
    public let charge: Charge
    public init(level: Double, charge: Charge) {
        self.level = min(1, max(0, level.isFinite ? level : 0))
        self.charge = charge
    }

    /// Whole percent for the display (rounded down, so 100 % means really full).
    public var percent: Int { Int((level * 100).rounded(.down)) }
    /// Below this the display warns.
    public static let lowLevel = 0.2
    public var isLow: Bool { charge != .charging && charge != .full && level < Self.lowLevel }

    /// SF Symbol available on macOS 12.
    public var symbol: String {
        if charge == .charging || charge == .full { return "battery.100.bolt" }
        if level < Self.lowLevel { return "battery.0" }
        if level < 0.6 { return "battery.25" }
        return "battery.100"
    }
    /// What the display writes next to the symbol.
    public var text: String {
        switch charge {
        case .charging: return "\(percent) % · charging"
        case .full: return "Full"
        case .discharging: return "\(percent) %"
        case .unknown: return "\(percent) %"
        }
    }
}

/// What a read-only device probe returned, in the words of the stage header.
public enum ControllerDeviceProbeOutcome: Equatable, Sendable {
    case saved(rows: Int, fileName: String, note: String?)
    case failed(String)
}
