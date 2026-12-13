import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerCore

/// E2a: trigger travel zones, per-layer trigger thresholds and exchange groups.
final class ControllerTriggerZoneGroupTests: XCTestCase {
    private let session = UUID(uuidString: "E2A00000-0000-0000-0000-0000000000AA")!
    private var sequence: UInt64 = 0x8000_0000

    private func note(_ element: ControllerElement, _ pitch: Int, zone: ControllerZone = .whole, threshold: Double? = nil,
                      group: Int? = nil, transition: SpatialNoteTransition = .retrigger) -> ControllerLayer {
        .init(name: "\(pitch)", color: .blue, element: element, zone: zone,
              routing: .init(target: .midiNote(channel: 4), program: .singleNote(note: pitch, velocity: 90, transition: transition)),
              exchangeGroup: group, triggerThreshold: threshold)
    }
    private func plan(_ layers: [ControllerLayer], threshold: Double = 0.15) throws -> CompiledControllerLayout {
        try CompiledControllerLayout(.init(layers: layers, triggerThreshold: threshold), source: .controller(0), sumEndpoint: 1)
    }
    private func started(_ layers: [ControllerLayer], threshold: Double = 0.15) throws -> ControllerEngine {
        var engine = ControllerEngine()
        _ = engine.install(try plan(layers, threshold: threshold), at: 0)
        _ = engine.apply(.connected(session: session, name: "DualSense"))
        _ = engine.apply(.state(session: session, sequence: sequence, time: 0, .neutral))
        return engine
    }
    private func send(_ engine: inout ControllerEngine, _ state: ControllerState, at time: Double) -> [MusicEvent] {
        sequence += 1
        return engine.apply(.state(session: session, sequence: sequence, time: time, state))
    }
    private func trigger(_ engine: inout ControllerEngine, _ value: Double, at time: Double) -> [MusicEvent] {
        send(&engine, .init(values: [.r2: value]), at: time)
    }
    private func press(_ engine: inout ControllerEngine, _ pressed: Set<ControllerElement>, at time: Double) -> [MusicEvent] {
        send(&engine, .init(pressed: pressed), at: time)
    }
    private func ons(_ e: [MusicEvent]) -> [Int] { e.compactMap { if case let .noteOn(_, _, n) = $0 { return Int(n.number) }; return nil }.sorted() }
    private func offs(_ e: [MusicEvent]) -> [Int] { e.compactMap { if case let .noteOff(_, _, n) = $0 { return Int(n.number) }; return nil }.sorted() }

    // MARK: Travel zones

    func testTravelZonesEnterAtTheirBoundsAndReleaseBeyondTheMargin() throws {
        // margin = min(0.15 / 2, 0.5 / 4) = 0.075
        var engine = try started([note(.r2, 60, zone: .travel(lower: 0, upper: 0.5)), note(.r2, 62, zone: .travel(lower: 0.5, upper: 1))])
        XCTAssertEqual(ons(trigger(&engine, 0.1, at: 1)), [], "below the trigger threshold even the zone from 0 plays nothing")
        XCTAssertEqual(ons(trigger(&engine, 0.2, at: 1.1)), [60])
        XCTAssertEqual(ons(trigger(&engine, 0.4999, at: 1.2)), [], "just below the upper bound: still only the first zone")
        var step = trigger(&engine, 0.5, at: 1.3)
        XCTAssertEqual(ons(step), [62], "the lower bound itself enters"); XCTAssertEqual(offs(step), [], "the first zone holds inside its margin")
        XCTAssertEqual(offs(trigger(&engine, 0.575, at: 1.4)), [], "at the margin the zone stays open")
        XCTAssertEqual(offs(trigger(&engine, 0.5751, at: 1.5)), [60], "beyond the margin it closes")
        XCTAssertEqual(ons(trigger(&engine, 1.0, at: 1.6)), [], "full travel stays in the upper zone")
        step = trigger(&engine, 0.46, at: 1.7)
        XCTAssertEqual(ons(step), [60], "coming back, the first zone re-enters below its upper bound")
        XCTAssertEqual(offs(step), [], "the upper zone holds inside its margin (0.425)")
        XCTAssertEqual(offs(trigger(&engine, 0.0, at: 1.8)), [60, 62], "release ends both")
    }

