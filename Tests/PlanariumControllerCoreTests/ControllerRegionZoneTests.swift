import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerCore

/// Drawn stick areas (format 17, owner 21.11.2026 "Flächen selbst zeichnen").
final class ControllerRegionZoneTests: XCTestCase {
    private typealias P = PlanarPolygon.Point
    private let session = UUID(uuidString: "C0000000-0000-0000-0000-0000000000E7")!
    private var sequence: UInt64 = 0

    private func pts(_ values: [(Double, Double)]) -> [ControllerPoint] { values.map { ControllerPoint(x: $0.0, y: $0.1) } }
    /// A concave "L": the notch at the upper right is outside.
    private var ell: [ControllerPoint] { pts([(0.2, 0.2), (0.8, 0.2), (0.8, 0.4), (0.4, 0.4), (0.4, 0.8), (0.2, 0.8)]) }
    private func region(_ note: Int, _ points: [ControllerPoint], name: String? = nil, routing: UUID = UUID()) -> ControllerLayer {
        .init(name: name ?? "R\(note)", color: .green, element: .leftStick, zone: .region(points: points),
              routing: .init(id: routing, target: .midiNote(channel: 0), program: .singleNote(note: note, velocity: 100, transition: .retrigger)))
    }
    private func compiled(_ layers: [ControllerLayer]) throws -> CompiledControllerLayout {
        try CompiledControllerLayout(.init(layers: layers), source: .controller(0), sumEndpoint: nil, established: [])
    }
    private func connected(_ layers: [ControllerLayer]) throws -> ControllerEngine {
        var engine = ControllerEngine()
        _ = engine.install(try compiled(layers), at: 0)
        _ = engine.apply(.connected(session: session, name: "Pad"))
        _ = report(&engine, nil, at: 0)
        return engine
    }
    private func report(_ engine: inout ControllerEngine, _ point: (Double, Double)?, at time: Double) -> [MusicEvent] {
        sequence += 1
        let state = point.map { ControllerState(positions: [.leftStick: .init(x: $0.0, y: $0.1)]) } ?? .neutral
        return engine.apply(.state(session: session, sequence: sequence, time: time, state))
    }
    private func on(_ events: [MusicEvent]) -> [UInt8] {
        events.compactMap { if case let .noteOn(_, _, n) = $0 { return n.number }; return nil }.sorted()
    }
    private func off(_ events: [MusicEvent]) -> [UInt8] {
        events.compactMap { if case let .noteOff(_, _, n) = $0 { return n.number }; return nil }.sorted()
    }

    func testThePolygonGeometryIsConcaveSafeEdgeInclusiveAndRefusesBadOutlines() {
        let l = ell.map { P($0.x, $0.y) }
        XCTAssertTrue(PlanarPolygon.contains(P(0.3, 0.7), l))
        XCTAssertFalse(PlanarPolygon.contains(P(0.6, 0.6), l), "the concave notch is outside")
        XCTAssertTrue(PlanarPolygon.contains(P(0.8, 0.3), l), "on an edge")
        XCTAssertTrue(PlanarPolygon.contains(P(0.2, 0.2), l), "on a corner")
        XCTAssertEqual(PlanarPolygon.boundaryDistance(P(0.6, 0.6), l), 0.2, accuracy: 1e-9, "to the nearest real edge")
        XCTAssertTrue(PlanarPolygon.isSimple(l, minimumSpacing: 0.02, minimumArea: 0.005))
        XCTAssertTrue(PlanarPolygon.isSimple(l.reversed(), minimumSpacing: 0.02, minimumArea: 0.005), "both windings")
        let bowtie = [P(0.2, 0.2), P(0.6, 0.6), P(0.6, 0.2), P(0.2, 0.6)]
        XCTAssertFalse(PlanarPolygon.isSimple(bowtie, minimumSpacing: 0.02, minimumArea: 0.005), "crossing")
        let touching = [P(0, 0), P(0.6, 0), P(0.6, 0.6), P(0.3, 0), P(0, 0.6)]
        XCTAssertFalse(PlanarPolygon.isSimple(touching, minimumSpacing: 0.02, minimumArea: 0.005), "a corner on another edge")
        XCTAssertFalse(PlanarPolygon.isSimple([P(0, 0), P(0.5, 0), P(0.25, 0)], minimumSpacing: 0.02, minimumArea: 0.005), "a fold has no area")
        XCTAssertFalse(PlanarPolygon.isSimple([P(0, 0), P(0.5, 0), P(0.5, 0.005), P(0, 0.4)], minimumSpacing: 0.02, minimumArea: 0.005), "corners too close")
        XCTAssertFalse(PlanarPolygon.isSimple([P(0, 0), P(0.05, 0), P(0, 0.05)], minimumSpacing: 0.02, minimumArea: 0.005), "too small")
    }

