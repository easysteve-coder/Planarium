import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerInput

/// G3b device side (Codex E): the pulse ends on the device by itself, never
/// starts late or on another pad, and the layer vibration stays beneath it.
final class ControllerPulseStateTests: XCTestCase {
    private let pad = UUID(), other = UUID()

    func testAPulseStartsOnlyOnItsPadWhileTimeIsLeftAndEndsByItsOwnTimer() {
        var state = ControllerPulseState()
        XCTAssertNil(state.apply(session: pad, strength: 0.8, color: nil, until: 10.06, current: pad, now: 10.058), "too little left: none")
        XCTAssertNil(state.apply(session: pad, strength: 0.8, color: nil, until: 10.06, current: pad, now: 10.2), "expired on the device queue")
        XCTAssertFalse(state.isActive)
        let rest = state.apply(session: pad, strength: 0.8, color: .purple, until: 10.06, current: pad, now: 10.01)
        XCTAssertEqual(rest ?? 0, 0.05, accuracy: 1e-9)
        XCTAssertEqual(state.motor(base: 0.3), 0.8, "the stronger of layer and pulse")
        XCTAssertEqual(state.motor(base: 0.9), 0.9)
        let token = state.token
        XCTAssertNil(state.apply(session: other, strength: 1, color: .green, until: 10.06, current: pad, now: 10.02))
        XCTAssertEqual(state.color, .purple, "a foreign pad's pulse leaves this one alone")
        XCTAssertTrue(state.expire(token), "its own timer ends it without any end message")
        XCTAssertEqual(state.motor(base: 0.3), 0.3, "back to the layer vibration")
        XCTAssertNil(state.color)
    }

    func testAnEndAlwaysAppliesAndAnOldTimerDoesNotEndANewPulse() {
        var state = ControllerPulseState()
        _ = state.apply(session: pad, strength: 1, color: nil, until: 10.06, current: pad, now: 10)
        let old = state.token
        _ = state.apply(session: pad, strength: 0.6, color: nil, until: 10.56, current: pad, now: 10.5)
        XCTAssertFalse(state.expire(old), "the first pulse's timer is void")
        XCTAssertEqual(state.strength, 0.6)
        _ = state.apply(session: nil, strength: 0, color: nil, until: 0, current: pad, now: 10.51)
        XCTAssertFalse(state.isActive, "an end needs no session")
    }
}
