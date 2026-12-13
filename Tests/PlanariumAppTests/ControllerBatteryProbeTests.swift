import AppKit
import SwiftUI
import XCTest
@testable import PlanariumApplication
import PlanariumControllerCore
import PlanariumRuntime
@testable import Planarium

/// E0 (Owner 18.11.2026): battery in the controller header and the read-only
/// device probe. Images go to runs/controller-stage.
@MainActor final class ControllerBatteryProbeTests: XCTestCase {
    private var directory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".agent_handoff/runs/controller-stage")
    }

    func testProbeRunsOnceReportsSavedAndFailedAndNeverWithoutSource() throws {
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let stage = fixture.root.document.controllerStage
        // The test composition has no game controller source: no probe offered, start does nothing.
        XCTAssertFalse(stage.canProbe)
        stage.startProbe(); XCTAssertFalse(stage.isProbing); XCTAssertNil(stage.probeStatus)

        final class Box: @unchecked Sendable { var calls: [(Double, URL)] = []; var finish: (@Sendable (ControllerDeviceProbeOutcome) -> Void)? }
        let box = Box()
        stage.probeRecorder = { seconds, url, done in box.calls.append((seconds, url)); box.finish = done }
        XCTAssertTrue(stage.canProbe)
        stage.startProbe(now: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(stage.isProbing)
        stage.startProbe()
        XCTAssertEqual(box.calls.count, 1, "a second start while running is ignored")
        XCTAssertEqual(box.calls[0].0, 20)
        XCTAssertEqual(box.calls[0].1.deletingLastPathComponent(), ControllerStageModel.probeDirectory())
        XCTAssertTrue(box.calls[0].1.lastPathComponent.hasPrefix("controller-probe-") && box.calls[0].1.pathExtension == "csv")
        XCTAssertFalse(box.calls[0].1.path.contains("/Developer/"), "probes never land in the repository")

        box.finish?(.saved(rows: 812, fileName: "controller-probe-x.csv", note: nil))
        try waitUntil { !stage.isProbing }
        XCTAssertEqual(stage.probeStatus, "Probe saved: 812 rows in controller-probe-x.csv")

        stage.startProbe()
        box.finish?(.failed("No game controller connected."))
        try waitUntil { !stage.isProbing }
        XCTAssertEqual(stage.probeStatus, "Probe failed: No game controller connected.")
    }

    func testBatteryAndProbeInHeaderWideAndNarrow() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage, display = fixture.root.display
        stage.probeRecorder = { _, _, _ in }
        fixture.root.runtime.controller(.connected(session: UUID(), name: "DualSense Wireless Controller"))
        try waitUntil { display.read(); return display.frame?.controller.deviceName != nil }
        for (name, battery, probe) in [("battery-87", ControllerBattery(level: 0.87, charge: .discharging), false),
                                       ("battery-low", ControllerBattery(level: 0.12, charge: .discharging), false),
                                       ("battery-charging-probe", ControllerBattery(level: 0.5, charge: .charging), true)] {
            stage.setBattery(battery)
            if probe { stage.startProbe() }
            for (width, height) in [(900, 460), (380, 300)] {
                let view = ControllerStageView(display: display, instrument: model, stage: stage, editable: true, playsWithMouse: true, selected: nil)
                let host = NSHostingView(rootView: view.preferredColorScheme(.dark).background(StageTheme.workspace))
                host.appearance = NSAppearance(named: .darkAqua); host.wantsLayer = true
                host.frame = .init(x: 0, y: 0, width: width, height: height)
                host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.15)); host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("header-\(name)-\(width).png"))
            }
        }
        stage.setBattery(nil)
        XCTAssertNil(stage.battery)
    }

    private func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 3) throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(condition(), "condition not reached within \(timeout) s")
    }
}
