import XCTest
import PlanariumControllerCore
@testable import PlanariumControllerInput

/// BEWEGUNG G1: the tilt from acceleration (with gravity) and rotation rate.
final class TiltEstimatorTests: XCTestCase {
    private let still = (x: 0.0, y: 0.0, z: 0.0)

    /// Gravity seen by the pad when it is tilted by `side` and `forward` radians.
    private func gravity(side: Double, forward: Double) -> (x: Double, y: Double, z: Double) {
        let x = sin(side), y = sin(forward)
        return (x, y, -(max(0, 1 - x * x - y * y)).squareRoot())
    }

    func testThePadAsHeldAtTheFirstPlausibleSampleReadsLevel() {
        var tilt = TiltEstimator()
        XCTAssertNil(tilt.update(time: 0, acceleration: (0, 0, 0.1), rotation: still), "0 g is no angle")
        let held = gravity(side: 0.1, forward: -0.4)
        XCTAssertEqual(tilt.update(time: 0.015, acceleration: held, rotation: still), ControllerPoint(x: 0, y: 0))
    }

    func testASlowSideAndForwardTiltReachesItsAngleWithTheMeasuredSigns() throws {
        var tilt = TiltEstimator()
        _ = tilt.update(time: 0, acceleration: gravity(side: 0, forward: 0), rotation: still)
        // 15° right within 0.5 s, the gyro reporting the turn (side follows +ω_y), then held.
        let side = 15.0 * .pi / 180
        var time = 0.0, point: ControllerPoint?
        for step in 1...200 {
            time += 0.015
            let fraction = min(Double(step) / 33, 1)
            let rate = step <= 33 ? side / (33 * 0.015) : 0
            point = tilt.update(time: time, acceleration: gravity(side: side * fraction, forward: 0), rotation: (0, rate, 0))
        }
        XCTAssertEqual(try XCTUnwrap(point).x, 0.5, accuracy: 0.03, "15° of a ±30° range")
        XCTAssertEqual(try XCTUnwrap(point).y, 0, accuracy: 0.01)
        // Forward: the gyro's x axis turns the other way (forward −= ω_x·dt).
        var forward = TiltEstimator()
        _ = forward.update(time: 0, acceleration: gravity(side: 0, forward: 0), rotation: still)
        let pitch = -10.0 * .pi / 180
        time = 0
        for step in 1...200 {
            time += 0.015
            let rate = step <= 20 ? -pitch / (20 * 0.015) : 0
            point = forward.update(time: time, acceleration: gravity(side: 0, forward: pitch * min(Double(step) / 20, 1)), rotation: (rate, 0, 0))
        }
        XCTAssertEqual(try XCTUnwrap(point).y, -1.0 / 3, accuracy: 0.03)
    }

    func testAShockAGapARepeatedTimeAndNonFiniteValuesNeverJumpTheTilt() throws {
        var tilt = TiltEstimator()
        let level = gravity(side: 0, forward: 0)
        _ = tilt.update(time: 0, acceleration: level, rotation: still)
        let before = try XCTUnwrap(tilt.update(time: 0.015, acceleration: level, rotation: still))
        let shock = try XCTUnwrap(tilt.update(time: 0.030, acceleration: (1.6, 0.4, -0.6), rotation: still))
        XCTAssertEqual(shock, before, "an implausible acceleration (|a| far from 1 g) does not pull the angle")
        let nan = try XCTUnwrap(tilt.update(time: 0.045, acceleration: (.nan, 0, -1), rotation: (0, .infinity, 0)))
        XCTAssertEqual(nan, before)
        let repeated = try XCTUnwrap(tilt.update(time: 0.030, acceleration: level, rotation: (0, 50, 0)))
        XCTAssertEqual(repeated, before, "a repeated time integrates nothing")
        let gap = try XCTUnwrap(tilt.update(time: 3.0, acceleration: level, rotation: (0, 50, 0)))
        XCTAssertEqual(gap.x, 0, accuracy: 0.001, "after a gap the rotation rate is not integrated over it")
    }

    func testSetRestMakesTheCurrentHoldLevelAndIsRefusedWithoutAnAngle() throws {
        var empty = TiltEstimator()
        XCTAssertFalse(empty.setRest())
        var tilt = TiltEstimator()
        _ = tilt.update(time: 0, acceleration: gravity(side: 0, forward: 0), rotation: still)
        var time = 0.0, point: ControllerPoint?
        for _ in 0..<300 { time += 0.015; point = tilt.update(time: time, acceleration: gravity(side: 0.2, forward: 0), rotation: still) }
        XCTAssertGreaterThan(try XCTUnwrap(point).x, 0.3)
        XCTAssertTrue(tilt.setRest())
        XCTAssertEqual(try XCTUnwrap(tilt.position).x, 0, accuracy: 0.0001)
        tilt.reset()
        XCTAssertNil(tilt.position)
    }

