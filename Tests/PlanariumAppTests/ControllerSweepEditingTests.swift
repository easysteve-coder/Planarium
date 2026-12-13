import XCTest
import PlanariumMusicCore
import PlanariumControllerCore
@testable import Planarium

/// STICKFLÄCHE S1a: a continuous control's message, direction and curve in the card.
final class ControllerSweepEditingTests: XCTestCase {
    private let strip = UUID()
    private func cc(_ program: SpatialValueProgram = .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .easeIn)) -> SpatialRouting {
        .init(target: .audioUnitCC(channel: 2, controller: 74, stripID: strip), program: program)
    }

    func testSwitchingMessagesKeepsChannelStripAndControllerNumber() throws {
        let bend = try XCTUnwrap(ControllerAssignmentEditing.setting(.pitchBend, on: cc(), element: .leftStick))
        XCTAssertEqual(bend.target, .audioUnitPitchBend(channel: 2, stripID: strip))
        XCTAssertEqual(bend.program, .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear), "a stick's bend rests unbent")
        let back = try XCTUnwrap(ControllerAssignmentEditing.setting(.cc, on: bend, element: .leftStick))
        XCTAssertEqual(back.target, .audioUnitCC(channel: 2, controller: 74, stripID: strip))
        // Codex S1a: CC 11 → pitch bend → CC comes back as CC 74 (a bend stores no number).
        let eleven = SpatialRouting(target: .midiCC(channel: 0, controller: 11), program: cc().program)
        let viaBend = try XCTUnwrap(ControllerAssignmentEditing.setting(.cc, on: XCTUnwrap(ControllerAssignmentEditing.setting(.pitchBend, on: eleven, element: .r2)), element: .r2))
        XCTAssertEqual(viaBend.target, .midiCC(channel: 0, controller: 74))
        let kept = try XCTUnwrap(ControllerAssignmentEditing.setting(.pressure, on: eleven, element: .r2))
        XCTAssertEqual(kept.target, .midiChannelPressure(channel: 0))
        let pressure = try XCTUnwrap(ControllerAssignmentEditing.setting(.pressure, on: .init(target: .midiCC(channel: 5, controller: 1), program: cc().program), element: .r2))
        XCTAssertEqual(pressure.target, .midiChannelPressure(channel: 5))
        XCTAssertNil(ControllerAssignmentEditing.setting(.cc, on: cc(), element: .leftStick), "same message: no change")
        XCTAssertNil(ControllerAssignmentEditing.setting(.cc, on: .init(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 100, transition: .retrigger)), element: .cross))
    }

    func testATriggersPitchBendRestsUnbent() throws {
        let bend = try XCTUnwrap(ControllerAssignmentEditing.setting(.pitchBend, on: cc(), element: .r2))
        XCTAssertEqual(bend.program, .continuous(minimum: 0.5, maximum: 1, directionDegrees: 0, curve: .easeIn))
    }

    /// The bug S1a found: another output turned a pitch bend into a note.
    func testAnotherOutputKeepsPitchBendAndAftertouch() {
        XCTAssertEqual(ControllerAssignmentEditing.retarget(.midiPitchBend(channel: 1), to: .audioUnit(stripID: strip, channel: 3)),
                       .audioUnitPitchBend(channel: 3, stripID: strip))
        XCTAssertEqual(ControllerAssignmentEditing.retarget(.audioUnitChannelPressure(channel: 0, stripID: strip), to: .midi(channel: 9)),
                       .midiChannelPressure(channel: 9))
        XCTAssertEqual(ControllerAssignmentEditing.retarget(.midiCC(channel: 0, controller: 11), to: .midi(channel: 4)), .midiCC(channel: 4, controller: 11))
        XCTAssertEqual(ControllerAssignmentEditing.retarget(.midiNote(channel: 0), to: .midi(channel: 4)), .midiNote(channel: 4))
    }

    func testTheDialPointsLikeThePadReadsTheStick() {
        XCTAssertEqual(ControllerAssignmentEditing.directionDegrees(dx: 10, dy: 0), 0)
        XCTAssertEqual(ControllerAssignmentEditing.directionDegrees(dx: 0, dy: 10), 90, "up")
        XCTAssertEqual(ControllerAssignmentEditing.directionDegrees(dx: -10, dy: 0), 180)
        XCTAssertEqual(ControllerAssignmentEditing.directionDegrees(dx: 0, dy: -10), 270, "down")
        XCTAssertEqual(ControllerAssignmentEditing.directionDegrees(dx: 10, dy: 10.6), 45, "5° steps")
        XCTAssertNil(ControllerAssignmentEditing.directionDegrees(dx: 1, dy: 1), "the centre sets nothing")
        XCTAssertEqual(ControllerAssignmentEditing.settingDirection(270, cc().program), .continuous(minimum: 0, maximum: 1, directionDegrees: 270, curve: .easeIn))
        XCTAssertEqual(ControllerAssignmentEditing.settingCurve(.easeOut, cc().program), .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .easeOut))
    }

    /// S1b: span changes keep a CC's range; a pitch bend stays neutral at rest;
    /// every other edit keeps the span.
    func testSpanChangesKeepTheRangeAndAPitchBendNeutral() {
        let filter = cc(.continuous(minimum: 0.1, maximum: 0.8, directionDegrees: 90, curve: .easeIn))
        XCTAssertEqual(ControllerAssignmentEditing.settingSpan(.halfAxis, filter),
                       .continuous(minimum: 0.1, maximum: 0.8, directionDegrees: 90, curve: .easeIn, span: .halfAxis))
        let bend = SpatialRouting(target: .midiPitchBend(channel: 0), program: .continuous(minimum: 0, maximum: 1, directionDegrees: 90, curve: .linear))
        XCTAssertEqual(ControllerAssignmentEditing.settingSpan(.halfAxis, bend),
                       .continuous(minimum: 0.5, maximum: 1, directionDegrees: 90, curve: .linear, span: .halfAxis), "rest = neutral middle")
        let half = SpatialRouting(target: .midiPitchBend(channel: 0), program: .continuous(minimum: 0.5, maximum: 1, directionDegrees: 90, curve: .linear, span: .halfAxis))
        XCTAssertEqual(ControllerAssignmentEditing.settingSpan(nil, half), .continuous(minimum: 0, maximum: 1, directionDegrees: 90, curve: .linear))
        let radial = SpatialValueProgram.continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear, span: .radial)
        XCTAssertEqual(ControllerAssignmentEditing.settingCurve(.easeOut, radial), .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .easeOut, span: .radial))
        XCTAssertEqual(ControllerAssignmentEditing.settingDirection(180, radial), .continuous(minimum: 0, maximum: 1, directionDegrees: 180, curve: .linear, span: .radial))
        XCTAssertEqual(ControllerFeelEditing.settingRange(radial, high: 64), .continuous(minimum: 0, maximum: 64.0 / 127, directionDegrees: 0, curve: .linear, span: .radial))
        XCTAssertEqual(ControllerAssignmentEditing.setting(.pitchBend, on: SpatialRouting(target: .midiCC(channel: 0, controller: 74), program: radial), element: .leftStick)?.program,
                       .continuous(minimum: 0.5, maximum: 1, directionDegrees: 0, curve: .linear, span: .radial))
    }

    func testAStickPitchBendOffersOnlyTheLinearCurve() {
        let bend = SpatialRoutingTarget.midiPitchBend(channel: 0)
        XCTAssertEqual(SpatialValueCurve.allCases.filter { ControllerAssignmentEditing.offersCurve($0, target: bend, element: .leftStick) }, [.linear])
        XCTAssertEqual(SpatialValueCurve.allCases.filter { ControllerAssignmentEditing.offersCurve($0, target: bend, element: .r2) }.count, 3)
        XCTAssertEqual(SpatialValueCurve.allCases.filter { ControllerAssignmentEditing.offersCurve($0, target: .midiCC(channel: 0, controller: 74), element: .leftStick) }.count, 3)
    }
}
