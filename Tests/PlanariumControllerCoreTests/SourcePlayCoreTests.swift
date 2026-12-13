import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerCore

/// The shared playing core with a neutral cell (Codex review stage 1, hint 2):
/// its contracts do not depend on pad gates or ControllerActivation.
final class SourcePlayCoreTests: XCTestCase {
    struct Cell: LedgerCell { let n: Int; func continuesContact(from previous: Cell) -> Bool { false } }
    typealias Core = SourcePlayCore<Cell>
    private let strip = UUID(uuidString: "5C000000-0000-0000-0000-0000000000A1")!

    private func item(_ routing: SpatialRouting, open: Bool, value: SpatialEvaluatedValue, rest: Double = 0) -> SourcePlayItem<Cell> {
        .init(routing: routing, open: open, value: value, cell: .init(n: 0), rest: rest)
    }

    func testDestinationChangeReturnsSustainAtTheOldEndpoint() {
        var core = Core()
        let sustain = SpatialRouting(target: .midiCC(channel: 0, controller: 64), program: .constant(1))
        _ = core.install(destinations: [sustain.id: .midiEndpoint(uniqueID: 11)], kept: [])
        let on = core.evaluate([item(sustain, open: true, value: .scalar(1))], at: 0)
        XCTAssertEqual(on, [.midiValue(destination: .midiEndpoint(uniqueID: 11), target: sustain.target, value: 1)])
        let released = core.install(destinations: [sustain.id: .midiEndpoint(uniqueID: 22)], kept: [])
        XCTAssertTrue(released.contains(.midiValue(destination: .midiEndpoint(uniqueID: 11), target: sustain.target, value: 0)), "\(released)")
        XCTAssertFalse(released.contains { if case .midiValue(.midiEndpoint(22), _, _) = $0 { return true }; return false })
    }

    func testAudioReleaseEndsAnOverlapTailAndBlocksTheHeldRouting() {
        var core = Core()
        let note = SpatialRouting(target: .audioUnitNote(channel: 0, stripID: strip), program: .singleNote(note: 60, velocity: 90, transition: .overlap(milliseconds: 500)))
        _ = core.install(destinations: [note.id: .audioUnit(stripID: strip)], kept: [])
        _ = core.evaluate([item(note, open: true, value: .notes([.init(number: 60, velocity: 90)], transition: .overlap(milliseconds: 500)))], at: 0)
        _ = core.evaluate([item(note, open: false, value: .notes([], transition: .overlap(milliseconds: 500)))], at: 0.1)
        XCTAssertEqual(core.soundingNoteCount, 1, "overlap tail")
        let released = core.releaseAudio(stripID: strip, openRoutings: [(note.id, note.target, .audioUnit(stripID: strip))])
        XCTAssertTrue(released.contains { if case .noteOff(.audioUnit(let s), 0, let n) = $0 { return s == strip && n.number == 60 }; return false }, "\(released)")
        XCTAssertEqual(core.soundingNoteCount, 0)
        XCTAssertNil(core.nextDeadline, "the tail's timer is gone")
        XCTAssertTrue(core.isBlocked(note.id))
    }

    func testASceneFiresOncePerPressAcrossStopAndPanic() {
        var core = Core()
        let scene = SpatialRouting(target: .sceneSwitch(action: .next, dwellSeconds: 0), program: .constant(1))
        _ = core.install(destinations: [:], kept: [])
        _ = core.evaluate([item(scene, open: true, value: .scalar(1))], at: 0)
        XCTAssertEqual(core.takeSceneRequests(), [.next])
        _ = core.releaseAll(resetControls: true)
        _ = core.evaluate([item(scene, open: true, value: .scalar(1))], at: 0.1)
        XCTAssertEqual(core.takeSceneRequests(), [], "held across the stop")
        _ = core.evaluate([item(scene, open: false, value: .inactive)], at: 0.2)
        core.block([scene.id])
        _ = core.evaluate([item(scene, open: true, value: .scalar(1))], at: 0.3)
        XCTAssertEqual(core.takeSceneRequests(), [], "blocked press")
        _ = core.evaluate([item(scene, open: false, value: .inactive)], at: 0.4)
        _ = core.evaluate([item(scene, open: true, value: .scalar(1))], at: 0.5)
        XCTAssertEqual(core.takeSceneRequests(), [.next])
    }

