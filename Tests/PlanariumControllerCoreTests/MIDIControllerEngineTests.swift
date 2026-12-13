import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerCore

/// MIDI controller source, stage 2 (owner 18.11.2026): learned addresses,
/// gates, impulses and continuous controls on the shared playing core.
final class MIDIControllerEngineTests: XCTestCase {
    private let session = UUID(uuidString: "C0000000-0000-0000-0000-0000000000C1")!

    // MARK: Decoder

    func testDecoderRunningStatusRealtimeSysExAndVelocityZero() {
        var d = MIDIByteDecoder()
        XCTAssertEqual(d.decode([0x90, 60, 100, 62, 0]), [.noteOn(channel: 0, note: 60, velocity: 100), .noteOff(channel: 0, note: 62)])
        XCTAssertEqual(d.decode([0xB1, 7, 0xF8, 90]), [.controlChange(channel: 1, controller: 7, value: 90)], "clock between data bytes")
        XCTAssertEqual(d.decode([0xF0, 1, 2, 3, 0xF7, 0xC2, 5]), [.programChange(channel: 2, program: 5)])
        XCTAssertEqual(d.decode([0xE0, 0x00]), [])
        XCTAssertEqual(d.decode([0x40]), [.pitchBend(channel: 0, value: 8192)], "across packets")
        XCTAssertEqual(d.decode([0xF2, 1, 2, 3]), [], "song position and data without status are skipped")
    }

    // MARK: Engine

    private func assignment(_ address: MIDIControlAddress, _ mode: MIDIControlMode, _ routing: SpatialRouting) -> MIDIControlAssignment {
        .init(name: "x", color: .green, address: address, mode: mode, routing: routing)
    }
    private func engine(_ assignments: [MIDIControlAssignment]) throws -> MIDIControllerEngine {
        var e = MIDIControllerEngine()
        _ = e.install(try CompiledMIDIControllerLayout(.init(name: "FCB", assignments: assignments), sumEndpoint: nil), at: 0)
        _ = e.connected(session: session)
        return e
    }
    private func ons(_ events: [MusicEvent]) -> [UInt8] {
        events.compactMap { if case let .noteOn(_, _, n) = $0 { return n.number }; return nil }
    }
    private func offs(_ events: [MusicEvent]) -> [UInt8] {
        events.compactMap { if case let .noteOff(_, _, n) = $0 { return n.number }; return nil }
    }
    private let key = MIDIControlAddress(channel: 0, message: .note(36))
    private func note(_ n: Int, _ t: SpatialNoteTransition = .retrigger) -> SpatialRouting {
        .init(target: .midiNote(channel: 0), program: .singleNote(note: n, velocity: 90, transition: t))
    }

    func testAGateKeyPlaysWithItsVelocityUntilOff() throws {
        var e = try engine([assignment(key, .gate, note(60))])
        let on = e.receive(session: session, bytes: [0x90, 36, 77], at: 0)
        XCTAssertEqual(ons(on), [60])
        XCTAssertTrue(on.contains { if case let .noteOn(_, _, n) = $0 { return n.velocity == 77 }; return false })
        XCTAssertEqual(offs(e.receive(session: session, bytes: [0x90, 36, 0], at: 0.1)), [60])
    }

    /// Codex 2d B: the panic footswitch's trigger on the same input never
    /// plays, whichever of the two functions sees it first; other keys play.
    func testAReservedPanicTriggerNeverPlaysButOtherKeysDo() throws {
        let other = MIDIControlAddress(channel: 0, message: .note(38))
        var e = try engine([assignment(key, .gate, note(60)), assignment(other, .gate, note(62))])
        _ = e.connected(session: session, reserved: [key])
        XCTAssertTrue(e.receive(session: session, bytes: [0x90, 36, 100], at: 0).isEmpty, "the panic key plays nothing")
        _ = e.panic()
        XCTAssertTrue(e.receive(session: session, bytes: [0x90, 36, 100], at: 0.1).isEmpty, "nor after the Panic it caused")
        XCTAssertEqual(ons(e.receive(session: session, bytes: [0x90, 38, 100], at: 0.2)), [62])
        _ = e.connected(session: session)
        XCTAssertEqual(ons(e.receive(session: session, bytes: [0x90, 36, 100], at: 0.3)), [60], "unreserved again: it plays")
    }

    func testAProgramChangeImpulsePlaysOnceAndHoldsLatched() throws {
        let pc = MIDIControlAddress(channel: 0, message: .programChange(3))
        var e = try engine([assignment(pc, .impulse, note(64, .holdUntilNext))])
        XCTAssertEqual(ons(e.receive(session: session, bytes: [0xC0, 3], at: 0)), [64])
        XCTAssertEqual(e.soundingNoteCount, 1, "hold survives the end of the impulse")
        XCTAssertTrue(e.receive(session: session, bytes: [0xC0, 4], at: 0.1).isEmpty, "another program is not this address")
    }

