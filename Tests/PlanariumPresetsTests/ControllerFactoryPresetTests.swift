import XCTest
import PlanariumDomain
import PlanariumMusicCore
import PlanariumControllerCore
@testable import PlanariumPresets

/// The controller factory preset is built from the blank factory channel by
/// production code and must equal its resource byte for byte. Regenerate with
/// `PLANARIUM_WRITE_FACTORY=1 swift test --filter ControllerFactoryPresetTests`.
final class ControllerFactoryPresetTests: XCTestCase {
    private var resources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/PlanariumPresets/Resources")
    }

    private func built() throws -> Data {
        let blank = try PresetV6Codec.decode(XCTUnwrap(FactoryPresetLibrary.standard.data(named: "Factory 00 Blank Channel"))).document
        let document = try FactoryPresetDocument.controllerFirstNotes(from: blank)
        return try PresetDocumentWriter.encode(InstrumentPresetV6(name: FactoryPresetDocument.controllerFirstNotesName, document: document))
    }

    func testResourceIsTheBuiltPresetByteForByte() throws {
        let data = try built()
        let url = resources.appendingPathComponent("\(FactoryPresetDocument.controllerFirstNotesName).planarium.json")
        if ProcessInfo.processInfo.environment["PLANARIUM_WRITE_FACTORY"] == "1" { try data.write(to: url) }
        XCTAssertEqual(FactoryPresetLibrary.standard.data(named: FactoryPresetDocument.controllerFirstNotesName), data)
        XCTAssertEqual(try built(), data, "fixed identifiers: the build is reproducible")
    }

    func testPresetPlaysAtOnceOnTheBuiltInInstrumentAndValidates() throws {
        let data = try XCTUnwrap(FactoryPresetLibrary.standard.data(named: FactoryPresetDocument.controllerFirstNotesName))
        let document = try PresetDocumentReader.read(data).get().replacing(FactoryPresetDocument.empty())
        let strip = try XCTUnwrap(document.channels.first)
        XCTAssertEqual(strip.instrument?.identity.componentSubType, 0x646C7320, "Apple DLSMusicDevice, always installed")
        let layout = document.controller
        XCTAssertEqual(Set(layout.layers.map(\.element)).count, layout.layers.count, "one assignment per element")
        XCTAssertEqual(layout.layers.filter { $0.routing.target.midiChannel == 9 }.count, 5, "drums on GM channel 10; L1 is sustain, not crash")
        XCTAssertTrue(layout.layers.contains { $0.element == .rightStick })
        XCTAssertEqual(layout.layers.filter { [.dpadUp, .dpadDown, .dpadLeft, .dpadRight].contains($0.element) }.count, 4)
        XCTAssertTrue(layout.layers.allSatisfy { $0.routing.target.stripID == strip.id })
        let compiled = try InstrumentCompiler.compile(document)
        XCTAssertNoThrow(try CompiledControllerLayout(layout, source: .controller(0), sumEndpoint: nil, established: compiled.outputClaims()))
        let conflicts = try CompiledControllerLayout(layout, source: .controller(0), sumEndpoint: nil, established: compiled.outputClaims()).conflicts
        XCTAssertTrue(conflicts.isEmpty, "nothing of the pad is silenced by the scanner")
    }

    /// Owner run 21.11. (found with Diatonic Duo): the melody never ends a held
    /// d-pad chord, because it sits on its own MIDI channel.
    func testTheMelodyNeverEndsAHeldChord() throws {
        let data = try XCTUnwrap(FactoryPresetLibrary.standard.data(named: FactoryPresetDocument.controllerFirstNotesName))
        let document = try PresetDocumentReader.read(data).get().replacing(FactoryPresetDocument.empty())
        let compiled = try CompiledControllerLayout(document.controller, source: .controller(0), sumEndpoint: nil,
                                                    established: try InstrumentCompiler.compile(document).outputClaims())
        let session = UUID()
        var engine = ControllerEngine(), sequence: UInt64 = 0x8000_0000
        _ = engine.install(compiled, at: 0)
        _ = engine.apply(.connected(session: session, name: "DualSense"))
        _ = engine.apply(.state(session: session, sequence: sequence, time: 0, .neutral))
        func step(_ state: ControllerState, _ time: Double) -> [MusicEvent] {
            sequence += 1; return engine.apply(.state(session: session, sequence: sequence, time: time, state))
        }
        let chord = step(.init(pressed: [.dpadDown]), 1).filter { if case .noteOn = $0 { return true }; return false }
        XCTAssertEqual(chord.count, 3)
        _ = step(.neutral, 1.1)
        let melody = step(.init(positions: [.rightStick: ControllerPoint(x: 0, y: 0.9)]), 1.2)
        XCTAssertFalse(melody.contains { if case .noteOff = $0 { return true }; return false }, "no chord note ends: \(melody)")
        XCTAssertEqual(engine.soundingNoteCount, 4, "held chord plus one melody note")
    }
}
