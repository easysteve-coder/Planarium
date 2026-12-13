import XCTest
import PlanariumDomain
import PlanariumMusicCore
import PlanariumHostClockDSP
@testable import PlanariumRuntime

/// BEWEGUNG G3b: the pad pulses in time with the host clock. Feedback only;
/// stops, Panic and late timers end or skip it, never catch up.
final class BeatPulseRuntimeTests: RuntimeTestCase {
    private let pad = UUID(uuidString: "00000000-0000-0000-0000-0000000000C1")!
    private final class Log: @unchecked Sendable {
        let lock = NSLock(); var haptic: [(Double, Double)] = []; var flash: [ControllerPulseRequest] = []
        func add(_ time: Double, _ s: Double) { lock.lock(); haptic.append((time, s)); lock.unlock() }
        func add(_ f: ControllerPulseRequest) { lock.lock(); flash.append(f); lock.unlock() }
        var strengths: [Double] { lock.lock(); defer { lock.unlock() }; return haptic.map(\.1) }
        var flashes: [ControllerPulseRequest] { lock.lock(); defer { lock.unlock() }; return flash }
    }
    private func snapshot(beat: Double = 0, seconds: Double, tempo: Double = 120, previous: Double? = nil) -> PlanariumHostClockSnapshot {
        .init(tempo: tempo, beat: beat, seconds: seconds, previousTempo: previous ?? tempo, generation: 0, transport: 0, moving: 1)
    }

    /// The clock's wakes reach Q asynchronously (a dispatch source): wait until seen.
    private func until(_ runtime: PerformanceRuntime, _ condition: () -> Bool, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(2)
        repeat { flush(runtime) } while !condition() && Date() < deadline
        XCTAssertTrue(condition(), message, file: file, line: line)
    }

    func testTheNextBeatStartsAtTheStartAndFollowsTheBar() throws {
        let every = ControllerBeatPulse(accent: .everyBeat, beatsPerBar: 4, strength: 0.8)
        // A start announced 50 ms ahead: beat 0 at the start, never before.
        var beat = try XCTUnwrap(BeatPulseSchedule.next(snapshot(seconds: 10.05), pulse: every, notBefore: 10, after: nil, continuing: false))
        XCTAssertEqual(beat.index, 0); XCTAssertEqual(beat.deadline, 10.05, accuracy: 1e-9); XCTAssertEqual(beat.strength, 0.8)
        beat = try XCTUnwrap(BeatPulseSchedule.next(snapshot(seconds: 10.05), pulse: every, notBefore: 10.06, after: 0, continuing: true))
        XCTAssertEqual(beat.index, 1); XCTAssertEqual(beat.deadline, 10.55, accuracy: 1e-9); XCTAssertEqual(beat.strength, 0.48, "off-beats 60 %")
        // Continuing from 3.5 into a start announced ahead: no beat 3 before the start.
        beat = try XCTUnwrap(BeatPulseSchedule.next(snapshot(beat: 3.5, seconds: 10.05), pulse: every, notBefore: 10, after: nil, continuing: false))
        XCTAssertEqual(beat.index, 4); XCTAssertEqual(beat.deadline, 10.30, accuracy: 1e-9)
        // A tempo change announced ahead while moving: beat 3 still on the old tempo.
        beat = try XCTUnwrap(BeatPulseSchedule.next(snapshot(beat: 3.1, seconds: 10.05, tempo: 60, previous: 120), pulse: every, notBefore: 10, after: nil, continuing: true))
        XCTAssertEqual(beat.index, 3); XCTAssertEqual(beat.deadline, 10.0, accuracy: 1e-9)
        let downbeat = ControllerBeatPulse(accent: .downbeat, beatsPerBar: 3, strength: 0.5)
        beat = try XCTUnwrap(BeatPulseSchedule.next(snapshot(seconds: 10), pulse: downbeat, notBefore: 10.1, after: 0, continuing: true))
        XCTAssertEqual(beat.index, 3); XCTAssertEqual(beat.deadline, 11.5, accuracy: 1e-9); XCTAssertEqual(beat.strength, 0.5)
        // Codex G3b D: a re-plan 10 ms after beat 1 keeps it (its pulse has 50 ms left).
        beat = try XCTUnwrap(BeatPulseSchedule.next(snapshot(seconds: 10.05), pulse: every,
                                                    notBefore: 10.56 - BeatPulseSchedule.duration + BeatPulseSchedule.minimumRest, after: 0, continuing: true))
        XCTAssertEqual(beat.index, 1); XCTAssertEqual(beat.deadline, 10.55, accuracy: 1e-9)
        var stopped = snapshot(seconds: 10); stopped.moving = 0
        XCTAssertNil(BeatPulseSchedule.next(stopped, pulse: every, notBefore: 10, after: nil, continuing: true))
        XCTAssertNil(BeatPulseSchedule.next(snapshot(beat: 1e300, seconds: 10), pulse: every, notBefore: 10, after: nil, continuing: true))
    }

