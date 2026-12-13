import XCTest
import PlanariumMusicCore
import PlanariumControllerCore
import PlanariumDomain
@testable import PlanariumPresets

/// BEWEGUNG G3 format boundary: a vibration layer needs preset format 14; every
/// older container refuses it.
final class PresetV14VibrationTests: XCTestCase {
    private func document() throws -> InstrumentDocument {
        var document = try PresetV6Codec.decode(XCTUnwrap(FactoryPresetLibrary.standard.data(named: "Factory 00 Blank Channel"))).document
        let rumble = ControllerLayer(id: UUID(uuidString: "7B140000-0000-0000-0000-000000000001")!, name: "Rumble", color: .green, element: .r2,
                                     routing: SpatialRouting(id: UUID(uuidString: "7B140000-0000-0000-0000-000000000002")!, target: .controllerHaptic,
                                                             program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)))
        document.controller = ControllerDocument(layers: [rumble])
        return document
    }
    private func version(_ data: Data) throws -> Int {
        try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["formatVersion"] as? Int)
    }

    func testAVibrationLayerRoundTripsInFormat14WithStableBytes() throws {
        let original = try document()
        let data = try PresetDocumentWriter.encode(.init(name: "Rumble", document: original))
        XCTAssertEqual(try version(data), 14)
        XCTAssertEqual(try PresetDocumentReader.read(data).get().sourceVersion, 14)
        let back = try PresetV14Codec.decode(data)
        XCTAssertEqual(back.document.controller, original.controller)
        XCTAssertEqual(try PresetDocumentWriter.encode(back), data, "stable bytes")
    }

    func testOlderEncodersRefuseAndOlderContainersRefuseOnReading() throws {
        let preset = InstrumentPresetV6(name: "Rumble", document: try document())
        for encode in [PresetV13Codec.encode, PresetV12Codec.encode, PresetV11Codec.encode, PresetV10Codec.encode, PresetV9Codec.encode,
                       PresetV8Codec.encode, PresetV6Codec.encode] {
            XCTAssertThrowsError(try encode(preset)) { XCTAssertTrue($0 is PresetFormat14Required, "\($0)") }
        }
        let data = try PresetDocumentWriter.encode(preset)
        for older in 8...13 {
            let relabelled = Data(String(decoding: data, as: UTF8.self)
                .replacingOccurrences(of: "\"formatVersion\":14", with: "\"formatVersion\":\(older)").utf8)
            guard case .failure = PresetDocumentReader.read(relabelled) else { return XCTFail("format \(older) read a vibration layer") }
        }
    }
}
