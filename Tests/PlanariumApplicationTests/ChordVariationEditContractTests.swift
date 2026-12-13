import XCTest
@testable import PlanariumApplication
import PlanariumControllerCore
import PlanariumDomain
import PlanariumMusicCore
import PlanariumRuntime

/// VARIATION V3c: a variation's targets are part of the edit contract. An edit
/// that would break a variation is refused with the variation named (never a
/// silent repair, never a silent pad); unrelated edits and the variation's own
/// removal stay free, and a copy of a target never becomes a target on its own.
@MainActor final class ChordVariationEditContractTests: XCTestCase {
    private func ack(_ f: RootFixture) {
        let done = expectation(description: "Runtime acknowledged")
        f.root.runtime.acknowledge { done.fulfill() }; wait(for: [done], timeout: 5)
    }

    func testEditsThatBreakAVariationAreRefusedAndNamed() throws {
        let f = try RootFixture(); try f.install()
        defer { var done = false; f.root.terminate { done = true }; let until = Date().addingTimeInterval(3); while !done, Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.001)) } }
        let model = f.root.document
        let strip = try XCTUnwrap(model.document.channels.first).id
        let c = ControllerLayer(name: "C", color: .blue, element: .dpadUp,
                                routing: .init(target: .audioUnitNote(channel: 0, stripID: strip),
                                               program: .chord(notes: [48, 52, 55], velocity: 90, transition: .holdUntilNext)),
                                chordContext: .init(root: 0, key: .init(tonic: 0, scale: .major)))
        let sus = ControllerLayer(name: "Lift", color: .orange, element: .l1,
                                  routing: .init(target: .chordVariation(kind: .sus4, targetLayers: [c.id]), program: .constant(1)))
        XCTAssertTrue(model.setControllerLayout(.init(layers: [sus, c])))
        ack(f)
        let valid = model.document

        // Deleting the target.
        XCTAssertFalse(model.applyControllerLayerEdit(.remove(c.id, in: model.document.controller), name: "Delete"))
        XCTAssertEqual(model.notice, "Rejected · Lift varies this chord · change or remove the variation first")
        XCTAssertEqual(model.document, valid)
        // Turning it into toggle, or into something that is no chord.
        XCTAssertFalse(model.setControllerLayout(model.document.controller.updating(c.id) {
            $0.routing.program = .chord(notes: [48, 52, 55], velocity: 90, transition: .toggle) }))
        XCTAssertFalse(model.setControllerLayout(model.document.controller.updating(c.id) {
            $0.routing.program = .singleNote(note: 48, velocity: 90, transition: .holdUntilNext) }))
        XCTAssertEqual(model.document, valid)
        // An arpeggiator on the target's strip: the strip edit is refused, the pad keeps playing.
        var arpeggiated = try XCTUnwrap(model.document.channels.first)
        arpeggiated.midiEffects.append(.init(arpeggiator: .init()))
        model.updateChannel(arpeggiated)
        XCTAssertEqual(model.notice, "Rejected · Lift varies a chord on this strip · an arpeggiator cannot play under it")
        XCTAssertEqual(model.document, valid, "the strip stays without an arpeggiator")

        // A copy of the target is accepted and is no target of its own.
        XCTAssertTrue(model.applyControllerLayerEdit(.duplicate(c.id, in: model.document.controller), name: "Duplicate"))
        let copy = try XCTUnwrap(model.document.controller.layers.first { $0.name == "C copy" })
        guard case let .chordVariation(_, targets) = try XCTUnwrap(model.document.controller.layers.first { $0.id == sus.id }).routing.target else {
            return XCTFail("the variation stays")
        }
        XCTAssertEqual(targets, [c.id], "a copy never joins the variation unasked")
        XCTAssertEqual(copy.chordContext, c.chordContext, "it keeps its harmonic meaning")
        // The variation itself can always go; undo brings it back with its targets.
        XCTAssertTrue(model.applyControllerLayerEdit(.remove(sus.id, in: model.document.controller), name: "Delete"))
        XCTAssertTrue(model.undo())
        XCTAssertEqual(model.document.controller.layers.first { $0.id == sus.id }?.routing.target, .chordVariation(kind: .sus4, targetLayers: [c.id]))
        // Without the variation, the chord is free again.
        XCTAssertTrue(model.applyControllerLayerEdit(.remove(sus.id, in: model.document.controller), name: "Delete"))
        XCTAssertTrue(model.applyControllerLayerEdit(.remove(c.id, in: model.document.controller), name: "Delete"))
    }
}
