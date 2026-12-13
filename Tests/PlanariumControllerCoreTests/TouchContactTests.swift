import XCTest
@testable import PlanariumControllerCore

/// Rows follow the device probe of 18.11.2026: axes arrive one by one.
final class TouchContactTests: XCTestCase {
    func testTouchBeginsOnlyOnceBothAxesLeftZero() {
        var finger = TouchContact()
        XCTAssertNil(finger.update(x: -0.86243, y: 0), "only x is new: no contact at y = 0 yet")
        XCTAssertEqual(finger.update(x: -0.86243, y: -0.89620), ControllerPoint(x: -0.86243, y: -0.89620))
    }

    /// Codex 18.11.: (0.8, 0.6) → (0, 0.6) → (0, 0) is a lift, never a move to the left.
    func testAHalfLiftKeepsTheLastConfirmedPointInBothAxisOrders() {
        var finger = TouchContact()
        finger.update(x: 0.8, y: 0.6)
        XCTAssertEqual(finger.update(x: 0, y: 0.6), ControllerPoint(x: 0.8, y: 0.6))
        XCTAssertNil(finger.update(x: 0, y: 0))
        finger.update(x: 0.8, y: 0.6)
        XCTAssertEqual(finger.update(x: 0.8, y: 0), ControllerPoint(x: 0.8, y: 0.6))
        XCTAssertNil(finger.update(x: 0, y: 0))
    }

    func testCrossingACenterLineMovesOnWithTheNextSample() {
        var finger = TouchContact()
        finger.update(x: 0.05, y: 0.4)
        XCTAssertEqual(finger.update(x: 0, y: 0.4), ControllerPoint(x: 0.05, y: 0.4), "on the line: unconfirmed")
        XCTAssertEqual(finger.update(x: -0.05, y: 0.4), ControllerPoint(x: -0.05, y: 0.4))
        XCTAssertNil(TouchContact().point)
    }

    func testNonFiniteValuesNeverInventAContact() {
        var finger = TouchContact()
        XCTAssertNil(finger.update(x: .nan, y: 0.5))
        XCTAssertNil(finger.update(x: .infinity, y: .nan))
    }
}