    func testTheFlashIsSeenOverWhiteAndOverColour() {
        XCTAssertEqual(BeatPulseSchedule.flash(over: nil), .init(red: 1, green: 0.35, blue: 0), "the white rest light flashes amber")
        XCTAssertEqual(BeatPulseSchedule.flash(over: .init(red: 1, green: 1, blue: 1)), .init(red: 1, green: 0.35, blue: 0))
        XCTAssertEqual(BeatPulseSchedule.flash(over: .purple), .init(red: 1, green: 1, blue: 1))
    }

    func testThePadPulsesInTimeSkipsLateBeatsAndPanicLocksUntilANewStart() throws {
        let clock = FakeClock(), host = HostMusicalClock(), midi = FakeBoundary()
        let c = PerformanceRuntimeFactory.make(clock: clock, ports: [RuntimePorts.midi(id: midiID, boundary: midi)], hostClock: host)
        let scanner = try compiled(notes: false)
        try start(c, instrument: scanner)
        let log = Log()
        c.runtime.onControllerPulse = { log.add(clock.now, $0.strength); log.add($0) }
        let pulse = ControllerBeatPulse(accent: .everyBeat, beatsPerBar: 4, strength: 0.8, light: true)
        c.runtime.installController(try CompiledControllerLayout(.init(layers: [], beatPulse: pulse), source: .controller(0),
                                                                 sumEndpoint: scanner.sumMIDIEndpoint, established: scanner.outputClaims()))
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        c.runtime.controller(.state(session: pad, sequence: 1, time: clock.now, .neutral))
        flush(c.runtime)
        let sent = midi.receipts.count
        // Send transport starts 50 ms ahead (the clock driver's lead).
        host.configure(.send, documentTempo: 120, at: 10)
        host.updateInternal(tempo: 120, at: 10.05, playing: true, reset: true)
        until(c.runtime, { clock.deadlines.contains { abs($0 - 10.05) < 1e-9 } }, "planned")
        XCTAssertEqual(clock.deadlines.filter { $0 > 10 }.min() ?? 0, 10.05, accuracy: 1e-9, "beat 0 at the start, not before")
        XCTAssertFalse(log.strengths.contains { $0 > 0 })
        clock.advance(10.05); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 0.8, "downbeat pulse")
        XCTAssertEqual(log.flashes.last?.session, pad)
        XCTAssertEqual(log.flashes.last?.color, .init(red: 1, green: 0.35, blue: 0))
        XCTAssertEqual(log.flashes.last?.until ?? 0, 10.11, accuracy: 1e-9)
        clock.advance(10.111); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 0); XCTAssertNil(log.flashes.last?.color)
        clock.advance(10.55); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 0.48, "beat 1, 60 %")
        clock.advance(10.611); flush(c.runtime)
        // Q late past beat 2's whole pulse: skipped, no catch-up burst.
        let before = log.strengths.count
        clock.advance(11.2); flush(c.runtime)
        XCTAssertEqual(log.strengths.count, before, "a pulse that would already be over is not started: \(log.haptic)")
        XCTAssertEqual(clock.deadlines.filter { $0 > 11.2 }.min() ?? 0, 11.55, accuracy: 1e-9, "the next fresh beat")
        // Late by 30 ms: only the rest of the pulse (until stays beat + 60 ms).
        clock.advance(11.58); flush(c.runtime)
        XCTAssertEqual(log.flashes.last?.until ?? 0, 11.61, accuracy: 1e-9)
        clock.advance(11.611); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 0)
        XCTAssertEqual(midi.receipts.count, sent, "the pulse sends no MIDI: \(midi.receipts.map(\.bytes))")

        // Panic: locked while the transport runs on, through a tempo change.
        c.runtime.panic(); flush(c.runtime)
        let atPanic = log.strengths.count
        host.updateInternal(tempo: 130, at: 11.7)
        clock.advance(13); flush(c.runtime)
        XCTAssertEqual(log.strengths.count, atPanic, "no pulse after Panic, also not after a tempo change")
        XCTAssertTrue(clock.deadlines.filter { $0 > 13 }.isEmpty)
        // A real new start opens it again.
        host.updateInternal(tempo: 120, at: 13, playing: false)
        host.updateInternal(tempo: 120, at: 13.1, playing: true, reset: true)
        until(c.runtime, { clock.deadlines.contains { abs($0 - 13.1) < 1e-9 } }, "planned after the new start")
        clock.advance(13.1); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 0.8, "pulses again after a new start")
        // A stop during the pulse ends it at once, not at its 60 ms.
        host.updateInternal(tempo: 120, at: 13.12, playing: false)
        until(c.runtime, { log.strengths.last == 0 && log.flashes.last?.color == nil }, "a stop ends the pulse at once")
        XCTAssertFalse(clock.deadlines.contains { $0 > 13.12 && $0 < 13.2 }, "")
        clock.advance(14); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 0)
    }

    func testAUserStopLocksAndSleepOrDisconnectEndThePulse() throws {
        let clock = FakeClock(), host = HostMusicalClock()
        let c = PerformanceRuntimeFactory.make(clock: clock, ports: [RuntimePorts.midi(id: midiID, boundary: FakeBoundary())], hostClock: host)
        let scanner = try compiled()
        try start(c, instrument: scanner)
        let log = Log()
        c.runtime.onControllerPulse = { log.add(clock.now, $0.strength); log.add($0) }
        c.runtime.installController(try CompiledControllerLayout(.init(layers: [], beatPulse: .init(beatsPerBar: 1, strength: 1, light: false)), source: .controller(0),
                                                                 sumEndpoint: scanner.sumMIDIEndpoint, established: scanner.outputClaims()))
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        host.configure(.send, documentTempo: 120, at: 10)
        host.updateInternal(tempo: 120, at: 10.05, playing: true, reset: true)
        until(c.runtime, { clock.deadlines.contains { abs($0 - 10.05) < 1e-9 } }, "planned")
        clock.advance(10.05); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 1)
        c.runtime.sleep(); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 0, "asleep: still at once")
        clock.advance(10.2); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 0)
        c.runtime.wake(); flush(c.runtime)
        clock.advance(10.55); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 1, "awake: on at the next fresh beat")
        c.runtime.controller(.disconnected(session: pad)); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 0, "the pad left")
        c.runtime.controller(.connected(session: other, name: "DualSense"))
        c.runtime.stop(); flush(c.runtime)
        let atStop = log.strengths.count
        clock.advance(14); flush(c.runtime)
        XCTAssertEqual(log.strengths.count, atStop, "a user stop locks like Panic while the clock runs")
    }

    private func running(_ pulse: ControllerBeatPulse = .init(beatsPerBar: 1, strength: 1, light: true))
        throws -> (FakeClock, HostMusicalClock, PerformanceComposition, Log, CompiledInstrument) {
        let clock = FakeClock(), host = HostMusicalClock()
        let c = PerformanceRuntimeFactory.make(clock: clock, ports: [RuntimePorts.midi(id: midiID, boundary: FakeBoundary())], hostClock: host)
        let scanner = try compiled(notes: false)
        try start(c, instrument: scanner)
        let log = Log()
        c.runtime.onControllerPulse = { log.add(clock.now, $0.strength); log.add($0) }
        c.runtime.installController(try CompiledControllerLayout(.init(layers: [], beatPulse: pulse), source: .controller(0),
                                                                 sumEndpoint: scanner.sumMIDIEndpoint, established: scanner.outputClaims()))
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        host.configure(.send, documentTempo: 120, at: 10)
        host.updateInternal(tempo: 120, at: 10.05, playing: true, reset: true)
        until(c.runtime, { clock.deadlines.contains { abs($0 - 10.05) < 1e-9 } }, "planned")
        clock.advance(10.05); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 1)
        clock.advance(10.111); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 0)
        return (clock, host, c, log, scanner)
    }

    /// Codex G3b C: the clock restarts while Q is busy and the old beat's timer
    /// is already queued; the old phase never pulses.
    func testABeatQueuedBeforeAClockJumpDoesNotPulseTheOldPhase() throws {
        let (clock, host, c, log, _) = try running()
        let hold = DispatchSemaphore(value: 0)
        c.runtime.perform { hold.wait() }
        clock.advance(10.55) // beat 1's timer queues behind the held Q
        host.updateInternal(tempo: 120, at: 10.3, playing: true, reset: true) // restart from the top: beat 1 now lies at 10.8
        let before = log.strengths.count
        hold.signal()
        until(c.runtime, { !clock.deadlines.contains { abs($0 - 10.55) < 1e-9 } && clock.deadlines.contains { abs($0 - 10.8) < 1e-9 } }, "re-planned on the new phase")
        XCTAssertEqual(log.strengths.count, before, "nothing of the old phase: \(log.haptic)")
        clock.advance(10.8); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 1, "the new phase pulses")
    }

    /// Codex G3b F: a new preset ends a running pulse at once, also with the
    /// same pulse setting; the old end timer is void, the next fresh beat plays.
    func testANewPresetEndsTheRunningPulse() throws {
        let (clock, _, c, log, _) = try running()
        clock.advance(10.55); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 1)
        let layer = SpatialDocumentLayer(id: UUID(), name: "Other", color: .orange, isVisible: true, isActive: true, isLocked: false, isSoloed: false,
                                         cells: [], routings: [], cellOverrides: [:])
        let replacement = try InstrumentCompiler.compile(.init(spatial: try SpatialDocument(latticeVersion: .polarDeviceV2, layers: [layer], selectedLayerID: layer.id),
                                                              detection: .allStagesOff, revision: .init(session: other, counter: 1)))
        c.runtime.install(replacement); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 0, "ended at once, before its 60 ms")
        XCTAssertNil(log.flashes.last?.color)
        let count = log.strengths.count
        clock.advance(10.611); flush(c.runtime)
        XCTAssertEqual(log.strengths.count, count, "the old end timer is void")
        clock.advance(11.05); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 1, "the next fresh beat")
    }

    /// Codex G3b B: after Panic a Continue while the clock runs opens the pulse
    /// again; ticks coming back after a loss do not.
    func testAfterPanicOnlyARealContinueStartsThePulseAgain() throws {
        let clock = FakeClock(), host = HostMusicalClock()
        let c = PerformanceRuntimeFactory.make(clock: clock, ports: [RuntimePorts.midi(id: midiID, boundary: FakeBoundary())], hostClock: host)
        let scanner = try compiled(notes: false)
        try start(c, instrument: scanner)
        let log = Log()
        c.runtime.onControllerPulse = { log.add(clock.now, $0.strength); log.add($0) }
        c.runtime.installController(try CompiledControllerLayout(.init(layers: [], beatPulse: .init(beatsPerBar: 1, strength: 1, light: false)), source: .controller(0),
                                                                 sumEndpoint: scanner.sumMIDIEndpoint, established: scanner.outputClaims()))
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        host.configure(.receive, documentTempo: 120, at: 10)
        host.updateExternal(tempo: 120, beat: 0, at: 10.05, playing: true, resetPosition: true, started: true)
        until(c.runtime, { clock.deadlines.contains { abs($0 - 10.05) < 1e-9 } }, "planned")
        c.runtime.panic(); flush(c.runtime)
        XCTAssertTrue(clock.deadlines.filter { $0 > 10 }.isEmpty, "Panic: nothing planned")
        host.updateExternal(tempo: 120, beat: 1, at: 10.55, playing: false) // clock lost
        host.updateExternal(tempo: 120, beat: 2, at: 11.05, playing: true) // ticks come back
        clock.advance(11.05)
        for _ in 0..<5 { flush(c.runtime) }
        XCTAssertTrue(clock.deadlines.filter { $0 > 11 }.isEmpty, "a returning clock stays locked")
        host.updateExternal(tempo: 120, beat: 2, at: 11.0, playing: true, started: true) // Continue (FB), same tempo, beat 2.1 now
        until(c.runtime, { clock.deadlines.contains { abs($0 - 11.5) < 1e-9 } }, "Continue plans the next beat")
        clock.advance(11.5); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 1)
    }

    /// Codex G3b D, pair: a beat already pending keeps its late rest across a
    /// tempo wake; after a fresh start (wake) no earlier beat comes back.
    func testATempoWakeKeepsThePendingLateBeatButRevivesNoOther() throws {
        let (clock, host, c, log, _) = try running()
        // (1) beat 1 is pending; the tempo wake reaches Q before its due timer.
        let hold = DispatchSemaphore(value: 0)
        c.runtime.perform { hold.wait() }
        host.updateInternal(tempo: 121, at: 10.5)
        Thread.sleep(forTimeInterval: 0.1) // the wake queues behind the held Q first
        clock.advance(10.56)
        hold.signal()
        for _ in 0..<5 { flush(c.runtime) }
        XCTAssertEqual(log.strengths.last, 1, "the pending beat still pulses its rest: \(log.haptic)")
        clock.advance(10.62); flush(c.runtime)
        XCTAssertEqual(log.strengths.last, 0)
        // (2) asleep across beat 2; awake right after it, then a tempo wake.
        c.runtime.sleep(); flush(c.runtime)
        clock.advance(11.06)
        c.runtime.wake(); flush(c.runtime)
        let count = log.strengths.count
        host.updateInternal(tempo: 122, at: 11.06)
        for _ in 0..<5 { flush(c.runtime) }
        clock.advance(11.08); flush(c.runtime)
        XCTAssertEqual(log.strengths.count, count, "beat 2 was never pending after the wake: \(log.haptic)")
        XCTAssertTrue(clock.deadlines.contains { $0 > 11.4 && $0 < 11.6 }, "the next fresh beat")
    }
}
