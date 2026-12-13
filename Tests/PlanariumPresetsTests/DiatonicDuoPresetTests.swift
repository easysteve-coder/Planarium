import XCTest
import PlanariumMusicCore
import PlanariumControllerCore
import PlanariumDomain
@testable import PlanariumPresets

/// „Diatonic Duo“ is built from the blank factory channel by production code and
/// equals its resource byte for byte; a fixed playing script through the real
/// pad engine proves harmony and melody stay apart. Regenerate with
/// `PLANARIUM_WRITE_FACTORY=1 swift test --filter DiatonicDuoPresetTests`.
final class DiatonicDuoPresetTests: XCTestCase {
    private let session = UUID(uuidString: "D0000000-0000-0000-0000-0000000000AA")!
    private var resources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/PlanariumPresets/Resources")
    }

    private func built() throws -> Data {
        let blank = try PresetV6Codec.decode(XCTUnwrap(FactoryPresetLibrary.standard.data(named: "Factory 00 Blank Channel"))).document
        let document = try FactoryPresetDocument.diatonicDuo(from: blank)
        return try PresetDocumentWriter.encode(InstrumentPresetV6(name: FactoryPresetDocument.diatonicDuoName, document: document,
                                                                  summary: FactoryPresetDocument.diatonicDuoSummary))
    }

    private func shipped() throws -> InstrumentDocument {
        let data = try XCTUnwrap(FactoryPresetLibrary.standard.data(named: FactoryPresetDocument.diatonicDuoName))
        return try PresetDocumentReader.read(data).get().replacing(FactoryPresetDocument.empty())
    }

    func testResourceIsTheBuiltPresetByteForByte() throws {
        let data = try built()
        let url = resources.appendingPathComponent("\(FactoryPresetDocument.diatonicDuoName).planarium.json")
        if ProcessInfo.processInfo.environment["PLANARIUM_WRITE_FACTORY"] == "1" { try data.write(to: url) }
        XCTAssertEqual(FactoryPresetLibrary.standard.data(named: FactoryPresetDocument.diatonicDuoName), data)
        XCTAssertEqual(try built(), data, "fixed identifiers: the build is reproducible")
        XCTAssertEqual(FactoryPresetLibrary.standard.catalog?.entries.first { $0.name == FactoryPresetDocument.diatonicDuoName }?.source,
                       .controller)
    }

    /// The chord pitches come from the scale: every pitch is in C major and
    /// the qualities are major, major, major, minor (I, IV, V, vi).
    func testChordsAreTheDiatonicTriadsOfTheScale() throws {
        let document = try shipped()
        let scale = Set(SpatialScale.major.semitoneOffsets)
        let expected: [(ControllerElement, String, Int, Int)] = [(.dpadUp, "C", 0, 4), (.dpadLeft, "F", 5, 4),
                                                                (.dpadRight, "G", 7, 4), (.dpadDown, "Am", 9, 3)]
        for (element, name, rootClass, third) in expected {
            let layer = try XCTUnwrap(document.controller.layers.first { $0.element == element }, name)
            XCTAssertEqual(layer.name, name)
            guard case let .chord(notes, _, transition) = layer.routing.program else { XCTFail(name); continue }
            XCTAssertEqual(transition, .holdUntilNext)
            XCTAssertTrue(notes.allSatisfy { scale.contains($0 % 12) }, "\(name): \(notes)")
            XCTAssertEqual(notes[0] % 12, rootClass, name)
            XCTAssertEqual(notes.map { $0 - notes[0] }, [0, third, 7], name)
            XCTAssertTrue((48...64).contains(notes[0]) && notes.allSatisfy { $0 < 72 }, "\(name) sits around C3: \(notes)")
        }
        guard case let .scale(root, low, high, scaleKind, _, _, _) = try XCTUnwrap(document.controller.layers.first { $0.element == .rightStick }).routing.program
        else { return XCTFail("melody") }
        XCTAssertEqual([root, low, high], [60, 60, 72]); XCTAssertEqual(scaleKind, .major)
    }

    func testPresetValidatesOnTwoBuiltInStripsWithoutConflicts() throws {
        let document = try shipped()
        XCTAssertFalse(document.controller.layers.contains(where: \.needsFormat10), "a format-6 factory file like Factory 02")
        XCTAssertEqual(document.channels.map(\.name), ["Chords", "Melody"])
        XCTAssertTrue(document.channels.allSatisfy { $0.instrument?.identity.componentSubType == 0x646C7320 }, "Apple DLSMusicDevice")
        let compiled = try InstrumentCompiler.compile(document)
        let layout = try CompiledControllerLayout(document.controller, source: .controller(0), sumEndpoint: nil, established: compiled.outputClaims())
        XCTAssertTrue(layout.conflicts.isEmpty)
        XCTAssertEqual(Set(document.controller.layers.map(\.element)).count, document.controller.layers.count, "one layer per element")
        XCTAssertFalse(document.controller.layers.contains { [.cross, .circle, .square, .triangle, .touchpad].contains($0.element) },
                       "face buttons and touchpad stay free")
    }

    // MARK: Simulated playing

    private func play(_ document: InstrumentDocument) throws -> (ControllerEngine, (inout ControllerEngine, ControllerState, Double) -> [String]) {
        let names = Dictionary(uniqueKeysWithValues: document.channels.map { ($0.id, $0.name) })
        let compiled = try CompiledControllerLayout(document.controller, source: .controller(0), sumEndpoint: nil,
                                                    established: try InstrumentCompiler.compile(document).outputClaims())
        var engine = ControllerEngine()
        _ = engine.install(compiled, at: 0)
        _ = engine.apply(.connected(session: session, name: "DualSense"))
        _ = engine.apply(.state(session: session, sequence: 0x8000_0000, time: 0, .neutral))
        var sequence: UInt64 = 0x8000_0000
        let step: (inout ControllerEngine, ControllerState, Double) -> [String] = { engine, state, time in
            sequence += 1
            return Self.describe(engine.apply(.state(session: self.session, sequence: sequence, time: time, state)), names: names)
        }
        return (engine, step)
    }

    static func describe(_ events: [MusicEvent], names: [UUID: String]) -> [String] {
        events.compactMap { event in
            func strip(_ d: SpatialOutputDestination) -> String { d.stripID.flatMap { names[$0] } ?? "?" }
            switch event {
            case let .noteOn(d, _, n): return "on \(strip(d)) \(n.number)"
            case let .noteOff(d, _, n): return "off \(strip(d)) \(n.number)"
            case let .midiValue(d, target, value):
                guard case let .audioUnitCC(_, cc, _) = target else { return "value \(target)" }
                return "cc \(strip(d)) \(cc)=" + String(format: "%.2f", value)
            case let .scalar(_, target, value):
                guard case let .audioUnitCC(_, cc, id) = target else { return "scalar \(target)" }
                return "cc \(names[id] ?? "?") \(cc)=" + String(format: "%.2f", value)
            default: return "\(event)"
            }
        }
    }

    private func stick(_ degrees: Double) -> ControllerState {
        let a = degrees * .pi / 180
        return .init(positions: [.rightStick: ControllerPoint(x: 0.9 * cos(a), y: 0.9 * sin(a))])
    }

    /// Chord chosen → held after release → the melody plays on its own strip
    /// without touching the chord → the next chord replaces it → L2/R2 return
    /// to their rest values → Panic and a disconnect end everything.
    func testAPlayedPassageKeepsHarmonyAndMelodyApart() throws {
        let document = try shipped()
        var (engine, step) = try play(document)
        XCTAssertEqual(step(&engine, .init(pressed: [.dpadUp]), 1), ["on Chords 48", "on Chords 52", "on Chords 55"])
        XCTAssertEqual(step(&engine, .neutral, 1.1), [], "the chord holds after release")
        let melody = step(&engine, stick(90), 1.2)
        XCTAssertEqual(melody.count, 1); XCTAssertTrue(melody[0].hasPrefix("on Melody "), "\(melody)")
        XCTAssertFalse(step(&engine, stick(0), 1.3).contains { $0.contains("Chords") }, "the melody never ends the held chord")
        XCTAssertEqual(engine.soundingNoteCount, 4)
        let next = step(&engine, .init(pressed: [.dpadLeft], positions: stick(0).positions), 1.4)
        XCTAssertEqual(next.filter { $0.contains("Chords") }, ["off Chords 48", "off Chords 52", "off Chords 55",
                                                                "on Chords 53", "on Chords 57", "on Chords 60"])
        XCTAssertFalse(next.contains { $0.contains("Melody") }, "a chord change leaves the melody alone")
        _ = step(&engine, .neutral, 1.5)
        XCTAssertEqual(engine.soundingNoteCount, 3, "the stick returned: only the held F chord sounds")
        // Triggers: L2 darkens the chords, R2 softens the melody; both come back to rest.
        let l2 = step(&engine, .init(values: [.l2: 1]), 1.6)
        XCTAssertEqual(l2.last, "cc Chords 74=0.15")
        XCTAssertEqual(step(&engine, .neutral, 1.7).last, "cc Chords 74=0.50", "rest = the instrument's centre brightness")
        XCTAssertEqual(step(&engine, .init(values: [.r2: 1]), 1.8).last, "cc Melody 11=0.40")
        XCTAssertEqual(step(&engine, .neutral, 1.9).last, "cc Melody 11=1.00", "rest = full expression")
        XCTAssertEqual(engine.soundingNoteCount, 3, "the triggers never end the chord")
        let names = Dictionary(uniqueKeysWithValues: document.channels.map { ($0.id, $0.name) })
        XCTAssertEqual(Self.describe(engine.panic(), names: names).filter { $0.hasPrefix("off") }.sorted(),
                       ["off Chords 53", "off Chords 57", "off Chords 60"])
        XCTAssertEqual(engine.soundingNoteCount, 0)
    }

    /// A d-pad diagonal is two presses at once: still one chord sounds, never
    /// two. The full stream Up → Up+Left → Up → neutral → Right+Down (Codex 21.11.).
    func testADpadDiagonalNeverStacksTwoChords() throws {
        var (engine, step) = try play(try shipped())
        XCTAssertEqual(step(&engine, .init(pressed: [.dpadUp]), 1), ["on Chords 48", "on Chords 52", "on Chords 55"])
        XCTAssertEqual(step(&engine, .init(pressed: [.dpadUp, .dpadLeft]), 1.1),
                       ["off Chords 48", "off Chords 52", "off Chords 55", "on Chords 53", "on Chords 57", "on Chords 60"],
                       "the fresh press wins: F replaces C")
        XCTAssertEqual(step(&engine, .init(pressed: [.dpadUp]), 1.2), [], "letting go of Left while Up stays held: nothing new")
        XCTAssertEqual(step(&engine, .neutral, 1.3), [], "F rings on")
        XCTAssertEqual(engine.soundingNoteCount, 3)
        let both = step(&engine, .init(pressed: [.dpadRight, .dpadDown]), 1.4)
        XCTAssertEqual(both.filter { $0.hasPrefix("off") }, ["off Chords 53", "off Chords 57", "off Chords 60"])
        XCTAssertEqual(both.filter { $0.hasPrefix("on") }.count, 3, "both at once from rest: exactly one chord")
        XCTAssertEqual(engine.soundingNoteCount, 3)
    }

    func testTheShortCardNamesEveryPlayedControl() throws {
        let data = try XCTUnwrap(FactoryPresetLibrary.standard.data(named: FactoryPresetDocument.diatonicDuoName))
        let summary = try JSONDecoder().decode(InstrumentPresetV6.self, from: data).summary
        for word in ["D-pad", "Right stick", "L2", "R2", "Panic"] { XCTAssertTrue(summary.contains(word), word) }
    }

    /// A preset change under a held chord ends it; nothing of the old preset strikes later.
    func testReplacingThePresetUnderAHeldChordReleasesIt() throws {
        let document = try shipped()
        var (engine, step) = try play(document)
        _ = step(&engine, .init(pressed: [.dpadDown]), 1)
        _ = step(&engine, .neutral, 1.1)
        XCTAssertEqual(engine.soundingNoteCount, 3)
        let empty = try CompiledControllerLayout(.init(), source: .controller(0), sumEndpoint: nil)
        let names = Dictionary(uniqueKeysWithValues: document.channels.map { ($0.id, $0.name) })
        XCTAssertEqual(Self.describe(engine.install(empty, at: 1.2), names: names).sorted(), ["off Chords 57", "off Chords 60", "off Chords 64"])
        XCTAssertEqual(engine.soundingNoteCount, 0)
    }
}
