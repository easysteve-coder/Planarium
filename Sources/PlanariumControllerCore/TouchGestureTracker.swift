import Foundation

/// Derives the touchpad gestures from the two measured finger contacts. A pure
/// value fed by `ControllerEngine` on Q with fresh touch samples only, at their
/// report time; the simulation never passes through it.
///
/// - Spread (0…1): distance between the fingers beyond the distance when the
///   pair formed (a baseline, never an edge); closing in stays 0.
/// - Twist left/right (0…1 each): rotation of the line between the fingers
///   since that baseline, integrated continuously across ±180°, full at
///   `twistFullDegrees`. Below `minimumDistance` no angle is integrated; on
///   separating again the angle re-references, so nothing jumps.
/// - Swipes (pressed until lift): one finger, within `swipeWindow` of landing,
///   at least `swipeDistance` (a quarter of the pad) in one direction with a
///   clear main direction. Exactly one edge per contact; a second finger cancels
///   it (and releases a swipe already pressed); that contact never swipes again.
/// - Contacts present at a Panic, an overload or a new connection play nothing
///   until they are lifted (`suppressUntilLift`); a new contact plays again.
///
/// Distances use the pad's physical proportion: x as reported, y scaled by
/// `aspect` (DualSense 1920 × 1080).
public struct TouchGestureTracker: Equatable, Sendable {
    public static let aspect = 1080.0 / 1920.0
    public static let minimumDistance = 0.15
    public static let spreadRange = 0.6
    public static let twistFullDegrees = 90.0
    public static let swipeDistance = 0.5
    public static let swipeWindow = 0.35
    public static let swipeDominance = 2.0

    private struct Landing: Equatable, Sendable { var point: ControllerPoint; var time: Double }
    private struct Pair: Equatable, Sendable {
        var baseDistance: Double
        var distance: Double
        var lastAngle: Double?
        var twist: Double = 0
    }

    /// Landing of the current primary contact; nil without one.
    private var landing: Landing?
    private var swipeSpent = false
    private var swipe: ControllerElement?
    private var pair: Pair?
    private var pairTouching = false
    private var primarySuppressed = false
    private var pairSuppressed = false

    public init() {}

    /// The contacts present now play nothing until they are lifted.
    public mutating func suppressUntilLift() {
        primarySuppressed = landing != nil
        pairSuppressed = pairTouching
        swipe = nil; pair = nil
    }

    /// One fresh touch sample (positions after `TouchContact`) at its report time.
    public mutating func update(primary: ControllerPoint?, secondary: ControllerPoint?, time: Double) {
        // Primary contact: one section from landing to lift.
        if let primary {
            if landing == nil { landing = Landing(point: primary, time: time); swipeSpent = false; swipe = nil }
        } else {
            landing = nil; swipe = nil; swipeSpent = false; primarySuppressed = false
        }
        // A second finger cancels the swipe of this contact for good.
        if primary != nil, secondary != nil { swipeSpent = true; swipe = nil }
        if let primary, let start = landing, secondary == nil, !swipeSpent, !primarySuppressed,
           time - start.time <= Self.swipeWindow {
            let dx = primary.x - start.point.x, dy = primary.y - start.point.y
            let wx = abs(dx), wy = abs(dy) * Self.aspect
            if wx >= Self.swipeDistance, wx >= Self.swipeDominance * wy {
                swipe = dx < 0 ? .swipeLeft : .swipeRight; swipeSpent = true
            } else if abs(dy) >= Self.swipeDistance, wy >= Self.swipeDominance * wx {
                swipe = dy < 0 ? .swipeDown : .swipeUp; swipeSpent = true
            }
        }

        // The pair: one section while both fingers touch.
        guard let primary, let secondary else {
            pair = nil; pairTouching = false; pairSuppressed = false
            return
        }
        pairTouching = true
        guard !pairSuppressed else { return }
        let dx = secondary.x - primary.x, dy = (secondary.y - primary.y) * Self.aspect
        let distance = hypot(dx, dy)
        let angle = distance >= Self.minimumDistance ? atan2(dy, dx) : nil
        guard var current = pair else {
            pair = Pair(baseDistance: distance, distance: distance, lastAngle: angle)
            return
        }
        current.distance = distance
        if let angle {
            if let last = current.lastAngle {
                var delta = angle - last
                if delta > .pi { delta -= 2 * .pi } else if delta <= -.pi { delta += 2 * .pi }
                current.twist += delta
            }
            current.lastAngle = angle
        } else {
            current.lastAngle = nil
        }
        pair = current
    }

    /// The derived trigger values; empty without a playing pair.
    public var values: [ControllerElement: Double] {
        guard let pair else { return [:] }
        let spread = min(max((pair.distance - pair.baseDistance) / Self.spreadRange, 0), 1)
        // Counter-clockwise is positive in the math sense (y up); "right" turns clockwise.
        let degrees = pair.twist * 180 / .pi
        return [.touchpadSpread: spread,
                .touchpadTwistLeft: min(max(degrees / Self.twistFullDegrees, 0), 1),
                .touchpadTwistRight: min(max(-degrees / Self.twistFullDegrees, 0), 1)]
    }

    /// The swipe pressed until its contact lifts.
    public var pressed: Set<ControllerElement> { swipe.map { [$0] } ?? [] }
}
