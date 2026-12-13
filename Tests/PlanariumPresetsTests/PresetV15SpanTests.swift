import XCTest
import PlanariumMusicCore
import PlanariumControllerCore
import PlanariumDomain
@testable import PlanariumPresets

/// STICKFLÄCHE S1b format boundary: a half-axis or radial sweep needs format 15;
/// the full axis keeps its old wire form without a span field.
final class PresetV15SpanTests: XCTestCase {
    private func document(_ span: SpatialValueSpan?) throws -> InstrumentDocument {
        var document = try PresetV6Codec.decode(XCTUnwrap(FactoryPresetLibrary.standard.data(named: "Factory 00 Blank Channel"))).document
        let sweep = ControllerLayer(id: UUID(uuidString: "7B150000-0000-0000-0000-000000000001")!, name: "Sweep", color: .green, element: .leftStick,
                                    routing: SpatialRouting(id: UUID(uuidString: "7B150000-0000-0000-0000-000000000002")!, target: .midiCC(channel: 0, controller: 74),
                                                            program: .continuous(minimum: 0.2, maximum: 0.9, directionDegrees: 90, curve: .linear, span: span)))
        document.controller = ControllerDocument(layers: [sweep])
        return document
    }
    private func version(_ data: Data) throws -> Int {
        try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["formatVersion"] as? Int)
    }

    func testHalfAxisAndRadialRoundTripInFormat15WithStableBytes() throws {
        for span in SpatialValueSpan.allCases {
            let original = try document(span)
            let data = try PresetDocumentWriter.encode(.init(name: "Sweep", document: original))
            XCTAssertEqual(try version(data), 15, "\(span)")
            XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"span\":\"\(span.rawValue)\""))
            let back = try PresetV15Codec.decode(data)
            XCTAssertEqual(back.document.controller, original.controller)
            XCTAssertEqual(try PresetDocumentWriter.encode(back), data, "stable bytes")
        }
    }

    func testTheFullAxisKeepsTheOldWireForm() throws {
        let data = try PresetDocumentWriter.encode(.init(name: "Sweep", document: try document(nil)))
        XCTAssertLessThan(try version(data), 15, "no format 15 just for the full axis")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("\"span\""))
        XCTAssertEqual(try PresetV6Codec.decode(data).document.controller, try document(nil).controller, "read back by the container it was written in")
    }

    func testOlderContainersRefuseAndAnUnknownSpanIsRejected() throws {
        let preset = InstrumentPresetV6(name: "Sweep", document: try document(.halfAxis))
        for encode in [PresetV14Codec.encode, PresetV13Codec.encode, PresetV12Codec.encode, PresetV6Codec.encode] {
            XCTAssertThrowsError(try encode(preset)) { XCTAssertTrue($0 is PresetFormat15Required, "\($0)") }
        }
        let data = try PresetDocumentWriter.encode(preset)
        for older in 13...14 {
            let relabelled = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"formatVersion\":15", with: "\"formatVersion\":\(older)").utf8)
            guard case .failure = PresetDocumentReader.read(relabelled) else { return XCTFail("format \(older) read a span") }
        }
        let unknown = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"span\":\"halfAxis\"", with: "\"span\":\"spiral\"").utf8)
        guard case .failure = PresetDocumentReader.read(unknown) else { return XCTFail("an unknown span was read") }
    }

    /// A field by angle and distance needs format 15 as well.
    func testAFieldRoundTripsInFormat15AndOlderContainersRefuse() throws {
        var document = try document(nil)
        document.controller.layers[0].zone = .segment(index: 2, count: 8, inner: 0.4, outer: 0.7)
        document.controller.layers[0].routing.program = .singleNote(note: 60, velocity: 100, transition: .retrigger)
        document.controller.layers[0].routing.target = .midiNote(channel: 0)
        let preset = InstrumentPresetV6(name: "Field", document: document)
        let data = try PresetDocumentWriter.encode(preset)
        XCTAssertEqual(try version(data), 15)
        XCTAssertEqual(try PresetV15Codec.decode(data).document.controller, document.controller)
        for encode in [PresetV14Codec.encode, PresetV10Codec.encode] {
            XCTAssertThrowsError(try encode(preset)) { XCTAssertTrue($0 is PresetFormat15Required, "\($0)") }
        }
        let relabelled = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"formatVersion\":15", with: "\"formatVersion\":14").utf8)
        guard case .failure = PresetDocumentReader.read(relabelled) else { return XCTFail("format 14 read a field") }
        // Codex S2 A: a huge finite radius in valid format-15 bytes is refused, not trapped.
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"inner\":0.4"))
        for huge in ["1e100", "-1e100"] {
            let bad = Data(text.replacingOccurrences(of: "\"inner\":0.4", with: "\"inner\":\(huge)").utf8)
            if case let .success(reading) = PresetDocumentReader.read(bad) {
                XCTAssertThrowsError(try CompiledControllerLayout(reading.replacing(document).controller, source: .controller(0), sumEndpoint: nil, established: []))
            }
        }
    }
}
