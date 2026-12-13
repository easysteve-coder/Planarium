import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerCore

/// P-B (owner 18.11.2026): a controller button switches scenes, once per real
/// press, never from a held baseline, after Panic, or while held.
final class ControllerSceneButtonTests: XCTestCase {
    private let session = UUID(uuidString: "C0000000-0000-0000-0000-0000000000BB")!
    private var sequence: UInt64 = 0x8000_0000
    private let target = UUID(uuidString: "5C000000-0000-0000-0000-000000000001")!

    private func scene(_ element: ControllerElement, _ action: SpatialSceneSwitchAction) -> ControllerLayer {
        .init(name: "Scene", color: .green, element: element,
              routing: .init(target: .sceneSwitch(action: action, dwellSeconds: 0), program: .constant(1)))
    }
    private func compiled(_ assignments: [ControllerLayer]) throws -> CompiledControllerLayout {
        try CompiledControllerLayout(.init(layers: assignments), source: .controller(0), sumEndpoint: nil)
    }
    private func engine(_ assignments: [ControllerLayer], firstReport: ControllerState = .neutral) throws -> ControllerEngine {
        var engine = ControllerEngine()
        _ = engine.install(try compiled(assignments), at: 0)
        _ = engine.apply(.connected(session: session, name: "DualSense"))
        _ = engine.apply(.state(session: session, sequence: sequence, time: 0, firstReport))
        return engine
    }
    private func report(_ engine: inout ControllerEngine, _ state: ControllerState, at time: Double) -> [MusicEvent] {
        sequence += 1
        return engine.apply(.state(session: session, sequence: sequence, time: time, state))
    }

    /// Codex TAP C: tap tempo is a press; buttons and triggers take it, a stick,
    /// the touchpad or the tilt refuse it at the compiler (also when written by hand).
    func testTapTempoCompilesOnButtonsAndTriggersAndIsRefusedOnPositionalParts() throws {
        for element in [ControllerElement.r1, .cross, .r2] {
            let layer = ControllerLayer(name: "Tap", color: .green, element: element, routing: .init(target: .tempoTap, program: .constant(1)))
            XCTAssertNoThrow(try CompiledControllerLayout(.init(layers: [layer]), source: .controller(0), sumEndpoint: nil, established: []), "\(element)")
        }
        for element in [ControllerElement.leftStick, .rightStick, .touchpad, .tilt] {
            let layer = ControllerLayer(name: "Tap", color: .green, element: element, routing: .init(target: .tempoTap, program: .constant(1)))
            XCTAssertThrowsError(try CompiledControllerLayout(.init(layers: [layer]), source: .controller(0), sumEndpoint: nil, established: [])) {
                XCTAssertEqual($0 as? ControllerLayoutError, .unsupportedTarget(assignmentID: layer.id), "\(element)")
            }
        }
    }

