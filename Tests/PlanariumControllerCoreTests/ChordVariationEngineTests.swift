import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerCore

/// VARIATION V2: a gesture layer varies chord layers of the same pad while it
/// plays; the stored base form never changes, and letting go returns to it.
final class ChordVariationEngineTests: XCTestCase {
    private let strip = UUID(uuidString: "7B000000-0000-0000-0000-0000000000A1")!
    private let session = UUID(uuidString: "7B000000-0000-0000-0000-0000000000AA")!
    private let cMajor = ChordKey(tonic: 0, scale: .major)
    private var sequence: UInt64 = 0x8000_0000

    private func chord(_ element: ControllerElement, _ notes: [Int], root: Int, _ transition: SpatialNoteTransition = .holdUntilNext,
                       context: Bool = true) -> ControllerLayer {
        .init(name: element.displayName, color: .blue, element: element,
              routing: .init(target: .audioUnitNote(channel: 0, stripID: strip), program: .chord(notes: notes, velocity: 90, transition: transition)),
              chordContext: context ? .init(root: root, key: cMajor) : nil)
    }
    private func gesture(_ element: ControllerElement, _ kind: ChordVariation, _ targets: [ControllerLayer]) -> ControllerLayer {
        .init(name: kind.title, color: .orange, element: element,
              routing: .init(target: .chordVariation(kind: kind, targetLayers: targets.map(\.id)), program: .constant(1)))
    }
    private func started(_ layers: [ControllerLayer]) throws -> ControllerEngine {
        var engine = ControllerEngine()
        _ = engine.install(try CompiledControllerLayout(.init(layers: layers), source: .controller(0), sumEndpoint: nil), at: 0)
        _ = engine.apply(.connected(session: session, name: "Pad"))
        _ = engine.apply(.state(session: session, sequence: sequence, time: 0, .neutral))
        return engine
    }
    private func report(_ engine: inout ControllerEngine, _ state: ControllerState, at time: Double) -> [String] {
        sequence += 1
        return text(engine.apply(.state(session: session, sequence: sequence, time: time, state)))
    }
    private func text(_ events: [MusicEvent]) -> [String] {
        events.compactMap {
            switch $0 {
            case let .noteOn(_, _, note): return "on \(note.number)"
            case let .noteOff(_, _, note): return "off \(note.number)"
            default: return nil
            }
        }
    }
    private func stick(_ x: Double, _ y: Double) -> ControllerState { .init(positions: [.leftStick: .init(x: x, y: y)]) }

    /// The owner's lead: hold a chord → move the stick → the chord varies →
    /// stick back → the original chord. Only the differences sound.
    func testHoldAChordMoveTheStickAndComeBack() throws {
        let c = chord(.dpadUp, [48, 52, 55], root: 0)
        var engine = try started([gesture(.leftStick, .sus4, [c]), c])
        XCTAssertEqual(report(&engine, .init(pressed: [.dpadUp]), at: 1), ["on 48", "on 52", "on 55"])
        XCTAssertEqual(report(&engine, .neutral, at: 1.1), [], "Hold: rings on")
        XCTAssertEqual(report(&engine, stick(0, 0.9), at: 1.2), ["off 52", "on 53"], "Csus4")
        XCTAssertEqual(report(&engine, stick(0.2, 0.9), at: 1.3), [], "moving within the gesture: nothing")
        XCTAssertEqual(report(&engine, stick(0, 0), at: 1.4), ["off 53", "on 52"], "back to C")
        XCTAssertEqual(engine.soundingNoteCount, 3)
    }

    /// The chord key stays pressed while the gesture comes and goes.
    func testAPressedChordVariesWithoutANewStrike() throws {
        let c = chord(.dpadUp, [48, 52, 55], root: 0)
        var engine = try started([gesture(.l1, .diatonicSeventh, [c]), c])
        _ = report(&engine, .init(pressed: [.dpadUp]), at: 1)
        XCTAssertEqual(report(&engine, .init(pressed: [.dpadUp, .l1]), at: 1.1), ["on 59"], "Cmaj7")
        XCTAssertEqual(report(&engine, .init(pressed: [.dpadUp, .l1]), at: 1.2), [])
        XCTAssertEqual(report(&engine, .init(pressed: [.dpadUp]), at: 1.3), ["off 59"])
        XCTAssertEqual(report(&engine, .init(pressed: [.dpadUp]), at: 1.4), [], "still pressed: no new Hold entry")
    }

