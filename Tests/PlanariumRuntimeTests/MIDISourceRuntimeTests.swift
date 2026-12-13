import XCTest
import PlanariumDomain
@testable import PlanariumRuntime

/// MIDI source stage 2c: MIDI controller sources play in the same runtime as
/// scanner and pad, through the source registry. Panic ends them; a backlog
/// ends only the overloaded source; asleep, MIDI bytes play nothing.
final class MIDISourceRuntimeTests: RuntimeTestCase {
    private let sourceUUID = UUID(uuidString: "2C000000-0000-0000-0000-0000000000F1")!
    private let device = UUID(uuidString: "2C000000-0000-0000-0000-0000000000F2")!
    private func bytes(_ boundary: FakeBoundary) -> [[UInt8]] { boundary.receipts.map(\.bytes) }

    private func layout(_ scanner: CompiledInstrument, note: Int = 50) throws -> [CompiledMIDIControllerLayout] {
        let layout = MIDIControllerLayout(id: sourceUUID, name: "FCB1010", assignments: [
            .init(name: "Pedal 1", color: .green, address: .init(channel: 0, message: .note(36)), mode: .gate,
                  routing: .init(target: .midiNote(channel: 2), program: .singleNote(note: note, velocity: 90, transition: .retrigger)))])
        return try CompiledMIDIControllerLayout.compileInOrder([layout], sumEndpoint: scanner.sumMIDIEndpoint, established: scanner.outputClaims())
    }
    private var id: PlayingSourceID { MIDIControllerLayout(id: sourceUUID, name: "").sourceID }

    func testAMIDISourcePlaysBesideTheScannerAndPanicEndsIt() throws {
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled(notes: false)
        try start(c, instrument: scanner)
        c.runtime.install(scanner, controller: nil, midi: try layout(scanner))
        c.runtime.midiSource(id, .connected(session: device))
        c.runtime.midiSource(id, .bytes(session: device, [0x90, 36, 77], time: clock.now))
        flush(c.runtime)
        XCTAssertTrue(bytes(midi).contains([0x92, 50, 77]), "the pedal plays with its own velocity")
        c.runtime.panic()
        flush(c.runtime)
        XCTAssertTrue(midi.sounding.isEmpty)
        c.runtime.midiSource(id, .bytes(session: device, [0x90, 36, 0, 0x90, 36, 80], time: clock.now))
        flush(c.runtime)
        XCTAssertEqual(midi.sounding, [2 * 128 + 50], "after a real release the pedal plays again")
        c.runtime.midiSource(id, .disconnected(session: device))
        flush(c.runtime)
        XCTAssertTrue(midi.sounding.isEmpty, "the source's loss ends its note")
    }

    func testAsleepMIDIBytesPlayNothing() throws {
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled(notes: false)
        try start(c, instrument: scanner)
        c.runtime.install(scanner, controller: nil, midi: try layout(scanner))
        c.runtime.midiSource(id, .connected(session: device))
        c.runtime.sleep()
        c.runtime.midiSource(id, .bytes(session: device, [0x90, 36, 77], time: clock.now))
        flush(c.runtime)
        XCTAssertFalse(bytes(midi).contains { $0.first == 0x92 })
    }

    /// Beyond the backlog one source-local overload release follows; the held
    /// pedal stays silent until released, and every accepted edge sounded.
    func testAMIDIBacklogReleasesOnlyThatSourceOnce() throws {
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled(notes: false)
        try start(c, instrument: scanner)
        c.runtime.install(scanner, controller: nil, midi: try layout(scanner))
        c.runtime.midiSource(id, .connected(session: device))
        flush(c.runtime)
        let gate = DispatchSemaphore(value: 0), held = DispatchSemaphore(value: 0)
        final class Once: @unchecked Sendable { let lock = NSLock(); var done = false }
        let once = Once()
        midi.setHook { _ in
            once.lock.lock(); let first = !once.done; once.done = true; once.lock.unlock()
            if first { held.signal(); gate.wait() }
        }
        c.runtime.midiSource(id, .bytes(session: device, [0x90, 36, 90], time: clock.now))
        held.wait()
        let limit = PerformanceRuntime.midiBacklogLimit
        for index in 0..<(limit + 10) {
            c.runtime.midiSource(id, .bytes(session: device, index % 2 == 0 ? [0x80, 36, 0] : [0x90, 36, 90], time: clock.now))
        }
        gate.signal()
        flush(c.runtime)
        midi.setHook(nil)
        XCTAssertEqual(bytes(midi).filter { $0 == [0x92, 50, 90] }.count, 1 + limit / 2, "every accepted press sounds")
        XCTAssertTrue(midi.sounding.isEmpty, "the overload release leaves nothing sounding")
        c.runtime.midiSource(id, .bytes(session: device, [0x80, 36, 0, 0x90, 36, 90], time: clock.now))
        flush(c.runtime)
        XCTAssertEqual(midi.sounding, [2 * 128 + 50], "accepted again after the release")
    }