    /// BEWEGUNG G3: vibration takes a fixed or a moving value on any pad part and
    /// claims no output; a MIDI source refuses it; a fixed value still never
    /// fits a note target (the `where` of each pattern binds alone).
    func testVibrationCompilesOnThePadAndIsRefusedByAMIDISource() throws {
        for (element, program) in [(ControllerElement.cross, SpatialValueProgram.constant(0.7)),
                                   (.r2, .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)),
                                   (.tilt, .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear))] {
            let layer = ControllerLayer(name: "Rumble", color: .green, element: element, routing: .init(target: .controllerHaptic, program: program))
            let compiled = try CompiledControllerLayout(.init(layers: [layer]), source: .controller(0), sumEndpoint: nil, established: [])
            XCTAssertTrue(compiled.layout.claims(source: .controller(0), sumEndpoint: nil).isEmpty, "\(element)")
        }
        let note = ControllerLayer(name: "N", color: .green, element: .cross, routing: .init(target: .midiNote(channel: 0), program: .constant(1)))
        XCTAssertThrowsError(try CompiledControllerLayout(.init(layers: [note]), source: .controller(0), sumEndpoint: nil, established: []))
        let midi = MIDIControlAssignment(name: "x", color: .green, address: .init(channel: 0, message: .controlChange(1)), mode: .continuous,
                                         routing: .init(target: .controllerHaptic, program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)))
        XCTAssertThrowsError(try CompiledMIDIControllerLayout(.init(name: "FCB", assignments: [midi]), sumEndpoint: nil)) {
            XCTAssertEqual($0 as? MIDIControllerLayoutError, .unsupportedTarget(assignmentID: midi.id))
        }
    }

    func testTheLayoutAcceptsASceneButtonAndClaimsNoOutput() throws {
        let layout = try compiled([scene(.r1, .next)])
        XCTAssertEqual(layout.playable.count, 1)
        XCTAssertTrue(layout.ownedTargets.isEmpty, "a scene switch owns no sound target")
        let bad = ControllerLayer(name: "x", color: .green, element: .cross,
                                       routing: .init(target: .sceneSwitch(action: .next, dwellSeconds: 0), program: .singleNote(note: 60, velocity: 90, transition: .retrigger)))
        XCTAssertThrowsError(try compiled([bad]), "only a constant program switches")
    }

    func testOnePressIsOneRequestAndHoldingIsNoSecond() throws {
        var engine = try engine([scene(.r1, .next), scene(.l1, .previous)])
        XCTAssertEqual(report(&engine, .init(pressed: [.r1]), at: 1), [], "a scene press sends no MIDI")
        XCTAssertEqual(engine.takeSceneRequests(), [.next])
        XCTAssertEqual(engine.takeSceneRequests(), [], "taken once")
        _ = report(&engine, .init(pressed: [.r1]), at: 1.5)
        XCTAssertEqual(engine.takeSceneRequests(), [], "held: no repeat")
        _ = report(&engine, .neutral, at: 2)
        _ = report(&engine, .init(pressed: [.l1, .r1]), at: 3)
        XCTAssertEqual(engine.takeSceneRequests(), [.next, .previous], "layout order within one report")
    }

    func testAButtonHeldAtConnectionSwitchesOnlyAfterRelease() throws {
        var engine = try engine([scene(.r1, .scene(target))], firstReport: .init(pressed: [.r1]))
        XCTAssertEqual(engine.takeSceneRequests(), [])
        _ = report(&engine, .neutral, at: 1)
        _ = report(&engine, .init(pressed: [.r1]), at: 2)
        XCTAssertEqual(engine.takeSceneRequests(), [.scene(target)])
    }

    func testPanicDropsAnUnreadRequestAndBlocksTheHeldButton() throws {
        var engine = try engine([scene(.r1, .next)])
        _ = report(&engine, .init(pressed: [.r1]), at: 1)
        _ = engine.panic()
        XCTAssertEqual(engine.takeSceneRequests(), [], "Panic never switches a scene")
        _ = report(&engine, .init(pressed: [.r1]), at: 2)
        XCTAssertEqual(engine.takeSceneRequests(), [], "held through Panic")
        _ = report(&engine, .neutral, at: 3)
        _ = report(&engine, .init(pressed: [.r1]), at: 4)
        XCTAssertEqual(engine.takeSceneRequests(), [.next])
    }

    func testANewSceneButtonInstalledWhileHeldWaitsForAPress() throws {
        var engine = try engine([])
        _ = report(&engine, .init(pressed: [.r1]), at: 1)
        _ = engine.install(try compiled([scene(.r1, .next)]), at: 1.5)
        XCTAssertEqual(engine.takeSceneRequests(), [], "installing never switches")
        _ = report(&engine, .neutral, at: 2)
        _ = report(&engine, .init(pressed: [.r1]), at: 3)
        XCTAssertEqual(engine.takeSceneRequests(), [.next])
    }

    func testASwipeSwitchesAScene() throws {
        var engine = try engine([scene(.swipeRight, .next)])
        _ = engine.simulate(.init(pressed: [.swipeRight]), at: 1)
        XCTAssertEqual(engine.takeSceneRequests(), [.next], "gestures are elements like buttons")
    }

    // MARK: Arpeggiator control

    func testATriggerPlaysAnArpeggiatorParameterWhileOpenAndReleaseEndsIt() throws {
        let strip = UUID(), slot = UUID()
        let target = SpatialRoutingTarget.midiEffectParameter(stripID: strip, slotID: slot, parameter: .velocity)
        var engine = try engine([.init(name: "Arp", color: .green, element: .r2,
                                       routing: .init(target: target, program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)))])
        _ = report(&engine, .init(values: [.r2: 1]), at: 1)
        XCTAssertEqual(engine.arpeggiatorValues[target], 127)
        _ = report(&engine, .neutral, at: 2)
        XCTAssertTrue(engine.arpeggiatorValues.isEmpty, "released: the editor's setting")
        _ = report(&engine, .init(values: [.r2: 1]), at: 3)
        _ = engine.panic()
        XCTAssertTrue(engine.arpeggiatorValues.isEmpty, "Panic ends it")
        _ = report(&engine, .init(values: [.r2: 1]), at: 4)
        XCTAssertTrue(engine.arpeggiatorValues.isEmpty, "held through Panic stays silent")
    }

    // MARK: Codex P-B review A–C

    private func arp(_ element: ControllerElement, strip: UUID, slot: UUID, name: String = "Arp") -> ControllerLayer {
        .init(name: name, color: .blue, element: element,
              routing: .init(target: .midiEffectParameter(stripID: strip, slotID: slot, parameter: .velocity),
                             program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)))
    }

    /// A: an audio release ends the pad's arpeggiator setting on that strip and
    /// keeps the held trigger silent until released; another strip is untouched.
    func testAnAudioReleaseEndsTheArpeggiatorSettingOfItsStripOnly() throws {
        let stripA = UUID(), stripB = UUID(), slot = UUID()
        let a = SpatialRoutingTarget.midiEffectParameter(stripID: stripA, slotID: slot, parameter: .velocity)
        let b = SpatialRoutingTarget.midiEffectParameter(stripID: stripB, slotID: slot, parameter: .velocity)
        for all in [false, true] {
            var engine = try engine([arp(.l2, strip: stripA, slot: slot), arp(.r2, strip: stripB, slot: slot)])
            _ = report(&engine, .init(values: [.l2: 1, .r2: 1]), at: 1)
            XCTAssertEqual(engine.arpeggiatorValues[a], 127)
            _ = engine.releaseAudio(stripID: all ? nil : stripA)
            XCTAssertNil(engine.arpeggiatorValues[a], "released at once")
            XCTAssertEqual(engine.arpeggiatorValues[b], all ? nil : 127, "another strip only on a full release")
            _ = report(&engine, .init(values: [.l2: 1, .r2: 0.9]), at: 2)
            XCTAssertNil(engine.arpeggiatorValues[a], "held: still the editor's setting")
            _ = report(&engine, .neutral, at: 3)
            _ = report(&engine, .init(values: [.l2: 1]), at: 4)
            XCTAssertEqual(engine.arpeggiatorValues[a], 127, "a fresh pull plays again")
        }
    }

    /// B: two assignments on one setting: the upper one wins, whatever the entry order.
    func testTheUpperAssignmentOwnsASharedArpeggiatorSetting() throws {
        let strip = UUID(), slot = UUID()
        let target = SpatialRoutingTarget.midiEffectParameter(stripID: strip, slotID: slot, parameter: .velocity)
        let top = arp(.l2, strip: strip, slot: slot, name: "Top"), bottom = arp(.r2, strip: strip, slot: slot, name: "Bottom")
        var simultaneous = try engine([top, bottom])
        _ = report(&simultaneous, .init(values: [.l2: 1, .r2: 0.3]), at: 1)
        XCTAssertEqual(simultaneous.arpeggiatorValues[target], 127)
        var staggered = try engine([top, bottom])
        _ = report(&staggered, .init(values: [.r2: 0.3]), at: 1)
        XCTAssertEqual(staggered.arpeggiatorValues[target], 39, "bottom alone")
        _ = report(&staggered, .init(values: [.l2: 1, .r2: 0.3]), at: 2)
        XCTAssertEqual(staggered.arpeggiatorValues[target], 127, "top entered later still wins")
        _ = report(&staggered, .init(values: [.r2: 0.3]), at: 3)
        XCTAssertEqual(staggered.arpeggiatorValues[target], 39, "top released: bottom takes over")
        _ = staggered.install(try compiled([bottom]), at: 4)
        XCTAssertEqual(staggered.arpeggiatorValues[target], 39, "removing the top keeps the bottom")
    }

    /// C: a scene button held across a stop does not fire again.
    func testASceneButtonHeldAcrossAStopFiresOnlyAfterRelease() throws {
        let button = scene(.r1, .next)
        var engine = try engine([button])
        _ = report(&engine, .init(pressed: [.r1]), at: 1)
        XCTAssertEqual(engine.takeSceneRequests(), [.next])
        _ = engine.stop()
        _ = report(&engine, .init(pressed: [.r1], values: [.l2: 0.5]), at: 2)
        XCTAssertEqual(engine.takeSceneRequests(), [], "no new press")
        // A preset change that keeps the same assignment: still the same press.
        _ = engine.stop(); _ = engine.install(try compiled([button]), at: 2.5)
        _ = report(&engine, .init(pressed: [.r1]), at: 2.7)
        XCTAssertEqual(engine.takeSceneRequests(), [], "the kept assignment remembers the press")
        _ = report(&engine, .neutral, at: 3)
        _ = report(&engine, .init(pressed: [.r1]), at: 4)
        XCTAssertEqual(engine.takeSceneRequests(), [.next], "a fresh press fires once")
    }
}