    /// A chord struck while the gesture plays starts in the variation (no base
    /// form first); a silent target produces no note at all.
    func testAFreshStrikeStartsVariedAndASilentTargetStaysSilent() throws {
        let c = chord(.dpadUp, [48, 52, 55], root: 0), f = chord(.dpadLeft, [53, 57, 60], root: 5)
        var engine = try started([gesture(.l1, .sus4, [c, f]), c, f])
        XCTAssertEqual(report(&engine, .init(pressed: [.l1]), at: 1), [], "nothing sounds: nothing to vary")
        XCTAssertEqual(report(&engine, .init(pressed: [.l1, .dpadLeft]), at: 1.1), ["on 53", "on 58", "on 60"], "Fsus4 directly")
        XCTAssertEqual(report(&engine, .init(pressed: [.dpadLeft]), at: 1.2), ["off 58", "on 57"], "back to F")
    }

    /// The upper open gesture wins a target; when it leaves, a lower one still held takes over.
    func testTheUpperGestureWinsAndTheLowerTakesOver() throws {
        let c = chord(.dpadUp, [48, 52, 55], root: 0)
        var engine = try started([gesture(.l1, .sus4, [c]), gesture(.r1, .inversion1, [c]), c])
        _ = report(&engine, .init(pressed: [.dpadUp]), at: 1)
        _ = report(&engine, .neutral, at: 1.05)
        XCTAssertEqual(report(&engine, .init(pressed: [.r1]), at: 1.1), ["off 48", "on 60"], "E–G–C")
        XCTAssertEqual(report(&engine, .init(pressed: [.r1, .l1]), at: 1.2).sorted(), ["off 52", "off 60", "on 48", "on 53"], "L1 above wins: Csus4")
        XCTAssertEqual(report(&engine, .init(pressed: [.r1]), at: 1.3).sorted(), ["off 48", "off 53", "on 52", "on 60"], "L1 gone: R1 again")
        XCTAssertEqual(report(&engine, .neutral, at: 1.4).sorted(), ["off 60", "on 48"])
    }

    /// Panic and disconnect end what sounds without a single new note; a held
    /// gesture stays silent until released.
    func testPanicAndDisconnectNeverStrikeAndAHeldGestureWaits() throws {
        let c = chord(.dpadUp, [48, 52, 55], root: 0)
        var engine = try started([gesture(.l1, .sus4, [c]), c])
        _ = report(&engine, .init(pressed: [.dpadUp]), at: 1)
        _ = report(&engine, .init(pressed: [.l1]), at: 1.1)
        let panic = text(engine.panic())
        XCTAssertEqual(panic.sorted(), ["off 48", "off 53", "off 55"])
        XCTAssertEqual(report(&engine, .init(pressed: [.l1]), at: 1.2), [], "the held gesture is blocked")
        _ = report(&engine, .neutral, at: 1.3)
        XCTAssertEqual(report(&engine, .init(pressed: [.dpadUp, .l1]), at: 1.4), ["on 48", "on 53", "on 55"], "released and pressed again: it acts")
        let gone = text(engine.apply(.disconnected(session: session)))
        XCTAssertEqual(gone.sorted(), ["off 48", "off 53", "off 55"], "loss of the pad: offs only, never the base form")
    }

    /// A newly installed gesture already held waits for its release; an
    /// unchanged reinstall (a rename) changes nothing that sounds.
    func testInstallingKeepsAVariationAndNeverStartsAHeldOne() throws {
        let c = chord(.dpadUp, [48, 52, 55], root: 0)
        var sus = gesture(.l1, .sus4, [c])
        var engine = try started([c])
        _ = report(&engine, .init(pressed: [.dpadUp, .l1]), at: 1)
        XCTAssertEqual(text(engine.install(try CompiledControllerLayout(.init(layers: [sus, c]), source: .controller(0), sumEndpoint: nil), at: 1.1)), [],
                       "a gesture installed while held waits")
        XCTAssertEqual(report(&engine, .init(pressed: [.dpadUp, .l1]), at: 1.2), [])
        _ = report(&engine, .init(pressed: [.dpadUp]), at: 1.3)
        XCTAssertEqual(report(&engine, .init(pressed: [.dpadUp, .l1]), at: 1.4), ["off 52", "on 53"])
        sus.name = "Suspended"
        XCTAssertEqual(text(engine.install(try CompiledControllerLayout(.init(layers: [sus, c]), source: .controller(0), sumEndpoint: nil), at: 1.5)), [],
                       "a rename is no musical change")
        XCTAssertEqual(report(&engine, .init(pressed: [.dpadUp, .l1]), at: 1.6), [])
        XCTAssertEqual(text(engine.install(try CompiledControllerLayout(.init(layers: [c]), source: .controller(0), sumEndpoint: nil), at: 1.7)),
                       ["off 53", "on 52"], "the gesture leaves: the sounding chord returns to its base")
    }