    func testTheZoneValidatesCountValuesAndTheCircleBeforeGeometry() {
        XCTAssertTrue(ControllerZone.region(points: ell).isValid)
        XCTAssertFalse(ControllerZone.region(points: pts([(0, 0), (0.5, 0)])).isValid, "two corners")
        let many = (0..<33).map { i -> ControllerPoint in
            let a = Double(i) / 33 * 2 * .pi
            return ControllerPoint(x: (cos(a) * 900).rounded() / 1_000, y: (sin(a) * 900).rounded() / 1_000)
        }
        XCTAssertFalse(ControllerZone.region(points: many).isValid, "more than 32 corners")
        XCTAssertTrue(ControllerZone.region(points: Array(many.prefix(32))).isValid)
        XCTAssertTrue(ControllerZone.region(points: pts([(0, 0), (1, 0), (1, 1)])).isValid, "corners up to the square's edge")
        XCTAssertFalse(ControllerZone.region(points: [ControllerPoint(x: 0, y: 0), ControllerPoint(x: 0.5, y: 0), ControllerPoint(x: 0.5, y: 0.5)].map { var p = $0; if p.y == 0.5 { p.y = 1.001 }; return p }).isValid, "a corner beyond the square")
        XCTAssertFalse(ControllerZone.region(points: pts([(0, 0), (0.5, 0), (0.25, 0.4001)])).isValid, "not whole thousandths")
        XCTAssertFalse(ControllerZone.region(points: [.init(x: 0, y: 0), .init(x: 0.5, y: 0), ControllerPoint(x: 0.2, y: 0.4)].map { var p = $0; if p.x == 0.2 { p.x = .nan }; return p }).isValid)
        XCTAssertThrowsError(try compiled([.init(name: "T", color: .orange, element: .l2, zone: .region(points: ell),
                                                 routing: .init(target: .midiNote(channel: 0), program: .constant(1)))])) {
            guard case .zoneNeedsPositionalElement = $0 as? ControllerLayoutError else { return XCTFail("\($0)") }
        }
    }

    func testEntryFromInsideExitPastTheMarginJitterPlaysNothingNew() throws {
        // A square in the upper right; the dead centre (enter radius) lies outside it.
        let square = pts([(0.3, 0.3), (0.9, 0.3), (0.9, 0.7), (0.3, 0.7)])
        var engine = try connected([region(60, square)])
        XCTAssertEqual(on(report(&engine, (0.5, 0.5), at: 0.1)), [60], "entry from the real position")
        XCTAssertEqual(margin(square), 0.03, accuracy: 1e-9)
        // Across the left edge (x = 0.3) and back, with jitter.
        for (x, t) in [(0.28, 0.2), (0.31, 0.3), (0.275, 0.4), (0.32, 0.5)] {
            XCTAssertEqual(off(report(&engine, (x, 0.5), at: t)), [], "within the margin at \(x)")
        }
        XCTAssertEqual(off(report(&engine, (0.26, 0.5), at: 0.6)), [60], "past the margin")
        XCTAssertEqual(on(report(&engine, (0.28, 0.5), at: 0.7)), [], "re-entry needs the inside, not the margin")
        XCTAssertEqual(on(report(&engine, (0.301, 0.5), at: 0.8)), [60])
        XCTAssertEqual(off(report(&engine, nil, at: 0.9)), [60], "the stick at rest closes it")
    }

