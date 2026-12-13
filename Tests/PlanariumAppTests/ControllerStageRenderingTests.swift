import AppKit
import SwiftUI
import XCTest
import PlanariumApplication
import PlanariumControllerCore
import PlanariumDomain
import PlanariumRuntime
import PlanariumKit
@testable import Planarium

/// The drawn game controller: idle, played by the mouse, and with the
/// assignment inspector, each wide and narrow. Images go to runs/controller-stage.
@MainActor final class ControllerStageRenderingTests: XCTestCase {
    private var directory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".agent_handoff/runs/controller-stage")
    }

    func testIdlePlayedAndInspectorStatesWideAndNarrow() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage, display = fixture.root.display
        func view(editable: Bool, mouse: Bool = true, selected: ControllerElement? = nil) -> some View {
            ControllerStageView(display: display, instrument: model, stage: stage, editable: editable, playsWithMouse: mouse, selected: selected)
        }
        for (width, height) in [(900, 460), (380, 300)] {
            try render(view(editable: true), width: width, height: height, name: "idle-\(width).png")
        }

        var layout = ControllerAssistant.drums.applied(to: .empty, output: .midi(channel: 9))
        layout = ControllerAssistant.melody.applied(to: layout, output: .midi(channel: 0))
        var sectors = layout
        for index in 0..<4 {
            sectors.layers.append(.init(name: "Pad \(index + 1)", color: SpatialLayerColor.palette[index + 4], element: .touchpad,
                zone: .sector(index: index, count: 4),
                routing: .init(target: .midiNote(channel: 2), program: .singleNote(note: 48 + index, velocity: 90, transition: .retrigger))))
        }
        XCTAssertTrue(model.setControllerLayout(sectors))
        XCTAssertEqual(model.document.controller, sectors, "the layout is part of the document")
        XCTAssertTrue(model.canUndo)

        stage.press(.cross, true)
        stage.setValue(.r2, 0.7)
        stage.setPosition(.rightStick, .init(x: 0.8, y: 0.4))
        stage.setPosition(.touchpad, .init(x: 0.5, y: 0.1))
        display.setVisible(true); display.start()
        let deadline = Date().addingTimeInterval(3)
        while (display.frame?.controller.playingAssignmentIDs.count ?? 0) < 3 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02)); display.read()
        }
        let playing = try XCTUnwrap(display.frame?.controller.playingAssignmentIDs)
        let kick = try XCTUnwrap(sectors.layers.first { $0.name == "Kick" })
        XCTAssertTrue(playing.contains(kick.id), "the simulated press plays the kick")
        let look = ControllerElementLook.make(.cross, layout: sectors, display: try XCTUnwrap(display.frame?.controller), simulated: stage.simulated)
        XCTAssertTrue(look.playing && look.held)
        XCTAssertFalse(ControllerElementLook.make(.circle, layout: sectors, display: try XCTUnwrap(display.frame?.controller), simulated: stage.simulated).playing)
        for (width, height) in [(900, 460), (380, 300)] {
            try render(view(editable: false), width: width, height: height, name: "played-\(width).png")
            try render(view(editable: true, mouse: false, selected: .rightStick), width: width, height: height, name: "selected-\(width).png")
        }
        // The settings live in the sidebar (owner 19.11.2026), layers width.
        for element in [ControllerElement.rightStick, .r2] {
            stage.selection.select(element)
            try render(ControllerInspectorPane(instrument: model, stage: stage, selection: stage.selection),
                       width: Int(WorkspaceLayout.layersWidth), height: 640, name: "inspector-\(element == .r2 ? "trigger" : "stick")-sidebar.png")
        }
        stage.releaseSimulation()
        XCTAssertEqual(stage.simulated, .neutral)
    }

    /// P-B: a scene button (R1) and an arpeggiator control (R2) in the inspector.
    func testSceneButtonAndArpeggiatorControlInspectorWideAndNarrow() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage, display = fixture.root.display
        let layers = Set(model.document.spatial.layers.map(\.id))
        let verse = SpatialScene(name: "Verse", activeLayerIDs: layers), chorus = SpatialScene(name: "Chorus", activeLayerIDs: layers)
        try model.edit(name: "Scenes") { $0.scenes = [verse, chorus] }
        var strip = model.document.channels[0]
        strip.midiEffects = [.init(arpeggiator: .init())]
        model.updateChannel(strip)
        let slot = try XCTUnwrap(model.document.channels[0].midiEffects.first)
        let layout = ControllerDocument(layers: [
            .init(name: "Chorus", color: .green, element: .r1, routing: .init(target: .sceneSwitch(action: .scene(chorus.id), dwellSeconds: 0), program: .constant(1))),
            .init(name: "Arp rate", color: .blue, element: .r2,
                  routing: .init(target: .midiEffectParameter(stripID: strip.id, slotID: slot.id, parameter: .rate),
                                 program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear))),
        ])
        XCTAssertTrue(model.setControllerLayout(layout))
        for element in [ControllerElement.r1, .r2] {
            stage.selection.select(element)
            try render(ControllerInspectorPane(instrument: model, stage: stage, selection: stage.selection),
                       width: Int(WorkspaceLayout.layersWidth), height: 520, name: "inspector-\(element == .r1 ? "scene" : "arp")-sidebar.png")
        }
    }

    /// E4: second finger, spread, twist and swipes on the stage, played and idle.
    func testTouchGesturesWideAndNarrow() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage, display = fixture.root.display
        func cc(_ element: ControllerElement, _ number: UInt8, _ color: Int) -> ControllerLayer {
            .init(name: element.displayName, color: SpatialLayerColor.palette[color], element: element,
                  routing: .init(target: .midiCC(channel: 3, controller: number), program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)))
        }
        func note(_ element: ControllerElement, _ number: Int, _ color: Int) -> ControllerLayer {
            .init(name: element.displayName, color: SpatialLayerColor.palette[color], element: element,
                  routing: .init(target: .midiNote(channel: 4), program: .singleNote(note: number, velocity: 90, transition: .retrigger)))
        }
        let layout = ControllerDocument(layers: [
            cc(.touchpadSpread, 1, 2), cc(.touchpadTwistLeft, 2, 3), cc(.touchpadTwistRight, 3, 4),
            note(.touchpadSecond, 70, 5), note(.swipeLeft, 60, 6), note(.swipeRight, 61, 7), note(.swipeUp, 62, 8), note(.swipeDown, 63, 9),
        ])
        XCTAssertTrue(model.setControllerLayout(layout))
        func view() -> some View {
            ControllerStageView(display: display, instrument: model, stage: stage, editable: false, playsWithMouse: true, selected: nil)
        }
        for (width, height) in [(900, 460), (380, 300)] { try render(view(), width: width, height: height, name: "gestures-idle-\(width).png") }
        stage.setPosition(.touchpad, .init(x: -0.5, y: 0.2))
        stage.setPosition(.touchpadSecond, .init(x: 0.4, y: -0.3))
        stage.setValue(.touchpadSpread, 0.6)
        stage.press(.swipeLeft, true)
        display.setVisible(true); display.start()
        let deadline = Date().addingTimeInterval(3)
        while (display.frame?.controller.playingAssignmentIDs.count ?? 0) < 3 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02)); display.read()
        }
        let playing = try XCTUnwrap(display.frame?.controller.playingAssignmentIDs)
        for name in ["Spread", "Swipe left", "Touchpad, 2nd finger"] {
            XCTAssertTrue(playing.contains(try XCTUnwrap(layout.layers.first { $0.name == name }).id), name)
        }
        for (width, height) in [(900, 460), (380, 300)] { try render(view(), width: width, height: height, name: "gestures-played-\(width).png") }
        stage.releaseSimulation()
    }

    /// Owner 21.11. (Pad-Taste im Inspector): a button card with a CC layer, wide and narrow.
    func testButtonCardWithControlChangeWideAndNarrow() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage
        let cc = ControllerLayer(name: "Sustain", color: .green, element: .square,
                                 routing: .init(target: .midiCC(channel: 0, controller: 64), program: .constant(1)))
        XCTAssertTrue(model.setControllerLayout(ControllerDocument(layers: [cc])))
        stage.selection.openCard(.square)
        for (width, height) in [(360, 560), (300, 520)] {
            try render(ControllerComponentCard(instrument: model, stage: stage, element: .square, display: nil),
                       width: width, height: height, name: "card-button-cc-\(width).png")
        }
        stage.selection.select(.square)
        for (width, height) in [(900, 700), (380, 640)] {
            try render(ControllerAssignmentInspector(instrument: model, stage: stage, element: .square),
                       width: width, height: height, name: "inspector-button-cc-\(width).png")
        }
    }

    /// Owner 21.11. (notes and chords on a keyboard): a note card and a chord card, wide and narrow.
    func testNoteAndChordCardsShowAKeyboard() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage
        let note = ControllerLayer(name: "Kick", color: .orange, element: .cross,
                                   routing: .init(target: .midiNote(channel: 9), program: .singleNote(note: 36, velocity: 110, transition: .retrigger)))
        let chord = ControllerLayer(name: "C major", color: .blue, element: .circle,
                                    routing: .init(target: .midiNote(channel: 0), program: .chord(notes: [60, 64, 67], velocity: 96, transition: .legato)))
        XCTAssertTrue(model.setControllerLayout(ControllerDocument(layers: [note, chord])))
        for element in [ControllerElement.cross, .circle] {
            stage.selection.openCard(element)
            for (width, height) in [(360, 620), (300, 620)] {
                try render(ControllerComponentCard(instrument: model, stage: stage, element: element, display: nil),
                           width: width, height: height, name: "card-\(element == .cross ? "note" : "chord")-keyboard-\(width).png")
            }
        }
    }

    /// STICKFLÄCHE S1a: a stick's CC sweep and pitch bend show message, range,
    /// direction pointer and curve, wide and narrow.
    func testStickSweepCardsShowDirectionAndCurve() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage
        let sweep = ControllerLayer(name: "Filter", color: .green, element: .leftStick,
                                    routing: .init(target: .midiCC(channel: 0, controller: 74), program: .continuous(minimum: 0.1, maximum: 0.9, directionDegrees: 90, curve: .easeOut, span: .halfAxis)))
        let bend = ControllerLayer(name: "Bend", color: .blue, element: .rightStick,
                                   routing: .init(target: .midiPitchBend(channel: 0), program: .continuous(minimum: 0, maximum: 1, directionDegrees: 90, curve: .linear)))
        let volume = ControllerLayer(name: "Volume", color: .orange, element: .rightStick,
                                     routing: .init(target: .midiCC(channel: 1, controller: 11), program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear, span: .radial)))
        XCTAssertTrue(model.setControllerLayout(ControllerDocument(layers: [sweep, bend, volume])))
        for element in [ControllerElement.leftStick, .rightStick] {
            stage.selection.openCard(element)
            for (width, height) in [(360, 760), (300, 760)] {
                try render(ControllerComponentCard(instrument: model, stage: stage, element: element, display: nil),
                           width: width, height: height, name: "card-stick-\(element == .leftStick ? "sweep" : "bend")-\(width).png")
            }
        }
    }

    /// BEWEGUNG G1: the tilt has its own round field and plays like a stick.
    func testTiltFieldIdleAndPlayedWideAndNarrow() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage, display = fixture.root.display
        let tilt = ControllerLayer(name: "Tilt", color: SpatialLayerColor.palette[4], element: .tilt,
                                   routing: .init(target: .midiCC(channel: 3, controller: 74), program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)))
        XCTAssertTrue(model.setControllerLayout(ControllerDocument(layers: [tilt])))
        func view() -> some View {
            ControllerStageView(display: display, instrument: model, stage: stage, editable: false, playsWithMouse: true, selected: nil)
        }
        for (width, height) in [(900, 460), (380, 300)] { try render(view(), width: width, height: height, name: "tilt-idle-\(width).png") }
        stage.setPosition(.tilt, .init(x: 0.7, y: -0.3))
        display.setVisible(true); display.start()
        let deadline = Date().addingTimeInterval(3)
        while (display.frame?.controller.playingAssignmentIDs.isEmpty ?? true) && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02)); display.read()
        }
        XCTAssertEqual(display.frame?.controller.playingAssignmentIDs, [tilt.id], "the tilt layer plays")
        for (width, height) in [(900, 460), (380, 300)] { try render(view(), width: width, height: height, name: "tilt-played-\(width).png") }
        stage.releaseSimulation()
    }

    /// §13: an Xbox pad is drawn in its own shape with A/B/X/Y and without a
    /// touchpad; its names reach list and inspector, a touchpad layer is marked
    /// as missing. The plastic repaints once on the family change, never while playing.
    func testXboxStageNamesAndMissingPartsWideAndNarrow() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage, display = fixture.root.display
        var layout = ControllerAssistant.drums.applied(to: .empty, output: .midi(channel: 9))
        layout = ControllerAssistant.melody.applied(to: layout, output: .midi(channel: 0))
        layout.layers.append(.init(name: "Pad", color: SpatialLayerColor.palette[5], element: .touchpad,
                                   routing: .init(target: .midiNote(channel: 2), program: .singleNote(note: 50, velocity: 90, transition: .retrigger))))
        XCTAssertTrue(model.setControllerLayout(layout))
        let host = NSHostingView(rootView: ControllerStageView(display: display, instrument: model, stage: stage, editable: false))
        host.frame = .init(x: 0, y: 0, width: 600, height: 400)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        display.setVisible(true); display.start()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let probe = ViewEvaluationProbe(); ViewEvaluationProbe.current = probe
        defer { ViewEvaluationProbe.current = nil }
        fixture.root.runtime.controller(.connected(session: UUID(), name: "Xbox Wireless Controller", family: .xbox))
        let deadline = Date().addingTimeInterval(3)
        while display.frame?.controller.deviceFamily != .xbox && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02)); display.read()
        }
        XCTAssertEqual(display.frame?.controller.deviceFamily, .xbox)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        XCTAssertGreaterThanOrEqual(probe.counts["controller.staticDraw"] ?? 0, 2, "the family change repaints housing and gloss once")
        let painted = probe.counts["controller.staticDraw"] ?? 0
        for step in 0..<10 {
            stage.setPosition(.leftStick, .init(x: cos(Double(step)) * 0.9, y: sin(Double(step)) * 0.9))
            RunLoop.main.run(until: Date().addingTimeInterval(0.01)); host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        }
        stage.releaseSimulation()
        XCTAssertEqual(probe.counts["controller.staticDraw"] ?? 0, painted, "playing never repaints the plastic")
        window.contentView = nil
        XCTAssertFalse(ControllerStageGeometry.drawn(on: .xbox).contains(.touchpad))
        XCTAssertNotEqual(ControllerStageGeometry.frame(.leftStick, family: .xbox), ControllerStageGeometry.frame(.leftStick))
        for (width, height) in [(900, 460), (380, 300)] {
            try render(ControllerStageView(display: display, instrument: model, stage: stage, editable: true),
                       width: width, height: height, name: "xbox-idle-\(width).png")
        }
        for element in [ControllerElement.cross, .touchpad] {
            stage.selection.select(element)
            try render(ControllerInspectorPane(instrument: model, stage: stage, selection: stage.selection, display: display),
                       width: Int(WorkspaceLayout.layersWidth), height: 640, name: "xbox-inspector-\(element.rawValue).png")
        }
    }

    /// Codex review 18.11.: pad movement redraws only the native layer; the
    /// SwiftUI stage body is not evaluated again (LIVE-NATIV contract).
    func testPadMovementRedrawsTheNativeLayerOnly() throws {
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage
        XCTAssertTrue(model.setControllerLayout(ControllerAssistant.melody.applied(to: .empty, output: .midi(channel: 0))))
        let host = NSHostingView(rootView: ControllerStageView(display: fixture.root.display, instrument: model, stage: stage, editable: false))
        host.frame = .init(x: 0, y: 0, width: 600, height: 400)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let probe = ViewEvaluationProbe(); ViewEvaluationProbe.current = probe
        defer { ViewEvaluationProbe.current = nil }
        for step in 0..<20 {
            let angle = Double(step) * .pi / 10
            stage.setPosition(.rightStick, .init(x: cos(angle) * 0.9, y: sin(angle) * 0.9))
            stage.setValue(.r2, Double(step) / 20)
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        }
        stage.releaseSimulation()
        XCTAssertGreaterThan(probe.counts["controller.liveDraw"] ?? 0, 5, "the native layer follows the pad")
        XCTAssertEqual(probe.counts["controller.stageBody"] ?? 0, 0, "no SwiftUI stage rebuild per movement")
        XCTAssertEqual(probe.counts["controller.staticDraw"] ?? 0, 0, "the still plastic layers never redraw while playing")
        // A new size redraws them (both: housing and gloss).
        host.setFrameSize(.init(width: 700, height: 460))
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertGreaterThanOrEqual(probe.counts["controller.staticDraw"] ?? 0, 2, "a new size repaints housing and gloss")
        window.contentView = nil
    }

    func testInspectorRulesKeepWhatAnAssignmentPlaysWhenMovingOutputs() {
        let strip = UUID()
        let cc = SpatialRoutingTarget.midiCC(channel: 3, controller: 11)
        XCTAssertEqual(ControllerAssignmentEditing.retarget(cc, to: .audioUnit(stripID: strip, channel: 3)), .audioUnitCC(channel: 3, controller: 11, stripID: strip))
        XCTAssertEqual(ControllerAssignmentEditing.retarget(.audioUnitNote(channel: 1, stripID: strip), to: .midi(channel: 1)), .midiNote(channel: 1))
        let made = ControllerAssignmentEditing.make(.r2, kind: .control, output: .midi(channel: 0), color: .blue)
        XCTAssertEqual(ControllerAssignmentEditing.kind(of: made), .control)
        if case .continuous = made.routing.program {} else { XCTFail("a trigger sends its travel") }
        let button = ControllerAssignmentEditing.make(.l1, kind: .control, output: .midi(channel: 0), color: .blue)
        XCTAssertEqual(button.routing.program, .constant(1), "a button switches its controller")
        XCTAssertEqual(ControllerAssignmentEditing.noteName(60), "C4")
    }

    /// Dead-zone rules keep the layout valid at every extreme, and the edited
    /// threshold really decides what a half-pulled trigger plays.
    func testFeelRulesStayValidAndDecideWhatPlays() throws {
        var layout = ControllerDocument()
        for percent in [-50, 0, 5, 40, 90, 100, 500] {
            layout = ControllerFeelEditing.settingStickStart(layout, percent: percent)
            layout = ControllerFeelEditing.settingStickRelease(layout, percent: 100 - percent)
            layout = ControllerFeelEditing.settingTriggerThreshold(layout, percent: percent)
            layout = ControllerFeelEditing.settingSectorHysteresis(layout, degrees: percent)
            XCTAssertNoThrow(try CompiledControllerLayout(layout, source: .controller(0), sumEndpoint: nil), "\(percent) %")
            XCTAssertLessThanOrEqual(layout.exitRadius, layout.enterRadius)
        }
        let start = ControllerFeelEditing.settingStickStart(.init(enterRadius: 0.6, exitRadius: 0.5), percent: 30)
        XCTAssertEqual(start.exitRadius, 0.3, "a lower start pulls the release down with it")

        let kick = ControllerLayer(name: "Kick", color: .orange, element: .r2,
            routing: .init(target: .midiNote(channel: 9), program: .singleNote(note: 36, velocity: 100, transition: .retrigger)))
        func plays(threshold percent: Int, pull: Double) throws -> Bool {
            let edited = ControllerFeelEditing.settingTriggerThreshold(.init(layers: [kick]), percent: percent)
            var engine = ControllerEngine(), session = UUID()
            _ = engine.install(try CompiledControllerLayout(edited, source: .controller(0), sumEndpoint: nil), at: 0)
            _ = engine.apply(.connected(session: session, name: "Pad"))
            _ = engine.apply(.state(session: session, sequence: 1, time: 0, .neutral))
            return engine.apply(.state(session: session, sequence: 2, time: 0.1, .init(values: [.r2: pull]))).contains {
                if case .noteOn = $0 { return true }; return false
            }
        }
        XCTAssertTrue(try plays(threshold: 20, pull: 0.3))
        XCTAssertFalse(try plays(threshold: 50, pull: 0.3), "the raised threshold keeps a half pull silent")

        let range = ControllerFeelEditing.settingRange(.continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear), low: 20, high: 100)
        XCTAssertEqual(range, .continuous(minimum: 20.0 / 127, maximum: 100.0 / 127, directionDegrees: 0, curve: .linear))
        let flat = ControllerFeelEditing.settingRange(range, high: 20)
        XCTAssertEqual(flat, range, "equal ends are refused; the range keeps moving")
    }

    /// Owner 19.11.2026: in edit mode a click selects by default; playing with
    /// the mouse is a slide switch „Select | Play“ that fits its fixed width.
    func testEditModeSelectsByDefaultAndTheMouseSwitchFitsItsWidth() throws {
        _ = NSApplication.shared
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let selection = fixture.root.document.controllerStage.selection
        XCTAssertFalse(selection.playsWithMouse, "a click selects by default")
        XCTAssertNil(selection.element)
        for plays in [false, true] {
            let host = NSHostingView(rootView: ControllerMouseModeSwitch(plays: .constant(plays)))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.fittingSize.width, ControllerMouseModeSwitch.width, accuracy: 0.5, "plays \(plays)")
        }
        selection.select(.cross); XCTAssertEqual(selection.element, .cross)
        selection.select(nil); XCTAssertNil(selection.element)
    }

    /// Codex 19.11.2026: a gesture that began playing releases even after the
    /// mode changed; leaving play mode releases the simulation; the sidebar
    /// shows controller settings only while the controller is on stage.
    func testModeChangesReleaseAndTheInspectorFollowsTheStage() throws {
        XCTAssertEqual(ControllerGestureEnd.make(began: true, playsWithMouse: false), .release)
        XCTAssertEqual(ControllerGestureEnd.make(began: false, playsWithMouse: false), .select)
        XCTAssertEqual(ControllerGestureEnd.make(began: false, playsWithMouse: true), .release)
        for selected in [true, false] {
            XCTAssertTrue(ControllerInspectorPane.isShown(editable: true, editsDeviceFields: false, stageSource: "controller", hasSelection: selected),
                          "the pad stage always shows its layer list")
            XCTAssertFalse(ControllerInspectorPane.isShown(editable: true, editsDeviceFields: false, stageSource: "scanner", hasSelection: selected))
            XCTAssertFalse(ControllerInspectorPane.isShown(editable: true, editsDeviceFields: false, stageSource: "unknown", hasSelection: selected))
            XCTAssertFalse(ControllerInspectorPane.isShown(editable: true, editsDeviceFields: true, stageSource: "controller", hasSelection: selected))
            XCTAssertFalse(ControllerInspectorPane.isShown(editable: false, editsDeviceFields: false, stageSource: "controller", hasSelection: selected))
        }
        XCTAssertTrue(ControllerInspectorPane.isShown(editable: true, editsDeviceFields: false, stageSource: "both", hasSelection: true))
        XCTAssertFalse(ControllerInspectorPane.isShown(editable: true, editsDeviceFields: false, stageSource: "both", hasSelection: false),
                       "with both stages the scanner layers stay until a controller part is selected")

        // Perform → Edit while the mouse holds a button: the stage releases it.
        _ = NSApplication.shared
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage
        var editable = false
        let host = NSHostingView(rootView: AnyView(ControllerStageView(display: fixture.root.display, instrument: model, stage: stage, editable: editable)))
        host.frame = .init(x: 0, y: 0, width: 600, height: 400); host.layoutSubtreeIfNeeded()
        stage.press(.cross, true)
        XCTAssertNotEqual(stage.simulated, .neutral)
        editable = true
        host.rootView = AnyView(ControllerStageView(display: fixture.root.display, instrument: model, stage: stage, editable: editable))
        host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(stage.simulated, .neutral, "leaving play mode releases the held button")
    }

    /// E1: the pad's layer list — muted, soloed, locked and selected layers,
    /// wide (layers width) and narrow; a locked layer's edits are refused centrally.
    func testControllerLayerListStatesWideAndNarrow() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage
        var layout = ControllerAssistant.drums.applied(to: .empty, output: .midi(channel: 9))
        layout = ControllerAssistant.melody.applied(to: layout, output: .midi(channel: 0))
        layout.layers[1].isActive = false
        layout.layers[2].isSoloed = true
        layout.layers[3].isLocked = true
        // A second layer on the filter's control target: shown as outranked.
        let filter = try XCTUnwrap(layout.layers.first { $0.name == "Filter" })
        layout = layout.duplicating(filter.id)
        let copy = try XCTUnwrap(layout.layers.first { $0.name == "Filter copy" })
        layout = layout.updating(copy.id) { $0.element = .l2 }
        XCTAssertNotNil(layout.outrankedBy[copy.id])
        XCTAssertTrue(model.setControllerLayout(layout))
        stage.selection.selectLayer(layout.layers[3].id, on: layout.layers[3].element)
        for width in [Int(WorkspaceLayout.layersWidth), 240] {
            try render(ControllerInspectorPane(instrument: model, stage: stage, selection: stage.selection),
                       width: width, height: 760, name: "layer-list-\(width).png")
        }
        // The lock holds whichever control asks: content, order and deletion are refused, mute is not.
        let locked = layout.layers[3]
        XCTAssertFalse(model.setControllerLayout(layout.removing(locked.id)))
        XCTAssertFalse(model.setControllerLayout(layout.moving(locked.id, by: -1)))
        XCTAssertFalse(model.setControllerLayout(layout.updating(locked.id) { $0.name = "Other" }))
        XCTAssertEqual(model.document.controller, layout, "nothing changed")
        XCTAssertTrue(model.setControllerLayout(layout.updating(locked.id) { $0.isActive = false }), "mute stays free")
        // E1b: inside a scene the list shows the running mute state and a
        // captured scene takes it (not the document's bits, not the solo result).
        let doc = model.document.controller
        stage.setSceneMembers([doc.layers[0].id])
        XCTAssertTrue(stage.isUnmuted(doc.layers[0])); XCTAssertFalse(stage.isUnmuted(doc.layers[4]))
        XCTAssertEqual(stage.sceneCapture(doc), [doc.layers[0].id])
        // M inside a running scene: scene-only, no document edit, no undo entry —
        // for a layer whose document bit agrees and for one whose bit differs.
        let before = model.document
        let undoable = model.canUndo
        XCTAssertTrue(model.toggleControllerLayerMute(doc.layers[0].id))
        XCTAssertTrue(doc.layers[2].isActive, "base active, outside the running scene")
        XCTAssertTrue(model.toggleControllerLayerMute(doc.layers[2].id), "waking a claimed layer stays scene-only")
        XCTAssertEqual(model.document, before); XCTAssertEqual(model.canUndo, undoable)
        // A muted layer no scene names: waking it activates it in the document (undoable).
        let unclaimed = try XCTUnwrap(doc.layers.first { !$0.isActive })
        XCTAssertFalse(model.toggleControllerLayerMute(unclaimed.id))
        XCTAssertEqual(model.document.controller.layers.first { $0.id == unclaimed.id }?.isActive, true)
        XCTAssertTrue(model.undo())
        stage.setSceneMembers(nil)
        XCTAssertEqual(stage.sceneCapture(doc), Set(doc.layers.filter(\.isActive).map(\.id)))
        // Without a scene: an undoable edit of exactly that layer.
        XCTAssertFalse(model.toggleControllerLayerMute(doc.layers[0].id))
        XCTAssertFalse(model.document.controller.layers[0].isActive)
        XCTAssertTrue(model.undo())
        XCTAssertEqual(model.document.controller.layers.map(\.isActive), doc.layers.map(\.isActive))
        // The chosen layer follows the document: deleted → no layer choice.
        let chosen = layout.layers[2]
        stage.selection.selectLayer(chosen.id, on: chosen.element)
        XCTAssertTrue(model.setControllerLayout(model.document.controller.removing(chosen.id)))
        XCTAssertNil(stage.selection.layerID)
        XCTAssertEqual(stage.selection.element, chosen.element, "the component stays chosen")
        // Moved to another component → the component follows.
        let mover = model.document.controller.layers[0]
        stage.selection.selectLayer(mover.id, on: mover.element)
        XCTAssertTrue(model.setControllerLayout(model.document.controller.updating(mover.id) { $0.element = .dpadUp }))
        XCTAssertEqual(stage.selection.layerID, mover.id); XCTAssertEqual(stage.selection.element, .dpadUp)
    }

    /// VARIATION V3d: the layer list shows a chord's live variation from Q —
    /// ready while silent, sounding while it plays, nothing in the base form.
    func testChordVariationBadgeReadyAndSoundingWideAndNarrow() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage, display = fixture.root.display
        let key = ChordKey(tonic: 0, scale: .major)
        let c = ControllerLayer(name: "C", color: SpatialLayerColor.palette[2], element: .dpadUp,
                                routing: .init(target: .midiNote(channel: 0), program: .chord(notes: [48, 52, 55], velocity: 90, transition: .holdUntilNext)),
                                chordContext: .init(root: 0, key: key))
        let f = ControllerLayer(name: "F", color: SpatialLayerColor.palette[3], element: .dpadLeft,
                                routing: .init(target: .midiNote(channel: 0), program: .chord(notes: [53, 57, 60], velocity: 90, transition: .holdUntilNext)),
                                chordContext: .init(root: 5, key: key))
        let sus = ControllerLayer(name: "sus4", color: .orange, element: .l1,
                                  routing: .init(target: .chordVariation(kind: .sus4, targetLayers: [c.id, f.id]), program: .constant(1)))
        XCTAssertTrue(model.setControllerLayout(.init(layers: [sus, c, f])))
        display.setVisible(true); display.start()
        func play(_ pressed: Set<ControllerElement>, until done: () -> Bool) {
            stage.simulate(.init(pressed: pressed))
            let deadline = Date().addingTimeInterval(3)
            while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)); display.read() }
        }
        play([.l1]) { display.frame?.controller.chordVariations[c.id] != nil }
        XCTAssertEqual(display.frame?.controller.chordVariations[c.id]?.sounding, false)
        for width in [Int(WorkspaceLayout.layersWidth), 240] {
            try render(ControllerInspectorPane(instrument: model, stage: stage, selection: stage.selection, display: display),
                       width: width, height: 420, name: "variation-ready-\(width).png")
        }
        play([.l1, .dpadUp]) { display.frame?.controller.chordVariations[c.id]?.sounding == true }
        XCTAssertEqual(display.frame?.controller.chordVariations[c.id], .init(kind: .sus4, sounding: true, notes: [48, 53, 55]))
        for width in [Int(WorkspaceLayout.layersWidth), 240] {
            try render(ControllerInspectorPane(instrument: model, stage: stage, selection: stage.selection, display: display),
                       width: width, height: 420, name: "variation-sounding-\(width).png")
        }
        // LIVE-NATIV: frames that leave the entries unchanged (stick moves) never re-evaluate a badge.
        let host = NSHostingView(rootView: ControllerInspectorPane(instrument: model, stage: stage, selection: stage.selection, display: display))
        host.frame = .init(x: 0, y: 0, width: 300, height: 420)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded(); host.displayIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let probe = ViewEvaluationProbe(); ViewEvaluationProbe.current = probe
        for step in 0..<10 {
            var moving = ControllerState(pressed: [.l1, .dpadUp]); moving.positions[.rightStick] = .init(x: cos(Double(step)) * 0.9, y: sin(Double(step)) * 0.9)
            stage.simulate(moving)
            RunLoop.main.run(until: Date().addingTimeInterval(0.03)); display.read(); host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        }
        ViewEvaluationProbe.current = nil
        XCTAssertEqual(probe.counts["controller.variationBadge"] ?? 0, 0, "unchanged entries: no badge evaluation")
        window.contentView = nil
        play([.dpadUp]) { display.frame?.controller.chordVariations.isEmpty == true }
        XCTAssertEqual(display.frame?.controller.chordVariations, [:], "back to the base form")
        XCTAssertEqual(ChordVariationPresentation.line(.init(kind: .diatonicSeventh, sounding: false, notes: [48, 52, 55, 59])),
                       "Base → diatonic 7th · ready · C3 E3 G3 B3")
        stage.releaseSimulation()
    }

    /// VARIATION V3b: the draft editor (suggested root to confirm, ready with
    /// key) and the stored variation's card, wide and narrow; applying is one undoable edit.
    func testChordVariationDraftAndCardWideAndNarrow() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage
        let c = ControllerLayer(name: "C", color: SpatialLayerColor.palette[2], element: .dpadUp,
                                routing: .init(target: .midiNote(channel: 0), program: .chord(notes: [48, 52, 55], velocity: 90, transition: .holdUntilNext)))
        let inverted = ControllerLayer(name: "F/A", color: SpatialLayerColor.palette[3], element: .dpadLeft,
                                       routing: .init(target: .midiNote(channel: 0), program: .chord(notes: [57, 60, 65], velocity: 90, transition: .holdUntilNext)))
        XCTAssertTrue(model.setControllerLayout(.init(layers: [c, inverted])))
        var draft = ChordVariationDraft.adding(on: .l1, in: model.document.controller)
        draft.targets = [c.id, inverted.id]; draft.confirmRoot(of: c.id)
        for width in [Int(WorkspaceLayout.layersWidth), 240] {
            try render(ChordVariationDraftEditor(instrument: model, draft: .constant(draft), startedAt: model.document.revision).padding(8),
                       width: width, height: 230, name: "variation-draft-suggested-\(width).png")
        }
        XCTAssertEqual(draft.problem(in: model.document.controller, arpeggiatedStrips: []), "Confirm the root of F/A (suggested from its lowest note)")
        draft.setRoot(5, of: inverted.id); draft.kind = .diatonicSeventh
        XCTAssertNil(draft.problem(in: model.document.controller, arpeggiatedStrips: []))
        for width in [Int(WorkspaceLayout.layersWidth), 240] {
            try render(ChordVariationDraftEditor(instrument: model, draft: .constant(draft), startedAt: model.document.revision).padding(8),
                       width: width, height: 250, name: "variation-draft-ready-\(width).png")
        }
        // Apply = one edit: the gesture on top, both contexts set; one undo removes all of it.
        let before = model.document.controller
        XCTAssertTrue(model.applyControllerLayerEdit(draft.edit(in: before, name: "diatonic 7th", color: .orange), name: "Add chord variation"))
        XCTAssertEqual(model.document.controller.layers.count, 3)
        XCTAssertEqual(model.document.controller.layers[2].chordContext, .init(root: 5, key: .init(tonic: 0, scale: .major)))
        stage.selection.select(.l1)
        for width in [Int(WorkspaceLayout.layersWidth), 240] {
            try render(ControllerInspectorPane(instrument: model, stage: stage, selection: stage.selection),
                       width: width, height: 640, name: "variation-card-\(width).png")
        }
        XCTAssertTrue(model.undo())
        XCTAssertEqual(model.document.controller, before, "one undo takes the gesture and both contexts back")
    }

    /// E2b: the component card for a split trigger and for buttons in an
    /// exchange group, wide (anchored) and narrow (sheet size); one card at a time.
    func testComponentCardsWideAndNarrow() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage
        var layout = ControllerAssistant.drums.applied(to: .empty, output: .midi(channel: 9))
        layout = ControllerAssistant.melody.applied(to: layout, output: .midi(channel: 0))
        let kick = try XCTUnwrap(layout.layers.first { $0.element == .cross }), snare = try XCTUnwrap(layout.layers.first { $0.element == .circle })
        layout = layout.updating(kick.id) { $0.exchangeGroup = 1 }.updating(snare.id) { $0.exchangeGroup = 1 }
        let pad = ControllerLayer(name: "Swell", color: .purple, element: .r2,
                                  routing: .init(target: .midiNote(channel: 3), program: .singleNote(note: 48, velocity: 90, transition: .retrigger)))
        layout.layers.append(pad)
        layout = layout.splittingTravel(pad.id, into: 3)
        layout = layout.updating(pad.id) { $0.triggerThreshold = 0.3 }
        XCTAssertTrue(model.setControllerLayout(layout))
        XCTAssertFalse(ControllerCardPlacement.usesSheet(width: 900)); XCTAssertTrue(ControllerCardPlacement.usesSheet(width: 380))
        for element in [ControllerElement.r2, .cross] {
            stage.selection.openCard(element)
            XCTAssertEqual(stage.selection.card, element); XCTAssertEqual(stage.selection.element, element)
            if element == .r2 { stage.selection.selectLayer(pad.id, on: .r2); XCTAssertEqual(stage.selection.card, .r2, "choosing a step keeps the card") }
            for (width, height) in [(360, 560), (300, 520)] {
                try render(ControllerComponentCard(instrument: model, stage: stage, element: element, display: nil),
                           width: width, height: height, name: "card-\(element == .r2 ? "trigger" : "button")-\(width).png")
            }
        }
        stage.selection.select(.square)
        XCTAssertNil(stage.selection.card, "choosing another component closes the card")
        // Codex E2b A: a draft begun on another document state is dropped.
        let started = model.document.revision
        let border = model.document.controller.travelBorders(of: .r2)[0]
        XCTAssertTrue(model.setControllerLayout(model.document.controller.updating(kick.id) { $0.name = "Kick 2" }))
        XCTAssertFalse(model.commitControllerDraft(model.document.controller.movingTravelBorder(lower: border.lower, upper: border.upper, to: 0.6),
                                                   startedAt: started, name: "late"), "an edit in between drops the late draft")
        XCTAssertTrue(model.commitControllerDraft(model.document.controller.movingTravelBorder(lower: border.lower, upper: border.upper, to: 0.6),
                                                  startedAt: model.document.revision, name: "fresh"))
        // A split through the model extends stored scenes and is one undo step.
        var scened = model.document
        scened.scenes = [SpatialScene(name: "S", activeLayerIDs: Set(scened.spatial.layers.filter(\.isActive).map(\.id)),
                                      activeControllerLayerIDs: [kick.id])]
        scened.currentSceneID = scened.scenes[0].id
        try model.applyPresetDocument(scened)
        XCTAssertNil(stage.selection.card, "a replaced document closes the card")
        let swell = try XCTUnwrap(model.document.controller.layers.first { $0.element == .cross })
        _ = swell
        let filter = try XCTUnwrap(model.document.controller.layers.first { $0.element == .r2 && $0.name == "Filter" })
        var withFilter = model.document.scenes[0]; withFilter.activeControllerLayerIDs?.insert(filter.id)
        var next = model.document; next.scenes = [withFilter]
        try model.applyPresetDocument(next)
        XCTAssertTrue(model.splitControllerTravel(filter.id, into: 2))
        let copy = try XCTUnwrap(model.document.controller.layers.first { $0.name == "Filter · 2" })
        XCTAssertEqual(model.document.scenes[0].activeControllerLayerIDs?.contains(copy.id), true, "the step joins the original's scenes")
        XCTAssertTrue(model.undo())
        XCTAssertNil(model.document.controller.layers.first { $0.name == "Filter · 2" })
        XCTAssertEqual(model.document.scenes[0].activeControllerLayerIDs?.contains(copy.id), false)
        // Card edits go through the lock: a locked step's border cannot move.
        let borders = model.document.controller.travelBorders(of: .r2)
        XCTAssertEqual(borders.count, 2)
        XCTAssertTrue(model.setControllerLayout(model.document.controller.updating(borders[0].lower) { $0.isLocked = true }))
        XCTAssertFalse(model.setControllerLayout(model.document.controller.movingTravelBorder(lower: borders[0].lower, upper: borders[0].upper, to: 0.5)))
    }

    /// LIVE-NATIV for the open trigger card: a full trigger sweep re-evaluates
    /// only the travel bar (at most once per whole percent), never the card or
    /// its inspector; the host layout count is reported.
    func testOpenTriggerCardLiveCost() throws {
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document, stage = model.controllerStage, display = fixture.root.display
        let pad = ControllerLayer(name: "Swell", color: .purple, element: .r2,
                                  routing: .init(target: .midiNote(channel: 3), program: .singleNote(note: 48, velocity: 90, transition: .retrigger)))
        XCTAssertTrue(model.setControllerLayout(ControllerDocument(layers: [pad]).splittingTravel(pad.id, into: 3)))
        stage.selection.openCard(.r2)
        let probe = ViewEvaluationProbe(); ViewEvaluationProbe.current = probe
        defer { ViewEvaluationProbe.current = nil; display.stop() }
        let view = RootLayoutCountingHost(rootView: ControllerComponentCard(instrument: model, stage: stage, element: .r2, display: display)
            .preferredColorScheme(.dark))
        view.frame = .init(x: 0, y: 0, width: 360, height: 560); view.wantsLayer = true
        let window = PresentingTestWindow(hosting: view, size: .init(width: 360, height: 560))
        defer { window.tearDown() }
        display.setVisible(true); display.start()
        view.layoutSubtreeIfNeeded(); view.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2)); display.read()
        probe.reset(); view.rootLayouts = 0
        var seen = Set<Int>()
        for step in 0...200 {
            let value = Double(step % 101) / 100 * (step > 100 ? -1 : 1) + (step > 100 ? 1 : 0)
            stage.setValue(.r2, value); seen.insert(Int((value * 100).rounded()))
            let deadline = Date().addingTimeInterval(0.5)
            while abs((display.frame?.controller.state.value(.r2) ?? -1) - value) > 1e-9 && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.002)); display.read()
            }
            view.layoutSubtreeIfNeeded(); view.displayIfNeeded()
        }
        let bars = probe.counts["controller.travelBar", default: 0]
        print("LIVE-NATIV card: travelBar=\(bars) card=\(probe.counts["controller.cardBody", default: 0]) inspector=\(probe.counts["controller.inspectorBody", default: 0]) rootLayouts=\(view.rootLayouts) values=201 distinctPercents=\(seen.count)")
        XCTAssertEqual(probe.counts["controller.cardBody", default: 0], 0, "live values never rebuild the card")
        XCTAssertEqual(probe.counts["controller.inspectorBody", default: 0], 0, "live values never rebuild the inspector")
        XCTAssertEqual(bars, 0, "the live line is native: no bar body per value")
        XCTAssertLessThanOrEqual(view.rootLayouts, 2, "live values must not lay out the card's host")
        let line = try XCTUnwrap(Self.find(TravelLiveLineView.self, in: view))
        XCTAssertGreaterThan(line.bounds.width, 100)
        defer {
            // Codex K-EDIT B: the same native view rebinds to another trigger at once.
            stage.setValue(.l2, 0.8)
            let deadline = Date().addingTimeInterval(0.5)
            while abs((display.frame?.controller.state.value(.l2) ?? -1) - 0.8) > 1e-9 && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.002)); display.read()
            }
            let x = { line.layer?.sublayers?.first?.frame.midX ?? -1 }
            line.observe(display, element: .l2)
            XCTAssertEqual(x(), 0.8 * line.bounds.width, accuracy: 0.5, "switching R2→L2 shows L2's value without a new report")
            stage.setValue(.r2, 0.3)
            let until = Date().addingTimeInterval(0.3)
            while Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.002)); display.read() }
            XCTAssertEqual(x(), 0.8 * line.bounds.width, accuracy: 0.5, "R2 no longer moves the line")
            stage.setValue(.l2, 0.5)
            let again = Date().addingTimeInterval(0.5)
            while abs(x() - 0.5 * line.bounds.width) > 0.5 && Date() < again { RunLoop.main.run(until: Date().addingTimeInterval(0.002)); display.read() }
            XCTAssertEqual(x(), 0.5 * line.bounds.width, accuracy: 0.5, "L2 moves it")
        }
        XCTAssertEqual(line.layer?.sublayers?.first?.frame.midX ?? -1, 0.01 * line.bounds.width, accuracy: 0.5,
                       "the line follows the sweep to its last value (1 %)")
    }

    /// Cost of one controller picture (operations, clipped operations, time):
    /// the plastic look must stay inside the live budget.
    func testControllerPictureCost() throws {
        var layout = ControllerAssistant.drums.applied(to: .empty, output: .midi(channel: 9))
        layout = ControllerAssistant.melody.applied(to: layout, output: .midi(channel: 0))
        var canvas = LiveCanvas(size: .init(width: 900, height: 460))
        ControllerPainter.paint(&canvas, layout: layout, display: .idle, simulated: .neutral, selected: nil)
        let ops = canvas.operations.count, clipped = canvas.operations.filter { $0.clip != nil }.count
        var still = LiveCanvas(size: .init(width: 900, height: 460))
        ControllerPainter.paintStatic(&still)
        print("CONTROLLER-PICTURE static ops=\(still.operations.count) clipped=\(still.operations.filter { $0.clip != nil }.count)")
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<200 {
            var c = LiveCanvas(size: .init(width: 900, height: 460))
            ControllerPainter.paint(&c, layout: layout, display: .idle, simulated: .neutral, selected: nil)
        }
        let micro = Double(DispatchTime.now().uptimeNanoseconds - start) / 200 / 1000
        print("CONTROLLER-PICTURE ops=\(ops) clipped=\(clipped) paint=\(Int(micro)) µs")
        XCTAssertLessThanOrEqual(ops, 120, "live picture: only what changes while playing")
        XCTAssertEqual(clipped, 0, "no masks on the live layer")
        // End to end on the native layer: paint + apply to the shape layers, a
        // played state alternating so every frame really changes.
        let view = LiveLayerView(); view.frame = .init(x: 0, y: 0, width: 900, height: 460); view.wantsLayer = true
        let window = PresentingTestWindow(hosting: view, size: .init(width: 900, height: 460)); defer { window.tearDown() }
        var flip = false
        view.paint = { canvas in
            ControllerPainter.paint(&canvas, layout: layout, display: .idle,
                                    simulated: flip ? .init(pressed: [.cross], values: [.r2: 0.7]) : .neutral, selected: nil)
        }
        view.needsDisplay = true; view.displayIfNeeded()
        let begin = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<200 { flip.toggle(); view.needsDisplay = true; view.displayIfNeeded(); CATransaction.flush() }
        let frame = Double(DispatchTime.now().uptimeNanoseconds - begin) / 200 / 1000
        print("CONTROLLER-PICTURE live frame=\(Int(frame)) µs (paint+apply) draws=\(view.drawCount)")
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews { if let match = find(type, in: child) { return match } }
        return nil
    }
    private func render<Content: View>(_ view: Content, width: Int, height: Int, name: String) throws {
        let host = NSHostingView(rootView: view.preferredColorScheme(.dark).background(StageTheme.workspace))
        host.appearance = NSAppearance(named: .darkAqua); host.wantsLayer = true
        host.frame = .init(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.15)); host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent(name))
    }
}
