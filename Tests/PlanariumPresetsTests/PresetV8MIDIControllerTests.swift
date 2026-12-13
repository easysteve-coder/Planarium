import XCTest
import PlanariumDomain
import PlanariumControllerCore
@testable import PlanariumPresets

/// MIDI controller sources in the document (format 8, stage 2b): only format 8
/// carries them, full presets and templates alike; invalid sources are refused.
final class PresetV8MIDIControllerTests: XCTestCase {
    private let sourceID = UUID(uuidString: "18000000-0000-0000-0000-0000000000A1")!

    private func note(_ n: Int, _ t: SpatialNoteTransition = .retrigger) -> SpatialRouting {
        .init(target: .midiNote(channel: 0), program: .singleNote(note: n, velocity: 90, transition: t))
    }
    private func layout() -> MIDIControllerLayout {
        let sweep = SpatialRouting(target: .midiCC(channel: 0, controller: 74), program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear))
        let bend = SpatialRouting(target: .midiCC(channel: 0, controller: 1), program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear))
        return .init(id: sourceID, name: "FCB1010", assignments: [
            .init(name: "Pedal 1", color: .green, address: .init(channel: 0, message: .note(36)), mode: .gate, routing: note(60)),
            .init(name: "Expression", color: .blue, address: .init(channel: 0, message: .controlChange(7)), mode: .continuous, routing: sweep),
            .init(name: "Patch 4", color: .orange, address: .init(channel: 1, message: .programChange(3)), mode: .impulse,
                  routing: note(64, .holdUntilNext), midiEndpointID: 4711),
            .init(name: "Bend", color: .purple, address: .init(channel: 15, message: .pitchBend), mode: .continuous, routing: bend, isActive: false),
        ])
    }
    private func document(_ sources: [MIDIControllerLayout]) throws -> InstrumentDocument {
        let layer = SpatialDocumentLayer(id: UUID(), name: "L", color: .orange, isVisible: true, isActive: true, isLocked: false, isSoloed: false,
                                         cells: [PolarDeviceLattice(ring: 60, sector: 180)!], routings: [note(48)], cellOverrides: [:])
        var document = InstrumentDocument(spatial: try SpatialDocument(latticeVersion: .polarDeviceV2, layers: [layer], selectedLayerID: layer.id),
                                          revision: .init(session: UUID(), counter: 1))
        document.midiControllers = sources
        return document
    }
    private func root(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testASourceNeedsFormat8AndRoundTripsInFullPresetsAndTemplates() throws {
        for includesChannel in [true, false] {
            let original = try document([layout()])
            let data = try PresetDocumentWriter.encode(.init(name: "FCB", document: original, includesChannel: includesChannel))
            XCTAssertEqual(try root(data)["formatVersion"] as? Int, 8, "template \(!includesChannel)")
            let read = try PresetDocumentReader.read(data).get().replacing(try document([]))
            XCTAssertEqual(read.midiControllers, original.midiControllers, "template \(!includesChannel)")
            // The same bytes under version 7 are refused, never read without the source.
            let relabelled = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"formatVersion\":8", with: "\"formatVersion\":7")
            guard case .failure = PresetDocumentReader.read(Data(relabelled.utf8)) else { return XCTFail("v7 with a MIDI source") }
        }
    }

    func testWithoutSourcesTheBytesStayUnchanged() throws {
        let preset = InstrumentPresetV6(name: "Old", document: try document([]))
        XCTAssertEqual(try PresetDocumentWriter.encode(preset), try PresetV6Codec.encode(preset))
        XCTAssertFalse(String(decoding: try PresetDocumentWriter.encode(preset), as: UTF8.self).contains("midiControllers"))
    }

    func testTheExplicitOlderEncodersRefuseInsteadOfDropping() throws {
        let preset = InstrumentPresetV6(name: "New", document: try document([layout()]))
        XCTAssertThrowsError(try PresetV6Codec.encode(preset)) { XCTAssertTrue($0 is PresetFormat8Required, "\($0)") }
        XCTAssertThrowsError(try PresetV7Codec.encode(preset)) { XCTAssertTrue($0 is PresetFormat8Required, "\($0)") }
    }

    func testTheAddressWireFormIsExplicit() throws {
        let data = try PresetDocumentWriter.encode(.init(name: "FCB", document: try document([layout()])))
        let sources = try XCTUnwrap((try root(data)["document"] as? [String: Any])?["midiControllers"] as? [[String: Any]])
        let addresses = try XCTUnwrap(sources.first?["assignments"] as? [[String: Any]]).compactMap { $0["address"] as? [String: Any] }
        XCTAssertEqual(addresses.map { $0["kind"] as? String }, ["note", "cc", "program", "pitchBend"])
        XCTAssertEqual(addresses.map { $0["number"] as? Int }, [36, 7, 3, nil])
        XCTAssertEqual(addresses.map { $0["channel"] as? Int }, [0, 0, 1, 15])
        let bad = Data(#"{"channel":0,"kind":"pitchBend","number":3}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(MIDIControlAddress.self, from: bad))
        XCTAssertThrowsError(try JSONDecoder().decode(MIDIControlAddress.self, from: Data(#"{"channel":0,"kind":"sysex","number":3}"#.utf8)))
    }

    /// Each refusal is a real reading of a written file, not only the validator.
    func testInvalidSourcesAreRefusedOnWriteAndRead() throws {
        var badMode = layout(); badMode.assignments[0].mode = .continuous      // a note has no value
        var badChannel = layout(); badChannel.assignments[0].address.channel = 16
        var heldImpulse = layout(); heldImpulse.assignments[2].routing = note(64)  // impulse without release
        var sameAssignment = layout(); sameAssignment.assignments[1].id = sameAssignment.assignments[0].id
        var second = layout(); second.name = "Twin"
        var full = layout()
        full.assignments = (0..<(CompiledMIDIControllerLayout.maximumAssignments + 1)).map { n in
            .init(name: "k", color: .green, address: .init(channel: 0, message: .note(UInt8(n % 128))), mode: .gate, routing: note(60))
        }
        let many = (0...CompiledMIDIControllerLayout.maximumSources).map { _ in MIDIControllerLayout(name: "x") }
        let cases: [(String, [MIDIControllerLayout])] = [
            ("mode", [badMode]), ("channel", [badChannel]), ("impulse", [heldImpulse]),
            ("assignment id", [sameAssignment]), ("source id", [layout(), second]),
            ("assignments", [full]), ("sources", many),
        ]
        let valid = try PresetDocumentWriter.encode(.init(name: "FCB", document: try document([layout()])))
        for (name, sources) in cases {
            let preset = InstrumentPresetV6(name: "Bad", document: try document(sources))
            XCTAssertThrowsError(try PresetDocumentWriter.encode(preset), name)
            // Splice the invalid sources into valid bytes and read them back.
            var file = try root(valid), body = try XCTUnwrap(file["document"] as? [String: Any])
            let encoder = JSONEncoder(); encoder.userInfo[.presetFormat8Allowed] = true
            body["midiControllers"] = try JSONSerialization.jsonObject(with: try encoder.encode(sources))
            file["document"] = body
            guard case .failure = PresetDocumentReader.read(try JSONSerialization.data(withJSONObject: file)) else {
                return XCTFail("\(name) must be refused on read")
            }
        }
    }

    /// A preset replaces the instrument: loading an older one never keeps the
    /// live MIDI sources (as with the game controller assignments).
    func testOlderPresetsReplaceTheLiveSources() throws {
        let live = try document([layout()])
        let v5 = try PresetV5Codec.encode(.init(name: "Old", document: try document([])))
        XCTAssertEqual(try PresetDocumentReader.read(v5).get().replacing(live).midiControllers, [])
        let v4 = try PresetDocumentReader.read(Data(FrozenPresetV4Fixtures.record.utf8)).get()
        XCTAssertEqual(try v4.replacing(live).midiControllers, [])
    }
}