    /// Codex 2c P2: a backlog of an old or foreign session neither releases
    /// nor refuses the current session; the current session's own backlog
    /// releases it once.
    func testAForeignSessionsBacklogLeavesTheCurrentSessionAlone() throws {
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled(notes: false)
        try start(c, instrument: scanner)
        c.runtime.install(scanner, controller: nil, midi: try layout(scanner))
        let old = UUID()
        c.runtime.midiSource(id, .connected(session: device))
        c.runtime.midiSource(id, .bytes(session: device, [0x90, 36, 90], time: clock.now))
        flush(c.runtime)
        XCTAssertEqual(midi.sounding, [2 * 128 + 50])
        let gate = DispatchSemaphore(value: 0), held = DispatchSemaphore(value: 0)
        c.runtime.perform { held.signal(); gate.wait() }
        held.wait()
        for _ in 0..<(PerformanceRuntime.midiBacklogLimit + 10) {
            c.runtime.midiSource(id, .bytes(session: old, [0x80, 36, 0], time: clock.now))
        }
        // The current session is still accepted behind the old one's backlog.
        c.runtime.midiSource(id, .bytes(session: device, [0x90, 37, 90], time: clock.now))
        gate.signal()
        flush(c.runtime)
        XCTAssertEqual(midi.sounding, [2 * 128 + 50], "the held pedal of the current session keeps sounding")
        c.runtime.midiSource(id, .bytes(session: device, [0x80, 36, 0], time: clock.now))
        flush(c.runtime)
        XCTAssertTrue(midi.sounding.isEmpty, "and is released by its own Off")
    }

    /// Codex 2c: controls of a MIDI source follow its own ownership: a scanner
    /// loss leaves its sustain alone; its own loss and its removal reset it.
    func testAMIDISustainSurvivesScannerLossAndEndsWithItsSourceOrItsRemoval() throws {
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled()
        try start(c, instrument: scanner)
        let pedal = MIDIControllerLayout(id: sourceUUID, name: "FCB", assignments: [
            .init(name: "Sustain", color: .green, address: .init(channel: 0, message: .controlChange(64)), mode: .gate,
                  routing: .init(target: .midiCC(channel: 0, controller: 64), program: .constant(1)))])
        let plan = try CompiledMIDIControllerLayout.compileInOrder([pedal], sumEndpoint: scanner.sumMIDIEndpoint, established: scanner.outputClaims())
        XCTAssertTrue(plan[0].conflicts.isEmpty, "the scanner plays notes, the source owns the controls")
        c.runtime.install(scanner, controller: nil, midi: plan)
        c.runtime.midiSource(id, .connected(session: device))
        c.runtime.midiSource(id, .bytes(session: device, [0xB0, 64, 127], time: clock.now))
        flush(c.runtime)
        XCTAssertTrue(bytes(midi).contains([0xB0, 64, 127]))
        var before = bytes(midi).count
        c.runtime.sessionEnded(session, reason: .failure)
        flush(c.runtime)
        XCTAssertFalse(Array(bytes(midi)[before...]).contains([0xB0, 64, 0]), "the scanner's loss leaves the source's sustain")
        c.runtime.midiSource(id, .disconnected(session: device))
        flush(c.runtime)
        XCTAssertEqual(bytes(midi).last, [0xB0, 64, 0], "the source's own loss resets its sustain")

        let next = UUID()
        c.runtime.midiSource(id, .connected(session: next))
        c.runtime.midiSource(id, .bytes(session: next, [0xB0, 64, 127], time: clock.now))
        flush(c.runtime)
        XCTAssertEqual(bytes(midi).last, [0xB0, 64, 127])
        before = bytes(midi).count
        c.runtime.installMIDISources([])
        flush(c.runtime)
        XCTAssertTrue(Array(bytes(midi)[before...]).contains([0xB0, 64, 0]), "removing the source resets its sustain")
    }
}
