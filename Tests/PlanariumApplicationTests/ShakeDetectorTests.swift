import XCTest
@testable import PlanariumControllerInput

/// Format 17: a jolt of the pad as an impulse, from real samples only.
final class ShakeDetectorTests: XCTestCase {
    private let rest = (x: 0.0, y: 0.0, z: -1.0)
    private func g(_ value: Double) -> (x: Double, y: Double, z: Double) { (0.0, 0.0, -value) }

    /// Feeds samples 15 ms apart from `start`; returns the press state after each.
    private func feed(_ detector: inout ShakeDetector, _ values: [Double], from start: Double, feedback: Bool = false) -> [Bool] {
        values.enumerated().map { detector.update(time: start + Double($0.offset) * 0.015, acceleration: g($0.element), ownFeedback: feedback) }
    }

    func testOneJoltThatRingsGivesOnePressAndARealSampleReleasesIt() {
        var shake = ShakeDetector()
        XCTAssertFalse(shake.update(time: 0, acceleration: g(2.5)), "the first sample only arms when calm; high never presses unarmed")
        XCTAssertFalse(shake.update(time: 0.015, acceleration: rest))
        XCTAssertTrue(shake.isArmed)
        // A jolt that rings between the thresholds, then calms.
        let states = feed(&shake, [2.6, 1.7, 2.2, 1.6, 1.5, 1.0, 1.0], from: 0.03)
        XCTAssertEqual(states, [true, true, true, true, true, false, false], "held across the ring, released by the first low sample")
    }

    func testAPressLastsAtLeastTheMinimumHoldAndALastingHighNeverPressesAgain() {
        var shake = ShakeDetector()
        _ = shake.update(time: 0, acceleration: rest)
        XCTAssertTrue(shake.update(time: 0.01, acceleration: g(3)))
        XCTAssertTrue(shake.update(time: 0.02, acceleration: rest), "10 ms is shorter than the minimum hold")
        XCTAssertFalse(shake.update(time: 0.06, acceleration: rest))
        // High again within the dead time after a calm sample: not armed.
        XCTAssertFalse(shake.update(time: 0.1, acceleration: g(3)))
        // High for a long time after the dead time: still not armed without a calm sample.
        XCTAssertEqual(feed(&shake, Array(repeating: 1.6, count: 40), from: 0.115).filter { $0 }.count, 0)
        XCTAssertFalse(shake.isArmed)
        XCTAssertEqual(feed(&shake, [1.0, 2.4], from: 0.715), [false, true], "a calm sample arms the next jolt")
    }

    func testAGapReleasesAndDisarmsABackwardTimeDisarmsAndNothingIsCaughtUp() {
        var shake = ShakeDetector()
        _ = shake.update(time: 0, acceleration: rest)
        XCTAssertTrue(shake.update(time: 0.015, acceleration: g(2.5)))
        XCTAssertFalse(shake.update(time: 0.5, acceleration: g(2.5)), "a gap releases a held press")
        XCTAssertFalse(shake.update(time: 0.515, acceleration: g(2.5)), "and does not press again unarmed")
        _ = shake.update(time: 0.9, acceleration: rest)
        XCTAssertFalse(shake.isArmed, "the sample after a gap only disarms")
        _ = shake.update(time: 0.915, acceleration: rest)
        XCTAssertTrue(shake.isArmed)
        _ = shake.update(time: 0.8, acceleration: rest)
        XCTAssertFalse(shake.isArmed, "a backward time disarms")
        XCTAssertFalse(shake.update(time: 0.93, acceleration: g(2.5)))
        XCTAssertEqual(shake.update(time: 0.945, acceleration: (.nan, 0, 0)), false, "non-finite changes nothing")
    }

    func testTheOwnMotorBlocksAndDisarmsTheJolt() {
        var shake = ShakeDetector()
        _ = shake.update(time: 0, acceleration: rest)
        XCTAssertTrue(shake.isArmed)
        XCTAssertEqual(feed(&shake, [2.5, 1.0, 2.5], from: 0.015, feedback: true), [false, false, false], "vibration never presses")
        XCTAssertFalse(shake.isArmed)
        XCTAssertEqual(feed(&shake, [2.5, 1.0, 2.5], from: 0.1), [false, false, true], "after it a calm sample arms again")
    }

    func testResetReleasesAndDisarms() {
        var shake = ShakeDetector()
        _ = shake.update(time: 0, acceleration: rest)
        _ = shake.update(time: 0.015, acceleration: g(3))
        shake.reset()
        XCTAssertFalse(shake.isPressed || shake.isArmed)
        XCTAssertFalse(shake.update(time: 0.03, acceleration: g(3)))
    }

    /// The owner's DualSense probes of 18.11.2026 (tilting, up to 1.78 g):
    /// handling the pad never counts as a jolt.
    func testHandlingInTheOwnersRealProbesIsNoJolt() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("fixtures/controller-motion")
        for name in ["controller-probe-20261118-193644.csv", "controller-probe-20261118-201934.csv"] {
            let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            let rows = text.split(separator: "\n").filter { !$0.hasPrefix("#") && !$0.hasPrefix("t_s") }
                .map { $0.split(separator: ",").compactMap { Double($0) } }.filter { $0.count == 7 }
            XCTAssertGreaterThan(rows.count, 1_000, name)
            var shake = ShakeDetector(), presses = 0, was = false
            for row in rows {
                let now = shake.update(time: row[0], acceleration: (row[1], row[2], row[3]))
                if now && !was { presses += 1 }
                was = now
            }
            XCTAssertEqual(presses, 0, name)
        }
    }
}
