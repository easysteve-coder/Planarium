import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerCore

/// §13 Xbox: the family changes names, drawing and missing parts, never what
/// plays. A preset stays positional: A plays what Cross plays.
final class ControllerFamilyTests: XCTestCase {
    func testXboxNamesAndTheDualSenseNamesStayTheDefault() {
        let xbox: [ControllerElement: String] = [.cross: "A", .circle: "B", .square: "X", .triangle: "Y", .l1: "LB", .r1: "RB",
                                                 .l2: "LT", .r2: "RT", .create: "View", .options: "Menu", .home: "Xbox button"]
        for (element, name) in xbox { XCTAssertEqual(element.displayName(on: .xbox), name) }
        XCTAssertEqual(ControllerElement.dpadUp.displayName(on: .xbox), "D-pad up")
        for family in [nil, ControllerFamily.dualSense, .generic] {
            for element in ControllerElement.allCases { XCTAssertEqual(element.displayName(on: family), element.displayName) }
        }
    }

    func testAnXboxPadLacksTheTouchpadAndItsGesturesOnly() {
        let absent = ControllerElement.allCases.filter { !$0.isPresent(on: .xbox) }
        XCTAssertEqual(Set(absent), [.touchpad, .touchpadSecond, .touchpadButton, .touchpadSpread, .touchpadTwistLeft, .touchpadTwistRight,
                                     .swipeLeft, .swipeRight, .swipeUp, .swipeDown])
        XCTAssertTrue(ControllerElement.allCases.allSatisfy { $0.isPresent(on: .dualSense) && $0.isPresent(on: nil) && $0.isPresent(on: .generic) })
    }

    func testTheFamilyTravelsWithTheSessionAndPlayingStaysPositional() throws {
        let strip = UUID(), session = UUID()
        let layer = ControllerLayer(name: "Kick", color: .blue, element: .cross,
                                   routing: .init(target: .audioUnitNote(channel: 9, stripID: strip), program: .singleNote(note: 36, velocity: 100, transition: .retrigger)))
        var engine = ControllerEngine()
        _ = engine.install(try CompiledControllerLayout(.init(layers: [layer]), source: .controller(0), sumEndpoint: nil), at: 0)
        XCTAssertNil(engine.display.deviceFamily)
        _ = engine.apply(.connected(session: session, name: "Xbox Wireless Controller", family: .xbox))
        XCTAssertEqual(engine.display.deviceFamily, .xbox)
        XCTAssertEqual(engine.display.deviceName, "Xbox Wireless Controller")
        _ = engine.apply(.state(session: session, sequence: 1, time: 0, .neutral))
        let press = engine.apply(.state(session: session, sequence: 2, time: 0.1, .init(pressed: [.cross])))
        XCTAssertTrue(press.contains { if case let .noteOn(_, _, note) = $0 { return note.number == 36 }; return false }, "A plays what Cross plays")
        _ = engine.apply(.disconnected(session: session))
        XCTAssertNil(engine.display.deviceFamily)
        _ = engine.apply(.connected(session: UUID(), name: "Pad"))
        XCTAssertEqual(engine.display.deviceFamily, .dualSense, "an old caller without a family means the DualSense")
    }
}