    /// A scene that mutes the gesture returns a sounding target to its base;
    /// a target that leaves ends without any intermediate base notes.
    func testScenesReturnOrEndWithoutIntermediateNotes() throws {
        let c = chord(.dpadUp, [48, 52, 55], root: 0)
        let sus = gesture(.l1, .sus4, [c])
        var engine = try started([sus, c])
        _ = report(&engine, .init(pressed: [.dpadUp]), at: 1)
        _ = report(&engine, .init(pressed: [.l1]), at: 1.1)
        XCTAssertEqual(text(engine.selectScene([c.id], at: 1.2)), ["off 53", "on 52"], "gesture muted: C returns")
        _ = text(engine.selectScene([sus.id, c.id], at: 1.3))
        XCTAssertEqual(report(&engine, .init(pressed: [.l1]), at: 1.4), [], "back in the scene while held: it waits for a release")
        _ = report(&engine, .neutral, at: 1.5)
        _ = report(&engine, .init(pressed: [.l1]), at: 1.6)
        XCTAssertEqual(text(engine.selectScene([sus.id], at: 1.7)).sorted(), ["off 48", "off 53", "off 55"], "the target leaves: offs only")
    }

    /// Codex V2 A: chord and gesture released together end with Offs only —
    /// legato and retrigger alike, never an intermediate base note.
    func testReleasingChordAndGestureTogetherOnlyEnds() throws {
        for transition in [SpatialNoteTransition.legato, .retrigger] {
            let c = chord(.dpadUp, [48, 52, 55], root: 0, transition)
            var engine = try started([gesture(.l1, .sus4, [c]), c])
            _ = report(&engine, .init(pressed: [.dpadUp]), at: 1)
            XCTAssertEqual(report(&engine, .init(pressed: [.dpadUp, .l1]), at: 1.1), ["off 52", "on 53"], "\(transition)")
            XCTAssertEqual(report(&engine, .neutral, at: 1.2).sorted(), ["off 48", "off 53", "off 55"], "\(transition): no 52 on the way out")
            XCTAssertEqual(engine.soundingNoteCount, 0)
        }
    }

    /// Codex V2 A: a latched chord struck again together with the gesture
    /// start: every sounding pitch exactly once, already varied.
    func testRestrikingALatchedChordWithTheGestureStrikesTheVariationOnce() throws {
        let c = chord(.dpadUp, [48, 52, 55], root: 0)
        var engine = try started([gesture(.l1, .sus4, [c]), c])
        _ = report(&engine, .init(pressed: [.dpadUp]), at: 1)
        _ = report(&engine, .neutral, at: 1.1)
        let both = report(&engine, .init(pressed: [.dpadUp, .l1]), at: 1.2)
        XCTAssertEqual(both.filter { $0.hasPrefix("on") }.sorted(), ["on 48", "on 53", "on 55"], "one On per varied pitch")
        XCTAssertFalse(both.contains("on 52"), "never the base third")
        XCTAssertEqual(engine.soundingNoteCount, 3)
    }

    /// Codex V2 A: a varied Hold A replaced by Hold B while the gesture ends:
    /// A's varied notes only end, B is struck anew in its base form.
    func testAVariedHoldReplacedWhileTheGestureEndsOnlyEnds() throws {
        let c = chord(.dpadUp, [48, 52, 55], root: 0), f = chord(.dpadLeft, [53, 57, 60], root: 5)
        var engine = try started([gesture(.l1, .sus4, [c, f]), c, f])
        _ = report(&engine, .init(pressed: [.dpadUp]), at: 1)
        _ = report(&engine, .init(pressed: [.l1]), at: 1.1)
        let swap = report(&engine, .init(pressed: [.dpadLeft]), at: 1.2)
        XCTAssertFalse(swap.contains("on 52"), "no intermediate base note of A")
        XCTAssertEqual(swap.filter { $0.hasPrefix("on") }.sorted(), ["on 53", "on 57", "on 60"], "B is a new strike: each of its pitches once, \(swap)")
        XCTAssertEqual(swap.filter { $0.hasPrefix("off") }.sorted(), ["off 48", "off 53", "off 55"], "A (Csus4) only ends")
        XCTAssertEqual(engine.soundingNoteCount, 3)
    }