    func testAnImpulseCannotPlayANoteWhileHeld() {
        let pc = MIDIControlAddress(channel: 0, message: .programChange(3))
        XCTAssertThrowsError(try CompiledMIDIControllerLayout(.init(name: "FCB", assignments: [assignment(pc, .impulse, note(64))]), sumEndpoint: nil))
        XCTAssertThrowsError(try CompiledMIDIControllerLayout(.init(name: "FCB", assignments: [assignment(pc, .gate, note(64))]), sumEndpoint: nil), "a PC has no release")
    }

    /// VARIATION V2: a MIDI gate has no variation engine; the pad-only target is refused, never silently skipped.
    func testAChordVariationIsRefusedOnAMIDIGate() {
        let variation = SpatialRouting(target: .chordVariation(kind: .sus4, targetLayers: [UUID()]), program: .constant(1))
        XCTAssertThrowsError(try CompiledMIDIControllerLayout(.init(name: "FCB", assignments: [assignment(key, .gate, variation)]), sumEndpoint: nil)) {
            guard case .unsupportedTarget = $0 as? MIDIControllerLayoutError else { return XCTFail("\($0)") }
        }
    }

    func testASceneImpulseRequestsEachEvent() throws {
        let pc = MIDIControlAddress(channel: 0, message: .programChange(1))
        var e = try engine([assignment(pc, .impulse, .init(target: .sceneSwitch(action: .next, dwellSeconds: 0), program: .constant(1)))])
        _ = e.receive(session: session, bytes: [0xC0, 1, 0xC0, 1], at: 0)
        XCTAssertEqual(e.takeSceneRequests(), [.next, .next], "two pedal steps, two switches")
    }

    /// Codex TAP D: a tap needs a press. A CC gate taps on each rise (127/0/127/0
    /// = two taps at their packet times), an impulse on each event; a continuous
    /// knob or bend is refused by name.
    func testATapReadsAGateOrAnImpulseAndRefusesAContinuousReading() throws {
        let tap = SpatialRouting(target: .tempoTap, program: .constant(1))
        let cc = MIDIControlAddress(channel: 0, message: .controlChange(20))
        var gate = try engine([assignment(cc, .gate, tap)])
        for (index, value) in [UInt8(127), 0, 127, 0].enumerated() { _ = gate.receive(session: session, bytes: [0xB0, 20, value], at: Double(index) * 0.5) }
        XCTAssertEqual(gate.takeTapRequests(), [0, 1], "two treads, at their packet times")
        let pc = MIDIControlAddress(channel: 0, message: .programChange(1))
        var impulse = try engine([assignment(pc, .impulse, .init(target: .tempoTap, program: .constant(1)))])
        _ = impulse.receive(session: session, bytes: [0xC0, 1], at: 2)
        _ = impulse.receive(session: session, bytes: [0xC0, 1], at: 2.5)
        XCTAssertEqual(impulse.takeTapRequests(), [2, 2.5])
        for (address, mode) in [(cc, MIDIControlMode.continuous), (MIDIControlAddress(channel: 0, message: .pitchBend), .continuous)] {
            let refused = assignment(address, mode, .init(target: .tempoTap, program: .constant(1)))
            XCTAssertThrowsError(try CompiledMIDIControllerLayout(.init(name: "FCB", assignments: [refused]), sumEndpoint: nil)) {
                XCTAssertEqual($0 as? MIDIControllerLayoutError, .unsupportedMode(assignmentID: refused.id), "\(address)")
            }
        }
    }

