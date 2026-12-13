import XCTest
import PlanariumMusicCore
import PlanariumControllerCore
import PlanariumDomain
@testable import PlanariumPresets

/// BEWEGUNG G3b format boundary: a beat pulse needs format 16; without one the
/// controller part keeps its old wire form.
final class PresetV16BeatPulseTests: XCTestCase {
    private func document(_ pulse: ControllerBeatPulse?) throws -> InstrumentDocument {
        var document = try PresetV6Codec.decode(XCTUnwrap(FactoryPresetLibrary.standard.data(named: "Factory 00 Blank Channel"))).document
        document.controller = ControllerDocument(beatPulse: pulse)
        return document
    }
    private func version(_ data: Data) throws -> Int {
        try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["formatVersion"] as? Int)
    }

    func testABeatPulseRoundTripsInFormat16() throws {
        let pulse = ControllerBeatPulse(accent: .downbeat, beatsPerBar: 3, strength: 0.8, light: false)
        let data = try PresetDocumentWriter.encode(.init(name: "Pulse", document: try document(pulse)))
        XCTAssertEqual(try version(data), 16)
        let back = try PresetV16Codec.decode(data)
        XCTAssertEqual(back.document.controller.beatPulse, pulse)
        XCTAssertEqual(try PresetDocumentWriter.encode(back), data, "stable bytes")
    }

    func testWithoutAPulseTheWireStaysOldAndOlderContainersRefuse() throws {
        let plain = try PresetDocumentWriter.encode(.init(name: "Plain", document: try document(nil)))
        XCTAssertLessThan(try version(plain), 16)
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("beatPulse"))
        let preset = InstrumentPresetV6(name: "Pulse", document: try document(ControllerBeatPulse()))
        for encode in [PresetV15Codec.encode, PresetV14Codec.encode, PresetV6Codec.encode] {
            XCTAssertThrowsError(try encode(preset)) { XCTAssertTrue($0 is PresetFormat16Required, "\($0)") }
        }
        let data = try PresetDocumentWriter.encode(preset)
        let relabelled = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"formatVersion\":16", with: "\"formatVersion\":15").utf8)
        guard case .failure = PresetDocumentReader.read(relabelled) else { return XCTFail("format 15 read a beat pulse") }
        let unknown = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"everyBeat\"", with: "\"offbeat\"").utf8)
        guard case .failure = PresetDocumentReader.read(unknown) else { return XCTFail("an unknown accent was read") }
    }

    func testAnInvalidPulseIsRefusedByTheCompiler() {
        for pulse in [ControllerBeatPulse(beatsPerBar: 0), .init(beatsPerBar: 17), .init(strength: 0), .init(strength: .nan)] {
            XCTAssertThrowsError(try CompiledControllerLayout(ControllerDocument(beatPulse: pulse), source: .controller(0), sumEndpoint: nil)) {
                XCTAssertEqual($0 as? ControllerLayoutError, .invalidFeel)
            }
        }
    }
}
