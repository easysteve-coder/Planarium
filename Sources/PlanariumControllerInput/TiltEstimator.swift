import Foundation
import PlanariumControllerCore

/// The tilt of the whole pad from its motion sensors (BEWEGUNG G1), as a stick
/// position. Pure and sample driven: it changes only when a real sensor sample
/// arrives, never from a clock, a display or a forecast.
///
/// Contract:
/// - Input per sample: monotonic time in seconds, acceleration in g including
///   gravity (DualSense on macOS reports no separate gravity), rotation rate in
///   rad/s, both in device axes.
/// - Two angles to gravity: side = atan2(aₓ, √(a_y²+a_z²)), forward =
///   atan2(a_y, √(aₓ²+a_z²)). Rotation about the gravity axis (a compass
///   heading) is not measurable and not offered.
/// - Fusion: a complementary filter. Between samples the angles follow the
///   rotation rate (side += ω_y·dt, forward −= ω_x·dt; axis and sign measured on
///   the owner's DualSense probes of 18.11.2026); each plausible acceleration
///   sample pulls them towards its gravity angles with weight `accelerationWeight`.
///   An acceleration of |a| outside `plausibleG` (a shake or a hit) does not
///   pull; a gap, a repeated or a backward time skips the rotation step;
///   non-finite values are ignored entirely. None of these can jump the output.
/// - The first plausible sample sets the angles directly and, without a rest
///   position yet, becomes the rest position: after the sensors start, the pad
///   as it is held reads 0/0, never a stale tilt.
/// - Output x = side, y = forward, each (angle − rest) / `range`, clamped to −1…1.
public struct TiltEstimator: Equatable, Sendable {
    public static let range = 30.0 * .pi / 180
    public static let accelerationWeight = 0.02
    public static let plausibleG = 0.7...1.3
    public static let maximumStep = 0.1

    public struct Angles: Equatable, Sendable { public var side: Double; public var forward: Double }

    public private(set) var angles: Angles?
    public private(set) var rest: Angles?
    private var lastTime: Double?

    public init() {}

    /// The tilt after this sample; nil until a first plausible sample arrived.
    public mutating func update(time: Double, acceleration a: (x: Double, y: Double, z: Double),
                                rotation r: (x: Double, y: Double, z: Double)) -> ControllerPoint? {
        guard time.isFinite, a.x.isFinite, a.y.isFinite, a.z.isFinite,
              r.x.isFinite, r.y.isFinite, r.z.isFinite else { return position }
        let magnitude = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
        let plausible = Self.plausibleG.contains(magnitude)
        let measured = Angles(side: atan2(a.x, (a.y * a.y + a.z * a.z).squareRoot()),
                              forward: atan2(a.y, (a.x * a.x + a.z * a.z).squareRoot()))
        let step = lastTime.map { time - $0 }
        if let step, step <= 0 { return position } // a repeated or backward time adds nothing
        lastTime = time
        if var current = angles {
            if let step, step <= Self.maximumStep {
                current.side += r.y * step
                current.forward -= r.x * step
            }
            if plausible {
                let w = Self.accelerationWeight
                current.side += (measured.side - current.side) * w
                current.forward += (measured.forward - current.forward) * w
            }
            angles = current
        } else if plausible {
            angles = measured
        }
        if rest == nil, plausible, let angles { rest = angles }
        return position
    }

    /// The current tilt, nil before the first plausible sample.
    public var position: ControllerPoint? {
        guard let angles, let rest else { return nil }
        func axis(_ value: Double) -> Double { min(max(value / Self.range, -1), 1) }
        return ControllerPoint(x: axis(angles.side - rest.side), y: axis(angles.forward - rest.forward))
    }

    /// The pad as it is held now reads 0/0. Refused (false) without a measured angle.
    public mutating func setRest() -> Bool {
        guard let angles else { return false }
        rest = angles
        return true
    }

    /// Forgets everything: a new device, a new session or the sensors off.
    public mutating func reset() { self = TiltEstimator() }
}
