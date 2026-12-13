import XCTest
import SwiftUI
import AppKit
import PlanariumApplication
import PlanariumDomain
@testable import Planarium

/// Owner 18.11.2026: the editor mode is a toggle switch „Cells | Surfaces“ (one control,
/// lever to the active side), it never overlaps its neighbours, and the default play area reaches 5 m.
/// Images go to runs/feld-schalter.
@MainActor
final class SurfaceModeSwitchTests: XCTestCase {
    private var directory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".agent_handoff/runs/feld-schalter")
    }

    func testOneClickFlipsTheModeBothWaysAndTheSwitchFitsItsReservedWidth() throws {
        _ = NSApplication.shared
        let fixture = try MonitorRootFixture(surfaceEditor: true), editor = fixture.root.document.surfaceEditor
        defer { fixture.root.terminate {} }
        for labels in [true, false] {
            let host = NSHostingView(rootView: SurfaceModeButton(model: editor).environment(\.fieldToolbarLabels, labels))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.fittingSize.width, SurfaceModeButton.width(labels: labels), accuracy: 0.5, "labels \(labels)")
        }
        XCTAssertEqual(editor.mode, .surfaces)
        editor.setMode(.cells); XCTAssertEqual(editor.mode, .cells)
        editor.setMode(.surfaces); XCTAssertEqual(editor.mode, .surfaces)
    }

    func testToolbarGroupsNeverOverlapWideAndNarrowWithAndWithoutLabelsInBothModes() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let fixture = try MonitorRootFixture(surfaceEditor: true), owner = fixture.root.document
        InspectorLayoutProbe.enabled = true
        defer { InspectorLayoutProbe.enabled = false; fixture.root.terminate {} }
        for mode in [SurfaceEditorModel.Mode.surfaces, .cells] {
            owner.surfaceEditor.setMode(mode)
            for labels in [true, false] {
                for width in [1400, 980, 760] {
                    var view = CartesianScanFieldView(editor: owner.canvas, profile: nil, activeCellDisplay: SpatialActiveCellDisplayModel(),
                                                      spatialInstrument: owner, simulationBadge: AnyView(EmptyView()))
                    view.toolbarScenes = AnyView(SceneBarView(instrument: owner, compact: true))
                    view.toolbarLabels = .constant(labels)
                    let host = NSHostingView(rootView: AnyView(view.preferredColorScheme(.dark)))
                    host.appearance = NSAppearance(named: .darkAqua); host.wantsLayer = true
                    host.frame = .init(x: 0, y: 0, width: width, height: 700)
                    host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.15)); host.layoutSubtreeIfNeeded()
                    let name = "\(mode)-\(labels ? "labels" : "icons")-\(width)"
                    var groups: [(String, NSRect)] = []
                    collect(host, root: host, into: &groups)
                    XCTAssertTrue(groups.contains { $0.0.hasSuffix("display") } && groups.contains { $0.0.hasSuffix("scenes") }, "\(name): \(groups.map(\.0))")
                    for (index, (id, frame)) in groups.enumerated() {
                        XCTAssertLessThanOrEqual(frame.maxX, CGFloat(width) + 0.5, "\(name): \(id) inside the window")
                        for (other, otherFrame) in groups[(index + 1)...] {
                            XCTAssertFalse(frame.insetBy(dx: 0.5, dy: 0.5).intersects(otherFrame.insetBy(dx: 0.5, dy: 0.5)),
                                           "\(name): \(id) \(frame) overlaps \(other) \(otherFrame)")
                        }
                    }
                    let toolbar = NSRect(x: 0, y: 0, width: width, height: 260)
                    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: toolbar))
                    host.cacheDisplay(in: toolbar, to: bitmap)
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("\(name).png"))
                }
            }
        }
    }

    /// The detection modules stack in columns without row gaps; each wide and narrow.
    func testDetectionModulesInColumnsWideAndNarrow() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = NSApplication.shared
        let fixture = try MonitorRootFixture(), owner = fixture.root.document
        InspectorLayoutProbe.enabled = true
        defer { InspectorLayoutProbe.enabled = false; fixture.root.terminate {} }
        XCTAssertEqual(DetectionModuleColumns.columnCount(width: 1400, minimum: 190, modules: 6), 6)
        XCTAssertEqual(DetectionModuleColumns.columnCount(width: 820, minimum: 190, modules: 6), 4)
        XCTAssertEqual(DetectionModuleColumns.columnCount(width: 300, minimum: 150, modules: 6), 1)
        for width in [1400, 980, 760] {
            var view = CartesianScanFieldView(editor: owner.canvas, profile: nil, activeCellDisplay: SpatialActiveCellDisplayModel(),
                                              spatialInstrument: owner, simulationBadge: AnyView(EmptyView()))
            view.detectionInitiallyExpanded = true
            let host = NSHostingView(rootView: AnyView(view.preferredColorScheme(.dark)))
            host.appearance = NSAppearance(named: .darkAqua); host.wantsLayer = true
            host.frame = .init(x: 0, y: 0, width: width, height: 1100)
            host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.15)); host.layoutSubtreeIfNeeded()
            var modules: [String: NSRect] = [:]
            func walk(_ v: NSView) {
                if let id = v.identifier?.rawValue, id.hasPrefix("inspector.frame.detection.module."), !v.isHiddenOrHasHiddenAncestor {
                    modules[String(id.dropFirst("inspector.frame.detection.module.".count))] = v.convert(v.bounds, to: host)
                }
                v.subviews.forEach(walk)
            }
            walk(host)
            XCTAssertEqual(Set(modules.keys), ["Room", "Fit", "Beams", "Groups", "Time", "Cells"], "\(width)")
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("detection-\(width).png"))
        }
    }

    func testDefaultPlayAreaReachesFiveMetres() {
        XCTAssertEqual(SurfacePlayArea.standard, .sector(fromCm: 0, toCm: 500, fromDegrees: -90, toDegrees: 90))
        XCTAssertTrue(SurfaceSettings.standard.playArea.contains(ring: 450, tick: 180))
        XCTAssertFalse(SurfaceSettings.standard.playArea.contains(ring: 500, tick: 180))
    }

    /// Accessibility elements with an identifier and their frame in screen coordinates.
    /// Natural frames of the toolbar groups (layout probes), in the host's coordinates.
    private func collect(_ view: NSView, root: NSView, into found: inout [(String, NSRect)]) {
        if let id = view.identifier?.rawValue, id.hasPrefix("inspector.frame.field.group."), !view.isHiddenOrHasHiddenAncestor {
            found.append((String(id.dropFirst("inspector.frame.".count)), view.convert(view.bounds, to: root)))
        }
        for child in view.subviews { collect(child, root: root, into: &found) }
    }
}