    func testAJumpOverAZoneInventsNoEntry() throws {
        var engine = try started([note(.r2, 60, zone: .travel(lower: 0, upper: 0.33)), note(.r2, 62, zone: .travel(lower: 0.33, upper: 0.66)),
                                  note(.r2, 64, zone: .travel(lower: 0.66, upper: 1))])
        XCTAssertEqual(ons(trigger(&engine, 0.2, at: 1)), [60])
        XCTAssertEqual(ons(trigger(&engine, 0.9, at: 1.1)), [64], "the middle zone was skipped")
    }

    func testAContinuousValueSpansItsTravelZone() throws {
        let cc = ControllerLayer(name: "cc", color: .blue, element: .r2, zone: .travel(lower: 0.5, upper: 1),
                                 routing: .init(target: .midiCC(channel: 0, controller: 74), program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)))
        var engine = try started([cc])
        func values(_ e: [MusicEvent]) -> [Double] { e.compactMap { if case let .midiValue(_, .midiCC(_, 74), v) = $0 { return (v * 1000).rounded() / 1000 }; return nil } }
        XCTAssertEqual(values(trigger(&engine, 0.75, at: 1)), [0.5])
        XCTAssertEqual(values(trigger(&engine, 0.45, at: 1.1)), [0], "inside the margin below the zone: clamped, not negative")
        XCTAssertEqual(values(trigger(&engine, 0.0, at: 1.2)), [0], "the rest value comes from the program")
    }

    // MARK: Per-layer thresholds

    func testTwoThresholdsOnOneTriggerKeepTheirOwnHysteresis() throws {
        var engine = try started([note(.r2, 60, threshold: 0.2), note(.r2, 62, threshold: 0.6)])
        XCTAssertEqual(ons(trigger(&engine, 0.4, at: 1)), [60])
        XCTAssertEqual(ons(trigger(&engine, 0.7, at: 1.1)), [62])
        XCTAssertEqual(offs(trigger(&engine, 0.35, at: 1.2)), [], "0.35 is above half of 0.6")
        XCTAssertEqual(offs(trigger(&engine, 0.25, at: 1.3)), [62])
        XCTAssertEqual(offs(trigger(&engine, 0.05, at: 1.4)), [60])
    }

    func testChangingAThresholdUnderAHeldTriggerNeverStrikes() throws {
        var layers = [note(.r2, 60, threshold: 0.6)]
        var engine = try started(layers)
        XCTAssertEqual(ons(trigger(&engine, 0.4, at: 1)), [])
        layers[0].triggerThreshold = 0.3
        XCTAssertEqual(ons(engine.install(try plan(layers), at: 2)), [], "lowering the threshold is no press")
        XCTAssertEqual(ons(trigger(&engine, 0.45, at: 2.1)), [], "silent until the trigger is really released")
        _ = trigger(&engine, 0, at: 2.2)
        XCTAssertEqual(ons(trigger(&engine, 0.4, at: 2.3)), [60])
        // An inherited threshold changes with the document's: released, not kept.
        layers = [note(.r2, 62)]
        engine = try started(layers, threshold: 0.15)
        XCTAssertEqual(ons(trigger(&engine, 0.5, at: 3)), [62])
        XCTAssertEqual(offs(engine.install(try plan(layers, threshold: 0.4), at: 4)), [62], "the resolved threshold changed")
        XCTAssertEqual(ons(trigger(&engine, 0.5, at: 4.1)), [], "and the held trigger stays silent")
        // Codex E2a: the document's trigger threshold is nothing to a button.
        let toggle = note(.cross, 64, transition: .toggle)
        engine = try started([toggle], threshold: 0.15)
        XCTAssertEqual(ons(press(&engine, [.cross], at: 5)), [64])
        _ = press(&engine, [], at: 5.1)
        XCTAssertEqual(offs(engine.install(try plan([toggle], threshold: 0.4), at: 6)), [], "a button's toggle survives a trigger setting")
    }

    // MARK: Exchange groups

    func testAFreshMemberEndsTheOthersHoldAndAHeldLoserNeverFallsBack() throws {
        var engine = try started([note(.cross, 60, group: 1, transition: .holdUntilNext), note(.circle, 62, group: 1, transition: .holdUntilNext)])
        XCTAssertEqual(ons(press(&engine, [.cross], at: 1)), [60])
        _ = press(&engine, [], at: 1.1)
        var step = press(&engine, [.circle], at: 1.2)
        XCTAssertEqual(offs(step), [60]); XCTAssertEqual(ons(step), [62])
        // A held, B fresh: B wins, A stays silent until released.
        _ = press(&engine, [], at: 1.3)
        _ = press(&engine, [.cross], at: 1.4)  // A fresh again: ends B
        step = press(&engine, [.cross, .circle], at: 1.5)
        XCTAssertEqual(offs(step), [60]); XCTAssertEqual(ons(step), [62], "a fresh lower member beats an upper one that is merely held")
        XCTAssertEqual(ons(press(&engine, [.cross], at: 1.6)), [], "B released: A does not fall back")
        _ = press(&engine, [], at: 1.7)
        XCTAssertEqual(ons(press(&engine, [.cross], at: 1.8)), [60], "a fresh press plays again")
    }

    /// Only the group explains these: a held plain note and a switched-on toggle end.
    func testTheGroupEndsAHeldNoteAndAnOpenToggle() throws {
        var engine = try started([note(.cross, 60, group: 3), note(.circle, 62, group: 3)])
        XCTAssertEqual(ons(press(&engine, [.cross], at: 1)), [60])
        var step = press(&engine, [.cross, .circle], at: 1.1)
        XCTAssertEqual(offs(step), [60], "the still held member ends"); XCTAssertEqual(ons(step), [62])
        _ = press(&engine, [], at: 1.2)
        engine = try started([note(.cross, 64, group: 4, transition: .toggle), note(.circle, 65, group: 4, transition: .toggle)])
        XCTAssertEqual(ons(press(&engine, [.cross], at: 2)), [64])
        _ = press(&engine, [], at: 2.1)
        step = press(&engine, [.circle], at: 2.2)
        XCTAssertEqual(offs(step), [64], "the switched-on toggle ends"); XCTAssertEqual(ons(step), [65])
        // Without a group both keep sounding.
        engine = try started([note(.cross, 64, transition: .toggle), note(.circle, 65, transition: .toggle)])
        _ = press(&engine, [.cross], at: 3); _ = press(&engine, [], at: 3.1)
        XCTAssertEqual(offs(press(&engine, [.circle], at: 3.2)), [])
    }

    func testSimultaneousFreshEntriesGoToTheUpperMemberInEitherOrder() throws {
        for upperFirst in [true, false] {
            let a = note(.cross, 60, group: 2), b = note(.circle, 62, group: 2)
            var engine = try started(upperFirst ? [a, b] : [b, a])
            let step = press(&engine, [.cross, .circle], at: 1)
            XCTAssertEqual(ons(step), [upperFirst ? 60 : 62])
            XCTAssertEqual(engine.playingAssignmentIDs, [upperFirst ? a.id : b.id], "the silenced held member is not shown as playing")
        }
    }

    func testOwnToggleStillTogglesAndOtherGroupsAreUntouched() throws {
        var engine = try started([note(.cross, 60, group: 1, transition: .toggle), note(.circle, 62, group: 1, transition: .toggle),
                                  note(.square, 64, group: 2, transition: .toggle)])
        XCTAssertEqual(ons(press(&engine, [.square], at: 0.5)), [64])
        _ = press(&engine, [], at: 0.6)
        XCTAssertEqual(ons(press(&engine, [.cross], at: 1)), [60])
        _ = press(&engine, [], at: 1.5)
        XCTAssertEqual(offs(press(&engine, [.cross], at: 2)), [60], "pressing the own toggle again switches it off")
        _ = press(&engine, [], at: 2.5)
        let step = press(&engine, [.circle], at: 3)
        XCTAssertEqual(ons(step), [62]); XCTAssertFalse(offs(step).contains(64), "group 2 is not touched")
    }

    func testANoteSharedWithANonMemberKeepsSounding() throws {
        var engine = try started([note(.cross, 60, group: 1), note(.circle, 62, group: 1, transition: .holdUntilNext), note(.square, 62)])
        _ = press(&engine, [.circle], at: 1)
        _ = press(&engine, [.square], at: 1.1)  // circle let go (hold continues), square holds 62 too
        let step = press(&engine, [.square, .cross], at: 1.2)
        XCTAssertEqual(ons(step), [60]); XCTAssertFalse(offs(step).contains(62), "62 still has an owner outside the group")
    }

    // MARK: Compiler

    func testSettingsAreRefusedWhereTheyHaveNoMeaning() {
        let refused: [ControllerLayer] = [
            note(.cross, 60, zone: .travel(lower: 0, upper: 0.5)),
            note(.cross, 60, threshold: 0.3),
            note(.r2, 60, threshold: 1),
            note(.r2, 60, group: 1),
            note(.cross, 60, group: 9),
            .init(name: "cc", color: .blue, element: .cross,
                  routing: .init(target: .midiCC(channel: 0, controller: 1), program: .constant(1)), exchangeGroup: 1),
        ]
        let empty = note(.r2, 60, zone: .travel(lower: 0.5, upper: 0.5))
        XCTAssertThrowsError(try plan([empty])) { XCTAssertEqual($0 as? ControllerLayoutError, .invalidZone(assignmentID: empty.id)) }
        for layer in refused {
            XCTAssertThrowsError(try plan([layer])) { XCTAssertEqual($0 as? ControllerLayoutError, .invalidLayerSetting(assignmentID: layer.id)) }
        }
    }

    // MARK: Card editing (E2b)

    func testSplittingAndMovingABorderKeepTheStepsAdjacent() throws {
        let base = note(.r2, 60)
        let ids = [(UUID(), UUID()), (UUID(), UUID())]
        let split = ControllerDocument(layers: [base]).splittingTravel(base.id, into: 3, ids: ids)
        XCTAssertEqual(split.layers.map(\.zone), [.travel(lower: 0, upper: 1.0 / 3), .travel(lower: 1.0 / 3, upper: 2.0 / 3), .travel(lower: 2.0 / 3, upper: 1)])
        XCTAssertEqual(split.layers.map(\.name), ["60", "60 · 2", "60 · 3"])
        XCTAssertNoThrow(try plan(split.layers), "the split compiles")
        let borders = split.travelBorders(of: .r2)
        XCTAssertEqual(borders.count, 2)
        let moved = split.movingTravelBorder(lower: borders[0].lower, upper: borders[0].upper, to: 0.5)
        XCTAssertEqual(moved.layers[0].zone, .travel(lower: 0, upper: 0.5))
        XCTAssertEqual(moved.layers[1].zone, .travel(lower: 0.5, upper: 2.0 / 3))
        let clamped = split.movingTravelBorder(lower: borders[0].lower, upper: borders[0].upper, to: 0.9)
        XCTAssertEqual(clamped.layers[1].zone, .travel(lower: 2.0 / 3 - 0.02, upper: 2.0 / 3), "the border stays inside the upper step")
        let button = ControllerDocument(layers: [note(.cross, 60)])
        XCTAssertEqual(button.splittingTravel(button.layers[0].id, into: 2), button, "only a trigger splits")
        XCTAssertEqual(ControllerDocument(layers: [base]).splittingTravel(base.id, into: 5), ControllerDocument(layers: [base]), "2…4 only")
    }

    /// Codex E2b C: two independent step runs on one trigger never couple.
    func testTwoStepRunsOnOneTriggerKeepTheirOwnBorders() {
        let a = note(.r2, 60), b = note(.r2, 70)
        var document = ControllerDocument(layers: [a, b]).splittingTravel(a.id, into: 2)
        document = document.splittingTravel(b.id, into: 2)
        let borders = document.travelBorders(of: .r2)
        XCTAssertEqual(borders.count, 2, "one border per run, no cross pairs")
        XCTAssertEqual(Set(borders.map(\.lower)), [a.id, b.id])
        let aRun = document.travelRun(containing: a.id, on: .r2)
        XCTAssertEqual(aRun.count, 2); XCTAssertFalse(aRun.contains(b.id))
        let bUpper = try! XCTUnwrap(borders.first { $0.lower == b.id }).upper
        XCTAssertEqual(document.movingTravelBorder(lower: a.id, upper: bUpper, to: 0.3), document, "a cross pair is refused")
        let moved = document.movingTravelBorder(lower: borders[0].lower, upper: borders[0].upper, to: 0.3)
        XCTAssertEqual(moved.layers.filter { !aRun.contains($0.id) }.map(\.zone), document.layers.filter { !aRun.contains($0.id) }.map(\.zone),
                       "the other run is untouched")
    }

    /// Codex E2b B: the steps of a split take the original's running scene membership.
    func testSplitStepsInheritTheOriginalsRunningSceneMembership() throws {
        for (baseActive, inScene) in [(false, true), (true, false)] {
            var original = note(.r2, 60); original.isActive = baseActive
            let other = note(.cross, 72)
            let ids = [(layer: UUID(), routing: UUID())]
            let scene: Set<UUID> = inScene ? [original.id, other.id] : [other.id]
            var engine = ControllerEngine()
            _ = engine.install(try CompiledControllerLayout(.init(layers: [original, other]), source: .controller(0), sumEndpoint: 1, scenes: [scene]), at: 0)
            _ = engine.apply(.connected(session: session, name: "DualSense"))
            _ = engine.apply(.state(session: session, sequence: sequence, time: 0, .neutral))
            _ = engine.selectScene(scene, at: 0.5)
            let split = ControllerDocument(layers: [original, other]).splittingTravel(original.id, into: 2, ids: ids)
            let stored: Set<UUID> = inScene ? scene.union([ids[0].layer]) : scene  // the model extends stored scenes
            var plan = try CompiledControllerLayout(split, source: .controller(0), sumEndpoint: 1, scenes: [stored])
            plan.origins = [ids[0].layer: original.id]
            _ = engine.install(plan, at: 1)
            XCTAssertEqual(engine.sceneMembers?.contains(ids[0].layer), inScene, "base \(baseActive) scene \(inScene)")
            XCTAssertEqual(ons(trigger(&engine, 0.9, at: 1.1)), inScene ? [60] : [], "the upper step plays exactly when the original does")
            _ = trigger(&engine, 0, at: 1.2)
        }
    }

    /// Codex E2b E: the steps of a soloed layer keep its solo and all play.
    func testTheStepsOfASoloedLayerAllPlay() throws {
        var solo = note(.r2, 60); solo.isSoloed = true
        let other = note(.cross, 72)
        let split = ControllerDocument(layers: [solo, other]).splittingTravel(solo.id, into: 3)
        XCTAssertEqual(split.layers.filter(\.isSoloed).count, 3)
        var engine = ControllerEngine()
        _ = engine.install(try CompiledControllerLayout(split, source: .controller(0), sumEndpoint: 1), at: 0)
        _ = engine.apply(.connected(session: session, name: "DualSense"))
        _ = engine.apply(.state(session: session, sequence: sequence, time: 0, .neutral))
        var played: [Int] = []
        for (step, value) in [0.2, 0.5, 0.9].enumerated() {
            played += ons(trigger(&engine, value, at: Double(step) + 1))
            _ = trigger(&engine, 0, at: Double(step) + 1.5)
        }
        XCTAssertEqual(played, [60, 60, 60], "every step of the soloed layer plays")
        XCTAssertEqual(ons(press(&engine, [.cross], at: 5)), [], "the not soloed layer stays silent")
    }
}
