import XCTest
@testable import PlanariumApplication
import PlanariumControllerCore
import PlanariumDomain
import PlanariumMusicCore
import PlanariumRuntime

/// Codex E2b D: a split, its undo and its redo through the production
/// composition — the upper step plays exactly when its original does in the
/// running scene, also after redo.
@MainActor final class ControllerSplitHistoryTests: XCTestCase {
    private let pad = UUID(uuidString: "E2B00000-0000-0000-0000-0000000000D0")!

    func testARedoneSplitPlaysLikeTheFirstInBothSceneStates() throws {
        for (baseActive, inScene) in [(false, true), (true, false)] {
            let f = try RootFixture(); try f.install()
            defer { var done = false; f.root.terminate { done = true }; wait { done } }
            var swell = ControllerLayer(name: "Swell", color: .purple, element: .r2,
                                       routing: .init(target: .midiNote(channel: 4), program: .singleNote(note: 70, velocity: 90, transition: .retrigger)))
            swell.isActive = baseActive
            let spatial = Set(f.root.document.document.spatial.layers.map(\.id))
            let start = SpatialScene(name: "Start", activeLayerIDs: spatial)
            let play = SpatialScene(name: "Play", activeLayerIDs: spatial, activeControllerLayerIDs: inScene ? [swell.id] : [])
            try f.root.document.edit { doc in
                doc.controller = .init(layers: [swell]); doc.scenes = [start, play]; doc.currentSceneID = start.id
            }
            ack(f)
            f.root.document.selectScene(play.id); ack(f)
            wait { f.root.document.document.currentSceneID == play.id }
            var sequence: UInt64 = 1
            func trigger(_ value: Double) {
                f.root.runtime.controller(.state(session: pad, sequence: sequence, time: 0, .init(values: [.r2: value])))
                sequence += 1; ack(f)
            }
            f.root.runtime.controller(.connected(session: pad, name: "DualSense")); trigger(0)
            func upperStepPlays() -> Bool {
                let mark = f.midi.sends.map(\.sent.count)
                trigger(0.9); trigger(0)
                return zip(f.midi.sends, mark).contains { send, from in send.sent[from...].contains([0x94, 70, 90]) }
            }
            XCTAssertTrue(f.root.document.splitControllerTravel(swell.id, into: 2)); ack(f)
            XCTAssertEqual(upperStepPlays(), inScene, "first split · base \(baseActive) scene \(inScene)")
            XCTAssertTrue(f.root.document.undo()); ack(f)
            XCTAssertTrue(f.root.document.redo()); ack(f)
            XCTAssertEqual(f.root.document.document.controller.layers.count, 2)
            XCTAssertEqual(upperStepPlays(), inScene, "redone split · base \(baseActive) scene \(inScene)")
        }
    }

    private func ack(_ f: RootFixture) {
        let done = expectation(description: "Runtime acknowledged")
        f.root.runtime.acknowledge { done.fulfill() }; wait(for: [done], timeout: 5)
    }
    private func wait(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        let until = Date().addingTimeInterval(3)
        while !predicate(), Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.001)) }
        XCTAssertTrue(predicate(), file: file, line: line)
    }
}