    /// One gesture reaches all four Diatonic Duo chords.
    func testOneGestureVariesEachOfTheFourDuoChords() throws {
        let chords = [chord(.dpadUp, [48, 52, 55], root: 0), chord(.dpadLeft, [53, 57, 60], root: 5),
                      chord(.dpadRight, [55, 59, 62], root: 7), chord(.dpadDown, [57, 60, 64], root: 9)]
        var engine = try started([gesture(.l1, .diatonicSeventh, chords)] + chords)
        let sevenths: [ControllerElement: Int] = [.dpadUp: 59, .dpadLeft: 64, .dpadRight: 65, .dpadDown: 67]
        var time = 1.0
        for layer in chords {
            _ = report(&engine, .init(pressed: [layer.element]), at: time); time += 0.1
            _ = report(&engine, .neutral, at: time); time += 0.1
            XCTAssertEqual(report(&engine, .init(pressed: [.l1]), at: time), ["on \(sevenths[layer.element]!)"], layer.name); time += 0.1
            _ = report(&engine, .neutral, at: time); time += 0.1
        }
    }

    // MARK: Display (V3d)

    /// Sounding vs ready: a latched Hold stays "sounding" after its key is let
    /// go; a silent target is only "ready"; release, Panic, disconnect, a
    /// displacing Hold and a scene each show the truth.
    func testTheDisplayTellsSoundingFromReady() throws {
        let c = chord(.dpadUp, [48, 52, 55], root: 0), f = chord(.dpadLeft, [53, 57, 60], root: 5)
        let sus = gesture(.l1, .sus4, [c, f])
        var engine = try started([sus, c, f])
        XCTAssertEqual(engine.display.chordVariations, [:], "nothing held")
        _ = report(&engine, .init(pressed: [.l1]), at: 1)
        XCTAssertEqual(engine.display.chordVariations[c.id], .init(kind: .sus4, sounding: false, notes: [48, 53, 55]), "ready, silent")
        _ = report(&engine, .init(pressed: [.l1, .dpadUp]), at: 1.1)
        _ = report(&engine, .init(pressed: [.l1]), at: 1.2)
        XCTAssertEqual(engine.display.chordVariations[c.id]?.sounding, true, "latched Hold after its key was let go")
        XCTAssertEqual(engine.display.chordVariations[f.id]?.sounding, false)
        _ = report(&engine, .init(pressed: [.l1, .dpadLeft]), at: 1.3)
        XCTAssertEqual(engine.display.chordVariations[c.id]?.sounding, false, "displaced by Hold F")
        XCTAssertEqual(engine.display.chordVariations[f.id], .init(kind: .sus4, sounding: true, notes: [53, 58, 60]))
        _ = report(&engine, .init(pressed: [.dpadLeft]), at: 1.4)
        XCTAssertEqual(engine.display.chordVariations, [:], "gesture let go: base form")
        _ = report(&engine, .init(pressed: [.dpadLeft, .l1]), at: 1.5)
        _ = engine.panic()
        XCTAssertEqual(engine.display.chordVariations, [:], "Panic")
        _ = report(&engine, .neutral, at: 1.6)
        _ = report(&engine, .init(pressed: [.l1, .dpadUp]), at: 1.7)
        XCTAssertEqual(engine.display.chordVariations[c.id]?.sounding, true)
        _ = engine.selectScene([c.id, f.id], at: 1.8)
        XCTAssertEqual(engine.display.chordVariations, [:], "scene mutes the gesture")
        _ = engine.selectScene([sus.id, c.id, f.id], at: 1.9)
        _ = engine.apply(.disconnected(session: session))
        XCTAssertEqual(engine.display.chordVariations, [:], "loss of the pad")
    }

    // MARK: Compile and format boundaries

