import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerCore

/// Fields by angle and distance (format 15, owner 22.11.2026): a stick divided
/// into sectors and rings; one field of a disjoint raster plays at a time.
final class ControllerFieldZoneTests: XCTestCase {
    private let session = UUID(uuidString: "C0000000-0000-0000-0000-0000000000D2")!
    private var sequence: UInt64 = 0

    private func connected(_ layers: [ControllerLayer]) throws -> ControllerEngine {
        var engine = ControllerEngine()
        _ = engine.install(try CompiledControllerLayout(.init(layers: layers), source: .controller(0), sumEndpoint: nil, established: []), at: 0)
        _ = engine.apply(.connected(session: session, name: "Pad"))
        _ = report(&engine, .neutral, at: 0)
        return engine
    }
    private func report(_ engine: inout ControllerEngine, _ state: ControllerState, at time: Double) -> [MusicEvent] {
        sequence += 1
        return engine.apply(.state(session: session, sequence: sequence, time: time, state))
    }
    private func on(_ events: [MusicEvent]) -> [UInt8] {
        events.compactMap { if case let .noteOn(_, _, n) = $0 { return n.number }; return nil }.sorted()
    }
    private func off(_ events: [MusicEvent]) -> [UInt8] {
        events.compactMap { if case let .noteOff(_, _, n) = $0 { return n.number }; return nil }.sorted()
    }
    private func field(_ note: Int, _ index: Int, of count: Int, _ inner: Double, _ outer: Double, element: ControllerElement = .leftStick) -> ControllerLayer {
        .init(name: "F\(note)", color: .green, element: element, zone: .segment(index: index, count: count, inner: inner, outer: outer),
              routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: note, velocity: 100, transition: .retrigger)))
    }
    /// Up = 90° in the pad's coordinates (x right, y up), at distance r.
    private func up(_ r: Double) -> ControllerState { .init(positions: [.leftStick: .init(x: 0, y: r)]) }

    func testTheSectionRuleKeepsItsBordersAndHysteresis() {
        let bounds = [0, 0.4, 0.7, 1.0]
        XCTAssertEqual(ControllerEngine.section(of: 0, bounds: bounds, previous: nil), 0)
        XCTAssertEqual(ControllerEngine.section(of: 0.4, bounds: bounds, previous: nil), 1, "lower bound inclusive")
        XCTAssertEqual(ControllerEngine.section(of: 1, bounds: bounds, previous: nil), 2, "1 inclusive")
        XCTAssertEqual(ControllerEngine.section(of: 0.72, bounds: bounds, previous: 1), 1, "kept inside the margin")
        XCTAssertEqual(ControllerEngine.section(of: 0.74, bounds: bounds, previous: 1), 2, "past min(0.03, widths/4)")
        XCTAssertEqual(ControllerEngine.section(of: 0.68, bounds: bounds, previous: 2), 2)
        XCTAssertEqual(ControllerEngine.section(of: 0.66, bounds: bounds, previous: 2), 1)
        // A narrow neighbour bounds the margin on its side.
        XCTAssertEqual(ControllerEngine.section(of: 0.715, bounds: [0, 0.4, 0.7, 0.74, 1], previous: 1), 2, "margin ≤ a quarter of the 0.04 neighbour (0.03 would keep it)")
        XCTAssertEqual(ControllerEngine.section(of: 0.705, bounds: [0, 0.4, 0.7, 0.74, 1], previous: 1), 1)
    }

    /// 8 × 2: the inner and the outer ring of one direction hand over cleanly,
    /// never both at once, and jitter at the border plays nothing new.
    func testTwoRingsHandOverWithOneWinner() throws {
        var engine = try connected([field(60, 0, of: 8, 0.4, 0.7), field(72, 0, of: 8, 0.7, 1)])
        XCTAssertEqual(on(report(&engine, up(0.5), at: 0.1)), [60])
        XCTAssertEqual(on(report(&engine, up(0.71), at: 0.2)), [], "inside the margin: still the inner ring")
        let outward = report(&engine, up(0.9), at: 0.3)
        XCTAssertEqual(off(outward), [60]); XCTAssertEqual(on(outward), [72])
        XCTAssertEqual(engine.soundingNoteCount, 1, "one field at a time")
        XCTAssertEqual(on(report(&engine, up(0.69), at: 0.4)), [], "inside the margin: still the outer ring")
        let inward = report(&engine, up(0.5), at: 0.5)
        XCTAssertEqual(off(inward), [72]); XCTAssertEqual(on(inward), [60])
        XCTAssertEqual(off(report(&engine, .neutral, at: 0.6)), [60], "rest ends it")
    }

    /// 16 notes around one stick, at full travel.
    func testSixteenFieldsAroundTheStick() throws {
        var engine = try connected((0..<16).map { field(48 + $0, $0, of: 16, 0.4, 1) })
        var played: [UInt8] = []
        for step in 0..<16 {
            // Sector 0 is centred on up, clockwise: bearing = 22.5° × step.
            let radians = (90 - 22.5 * Double(step)) * .pi / 180
            played += on(report(&engine, .init(positions: [.leftStick: .init(x: cos(radians) * 0.95, y: sin(radians) * 0.95)]), at: 0.1 + Double(step) * 0.1))
        }
        XCTAssertEqual(played, (48..<64).map(UInt8.init))
    }

    func testAGapPlaysNothingAndOverlappingBandsPlayTogether() throws {
        var gap = try connected([field(60, 0, of: 1, 0.4, 0.6), field(64, 0, of: 1, 0.8, 1)])
        XCTAssertEqual(on(report(&gap, up(0.5), at: 0.1)), [60])
        XCTAssertEqual(off(report(&gap, up(0.7), at: 0.2)), [60], "the uncovered gap is a section of its own")
        XCTAssertEqual(on(report(&gap, up(0.9), at: 0.3)), [64])
        var overlap = try connected([field(60, 0, of: 4, 0.4, 1), field(67, 0, of: 4, 0.7, 1)])
        XCTAssertEqual(on(report(&overlap, up(0.5), at: 0.1)), [60])
        XCTAssertEqual(on(report(&overlap, up(0.9), at: 0.2)), [67], "an intentional overlap adds the outer field")
        XCTAssertEqual(overlap.soundingNoteCount, 2)
    }

    func testAFieldNeedsAPositionalPartAndWholeThousandths() {
        func compile(_ zone: ControllerZone, _ element: ControllerElement = .leftStick) throws {
            _ = try CompiledControllerLayout(.init(layers: [.init(name: "F", color: .green, element: element, zone: zone,
                routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 100, transition: .retrigger)))]),
                source: .controller(0), sumEndpoint: nil, established: [])
        }
        XCTAssertNoThrow(try compile(.segment(index: 3, count: 8, inner: 0.4, outer: 0.7)))
        XCTAssertNoThrow(try compile(.segment(index: 0, count: 1, inner: 0, outer: 1), .touchpad))
        XCTAssertThrowsError(try compile(.segment(index: 0, count: 8, inner: 0.4, outer: 0.45)), "band under 0.1")
        XCTAssertThrowsError(try compile(.segment(index: 0, count: 8, inner: 0.4001, outer: 0.7)), "not a whole thousandth")
        XCTAssertThrowsError(try compile(.segment(index: 8, count: 8, inner: 0.4, outer: 0.7)))
        XCTAssertThrowsError(try compile(.segment(index: 0, count: 17, inner: 0.4, outer: 0.7)))
        XCTAssertThrowsError(try compile(.segment(index: 0, count: 4, inner: 0.4, outer: .nan)))
        XCTAssertThrowsError(try compile(.segment(index: 0, count: 4, inner: 0.4, outer: 0.7), .cross))
        XCTAssertThrowsError(try compile(.segment(index: 0, count: 4, inner: 0.4, outer: 0.7), .r2))
    }

    /// Codex S2 A: huge finite radii are refused, never trapped.
    func testHugeOrReversedRadiiAreRefused() {
        for (inner, outer) in [(1e100, 1.0), (0.0, -1e100), (-1e100, 0.5), (0.7, 0.4), (-0.1, 0.5), (0.5, 1e100)] {
            XCTAssertFalse(ControllerZone.segment(index: 0, count: 1, inner: inner, outer: outer).isValid, "\(inner)…\(outer)")
        }
    }

    /// Codex S2 B: a field added while the stick is held stays silent until the
    /// stick has rested; the old section number never names the new borders.
    func testAFieldAddedWhileHeldWaitsForANewEntry() throws {
        let a = field(60, 0, of: 1, 0.4, 1), b = field(64, 0, of: 1, 0.5, 1)
        var engine = try connected([a])
        XCTAssertEqual(on(report(&engine, up(0.51), at: 0.1)), [60])
        let installed = engine.install(try CompiledControllerLayout(.init(layers: [a, b]), source: .controller(0), sumEndpoint: nil, established: []), at: 0.2)
        XCTAssertEqual(on(installed), [], "held while installed: blocked")
        XCTAssertEqual(on(report(&engine, up(0.6), at: 0.3)), [], "still held: no entry")
        _ = report(&engine, .neutral, at: 0.4)
        XCTAssertEqual(on(report(&engine, up(0.6), at: 0.5)), [60, 64], "a new entry plays both")
    }

    /// Unchanged borders (a rename) keep the section and its margin: nothing new sounds.
    func testARenameInsideTheMarginKeepsTheField() throws {
        let inner = field(60, 0, of: 1, 0.4, 0.7), outer = field(72, 0, of: 1, 0.7, 1)
        var engine = try connected([inner, outer])
        _ = report(&engine, up(0.5), at: 0.1)
        _ = report(&engine, up(0.71), at: 0.2)       // inside the margin: still the inner field
        var renamed = inner; renamed.name = "Renamed"
        let installed = engine.install(try CompiledControllerLayout(.init(layers: [renamed, outer]), source: .controller(0), sumEndpoint: nil, established: []), at: 0.3)
        XCTAssertEqual(off(installed), [], "the inner field keeps sounding")
        XCTAssertEqual(on(installed), [])
    }
}
