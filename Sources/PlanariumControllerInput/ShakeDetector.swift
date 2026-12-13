import Foundation

/// A jolt of the whole pad as an impulse button (format 17). Pure and sample
/// driven: press and release both come from real sensor samples, never from a
/// timer, a display or a forecast.
///
/// Contract (a threshold heuristic on the magnitude of the measured
/// acceleration, which includes gravity on the DualSense under macOS; it is no
/// calibrated, direction-neutral jolt strength):
/// - Armed only by a calm sample (|a| within `calmG`) at least `deadTime`
///   after the last release; the first sample after the sensors start, a new
///   device or a reset therefore never presses.
/// - Press: an armed sample with |a| ≥ `pressG`. It disarms.
/// - Release: a sample with |a| ≤ `releaseG` at least `minimumHold` after the
///   press. Between the thresholds the state holds, so one jolt that rings in
///   the hand gives one press; a lasting high value never presses again.
/// - A gap longer than `maximumGap` or a backward time disarms; a gap also
///   releases a held press. Nothing missed is caught up. Non-finite samples
///   change nothing.
/// - `ownFeedback` (the pad's own motor runs or has just stopped, see
///   `GameControllerSource`) disarms and blocks a press: the vibration must not
///   jolt the sensor into a press. A lasting vibration layer therefore makes the
///   jolt unusable on purpose while it plays.
public struct ShakeDetector: Equatable, Sendable {
    public static let pressG = 2.0
    public static let releaseG = 1.4
    public static let calmG = 0.8...1.2
    public static let minimumHold = 0.04
    public static let deadTime = 0.25
    public static let maximumGap = 0.1

    public private(set) var isPressed = false
    public private(set) var isArmed = false
    private var pressedAt: Double?
    private var releasedAt: Double?
    private var lastTime: Double?

    public init() {}

    /// Whether the pad is jolted after this sample.
    public mutating func update(time: Double, acceleration a: (x: Double, y: Double, z: Double), ownFeedback: Bool = false) -> Bool {
        guard time.isFinite, a.x.isFinite, a.y.isFinite, a.z.isFinite else { return isPressed }
        if let lastTime, time <= lastTime { isArmed = false; return isPressed }
        let gap = lastTime.map { time - $0 > Self.maximumGap } ?? false
        lastTime = time
        let magnitude = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
        if gap {
            isArmed = false
            if isPressed { release(at: time) }
            return isPressed
        }
        if ownFeedback { isArmed = false }
        if isPressed {
            if magnitude <= Self.releaseG, let pressedAt, time - pressedAt >= Self.minimumHold { release(at: time) }
            return isPressed
        }
        if isArmed, !ownFeedback, magnitude >= Self.pressG {
            isPressed = true
            isArmed = false
            pressedAt = time
        } else if !ownFeedback, Self.calmG.contains(magnitude), releasedAt.map({ time - $0 >= Self.deadTime }) ?? true {
            isArmed = true
        }
        return isPressed
    }

    private mutating func release(at time: Double) {
        isPressed = false
        pressedAt = nil
        releasedAt = time
    }

    /// Forgets everything: released and unarmed.
    public mutating func reset() { self = ShakeDetector() }
}
