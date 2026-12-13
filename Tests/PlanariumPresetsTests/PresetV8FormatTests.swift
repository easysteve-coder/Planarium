import XCTest
import PlanariumDomain
@testable import PlanariumPresets

/// Format 8 (owner 18.11.2026, Codex P-A/P-C/v8 answer): written only when a
/// document uses a format-8 feature, anywhere (inactive routings included);
/// older formats refuse such content instead of dropping it.
final class PresetV8FormatTests: XCTestCase {
    private let filter = SpatialAudioUnitIdentity(componentType: 0x6175_6678, componentSubType: 0x6c70_6173, componentManufacturer: 0x6170_706c)
    private let insert = UUID(uuidString: "18000000-0000-0000-0000-0000000000F1")!

    private func document(insertTarget: Bool, surfaces: Bool = false, inactive: Bool = false) throws -> InstrumentDocument {
        let cell = PolarDeviceLattice(ring: 60, sector: 180)!
        var routings = [SpatialRouting(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 100, transition: .retrigger))]
        let target = SpatialAudioUnitParameterTarget(component: filter, address: 0, identifier: "cutoff", displayName: "Cutoff",
                                                     stripID: InstrumentChannel.legacyID, insertID: insertTarget ? insert : nil)
        let sweep = SpatialRouting(target: .audioUnitParameter(target), program: .continuous(minimum: 0, maximum: 1, directionDegrees: 90, curve: .linear))
        if !inactive { routings.append(sweep) }
        var layers = [SpatialDocumentLayer(id: UUID(), name: "L", color: .orange, isVisible: true, isActive: true, isLocked: false,
                                           isSoloed: false, cells: [cell], routings: routings, cellOverrides: [:])]
        if surfaces {
            let surface = try SpatialSurface(presentation: .init(name: "Rect", color: .green),
                form: .shape(.rectangle(widthCm: 40, heightCm: 20), .init(xCm: 0, yCm: 100)),
                routings: [SpatialRouting(target: .midiNote(channel: 1), program: .singleNote(note: 62, velocity: 90, transition: .retrigger))])
            layers.append(.init(id: UUID(), name: "S", color: .green, isVisible: true, isActive: true, isLocked: false, isSoloed: false,
                                cells: [], routings: [], cellOverrides: [:], surfaces: [surface]))
        }
        var document = InstrumentDocument(spatial: try SpatialDocument(latticeVersion: .polarDeviceV2, layers: layers, selectedLayerID: layers[0].id),
                                          revision: .init(session: UUID(), counter: 1))
        document.channels[0].inserts = [.init(id: insert, plugin: .init(identity: filter))]
        if inactive {
            document.controller.layers = [.init(name: "Sweep", color: .blue, element: .r2, routing: sweep, isActive: false)]
        }
        return document
    }

    private func version(_ data: Data) throws -> Int {
        try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["formatVersion"] as? Int)
    }

    func testTheWriterChoosesTheLowestFormatThatCarriesTheDocument() throws {
        XCTAssertEqual(try version(PresetDocumentWriter.encode(.init(name: "A", document: document(insertTarget: false)))), 6)
        XCTAssertEqual(try version(PresetDocumentWriter.encode(.init(name: "B", document: document(insertTarget: false, surfaces: true)))), 7)
        XCTAssertEqual(try version(PresetDocumentWriter.encode(.init(name: "C", document: document(insertTarget: true)))), 8)
        XCTAssertEqual(try version(PresetDocumentWriter.encode(.init(name: "D", document: document(insertTarget: true, surfaces: true)))), 8)
        XCTAssertEqual(try version(PresetDocumentWriter.encode(.init(name: "E", document: document(insertTarget: true, inactive: true)))), 8,
                       "an inactive controller assignment counts")
    }

    func testAnInstrumentTargetKeepsTheOldBytes() throws {
        let preset = InstrumentPresetV6(name: "Old", document: try document(insertTarget: false))
        XCTAssertEqual(try PresetDocumentWriter.encode(preset), try PresetV6Codec.encode(preset))
        XCTAssertFalse(String(decoding: try PresetDocumentWriter.encode(preset), as: UTF8.self).contains("insertID"))
    }

    func testTheExplicitOlderEncodersRefuseInsteadOfDropping() throws {
        let preset = InstrumentPresetV6(name: "New", document: try document(insertTarget: true))
        XCTAssertThrowsError(try PresetV6Codec.encode(preset)) { XCTAssertTrue($0 is PresetFormat8Required, "\($0)") }
        XCTAssertThrowsError(try PresetV7Codec.encode(preset)) { XCTAssertTrue($0 is PresetFormat8Required, "\($0)") }
    }

    func testFormat8RoundTripsAndAnOlderVersionNumberCannotCarryIt() throws {
        for inactive in [false, true] {
            let original = try document(insertTarget: true, inactive: inactive)
            let data = try PresetDocumentWriter.encode(.init(name: "Sweep", document: original))
            // Kept for the frozen-reader check (an older build must refuse it).
            let runs = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(".agent_handoff/runs/v8-format")
            try FileManager.default.createDirectory(at: runs, withIntermediateDirectories: true)
            try data.write(to: runs.appendingPathComponent("insert-\(inactive ? "inactive" : "active").sickpreset.json"))
            let read = try PresetDocumentReader.read(data).get().replacing(try document(insertTarget: false))
            XCTAssertEqual(read.spatial, original.spatial)
            XCTAssertEqual(read.controller, original.controller)
            XCTAssertEqual(read.channels[0].inserts, original.channels[0].inserts)
            // The same content under version 7 is refused, never read without its insert.
            let relabelled = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"formatVersion\":8", with: "\"formatVersion\":7")
            XCTAssertNotEqual(relabelled, String(decoding: data, as: UTF8.self))
            guard case .failure = PresetDocumentReader.read(Data(relabelled.utf8)) else { return XCTFail("v7 with an insert target") }
        }
    }

    func testANewerVersionStaysRefused() {
        guard case .failure(.newerThanSupported(19)) = PresetDocumentReader.read(Data("{\"formatVersion\":19}".utf8)) else {
            return XCTFail("version 19 is newer than supported")
        }
    }

    /// Codex review: a v8 reader of this build refuses the format-8 fields it
    /// does not support yet, rather than dropping them on a later save.
    func testTheReservedStartProgramsFieldIsRefusedUntilSupported() throws {
        let data = try PresetDocumentWriter.encode(.init(name: "Sweep", document: document(insertTarget: true)))
        var root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var document = try XCTUnwrap(root["document"] as? [String: Any])
        var channels = try XCTUnwrap(document["channels"] as? [[String: Any]])
        channels[0]["startPrograms"] = [[String: Any]]()
        document["channels"] = channels
        root["document"] = document
        guard case .failure = PresetDocumentReader.read(try JSONSerialization.data(withJSONObject: root)) else {
            return XCTFail("startPrograms is not supported yet")
        }
    }
}
