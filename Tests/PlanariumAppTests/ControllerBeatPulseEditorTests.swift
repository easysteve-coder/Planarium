import AppKit
import SwiftUI
import XCTest
import PlanariumApplication
import PlanariumControllerCore
import PlanariumDomain
@testable import Planarium

/// BEWEGUNG G3b: the stage header's metronome sets the pad's beat pulse.
@MainActor
final class ControllerBeatPulseEditorTests: XCTestCase {
    func testChoosingAndShapingThePulse() {
        let empty = ControllerDocument()
        var layout = ControllerPulseEditing.setting(empty, accent: .downbeat)
        XCTAssertEqual(layout.beatPulse, ControllerBeatPulse(accent: .downbeat), "the defaults: 4 beats, 60 %, light")
        layout = ControllerPulseEditing.setting(layout, beats: 99, strengthPercent: 1, light: false)
        XCTAssertEqual(layout.beatPulse, ControllerBeatPulse(accent: .downbeat, beatsPerBar: 16, strength: 0.05, light: false), "clamped")
        layout = ControllerPulseEditing.setting(layout, accent: .everyBeat)
        XCTAssertEqual(layout.beatPulse?.beatsPerBar, 16, "switching the accent keeps the rest")
        XCTAssertNil(ControllerPulseEditing.setting(layout, accent: nil).beatPulse, "off")
        XCTAssertEqual(ControllerPulseEditing.setting(empty, beats: 3), empty, "nothing to shape while off")
        XCTAssertTrue(ControllerPulseEditing.summary(nil).contains("off"))
        XCTAssertTrue(ControllerPulseEditing.summary(layout.beatPulse).contains("every beat"))
    }

    func testThePopoverEditsTheOwnerAndRendersOffAndOn() throws {
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document
        let directory = TestImageDirectory.make()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for state in ["off", "every", "downbeat"] {
            if state == "every" { XCTAssertTrue(model.setControllerLayout(ControllerPulseEditing.setting(model.document.controller, accent: .everyBeat))) }
            if state == "downbeat" {
                XCTAssertTrue(model.setControllerLayout(ControllerPulseEditing.setting(ControllerPulseEditing.setting(model.document.controller, accent: .downbeat),
                                                                                     beats: 3, light: false)))
            }
            let host = NSHostingView(rootView: ControllerBeatPulseEditor(instrument: model).padding(12)
                .preferredColorScheme(.dark).background(StageTheme.workspace))
            host.appearance = NSAppearance(named: .darkAqua); host.wantsLayer = true
            host.frame = .init(x: 0, y: 0, width: 290, height: 240)
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("pulse-\(state).png"))
        }
        XCTAssertEqual(model.document.controller.beatPulse, ControllerBeatPulse(accent: .downbeat, beatsPerBar: 3, strength: 0.6, light: false))
    }
}

