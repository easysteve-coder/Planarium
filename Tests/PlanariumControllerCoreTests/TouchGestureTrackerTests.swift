import XCTest
@testable import PlanariumControllerCore

/// Gesture rules of E4 (concept §10.6, Codex review 18.11.2026).
final class TouchGestureTrackerTests: XCTestCase {
    private func p(_ x: Double, _ y: Double) -> ControllerPoint { .init(x: x, y: y) }

    // MARK: Swipe

    func testAQuickStraightStrokeIsOneSwipeHeldUntilLift() {
        var t = TouchGestureTracker()
        t.update(primary: p(-0.6, 0.1), secondary: nil, time: 0)
        XCTAssertEqual(t.pressed, [])
        t.update(primary: p(0.0, 0.12), secondary: nil, time: 0.1)
        XCTAssertEqual(t.pressed, [.swipeRight])
        t.update(primary: p(-0.5, 0.12), secondary: nil, time: 0.2)
        XCTAssertEqual(t.pressed, [.swipeRight], "exactly one edge per contact: going back is no new swipe")
        t.update(primary: nil, secondary: nil, time: 0.3)
        XCTAssertEqual(t.pressed, [], "released with the finger")
    }

    func testAllFourDirectionsWithYUp() {
        func swipe(_ from: ControllerPoint, _ to: ControllerPoint) -> Set<ControllerElement> {
            var t = TouchGestureTracker()
            t.update(primary: from, secondary: nil, time: 0)
            t.update(primary: to, secondary: nil, time: 0.1)
            return t.pressed
        }
        XCTAssertEqual(swipe(p(0.5, 0.1), p(-0.1, 0.1)), [.swipeLeft])
        XCTAssertEqual(swipe(p(0.1, -0.5), p(0.1, 0.2)), [.swipeUp])
        XCTAssertEqual(swipe(p(0.1, 0.5), p(0.1, -0.2)), [.swipeDown])
    }

    func testTooSlowTooShortOrDiagonalIsNoSwipe() {
        var slow = TouchGestureTracker()
        slow.update(primary: p(-0.6, 0.1), secondary: nil, time: 0)
        slow.update(primary: p(0.2, 0.1), secondary: nil, time: 0.5)
        XCTAssertEqual(slow.pressed, [], "past the 0.35 s window")
        var short = TouchGestureTracker()
        short.update(primary: p(-0.2, 0.1), secondary: nil, time: 0)
        short.update(primary: p(0.2, 0.1), secondary: nil, time: 0.1)
        XCTAssertEqual(short.pressed, [], "less than a quarter of the pad")
        var diagonal = TouchGestureTracker()
        diagonal.update(primary: p(-0.5, -0.5), secondary: nil, time: 0)
        diagonal.update(primary: p(0.3, 0.6), secondary: nil, time: 0.1)
        XCTAssertEqual(diagonal.pressed, [], "no clear main direction")
    }

    /// Codex: (0.8, 0.6) → (0, 0.6) → (0, 0) must not swipe. The contact rule keeps
    /// the last confirmed point; this replays the source path end to end.
    func testAHalfLiftIsNoSwipeInBothAxisOrders() {
        for half in [(0.0, 0.6), (0.8, 0.0)] {
            var finger = TouchContact(), t = TouchGestureTracker()
            for (i, sample) in [(0.8, 0.6), half, (0.0, 0.0)].enumerated() {
                t.update(primary: finger.update(x: sample.0, y: sample.1), secondary: nil, time: Double(i) * 0.01)
                XCTAssertEqual(t.pressed, [], "sample \(i) of \(half)")
            }
        }
    }

    func testASecondFingerCancelsAndReleasesTheSwipeAndTheContactNeverSwipesAgain() {
        var t = TouchGestureTracker()
        t.update(primary: p(-0.6, 0.1), secondary: nil, time: 0)
        t.update(primary: p(0.0, 0.1), secondary: nil, time: 0.05)
        XCTAssertEqual(t.pressed, [.swipeRight])
        t.update(primary: p(0.0, 0.1), secondary: p(0.5, -0.5), time: 0.1)
        XCTAssertEqual(t.pressed, [], "the second finger releases the pressed swipe")
        t.update(primary: p(0.0, 0.1), secondary: nil, time: 0.15)
        t.update(primary: p(-0.7, 0.1), secondary: nil, time: 0.2)
        XCTAssertEqual(t.pressed, [], "1 → 2 → 1: the same contact does not swipe again")
        t.update(primary: nil, secondary: nil, time: 0.3)
        t.update(primary: p(-0.6, 0.1), secondary: nil, time: 0.4)
        t.update(primary: p(0.0, 0.1), secondary: nil, time: 0.5)
        XCTAssertEqual(t.pressed, [.swipeRight], "a new contact swipes again")
    }

    // MARK: Pair

