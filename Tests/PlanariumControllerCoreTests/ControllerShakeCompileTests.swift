import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerCore

/// Format 17: a jolt is an impulse; it plays notes only latched (Codex: a
/// "while held" note would last only the jolt).
final class ControllerShakeCompileTests: XCTestCase {
    private func compile(_ routing: SpatialRouting, on element: ControllerElement = .shake) throws {
        _ = try CompiledControllerLayout(.init(layers: [.init(name: "S", color: .blue, element: element, routing: routing)]),
                                         source: .controller(0), sumEndpoint: nil)
    }
    private func note(_ t: SpatialNoteTransition) -> SpatialRouting {
        .init(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 100, transition: t))
    }

    func testAJoltPlaysLatchedNotesScenesTapsAndValuesButNoHeldNote() throws {
        XCTAssertNoThrow(try compile(note(.toggle)))
        XCTAssertNoThrow(try compile(note(.holdUntilNext)))
        XCTAssertNoThrow(try compile(.init(target: .midiNote(channel: 0), program: .chord(notes: [60, 64, 67], velocity: 90, transition: .toggle))))
        XCTAssertNoThrow(try compile(.init(target: .tempoTap, program: .constant(1))))
        XCTAssertNoThrow(try compile(.init(target: .sceneSwitch(action: .next, dwellSeconds: 0), program: .constant(1))))
        XCTAssertNoThrow(try compile(.init(target: .midiCC(channel: 0, controller: 80), program: .constant(1))))
        for refused in [note(.retrigger), note(.legato),
                        .init(target: .controllerHaptic, program: .constant(0.7)),
                        .init(target: .midiCC(channel: 0, controller: 74), program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear))] {
            XCTAssertThrowsError(try compile(refused)) {
                guard case .unsupportedTarget = $0 as? ControllerLayoutError else { return XCTFail("\($0)") }
            }
        }
        XCTAssertNoThrow(try compile(note(.retrigger), on: .cross), "an ordinary button keeps playing while held")
    }
}
