import XCTest
import PlanariumMusicCore
import PlanariumControllerCore
import PlanariumDomain
@testable import PlanariumPresets

/// BEWEGUNG G1 format boundary: a controller layer on `tilt` needs preset
/// format 12; every older container refuses it on reading and on writing.
final class PresetV12TiltTests: XCTestCase {
    private func document(active: Bool = true, withVariation: Bool = false) throws -> InstrumentDocument {
        var document = try PresetV6Codec.decode(XCTUnwrap(FactoryPresetLibrary.standard.data(named: "Factory 00 Blank Channel"))).document
        let tilt = ControllerLayer(id: UUID(uuidString: "71170000-0000-0000-0000-000000000001")!, name: "Tilt", color: .blue, element: .tilt,
                                   routing: SpatialRouting(id: UUID(uuidString: "71170000-0000-0000-0000-000000000002")!,
                                                           target: .midiCC(channel: 0, controller: 74),
                                                           program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)),
                                   isActive: active)
        document.controller = ControllerDocument(layers: [tilt])
        return document
    }
    private func version(_ data: Data) throws -> Int {
        try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["formatVersion"] as? Int)
    }

    func testATiltLayerRoundTripsInFormat12AlsoWhenMuted() throws {
        for active in [true, false] {
            let original = try document(active: active)
            let data = try PresetDocumentWriter.encode(.init(name: "Tilt", document: original))
            XCTAssertEqual(try version(data), 12, "active \(active)")
            XCTAssertEqual(try PresetDocumentReader.read(data).get().sourceVersion, 12)
            let back = try PresetV12Codec.decode(data)
            XCTAssertEqual(back.document.controller, original.controller)
            XCTAssertEqual(try PresetDocumentWriter.encode(back), data, "stable bytes")
        }
    }

    func testOlderEncodersRefuseAndOlderContainersRefuseOnReading() throws {
        let preset = InstrumentPresetV6(name: "Tilt", document: try document())
        for encode in [PresetV11Codec.encode, PresetV10Codec.encode, PresetV9Codec.encode, PresetV8Codec.encode, PresetV6Codec.encode] {
            XCTAssertThrowsError(try encode(preset)) { XCTAssertTrue($0 is PresetFormat12Required, "\($0)") }
        }
        let data = try PresetDocumentWriter.encode(preset)
        for older in 8...11 {
            let relabelled = Data(String(decoding: data, as: UTF8.self)
                .replacingOccurrences(of: "\"formatVersion\":12", with: "\"formatVersion\":\(older)").utf8)
            guard case .failure = PresetDocumentReader.read(relabelled) else { return XCTFail("format \(older) read a tilt layer") }
        }
    }

    func testAPresetWithoutTiltKeepsItsFormat() throws {
        var document = try document()
        document.controller.layers[0].element = .leftStick
        let data = try PresetDocumentWriter.encode(.init(name: "Stick", document: document))
        XCTAssertLessThan(try version(data), 12)
    }
}
