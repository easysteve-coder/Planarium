import XCTest
import PlanariumMusicCore
import PlanariumControllerCore
import PlanariumDomain
@testable import PlanariumPresets

/// Controller-layer migration proof (E1, `konzept-controller-ebenen.md` §10.2 (2)):
/// frozen presets in the old container are read by the current reader, compiled
/// and played through the pad engine with one fixed input script; the emitted
/// music events must equal the golden text recorded before the layer model.
/// Regenerate only on purpose: `PLANARIUM_WRITE_CONTROLLER_GOLDEN=1`.
final class ControllerReplayGoldenTests: XCTestCase {
    private var fixtures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/ControllerE1")
    }
    private var writing: Bool { ProcessInfo.processInfo.environment["PLANARIUM_WRITE_CONTROLLER_GOLDEN"] == "1" }
    private let session = UUID(uuidString: "E1000000-0000-0000-0000-0000000000AA")!

    // MARK: Input script

    /// Every kind of edge the pad knows, in a fixed order and time.
    private func script() -> [(Double, ControllerState)] {
        var steps: [(Double, ControllerState)] = []
        var t = 1.0
        func add(_ state: ControllerState) { steps.append((t, state)); t += 0.05 }
        let buttons: [ControllerElement] = [.cross, .circle, .square, .triangle, .dpadUp, .dpadRight, .dpadDown, .dpadLeft,
                                            .l1, .r1, .l3, .r3, .create, .options, .touchpadButton]
        for round in 0..<2 {  // twice: hold/toggle elements see their second entry
            for button in buttons { add(.init(pressed: [button])); add(.neutral) }
            add(.init(pressed: [.cross, .circle])); add(.init(pressed: [.circle])); add(.neutral)
            _ = round
        }
        for trigger: ControllerElement in [.l2, .r2] {
            for v in stride(from: 0.0, through: 1.0, by: 0.1) { add(.init(values: [trigger: v])) }
            for v in stride(from: 1.0, through: 0.0, by: -0.25) { add(.init(values: [trigger: v])) }
        }
        for stick: ControllerElement in [.leftStick, .rightStick] {
            for degrees in stride(from: 0.0, through: 720.0, by: 15.0) {  // two full turns
                let r = 0.9, a = degrees * .pi / 180
                add(.init(positions: [stick: ControllerPoint(x: r * sin(a), y: r * cos(a))]))
            }
            for wobble in [-6.0, 6.0, -6.0, 6.0, 30.0, -30.0] {  // across the sector seam at the top
                let a = wobble * .pi / 180
                add(.init(positions: [stick: ControllerPoint(x: 0.9 * sin(a), y: 0.9 * cos(a))]))
            }
            for r in [0.5, 0.35, 0.2, 0.0] { add(.init(positions: [stick: ControllerPoint(x: 0, y: r)])) }  // enter/exit radius
            add(.neutral)
        }
        for p in [(-0.8, 0.8), (0.0, 0.0), (0.8, -0.8), (0.3, 0.3)] {
            add(.init(positions: [.touchpad: ControllerPoint(x: p.0, y: p.1)]))
        }
        add(.neutral)
        add(.init(pressed: [.triangle]))  // left held for the end paths
        return steps
    }

    private func describe(_ events: [MusicEvent]) -> [String] { events.map { "\($0)" } }

    private func replay(_ document: InstrumentDocument) throws -> String {
        let established = try InstrumentCompiler.compile(document).outputClaims()
        let compiled = try CompiledControllerLayout(document.controller, source: .controller(0), sumEndpoint: 7, established: established)
        var engine = ControllerEngine()
        var lines = ["install " + describe(engine.install(compiled, at: 0)).joined(separator: " | ")]
        lines.append("connect " + describe(engine.apply(.connected(session: session, name: "DualSense"))).joined(separator: " | "))
        var sequence: UInt64 = 0x8000_0000
        lines.append("first " + describe(engine.apply(.state(session: session, sequence: sequence, time: 0.5, .neutral))).joined(separator: " | "))
        for (time, state) in script() {
            sequence += 1
            let out = describe(engine.apply(.state(session: session, sequence: sequence, time: time, state)))
            if !out.isEmpty { lines.append(String(format: "%.2f ", time) + out.joined(separator: " | ")) }
        }
        lines.append("color \(String(describing: engine.playingColor))")
        lines.append("panic " + describe(engine.panic()).joined(separator: " | "))
        sequence += 1
        lines.append("again " + describe(engine.apply(.state(session: session, sequence: sequence, time: 99, .init(pressed: [.triangle])))).joined(separator: " | "))
        lines.append("disconnect " + describe(engine.apply(.disconnected(session: session))).joined(separator: " | "))
        return lines.joined(separator: "\n") + "\n"
    }

    private func check(fixture: String) throws {
        let data = try Data(contentsOf: fixtures.appendingPathComponent("\(fixture).sickpreset.json"))
        let document = try PresetDocumentReader.read(data).get().replacing(FactoryPresetDocument.empty())
        XCTAssertFalse(document.controller.layers.isEmpty, "the fixture carries controller content")
        let text = try replay(document)
        let golden = fixtures.appendingPathComponent("\(fixture).events.txt")
        if writing { try text.write(to: golden, atomically: true, encoding: .utf8) }
        let expected = try String(contentsOf: golden, encoding: .utf8)
        XCTAssertGreaterThan(expected.split(separator: "\n").count, 40, "the script produces many events")
        XCTAssertEqual(text, expected, "\(fixture): controller events changed")
    }

    // MARK: Fixtures (old container, frozen)

    func testFactory02InTheOldFormatPlaysUnchanged() throws {
        if writing {
            let data = try XCTUnwrap(FactoryPresetLibrary.standard.data(named: FactoryPresetDocument.controllerFirstNotesName))
            try FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: true)
            try data.write(to: fixtures.appendingPathComponent("factory02-v6.sickpreset.json"))
        }
        try check(fixture: "factory02-v6")
    }

    func testEdgeCaseLayoutInTheOldFormatPlaysUnchanged() throws {
        if writing {
            try FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: true)
            try edgeCaseFixture().write(to: fixtures.appendingPathComponent("edge-cases-v6.sickpreset.json"))
        }
        try check(fixture: "edge-cases-v6")
    }

    /// Hold, toggle, legato, overlap, sector seam, angle scale, inverse CC,
    /// explicit endpoint, the same note on two elements and two layers on one element.
    private func edgeCaseFixture() throws -> Data {
        let blank = try PresetV6Codec.decode(XCTUnwrap(FactoryPresetLibrary.standard.data(named: "Factory 00 Blank Channel"))).document
        var document = blank
        let strip = try XCTUnwrap(blank.channels.first).id
        var n = 0
        func id() -> UUID { n += 1; return UUID(uuidString: String(format: "E1000000-0000-0000-0000-%012X", n))! }
        func au(_ channel: UInt8) -> SpatialRoutingTarget { .audioUnitNote(channel: channel, stripID: strip) }
        func layer(_ element: ControllerElement, _ zone: ControllerZone = .whole, _ target: SpatialRoutingTarget, _ program: SpatialValueProgram,
                   endpoint: Int32? = nil, active: Bool = true) -> ControllerLayer {
            ControllerLayer(id: id(), name: element.displayName, color: .orange, element: element, zone: zone,
                                 routing: SpatialRouting(id: id(), target: target, program: program), midiEndpointID: endpoint, isActive: active)
        }
        let cMajor = SpatialScale.major
        document.controller = ControllerDocument(layers: [
            layer(.cross, .whole, au(0), .singleNote(note: 60, velocity: 100, transition: .holdUntilNext)),
            layer(.circle, .whole, au(0), .singleNote(note: 62, velocity: 100, transition: .toggle)),
            layer(.square, .whole, au(0), .singleNote(note: 60, velocity: 80, transition: .retrigger)),  // same note as cross
            layer(.triangle, .whole, au(0), .chord(notes: [64, 67, 71], velocity: 90, transition: .legato)),
            layer(.triangle, .whole, au(1), .singleNote(note: 40, velocity: 90, transition: .overlap(milliseconds: 35))),  // 2nd layer on one element
            layer(.dpadUp, .whole, .midiNote(channel: 2), .singleNote(note: 72, velocity: 70, transition: .retrigger), endpoint: 42),
            layer(.dpadDown, .whole, .midiNote(channel: 2), .singleNote(note: 73, velocity: 70, transition: .retrigger), active: false),
            layer(.r2, .whole, .midiCC(channel: 3, controller: 74),
                  .continuous(minimum: 1, maximum: 0, directionDegrees: 0, curve: .linear)),  // inverse CC
            layer(.l2, .whole, .midiPitchBend(channel: 3), .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .easeIn)),
            layer(.leftStick, .sector(index: 0, count: 4), au(0), .singleNote(note: 48, velocity: 100, transition: .retrigger)),
            layer(.leftStick, .sector(index: 1, count: 4), au(0), .singleNote(note: 50, velocity: 100, transition: .holdUntilNext)),
            layer(.leftStick, .sector(index: 2, count: 8), au(0), .singleNote(note: 52, velocity: 100, transition: .toggle)),
            layer(.leftStick, .sector(index: 3, count: 4), .midiCC(channel: 4, controller: 1),
                  .continuous(minimum: 0, maximum: 1, directionDegrees: 90, curve: .linear)),
            layer(.rightStick, .whole, au(0), .scale(rootMIDINote: 60, lowestMIDINote: 60, highestMIDINote: 84, scale: cMajor,
                                                      directionDegrees: 0, ascending: true, transition: .legato)),
            layer(.touchpad, .whole, .midiCC(channel: 5, controller: 11),
                  .continuous(minimum: 0, maximum: 1, directionDegrees: 45, curve: .easeOut)),
        ], triggerThreshold: 0.15, sectorHysteresisDegrees: 10)
        return try PresetDocumentWriter.encode(InstrumentPresetV6(name: "E1 Edge Cases", document: document))
    }
}
