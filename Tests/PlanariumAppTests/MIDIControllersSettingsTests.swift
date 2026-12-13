import AppKit
import SwiftUI
import XCTest
import PlanariumApplication
import PlanariumControllerCore
import PlanariumDomain
import PlanariumMIDI
import PlanariumRuntime
@testable import Planarium

/// Settings tab "MIDI Controllers" (stage 2e-1): its editing rules against the
/// real compiler, editing through the instrument model, and the drawn states
/// wide and narrow. Images go to runs/midi-controllers.
@MainActor final class MIDIControllersSettingsTests: XCTestCase {
    private var directory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".agent_handoff/runs/midi-controllers")
    }
    private let addresses: [MIDIControlAddress] = [
        .init(channel: 0, message: .note(36)), .init(channel: 0, message: .controlChange(64)),
        .init(channel: 0, message: .programChange(3)), .init(channel: 0, message: .pitchBend),
    ]

    /// Whatever the page offers for an address — every reading, every kind,
    /// and switching the reading afterwards — the compiler accepts.
    func testEveryAssignmentThePageOffersCompiles() throws {
        for address in addresses {
            for mode in MIDIAssignmentEditing.modes(for: address) {
                for kind in MIDIAssignmentEditing.kinds(for: mode) {
                    var a = MIDIAssignmentEditing.make(address, mode: mode, output: .midi(channel: 0), color: .green)
                    a.routing = MIDIAssignmentEditing.routing(kind, mode: mode, output: .midi(channel: 0), keeping: a.routing)
                    XCTAssertNoThrow(try CompiledMIDIControllerLayout(.init(name: "x", assignments: [a]), sumEndpoint: nil),
                                     "\(address.displayName) \(mode) \(kind)")
                    for other in MIDIAssignmentEditing.modes(for: address) {
                        let switched = MIDIAssignmentEditing.setting(other, on: a)
                        XCTAssertNoThrow(try CompiledMIDIControllerLayout(.init(name: "x", assignments: [switched]), sumEndpoint: nil),
                                         "\(address.displayName) \(kind) \(mode)→\(other)")
                    }
                }
            }
        }
        // Counter check: the compiler does refuse a press that would hold a note.
        var held = MIDIAssignmentEditing.make(addresses[2], mode: .impulse, output: .midi(channel: 0), color: .green)
        held.routing = .init(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 100, transition: .retrigger))
        XCTAssertThrowsError(try CompiledMIDIControllerLayout(.init(name: "x", assignments: [held]), sumEndpoint: nil))
    }

    /// Codex 2e-1 C: changing the reading keeps the receiver of a controller
    /// (CC number, AU or arpeggiator parameter, bend, pressure) and the
    /// routing; back to a pedal restores the same meaning.
    func testChangingTheReadingKeepsTheReceiver() throws {
        let strip = UUID(), slot = UUID(), insert = UUID()
        let targets: [SpatialRoutingTarget] = [
            .midiCC(channel: 2, controller: 1), .midiPitchBend(channel: 0), .midiChannelPressure(channel: 0),
            .midiEffectParameter(stripID: strip, slotID: slot, parameter: ArpeggiatorModulationTarget.allCases[0]),
            .audioUnitParameter(.init(component: .init(componentType: 0x61756678, componentSubType: 0x66696c74, componentManufacturer: 0x74657374), address: 7, identifier: "cutoff",
                                      displayName: "Cutoff", stripID: strip, insertID: insert)),
        ]
        let cc = addresses[1]
        for target in targets {
            var a = MIDIAssignmentEditing.make(cc, mode: .continuous, output: .midi(channel: 0), color: .green)
            a.routing.target = target
            for mode in [MIDIControlMode.gate, .impulse] {
                let switched = MIDIAssignmentEditing.setting(mode, on: a)
                XCTAssertEqual(switched.routing.target, target, "\(target) → \(mode)")
                XCTAssertEqual(switched.routing.id, a.routing.id)
                let back = MIDIAssignmentEditing.setting(.continuous, on: switched)
                XCTAssertEqual(back.routing, a.routing, "\(target) → \(mode) → pedal")
            }
        }
        // A note becomes a controller only when it is read as a pedal.
        let note = MIDIAssignmentEditing.make(cc, mode: .gate, output: .midi(channel: 4), color: .green)
        let pedal = MIDIAssignmentEditing.setting(.continuous, on: note)
        XCTAssertEqual(ControllerAssignmentEditing.kind(of: pedal.routing), .control)
        XCTAssertEqual(pedal.routing.target.midiChannel, 4)
        XCTAssertNoThrow(try CompiledMIDIControllerLayout(.init(name: "x", assignments: [pedal]), sumEndpoint: nil))
    }

    func testALearnedPressBecomesANoteASceneOrAController() {
        func kind(_ a: MIDIControlAssignment) -> ControllerAssignmentKind { ControllerAssignmentEditing.kind(of: a.routing) }
        XCTAssertEqual(kind(MIDIAssignmentEditing.make(addresses[0], mode: .gate, output: .midi(channel: 0), color: .green)), .note)
        XCTAssertEqual(kind(MIDIAssignmentEditing.make(addresses[2], mode: .impulse, output: .midi(channel: 0), color: .green)), .scene)
        XCTAssertEqual(kind(MIDIAssignmentEditing.make(addresses[3], mode: .continuous, output: .midi(channel: 0), color: .green)), .control)
        XCTAssertEqual(MIDIAssignmentEditing.modes(for: addresses[2]), [.impulse], "a program change has no release")
    }

    func testSourcesAndAssignmentsEditAsUndoableDocumentChanges() throws {
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document
        let id = try XCTUnwrap(model.addMIDIController(name: "FCB"))
        XCTAssertEqual(model.document.midiControllers.map(\.name), ["FCB"])
        model.renameMIDIController(id, to: "FCB1010")
        let a = MIDIAssignmentEditing.make(addresses[0], mode: .gate, output: .midi(channel: 3), color: .green)
        XCTAssertTrue(model.updateMIDIAssignment(a, in: id))
        XCTAssertEqual(model.document.midiControllers.first?.assignments.map(\.id), [a.id])
        var bad = a; bad.mode = .impulse
        bad.routing.program = .singleNote(note: 60, velocity: 100, transition: .retrigger)
        XCTAssertFalse(model.updateMIDIAssignment(bad, in: id), "a plan that does not compile is refused")
        XCTAssertEqual(model.notice, "MIDI controller assignment rejected")
        XCTAssertEqual(model.document.midiControllers.first?.assignments, [a])
        model.removeMIDIAssignment(a.id, in: id)
        XCTAssertEqual(model.document.midiControllers.first?.assignments, [])
        model.undo()
        XCTAssertEqual(model.document.midiControllers.first?.assignments, [a], "undo brings it back")
        model.removeMIDIController(id)
        XCTAssertTrue(model.document.midiControllers.isEmpty)
    }

    func testDrawnStatesWideAndNarrow() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document
        final class Box: @unchecked Sendable { var receive: (@Sendable (MIDIClockPacket) -> Void)? }
        let box = Box()
        let inputs = MIDIControllerInputModel(defaults: UserDefaults(suiteName: "test.midiSettings.\(UUID())")!,
            factory: { _, receive, _ in box.receive = receive; return Closing() },
            candidates: { [.init(id: 7, name: "WIDI Uno"), .init(id: 8, name: "IAC Bus 1")] }, send: { _, _ in })
        defer { inputs.shutdown() }
        func view() -> some View { MIDIControllersSettingsView(instrument: model, inputs: inputs, stage: model.controllerStage) }
        for (width, height) in [(520, 300), (360, 300)] { try render(view(), width: width, height: height, name: "empty-\(width).png") }

        let fcb = try XCTUnwrap(model.addMIDIController(name: "FCB1010"))
        let spare = try XCTUnwrap(model.addMIDIController(name: "Keyboard"))
        inputs.setSources([fcb, spare])
        inputs.bind(fcb, to: .init(id: 7, name: "WIDI Uno"))
        for (i, address) in addresses.prefix(3).enumerated() {
            let mode = MIDIAssignmentEditing.modes(for: address).first!
            var a = MIDIAssignmentEditing.make(address, mode: mode, output: .midi(channel: 0), color: SpatialLayerColor.palette[i])
            if i == 1 { a = MIDIAssignmentEditing.setting(.continuous, on: a) }
            XCTAssertTrue(model.updateMIDIAssignment(a, in: fcb))
        }
        for (width, height) in [(520, 900), (360, 1000)] { try render(view(), width: width, height: height, name: "assigned-\(width).png") }
        inputs.learn(fcb) { _, _ in }
        XCTAssertEqual(inputs.learning, fcb)
        for (width, height) in [(520, 300), (360, 320)] { try render(view(), width: width, height: height, name: "learning-\(width).png") }
    }

    /// 2e-2: the stage control section unbound, with learned keys, learning.
    func testStageControlStatesWideAndNarrow() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        final class Box: @unchecked Sendable { var receive: (@Sendable (MIDIClockPacket) -> Void)? }
        let box = Box()
        let stage = StageNavigationModel(defaults: UserDefaults(suiteName: "test.stageSettings.\(UUID())")!,
            factory: { _, receive, _ in box.receive = receive; return Closing() },
            candidates: { [.init(id: 7, name: "WIDI Uno"), .init(id: 8, name: "IAC Bus 1")] })
        let footswitch = PanicFootswitchModel(defaults: UserDefaults(suiteName: "test.stageSettings.\(UUID())")!, factory: { _, _, _ in nil }, panic: {})
        defer { stage.shutdown(); footswitch.shutdown() }
        stage.start()
        func view() -> some View { StageNavigationSettings(stage: stage, footswitch: footswitch).padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
        for (width, height) in [(520, 520), (360, 560)] { try render(view(), width: width, height: height, name: "stage-unbound-\(width).png") }
        stage.bind(.init(id: 7, name: "WIDI Uno"))
        for (action, bytes) in [(StageAction.presetNext, [UInt8(0xC0), 0]), (.presetPrevious, [0xC0, 5]), (.scene(1), [0xC0, 1]), (.scene(2), [0xC0, 2])] {
            stage.learn(action); box.receive?(.init(bytes: bytes, timestamp: 0, arrival: 0))
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(stage.profile.keys.count, 4)
        stage.learn(.scene(3))
        for (width, height) in [(520, 520), (360, 560)] { try render(view(), width: width, height: height, name: "stage-keys-\(width).png") }
    }

    private final class Closing: MIDIClockSource, @unchecked Sendable { func close() {} }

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