    /// TAP: a tap button taps once per real press, never from a held baseline,
    /// a blocked press or again while held, and sends nothing itself.
    func testATapFiresOncePerPressAcrossStopAndPanicAndSendsNothing() {
        var core = Core()
        let tap = SpatialRouting(target: .tempoTap, program: .constant(1))
        _ = core.install(destinations: [:], kept: [])
        let first = core.evaluate([item(tap, open: true, value: .scalar(1))], at: 0)
        XCTAssertEqual(first, [], "a tap sends no message")
        XCTAssertEqual(core.takeTapRequests(), [0], "the press carries its input time")
        _ = core.evaluate([item(tap, open: true, value: .scalar(1))], at: 0.05)
        XCTAssertEqual(core.takeTapRequests(), [], "held: no second tap")
        _ = core.releaseAll(resetControls: true)
        _ = core.evaluate([item(tap, open: true, value: .scalar(1))], at: 0.1)
        XCTAssertEqual(core.takeTapRequests(), [], "held across the stop")
        _ = core.evaluate([item(tap, open: false, value: .inactive)], at: 0.2)
        core.block([tap.id])
        _ = core.evaluate([item(tap, open: true, value: .scalar(1))], at: 0.3)
        XCTAssertEqual(core.takeTapRequests(), [], "blocked press")
        _ = core.evaluate([item(tap, open: false, value: .inactive)], at: 0.4)
        _ = core.evaluate([item(tap, open: true, value: .scalar(1))], at: 0.5)
        _ = core.releaseAll(resetControls: true)
        XCTAssertEqual(core.takeTapRequests(), [], "an unread tap is dropped by a stop")
        _ = core.evaluate([item(tap, open: false, value: .inactive)], at: 0.6)
        _ = core.evaluate([item(tap, open: true, value: .scalar(1))], at: 0.7)
        XCTAssertEqual(core.takeTapRequests(), [0.7])
    }

    /// BEWEGUNG G3: the pad vibrates at the highest open layer's value, sends
    /// nothing, and is still on release, block, stop and when the layer leaves.
    func testVibrationFollowsTheStrongestOpenLayerAndEndsOnEveryRelease() {
        var core = Core()
        let soft = SpatialRouting(target: .controllerHaptic, program: .constant(0.3))
        let hard = SpatialRouting(target: .controllerHaptic, program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear))
        _ = core.install(destinations: [:], kept: [])
        let sent = core.evaluate([item(soft, open: true, value: .scalar(0.3)), item(hard, open: true, value: .scalar(0.8))], at: 0)
        XCTAssertEqual(sent, [], "vibration sends no message")
        XCTAssertEqual(core.hapticLevel, 0.8)
        _ = core.evaluate([item(soft, open: true, value: .scalar(0.3)), item(hard, open: false, value: .inactive)], at: 0.1)
        XCTAssertEqual(core.hapticLevel, 0.3, "the stronger one let go")
        core.block([soft.id])
        _ = core.evaluate([item(soft, open: true, value: .scalar(0.3)), item(hard, open: false, value: .inactive)], at: 0.2)
        XCTAssertEqual(core.hapticLevel, 0, "a blocked layer is still")
        _ = core.evaluate([item(soft, open: false, value: .inactive), item(hard, open: true, value: .scalar(0.5))], at: 0.3)
        XCTAssertEqual(core.hapticLevel, 0.5)
        _ = core.releaseAll(resetControls: true)
        XCTAssertEqual(core.hapticLevel, 0, "stop and Panic: still")
        _ = core.evaluate([item(hard, open: true, value: .scalar(0.5))], at: 0.4)
        _ = core.install(destinations: [:], kept: [])
        XCTAssertEqual(core.hapticLevel, 0, "a layer that leaves the plan is still")
    }

    func testTheUpperOpenArpAssignmentOwnsAndHandsOverOnRelease() {
        var core = Core()
        let slot = UUID()
        let target = SpatialRoutingTarget.midiEffectParameter(stripID: strip, slotID: slot, parameter: .gate)
        let upper = SpatialRouting(target: target, program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear))
        let lower = SpatialRouting(target: target, program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear))
        _ = core.install(destinations: [upper.id: .audioUnit(stripID: strip), lower.id: .audioUnit(stripID: strip)], kept: [])
        _ = core.evaluate([item(upper, open: true, value: .scalar(0.9)), item(lower, open: true, value: .scalar(0.1))], at: 0)
        let both = core.arpeggiatorValues[target]
        _ = core.evaluate([item(upper, open: false, value: .inactive), item(lower, open: true, value: .scalar(0.1))], at: 0.1)
        let lowerOnly = core.arpeggiatorValues[target]
        XCTAssertNotNil(both); XCTAssertNotNil(lowerOnly)
        XCTAssertNotEqual(both, lowerOnly, "the lower one takes over")
        _ = core.evaluate([item(upper, open: false, value: .inactive), item(lower, open: false, value: .inactive)], at: 0.2)
        XCTAssertNil(core.arpeggiatorValues[target])
    }
}
