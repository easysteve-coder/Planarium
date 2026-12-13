import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerCore

/// STICKFLÄCHE S1b (format 15): a stick's continuous value along the full
/// axis, from the centre (half axis) or by distance (radial).
final class ControllerSweepSpanTests: XCTestCase {
    private let session = UUID(uuidString: "C0000000-0000-0000-0000-0000000000C2")!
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
    private func values(_ events: [MusicEvent], _ target: SpatialRoutingTarget) -> [Double] {
        events.compactMap { if case let .midiValue(_, t, value) = $0, t == target { return value }; return nil }
    }
    private func layer(_ span: SpatialValueSpan?, minimum: Double = 0.2, maximum: Double = 0.9, degrees: Double = 90,
                       target: SpatialRoutingTarget = .midiCC(channel: 0, controller: 74), element: ControllerElement = .leftStick) -> ControllerLayer {
        .init(name: "Sweep", color: .green, element: element,
              routing: .init(target: target, program: .continuous(minimum: minimum, maximum: maximum, directionDegrees: degrees, curve: .linear, span: span)))
    }

    func testTheThreeMappingsAlongAndAgainstThePointer() {
        let up = 90.0
        func f(_ x: Double, _ y: Double, _ span: SpatialValueSpan?, _ degrees: Double = up) -> Double {
            ControllerEngine.sweepFraction(.init(x: x, y: y), degrees: degrees, span: span)
        }
        // Full axis (every older document): centre = middle.
        XCTAssertEqual(f(0, 0, nil), 0.5); XCTAssertEqual(f(0, 1, nil), 1); XCTAssertEqual(f(0, -1, nil), 0)
        // Half axis: centre, opposite side and sideways = start; full push = end.
        XCTAssertEqual(f(0, 0, .halfAxis), 0); XCTAssertEqual(f(0, -1, .halfAxis), 0); XCTAssertEqual(f(1, 0, .halfAxis), 0, accuracy: 1e-12)
        XCTAssertEqual(f(0, 0.5, .halfAxis), 0.5, accuracy: 1e-12); XCTAssertEqual(f(0, 1, .halfAxis), 1)
        XCTAssertEqual(f(1, 0, .halfAxis, 0), 1, "a pointer to the right")
        XCTAssertEqual(f(1, 1, .halfAxis, 45), 1, "a clamped diagonal")
        // Radial: the distance in any direction, the pointer ignored.
        XCTAssertEqual(f(0, 0, .radial), 0); XCTAssertEqual(f(0.6, -0.8, .radial), 1, accuracy: 1e-12)
        XCTAssertEqual(f(-0.3, 0.4, .radial), 0.5, accuracy: 1e-12); XCTAssertEqual(f(1, 1, .radial), 1, "clamped at the rim")
    }

    /// A filter sweep from rest: up opens it, down and release give the start.
    func testAHalfAxisSweepPlaysFromItsStartAndReturnsThere() throws {
        let sweep = layer(.halfAxis)
        var engine = try connected([sweep])
        let opened = values(report(&engine, .init(positions: [.leftStick: .init(x: 0, y: 0.9)]), at: 0.1), sweep.routing.target)
        XCTAssertEqual(try XCTUnwrap(opened.last), 0.2 + 0.7 * 0.9, accuracy: 1e-9)
        let against = values(report(&engine, .init(positions: [.leftStick: .init(x: 0, y: -0.9)]), at: 0.2), sweep.routing.target)
        XCTAssertEqual(try XCTUnwrap(against.last), 0.2, accuracy: 1e-9, "the opposite side plays the start")
        _ = report(&engine, .init(positions: [.leftStick: .init(x: 0, y: 0.9)]), at: 0.3)
        let back = values(report(&engine, .neutral, at: 0.4), sweep.routing.target)
        XCTAssertEqual(try XCTUnwrap(back.last), 0.2, accuracy: 1e-9, "released: back to the start, not the middle")
    }

