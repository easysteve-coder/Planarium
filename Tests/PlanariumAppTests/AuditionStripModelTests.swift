import XCTest
import PlanariumApplication
import PlanariumDomain
@testable import Planarium

/// R4a: the audition reservation is local (no undo, no document change),
/// survives edits, and ends with its strip.
@MainActor final class AuditionStripModelTests: XCTestCase {
    func testTheReservationIsLocalFollowsEditsAndEndsWithItsStrip() throws {
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document
        try model.addChannel()
        let strip = try XCTUnwrap(model.document.channels.last?.id)
        let document = model.document, undo = model.canUndo
        model.setAuditionStrip(strip)
        XCTAssertEqual(model.auditionStrip, strip)
        XCTAssertEqual(model.compiledInstrument.reservedStrips, [strip])
        XCTAssertEqual(model.document, document, "the document is untouched")
        XCTAssertEqual(model.canUndo, undo, "no undo step")
        model.setAuditionStrip(UUID())
        XCTAssertEqual(model.auditionStrip, strip, "an unknown strip is refused")
        // An ordinary edit keeps the reservation in the new plan.
        var edited = model.document; edited.beatsPerMinute += 1
        try model.applyPresetDocument(edited)
        XCTAssertEqual(model.compiledInstrument.reservedStrips, model.auditionStrip.map { [$0] } ?? [])
        // A document without the strip ends it.
        var without = model.document; without.channels.removeAll { $0.id == strip }
        try model.applyPresetDocument(without)
        XCTAssertNil(model.auditionStrip)
        XCTAssertEqual(model.compiledInstrument.reservedStrips, [])
        model.setAuditionStrip(nil)
        XCTAssertNil(model.auditionStrip)
    }
}
