import AppKit
import SwiftUI
import XCTest
import PlanariumApplication
import PlanariumControllerCore
import PlanariumDomain
@testable import Planarium

/// Codex 21.11.2026 A: a layer added with the card's symbols scrolls into
/// view in the real, mounted card (reader around the card's own ScrollView).
@MainActor final class ControllerCardScrollTests: XCTestCase {
    func testANewCCLayerScrollsIntoTheVisibleCard() throws {
        NSApplication.shared.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage
        let notes = (0..<6).map { index in
            ControllerLayer(name: "Note \(index)", color: .orange, element: .square,
                            routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 60 + index, velocity: 100, transition: .retrigger)))
        }
        XCTAssertTrue(model.setControllerLayout(ControllerDocument(layers: notes)))
        stage.selection.openCard(.square)
        for height in [420.0, 520.0] {
            let host = NSHostingView(rootView: ControllerComponentCard(instrument: model, stage: stage, element: .square, display: nil))
            let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: 360, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host
            defer { window.close() }
            host.frame = .init(x: 0, y: 0, width: 360, height: height); window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            func elements(_ value: Any, depth: Int = 0) -> [NSObject] {
                guard depth < 40, let object = value as? NSObject else { return [] }
                let children = (object as? NSAccessibilityProtocol)?.accessibilityChildren()
                    ?? (object.responds(to: NSSelectorFromString("accessibilityChildren")) ? object.value(forKey: "accessibilityChildren") as? [Any] : nil) ?? []
                return [object] + children.flatMap { elements($0, depth: depth + 1) }
            }
            func label(_ object: NSObject) -> String? {
                (object as? NSAccessibilityProtocol)?.accessibilityLabel()
                    ?? (object.responds(to: NSSelectorFromString("accessibilityLabel")) ? object.value(forKey: "accessibilityLabel") as? String : nil)
            }
            let add = try XCTUnwrap(elements(window).first { label($0) == "Add: Controller (CC)" })
            let before = model.document.controller.layers.count
            XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("accessibilityPerformPress"), to: add, from: nil))
            XCTAssertEqual(model.document.controller.layers.count, before + 1)
            for _ in 0..<10 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            // The new layer is the last card: the real scroll view must show the end of its document.
            let scroll = try XCTUnwrap(host.allSubviews.compactMap { $0 as? NSScrollView }.first { ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height },
                                       "the card scrolls (more layers than fit)")
            let documentView = try XCTUnwrap(scroll.documentView)
            let total = documentView.frame.height, shown = scroll.contentView.documentVisibleRect
            let fromTop = documentView.isFlipped ? shown.minY : total - shown.maxY
            let toBottom = documentView.isFlipped ? total - shown.maxY : shown.minY
            XCTAssertGreaterThan(fromTop, 1, "height \(height): the card moved away from its top (shown \(shown), total \(total))")
            // Below the last card only the inspector's 8-point padding remains.
            XCTAssertLessThanOrEqual(toBottom, 9, "height \(height): the end of the card with the new layer is visible (shown \(shown), total \(total))")
            model.removeControllerAssignment(model.document.controller.layers.last!.id)
        }
    }
}

private extension NSView {
    var allSubviews: [NSView] { subviews + subviews.flatMap(\.allSubviews) }
}