    func testAContinuousCCSendsAndReturnsOnDisconnect() throws {
        let cc = MIDIControlAddress(channel: 0, message: .controlChange(7))
        let routing = SpatialRouting(target: .midiCC(channel: 0, controller: 1), program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear))
        var e = try engine([assignment(cc, .continuous, routing)])
        let sent = e.receive(session: session, bytes: [0xB0, 7, 127], at: 0)
        XCTAssertEqual(sent, [.midiValue(destination: .midi, target: routing.target, value: 1)])
        let lost = e.disconnected(session: session)
        XCTAssertTrue(lost.contains(.midiValue(destination: .midi, target: routing.target, value: 0)), "modulation back to 0: \(lost)")
    }

    func testPanicBlocksAHeldKeyUntilItsOffAndAnUnknownAddressIsSilent() throws {
        var e = try engine([assignment(key, .gate, note(60))])
        XCTAssertTrue(e.receive(session: session, bytes: [0x90, 37, 90], at: 0).isEmpty, "unlearned key")
        _ = e.receive(session: session, bytes: [0x90, 36, 90], at: 0.1)
        XCTAssertEqual(offs(e.panic()), [60])
        XCTAssertTrue(ons(e.receive(session: session, bytes: [0xB0, 1, 3], at: 0.2)).isEmpty, "held key stays silent")
        _ = e.receive(session: session, bytes: [0x80, 36, 0], at: 0.3)
        XCTAssertEqual(ons(e.receive(session: session, bytes: [0x90, 36, 90], at: 0.4)), [60])
    }

    func testARepeatedOnOfAHeldKeyIsANewAttack() throws {
        var e = try engine([assignment(key, .gate, note(60))])
        _ = e.receive(session: session, bytes: [0x90, 36, 90], at: 0)
        let again = e.receive(session: session, bytes: [0x90, 36, 100], at: 0.1)
        XCTAssertEqual(offs(again), [60]); XCTAssertEqual(ons(again), [60])
    }

    func testAnotherSessionsBytesAreIgnored() throws {
        var e = try engine([assignment(key, .gate, note(60))])
        XCTAssertTrue(e.receive(session: UUID(), bytes: [0x90, 36, 90], at: 0).isEmpty)
        XCTAssertTrue(e.disconnected(session: UUID()).isEmpty)
    }

    // MARK: Codex review 2a

    func testAnOnOnlyCCImpulseFiresOnEveryOnWhileAGateOnTheSameAddressStaysHeld() throws {
        let cc = MIDIControlAddress(channel: 0, message: .controlChange(20))
        var e = try engine([assignment(cc, .impulse, .init(target: .sceneSwitch(action: .next, dwellSeconds: 0), program: .constant(1))),
                            assignment(cc, .gate, note(60))])
        XCTAssertEqual(ons(e.receive(session: session, bytes: [0xB0, 20, 127], at: 0)), [60])
        _ = e.receive(session: session, bytes: [0xB0, 20, 127], at: 0.1)
        XCTAssertEqual(e.takeSceneRequests(), [.next, .next], "two treads, two switches")
        XCTAssertEqual(e.soundingNoteCount, 1, "the gate stays open until a low CC")
        XCTAssertEqual(offs(e.receive(session: session, bytes: [0xB0, 20, 0], at: 0.2)), [60])
    }

    func testABlockedContinuousControlResumesWithTheNextValueAtItsOwnAddressOnly() throws {
        let cc = MIDIControlAddress(channel: 0, message: .controlChange(7)), bend = MIDIControlAddress(channel: 0, message: .pitchBend)
        let mod = SpatialRouting(target: .midiCC(channel: 0, controller: 1), program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear))
        let pb = SpatialRouting(target: .midiPitchBend(channel: 0), program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear))
        var e = try engine([assignment(cc, .continuous, mod), assignment(bend, .continuous, pb)])
        _ = e.receive(session: session, bytes: [0xB0, 7, 127, 0xE0, 0, 127], at: 0)
        _ = e.panic()
        XCTAssertTrue(e.receive(session: session, bytes: [0x90, 99, 90], at: 0.1).isEmpty, "a foreign address resumes nothing")
        XCTAssertEqual(e.receive(session: session, bytes: [0xB0, 7, 0], at: 0.2), [.midiValue(destination: .midi, target: mod.target, value: 0)])
        XCTAssertEqual(e.receive(session: session, bytes: [0xB0, 7, 127], at: 0.3).filter { if case .midiValue(_, mod.target, _) = $0 { return true }; return false },
                       [.midiValue(destination: .midi, target: mod.target, value: 1)])
        let bent = e.receive(session: session, bytes: [0xE0, 0, 64], at: 0.4)
        XCTAssertTrue(bent.contains(.midiValue(destination: .midi, target: pb.target, value: 8192.0 / 16383)), "\(bent)")
    }

    func testABlockedHeldKeyStaysSilentOnARepeatedOnWhateverElseSounds() throws {
        let other = MIDIControlAddress(channel: 0, message: .note(38))
        for withOther in [false, true] {
            var e = try engine([assignment(key, .gate, note(60)), assignment(other, .gate, note(62))])
            _ = e.receive(session: session, bytes: [0x90, 36, 90], at: 0)
            _ = e.panic()
            if withOther { XCTAssertEqual(ons(e.receive(session: session, bytes: [0x90, 38, 90], at: 0.1)), [62]) }
            XCTAssertFalse(ons(e.receive(session: session, bytes: [0x90, 36, 90], at: 0.2)).contains(60), "blocked, other sounding: \(withOther)")
            _ = e.receive(session: session, bytes: [0x80, 36, 0], at: 0.3)
            XCTAssertEqual(ons(e.receive(session: session, bytes: [0x90, 36, 90], at: 0.4)), [60], "a real Off and On plays")
        }
    }
}
