import XCTest
import PlanariumDomain
@testable import PlanariumPresets

/// W1 (owner 18.11.2026): factory presets grouped by category and input,
/// beside the preset files (Codex review: complete, no crash, identity ≠ title).
final class FactoryPresetCatalogTests: XCTestCase {
    private let library = FactoryPresetLibrary.standard

    func testTheShippedCatalogCoversEveryFactoryPresetExactlyOnce() throws {
        let catalog = try XCTUnwrap(library.catalog, library.catalogProblem ?? "no catalog")
        XCTAssertEqual(catalog.problems(presetNames: library.names), [])
        XCTAssertNil(library.catalogProblem)
        XCTAssertFalse(library.names.contains(FactoryPresetLibrary.catalogFileName.replacingOccurrences(of: ".json", with: "")),
                       "the catalog is never loaded as a preset")
    }

    /// The input tag matches what the preset really plays.
    func testTheInputTagMatchesTheAssignmentsInTheFile() throws {
        let catalog = try XCTUnwrap(library.catalog)
        // Templates are empty starting points: their tag says what they are meant for.
        for entry in catalog.entries where entry.category != .templates {
            let document = try PresetDocumentReader.read(XCTUnwrap(library.data(named: entry.name))).get()
                .replacing(try FactoryPresetDocument.empty())
            let scanner = document.spatial.layers.contains { !$0.routings.isEmpty || !$0.surfaces.isEmpty }
            let controller = !document.controller.layers.isEmpty
            switch entry.source {
            case .scanner: XCTAssertTrue(scanner && !controller, entry.name)
            case .controller: XCTAssertTrue(controller && !scanner, entry.name)
            case .both: XCTAssertTrue(scanner && controller, entry.name)
            }
        }
    }

    func testProblemsNameDuplicatesMissingFilesAndUncataloguedPresets() {
        let catalog = FactoryPresetCatalog(entries: [.init(name: "A", category: .harmony, source: .scanner),
                                                     .init(name: "A", category: .harmony, source: .scanner),
                                                     .init(name: "Gone", category: .templates, source: .both)])
        XCTAssertEqual(catalog.problems(presetNames: ["A", "New"]), [.duplicate("A"), .missingFile("Gone"), .uncatalogued("New")])
    }

    // MARK: Codex W1 review A/B: every failure is visible, none is interpreted

    private func presets() throws -> [InstrumentPresetV6] {
        [.init(name: "A", document: try FactoryPresetDocument.empty()), .init(name: "B", document: try FactoryPresetDocument.empty())]
    }

    func testAMissingOrUnreadableCatalogFileLeavesEveryPresetReachableWithANotice() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let missing = try FactoryPresetLibrary.checking(presets(), catalog: FactoryPresetLibrary.expectedCatalog(in: directory))
        XCTAssertNil(missing.catalog)
        XCTAssertEqual(missing.names, ["A", "B"])
        XCTAssertTrue(missing.catalogProblem?.hasPrefix("Preset catalog unreadable") == true, missing.catalogProblem ?? "no notice")
        // A directory in place of the file: present, but not readable as data.
        try FileManager.default.createDirectory(at: directory.appendingPathComponent(FactoryPresetLibrary.catalogFileName), withIntermediateDirectories: false)
        let unreadable = try FactoryPresetLibrary.checking(presets(), catalog: FactoryPresetLibrary.expectedCatalog(in: directory))
        XCTAssertNil(unreadable.catalog)
        XCTAssertNotNil(unreadable.catalogProblem)
        XCTAssertNil(FactoryPresetLibrary.empty.catalogProblem, "no catalog intended: no notice")
    }

    func testAnotherSchemaVersionIsRefusedAndNeverFilters() throws {
        let data = Data("{\"version\":99,\"entries\":[{\"name\":\"A\",\"category\":\"harmony\",\"source\":\"scanner\"}]}".utf8)
        guard case .failure(let error) = FactoryPresetCatalog.read(data) else { return XCTFail("version 99 is refused") }
        XCTAssertEqual(error as? FactoryPresetCatalog.UnsupportedVersion, .init(version: 99))
        let library = try FactoryPresetLibrary.checking(presets(), catalog: FactoryPresetCatalog.read(data))
        XCTAssertNil(library.catalog)
        XCTAssertNotNil(library.catalogProblem)
        let sections = PresetMenuSection.sections(names: library.names, factoryName: { $0 }, catalog: library.catalog, filter: .controller)
        XCTAssertEqual(sections.map(\.title), ["Other"])
        XCTAssertEqual(sections[0].entries.map(\.title), ["A", "B"], "nothing hidden by an uninterpreted catalog")
    }

    func testATestLibraryWithACatalogIsCheckedLikeTheResources() throws {
        let library = try FactoryPresetLibrary(presets: presets(), catalog: .init(entries: [.init(name: "A", category: .harmony, source: .scanner)]))
        XCTAssertEqual(library.catalogProblem, "Preset catalog: \"B\" has no category")
    }

    func testAnUnreadableCatalogNeverTraps() {
        guard case .failure = FactoryPresetCatalog.read(Data("{\"version\":1,\"entries\":[{\"name\":\"A\",\"category\":\"jazz\",\"source\":\"scanner\"}]}".utf8)) else {
            return XCTFail("an unknown category is refused")
        }
        guard case .failure = FactoryPresetCatalog.read(Data("not json".utf8)) else { return XCTFail() }
    }

    // MARK: Menu sections

    private let catalog = FactoryPresetCatalog(entries: [
        .init(name: "Pad", category: .controller, source: .controller),
        .init(name: "Ring", category: .harmony, source: .scanner),
        .init(name: "Duet", category: .harmony, source: .both),
        .init(name: "Blank", category: .templates, source: .both),
    ])

    private func sections(_ filter: PresetSourceFilter, names: [String] = ["Blank", "Duet", "Pad", "Ring", "Factory · Odd", "Mine"]) -> [PresetMenuSection] {
        let factory = Set(["Blank", "Duet", "Pad", "Ring", "Odd"])
        return PresetMenuSection.sections(names: names, factoryName: { identity in
            let name = identity.hasPrefix("Factory · ") ? String(identity.dropFirst("Factory · ".count)) : identity
            return factory.contains(name) && (identity.hasPrefix("Factory · ") || identity != "Mine") ? name : nil
        }, catalog: catalog, filter: filter)
    }

    func testSectionsFollowCategoryAndCatalogOrderThenOtherThenOwn() {
        let all = sections(.all)
        XCTAssertEqual(all.map(\.title), ["Harmony", "Controller", "Templates", "Other", "My Presets"])
        XCTAssertEqual(all[0].entries.map(\.title), ["Ring", "Duet"], "catalog order within a category")
        XCTAssertEqual(all[3].entries.map(\.identity), ["Factory · Odd"], "identity keeps the factory prefix")
        XCTAssertEqual(all[3].entries.map(\.title), ["Odd"], "the title drops it")
        XCTAssertEqual(all[4].entries.map(\.identity), ["Mine"])
    }

    func testTheInputFilterKeepsBothAndTheOwnersPresets() {
        let scanner = sections(.scanner)
        XCTAssertEqual(scanner.flatMap { $0.entries.map(\.title) }, ["Ring", "Duet", "Blank", "Odd", "Mine"])
        let controller = sections(.controller)
        XCTAssertEqual(controller.flatMap { $0.entries.map(\.title) }, ["Duet", "Pad", "Blank", "Odd", "Mine"])
    }
}
