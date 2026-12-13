import XCTest
import PlanariumMusicCore
import PlanariumControllerCore
import PlanariumDomain
@testable import PlanariumPresets

/// E1 format boundary: controller layer solo and lock need preset format 9;
/// everything else keeps its lowest format and its bytes.
final class PresetV9ControllerLayerTests: XCTestCase {
    private func document(soloed: Bool = false, locked: Bool = false, active: Bool = true) throws -> InstrumentDocument {
        var document = try PresetV6Codec.decode(XCTUnwrap(FactoryPresetLibrary.standard.data(named: "Factory 00 Blank Channel"))).document
        let strip = try XCTUnwrap(document.channels.first).id
        document.controller = ControllerDocument(layers: [
            ControllerLayer(id: UUID(uuidString: "E1900000-0000-0000-0000-000000000001")!, name: "Kick", color: .orange, element: .cross,
                            routing: SpatialRouting(id: UUID(uuidString: "E1900000-0000-0000-0000-000000000002")!,
                                                    target: .audioUnitNote(channel: 9, stripID: strip),
                                                    program: .singleNote(note: 36, velocity: 100, transition: .retrigger)),
                            isActive: active, isSoloed: soloed, isLocked: locked),
        ])
        return document
    }
    private func version(_ data: Data) throws -> Int {
        try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["formatVersion"] as? Int)
    }

    func testLayersWithoutSoloOrLockKeepTheLowestFormatAndNoNewKeys() throws {
        let data = try PresetDocumentWriter.encode(.init(name: "Plain", document: try document()))
        XCTAssertEqual(try version(data), 6)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let controller = try XCTUnwrap((root["document"] as? [String: Any])?["controller"] as? [String: Any])
        let layer = try XCTUnwrap((controller["assignments"] as? [[String: Any]])?.first, "the wire keeps the format-6 key")
        XCTAssertEqual(Set(layer.keys), ["id", "name", "color", "element", "zone", "routing", "isActive"], "false is never written")
    }

    func testSoloOrLockChoosesFormat9AndRoundTrips() throws {
        for (soloed, locked, active) in [(true, false, true), (false, true, true), (true, true, false)] {
            let original = try document(soloed: soloed, locked: locked, active: active)
            let data = try PresetDocumentWriter.encode(.init(name: "Layers", document: original))
            XCTAssertEqual(try version(data), 9, "solo \(soloed) lock \(locked) active \(active)")
            let back = try PresetDocumentReader.read(data).get().replacing(FactoryPresetDocument.empty())
            XCTAssertEqual(back.controller, original.controller)
            XCTAssertEqual(try PresetDocumentWriter.encode(.init(name: "Layers", document: back)), data, "stable bytes")
        }
    }

    func testOlderExplicitEncodersRefuseInsteadOfDropping() throws {
        let preset = InstrumentPresetV6(name: "Locked", document: try document(locked: true))
        XCTAssertThrowsError(try PresetV6Codec.encode(preset)) { XCTAssertTrue($0 is PresetFormat9Required, "\($0)") }
        XCTAssertThrowsError(try PresetV8Codec.encode(preset)) { XCTAssertTrue($0 is PresetFormat9Required, "\($0)") }
    }

    func testAFormat8FileCarryingLayerStateIsRefused() throws {
        let data = try PresetDocumentWriter.encode(.init(name: "Locked", document: try document(locked: true)))
        let downgraded = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"formatVersion\":9", with: "\"formatVersion\":8").utf8)
        XCTAssertNotEqual(downgraded, data)
        guard case .failure = PresetDocumentReader.read(downgraded) else { return XCTFail("format 8 cannot carry a lock") }
    }

    /// The v9 sample for the frozen-reader check (an old build must refuse it).
    func testWriteTheSampleForTheFrozenReaderCheck() throws {
        let data = try PresetDocumentWriter.encode(.init(name: "E1 Locked", document: try document(soloed: true, locked: true)))
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/ControllerE1/layer-state-v9.sickpreset.json")
        if ProcessInfo.processInfo.environment["PLANARIUM_WRITE_CONTROLLER_GOLDEN"] == "1" { try data.write(to: url) }
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    /// E1b: a scene's pad part is format 9; a scene without one keeps format 6.
    func testSceneControllerPartChoosesFormat9AndOldScenesStayPlain() throws {
        var plain = try document()
        let scannerIDs = Set(plain.spatial.layers.filter(\.isActive).map(\.id))
        plain.scenes = [SpatialScene(id: UUID(uuidString: "E1900000-0000-0000-0000-0000000000A1")!, name: "Legacy", activeLayerIDs: scannerIDs)]
        plain.currentSceneID = plain.scenes[0].id
        XCTAssertEqual(try version(PresetDocumentWriter.encode(.init(name: "Plain scene", document: plain))), 6)
        for part: Set<UUID> in [[], [plain.controller.layers[0].id]] {
            var scened = plain
            scened.scenes[0].activeControllerLayerIDs = part
            let data = try PresetDocumentWriter.encode(.init(name: "Pad scene", document: scened))
            XCTAssertEqual(try version(data), 9, "an explicitly empty pad part is kept, not dropped")
            let back = try PresetDocumentReader.read(data).get().replacing(FactoryPresetDocument.empty())
            XCTAssertEqual(back.scenes[0].activeControllerLayerIDs, part)
            XCTAssertThrowsError(try PresetV8Codec.encode(.init(name: "Pad scene", document: scened))) { XCTAssertTrue($0 is PresetFormat9Required) }
        }
    }

    /// E2a: exchange group alone, a whole-trigger layer threshold alone and a
    /// travel zone each need format 10; a v9 reader refuses them instead of
    /// playing without them.
    func testExchangeGroupsLayerThresholdsAndTravelZonesNeedFormat10() throws {
        let base = try document()
        let strip = try XCTUnwrap(base.channels.first).id
        func variant(_ change: (inout ControllerLayer) -> Void, element: ControllerElement) -> InstrumentDocument {
            var document = base
            var layer = document.controller.layers[0]
            layer.element = element
            change(&layer)
            document.controller.layers = [layer]
            return document
        }
        let cases: [(String, InstrumentDocument)] = [
            ("group", variant({ $0.exchangeGroup = 1 }, element: .cross)),
            ("threshold", variant({ $0.triggerThreshold = 0.4 }, element: .r2)),
            ("travel", variant({ $0.zone = .travel(lower: 0.5, upper: 1) }, element: .r2)),
        ]
        _ = strip
        for (name, document) in cases {
            let data = try PresetDocumentWriter.encode(.init(name: name, document: document))
            XCTAssertEqual(try version(data), 10, name)
            let back = try PresetDocumentReader.read(data).get().replacing(FactoryPresetDocument.empty())
            XCTAssertEqual(back.controller, document.controller, name)
            XCTAssertEqual(try PresetDocumentWriter.encode(.init(name: name, document: back)), data, "\(name): stable bytes")
            XCTAssertThrowsError(try PresetV9Codec.encode(.init(name: name, document: document))) { XCTAssertTrue($0 is PresetFormat10Required, "\(name) \($0)") }
            let downgraded = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"formatVersion\":10", with: "\"formatVersion\":9").utf8)
            guard case .failure = PresetDocumentReader.read(downgraded) else { return XCTFail("\(name): a v9 reader must refuse") }
        }
        // Solo (format 9) plus a group (format 10) still lands in 10.
        var both = cases[0].1; both.controller.layers[0].isSoloed = true
        XCTAssertEqual(try version(PresetDocumentWriter.encode(.init(name: "both", document: both))), 10)
    }
}
