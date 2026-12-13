import XCTest
import PlanariumPresets
import PlanariumDomain
@testable import Planarium

/// Owner 22.11.2026: presets load from the menu bar. The menu snapshot carries
/// the grouped list, the loaded preset and whether it can be deleted; loading
/// from the menu follows the selector's rule.
@MainActor final class PresetMenuBarTests: XCTestCase {
    func testTheMenuKnowsThePresetsAndLoadsLikeTheSelector() throws {
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let directory = TestImageDirectory.make().appendingPathComponent("preset-menu-\(UUID().uuidString)")
        let presets = PresetControlModel(store: .init(directory: directory), documentOwner: fixture.root.document, factoryPresets: .empty)
        let layout = WorkspaceControlModel()
        let menu = MenuPresentationModel(instrument: fixture.root.document, workspace: layout, presets: presets)
        for name in ["Alpha", "Beta"] { presets.draftName = name; XCTAssertTrue(presets.save()) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let names = menu.value.presetSections.flatMap(\.entries).map(\.identity)
        XCTAssertEqual(Set(names), ["Alpha", "Beta"], "the menu lists the presets")
        let controller = InstrumentMenuController(instrument: fixture.root.document, presets: presets)
        controller.load("Alpha")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(presets.lastLoadedName, "Alpha")
        XCTAssertEqual(menu.value.loadedPreset, "Alpha", "the loaded one is ticked")
        XCTAssertTrue(menu.value.canDeletePreset, "an own preset can be deleted")
        fixture.root.document.canvas.renameSelectedLayer("Changed")
        XCTAssertTrue(presets.presentationIsDirty)
        controller.load("Alpha")
        XCTAssertNil(presets.pendingLoadName, "choosing the loaded preset again does nothing")
        controller.load("Beta")
        XCTAssertEqual(presets.pendingLoadName, "Beta", "unsaved changes still ask first")
        XCTAssertEqual(presets.lastLoadedName, "Alpha")
        presets.setSourceFilter(.controller)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(menu.value.presetFilter, .controller)
    }

    func testAFactoryPresetCannotBeDeletedFromTheMenu() throws {
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let directory = TestImageDirectory.make().appendingPathComponent("preset-menu-factory-\(UUID().uuidString)")
        let presets = PresetControlModel(store: .init(directory: directory), documentOwner: fixture.root.document, factoryPresets: .standard)
        let menu = MenuPresentationModel(instrument: fixture.root.document, workspace: WorkspaceControlModel(), presets: presets)
        let factory = try XCTUnwrap(presets.names.first(where: presets.isFactoryPreset))
        XCTAssertNotNil(presets.load(factory, decision: .discard))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(menu.value.loadedPreset, factory)
        XCTAssertFalse(menu.value.canDeletePreset)
    }
}
