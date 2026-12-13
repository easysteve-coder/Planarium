import Foundation
import PlanariumMusicCore

/// What the DualSense's adaptive trigger lets the finger feel (CONTROLLER-
/// ABSCHLUSS R2). Derived from the effective plan, never stored: a preset
/// keeps its bytes, the feel follows the layers. Only the macOS 11.3 modes
/// (one resistance, one click); multi-position profiles would need 12.3.
public enum ControllerTriggerFeel: Equatable, Sendable {
    case off
    /// An even resistance from `start` on: a controller sweep.
    case resistance(start: Double, strength: Double)
    /// Resistance from `start` that falls away at `end`: the press point of a
    /// threshold, felt as a click.
    case click(start: Double, end: Double, strength: Double)

    public static let resistanceStrength = 0.25
    public static let clickStrength = 0.6
    /// How far before the press point the click starts to build.
    public static let clickLead = 0.12

    /// The feel of one physical trigger (L2 or R2) in a compiled plan: the
    /// upper playable layer on it decides (layout order, as for shared
    /// controls); scene, mute, solo and refused claims are already applied in
    /// `playable`. The feel starts where the layer's gate really opens: at its
    /// resolved threshold, within a section not before its lower edge
    /// (max(lower, threshold), Codex R2 B). A sweep resists from there, a press
    /// clicks there; a section the threshold never reaches feels like nothing.
    public static func of(_ element: ControllerElement, in layout: CompiledControllerLayout?) -> ControllerTriggerFeel {
        guard element == .l2 || element == .r2, let layout,
              let top = layout.playable.first(where: { $0.element == element }) else { return .off }
        var lower = 0.0, upper = 1.0
        if case let .travel(l, u) = top.zone { lower = l; upper = u }
        let point = max(lower, ControllerEngine.threshold(of: top, in: layout.layout))
        guard point < upper || (upper >= 1 && point <= 1) else { return .off }
        if case .continuous = top.routing.program {
            return .resistance(start: point, strength: resistanceStrength)
        }
        let start = max(0, point - clickLead)
        guard point > start + 0.02 else { return .resistance(start: 0, strength: resistanceStrength) }
        return .click(start: start, end: point, strength: clickStrength)
    }
}

/// Both triggers as Q wants them, for one device session (nil exactly when
/// both are off).
public struct ControllerTriggerRequest: Equatable, Sendable {
    public let session: UUID?
    public let l2: ControllerTriggerFeel
    public let r2: ControllerTriggerFeel
    public init(session: UUID?, l2: ControllerTriggerFeel, r2: ControllerTriggerFeel) {
        let any = l2 != .off || r2 != .off
        self.session = any ? session : nil
        self.l2 = self.session == nil ? .off : l2
        self.r2 = self.session == nil ? .off : r2
    }
    public static let off = ControllerTriggerRequest(session: nil, l2: .off, r2: .off)
}
