import AppKit
import SwiftUI
import XCTest
import PlanariumApplication
import PlanariumControllerCore
import PlanariumDomain
@testable import Planarium

/// Owner 21.11.2026: "kapiere die Logik mit den Sektoren nicht" — the zones of a
/// stick are picked on an enlarged surface by clicking a sector.
@MainActor final class StickZoneEditorTests: XCTestCase {
    private let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".agent_handoff/runs/controller-stage")

    func testPickingASectorPlacesAndASecondClickMakesItWholeAgain() {
        XCTAssertEqual(StickZoneEditing.picking(.whole, sector: 2, count: 4), .sector(index: 2, count: 4))
        XCTAssertEqual(StickZoneEditing.picking(.sector(index: 2, count: 4), sector: 2, count: 4), .whole)
        XCTAssertEqual(StickZoneEditing.picking(.sector(index: 2, count: 4), sector: 3, count: 8), .sector(index: 3, count: 8))
        XCTAssertEqual(StickZoneEditing.picking(.sector(index: 1, count: 2), sector: 0, count: 1), .whole, "the undivided surface is whole")
        let layers = [ControllerLayer(name: "A", color: .orange, element: .leftStick, zone: .sector(index: 1, count: 8),
                                      routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 90, transition: .legato)))]
        XCTAssertEqual(StickZoneEditing.initialCount(of: layers), 8)
        XCTAssertEqual(StickZoneEditing.initialCount(of: []), 4)
        let whole = ControllerLayer(name: "W", color: .green, element: .leftStick,
                                    routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 62, velocity: 90, transition: .legato)))
        XCTAssertEqual(StickZoneEditing.layers(in: 1, of: 8, layers + [whole]).map(\.name), ["W", "A"], "whole inside, sector outside")
        XCTAssertEqual(StickZoneEditing.layers(in: 2, of: 8, layers + [whole]).map(\.name), ["W"])
        // Codex S3 A: a layer on another division stays visible as a rim.
        XCTAssertEqual(StickZoneEditing.otherDivisions(layers + [whole], shown: 4).map(\.name), ["A"])
        XCTAssertEqual(StickZoneEditing.otherDivisions(layers + [whole], shown: 8).map(\.name), [])
    }

    /// The surface picks a sector by the player's own rule: a click lands in the
    /// sector the stick would play there (up = sector 1, clockwise).
    func testASurfacePointLandsInThePlayersSector() throws {
        let size = CGSize(width: 200, height: 200)
        func sector(_ x: CGFloat, _ y: CGFloat, _ count: Int) throws -> Int {
            ControllerZone.sector(at: try XCTUnwrap(StickZoneEditing.position(of: CGPoint(x: x, y: y), in: size)), count: count)
        }
        XCTAssertEqual(try sector(100, 20, 4), 0, "up")
        XCTAssertEqual(try sector(180, 100, 4), 1, "right")
        XCTAssertEqual(try sector(100, 180, 4), 2, "down")
        XCTAssertEqual(try sector(20, 100, 4), 3, "left")
        XCTAssertEqual(try sector(160, 40, 8), 1, "up-right of eight")
        XCTAssertNil(StickZoneEditing.position(of: CGPoint(x: 2, y: 2), in: size), "outside the circle")
    }

    /// A real click on the mounted surface moves the chosen layer to that sector;
    /// a second click on it makes it whole again.
    func testAClickOnTheMountedSurfacePlacesTheLayer() throws {
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document
        let layer = ControllerLayer(name: "Lead", color: .blue, element: .leftStick,
                                    routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 90, transition: .legato)))
        XCTAssertTrue(model.setControllerLayout(ControllerDocument(layers: [layer])))
        let side: CGFloat = 300
        let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: side, height: side), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        // (dx, dy) from the centre in radii, screen-down positive.
        for (dx, dy, expected) in [(0.7, 0.0, ControllerZone.sector(index: 1, count: 4)), (0.7, 0.0, .whole), (0.0, 0.7, .sector(index: 2, count: 4))] {
            let current = model.document.controller.layers[0]
            let host = NSHostingView(rootView: StickZonePicker(instrument: model, layers: [current], count: 4, chosen: current,
                                                               element: .leftStick, side: side))
            window.contentView = host
            host.frame = .init(x: 0, y: 0, width: side, height: side); window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            let point = CGPoint(x: side / 2 + CGFloat(dx) * side / 2, y: side / 2 - CGFloat(dy) * side / 2) // window y is up
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                window.sendEvent(event)
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            XCTAssertEqual(model.document.controller.layers[0].zone, expected, "click at (\(dx), \(dy))")
        }
    }

    /// Codex S3 C: one editor at a time, and a new preset closes the surface.
    func testCardAndSurfaceExcludeEachOtherAndAPresetClosesTheSurface() throws {
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, selection = model.controllerStage.selection
        selection.openZones(.leftStick)
        selection.openCard(.leftStick)
        XCTAssertEqual([selection.card, selection.zoneEditor], [.leftStick, nil])
        selection.openZones(.leftStick)
        XCTAssertEqual([selection.card, selection.zoneEditor], [nil, .leftStick])
        selection.select(.cross)
        XCTAssertNil(selection.zoneEditor, "another part closes the surface")
        // Codex S3 C rest: choosing a layer of another part, or a chosen layer
        // moving to another part, closes the surface as well.
        selection.openZones(.leftStick)
        selection.selectLayer(UUID(), on: .rightStick)
        XCTAssertNil(selection.zoneEditor, "a layer on another part closes the surface")
        let moving = ControllerLayer(name: "M", color: .blue, element: .leftStick,
                                     routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 90, transition: .legato)))
        selection.selectLayer(moving.id, on: .leftStick)
        selection.openZones(.leftStick)
        var moved = moving; moved.element = .rightStick
        selection.follow([moved])
        XCTAssertNil(selection.zoneEditor, "the chosen layer moved to another part")
        selection.openZones(.rightStick)
        selection.follow([moved])
        XCTAssertEqual(selection.zoneEditor, .rightStick, "same part: the surface stays")
        try model.applyPresetDocument(model.document)
        XCTAssertNil(selection.zoneEditor, "a preset replacement closes the surface")
        selection.openZones(.cross)
        XCTAssertNil(selection.zoneEditor, "a button has no surface")
    }

    func testTheSurfaceWideAndNarrow() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage
        func note(_ name: String, _ color: SpatialLayerColor, _ zone: ControllerZone) -> ControllerLayer {
            ControllerLayer(name: name, color: color, element: .rightStick, zone: zone,
                            routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 90, transition: .legato)))
        }
        XCTAssertTrue(model.setControllerLayout(ControllerDocument(layers: [
            note("Up", .orange, .sector(index: 0, count: 4)), note("Right", .blue, .sector(index: 1, count: 4)),
            note("Pad", .green, .whole), note("Down", .purple, .sector(index: 2, count: 4)),
            note("Fine", SpatialLayerColor.palette[1], .sector(index: 5, count: 8))])))
        for (width, height) in [(520, 560), (330, 480)] {
            let host = NSHostingView(rootView: StickZoneEditor(instrument: model, stage: stage, element: .rightStick, display: nil)
                .preferredColorScheme(.dark).background(StageTheme.workspace))
            host.appearance = NSAppearance(named: .darkAqua); host.wantsLayer = true
            host.frame = .init(x: 0, y: 0, width: width, height: height)
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("zones-\(width).png"))
        }
    }

    // MARK: Rings (format 15, owner 22.11.2026: "Winkel UND Abstand wie beim Scanner")

    func testRingsDivideThePlayableDistanceAndEveryFieldIsReachableFromRest() throws {
        let feel = ControllerDocument()   // enter 0.4, release 0.3
        XCTAssertEqual(StickZoneEditing.ringBounds(2, element: .leftStick, feel: feel), [0.4, 0.7, 1])
        XCTAssertEqual(StickZoneEditing.ringBounds(3, element: .leftStick, feel: feel), [0.4, 0.6, 0.8, 1])
        XCTAssertEqual(StickZoneEditing.ringBounds(4, element: .leftStick, feel: feel), [0.4, 0.55, 0.7, 0.85, 1])
        XCTAssertEqual(StickZoneEditing.ringBounds(3, element: .touchpad, feel: feel), [0, 0.333, 0.667, 1], "the touchpad plays from the touch")
        var tight = feel; tight.enterRadius = 0.85; tight.exitRadius = 0.8
        XCTAssertNil(StickZoneEditing.ringBounds(2, element: .leftStick, feel: tight), "rings under 0.1 are not offered")
        // Every generated field compiles and opens when pushed from rest.
        for rings in StickZoneEditing.ringCounts {
            let bounds = try XCTUnwrap(StickZoneEditing.ringBounds(rings, element: .leftStick, feel: feel))
            for ring in 0..<rings {
                let zone = StickZoneEditing.picking(.whole, sector: 0, count: 8, ring: ring, bounds: bounds)
                XCTAssertTrue(zone.isValid, "\(zone)")
                XCTAssertEqual(StickZoneEditing.reach(of: zone, element: .leftStick, feel: feel), .full, "\(zone)")
            }
        }
        let twoRings = [ControllerLayer(name: "F", color: .green, element: .leftStick, zone: .segment(index: 0, count: 8, inner: 0.7, outer: 1),
                                        routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 90, transition: .legato)))]
        XCTAssertEqual(StickZoneEditing.initialRings(of: twoRings, element: .leftStick, feel: feel), 2, "the fewest rings that hold the field")
        XCTAssertEqual(StickZoneEditing.initialRings(of: [], element: .leftStick, feel: feel), 1)
        XCTAssertEqual(StickZoneEditing.ring(of: 0.2, bounds: [0.4, 0.7, 1]), nil, "the dead centre")
        XCTAssertEqual(StickZoneEditing.ring(of: 0.4, bounds: [0.4, 0.7, 1]), 0)
        XCTAssertEqual(StickZoneEditing.ring(of: 1, bounds: [0.4, 0.7, 1]), 1)
        // A later feel change: fields are marked, never moved.
        var later = feel; later.enterRadius = 0.75; later.exitRadius = 0.72
        XCTAssertEqual(StickZoneEditing.reach(of: .segment(index: 0, count: 8, inner: 0.4, outer: 0.7), element: .leftStick, feel: later), .unreachable)
        XCTAssertEqual(StickZoneEditing.reach(of: .segment(index: 0, count: 8, inner: 0.7, outer: 1), element: .leftStick, feel: later), .full,
                       "across the entry radius: reachable from rest")
        var wide = feel; wide.enterRadius = 0.75; wide.exitRadius = 0.5
        XCTAssertEqual(StickZoneEditing.reach(of: .segment(index: 0, count: 8, inner: 0.4, outer: 0.7), element: .leftStick, feel: wide), .onlyReturning)
        XCTAssertEqual(StickZoneEditing.reach(of: .segment(index: 0, count: 8, inner: 0, outer: 0.2), element: .touchpad, feel: wide), .full, "the touchpad has no dead zone")
        XCTAssertEqual(StickZoneEditing.picking(.segment(index: 2, count: 8, inner: 0.4, outer: 0.7), sector: 2, count: 8, ring: 0, bounds: [0.4, 0.7, 1]),
                       .whole, "a second click on its field makes it whole again")
    }

    /// Real clicks on the mounted surface with two rings: inner and outer field
    /// of a sector, nothing in the dead centre.
    func testAClickWithRingsPlacesTheLayerOnAField() throws {
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document
        let layer = ControllerLayer(name: "Lead", color: .blue, element: .leftStick,
                                    routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 90, transition: .legato)))
        XCTAssertTrue(model.setControllerLayout(ControllerDocument(layers: [layer])))
        let side: CGFloat = 300
        let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: side, height: side), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let bounds = [0.4, 0.7, 1.0]
        for (dx, dy, expected) in [(0.0, -0.5, ControllerZone.segment(index: 0, count: 8, inner: 0.4, outer: 0.7)),
                                   (0.0, -0.9, .segment(index: 0, count: 8, inner: 0.7, outer: 1)),
                                   (0.1, 0.1, .segment(index: 0, count: 8, inner: 0.7, outer: 1)),
                                   (0.85, 0.0, .segment(index: 2, count: 8, inner: 0.7, outer: 1))] {
            let current = model.document.controller.layers[0]
            let host = NSHostingView(rootView: StickZonePicker(instrument: model, layers: [current], count: 8, chosen: current,
                                                               element: .leftStick, side: side, bounds: bounds))
            window.contentView = host
            host.frame = .init(x: 0, y: 0, width: side, height: side); window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            let point = CGPoint(x: side / 2 + CGFloat(dx) * side / 2, y: side / 2 - CGFloat(dy) * side / 2)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                window.sendEvent(event)
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            XCTAssertEqual(model.document.controller.layers[0].zone, expected, "click at (\(dx), \(dy))")
        }
    }

    /// 8 notes on two rings plus volume by distance, wide and narrow.
    func testTheSurfaceWithRingsWideAndNarrow() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage
        var layers: [ControllerLayer] = []
        for index in 0..<8 {
            let ring = index % 2 == 0 ? (0.4, 0.7) : (0.7, 1.0)
            layers.append(ControllerLayer(name: "N\(index + 1)", color: SpatialLayerColor.palette[index % 12], element: .rightStick,
                zone: .segment(index: index, count: 8, inner: ring.0, outer: ring.1),
                routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 60 + index, velocity: 90, transition: .legato))))
        }
        layers.append(ControllerLayer(name: "Volume", color: .orange, element: .rightStick,
            routing: .init(target: .midiCC(channel: 0, controller: 11), program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear, span: .radial))))
        XCTAssertTrue(model.setControllerLayout(ControllerDocument(layers: layers)))
        for (width, height) in [(520, 600), (330, 520)] {
            let host = NSHostingView(rootView: StickZoneEditor(instrument: model, stage: stage, element: .rightStick, display: nil)
                .preferredColorScheme(.dark).background(StageTheme.workspace))
            host.appearance = NSAppearance(named: .darkAqua); host.wantsLayer = true
            host.frame = .init(x: 0, y: 0, width: width, height: height)
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("zones-rings-\(width).png"))
        }
    }

    // MARK: Drawn areas (format 17, owner 21.11.2026 "Flächen selbst zeichnen")

    func testADraftAddsMovesAndRemovesCornersAndOnlyAValidOneApplies() {
        var draft = StickZoneEditing.RegionDraft()
        XCTAssertEqual(draft.problem, "Click at least three corners")
        draft.add(.init(x: 0.2, y: 0.2)); draft.add(.init(x: 0.8, y: 0.2))
        draft.add(.init(x: 0.82, y: 0.21))
        XCTAssertEqual(draft.points.count, 2, "a click beside a corner adds none")
        draft.add(.init(x: 0.5004, y: 0.7))
        XCTAssertEqual(draft.points.last, .init(x: 0.5, y: 0.7), "whole thousandths")
        XCTAssertNotNil(draft.zone); XCTAssertNil(draft.problem)
        draft.move(1, to: .init(x: 0.2, y: 0.9))
        draft.add(.init(x: 0.5, y: 0.1))
        // (0.2,0.2) (0.2,0.9) (0.5,0.7) (0.5,0.1): the last edge crosses the first? No, but it folds back over the start column.
        draft.points = [.init(x: 0.2, y: 0.2), .init(x: 0.6, y: 0.6), .init(x: 0.6, y: 0.2), .init(x: 0.2, y: 0.6)]
        XCTAssertNil(draft.zone, "crossing")
        XCTAssertNotNil(draft.problem)
        draft.removeLast()
        XCTAssertNotNil(draft.zone)
        XCTAssertEqual(StickZoneEditing.RegionDraft.snapped(.init(x: 1.4, y: -0.3)), .init(x: 1, y: -0.3), "inside the stick square")
        // Applying: never to a gone, locked or moved layer.
        let layer = ControllerLayer(name: "A", color: .blue, element: .leftStick,
                                    routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 90, transition: .legato)))
        XCTAssertEqual(StickZoneEditing.applying(draft, to: layer.id, element: .leftStick, base: .whole, in: [layer])?.zone, draft.zone)
        XCTAssertNil(StickZoneEditing.applying(draft, to: layer.id, element: .leftStick, base: .whole, in: []), "deleted meanwhile")
        var locked = layer; locked.isLocked = true
        XCTAssertNil(StickZoneEditing.applying(draft, to: layer.id, element: .leftStick, base: .whole, in: [locked]))
        var moved = layer; moved.element = .rightStick
        XCTAssertNil(StickZoneEditing.applying(draft, to: layer.id, element: .leftStick, base: .whole, in: [moved]))
        XCTAssertNil(StickZoneEditing.applying(.init(points: [.init(x: 0, y: 0)]), to: layer.id, element: .leftStick, base: .whole, in: [layer]))
        var edited = layer; edited.zone = .sector(index: 1, count: 4)
        XCTAssertNil(StickZoneEditing.applying(draft, to: layer.id, element: .leftStick, base: .whole, in: [edited]), "the zone was changed elsewhere meanwhile")
        // Codex R3 C: the live dot shows the projected point the player evaluates.
        let bounds = CGRect(x: 0, y: 0, width: 204, height: 204)
        let corner = StickLiveDot.DotView.location(of: .init(x: 1, y: 1), in: bounds)
        XCTAssertEqual(corner.x, 102 + 100 / 2.0.squareRoot(), accuracy: 0.001); XCTAssertEqual(corner.y, 102 + 100 / 2.0.squareRoot(), accuracy: 0.001)
        let inner = StickLiveDot.DotView.location(of: .init(x: 0.5, y: -0.25), in: bounds)
        XCTAssertEqual(inner.x, 152, accuracy: 0.001); XCTAssertEqual(inner.y, 77, accuracy: 0.001)
    }

    /// Real clicks on the mounted drawing surface add corners, a real drag moves
    /// one; the document is untouched until the area is applied as one change.
    func testRealClicksDrawAndADragMovesACornerThenOneUndoRemovesTheArea() throws {
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document
        let layer = ControllerLayer(name: "Lead", color: .blue, element: .leftStick,
                                    routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 90, transition: .legato)))
        XCTAssertTrue(model.setControllerLayout(ControllerDocument(layers: [layer])))
        final class Box { var draft = StickZoneEditing.RegionDraft() }
        let box = Box()
        let side: CGFloat = 300
        let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: side, height: side), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: StickRegionDrawPad(draft: Binding(get: { box.draft }, set: { box.draft = $0 }), layers: [layer], count: 4,
                                                              bounds: [], element: .leftStick, feel: model.document.controller, side: side))
        window.contentView = host
        host.frame = .init(x: 0, y: 0, width: side, height: side); window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: side / 2 + CGFloat(x) * side / 2, y: side / 2 + CGFloat(y) * side / 2) }
        func send(_ type: NSEvent.EventType, _ point: CGPoint) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        for (x, y) in [(0.2, 0.2), (0.8, 0.2), (0.5, 0.8)] {
            try send(.leftMouseDown, at(x, y)); try send(.leftMouseUp, at(x, y))
        }
        XCTAssertEqual(box.draft.points.count, 3)
        XCTAssertEqual(box.draft.points[1].x, 0.8, accuracy: 0.01)
        XCTAssertEqual(model.document.controller.layers[0].zone, .whole, "nothing reaches the document while drawing")
        // Drag the third corner from (0.5, 0.8) to (0.5, 0.6).
        try send(.leftMouseDown, at(0.5, 0.8)); try send(.leftMouseDragged, at(0.5, 0.7)); try send(.leftMouseDragged, at(0.5, 0.6))
        try send(.leftMouseUp, at(0.5, 0.6))
        XCTAssertEqual(box.draft.points.count, 3, "a drag adds no corner")
        XCTAssertEqual(box.draft.points[2].y, 0.6, accuracy: 0.01)
        let next = try XCTUnwrap(StickZoneEditing.applying(box.draft, to: layer.id, element: .leftStick, base: .whole, in: model.document.controller.layers))
        model.updateControllerAssignment(next)
        XCTAssertEqual(model.document.controller.layers[0].zone, box.draft.zone)
        XCTAssertTrue(model.undo())
        XCTAssertEqual(model.document.controller.layers[0].zone, .whole, "one change, one undo")
    }

    func testDrawnAreasAndADraftWideAndNarrow() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage
        let ell: [ControllerPoint] = [.init(x: 0.2, y: 0.2), .init(x: 1, y: 0.2), .init(x: 1, y: 0.45), .init(x: 0.45, y: 0.45), .init(x: 0.45, y: 1), .init(x: 0.2, y: 1)]
        let lower: [ControllerPoint] = [.init(x: -0.8, y: -0.3), .init(x: -0.2, y: -0.3), .init(x: -0.5, y: -0.9)]
        func note(_ name: String, _ color: SpatialLayerColor, _ zone: ControllerZone) -> ControllerLayer {
            ControllerLayer(name: name, color: color, element: .rightStick, zone: zone,
                            routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 90, transition: .legato)))
        }
        XCTAssertTrue(model.setControllerLayout(ControllerDocument(layers: [
            note("Ell", .orange, .region(points: ell)), note("Low", .blue, .region(points: lower)), note("Pad", .green, .whole)])))
        let layers = model.document.controller.layers
        for (width, height) in [(520, 560), (330, 480)] {
            let host = NSHostingView(rootView: StickZoneEditor(instrument: model, stage: stage, element: .rightStick, display: nil)
                .preferredColorScheme(.dark).background(StageTheme.workspace))
            host.appearance = NSAppearance(named: .darkAqua); host.wantsLayer = true
            host.frame = .init(x: 0, y: 0, width: width, height: height)
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("areas-\(width).png"))
        }
        let draft = StickZoneEditing.RegionDraft(points: [.init(x: -0.6, y: 0.3), .init(x: -0.1, y: 0.6), .init(x: -0.3, y: 0.9)])
        for side in [360, 240] {
            let host = NSHostingView(rootView: StickRegionDrawPad(draft: .constant(draft), layers: layers, count: 4, bounds: [], element: .rightStick,
                                                                  feel: model.document.controller, side: CGFloat(side))
                .preferredColorScheme(.dark).background(StageTheme.workspace))
            host.appearance = NSAppearance(named: .darkAqua); host.wantsLayer = true
            host.frame = .init(x: 0, y: 0, width: side, height: side)
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("area-draft-\(side).png"))
        }
    }

    /// Codex R3 B: while a drawing is open the layer choice is locked and the
    /// drawing names its layer; choosing B cannot redirect a drawing for A.
    func testAnOpenDrawingLocksTheLayerChoiceAndNamesItsLayer() throws {
        NSApplication.shared.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage
        func layer(_ name: String) -> ControllerLayer {
            ControllerLayer(name: name, color: .blue, element: .leftStick,
                            routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 90, transition: .legato)))
        }
        XCTAssertTrue(model.setControllerLayout(ControllerDocument(layers: [layer("Alpha"), layer("Beta")])))
        let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: 520, height: 560), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: StickZoneEditor(instrument: model, stage: stage, element: .leftStick, display: nil))
        window.contentView = host; host.frame = .init(x: 0, y: 0, width: 520, height: 560); window.orderFrontRegardless()
        func pump() { for _ in 0..<10 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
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
        func texts() -> [String] {
            elements(window).flatMap { element -> [String] in
                let value = element.responds(to: NSSelectorFromString("accessibilityValue")) ? element.value(forKey: "accessibilityValue") as? String : nil
                return [label(element), value].compactMap { $0 }
            }
        }
        pump()
        let draw = try XCTUnwrap(elements(window).first { label($0) == "Draw area" }, "\(texts())")
        XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("accessibilityPerformPress"), to: draw, from: nil)); pump()
        XCTAssertTrue(texts().contains { $0.hasPrefix("for Alpha") }, "the drawing names its layer: \(texts())")
        let beta = try XCTUnwrap(elements(window).first { label($0) == "Beta" })
        let enabled = (beta as? NSAccessibilityProtocol)?.isAccessibilityEnabled()
            ?? (beta.responds(to: NSSelectorFromString("isAccessibilityEnabled")) ? beta.value(forKey: "accessibilityEnabled") as? Bool : nil)
            ?? beta.accessibilityAttributeValue(.enabled) as? Bool
        XCTAssertEqual(enabled, false, "the choice is locked while drawing")
        _ = NSApp.sendAction(NSSelectorFromString("accessibilityPerformPress"), to: beta, from: nil); pump()
        XCTAssertTrue(texts().contains { $0.hasPrefix("for Alpha") }, "choosing Beta does not redirect the drawing: \(texts())")
        XCTAssertFalse(texts().contains { $0.hasPrefix("for Beta") })
    }
}
