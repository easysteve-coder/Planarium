import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerCore

/// E1: solo and lock on controller layers. Lock, name and colour never touch
/// what plays; solo changes what plays through the ordinary install path and
/// never who owns a target.
final class ControllerLayerStateTests: XCTestCase {
    private let strip = UUID(uuidString: "C1E00000-0000-0000-0000-000000000001")!
    private let session = UUID(uuidString: "C1E00000-0000-0000-0000-0000000000AA")!
    private var sequence: UInt64 = 0x8000_0000

    private func layer(_ element: ControllerElement, _ note: Int, _ transition: SpatialNoteTransition = .retrigger, channel: UInt8 = 0) -> ControllerLayer {
        .init(name: element.displayName, color: .blue, element: element,
              routing: .init(target: .audioUnitNote(channel: channel, stripID: strip), program: .singleNote(note: note, velocity: 90, transition: transition)))
    }
    private func compiled(_ layers: [ControllerLayer]) throws -> CompiledControllerLayout {
        try CompiledControllerLayout(.init(layers: layers), source: .controller(0), sumEndpoint: nil)
    }
    private func started(_ layers: [ControllerLayer]) throws -> ControllerEngine {
        var engine = ControllerEngine()
        _ = engine.install(try compiled(layers), at: 0)
        _ = engine.apply(.connected(session: session, name: "DualSense"))
        _ = engine.apply(.state(session: session, sequence: sequence, time: 0, .neutral))
        return engine
    }
    private func report(_ engine: inout ControllerEngine, _ state: ControllerState, at time: Double) -> [MusicEvent] {
        sequence += 1
        return engine.apply(.state(session: session, sequence: sequence, time: time, state))
    }
    private func notes(_ events: [MusicEvent]) -> (on: [UInt8], off: [UInt8]) {
        (events.compactMap { if case let .noteOn(_, _, n) = $0 { return n.number }; return nil },
         events.compactMap { if case let .noteOff(_, _, n) = $0 { return n.number }; return nil })
    }

    func testLockNameAndColourChangesNeverReleaseOrStrike() throws {
        var layers = [layer(.cross, 60), layer(.circle, 62, .toggle), layer(.square, 64, .holdUntilNext)]
        var engine = try started(layers)
        _ = report(&engine, .init(pressed: [.circle]), at: 1); _ = report(&engine, .neutral, at: 1.1)   // toggle on
        _ = report(&engine, .init(pressed: [.square]), at: 1.2); _ = report(&engine, .neutral, at: 1.3) // hold on
        XCTAssertEqual(notes(report(&engine, .init(pressed: [.cross]), at: 1.4)).on, [60])
        let sounding = engine.soundingNoteCount
        XCTAssertGreaterThanOrEqual(sounding, 2, "toggle and the held press sound")
        for index in layers.indices { layers[index].isLocked = true; layers[index].name += " (locked)"; layers[index].color = .orange }
        XCTAssertEqual(engine.install(try compiled(layers), at: 2), [], "a lock, a name or a colour is no musical change")
        XCTAssertEqual(engine.soundingNoteCount, sounding)
        XCTAssertEqual(notes(report(&engine, .neutral, at: 2.1)).off, [60], "the held layer still releases normally")
    }

    func testSoloReleasesTheOthersAndEndingSoloNeverStrikesAHeldElement() throws {
        var layers = [layer(.cross, 60), layer(.circle, 62)]
        var engine = try started(layers)
        XCTAssertEqual(notes(report(&engine, .init(pressed: [.circle]), at: 1)).on, [62])
        layers[0].isSoloed = true
        XCTAssertEqual(notes(engine.install(try compiled(layers), at: 2)).off, [62], "the silenced layer releases at once")
        XCTAssertEqual(notes(report(&engine, .init(pressed: [.circle, .cross]), at: 2.1)).on, [60], "only the soloed layer plays")
        layers[0].isSoloed = false
        let back = engine.install(try compiled(layers), at: 3)
        XCTAssertEqual(notes(back).on, [], "circle is still held: ending solo does not strike it")
        _ = report(&engine, .init(pressed: [.cross]), at: 3.1)
        XCTAssertEqual(notes(report(&engine, .init(pressed: [.cross, .circle]), at: 3.2)).on, [62], "a fresh press plays again")
    }

    func testAMutedSoloLayerSilencesNothing() throws {
        var muted = layer(.cross, 60); muted.isSoloed = true; muted.isActive = false
        let document = ControllerDocument(layers: [muted, layer(.circle, 62)])
        XCTAssertEqual(document.audibleLayerIDs, [document.layers[1].id])
        var engine = try started(document.layers)
        XCTAssertEqual(notes(report(&engine, .init(pressed: [.circle]), at: 1)).on, [62])
    }

