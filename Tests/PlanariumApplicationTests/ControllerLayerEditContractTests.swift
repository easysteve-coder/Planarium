import XCTest
@testable import PlanariumApplication
import PlanariumControllerCore
import PlanariumDomain
import PlanariumMusicCore
import PlanariumRuntime

/// K-EDIT contract through the production composition: every layer-list
/// operation keeps authored base, stored scene and running (Q) membership
/// apart and consistent, also across undo/redo. Checked on MIDI bytes.
@MainActor final class ControllerLayerEditContractTests: XCTestCase {
    private let pad = UUID(uuidString: "E2B00000-0000-0000-0000-0000000000E0")!

    private struct Stage {
        let f: RootFixture
        let swell: ControllerLayer
        let start: SpatialScene, play: SpatialScene
        var sequence: UInt64 = 1
    }

    /// One trigger layer "Swell" (note 70) on R2; scene "Play" runs.
    /// `baseActive`: its authored bit; `inScene`: its running membership.
    private func stage(baseActive: Bool, inScene: Bool) throws -> Stage {
        let f = try RootFixture(); try f.install()
        var swell = ControllerLayer(name: "Swell", color: .purple, element: .r2,
                                   routing: .init(target: .midiNote(channel: 4), program: .singleNote(note: 70, velocity: 90, transition: .retrigger)))
        swell.isActive = baseActive
        let spatial = Set(f.root.document.document.spatial.layers.map(\.id))
        let start = SpatialScene(name: "Start", activeLayerIDs: spatial)
        // A base-active layer muted in the scene is the temporary scene mute
        // (stored scene still holds it); a base-inactive one is woken by the scene.
        let play = SpatialScene(name: "Play", activeLayerIDs: spatial, activeControllerLayerIDs: [swell.id])
        try f.root.document.edit { doc in
            doc.controller = .init(layers: [swell]); doc.scenes = [start, play]; doc.currentSceneID = start.id
        }
        ack(f)
        f.root.document.selectScene(play.id); ack(f)
        wait { f.root.document.document.currentSceneID == play.id }
        if !inScene { f.root.runtime.setPadSceneActivity(swell.id, active: false); ack(f) }
        var s = Stage(f: f, swell: swell, start: start, play: play)
        f.root.runtime.controller(.connected(session: pad, name: "DualSense"))
        trigger(&s, 0)
        return s
    }
    private func trigger(_ s: inout Stage, _ value: Double) {
        s.f.root.runtime.controller(.state(session: pad, sequence: s.sequence, time: 0, .init(values: [.r2: value])))
        s.sequence += 1; ack(s.f)
    }
    /// Pulls the trigger through and back; which notes struck.
    private func pull(_ s: inout Stage) -> Set<UInt8> {
        let mark = s.f.midi.sends.map(\.sent.count)
        trigger(&s, 0.9); trigger(&s, 0)
        return Set(zip(s.f.midi.sends, mark).flatMap { send, from in send.sent[from...].filter { $0.count == 3 && $0[0] == 0x94 }.map { $0[1] } })
    }
    private func finish(_ s: Stage) { var done = false; s.f.root.terminate { done = true }; wait { done } }

    func testADuplicatePlaysExactlyWhenItsOriginalDoesAlsoAfterRedo() throws {
        for (baseActive, inScene) in [(false, true), (true, false), (true, true)] {
            var s = try stage(baseActive: baseActive, inScene: inScene); defer { finish(s) }
            let label = "base \(baseActive) scene \(inScene)"
            let copyID = UUID()
            let doc = s.f.root.document
            XCTAssertTrue(doc.applyControllerLayerEdit(.duplicate(s.swell.id, in: doc.document.controller, as: copyID), name: "Duplicate")); ack(s.f)
            // The copy gets its own note (a field change keeps membership).
            XCTAssertTrue(doc.setControllerLayout(doc.document.controller.updating(copyID) {
                $0.routing.program = .singleNote(note: 71, velocity: 90, transition: .retrigger) })); ack(s.f)
            XCTAssertEqual(doc.document.scenes[1].activeControllerLayerIDs?.contains(copyID), true, "the copy joins the stored scene · \(label)")
            XCTAssertEqual(pull(&s), inScene ? [70, 71] : [], label)
            XCTAssertTrue(doc.undo()); ack(s.f); XCTAssertTrue(doc.undo()); ack(s.f)
            XCTAssertEqual(pull(&s), inScene ? [70] : [], "undo removes the copy · \(label)")
            XCTAssertTrue(doc.redo()); ack(s.f); XCTAssertTrue(doc.redo()); ack(s.f)
            XCTAssertEqual(pull(&s), inScene ? [70, 71] : [], "redo · \(label)")
        }
    }

