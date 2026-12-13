import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerCore

/// R2: the adaptive trigger feel follows the effective plan, upper layer first.
final class ControllerTriggerFeelTests: XCTestCase {
    private func layer(_ element: ControllerElement, _ program: SpatialValueProgram, zone: ControllerZone = .whole,
                       threshold: Double? = nil, active: Bool = true, controller: UInt8 = 74) -> ControllerLayer {
        var layer = ControllerLayer(name: "L", color: .blue, element: element, zone: zone,
                                    routing: .init(target: program.isNote ? .midiNote(channel: 0) : .midiCC(channel: 0, controller: controller), program: program))
        layer.triggerThreshold = threshold
        layer.isActive = active
        return layer
    }
    private let sweep = SpatialValueProgram.continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)
    private let note = SpatialValueProgram.singleNote(note: 60, velocity: 100, transition: .retrigger)
    private func compiled(_ layers: [ControllerLayer], threshold: Double = 0.5) throws -> CompiledControllerLayout {
        var document = ControllerDocument(layers: layers)
        document.triggerThreshold = threshold
        return try CompiledControllerLayout(document, source: .controller(0), sumEndpoint: nil)
    }

    func testASweepResistsAPressClicksAtItsThresholdAndNothingIsOff() throws {
        XCTAssertEqual(ControllerTriggerFeel.of(.l2, in: nil), .off)
        XCTAssertEqual(ControllerTriggerFeel.of(.l2, in: try compiled([])), .off)
        let plan = try compiled([layer(.l2, sweep), layer(.r2, note)], threshold: 0.4)
        XCTAssertEqual(ControllerTriggerFeel.of(.l2, in: plan), .resistance(start: 0.4, strength: ControllerTriggerFeel.resistanceStrength), "from where the gate opens")
        guard case let .click(start, end, strength) = ControllerTriggerFeel.of(.r2, in: plan) else { return XCTFail("a press clicks") }
        XCTAssertEqual(start, 0.28, accuracy: 1e-9); XCTAssertEqual(end, 0.4); XCTAssertEqual(strength, ControllerTriggerFeel.clickStrength)
        XCTAssertEqual(ControllerTriggerFeel.of(.cross, in: plan), .off, "only L2 and R2 have a motor")
        let own = try compiled([layer(.r2, note, threshold: 0.7)])
        guard case .click(_, 0.7, _) = ControllerTriggerFeel.of(.r2, in: own) else { return XCTFail("the layer's own threshold") }
    }

    func testTheUpperPlayableLayerDecidesAndASectionMovesThePoint() throws {
        let twice = try compiled([layer(.l2, note), layer(.l2, sweep, controller: 1)])
        guard case .click = ControllerTriggerFeel.of(.l2, in: twice) else { return XCTFail("the upper layer decides") }
        let muted = try compiled([layer(.l2, note, active: false), layer(.l2, sweep, controller: 1)])
        XCTAssertEqual(ControllerTriggerFeel.of(.l2, in: muted), .resistance(start: 0.5, strength: ControllerTriggerFeel.resistanceStrength), "a muted layer does not count")
        // Codex R2 B: the click sits where the gate really opens, max(lower, threshold).
        let section = try compiled([layer(.l2, note, zone: .travel(lower: 0.6, upper: 1))])
        guard case .click(_, 0.6, _) = ControllerTriggerFeel.of(.l2, in: section) else { return XCTFail("a section above the threshold clicks at its lower edge") }
        let high = try compiled([layer(.l2, note, zone: .travel(lower: 0.6, upper: 1), threshold: 0.8)])
        guard case .click(_, 0.8, _) = ControllerTriggerFeel.of(.l2, in: high) else { return XCTFail("a higher threshold inside a section") }
        let low = try compiled([layer(.l2, note, zone: .travel(lower: 0, upper: 0.3), threshold: 0.12)])
        guard case .click(_, 0.12, _) = ControllerTriggerFeel.of(.l2, in: low) else { return XCTFail("a low section clicks at its threshold") }
        let never = try compiled([layer(.l2, note, zone: .travel(lower: 0, upper: 0.3))])
        XCTAssertEqual(ControllerTriggerFeel.of(.l2, in: never), .off, "a section the threshold never reaches")
        let sweepSection = try compiled([layer(.l2, sweep, zone: .travel(lower: 0.7, upper: 1))])
        XCTAssertEqual(ControllerTriggerFeel.of(.l2, in: sweepSection), .resistance(start: 0.7, strength: ControllerTriggerFeel.resistanceStrength))
    }

    func testARequestWithoutAnyFeelBelongsToNoSession() {
        let id = UUID()
        XCTAssertEqual(ControllerTriggerRequest(session: id, l2: .off, r2: .off), .off)
        XCTAssertEqual(ControllerTriggerRequest(session: nil, l2: .resistance(start: 0, strength: 0.25), r2: .off), .off)
        XCTAssertEqual(ControllerTriggerRequest(session: id, l2: .resistance(start: 0, strength: 0.25), r2: .off).session, id)
    }
}

private extension SpatialValueProgram {
    var isNote: Bool { if case .singleNote = self { return true }; return false }
}