    /// Codex R3: a stick corner (1, 1) is full travel at 45°; it hits an area on
    /// the rim there like the drawn circle shows.
    func testACornerPositionIsProjectedOntoTheCircle() throws {
        // Drawn past the rim: full travel between its corners lies inside.
        let rim = pts([(0.6, 0.6), (1, 0.6), (1, 1), (0.6, 1)])
        var engine = try connected([region(64, rim)])
        XCTAssertEqual(on(report(&engine, (1, 1), at: 0.1)), [64])
        XCTAssertEqual(ControllerZone.regionPoint(.init(x: 1, y: 1)), P(1 / 2.0.squareRoot(), 1 / 2.0.squareRoot()))
    }

    /// Codex R3: overlapping areas play together like overlapping fields (no new
    /// exclusive rule); each is its own owner.
    func testOverlappingAreasPlayTogether() throws {
        let a = pts([(0.3, 0.3), (0.9, 0.3), (0.9, 0.7), (0.3, 0.7)]), b = pts([(0.5, 0.2), (0.8, 0.2), (0.8, 0.8), (0.5, 0.8)])
        var engine = try connected([region(60, a), region(67, b)])
        XCTAssertEqual(on(report(&engine, (0.6, 0.5), at: 0.1)), [60, 67])
        XCTAssertEqual(off(report(&engine, (0.4, 0.5), at: 0.2)), [67], "leaving one keeps the other")
    }

    /// A changed shape starts afresh (no old margin holds it); a rename keeps it.
    func testAChangedShapeStartsAfreshARenameKeepsTheNote() throws {
        let routing = UUID(), id = UUID()
        let square = pts([(0.3, 0.3), (0.9, 0.3), (0.9, 0.7), (0.3, 0.7)])
        var layer = region(60, square, routing: routing); layer.id = id
        var engine = try connected([layer])
        XCTAssertEqual(on(report(&engine, (0.31, 0.5), at: 0.1)), [60])
        var renamed = layer; renamed.name = "Renamed"
        _ = engine.install(try compiled([renamed]), at: 0.2)
        XCTAssertEqual(off(report(&engine, (0.29, 0.5), at: 0.3)), [], "a rename keeps the area and its margin")
        var moved = renamed; moved.zone = .region(points: pts([(0.31, 0.3), (0.9, 0.3), (0.9, 0.7), (0.31, 0.7)]))
        let install = engine.install(try compiled([moved]), at: 0.4)
        XCTAssertEqual(off(install + report(&engine, (0.3, 0.5), at: 0.5)), [60], "the moved edge is measured anew, no old margin")
        XCTAssertEqual(on(report(&engine, (0.35, 0.5), at: 0.6)), [60], "outside the new edge it was closed, so stepping in is a fresh entry")
    }

    private func margin(_ points: [ControllerPoint]) -> Double { ControllerZone.regionMargin(points) }

    /// Codex R3 A: a stop, a new session and a disconnect forget the open
    /// area; afterwards only a real entry from inside plays.
    func testAReleaseForgetsTheOpenAreaAndOnlyARealEntryPlays() throws {
        let square = pts([(0.3, 0.3), (0.9, 0.3), (0.9, 0.7), (0.3, 0.7)])
        var engine = try connected([region(60, square)])
        XCTAssertEqual(on(report(&engine, (0.31, 0.5), at: 0.1)), [60])
        XCTAssertEqual(off(engine.stop()), [60])
        XCTAssertEqual(on(report(&engine, (0.28, 0.5), at: 0.2)), [], "outside, within the old margin: silent after a stop")
        XCTAssertEqual(on(report(&engine, (0.35, 0.5), at: 0.3)), [60], "a real entry plays")
        _ = engine.apply(.disconnected(session: session))
        _ = engine.apply(.connected(session: session, name: "Pad"))
        sequence = 0
        _ = report(&engine, nil, at: 0.4)
        XCTAssertEqual(on(report(&engine, (0.28, 0.5), at: 0.5)), [], "a new session: outside stays silent")
        XCTAssertEqual(on(report(&engine, (0.35, 0.5), at: 0.6)), [60])
    }
}
