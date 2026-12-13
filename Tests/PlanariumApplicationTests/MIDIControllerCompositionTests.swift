import XCTest
import Foundation
import PlanariumDomain
import PlanariumRuntime
import PlanariumMIDI
import PlanariumMusicCore
import PlanariumControllerCore
@testable import PlanariumApplication

/// Codex 2d A: a source that arrives with a document (a loaded preset) and is
/// already bound on this Mac opens its input only after its plan reached the
/// runtime: a byte sent while the device is opening and later bytes play.
@MainActor final class MIDIControllerCompositionTests: XCTestCase {
    final class Input: MIDIClockSource, @unchecked Sendable {
        let receive: @Sendable (MIDIClockPacket) -> Void
        init(_ receive: @escaping @Sendable (MIDIClockPacket) -> Void) { self.receive = receive }
        func close() {}
    }
    final class Opened: @unchecked Sendable { var inputs: [Input] = [] }

    private func ack(_ f: RootFixture) {
        let done = expectation(description: "ack"); f.root.runtime.acknowledge { done.fulfill() }; wait(for: [done], timeout: 5)
    }

    func testABoundSourceLoadedWithTheDocumentPlaysItsFirstAndLaterBytes() throws {
        let source = UUID(uuidString: "2D000000-0000-0000-0000-0000000000C1")!
        let store = UserDefaults(suiteName: "test.midiComposition.\(UUID())")!
        store.set(try JSONEncoder().encode(MIDIControllerBinding(uniqueID: 7, name: "FCB")), forKey: MIDIControllerInputModel.key(source))
        let opened = Opened()
        let f = try RootFixture(midiControllerDefaults: store, midiControllerSourceFactory: { _, receive, _ in
            // The device sends at once, while it is still being opened.
            receive(.init(bytes: [0x90, 36, 100], timestamp: 0, arrival: 0))
            let input = Input(receive); opened.inputs.append(input); return input
        }, midiControllerInputs: { [.init(id: 7, name: "FCB")] })
        defer { var done = false; f.root.terminate { done = true }; let end = Date().addingTimeInterval(5); while !done && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
        try f.install()
        ack(f)
        XCTAssertTrue(opened.inputs.isEmpty, "no source in the document yet")
        let layout = MIDIControllerLayout(id: source, name: "FCB", assignments: [
            .init(name: "Kick", color: .green, address: .init(channel: 0, message: .note(36)), mode: .gate,
                  routing: .init(target: .midiNote(channel: 1), program: .chord(notes: [48], velocity: 100, transition: .retrigger))),
            .init(name: "Snare", color: .blue, address: .init(channel: 0, message: .note(38)), mode: .gate,
                  routing: .init(target: .midiNote(channel: 1), program: .chord(notes: [50], velocity: 100, transition: .retrigger)))])
        try f.root.document.edit { $0.midiControllers = [layout] }
        ack(f)
        XCTAssertNil(f.root.document.notice); XCTAssertEqual(f.root.document.controllerStage.midiConflicts.count, 0, "\(f.root.document.controllerStage.midiConflicts)")
        XCTAssertEqual(opened.inputs.count, 1)
        XCTAssertEqual(f.root.midiControllers.status[source], .connected)
        let sent = { f.midi.sends[0].sent.filter { $0.first == 0x91 || $0.first == 0x81 } }
        XCTAssertEqual(sent().last, [0x91, 48, 100], "the byte sent during opening played")
        opened.inputs[0].receive(.init(bytes: [0x90, 38, 100], timestamp: 0, arrival: 0))
        ack(f)
        XCTAssertEqual(sent().last, [0x91, 50, 100], "a later byte plays too, without binding again")
    }

    final class Routes: @unchecked Sendable { var byEndpoint: [Int32: [@Sendable (MIDIClockPacket) -> Void]] = [:] }

    /// Codex 2d B rest: the panic footswitch moves to the input a MIDI source
    /// plays and its known trigger is pressed at once, before Main ran again:
    /// in either callback order the trigger starts no music; other keys play.
    func testMovingThePanicFootswitchOntoAPlayingInputReservesItsTriggerAtOnce() throws {
        for panicFirst in [true, false] {
            let source = UUID(uuidString: "2D000000-0000-0000-0000-0000000000C2")!
            let store = UserDefaults(suiteName: "test.midiComposition.\(UUID())")!
            store.set(try JSONEncoder().encode(MIDIControllerBinding(uniqueID: 8, name: "FCB")), forKey: MIDIControllerInputModel.key(source))
            store.set(7, forKey: "panicFootswitch.source")
            store.set(try JSONEncoder().encode(PanicFootswitchTrigger(status: 0x90, number: 36, value: 100)!), forKey: "panicFootswitch.trigger")
            let panicRoutes = Routes(), musicRoutes = Routes()
            let f = try RootFixture(footswitchDefaults: store, footswitchSourceFactory: { id, receive, _ in
                panicRoutes.byEndpoint[id, default: []].append(receive); return Input(receive)
            }, midiControllerDefaults: store, midiControllerSourceFactory: { id, receive, _ in
                musicRoutes.byEndpoint[id, default: []].append(receive); return Input(receive)
            }, midiControllerInputs: { [.init(id: 7, name: "Pedal"), .init(id: 8, name: "FCB")] })
            defer { var done = false; f.root.terminate { done = true }; let end = Date().addingTimeInterval(5); while !done && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
            try f.install(); ack(f)
            let layout = MIDIControllerLayout(id: source, name: "FCB", assignments: [
                .init(name: "Kick", color: .green, address: .init(channel: 0, message: .note(36)), mode: .gate,
                      routing: .init(target: .midiNote(channel: 1), program: .chord(notes: [48], velocity: 100, transition: .retrigger))),
                .init(name: "Snare", color: .blue, address: .init(channel: 0, message: .note(38)), mode: .gate,
                      routing: .init(target: .midiNote(channel: 1), program: .chord(notes: [50], velocity: 100, transition: .retrigger)))])
            try f.root.document.edit { $0.midiControllers = [layout] }
            ack(f)
            let ons = { f.midi.sends[0].sent.filter { $0.first == 0x91 } }
            // Before the move the key plays music on input 8.
            musicRoutes.byEndpoint[8]!.last!(.init(bytes: [0x90, 36, 100], timestamp: 0, arrival: 0))
            musicRoutes.byEndpoint[8]!.last!(.init(bytes: [0x80, 36, 0], timestamp: 0, arrival: 0))
            ack(f)
            XCTAssertEqual(ons().last, [0x91, 48, 100])
            let before = ons().count
            f.root.footswitch.selectSource(8)
            // No Main turn in between: press the trigger on both routes of input 8.
            let press: [UInt8] = [0x90, 36, 100]
            let panicRoute = panicRoutes.byEndpoint[8]!.last!, musicRoute = musicRoutes.byEndpoint[8]!.last!
            if panicFirst { panicRoute(.init(bytes: press, timestamp: 0, arrival: 0)); musicRoute(.init(bytes: press, timestamp: 0, arrival: 0)) }
            else { musicRoute(.init(bytes: press, timestamp: 0, arrival: 0)); panicRoute(.init(bytes: press, timestamp: 0, arrival: 0)) }
            ack(f); RunLoop.main.run(until: Date().addingTimeInterval(0.05)); ack(f)
            XCTAssertEqual(ons().count, before, "panicFirst \(panicFirst): the panic trigger started no music")
            musicRoute(.init(bytes: [0x90, 38, 100], timestamp: 0, arrival: 0))
            ack(f)
            XCTAssertEqual(ons().last, [0x91, 50, 100], "another key of the input still plays")
        }
    }

    /// Codex 2d B rest, old input: moving the panic footswitch AWAY from a
    /// music input frees its key for music; the old panic route is dead before
    /// the freed music route opens, so one press never does both.
    func testMovingThePanicFootswitchAwayFreesTheKeyWithoutALiveOldPanic() throws {
        let source = UUID(uuidString: "2D000000-0000-0000-0000-0000000000C3")!
        let store = UserDefaults(suiteName: "test.midiComposition.\(UUID())")!
        store.set(try JSONEncoder().encode(MIDIControllerBinding(uniqueID: 8, name: "FCB")), forKey: MIDIControllerInputModel.key(source))
        store.set(8, forKey: "panicFootswitch.source")
        store.set(try JSONEncoder().encode(PanicFootswitchTrigger(status: 0x90, number: 36, value: 100)!), forKey: "panicFootswitch.trigger")
        let panicRoutes = Routes(), musicRoutes = Routes()
        final class Fired: @unchecked Sendable { var at: [Int] = [] }
        let f = try RootFixture(footswitchDefaults: store, footswitchSourceFactory: { id, receive, _ in
            panicRoutes.byEndpoint[id, default: []].append(receive); return Input(receive)
        }, midiControllerDefaults: store, midiControllerSourceFactory: { id, receive, _ in
            // While the freed music route opens, the old panic route still delivers the press.
            if id == 8, let old = panicRoutes.byEndpoint[8]?.last, musicRoutes.byEndpoint[8] != nil {
                old(.init(bytes: [0x90, 36, 100], timestamp: 0, arrival: 0))
            }
            musicRoutes.byEndpoint[id, default: []].append(receive); return Input(receive)
        }, midiControllerInputs: { [.init(id: 7, name: "Pedal"), .init(id: 8, name: "FCB")] })
        defer { var done = false; f.root.terminate { done = true }; let end = Date().addingTimeInterval(5); while !done && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
        try f.install(); ack(f)
        let layout = MIDIControllerLayout(id: source, name: "FCB", assignments: [
            .init(name: "Kick", color: .green, address: .init(channel: 0, message: .note(36)), mode: .gate,
                  routing: .init(target: .midiNote(channel: 1), program: .chord(notes: [48], velocity: 100, transition: .retrigger)))])
        try f.root.document.edit { $0.midiControllers = [layout] }
        ack(f)
        f.root.runtime.panic(); ack(f)
        let panicMark = { f.midi.sends[0].sent.filter { $0.count == 3 && $0[0] & 0xF0 == 0xB0 && $0[1] == 123 }.count }
        XCTAssertGreaterThan(panicMark(), 0, "a Panic is visible as all-notes-off")
        let panics = panicMark()
        f.root.footswitch.selectSource(7)
        ack(f); RunLoop.main.run(until: Date().addingTimeInterval(0.05)); ack(f)
        XCTAssertEqual(panicMark(), panics, "the old panic route was already dead")
        musicRoutes.byEndpoint[8]!.last!(.init(bytes: [0x90, 36, 100], timestamp: 0, arrival: 0))
        ack(f)
        XCTAssertEqual(f.midi.sends[0].sent.filter { $0.first == 0x91 }.last, [0x91, 48, 100], "the freed key plays music")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(panicMark(), panics)
    }

    /// Codex 2e-1: a preset load ends a waiting learning attempt, also when the
    /// new preset reuses the source id and a result is already queued.
    func testLoadingAPresetEndsAWaitingLearningAttempt() throws {
        let source = UUID(uuidString: "2D000000-0000-0000-0000-0000000000C4")!
        let store = UserDefaults(suiteName: "test.midiComposition.\(UUID())")!
        store.set(try JSONEncoder().encode(MIDIControllerBinding(uniqueID: 8, name: "FCB")), forKey: MIDIControllerInputModel.key(source))
        let routes = Routes()
        let f = try RootFixture(midiControllerDefaults: store, midiControllerSourceFactory: { id, receive, _ in
            routes.byEndpoint[id, default: []].append(receive); return Input(receive)
        }, midiControllerInputs: { [.init(id: 8, name: "FCB")] })
        defer { var done = false; f.root.terminate { done = true }; let end = Date().addingTimeInterval(5); while !done && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
        try f.install(); ack(f)
        try f.root.document.edit { $0.midiControllers = [MIDIControllerLayout(id: source, name: "FCB")] }
        ack(f)
        var learned: [MIDIControlAddress] = []
        f.root.midiControllers.learn(source) { address, _ in learned.append(address) }
        routes.byEndpoint[8]!.last!(.init(bytes: [0x90, 40, 100], timestamp: 0, arrival: 0)) // result queued for Main
        var next = f.root.document.document
        next.midiControllers = [MIDIControllerLayout(id: source, name: "FCB other preset")]
        try f.root.document.applyPresetDocument(next)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(learned.isEmpty, "the queued result of the old preset is dropped")
        XCTAssertNil(f.root.midiControllers.learning)
        routes.byEndpoint[8]!.last!(.init(bytes: [0x90, 41, 100], timestamp: 0, arrival: 0))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(learned.isEmpty, "and nothing later edits the new preset")
    }

    /// 2e-2: a key the stage profile learns on a music input stops playing
    /// music before the stage key is armed; then one press steps the preset
    /// once and plays nothing, in either callback order. A missing scene slot
    /// only says so.
    func testAStageKeyOnAMusicInputStepsPresetsAndPlaysNoMusic() throws {
        let source = UUID(uuidString: "2D000000-0000-0000-0000-0000000000C5")!
        let store = UserDefaults(suiteName: "test.midiComposition.\(UUID())")!
        store.set(try JSONEncoder().encode(MIDIControllerBinding(uniqueID: 8, name: "FCB")), forKey: MIDIControllerInputModel.key(source))
        let routes = Routes()
        let f = try RootFixture(midiControllerDefaults: store, midiControllerSourceFactory: { id, receive, _ in
            routes.byEndpoint[id, default: []].append(receive); return Input(receive)
        }, midiControllerInputs: { [.init(id: 8, name: "FCB")] })
        defer { var done = false; f.root.terminate { done = true }; let end = Date().addingTimeInterval(5); while !done && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
        try f.install(); ack(f)
        let layout = MIDIControllerLayout(id: source, name: "FCB", assignments: [
            .init(name: "Kick", color: .green, address: .init(channel: 0, message: .note(36)), mode: .gate,
                  routing: .init(target: .midiNote(channel: 1), program: .chord(notes: [48], velocity: 100, transition: .retrigger)))])
        try f.root.document.edit { $0.midiControllers = [layout] }
        ack(f)
        let stage = f.root.stageNavigation
        var steps: [PresetControlStep] = []
        stage.stepPreset = { steps.append($0) }
        let ons = { f.midi.sends[0].sent.filter { $0.first == 0x91 }.count }
        // Every press goes to every route this input ever had (old ones belong
        // to ended sessions), in the given order.
        func press(reversed: Bool) {
            let all = reversed ? Array(routes.byEndpoint[8]!.reversed()) : routes.byEndpoint[8]!
            for route in all { route(.init(bytes: [0x90, 36, 100], timestamp: 0, arrival: 0)) }
            for route in all { route(.init(bytes: [0x80, 36, 0], timestamp: 0, arrival: 0)) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05)); ack(f)
        }
        stage.bind(.init(id: 8, name: "FCB"))
        press(reversed: false)
        XCTAssertEqual(ons(), 1, "before it is a stage key, the key plays music")
        stage.learn(.presetNext)
        routes.byEndpoint[8]!.last!(.init(bytes: [0x90, 36, 100], timestamp: 0, arrival: 0))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05)); ack(f)
        XCTAssertEqual(stage.profile.keys[.presetNext], .init(channel: 0, message: .note(36)))
        let before = ons()
        press(reversed: false); press(reversed: true)
        XCTAssertEqual(ons(), before, "the stage key plays no music")
        XCTAssertEqual(steps, [.next, .next], "one step per press")

        // Forgotten as a stage key, it plays music again.
        stage.clear(.presetNext)
        press(reversed: false)
        XCTAssertEqual(ons(), before + 1)
        XCTAssertEqual(steps.count, 2)

        f.root.document.selectSceneSlot(5)
        XCTAssertEqual(f.root.document.notice, "Scene 5 does not exist in this preset")
    }
}
