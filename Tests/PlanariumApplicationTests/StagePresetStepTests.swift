import XCTest
import Foundation
import PlanariumDomain
import PlanariumPresets
@testable import PlanariumApplication

/// 2e-2: the stage's preset step loads the neighbour in the shown menu on the
/// menu's own path, never opens a dialog, never saves or discards.
@MainActor final class StagePresetStepTests: XCTestCase {
    func testStepsLoadNeighboursAndRefuseUnsavedChangesWithoutADialog() throws {
        let f = try RootFixture()
        defer { var done = false; f.root.terminate { done = true }; let end = Date().addingTimeInterval(5); while !done && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stage-step-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let presets = PresetControlModel(store: PresetFileStore(directory: directory), documentOwner: f.root.document, factoryPresets: .empty)
        for (name, bpm) in [("A", 100.0), ("B", 110.0), ("C", 120.0)] {
            try f.root.document.edit { $0.beatsPerMinute = bpm }
            presets.draftName = name
            XCTAssertTrue(presets.save(), name)
        }
        XCTAssertEqual(PresetControlModel.stepOrder(presets.menuSections), ["A", "B", "C"])
        XCTAssertNotNil(presets.load("C"), presets.notice ?? "")
        XCTAssertEqual(presets.lastLoadedName, "C")
        XCTAssertFalse(presets.step(.next), "no wrap at the end")
        XCTAssertEqual(presets.notice, "Preset step ignored: this is the last preset.")
        XCTAssertTrue(presets.step(.previous))
        XCTAssertEqual(presets.lastLoadedName, "B")
        XCTAssertEqual(f.root.document.document.beatsPerMinute, 110)

        try f.root.document.edit { $0.beatsPerMinute = 133 }
        XCTAssertTrue(presets.isDirty)
        XCTAssertFalse(presets.step(.next))
        XCTAssertEqual(presets.notice, "Preset step ignored: unsaved changes (Tempo changed).")
        XCTAssertNil(presets.pendingLoadName, "no dialog")
        XCTAssertEqual(presets.lastLoadedName, "B")
        XCTAssertEqual(f.root.document.document.beatsPerMinute, 133, "nothing discarded")
        try f.root.document.edit { $0.beatsPerMinute = 110 }
        XCTAssertFalse(presets.isDirty)
        XCTAssertTrue(presets.step(.previous))
        XCTAssertEqual(presets.lastLoadedName, "A")
        XCTAssertFalse(presets.step(.previous))
        XCTAssertEqual(presets.notice, "Preset step ignored: this is the first preset.")

        // Codex 2e-2 A: a value still in a number field is taken before the
        // decision; the step is refused, nothing is lost, no dialog.
        let field = UUID()
        f.root.document.canvas.registerNumberEdit(field) { try? f.root.document.edit { $0.beatsPerMinute = 144 } }
        defer { f.root.document.canvas.unregisterNumberEdit(field) }
        XCTAssertFalse(presets.step(.next))
        XCTAssertEqual(f.root.document.document.beatsPerMinute, 144, "the typed value is kept")
        XCTAssertEqual(presets.lastLoadedName, "A")
        XCTAssertEqual(presets.notice, "Preset step ignored: unsaved changes (Tempo changed).")
        XCTAssertNil(presets.pendingLoadName)
    }

    /// Codex 2e-2 C: a scene slot outside 1…7 never traps, it only says so.
    func testASceneSlotOutsideTheRangeIsOnlyANotice() throws {
        let f = try RootFixture()
        defer { var done = false; f.root.terminate { done = true }; let end = Date().addingTimeInterval(5); while !done && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
        for slot in [Int.min, 0, 8, Int.max] {
            f.root.document.selectSceneSlot(slot)
            XCTAssertEqual(f.root.document.notice, "No such scene slot")
        }
    }
}
