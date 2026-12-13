import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerCore

/// R4b: the audition keyboard plays the reserved strip with real pitches and velocities.
final class AuditionKeyboardEngineTests: XCTestCase {
    private let strip = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
    private let other = UUID(uuidString: "00000000-0000-0000-0000-0000000000A2")!
    private let input = UUID()

    private func ready(reserved: Set<MIDIControlAddress> = []) -> AuditionKeyboardEngine {
        var engine = AuditionKeyboardEngine()
        _ = engine.setTarget(strip)
        _ = engine.connected(session: input, reserved: reserved)
        return engine
    }
    private func on(_ e: [MusicEvent]) -> [String] {
        e.compactMap { if case let .noteOn(d, c, n) = $0 { return "\(d.stripID == strip ? "A" : "B") \(c) \(n.number)/\(n.velocity)" }; return nil }
    }
    private func off(_ e: [MusicEvent]) -> [String] {
        e.compactMap { if case let .noteOff(d, _, n) = $0 { return "\(d.stripID == strip ? "A" : "B") \(n.number)" }; return nil }
    }
    private func values(_ e: [MusicEvent]) -> [String] {
        e.compactMap {
            guard case let .midiValue(_, target, value) = $0 else { return nil }
            switch target {
            case let .audioUnitCC(_, cc, _): return "cc\(cc)=\(Int((value * 127).rounded()))"
            case .audioUnitPitchBend: return "bend=\(Int((value * 16383).rounded()))"
            default: return "?"
            }
        }
    }

    func testRealPitchesAndVelocitiesOnChannelOneVelocityZeroIsAnOff() {
        var engine = ready()
        XCTAssertEqual(on(engine.receive(session: input, bytes: [0x93, 60, 101], at: 0)), ["A 0 60/101"], "input channel 4 plays channel 1 of the strip")
        XCTAssertEqual(off(engine.receive(session: input, bytes: [0x93, 60, 0], at: 0)), ["A 60"])
        XCTAssertEqual(engine.soundingNoteCount, 0)
        XCTAssertEqual(on(engine.receive(session: UUID(), bytes: [0x90, 61, 90], at: 0)), [], "a foreign session plays nothing")
    }

    func testAKeyIsItsInputChannelAndNoteAndASecondOnStrikesAgain() {
        var engine = ready()
        _ = engine.receive(session: input, bytes: [0x90, 60, 80], at: 0)
        let again = engine.receive(session: input, bytes: [0x91, 60, 70], at: 0)
        XCTAssertEqual(off(again), ["A 60"]); XCTAssertEqual(on(again), ["A 0 60/70"], "struck again: Off, then On")
        XCTAssertEqual(off(engine.receive(session: input, bytes: [0x81, 60, 0], at: 0)), [], "channel 1 still holds the note")
        XCTAssertEqual(off(engine.receive(session: input, bytes: [0x80, 60, 0], at: 0)), ["A 60"])
    }

    func testThePedalHoldsLiftedKeysAndEndsThemWhenReleased() {
        var engine = ready()
        XCTAssertEqual(values(engine.receive(session: input, bytes: [0xB0, 64, 127], at: 0)), ["cc64=127"])
        _ = engine.receive(session: input, bytes: [0x90, 64, 90, 0x80, 64, 0], at: 0)
        XCTAssertEqual(engine.soundingNoteCount, 1, "the pedal holds it")
        let up = engine.receive(session: input, bytes: [0xB0, 64, 0], at: 0)
        XCTAssertEqual(values(up), ["cc64=0"]); XCTAssertEqual(off(up), ["A 64"])
        XCTAssertEqual(values(engine.receive(session: input, bytes: [0xE0, 0, 0x60, 0xB0, 1, 50], at: 0)), ["bend=12288", "cc1=50"])
    }

    func testANewTargetEndsEverythingAtTheOldOneAndCarriesNothingOver() {
        var engine = ready()
        _ = engine.receive(session: input, bytes: [0xB0, 64, 127, 0x90, 60, 90, 0xE0, 0, 0x60], at: 0)
        let moved = engine.setTarget(other)
        XCTAssertEqual(off(moved), ["A 60"], "at the old target")
        XCTAssertEqual(values(moved), ["cc64=0", "bend=8192"], "pedal up, bend centre at the old target")
        XCTAssertTrue(moved.allSatisfy { if case let .midiValue(d, _, _) = $0 { return d.stripID == strip }; return true })
        XCTAssertEqual(engine.soundingNoteCount, 0)
        XCTAssertEqual(off(engine.receive(session: input, bytes: [0x80, 60, 0], at: 0)), [], "the old key's Off reaches nothing")
        XCTAssertEqual(on(engine.receive(session: input, bytes: [0x90, 62, 90], at: 0)), ["B 0 62/90"])
        XCTAssertEqual(off(engine.setTarget(nil)), ["B 62"])
        XCTAssertEqual(on(engine.receive(session: input, bytes: [0x90, 63, 90], at: 0)), [], "no target: silent")
    }

