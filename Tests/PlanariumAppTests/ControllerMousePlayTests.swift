import AppKit
import SwiftUI
import XCTest
import PlanariumApplication
import PlanariumControllerCore
@testable import Planarium

/// Owner 21.11.2026: played with the mouse, sticks and the tilt always went
/// right-down. Real mouse events on a mounted stick: the direction follows the
/// pointer relative to the stick's own centre.
@MainActor final class ControllerMousePlayTests: XCTestCase {
    func testADragOnAStickPointsWhereTheMouseIsInEveryDirection() throws {
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let stage = fixture.root.document.controllerStage
        let size = CGSize(width: 400, height: 300)
        let rect = CGRect(x: 200, y: 150, width: 60, height: 60)
        for element in [ControllerElement.leftStick, .tilt] {
            let view = ZStack(alignment: .topLeading) {
                ControllerHitArea(element: element, family: nil, rect: rect, playsWithMouse: true, editable: true, stage: stage,
                                  select: { _ in }, edit: { _ in }, openCard: { _ in },
                                  cardShown: .constant(false), card: { AnyView(EmptyView()) })
            }.frame(width: size.width, height: size.height, alignment: .topLeading)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: size.width, height: size.height),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host
            defer { window.close() }
            host.frame = .init(origin: .zero, size: size); window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            // (dx, dy) in points from the centre, screen-down positive; expected signs of x and y (up positive).
            for (dx, dy, sx, sy) in [(-20.0, -20.0, -1.0, 1.0), (20, -20, 1, 1), (-20, 20, -1, -1), (20, 20, 1, -1)] {
                func send(_ type: NSEvent.EventType, _ x: Double, _ y: Double) throws {
                    let location = CGPoint(x: x, y: size.height - y) // window coordinates are bottom-up
                    let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                    window.sendEvent(event)
                    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
                }
                try send(.leftMouseDown, rect.midX + dx / 2, rect.midY + dy / 2)
                try send(.leftMouseDragged, rect.midX + dx, rect.midY + dy)
                let point = try XCTUnwrap(stage.simulated.positions[element], "\(element) (\(dx), \(dy))")
                XCTAssertEqual(point.x.sign, sx < 0 ? .minus : .plus, "\(element) (\(dx), \(dy)) x \(point.x)")
                XCTAssertEqual(point.y.sign, sy < 0 ? .minus : .plus, "\(element) (\(dx), \(dy)) y \(point.y)")
                XCTAssertEqual(abs(point.x), 20.0 / 30, accuracy: 0.05, "\(element): two thirds of the radius")
                try send(.leftMouseUp, rect.midX + dx, rect.midY + dy)
                XCTAssertNil(stage.simulated.positions[element], "release returns to rest")
            }
        }
    }
}