    func testSpreadStartsAtTheLandingDistanceAndClosingInStaysZero() {
        var t = TouchGestureTracker()
        t.update(primary: p(-0.2, 0), secondary: nil, time: 0)
        t.update(primary: p(-0.2, 0.01), secondary: p(0.2, 0.01), time: 0.1)
        XCTAssertEqual(t.values[.touchpadSpread], 0, "landing is the baseline, no edge")
        t.update(primary: p(-0.35, 0.01), secondary: p(0.35, 0.01), time: 0.2)
        XCTAssertEqual(t.values[.touchpadSpread] ?? -1, 0.5, accuracy: 1e-9, "0.3 wider of a 0.6 range")
        t.update(primary: p(-0.1, 0.01), secondary: p(0.1, 0.01), time: 0.3)
        XCTAssertEqual(t.values[.touchpadSpread], 0)
        t.update(primary: p(-0.1, 0.01), secondary: nil, time: 0.4)
        XCTAssertEqual(t.values, [:], "a lifted finger ends the pair")
    }

    func testTwistIntegratesAcrossPlusMinus180WithoutAJump() {
        var t = TouchGestureTracker()
        // Line pointing left (angle ±180°), turning on clockwise and counter-clockwise across the seam.
        func line(_ degrees: Double) -> (ControllerPoint, ControllerPoint) {
            let r = degrees * .pi / 180, d = 0.4
            return (p(0, 0.1), p(cos(r) * d, 0.1 + sin(r) * d / TouchGestureTracker.aspect))
        }
        var time = 0.0
        for degrees in stride(from: 170.0, through: 230.0, by: 10) {
            let (a, b) = line(degrees); t.update(primary: a, secondary: b, time: time); time += 0.01
        }
        XCTAssertEqual(t.values[.touchpadTwistLeft] ?? -1, 60.0 / 90, accuracy: 1e-6, "60° counter-clockwise across the seam")
        XCTAssertEqual(t.values[.touchpadTwistRight], 0)
        for degrees in stride(from: 220.0, through: 80.0, by: -10) {
            let (a, b) = line(degrees); t.update(primary: a, secondary: b, time: time); time += 0.01
        }
        XCTAssertEqual(t.values[.touchpadTwistRight] ?? -1, 90.0 / 90, accuracy: 1e-6, "back 150°: 90° clockwise of the landing")
    }

    func testBelowMinimumDistanceNoAngleAndSeparatingAgainDoesNotJump() {
        var t = TouchGestureTracker()
        t.update(primary: p(-0.2, 0.1), secondary: p(0.2, 0.1), time: 0)
        t.update(primary: p(-0.02, 0.1), secondary: p(0.02, 0.1), time: 0.1)
        t.update(primary: p(0.02, 0.12), secondary: p(-0.02, 0.08), time: 0.2) // crossing over: angle meaningless
        t.update(primary: p(0.2, 0.1), secondary: p(-0.2, 0.1), time: 0.3)     // separated, line reversed
        XCTAssertEqual(t.values[.touchpadTwistLeft], 0)
        XCTAssertEqual(t.values[.touchpadTwistRight], 0, "re-referenced on separation: no 180° jump")
    }

    // MARK: Suppression

    func testContactsAtAPanicPlayNothingUntilLifted() {
        var t = TouchGestureTracker()
        t.update(primary: p(-0.2, 0.1), secondary: p(0.2, 0.1), time: 0)
        t.update(primary: p(-0.4, 0.1), secondary: p(0.4, 0.1), time: 0.1)
        XCTAssertGreaterThan(t.values[.touchpadSpread] ?? 0, 0)
        t.suppressUntilLift()
        XCTAssertEqual(t.values, [:])
        t.update(primary: p(-0.7, 0.1), secondary: p(0.7, 0.1), time: 0.2)
        XCTAssertEqual(t.values, [:], "the same pair moving on stays silent")
        t.update(primary: p(-0.7, 0.1), secondary: nil, time: 0.3)
        t.update(primary: p(-0.7, 0.1), secondary: p(0.0, 0.1), time: 0.4)
        XCTAssertEqual(t.values[.touchpadSpread], 0, "a new second finger is a new pair with a new baseline")
    }

    func testAPrimaryHeldAtAPanicDoesNotSwipe() {
        var t = TouchGestureTracker()
        t.update(primary: p(-0.6, 0.1), secondary: nil, time: 0)
        t.suppressUntilLift()
        t.update(primary: p(0.1, 0.1), secondary: nil, time: 0.1)
        XCTAssertEqual(t.pressed, [])
        t.update(primary: nil, secondary: nil, time: 0.2)
        t.update(primary: p(-0.6, 0.1), secondary: nil, time: 0.3)
        t.update(primary: p(0.1, 0.1), secondary: nil, time: 0.4)
        XCTAssertEqual(t.pressed, [.swipeRight])
    }
}
