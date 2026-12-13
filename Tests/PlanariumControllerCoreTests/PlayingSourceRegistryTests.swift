import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerCore

/// MIDI source stage 2c: every non-scanner source behind one registry. A
/// source's own loss ends only it; Panic and stop end all; a plan change ends
/// a source that is no longer in it; priority is document order.
final class PlayingSourceRegistryTests: XCTestCase {
    private let a = UUID(uuidString: "2C000000-0000-0000-0000-0000000000A1")!, b = UUID(uuidString: "2C000000-0000-0000-0000-0000000000B1")!
    private let sessionA = UUID(), sessionB = UUID()
    private let key = MIDIControlAddress(channel: 0, message: .note(36))

    private func source(_ id: UUID, channel: UInt8, note: Int) -> MIDIControllerLayout {
        .init(id: id, name: "S", assignments: [.init(name: "k", color: .green, address: key, mode: .gate,
            routing: .init(target: .midiNote(channel: channel), program: .singleNote(note: note, velocity: 90, transition: .retrigger)))])
    }
    private func ons(_ events: [MusicEvent]) -> [UInt8] { events.compactMap { if case let .noteOn(_, _, n) = $0 { return n.number }; return nil } }
    private func offs(_ events: [MusicEvent]) -> [UInt8] { events.compactMap { if case let .noteOff(_, _, n) = $0 { return n.number }; return nil } }

    private func registry(_ layouts: [MIDIControllerLayout]) throws -> PlayingSourceRegistry {
        var r = PlayingSourceRegistry()
        _ = r.install(pad: nil, midi: try CompiledMIDIControllerLayout.compileInOrder(layouts, sumEndpoint: nil, established: []), at: 0)
        _ = r.midi(MIDIControllerLayout(id: a, name: "").sourceID, .connected(session: sessionA))
        _ = r.midi(MIDIControllerLayout(id: b, name: "").sourceID, .connected(session: sessionB))
        return r
    }
    private var idA: PlayingSourceID { MIDIControllerLayout(id: a, name: "").sourceID }
    private var idB: PlayingSourceID { MIDIControllerLayout(id: b, name: "").sourceID }

    func testOneSourcesLossOrOverloadEndsOnlyItAndPanicEndsAll() throws {
        var r = try registry([source(a, channel: 0, note: 60), source(b, channel: 1, note: 62)])
        XCTAssertEqual(ons(r.midi(idA, .bytes(session: sessionA, [0x90, 36, 100], time: 0))), [60])
        XCTAssertEqual(ons(r.midi(idB, .bytes(session: sessionB, [0x90, 36, 100], time: 0))), [62])
        XCTAssertEqual(r.soundingNoteCount, 2)
        XCTAssertEqual(offs(r.midi(idA, .disconnected(session: sessionA))), [60], "A's loss ends A only")
        XCTAssertEqual(r.soundingNoteCount, 1)
        XCTAssertEqual(offs(r.midi(idB, .bytes(session: sessionA, [0x80, 36, 0], time: 0))), [], "a foreign session is ignored")
        _ = r.midi(idA, .connected(session: sessionA))
        _ = r.midi(idA, .bytes(session: sessionA, [0x90, 36, 100], time: 0.1))
        XCTAssertEqual(offs(r.overloadMIDI(idB, session: sessionA)), [], "a foreign session's overload ends nothing")
        XCTAssertEqual(offs(r.overloadMIDI(idB, session: sessionB)), [62], "B's overload ends B only")
        XCTAssertEqual(r.soundingNoteCount, 1)
        XCTAssertEqual(offs(r.panic()), [60])
        XCTAssertEqual(r.soundingNoteCount, 0)
    }

    func testAPlanWithoutASourceEndsItAndAKeptSourceKeepsSoundingAndItsConnection() throws {
        // The same document source keeps its routing ids across plans.
        let kept = source(a, channel: 0, note: 60)
        var r = try registry([kept, source(b, channel: 1, note: 62)])
        _ = r.midi(idA, .bytes(session: sessionA, [0x90, 36, 100], time: 0))
        _ = r.midi(idB, .bytes(session: sessionB, [0x90, 36, 100], time: 0))
        let next = try CompiledMIDIControllerLayout.compileInOrder([kept], sumEndpoint: nil, established: [])
        let events = r.install(pad: nil, midi: next, at: 1)
        XCTAssertEqual(offs(events), [62], "the removed source ends")
        XCTAssertEqual(r.midiSourceIDs, [idA])
        XCTAssertEqual(r.soundingNoteCount, 1, "the kept source keeps its note")
        XCTAssertEqual(offs(r.midi(idA, .bytes(session: sessionA, [0x80, 36, 0], time: 2))), [60], "and its connection")
        XCTAssertEqual(r.midi(idB, .bytes(session: sessionB, [0x90, 36, 100], time: 2)), [], "a removed source plays nothing")
    }

    func testPriorityIsDocumentOrderAfterScannerAndPad() throws {
        let first = source(a, channel: 0, note: 60), second = source(b, channel: 0, note: 62)
        let compiled = try CompiledMIDIControllerLayout.compileInOrder([first, second], sumEndpoint: nil, established: [])
        XCTAssertTrue(compiled[0].conflicts.isEmpty)
        XCTAssertEqual(compiled[1].conflicts.count, 1, "the later source does not share the earlier one's notes")
        XCTAssertTrue(compiled[1].playable.isEmpty)
        let pad = try CompiledControllerLayout(.init(layers: [.init(name: "p", color: .blue, element: .cross,
            routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 48, velocity: 90, transition: .retrigger)))]),
            source: .controller(0), sumEndpoint: nil)
        let afterPad = try CompiledMIDIControllerLayout.compileInOrder([first], sumEndpoint: nil, established: pad.establishedClaims)
        XCTAssertEqual(afterPad[0].conflicts.count, 1, "the pad comes before every MIDI source")
    }
}
