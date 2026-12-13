import XCTest
import SwiftUI
import AppKit
import PlanariumApplication
import PlanariumKit
@testable import Planarium

/// Owner 22.11.2026: the field toolbar is split into themed sections (Draw, View, Display) that fold
/// to their header; mode switch and audition stay single controls. Images go to runs/werkzeug-bereiche.
@MainActor
final class FieldToolbarSectionTests: XCTestCase {
    private var directory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".agent_handoff/runs/werkzeug-bereiche")
    }

    /// Stands in for the workspace preferences: a published fold state the field view re-reads.
    private final class Box: ObservableObject { @Published var names: Set<String> = [] }
    private struct Mounted: View {
        @ObservedObject var box: Box
        let make: (Binding<Set<String>>) -> CartesianScanFieldView
        var body: some View { make(Binding(get: { box.names }, set: { box.names = $0 })).padding(8).background(StageTheme.workspace).preferredColorScheme(.dark) }
    }

    private func host(_ owner: SpatialInstrumentRuntimeModel, box: Box, labels: Bool, width: CGFloat) -> NSHostingView<AnyView> {
        let cells = SpatialActiveCellDisplayModel()
        let host = NSHostingView(rootView: AnyView(Mounted(box: box) { collapsed in
            var view = CartesianScanFieldView(editor: owner.canvas, profile: nil, activeCellDisplay: cells,
                                              spatialInstrument: owner, simulationBadge: AnyView(EmptyView()))
            view.toolbarScenes = AnyView(SceneBarView(instrument: owner, compact: true))
            view.toolbarLabels = .constant(labels)
            view.toolbarCollapsed = collapsed
            return view
        }))
        host.appearance = NSAppearance(named: .darkAqua); host.wantsLayer = true
        host.frame = .init(x: 0, y: 0, width: width, height: 700)
        settle(host)
        return host
    }

    private func settle(_ host: NSView) {
        host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.15)); host.layoutSubtreeIfNeeded()
    }

    /// Every section's natural width fits its reserved width closely, folded and unfolded, in both editors.
    func testReservedWidthsFitEverySectionFoldedAndUnfolded() throws {
        _ = NSApplication.shared
        let fixture = try MonitorRootFixture(surfaceEditor: true), owner = fixture.root.document
        InspectorLayoutProbe.enabled = true
        defer { InspectorLayoutProbe.enabled = false; fixture.root.terminate {} }
        for mode in [SurfaceEditorModel.Mode.surfaces, .cells] {
            owner.surfaceEditor.setMode(mode)
            for labels in [true, false] {
                for folded in [false, true] {
                    let box = Box()
                    if folded { box.names = Set(FieldToolbarLayout.collapsible.map(\.name)) }
                    let host = host(owner, box: box, labels: labels, width: 1800)
                    var groups: [(String, NSRect)] = []
                    collect(host, into: &groups)
                    let collapsed = FieldToolbarLayout.collapsed(box.names)
                    for group in FieldToolbarLayout.Group.allCases where group != .summary && group != .scenes && group != .deviceFields {
                        let name = "\(mode)-\(labels ? "labels" : "icons")-\(folded ? "folded" : "open")-\(group.name)"
                        let frame = try XCTUnwrap(groups.first { $0.0 == "field.group.\(group)" }?.1, name)
                        let reserved = FieldToolbarLayout.width(group, labels: labels, surfaces: mode == .surfaces, collapsed: collapsed)
                        print("WIDTH \(name) natural \(frame.width) reserved \(reserved) height \(frame.height)")
                        XCTAssertLessThanOrEqual(frame.width, reserved + 0.5, name)
                        XCTAssertGreaterThanOrEqual(frame.width, reserved - 12, "\(name): reserved width wastes space")
                    }
                }
            }
        }
    }

    /// A click on a section header folds it (its tools leave the toolbar) and a second click brings it back;
    /// folding never changes the selected tool. Images open/folded, wide and narrow.
    func testHeaderFoldsAndUnfoldsItsSectionAndKeepsTheTool() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSApplication.shared.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        let fixture = try MonitorRootFixture(surfaceEditor: true), owner = fixture.root.document
        defer { fixture.root.terminate {} }
        owner.surfaceEditor.setMode(.surfaces)
        owner.surfaceEditor.select(tool: .rectangle)
        for width in [1400, 760] as [CGFloat] {
            let box = Box()
            let host = host(owner, box: box, labels: false, width: width)
            let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: width, height: 700),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host; window.orderFrontRegardless()
            defer { window.close() }
            settle(host)
            func has(_ title: String) -> Bool { elements(window).contains { label($0) == title } }
            func press(_ title: String) throws {
                let element = try XCTUnwrap(elements(window).first { label($0) == title }, title)
                XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("accessibilityPerformPress"), to: element, from: nil), title)
                settle(host)
            }
            XCTAssertTrue(has("Rectangle (R)")); XCTAssertTrue(has("Hand (H)")); XCTAssertTrue(has("Merge zones"))
            let open = try snapshot(host, "open-\(Int(width))")
            for section in ["Draw", "View", "Display"] { try press(section) }
            XCTAssertEqual(box.names, ["draw", "view", "display"])
            XCTAssertFalse(has("Rectangle (R)"), "folded Draw hides its tools")
            XCTAssertFalse(has("Hand (H)"), "folded View hides its tools")
            XCTAssertFalse(has("Merge zones"), "folded Display hides its toggles")
            XCTAssertTrue(has("Editor mode"), "the mode switch is no section")
            XCTAssertTrue(has("Audition (P)"), "audition is no section")
            XCTAssertEqual(owner.surfaceEditor.tool, .rectangle, "folding keeps the tool")
            let folded = try snapshot(host, "folded-\(Int(width))")
            XCTAssertNotEqual(open, folded, "the folded image must show the fold (\(Int(width)))")
            try press("Draw")
            XCTAssertEqual(box.names, ["view", "display"])
            XCTAssertTrue(has("Rectangle (R)"))
            XCTAssertFalse(has("Hand (H)"))
        }
    }

    /// Codex 093d0f7 P2: in Both the scanner field can be ~200 pt wide. A section that cannot open there stays
    /// folded (even if the owner never folded it) and its header shows the tools in a panel; every group stays
    /// inside the field, without overlap.
    func testNarrowFieldKeepsEveryGroupInsideAndOpensWideSectionsInAPanel() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSApplication.shared.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        let fixture = try MonitorRootFixture(surfaceEditor: true), owner = fixture.root.document
        InspectorLayoutProbe.enabled = true
        defer { InspectorLayoutProbe.enabled = false; fixture.root.terminate {} }
        for mode in [SurfaceEditorModel.Mode.surfaces, .cells] {
            owner.surfaceEditor.setMode(mode)
            for labels in [true, false] {
                for width in [200, 300] as [CGFloat] {
                    let name = "\(mode)-\(labels ? "labels" : "icons")-\(Int(width))"
                    let box = Box()
                    let host = host(owner, box: box, labels: labels, width: width)
                    let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: width, height: 700),
                                          styleMask: [.borderless], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false; window.contentView = host; window.orderFrontRegardless()
                    defer { window.close() }
                    settle(host)
                    var groups: [(String, NSRect)] = []
                    collectFrames(host, root: host, into: &groups)
                    XCTAssertTrue(groups.contains { $0.0.hasSuffix(".draw") }, name)
                    for (index, (id, frame)) in groups.enumerated() {
                        XCTAssertGreaterThanOrEqual(frame.minX, -0.5, "\(name): \(id)")
                        XCTAssertLessThanOrEqual(frame.maxX, width - 8 + 0.5, "\(name): \(id) inside the field")
                        for (other, otherFrame) in groups[(index + 1)...] {
                            XCTAssertFalse(frame.insetBy(dx: 0.5, dy: 0.5).intersects(otherFrame.insetBy(dx: 0.5, dy: 0.5)), "\(name): \(id) / \(other)")
                        }
                    }
                    let overflow = FieldToolbarLayout.overflowing(width: width - 16, labels: labels, surfaces: mode == .surfaces)
                    let drawTool = mode == .surfaces ? "Rectangle (R)" : "Paint (B)"
                    func has(_ title: String) -> Bool { elements(window).contains { label($0) == title } }
                    if width == 200 { XCTAssertTrue(overflow.isSuperset(of: [.draw, .view]), name) }
                    guard overflow.contains(.draw) else {
                        XCTAssertTrue(has(drawTool), "\(name): Draw fits and opens in place"); continue
                    }
                    XCTAssertFalse(has(drawTool), "\(name): Draw does not open inside a field this narrow")
                    if width == 200 { try snapshot(host, "narrow-\(name)", height: 220) }
                    let header = try XCTUnwrap(elements(window).first { label($0) == "Draw" }, name)
                    XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("accessibilityPerformPress"), to: header, from: nil), name)
                    settle(host)
                    XCTAssertEqual(box.names, [], "\(name): a panel opens, the stored fold stays")
                    let panel = NSApp.windows.filter { $0 !== window && $0.isVisible }.flatMap { elements($0) }
                    XCTAssertTrue(panel.contains { label($0) == drawTool }, "\(name): the panel holds the draw tools")
                    let tool = try XCTUnwrap(panel.first { label($0) == drawTool })
                    XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("accessibilityPerformPress"), to: tool, from: nil), name)
                    settle(host)
                    if mode == .surfaces { XCTAssertEqual(owner.surfaceEditor.tool, .rectangle, name) }
                    else { XCTAssertEqual(owner.canvas.presentation.tool, .paint, name); owner.canvas.select(tool: .select) }
                    NSApp.windows.filter { $0 !== window && $0.isVisible && $0.className.contains("Popover") }.forEach { $0.close() }
                    settle(host)
                }
            }
        }
    }

    /// The real Both layout: the measurement pane with scanner and controller side by side at the smallest
    /// field region. Every toolbar group stays inside the scanner field.
    func testBothLayoutKeepsTheToolbarInsideTheScannerField() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try MonitorRootFixture(surfaceEditor: true), layout = try LayoutWorkspaceFixture(fixture: fixture)
        let previous = UserDefaults.standard.object(forKey: "planarium.stageSource")
        UserDefaults.standard.set(StageSourceChoice.both.rawValue, forKey: "planarium.stageSource")
        InspectorLayoutProbe.enabled = true
        defer {
            InspectorLayoutProbe.enabled = false
            if let previous { UserDefaults.standard.set(previous, forKey: "planarium.stageSource") }
            else { UserDefaults.standard.removeObject(forKey: "planarium.stageSource") }
            layout.cleanDefaults(); fixture.root.display.stop(); fixture.root.terminate {}
        }
        let owner = fixture.root.document
        for mode in [SurfaceEditorModel.Mode.surfaces, .cells] {
            owner.surfaceEditor.setMode(mode)
            for labels in [true, false] {
                layout.workspace.setFieldToolbarLabels(labels)
                let width = WorkspaceLayout.centerMinimumWidth
                let host = NSHostingView(rootView: MeasurementPane(display: fixture.root.display, instrument: owner,
                    simulation: layout.view.simulation, workspace: layout.workspace).padding(12)
                    .environment(\.colorScheme, .dark).background(StageTheme.workspace))
                host.appearance = NSAppearance(named: .darkAqua)
                host.frame = .init(x: 0, y: 0, width: width, height: 800)
                settle(host)
                let name = "both-\(mode)-\(labels ? "labels" : "icons")"
                let field = try XCTUnwrap(pointer(host), name).convert(pointer(host)!.bounds, to: host)
                XCTAssertLessThan(field.width, 300, "\(name): Both really narrows the scanner field (\(field.width))")
                var groups: [(String, NSRect)] = []
                collectFrames(host, root: host, into: &groups)
                XCTAssertFalse(groups.isEmpty, name)
                for (id, frame) in groups {
                    XCTAssertGreaterThanOrEqual(frame.minX, field.minX - 0.5, "\(name): \(id)")
                    XCTAssertLessThanOrEqual(frame.maxX, field.maxX + 0.5, "\(name): \(id) stays in the scanner field \(field)")
                }
                try snapshot(host, name, height: 260)
            }
        }
    }

    private func pointer(_ view: NSView) -> ScanFieldPointerEvents.PointerView? {
        if let pointer = view as? ScanFieldPointerEvents.PointerView, !pointer.isKeyboardOnly { return pointer }
        return view.subviews.compactMap(pointer).first
    }

    private func collectFrames(_ view: NSView, root: NSView, into found: inout [(String, NSRect)]) {
        if let id = view.identifier?.rawValue, id.hasPrefix("inspector.frame.field.group."), !view.isHiddenOrHasHiddenAncestor {
            found.append((String(id.dropFirst("inspector.frame.".count)), view.convert(view.bounds, to: root)))
        }
        for child in view.subviews { collectFrames(child, root: root, into: &found) }
    }

    func testFoldedSectionsSurviveThePreferenceStoreAndOldFilesStartOpen() throws {
        var value = WorkspacePreferences()
        value.collapsedFieldToolbarSections = ["view", "display"]
        let data = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(WorkspacePreferences.self, from: data).collapsedFieldToolbarSections, ["view", "display"])
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "collapsedFieldToolbarSections")
        let old = try JSONSerialization.data(withJSONObject: legacy)
        XCTAssertEqual(try JSONDecoder().decode(WorkspacePreferences.self, from: old).collapsedFieldToolbarSections, [])
        XCTAssertEqual(FieldToolbarLayout.collapsed(["view", "mode", "audition", "unknown"]), [.view])
    }

    private func elements(_ value: Any, depth: Int = 0) -> [NSObject] {
        guard depth < 40, let element = value as? NSObject else { return [] }
        let children = (element as? NSAccessibilityProtocol)?.accessibilityChildren()
            ?? (element.responds(to: NSSelectorFromString("accessibilityChildren")) ? element.value(forKey: "accessibilityChildren") as? [Any] : nil)
            ?? element.accessibilityAttributeValue(.children) as? [Any] ?? []
        return [element] + children.flatMap { elements($0, depth: depth + 1) }
    }
    private func label(_ element: NSObject) -> String? {
        (element as? NSAccessibilityProtocol)?.accessibilityLabel()
            ?? (element.responds(to: NSSelectorFromString("accessibilityLabel")) ? element.value(forKey: "accessibilityLabel") as? String : nil)
    }

    /// Draws the current state afresh and returns the PNG bytes it wrote.
    @discardableResult private func snapshot(_ host: NSView, _ name: String, height: CGFloat = 160) throws -> Data {
        settle(host); host.needsDisplay = true; host.displayIfNeeded()
        let rect = NSRect(x: 0, y: 0, width: host.bounds.width, height: height)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
        host.cacheDisplay(in: rect, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: directory.appendingPathComponent("\(name).png"))
        return data
    }

    private func collect(_ view: NSView, into found: inout [(String, NSRect)]) {
        if let id = view.identifier?.rawValue, id.hasPrefix("inspector.frame.field.group."), !view.isHiddenOrHasHiddenAncestor {
            found.append((String(id.dropFirst("inspector.frame.".count)), view.bounds))
        }
        for child in view.subviews { collect(child, into: &found) }
    }
}
