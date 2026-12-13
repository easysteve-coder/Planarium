import XCTest
@testable import Planarium

/// Owner 22.11.2026: the BPM display has no text cursor; drag and arrows change it.
final class TempoValueControlTests: XCTestCase {
    func testDragArrowsAndLimits() {
        XCTAssertEqual(TempoEditing.dragged(from: 120, dy: -40, fine: false), 130, "40 points up: +10")
        XCTAssertEqual(TempoEditing.dragged(from: 120, dy: 12, fine: false), 117, "down slows")
        XCTAssertEqual(TempoEditing.dragged(from: 120, dy: -3, fine: false), 120, "less than a step: unchanged")
        XCTAssertEqual(TempoEditing.dragged(from: 120, dy: -8, fine: true), 120.2, accuracy: 1e-9, "Shift: tenths")
        XCTAssertEqual(TempoEditing.dragged(from: 298, dy: -400, fine: false), 300)
        XCTAssertEqual(TempoEditing.dragged(from: 31, dy: 400, fine: false), 30)
        XCTAssertEqual(TempoEditing.stepped(120.4, by: 1), 121)
        XCTAssertEqual(TempoEditing.stepped(30, by: -1), 30)
        XCTAssertEqual(TempoEditing.text(120), "120")
        XCTAssertEqual(TempoEditing.text(120.5), "120.5")
    }

    /// Codex: Shift pressed mid-drag continues from 130, never jumps back to ~121.
    func testShiftDuringADragContinuesFromTheTempoReached() {
        var drag = TempoEditing.Drag(value: 120, translation: 0, fine: false)
        let coarse = drag.update(translation: -40, fine: false, current: 120)
        XCTAssertEqual(coarse, 130)
        XCTAssertEqual(drag.update(translation: -40, fine: true, current: coarse), 130, "pressing Shift: no jump")
        XCTAssertEqual(drag.update(translation: -48, fine: true, current: coarse), 130.2, accuracy: 1e-9, "then tenths")
        XCTAssertEqual(drag.update(translation: -48, fine: false, current: 130.2), 130, "releasing Shift: whole BPM from the tempo reached")
        XCTAssertEqual(drag.update(translation: -56, fine: false, current: 130), 132)
    }
}
