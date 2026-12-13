import Foundation

/// The contact of one touchpad finger. The DualSense reports exactly 0/0 without
/// a finger and updates x and y in separate callbacks (device probe 18.11.2026):
/// a touch first shows up with only one new axis, and a lift may first zero only
/// one axis. Hence:
/// - a contact begins once both axes left 0;
/// - it lasts while either axis has not returned to 0;
/// - a sample with one axis at exactly 0 is unconfirmed (half a lift, or crossing
///   a center line): the position stays at the last confirmed sample, so a lift
///   never reads as a movement. Crossing a center line moves on with the next sample.
public struct TouchContact: Equatable, Sendable {
    public private(set) var point: ControllerPoint?

    public init() {}

    /// The finger's position after this report, nil without contact.
    @discardableResult
    public mutating func update(x: Double, y: Double) -> ControllerPoint? {
        let x = x.isFinite ? x : 0, y = y.isFinite ? y : 0
        if x != 0 && y != 0 { point = ControllerPoint(x: x, y: y) }
        else if x == 0 && y == 0 { point = nil }
        // One axis at 0: unconfirmed; a contact keeps its last confirmed point,
        // no contact stays without one.
        return point
    }
}
