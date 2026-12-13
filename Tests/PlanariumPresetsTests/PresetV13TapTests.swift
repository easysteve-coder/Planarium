import XCTest
import PlanariumMusicCore
import PlanariumControllerCore
import PlanariumDomain
@testable import PlanariumPresets

/// TAP format boundary: a controller layer (pad or MIDI source) that taps the
/// tempo needs preset format 13; every older container refuses it.
final class PresetV13TapTests: XCTestCase {
    private func document() throws -> InstrumentDocument {
        var document = try PresetV6Codec.decode(XCTUnwrap(FactoryPresetLibrary.standard.data(named: "Factory 00 Blank Channel"))).document
        let tap = ControllerLayer(id: UUID(uuidString: "7A900000-0000-0000-0000-000000000001")!, name: "Tap", color: .green, element: .r1,
                                  routing: SpatialRouting(id: UUID(uuidString: "7A900000-0000-0000-0000-000000000002")!,
                                                          target: .tempoTap, program: .constant(1)))
        document.controller = ControllerDocument(layers: [tap])
        return document
    }
    private func version(_ data: Data) throws -> Int {
        try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["formatVersion"] as? Int)
    }

    func testATapLayerRoundTripsInFormat13WithStableBytes() throws {
        let original = try document()
        let data = try PresetDocumentWriter.encode(.init(name: "Tap", document: original))
        XCTAssertEqual(try version(data), 13)
        XCTAssertEqual(try PresetDocumentReader.read(data).get().sourceVersion, 13)
        let back = try PresetV13Codec.decode(data)
        XCTAssertEqual(back.document.controller, original.controller)
        XCTAssertEqual(try PresetDocumentWriter.encode(back), data, "stable bytes")
    }

    func testOlderEncodersRefuseAndOlderContainersRefuseOnReading() throws {
        let preset = InstrumentPresetV6(name: "Tap", document: try document())
        for encode in [PresetV12Codec.encode, PresetV11Codec.encode, PresetV10Codec.encode, PresetV9Codec.encode, PresetV8Codec.encode, PresetV6Codec.encode] {
            XCTAssertThrowsError(try encode(preset)) { XCTAssertTrue($0 is PresetFormat13Required, "\($0)") }
        }
        let data = try PresetDocumentWriter.encode(preset)
        for older in 8...12 {
            let relabelled = Data(String(decoding: data, as: UTF8.self)
                .replacingOccurrences(of: "\"formatVersion\":13", with: "\"formatVersion\":\(older)").utf8)
            guard case .failure = PresetDocumentReader.read(relabelled) else { return XCTFail("format \(older) read a tap layer") }
        }
    }

    func testEveryFactoryPresetKeepsItsFormatBelow13() throws {
        for name in FactoryPresetLibrary.standard.names {
            let data = try XCTUnwrap(FactoryPresetLibrary.standard.data(named: name))
            XCTAssertLessThan(try version(data), 13, name)
        }
    }
}
