import XCTest
import PlanariumMusicCore
import PlanariumControllerCore
import PlanariumDomain
@testable import PlanariumPresets

/// Format 17: a shake layer needs format 17; a tilt alone stays at 12.
final class PresetV17ShakeTests: XCTestCase {
    private func document(_ layers: [ControllerLayer]) throws -> InstrumentDocument {
        var document = try PresetV6Codec.decode(XCTUnwrap(FactoryPresetLibrary.standard.data(named: "Factory 00 Blank Channel"))).document
        document.controller = ControllerDocument(layers: layers)
        return document
    }
    private func version(_ data: Data) throws -> Int {
        try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["formatVersion"] as? Int)
    }
    private func layer(_ element: ControllerElement) -> ControllerLayer {
        .init(name: element.displayName, color: .blue, element: element,
              routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 100, transition: .toggle)))
    }

    func testAShakeLayerRoundTripsInFormat17AndOlderContainersRefuse() throws {
        let preset = InstrumentPresetV6(name: "Shake", document: try document([layer(.shake)]))
        let data = try PresetDocumentWriter.encode(preset)
        XCTAssertEqual(try version(data), 17)
        let back = try PresetV17Codec.decode(data)
        XCTAssertEqual(back.document.controller.layers.map(\.element), [.shake])
        XCTAssertEqual(try PresetDocumentWriter.encode(back), data, "stable bytes")
        for encode in [PresetV16Codec.encode, PresetV12Codec.encode, PresetV6Codec.encode] {
            XCTAssertThrowsError(try encode(preset)) { XCTAssertTrue($0 is PresetFormat17Required || $0 is PresetFormat12Required || $0 is PresetFormat8Required || $0 is PresetFormat9Required, "\($0)") }
        }
        XCTAssertThrowsError(try PresetV16Codec.encode(preset)) { XCTAssertTrue($0 is PresetFormat17Required, "\($0)") }
        let relabelled = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"formatVersion\":17", with: "\"formatVersion\":16").utf8)
        guard case .failure = PresetDocumentReader.read(relabelled) else { return XCTFail("format 16 read a shake input") }
        guard case .success = PresetDocumentReader.read(data) else { return XCTFail("format 17 is read") }
    }

    func testATiltAloneKeepsItsOlderFormat() throws {
        var tilt = layer(.tilt)
        tilt.routing.program = .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)
        tilt.routing.target = .midiCC(channel: 0, controller: 74)
        let data = try PresetDocumentWriter.encode(.init(name: "Tilt", document: try document([tilt])))
        XCTAssertLessThan(try version(data), 17)
    }

    func testADrawnAreaRoundTripsInFormat17AndATooLongOneIsRefusedOnRead() throws {
        var area = layer(.leftStick)
        area.routing.program = .singleNote(note: 60, velocity: 100, transition: .retrigger)
        area.zone = .region(points: [.init(x: 0.2, y: 0.2), .init(x: 0.8, y: 0.2), .init(x: 0.8, y: 0.4), .init(x: 0.4, y: 0.4), .init(x: 0.4, y: 0.8), .init(x: 0.2, y: 0.8)])
        let preset = InstrumentPresetV6(name: "Area", document: try document([area]))
        let data = try PresetDocumentWriter.encode(preset)
        XCTAssertEqual(try version(data), 17)
        XCTAssertEqual(try PresetV17Codec.decode(data).document.controller.layers.first?.zone, area.zone)
        XCTAssertEqual(try PresetDocumentWriter.encode(try PresetV17Codec.decode(data)), data, "stable bytes")
        XCTAssertThrowsError(try PresetV16Codec.encode(preset)) { XCTAssertTrue($0 is PresetFormat17Required, "\($0)") }
        let relabelled = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"formatVersion\":17", with: "\"formatVersion\":16").utf8)
        guard case .failure = PresetDocumentReader.read(relabelled) else { return XCTFail("format 16 read a drawn area") }
        // 33 corners on the wire: refused on read before any geometry.
        let corner = "{\"x\":0.1,\"y\":0.1}"
        let text = String(decoding: data, as: UTF8.self)
        let start = try XCTUnwrap(text.range(of: "\"points\":[")), end = try XCTUnwrap(text.range(of: "]", range: start.upperBound..<text.endIndex))
        let long = text.replacingCharacters(in: start.upperBound..<end.lowerBound, with: Array(repeating: corner, count: 33).joined(separator: ","))
        guard case .failure = PresetDocumentReader.read(Data(long.utf8)) else { return XCTFail("33 corners were read") }
        // A crossing outline on the wire is refused like any invalid zone.
        let crossing = text.replacingCharacters(in: start.upperBound..<end.lowerBound,
            with: "{\"x\":0.2,\"y\":0.2},{\"x\":0.6,\"y\":0.6},{\"x\":0.6,\"y\":0.2},{\"x\":0.2,\"y\":0.6}")
        guard case .failure = PresetDocumentReader.read(Data(crossing.utf8)) else { return XCTFail("a crossing outline was read") }
    }
}