    /// "Volume by deflection": the distance in any direction.
    func testARadialSweepFollowsTheDistanceInAnyDirection() throws {
        let volume = layer(.radial, minimum: 0, maximum: 1, target: .midiCC(channel: 0, controller: 11))
        var engine = try connected([volume])
        for (time, point) in [(0.1, ControllerPoint(x: -0.6, y: 0)), (0.2, ControllerPoint(x: 0, y: -0.6)), (0.3, ControllerPoint(x: 0.6, y: 0.8))] {
            let sent = values(report(&engine, .init(positions: [.leftStick: point]), at: time), volume.routing.target)
            XCTAssertEqual(sent.last ?? -1, point.magnitude, accuracy: 1e-9, "\(point)")
        }
        XCTAssertEqual(values(report(&engine, .neutral, at: 0.4), volume.routing.target).last ?? -1, 0, accuracy: 1e-9)
    }

    /// The full axis keeps its old rest in the middle (legacy unchanged).
    func testTheFullAxisStillRestsInTheMiddle() throws {
        let bend = layer(nil, minimum: 0, maximum: 1, target: .midiPitchBend(channel: 0))
        var engine = try connected([bend])
        _ = report(&engine, .init(positions: [.leftStick: .init(x: 0, y: 0.9)]), at: 0.1)
        XCTAssertEqual(values(report(&engine, .neutral, at: 0.2), bend.routing.target).last ?? -1, 0.5, accuracy: 1e-9)
    }

    /// Codex S1b: with a curve, the full axis rests at the curve's centre and a
    /// half-axis sweep still at its first endpoint.
    func testACurvedSweepReturnsToItsCurvesRest() throws {
        let full = ControllerLayer(name: "Full", color: .green, element: .leftStick,
            routing: .init(target: .midiCC(channel: 0, controller: 74), program: .continuous(minimum: 0.2, maximum: 0.9, directionDegrees: 90, curve: .easeIn)))
        let half = ControllerLayer(name: "Half", color: .blue, element: .rightStick,
            routing: .init(target: .midiCC(channel: 0, controller: 71), program: .continuous(minimum: 0.2, maximum: 0.9, directionDegrees: 90, curve: .easeOut, span: .halfAxis)))
        var engine = try connected([full, half])
        _ = report(&engine, .init(positions: [.leftStick: .init(x: 0, y: 0.9), .rightStick: .init(x: 0, y: 0.9)]), at: 0.1)
        let back = report(&engine, .neutral, at: 0.2)
        XCTAssertEqual(values(back, full.routing.target).last ?? -1, 0.2 + 0.7 * 0.25, accuracy: 1e-9, "easeIn of the centre")
        XCTAssertEqual(values(back, half.routing.target).last ?? -1, 0.2, accuracy: 1e-9, "the start, whatever the curve")
    }

    func testAHalfAxisOrRadialSweepNeedsAPositionalPartAndAPad() throws {
        for span in SpatialValueSpan.allCases {
            for element in [ControllerElement.r2, .cross] {
                let off = layer(span, element: element)
                XCTAssertThrowsError(try CompiledControllerLayout(.init(layers: [off]), source: .controller(0), sumEndpoint: nil, established: [])) {
                    XCTAssertEqual($0 as? ControllerLayoutError, .unsupportedTarget(assignmentID: off.id), "\(span) on \(element)")
                }
            }
            for element in [ControllerElement.rightStick, .touchpad, .tilt] {
                XCTAssertNoThrow(try CompiledControllerLayout(.init(layers: [layer(span, element: element)]), source: .controller(0), sumEndpoint: nil, established: []))
            }
            let midi = MIDIControlAssignment(name: "x", color: .green, address: .init(channel: 0, message: .controlChange(1)), mode: .continuous,
                                             routing: .init(target: .midiCC(channel: 0, controller: 74), program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear, span: span)))
            XCTAssertThrowsError(try CompiledMIDIControllerLayout(.init(name: "FCB", assignments: [midi]), sumEndpoint: nil)) {
                XCTAssertEqual($0 as? MIDIControllerLayoutError, .unsupportedTarget(assignmentID: midi.id))
            }
        }
    }
}