    func testTheCompilerRefusesEveryUndefinedVariation() throws {
        let c = chord(.dpadUp, [48, 52, 55], root: 0)
        func refused(_ layers: [ControllerLayer], arpeggiated: Set<UUID> = [], _ why: String, line: UInt = #line) {
            XCTAssertThrowsError(try CompiledControllerLayout(.init(layers: layers), source: .controller(0), sumEndpoint: nil,
                                                              arpeggiatedStrips: arpeggiated), why, line: line) {
                guard case .invalidVariation = $0 as? ControllerLayoutError else { return XCTFail("\($0)", line: line) }
            }
        }
        refused([gesture(.l1, .sus4, []), c], "no target")
        refused([gesture(.l1, .sus4, [c, c]), c], "a target twice")
        refused([gesture(.l1, .sus4, [chord(.dpadLeft, [53, 57, 60], root: 5)]), c], "a target that is not on this pad")
        refused([gesture(.l1, .sus4, [chord(.dpadUp, [48, 52, 55], root: 0, context: false)]).withTargetLayers([c.id]), chord(.dpadUp, [48, 52, 55], root: 0, context: false).with(id: c.id)],
                "a target without chord context")
        refused([gesture(.l1, .sus4, [c]), chord(.dpadUp, [48, 52, 55], root: 0, .toggle).with(id: c.id)], "a toggle target")
        refused([gesture(.l1, .sus4, [c]), chord(.dpadUp, [48, 52, 55], root: 0, .overlap(milliseconds: 100)).with(id: c.id)], "an overlap target")
        refused([gesture(.l1, .sus4, [c]), c], arpeggiated: [strip], "a target on an arpeggiated strip")
        refused([gesture(.l1, .sus4, [c]), chord(.dpadUp, [48, 55], root: 0).with(id: c.id)], "no third to suspend")
        var noKey = c; noKey.chordContext = .init(root: 0)
        refused([gesture(.l1, .diatonicSeventh, [noKey]), noKey], "a seventh without a key")
        let selfTarget = gesture(.l1, .sus4, [])
        refused([selfTarget.withTargetLayers([selfTarget.id]), c], "itself")
        XCTAssertThrowsError(try CompiledControllerLayout(.init(layers: [gesture(.l1, .sus4, [c]).withProgram(.continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)), c]),
                                                          source: .controller(0), sumEndpoint: nil), "only a binary gesture")
        XCTAssertNoThrow(try CompiledControllerLayout(.init(layers: [chord(.dpadUp, [48, 52, 55], root: 0, context: false)]), source: .controller(0), sumEndpoint: nil),
                         "a chord without context and without a variation stays valid")
        XCTAssertNoThrow(try CompiledControllerLayout(.init(layers: [gesture(.l1, .sus4, [c]), c]), source: .controller(0), sumEndpoint: nil, arpeggiatedStrips: [UUID()]))
    }

    /// Format 11 belongs to the preset codecs: a plain coder (no format flag) refuses both, never drops them.
    func testAPlainCoderRefusesVariationAndContext() throws {
        let c = chord(.dpadUp, [48, 52, 55], root: 0)
        XCTAssertThrowsError(try JSONEncoder().encode(c), "a chord context") { XCTAssertTrue($0 is PresetFormat11Required) }
        XCTAssertThrowsError(try JSONEncoder().encode(gesture(.l1, .sus4, [c])), "a variation target") { XCTAssertTrue($0 is PresetFormat11Required) }
        var plain = c; plain.chordContext = nil
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: try JSONEncoder().encode(plain)) as? [String: Any])
        object["chordContext"] = ["root": 0]
        XCTAssertThrowsError(try JSONDecoder().decode(ControllerLayer.self, from: try JSONSerialization.data(withJSONObject: object)),
                             "a stored context is refused, never dropped")
    }

    /// The target's own reading gate: a plain decoder refuses a stored variation (an older container never accepts it).
    func testAPlainDecoderRefusesAStoredVariationTarget() throws {
        let json = #"{"chordVariation":{"kind":"sus4","targetLayers":["7B000000-0000-0000-0000-0000000000B1"]}}"#
        XCTAssertThrowsError(try JSONDecoder().decode(SpatialRoutingTarget.self, from: Data(json.utf8)))
        let decoder = JSONDecoder(); decoder.userInfo[.presetFormat11Allowed] = true
        XCTAssertEqual(try decoder.decode(SpatialRoutingTarget.self, from: Data(json.utf8)),
                       .chordVariation(kind: .sus4, targetLayers: [UUID(uuidString: "7B000000-0000-0000-0000-0000000000B1")!]))
    }
}

private extension ControllerLayer {
    func with(id: UUID) -> ControllerLayer { var copy = self; copy.id = id; return copy }
    func withTargetLayers(_ ids: [UUID]) -> ControllerLayer {
        var copy = self
        if case let .chordVariation(kind, _) = routing.target { copy.routing = .init(id: routing.id, target: .chordVariation(kind: kind, targetLayers: ids), program: routing.program) }
        return copy
    }
    func withProgram(_ program: SpatialValueProgram) -> ControllerLayer {
        var copy = self; copy.routing = .init(id: routing.id, target: routing.target, program: program); return copy
    }
}