    func testLossStopAndAudioReleaseEndItAndThePanicSwitchIsNeverPlayed() {
        var engine = ready(reserved: [.init(channel: 0, message: .note(36))])
        XCTAssertEqual(on(engine.receive(session: input, bytes: [0x90, 36, 100], at: 0)), [], "the panic footswitch's note")
        _ = engine.receive(session: input, bytes: [0x90, 60, 90], at: 0)
        XCTAssertEqual(off(engine.releaseAudio(stripID: other)), [], "another strip's release")
        XCTAssertEqual(off(engine.releaseAudio(stripID: strip)), ["A 60"])
        _ = engine.receive(session: input, bytes: [0x90, 61, 90], at: 0)
        XCTAssertEqual(off(engine.stop()), ["A 61"])
        _ = engine.receive(session: input, bytes: [0x90, 62, 90], at: 0)
        XCTAssertEqual(off(engine.disconnected(session: UUID())), [], "a foreign session's loss")
        XCTAssertEqual(off(engine.disconnected(session: input)), ["A 62"])
        XCTAssertEqual(engine.target, strip, "the target stays reserved after a loss")
    }

    /// Codex R4b: a partly received message never completes after a release.
    func testAPartlyReceivedMessageEndsWithEveryRelease() {
        let releases: [(String, (inout AuditionKeyboardEngine) -> [MusicEvent])] = [
            ("target", { $0.setTarget(self.other) }), ("stop", { $0.stop() }),
            ("audio", { $0.releaseAudio(stripID: nil) })]
        for (name, release) in releases {
            var engine = ready()
            XCTAssertEqual(on(engine.receive(session: input, bytes: [0x90, 60], at: 0)), [], "incomplete")
            _ = release(&engine)
            // Stop and audio release keep the target: the rest is checked there, no target change hides it.
            let at = name == "target" ? "B" : "A"
            XCTAssertEqual(on(engine.receive(session: input, bytes: [100], at: 0)), [], "\(name): no stale note")
            XCTAssertEqual(on(engine.receive(session: input, bytes: [61, 90], at: 0)), [], "\(name): no stale running status")
            XCTAssertEqual(on(engine.receive(session: input, bytes: [0x90, 62, 90], at: 0)), ["\(at) 0 62/90"], "\(name): a full message plays")
        }
    }

    func testASplitMessageWithoutABoundaryStillPlaysAndNilToTargetDropsAPartlyReceivedOne() {
        var engine = ready()
        _ = engine.receive(session: input, bytes: [0x90, 60], at: 0)
        XCTAssertEqual(on(engine.receive(session: input, bytes: [90], at: 0)), ["A 0 60/90"], "split across packets")
        XCTAssertEqual(on(engine.receive(session: input, bytes: [61, 80], at: 0)), ["A 0 61/80"], "running status")
        var silent = AuditionKeyboardEngine()
        _ = silent.connected(session: input, reserved: [])
        _ = silent.receive(session: input, bytes: [0x90, 60], at: 0)
        _ = silent.setTarget(strip)
        XCTAssertEqual(on(silent.receive(session: input, bytes: [100], at: 0)), [], "nil → target: no stale note")
    }

    /// Codex R4b: after an overload with a lost velocity byte a running-status
    /// pair invents no note; a new full status plays normally.
    func testTheRegistryOverloadResynchronises() {
        var sources = PlayingSourceRegistry()
        _ = sources.setAuditionTarget(strip)
        _ = sources.midi(.audition, .connected(session: input, reserved: []))
        _ = sources.midi(.audition, .bytes(session: input, [0x90, 60], time: 0))
        _ = sources.overloadMIDI(.audition, session: input)
        XCTAssertEqual(on(sources.midi(.audition, .bytes(session: input, [62, 100], time: 0))), [], "no invented or swapped note")
        XCTAssertEqual(on(sources.midi(.audition, .bytes(session: input, [0x90, 63, 90], time: 0))), ["A 0 63/90"])
    }
}
