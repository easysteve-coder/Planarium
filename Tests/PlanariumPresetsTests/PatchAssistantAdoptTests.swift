import Foundation
import XCTest
import PlanariumDomain
@testable import PlanariumPresets

/// Point 7 A4: a checked assistant proposal is saved under a new name and loaded on the ordinary path.
@MainActor final class PatchAssistantAdoptTests: XCTestCase {
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func proposalBytes(_ h: PresetHarness) throws -> Data {
        let evidence = repo.appendingPathComponent("Tests/PlanariumPresetsTests/Fixtures/EaglePatch")
        let catalog = h.directory.appendingPathComponent("sounds/sounds.json")
        if !FileManager.default.fileExists(atPath: catalog.path) {
            _ = try SoundCatalog.importState(catalog: catalog, state: evidence.appendingPathComponent("surge-default-state.plist"), alias: "surge.init", role: .instrument, description: "")
        }
        let recipe = ##"{"version":3,"name":"Adopted","summary":"From the assistant","channels":[{"id":"a","name":"Lead","instrument":"surge.init"},{"id":"b","name":"Pad","instrument":"surge.init"}],"playArea":{"type":"rectangle","xMinCm":-100,"xMaxCm":100,"yMinCm":0,"yMaxCm":200},"regions":[{"id":"r","shape":{"type":"circle","radiusCm":20},"transform":{"xCm":0,"yCm":80},"note":"C4","channel":"a","color":"#4CAF50"}]}"##
        return try PatchCompiler.compile(try PatchKitRecipe.decode(Data(recipe.utf8)), catalog: try SoundCatalog.load(from: catalog)).data
    }

    func testAProposalIsSavedUnderANewNameAndLoaded() throws {
        let h = PresetHarness(); defer { h.removeDirectory() }
        let data = try proposalBytes(h)
        XCTAssertEqual(h.presets.adoptProposal(data), "Adopted")
        XCTAssertEqual(h.presets.lastLoadedName, "Adopted")
        XCTAssertEqual(h.root.document.document.channels.map(\.name), ["Lead", "Pad"])
        XCTAssertEqual(h.presets.loadedSummary, "From the assistant")
        // Again: a second preset, nothing overwritten.
        let first = try h.store.load("Adopted")
        XCTAssertEqual(h.presets.adoptProposal(data), "Adopted 2")
        XCTAssertEqual(try h.store.load("Adopted"), first)
        XCTAssertEqual(h.presets.lastLoadedName, "Adopted 2")
    }

    func testUnsavedChangesAskFirstAndCancelLeavesTheDocument() throws {
        let h = PresetHarness(); defer { h.removeDirectory() }
        let data = try proposalBytes(h)
        h.presets.draftName = "Mine"
        XCTAssertTrue(h.presets.save())
        XCTAssertNotNil(h.presets.load("Mine"))
        h.presets.draftSummary = "changed but not saved"
        XCTAssertTrue(h.presets.isDirty)
        let before = h.root.document.document
        XCTAssertEqual(h.presets.adoptProposal(data), "Adopted")
        XCTAssertEqual(h.presets.pendingLoadName, "Adopted", "the ordinary unsaved-changes decision")
        XCTAssertEqual(h.root.document.document, before, "nothing changed before the decision")
        XCTAssertTrue(h.presets.notice?.contains("Saved as Adopted") == true, "\(String(describing: h.presets.notice))")
        h.presets.resolvePendingLoad(.cancel)
        XCTAssertEqual(h.root.document.document, before)
        XCTAssertEqual(h.presets.lastLoadedName, "Mine")
        XCTAssertNoThrow(try h.store.load("Adopted"), "the saved proposal stays in the library, as the button says")
    }

    func testBrokenBytesSaveNothing() throws {
        let h = PresetHarness(); defer { h.removeDirectory() }
        XCTAssertNil(h.presets.adoptProposal(Data("{}".utf8)))
        XCTAssertEqual(try h.store.list(), [])
        XCTAssertEqual(h.presets.notice, "Proposal not saved: the preset was rejected.")
    }

    /// Codex A4 B: a file that appeared after the library was listed is never replaced.
    func testAFileWrittenBehindTheModelsBackIsNotReplaced() throws {
        let h = PresetHarness(); defer { h.removeDirectory() }
        let data = try proposalBytes(h)
        let foreign = Data("someone else's preset".utf8)
        try h.store.save(foreign, as: "Adopted")
        XCTAssertEqual(h.presets.adoptProposal(data), "Adopted 2")
        XCTAssertEqual(try h.store.load("Adopted"), foreign)
    }

    /// The write boundary itself: an existing name is refused, nothing is replaced, no side file stays.
    func testSaveNewRefusesAnExistingName() throws {
        let h = PresetHarness(); defer { h.removeDirectory() }
        XCTAssertTrue(try h.store.saveNew(Data("one".utf8), as: "Same"))
        XCTAssertFalse(try h.store.saveNew(Data("two".utf8), as: "Same"))
        XCTAssertEqual(try h.store.load("Same"), Data("one".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: h.store.directory.path), ["Same.planarium.json"])
    }

    /// The race itself: a file the listing does not show (written between listing and write) is still not replaced.
    func testAFileTheListingMissesIsNotReplaced() throws {
        let h = PresetHarness(); defer { h.removeDirectory() }
        let data = try proposalBytes(h)
        let store = PresetFileStore(directory: h.directory.appendingPathComponent("library"), fileManager: HidingFileManager(hidden: "Adopted.planarium.json"))
        let foreign = Data("someone else's preset".utf8)
        try store.save(foreign, as: "Adopted")
        XCTAssertEqual(try store.list(), [], "the listing does not see it")
        let presets = PresetControlModel(store: store, documentOwner: h.root.document, factoryPresets: .empty)
        XCTAssertEqual(presets.adoptProposal(data), "Adopted 2")
        XCTAssertEqual(try store.load("Adopted"), foreign)
    }
}

private final class HidingFileManager: FileManager {
    let hidden: String
    init(hidden: String) { self.hidden = hidden; super.init() }
    override func contentsOfDirectory(at url: URL, includingPropertiesForKeys keys: [URLResourceKey]?, options mask: FileManager.DirectoryEnumerationOptions = []) throws -> [URL] {
        try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask).filter { $0.lastPathComponent != hidden }
    }
}
