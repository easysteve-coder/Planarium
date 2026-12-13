import XCTest
import PlanariumMusicCore
import PlanariumControllerCore
import PlanariumDomain
import PlanariumRuntime

/// R4b: the audition keyboard plays the strip the installed plan reserves,
/// through that strip's arpeggiator, and ends at the old target on every change.
/// Shared rig of the audition keyboard runtime probes.
class AuditionKeyboardTestCase: RuntimeTestCase {
    let stripB = UUID(uuidString: "00000000-0000-0000-0000-0000000000B7")!
    let keyboard = UUID()

    func document(arp: Bool = false) throws -> InstrumentDocument {
        let cell = PolarDeviceLattice(ring: 100, sector: 180)!
        let layer = SpatialDocumentLayer(id: session, name: "MIDI", color: .blue, isVisible: true, isActive: true, isLocked: false, isSoloed: false,
            cells: [cell], routings: [.init(target: .midiNote(channel: 0), program: .singleNote(note: 50, velocity: 90, transition: .retrigger))], cellOverrides: [:])
        var doc = InstrumentDocument(spatial: try .init(latticeVersion: .polarDeviceV2, layers: [layer], selectedLayerID: session),
                                     detection: .allStagesOff, revision: .init(session: session, counter: 1), channels: [.init(), .init(id: stripB)])
        if arp { doc.channels[0].midiEffects = [.init(arpeggiator: .init())] }
        return doc
    }
}

final class AuditionKeyboardRuntimeTests: AuditionKeyboardTestCase {
    func testTheKeyboardPlaysOnlyTheReservedStripAndMovesWithTheReservation() throws {
        let runtime = PerformanceRuntime(clock: FakeClock(), mailbox: .init())
        let a = FakeBoundary(), b = FakeBoundary()
        runtime.attach(RuntimePorts.audioUnit(stripID: InstrumentChannel.legacyID, boundary: a))
        runtime.attach(RuntimePorts.audioUnit(stripID: stripB, boundary: b))
        let compiled = try InstrumentCompiler.compile(document())
        runtime.install(compiled); runtime.sessionBegan(session)
        runtime.midiSource(.audition, .connected(session: keyboard))
        runtime.midiSource(.audition, .bytes(session: keyboard, [0x90, 61, 99], time: 0)); flush(runtime)
        XCTAssertEqual([a.sounding, b.sounding], [[], []], "nothing reserved: silent")
        runtime.install(compiled.reserving([InstrumentChannel.legacyID])); flush(runtime)
        runtime.midiSource(.audition, .bytes(session: keyboard, [0x90, 62, 99], time: 0)); flush(runtime)
        XCTAssertEqual(a.sounding, [62])
        XCTAssertEqual(a.receipts.last?.bytes, [0x90, 62, 99], "real pitch and velocity, channel 1")
        runtime.install(compiled.reserving([stripB])); flush(runtime)
        XCTAssertEqual(a.sounding, [], "the old target ends")
        runtime.midiSource(.audition, .bytes(session: keyboard, [0x80, 62, 0, 0x90, 64, 80], time: 0)); flush(runtime)
        XCTAssertEqual([a.sounding, b.sounding], [[], [64]])
        runtime.panic(); flush(runtime)
        XCTAssertEqual(b.sounding, [])
        runtime.midiSource(.audition, .bytes(session: keyboard, [0x90, 65, 80], time: 0)); flush(runtime)
        XCTAssertEqual(b.sounding, [65], "after Panic a new key plays")
        runtime.install(compiled.reserving([])); flush(runtime)
        XCTAssertEqual(b.sounding, [], "giving the strip back ends the keyboard there")
    }
}
