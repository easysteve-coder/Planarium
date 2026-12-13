import XCTest
import PlanariumDomain
import PlanariumKit
@testable import Planarium

/// Owner 21.11.2026: notes and chords of a controller layer are set on a keyboard.
final class ControllerKeyboardEditingTests: XCTestCase {
    func testAClickMovesASingleNoteAndAClickOnItselfChangesNothing() {
        let note = SpatialValueProgram.singleNote(note: 60, velocity: 100, transition: .retrigger)
        XCTAssertEqual(ControllerAssignmentEditing.applyingKeyboard([60, 67], to: note),
                       .singleNote(note: 67, velocity: 100, transition: .retrigger))
        XCTAssertNil(ControllerAssignmentEditing.applyingKeyboard([], to: note), "deselecting the only note keeps it")
        XCTAssertNil(ControllerAssignmentEditing.applyingKeyboard([60], to: note))
    }

    func testAClickAddsOrRemovesAChordNoteAndTheLastNoteStays() {
        let chord = SpatialValueProgram.chord(notes: [60, 64, 67], velocity: 96, transition: .legato)
        XCTAssertEqual(ControllerAssignmentEditing.applyingKeyboard([60, 64, 67, 70], to: chord),
                       .chord(notes: [60, 64, 67, 70], velocity: 96, transition: .legato))
        XCTAssertEqual(ControllerAssignmentEditing.applyingKeyboard([60, 67], to: chord),
                       .chord(notes: [60, 67], velocity: 96, transition: .legato))
        XCTAssertNil(ControllerAssignmentEditing.applyingKeyboard([], to: .chord(notes: [60], velocity: 96, transition: .legato)))
        XCTAssertEqual(ControllerAssignmentEditing.applyingKeyboard([128, 60], to: chord),
                       .chord(notes: [60], velocity: 96, transition: .legato), "notes outside MIDI never enter")
    }

    func testVelocityIsClampedAndOtherProgramsAreUntouched() {
        XCTAssertEqual(ControllerAssignmentEditing.withVelocity(200, .singleNote(note: 60, velocity: 100, transition: .retrigger)),
                       .singleNote(note: 60, velocity: 127, transition: .retrigger))
        XCTAssertEqual(ControllerAssignmentEditing.withVelocity(0, .chord(notes: [60], velocity: 96, transition: .legato)),
                       .chord(notes: [60], velocity: 1, transition: .legato))
        XCTAssertNil(ControllerAssignmentEditing.withVelocity(100, .singleNote(note: 60, velocity: 100, transition: .retrigger)))
        XCTAssertNil(ControllerAssignmentEditing.applyingKeyboard([60], to: .constant(1)))
        XCTAssertNil(ControllerAssignmentEditing.keyboardNotes(of: .constant(1)))
    }

    /// Codex 21.11.2026: MIDI 0…11 are reachable; the keyboard opens at the lowest note's octave.
    func testTheKeyboardReachesMIDIZeroAndOpensAtTheLowestNote() {
        XCTAssertEqual(ControllerAssignmentEditing.keyboardOctave(showing: [0]), -1)
        XCTAssertEqual(ControllerAssignmentEditing.keyboardOctave(showing: [11]), -1)
        XCTAssertEqual(ControllerAssignmentEditing.keyboardOctave(showing: [12]), 0)
        XCTAssertEqual(ControllerAssignmentEditing.keyboardOctave(showing: [64, 60, 67]), 4)
        XCTAssertEqual(ControllerAssignmentEditing.keyboardOctave(showing: [127]), 9)
        let model = PianoKeyboardModel(octave: ControllerAssignmentEditing.keyboardOctave(showing: [5]), selectedNotes: [5], minimumOctave: -1)
        XCTAssertTrue(model.visibleNotes.contains(0) && model.visibleNotes.contains(5))
        XCTAssertEqual(ControllerAssignmentEditing.applyingKeyboard([5, 0], to: .singleNote(note: 5, velocity: 100, transition: .retrigger)),
                       .singleNote(note: 0, velocity: 100, transition: .retrigger))
    }
}