    func testUndoingADeleteBringsBackItsMembershipInThisSceneOnly() throws {
        for (baseActive, inScene) in [(false, true), (true, false)] {
            var s = try stage(baseActive: baseActive, inScene: inScene); defer { finish(s) }
            let label = "base \(baseActive) scene \(inScene)"
            let doc = s.f.root.document
            XCTAssertTrue(doc.applyControllerLayerEdit(.remove(s.swell.id, in: doc.document.controller), name: "Delete")); ack(s.f)
            XCTAssertEqual(doc.document.scenes[1].activeControllerLayerIDs, [], "the deleted layer leaves the stored scene")
            XCTAssertEqual(pull(&s), [])
            XCTAssertTrue(doc.undo()); ack(s.f)
            XCTAssertEqual(doc.document.scenes[1].activeControllerLayerIDs, [s.swell.id], "undo restores the stored scene")
            XCTAssertEqual(pull(&s), inScene ? [70] : [], "undo in the same scene: as it played · \(label)")
            // Another scene context in between: the old membership is not restored.
            XCTAssertTrue(doc.redo()); ack(s.f)
            doc.selectScene(s.start.id); ack(s.f); doc.selectScene(s.play.id); ack(s.f)
            wait { doc.document.currentSceneID == s.play.id }
            XCTAssertTrue(doc.undo()); ack(s.f)
            XCTAssertEqual(pull(&s), baseActive ? [70] : [], "after a scene switch: as authored · \(label)")
            doc.selectScene(s.start.id); ack(s.f); doc.selectScene(s.play.id); ack(s.f)
            wait { doc.document.currentSceneID == s.play.id }
            XCTAssertEqual(pull(&s), [70], "recalling the scene plays its stored layer · \(label)")
            // Codex K-EDIT A: a scene without a pad part also ends the old context.
            if !inScene { s.f.root.runtime.setPadSceneActivity(s.swell.id, active: false); ack(s.f) }
            XCTAssertEqual(pull(&s), inScene ? [70] : [], "the scene state before deleting again · \(label)")
            XCTAssertTrue(doc.redo()); ack(s.f)  // delete again in this scene
            doc.selectScene(s.start.id); ack(s.f)
            wait { doc.document.currentSceneID == s.start.id }
            XCTAssertTrue(doc.undo()); ack(s.f)
            XCTAssertEqual(pull(&s), baseActive ? [70] : [], "after a legacy scene only: as authored · \(label)")
        }
    }

    func testEditsUnderAHeldTriggerNeverStrike() throws {
        var s = try stage(baseActive: true, inScene: true); defer { finish(s) }
        let doc = s.f.root.document
        trigger(&s, 0.9)
        let mark = s.f.midi.sends.map(\.sent.count)
        let copyID = UUID()
        XCTAssertTrue(doc.applyControllerLayerEdit(.duplicate(s.swell.id, in: doc.document.controller, as: copyID), name: "Duplicate")); ack(s.f)
        XCTAssertTrue(doc.applyControllerLayerEdit(.move(copyID, by: -1, in: doc.document.controller), name: "Move")); ack(s.f)
        XCTAssertTrue(doc.undo()); ack(s.f); XCTAssertTrue(doc.undo()); ack(s.f); XCTAssertTrue(doc.redo()); ack(s.f)
        let since = zip(s.f.midi.sends, mark).flatMap { send, from in send.sent[from...] }
        XCTAssertFalse(since.contains { $0.count == 3 && $0[0] == 0x94 }, "no edit strikes under a held trigger")
        trigger(&s, 0)
        XCTAssertEqual(pull(&s), [70], "a fresh pull plays original and copy (same note)")
    }

    /// Picture and sound are independent: with Main blocked (drawing, layout),
    /// a controller report still reaches Q and sounds, and its release ends it.
    func testBlockedMainCannotDelayAControllerNoteOrItsRelease() throws {
        var s = try stage(baseActive: true, inScene: true); defer { finish(s) }
        let mark = s.f.midi.sends.map(\.sent.count)
        let runtime = s.f.root.runtime, pad = pad, sequence = s.sequence
        // Sent from the controller's own queue, as GameControllerSource does.
        DispatchQueue.global(qos: .userInteractive).async {
            runtime.controller(.state(session: pad, sequence: sequence, time: 0, .init(values: [.r2: 0.9])))
            runtime.controller(.state(session: pad, sequence: sequence + 1, time: 0, .init(values: [.r2: 0])))
        }
        s.sequence += 2
        Thread.sleep(forTimeInterval: 0.1)  // Main stays blocked: no run loop, no drawing
        let since = zip(s.f.midi.sends, mark).flatMap { send, from in send.sent[from...] }
        XCTAssertTrue(since.contains([0x94, 70, 90]), "the note sounds while Main is blocked")
        XCTAssertTrue(since.contains { $0.count == 3 && $0[0] == 0x84 && $0[1] == 70 }, "and its release ends it")
    }

    private func ack(_ f: RootFixture) {
        let done = expectation(description: "Runtime acknowledged")
        f.root.runtime.acknowledge { done.fulfill() }; wait(for: [done], timeout: 5)
    }
    private func wait(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        let until = Date().addingTimeInterval(3)
        while !predicate(), Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.001)) }
        XCTAssertTrue(predicate(), file: file, line: line)
    }
}
