import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerCore

/// E1a review A/B: the upper open layer wins a shared control target (and a
/// program channel); a leaving layer never sends its rest value while another
/// open layer of the same source still serves the target.
final class ControllerLayerPriorityTests: XCTestCase {
    private let session = UUID(uuidString: "C1F00000-0000-0000-0000-0000000000AA")!
    private var sequence: UInt64 = 0x8000_0000

    private func cc(_ element: ControllerElement, _ controller: UInt8, min: Double, max: Double, name: String) -> ControllerLayer {
        .init(name: name, color: .blue, element: element,
              routing: .init(target: .midiCC(channel: 0, controller: controller), program: .continuous(minimum: min, maximum: max, directionDegrees: 0, curve: .linear)))
    }
    private func sustain(_ element: ControllerElement, name: String) -> ControllerLayer {
        .init(name: name, color: .blue, element: element,
              routing: .init(target: .midiCC(channel: 0, controller: 64), program: .constant(1)))
    }
    private func program(_ element: ControllerElement, _ number: Int) -> ControllerLayer {
        .init(name: "PC \(number)", color: .blue, element: element,
              routing: .init(target: .midiProgramChange(channel: 0), program: .programChange(SpatialProgramChange(program: UInt8(number)))))
    }
    private func compiled(_ layers: [ControllerLayer]) throws -> CompiledControllerLayout {
        try CompiledControllerLayout(.init(layers: layers), source: .controller(0), sumEndpoint: 1)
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
    private func values(_ events: [MusicEvent], controller: UInt8) -> [Double] {
        events.compactMap {
            if case let .midiValue(_, .midiCC(_, c), value) = $0, c == controller { return (value * 1000).rounded() / 1000 }
            return nil
        }
    }

    func testTheUpperOpenLayerWinsASharedControlInBothEntryOrders() throws {
        // Upper: R2 → CC74 0…1; lower: L2 → CC74 fixed 0.25…0.25.
        let layers = [cc(.r2, 74, min: 0, max: 1, name: "upper"), cc(.l2, 74, min: 0.25, max: 0.25, name: "lower")]
        // Lower first, then upper.
        var engine = try started(layers)
        XCTAssertEqual(values(report(&engine, .init(values: [.l2: 1]), at: 1), controller: 74), [0.25])
        XCTAssertEqual(values(report(&engine, .init(values: [.l2: 1, .r2: 0.8]), at: 1.1), controller: 74), [0.8], "the upper layer takes over, the lower is silent")
        XCTAssertEqual(values(report(&engine, .init(values: [.l2: 1, .r2: 0.6]), at: 1.2), controller: 74), [0.6])
        XCTAssertEqual(values(report(&engine, .init(values: [.l2: 1]), at: 1.3), controller: 74), [0.25], "upper released: the lower serves again, no rest value in between")
        XCTAssertEqual(values(report(&engine, .neutral, at: 1.4), controller: 74), [0.25], "the last one returns the target to its own rest value (fixed 0.25)")
        // Upper first, then lower.
        engine = try started(layers)
        XCTAssertEqual(values(report(&engine, .init(values: [.r2: 0.8]), at: 2), controller: 74), [0.8])
        XCTAssertEqual(values(report(&engine, .init(values: [.r2: 0.8, .l2: 1]), at: 2.1), controller: 74), [0.8], "the lower press does not reach the target")
        XCTAssertEqual(values(report(&engine, .init(values: [.r2: 0.8]), at: 2.2), controller: 74), [0.8], "the lower release sends no rest value")
    }

    func testReorderingHandsTheTargetOverWithoutARestValue() throws {
        var layers = [cc(.r2, 74, min: 0, max: 1, name: "upper"), cc(.l2, 74, min: 0.25, max: 0.25, name: "lower")]
        var engine = try started(layers)
        _ = report(&engine, .init(values: [.l2: 1, .r2: 0.8]), at: 1)
        layers.swapAt(0, 1)
        let moved = engine.install(try compiled(layers), at: 2)
        XCTAssertEqual(values(moved, controller: 74).last, 0.25, "the new top layer wins")
        XCTAssertFalse(values(moved, controller: 74).contains(0), "no rest value while both stay held")
    }

    func testEndingSoloOfOneSustainLayerNeverDropsSustainWhileAnotherHoldsIt() throws {
        var upper = sustain(.cross, name: "upper"), lower = sustain(.circle, name: "lower")
        upper.isSoloed = true; lower.isSoloed = true
        var engine = try started([upper, lower])
        XCTAssertEqual(values(report(&engine, .init(pressed: [.cross, .circle]), at: 1), controller: 64), [1])
        lower.isSoloed = false
        let changed = engine.install(try compiled([upper, lower]), at: 2)
        XCTAssertFalse(values(changed, controller: 64).contains(0), "sustain must not drop: CC64=0 would release held voices")
        // A layer that becomes playable while held stays silent until released:
        // the target is then orphaned and sustain really ends.
        upper.isActive = false; lower.isSoloed = true
        XCTAssertEqual(values(engine.install(try compiled([upper, lower]), at: 3), controller: 64), [0])
        // Both kept and held: muting the winner hands sustain over without a drop.
        _ = report(&engine, .neutral, at: 4)
        upper.isActive = true
        _ = engine.install(try compiled([upper, lower]), at: 5)
        XCTAssertEqual(values(report(&engine, .init(pressed: [.cross, .circle]), at: 6), controller: 64), [1])
        upper.isActive = false
        XCTAssertFalse(values(engine.install(try compiled([upper, lower]), at: 7), controller: 64).contains(0),
                       "muting the winner hands sustain to the still held lower layer")
        XCTAssertEqual(values(report(&engine, .neutral, at: 8), controller: 64), [0], "releasing the last holder ends sustain")
    }

    func testALowerProgramChangeWaitsWhileTheUpperIsHeld() throws {
        var engine = try started([program(.cross, 5), program(.circle, 9)])
        func programs(_ events: [MusicEvent]) -> [UInt8] {
            events.compactMap { if case let .programChange(_, _, selection) = $0 { return selection.program }; return nil }
        }
        XCTAssertEqual(programs(report(&engine, .init(pressed: [.cross]), at: 1)), [5])
        XCTAssertEqual(programs(report(&engine, .init(pressed: [.cross, .circle]), at: 1.1)), [], "the upper held layer keeps the channel")
        XCTAssertEqual(programs(report(&engine, .init(pressed: [.circle]), at: 1.2)), [], "no late program from a press that was outranked")
        _ = report(&engine, .neutral, at: 1.3)
        XCTAssertEqual(programs(report(&engine, .init(pressed: [.circle]), at: 1.4)), [9], "a fresh press alone sends")
    }

    func testDuplicateLayerIDsAreRefusedBeforeInstalling() throws {
        let a = cc(.r2, 74, min: 0, max: 1, name: "a")
        var b = cc(.l2, 75, min: 0, max: 1, name: "b"); b.id = a.id; b.isActive = false
        XCTAssertThrowsError(try compiled([a, b])) { XCTAssertEqual($0 as? ControllerLayoutError, .duplicateLayerID(a.id)) }
    }

    func testALockedLayerKeepsItsNeighboursOnBothSides() {
        let a = cc(.r2, 74, min: 0, max: 1, name: "a"), b = cc(.l2, 75, min: 0, max: 1, name: "b")
        var locked = cc(.r1, 76, min: 0, max: 1, name: "locked"); locked.isLocked = true
        let document = ControllerDocument(layers: [a, locked, b])
        XCTAssertEqual(document.lockViolations(in: ControllerDocument(layers: [b, locked, a])), [locked.id], "a swap around it changes both relations")
    }

    func testOwnSharedTargetsAreNamedNotesAreNot() {
        let upper = cc(.r2, 74, min: 0, max: 1, name: "upper"), lower = cc(.l2, 74, min: 0, max: 1, name: "lower")
        let other = cc(.r1, 75, min: 0, max: 1, name: "other")
        var elsewhere = cc(.l1, 74, min: 0, max: 1, name: "elsewhere"); elsewhere.midiEndpointID = 42
        let note = ControllerLayer(name: "n", color: .blue, element: .cross,
                                   routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 100, transition: .retrigger)))
        let note2 = ControllerLayer(name: "n2", color: .blue, element: .circle, routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 100, transition: .retrigger)))
        let document = ControllerDocument(layers: [upper, other, lower, elsewhere, note, note2, program(.square, 1), program(.triangle, 2)])
        XCTAssertEqual(document.outrankedBy[lower.id], upper.id)
        XCTAssertNil(document.outrankedBy[upper.id]); XCTAssertNil(document.outrankedBy[other.id])
        XCTAssertNil(document.outrankedBy[elsewhere.id], "another endpoint is another target")
        XCTAssertNil(document.outrankedBy[note2.id], "notes sound together")
        XCTAssertEqual(document.outrankedBy.count, 2, "lower CC and the second program change")
    }
}