    func testSoloNeverChangesOwnership() throws {
        var layers = [layer(.cross, 60, channel: 0), layer(.circle, 62, channel: 1)]
        let plain = try compiled(layers)
        layers[0].isSoloed = true
        let soloed = try compiled(layers)
        XCTAssertEqual(soloed.ownedTargets, plain.ownedTargets, "the silenced layer keeps its claim")
        XCTAssertEqual(soloed.playable.map(\.id), [layers[0].id])
        XCTAssertEqual(ControllerDocument(layers: layers).claims(source: .controller(0), sumEndpoint: nil).count, 2)
    }

    // MARK: Lock

    func testALockedLayerRefusesContentOrderAndDeletionButNotMuteSoloOrUnlock() throws {
        var locked = layer(.cross, 60); locked.isLocked = true
        let free = layer(.circle, 62)
        let document = ControllerDocument(layers: [locked, free])
        var mutedSoloed = document; mutedSoloed.layers[0].isActive = false; mutedSoloed.layers[0].isSoloed = true
        XCTAssertEqual(document.lockViolations(in: mutedSoloed), [], "mute and solo stay free")
        var unlocked = document; unlocked.layers[0].isLocked = false
        XCTAssertEqual(document.lockViolations(in: unlocked), [], "unlocking is free")
        var freeEdited = document; freeEdited.layers[1].name = "edited"; freeEdited.layers.append(layer(.square, 64))
        XCTAssertEqual(document.lockViolations(in: freeEdited), [], "other layers and new ones stay free")
        var renamed = document; renamed.layers[0].name = "Other"
        var rerouted = document; rerouted.layers[0].routing.program = .singleNote(note: 61, velocity: 90, transition: .retrigger)
        var rezoned = document; rezoned.layers[0].element = .square
        var deleted = document; deleted.layers.removeFirst()
        var moved = document; moved.layers.reverse()
        for (label, next) in [("name", renamed), ("routing", rerouted), ("component", rezoned), ("delete", deleted), ("order", moved)] {
            XCTAssertEqual(document.lockViolations(in: next), [locked.id], label)
        }
        var inserted = document; inserted.layers.insert(layer(.square, 64), at: 0)
        XCTAssertEqual(document.lockViolations(in: inserted), [], "a new layer above does not move the locked one among the kept layers")
    }

    func testTheAssistantLeavesAComponentWithALockedLayerAlone() throws {
        var locked = layer(.cross, 60); locked.isLocked = true
        let document = ControllerDocument(layers: [locked])
        let next = ControllerAssistant.drums.applied(to: document, output: .audioUnit(stripID: strip, channel: 9))
        XCTAssertEqual(next.layers.filter { $0.element == .cross }, [locked], "the locked layer stays, nothing is added on cross")
        XCTAssertGreaterThan(next.layers.count, 1, "the free components get the assistant's layers")
        XCTAssertEqual(document.lockViolations(in: next), [])
    }
}


final class ControllerLayerEditingTests: XCTestCase {
    private let strip = UUID()
    private func layer(_ element: ControllerElement, _ note: Int) -> ControllerLayer {
        .init(name: element.displayName, color: .blue, element: element,
              routing: .init(target: .audioUnitNote(channel: 0, stripID: strip), program: .singleNote(note: note, velocity: 90, transition: .retrigger)))
    }

    func testMoveDuplicateAndRemoveKeepIdentitiesUniqueAndOrderMeaningful() throws {
        let a = layer(.cross, 60), b = layer(.circle, 62)
        let document = ControllerDocument(layers: [a, b])
        XCTAssertEqual(document.moving(b.id, by: -1).layers.map(\.id), [b.id, a.id])
        XCTAssertEqual(document.moving(a.id, by: -1), document, "the top layer cannot move up")
        var locked = a; locked.isLocked = true; locked.isSoloed = true
        let copy = ControllerDocument(layers: [locked, b]).duplicating(locked.id)
        XCTAssertEqual(copy.layers.count, 3)
        XCTAssertEqual(copy.layers[1].name, "Cross copy")
        XCTAssertFalse(copy.layers[1].isLocked || copy.layers[1].isSoloed)
        XCTAssertNotEqual(copy.layers[1].id, locked.id)
        XCTAssertNotEqual(copy.layers[1].routing.id, locked.routing.id, "routing ids stay unique")
        XCTAssertNoThrow(try CompiledControllerLayout(copy, source: .controller(0), sumEndpoint: nil))
        XCTAssertEqual(document.removing(a.id).layers, [b])
        XCTAssertEqual(document.updating(b.id) { $0.isSoloed = true }.layers[1].isSoloed, true)
    }
}
