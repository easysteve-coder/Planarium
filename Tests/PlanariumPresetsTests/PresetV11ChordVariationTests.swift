import XCTest
import PlanariumMusicCore
import PlanariumControllerCore
import PlanariumDomain
@testable import PlanariumPresets

/// VARIATION V3 format boundary: chord variation targets and the chord context
/// of controller layers need preset format 11; every older container refuses
/// them on reading and on writing, everything else keeps its format and bytes.
final class PresetV11ChordVariationTests: XCTestCase {
    private let chordID = UUID(uuidString: "E3B00000-0000-0000-0000-000000000001")!
    private let gestureID = UUID(uuidString: "E3B00000-0000-0000-0000-000000000003")!

    private func document(_ kind: ChordVariation? = .sus4, context: ChordContext? = .init(root: 0, key: .init(tonic: 0, scale: .major)),
                          chordActive: Bool = true, exchangeGroup: Int? = nil) throws -> InstrumentDocument {
        var document = try PresetV6Codec.decode(XCTUnwrap(FactoryPresetLibrary.standard.data(named: "Factory 00 Blank Channel"))).document
        let strip = try XCTUnwrap(document.channels.first).id
        var layers = [ControllerLayer(id: chordID, name: "C", color: .blue, element: .dpadUp,
                                      routing: SpatialRouting(id: UUID(uuidString: "E3B00000-0000-0000-0000-000000000002")!,
                                                              target: .audioUnitNote(channel: 0, stripID: strip),
                                                              program: .chord(notes: [48, 52, 55], velocity: 90, transition: .holdUntilNext)),
                                      isActive: chordActive, exchangeGroup: exchangeGroup, chordContext: context)]
        if let kind {
            layers.insert(ControllerLayer(id: gestureID, name: kind.title, color: .orange, element: .l1,
                                          routing: SpatialRouting(id: UUID(uuidString: "E3B00000-0000-0000-0000-000000000004")!,
                                                                  target: .chordVariation(kind: kind, targetLayers: [chordID]), program: .constant(1))), at: 0)
        }
        document.controller = ControllerDocument(layers: layers)
        return document
    }
    private func version(_ data: Data) throws -> Int {
        try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["formatVersion"] as? Int)
    }
    private func relabelled(_ data: Data, to older: Int) -> Data {
        Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"formatVersion\":11", with: "\"formatVersion\":\(older)").utf8)
    }

    func testEveryKindAndAContextWithoutKeyRoundTripInFormat11() throws {
        for kind in ChordVariation.allCases {
            let context: ChordContext = kind.needsKey ? .init(root: 0, key: .init(tonic: 0, scale: .major)) : .init(root: 0)
            let original = try document(kind, context: context)
            try original.validateController()
            let data = try PresetDocumentWriter.encode(.init(name: kind.rawValue, document: original))
            XCTAssertEqual(try version(data), 11, kind.rawValue)
            XCTAssertEqual(try PresetDocumentReader.read(data).get().sourceVersion, 11)
            let back = try PresetV11Codec.decode(data)
            XCTAssertEqual(back.document.controller, original.controller, kind.rawValue)
            XCTAssertEqual(try PresetDocumentWriter.encode(back), data, "\(kind.rawValue): stable bytes")
        }
    }

    /// A context alone is format 11, even unreferenced and on a muted layer.
    func testAContextAloneOnAMutedLayerIsFormat11() throws {
        let data = try PresetDocumentWriter.encode(.init(name: "Context", document: try document(nil, chordActive: false)))
        XCTAssertEqual(try version(data), 11)
    }

    func testOlderEncodersRefuseAndOlderContainersRefuseOnReading() throws {
        let data = try PresetDocumentWriter.encode(.init(name: "Sus", document: try document()))
        for encode in [PresetV10Codec.encode, PresetV9Codec.encode, PresetV8Codec.encode, PresetV6Codec.encode] {
            XCTAssertThrowsError(try encode(.init(name: "Sus", document: try document()))) { XCTAssertTrue($0 is PresetFormat11Required, "\($0)") }
        }
        for older in 6...10 {
            guard case .failure = PresetDocumentReader.read(relabelled(data, to: older)) else { return XCTFail("format \(older) carrying a variation") }
        }
        let contextOnly = try PresetDocumentWriter.encode(.init(name: "Ctx", document: try document(nil)))
        for older in 6...10 {
            guard case .failure = PresetDocumentReader.read(relabelled(contextOnly, to: older)) else { return XCTFail("format \(older) carrying a context") }
        }
    }

    func testFormat10And11FeaturesTogetherWriteFormat11() throws {
        let data = try PresetDocumentWriter.encode(.init(name: "Both", document: try document(exchangeGroup: 2)))
        XCTAssertEqual(try version(data), 11)
        XCTAssertEqual(try PresetV11Codec.decode(data).document.controller.layers.last?.exchangeGroup, 2)
    }

    func testADocumentWithoutTheNewFeaturesKeepsItsFormat() throws {
        let data = try PresetDocumentWriter.encode(.init(name: "Plain", document: try document(nil, context: nil)))
        XCTAssertEqual(try version(data), 6)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("chordContext"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("chordVariation"))
    }

    /// Codex V3a A: an invalid context nobody references is refused before
    /// writing (compiler and encoder), so the writer never produces a file its reader refuses.
    func testAnUnreferencedInvalidContextIsNeverWritten() throws {
        for bad in [ChordContext(root: 12), ChordContext(root: 0, key: .init(tonic: 12, scale: .major)),
                    ChordContext(root: 0, key: .init(tonic: 0, scale: .minorPentatonic))] {
            let invalid = try document(nil, context: bad, chordActive: false)
            XCTAssertThrowsError(try invalid.validateController(), "\(bad)")
            XCTAssertThrowsError(try PresetDocumentWriter.encode(.init(name: "Bad", document: invalid)), "\(bad)")
        }
    }

    /// Tampered values fail on reading: unknown kind, pitch classes out of
    /// range, a key that is not seven-step, a target that is not on the pad.
    func testInvalidStoredValuesAreRefused() throws {
        let data = String(decoding: try PresetDocumentWriter.encode(.init(name: "Sus", document: try document())), as: UTF8.self)
        func refused(_ old: String, _ new: String, line: UInt = #line) {
            XCTAssertTrue(data.contains(old), "fixture lacks \(old)", line: line)
            guard case .failure = PresetDocumentReader.read(Data(data.replacingOccurrences(of: old, with: new).utf8)) else {
                return XCTFail("accepted \(new)", line: line)
            }
        }
        refused("\"kind\":\"sus4\"", "\"kind\":\"add9\"")
        refused("\"root\":0", "\"root\":12")
        refused("\"tonic\":0", "\"tonic\":-1")
        refused("\"scale\":\"major\"", "\"scale\":\"majorPentatonic\"")
        refused("\"targetLayers\":[\"\(chordID.uuidString)\"]", "\"targetLayers\":[\"\(UUID().uuidString)\"]")
        refused("\"targetLayers\":[\"\(chordID.uuidString)\"]", "\"targetLayers\":[\"not-an-id\"]")
    }
}
