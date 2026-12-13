import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerCore

/// E1b: the pad's scene membership lives on Q. The document's mute bits stay
/// the authored base (never a scene's mirror): ordinary edits keep the running
/// scene, a changed bit is the user's own mute and edits it, ownership never
/// moves with a scene.
final class ControllerSceneLayerTests: XCTestCase {
    private let session = UUID(uuidString: "E1B00000-0000-0000-0000-0000000000AA")!
    private var sequence: UInt64 = 0x8000_0000

    private func note(_ element: ControllerElement, _ pitch: Int, name: String, active: Bool = true) -> ControllerLayer {
        var layer = ControllerLayer(name: name, color: .blue, element: element,
                                    routing: .init(target: .midiNote(channel: 4), program: .singleNote(note: pitch, velocity: 90, transition: .retrigger)))
        layer.isActive = active
        return layer
    }
    private func compiled(_ layers: [ControllerLayer], scenes: [Set<UUID>?]) throws -> CompiledControllerLayout {
        try CompiledControllerLayout(.init(layers: layers), source: .controller(0), sumEndpoint: 1, scenes: scenes)
    }
    private func report(_ engine: inout ControllerEngine, _ pressed: Set<ControllerElement>, at time: Double) -> [MusicEvent] {
        sequence += 1
        return engine.apply(.state(session: session, sequence: sequence, time: time, .init(pressed: pressed)))
    }
    private func ons(_ events: [MusicEvent]) -> [Int] { events.compactMap { if case let .noteOn(_, _, n) = $0 { return Int(n.number) }; return nil }.sorted() }
    private func offs(_ events: [MusicEvent]) -> [Int] { events.compactMap { if case let .noteOff(_, _, n) = $0 { return Int(n.number) }; return nil }.sorted() }

    private func started(_ plan: CompiledControllerLayout) -> ControllerEngine {
        var engine = ControllerEngine()
        _ = engine.install(plan, at: 0)
        _ = engine.apply(.connected(session: session, name: "DualSense"))
        _ = engine.apply(.state(session: session, sequence: sequence, time: 0, .neutral))
        return engine
    }

    func testEditsKeepTheRunningSceneAndAChangedBitIsTheUsersMute() throws {
        let a = note(.cross, 70, name: "A"), b = note(.circle, 72, name: "B", active: false), c = note(.square, 74, name: "C")
        var layers = [a, b, c]
        var engine = started(try compiled(layers, scenes: [[b.id, c.id]]))
        XCTAssertEqual(offs(engine.selectScene([b.id, c.id], at: 1)), [])
        XCTAssertEqual(ons(report(&engine, [.cross, .circle, .square], at: 1.1)), [72, 74], "the scene plays B and C, not A")
        _ = report(&engine, [], at: 1.2)
        // A rename (mirror-free document: A still authored active) keeps the scene.
        layers[0].name = "A renamed"
        XCTAssertEqual(ons(engine.install(try compiled(layers, scenes: [[b.id, c.id]]), at: 2)), [])
        XCTAssertEqual(ons(report(&engine, [.cross], at: 2.1)), [], "an ordinary edit does not fall back to the document's A")
        _ = report(&engine, [], at: 2.2)
        // The user mutes C: its bit changes → the running scene loses C, B stays.
        layers[2].isActive = false
        _ = engine.install(try compiled(layers, scenes: [[b.id, c.id]]), at: 3)
        XCTAssertEqual(ons(report(&engine, [.circle, .square], at: 3.1)), [72])
        _ = report(&engine, [], at: 3.2)
        // A new layer plays as authored, inside the scene too.
        let d = note(.triangle, 76, name: "D"); layers.append(d)
        _ = engine.install(try compiled(layers, scenes: [[b.id, c.id]]), at: 4)
        XCTAssertEqual(ons(report(&engine, [.triangle], at: 4.1)), [76])
        _ = report(&engine, [], at: 4.2)
        // Selecting the scene again restores what it stored.
        _ = engine.selectScene([b.id, c.id], at: 5)
        XCTAssertEqual(ons(report(&engine, [.circle, .square, .triangle], at: 5.1)), [72, 74], "C back, D not in the scene")
        _ = report(&engine, [], at: 5.2)
        // A scene without a pad part changes nothing.
        XCTAssertEqual(engine.selectScene(nil, at: 6), [])
        XCTAssertEqual(engine.sceneMembers, [b.id, c.id])
        // Mute inside the scene only (document bit already says so).
        _ = engine.setSceneActivity(b.id, active: false, at: 7)
        XCTAssertEqual(ons(report(&engine, [.circle, .square], at: 7.1)), [74])
    }

    func testOwnershipCoversSceneMembersAndOnlyClaimedLayersCanWake() throws {
        let a = note(.cross, 70, name: "A"), b = note(.circle, 72, name: "B", active: false)
        let stranger = note(.square, 74, name: "S", active: false)
        let plan = try compiled([a, b, stranger], scenes: [[b.id], nil])
        XCTAssertEqual(plan.sceneMembers, [b.id])
        XCTAssertEqual(plan.playing(scene: [b.id, stranger.id]).playable.map(\.id), [b.id],
                       "a muted layer no scene names has no claim and never wakes")
        let unknown = try compiled([a], scenes: [[UUID()]])
        XCTAssertTrue(unknown.sceneMembers.isEmpty, "references to vanished layers are ignored")
    }

    func testSoloFollowsTheRunningMuteState() throws {
        var a = note(.cross, 70, name: "A"); a.isSoloed = true
        let b = note(.circle, 72, name: "B")
        let plan = try compiled([a, b], scenes: [[b.id]])
        XCTAssertEqual(plan.playable.map(\.id), [a.id])
        XCTAssertEqual(plan.playing(scene: [b.id]).playable.map(\.id), [b.id], "a soloed layer the scene mutes does not solo")
    }

    func testSceneButtonsAreNeverSwitchedOffByAScene() throws {
        let next = ControllerLayer(name: "Next", color: .green, element: .r1,
                                   routing: .init(target: .sceneSwitch(action: .next, dwellSeconds: 0), program: .constant(1)))
        let a = note(.cross, 70, name: "A")
        let plan = try compiled([next, a], scenes: [[]])
        XCTAssertEqual(plan.playing(scene: []).playable.map(\.id), [next.id])
    }

    /// Codex E1b rest: waking a layer no one claims needs ownership first. Q
    /// refuses it (display and sound agree); activating it in the document
    /// claims it and the running scene takes it over.
    func testAnUnclaimedLayerWakesOnlyThroughTheDocument() throws {
        let a = note(.cross, 70, name: "A"), b = note(.circle, 72, name: "B", active: false)
        var layers = [a, b]
        var engine = started(try compiled(layers, scenes: [[]]))
        _ = engine.selectScene([], at: 1)
        XCTAssertEqual(engine.setSceneActivity(b.id, active: true, at: 2), [])
        XCTAssertEqual(engine.sceneMembers, [], "Q does not take a member it cannot play")
        XCTAssertEqual(ons(report(&engine, [.circle], at: 2.1)), [])
        _ = report(&engine, [], at: 2.2)
        layers[1].isActive = true
        _ = engine.install(try compiled(layers, scenes: [[]]), at: 3)
        XCTAssertEqual(engine.sceneMembers, [b.id])
        XCTAssertEqual(ons(report(&engine, [.cross, .circle], at: 3.1)), [72], "B plays, A stays out of the scene")
    }
}