    /// The owner's two DualSense probes of 18.11.2026 (motion rows only): the
    /// tilt stays finite, inside −1…1, and moves smoothly sample by sample.
    func testTheOwnersRealProbesGiveASmoothBoundedTilt() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/controller-motion")
        for name in ["controller-probe-20261118-193644.csv", "controller-probe-20261118-201934.csv"] {
            let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            let rows = text.split(separator: "\n").filter { !$0.hasPrefix("#") && !$0.hasPrefix("t_s") }
                .map { $0.split(separator: ",").compactMap { Double($0) } }.filter { $0.count == 7 }
            XCTAssertGreaterThan(rows.count, 1_000, name)
            var tilt = TiltEstimator(), last: (time: Double, point: ControllerPoint)?, unexplained = 0, extent = 0.0
            for row in rows {
                guard let point = tilt.update(time: row[0], acceleration: (row[1], row[2], row[3]), rotation: (row[4], row[5], row[6])) else { continue }
                XCTAssertTrue(point.x.isFinite && point.y.isFinite && abs(point.x) <= 1 && abs(point.y) <= 1, name)
                if let last {
                    // A step is explained by the measured turn over the sample gap plus the
                    // small pull towards gravity; anything beyond is a jump.
                    let dt = min(max(row[0] - last.time, 0), TiltEstimator.maximumStep)
                    let allowedX = (abs(row[5]) * dt + TiltEstimator.accelerationWeight * .pi) / TiltEstimator.range + 1e-9
                    let allowedY = (abs(row[4]) * dt + TiltEstimator.accelerationWeight * .pi) / TiltEstimator.range + 1e-9
                    if abs(point.x - last.point.x) > allowedX || abs(point.y - last.point.y) > allowedY { unexplained += 1 }
                }
                extent = max(extent, abs(point.x), abs(point.y))
                last = (row[0], point)
            }
            XCTAssertEqual(unexplained, 0, "\(name): every step follows the sensors, no jump")
            XCTAssertGreaterThan(extent, 0.3, "\(name): the probe's tilting is seen")
        }
    }

    /// Codex G1 B: one decision; a probe runs the sensors but never plays a tilt
    /// the plan or the device does not allow, and ending it keeps a live tilt.
    func testOneMotionDecisionAProbeNeverPlaysARefusedTilt() {
        let live = MotionPlan(demand: .init(tilt: true), connected: true, hasMotion: true, hasRotationRate: true, probing: false)
        XCTAssertEqual([live.tilt, live.sensors], [true, true])
        let noGyroProbe = MotionPlan(demand: .init(tilt: true), connected: true, hasMotion: true, hasRotationRate: false, probing: true)
        XCTAssertEqual([noGyroProbe.tilt, noGyroProbe.sensors], [false, true], "the probe records, the tilt stays refused")
        let probeOnly = MotionPlan(demand: .none, connected: true, hasMotion: true, hasRotationRate: true, probing: true)
        XCTAssertEqual([probeOnly.tilt, probeOnly.sensors], [false, true])
        let liveAfterProbe = MotionPlan(demand: .init(tilt: true), connected: true, hasMotion: true, hasRotationRate: true, probing: false)
        XCTAssertTrue(liveAfterProbe.tilt && liveAfterProbe.sensors, "ending a probe keeps a live tilt")
        for plan in [MotionPlan(demand: .init(tilt: true), connected: false, hasMotion: true, hasRotationRate: true, probing: true),
                     MotionPlan(demand: .init(tilt: true), connected: true, hasMotion: false, hasRotationRate: false, probing: true)] {
            XCTAssertEqual([plan.tilt, plan.sensors], [false, false])
        }
    }

    /// Format 17: the jolt needs acceleration only, never the gyro; a probe alone plays neither.
    func testTheJoltNeedsNoGyroAndAProbeAlonePlaysNoJolt() {
        let shake = MotionPlan(demand: .init(shake: true), connected: true, hasMotion: true, hasRotationRate: false, probing: false)
        XCTAssertEqual([shake.tilt, shake.shake, shake.sensors], [false, true, true])
        let probe = MotionPlan(demand: .none, connected: true, hasMotion: true, hasRotationRate: true, probing: true)
        XCTAssertEqual([probe.tilt, probe.shake, probe.sensors], [false, false, true])
        let both = MotionPlan(demand: .init(tilt: true, shake: true), connected: true, hasMotion: true, hasRotationRate: true, probing: false)
        XCTAssertEqual([both.tilt, both.shake, both.sensors], [true, true, true])
        let none = MotionPlan(demand: .init(shake: true), connected: true, hasMotion: false, hasRotationRate: false, probing: false)
        XCTAssertEqual([none.shake, none.sensors], [false, false])
    }
}
