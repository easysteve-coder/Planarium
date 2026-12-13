import XCTest
import PlanariumMIDI
import PlanariumRuntime
import PlanariumControllerCore
@testable import PlanariumApplication

/// 2e-2: the local stage profile — learned keys step presets and select
/// scene slots, once per press, skip the panic trigger, survive a restart
/// and a lost input.
@MainActor final class StageNavigationModelTests: XCTestCase {
    final class Input: MIDIClockSource, @unchecked Sendable {
        let receive: @Sendable (MIDIClockPacket) -> Void, lost: @Sendable () -> Void
        var closed = false
        init(_ r: @escaping @Sendable (MIDIClockPacket) -> Void, _ l: @escaping @Sendable () -> Void) { receive = r; lost = l }
        func close() { closed = true }
        func send(_ bytes: [UInt8]) { receive(.init(bytes: bytes, timestamp: 0, arrival: 0)) }
    }
    final class Devices: @unchecked Sendable {
        var inputs: [MIDITargetDescription] = [.init(id: 7, name: "FCB")]
        var opened: [Input] = []
        var changed: (@Sendable () -> Void)?
    }
    private func make(_ devices: Devices, _ store: UserDefaults) -> StageNavigationModel {
        StageNavigationModel(defaults: store, factory: { id, r, l in
            guard devices.inputs.contains(where: { $0.id == id }) else { return nil }
            let input = Input(r, l); devices.opened.append(input); return input
        }, candidates: { devices.inputs }, sourceChanges: { c in devices.changed = c; return RuntimeCancellation {} })
    }
    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

    func testLearnedKeysFireOncePerPressAndSkipThePanicTrigger() throws {
        let devices = Devices(), store = UserDefaults(suiteName: "test.stage.\(UUID())")!
        let stage = make(devices, store)
        var steps: [PresetControlStep] = [], slots: [Int] = []
        stage.stepPreset = { steps.append($0) }
        stage.selectSceneSlot = { slots.append($0) }
        stage.foreignReserved = { _ in [.init(channel: 0, message: .note(50))] }
        stage.start()
        XCTAssertEqual(stage.status, .unbound)
        stage.bind(devices.inputs[0])
        XCTAssertEqual(stage.status, .connected)
        func learn(_ action: StageAction, _ bytes: [UInt8]) {
            stage.learn(action); devices.opened.last!.send(bytes); settle()
        }
        stage.learn(.presetNext)
        devices.opened.last!.send([0x90, 50, 100]) // the panic key is never learned
        devices.opened.last!.send([0x90, 60, 100]); settle()
        XCTAssertEqual(stage.profile.keys[.presetNext], .init(channel: 0, message: .note(60)))
        learn(.presetPrevious, [0xB0, 80, 127])
        learn(.scene(3), [0xC0, 2])
        let input = devices.opened.last!
        input.send([0x90, 60, 100, 0x80, 60, 0, 0x90, 60, 100])
        input.send([0xB0, 80, 127, 80, 127, 80, 0, 80, 100])
        input.send([0xC0, 2, 2]); input.send([0x90, 50, 100])
        settle()
        XCTAssertEqual(steps, [.next, .next, .previous, .previous], "once per press; a controller only on rising to 64")
        XCTAssertEqual(slots, [3, 3], "every program change fires")

        // A key learned for another action moves there; the profile survives a restart.
        learn(.scene(1), [0x90, 60, 100])
        XCTAssertNil(stage.profile.keys[.presetNext])
        XCTAssertEqual(stage.profile.keys[.scene(1)], .init(channel: 0, message: .note(60)))
        stage.shutdown()
        let again = make(devices, store)
        again.start()
        XCTAssertEqual(again.profile, stage.profile)
        XCTAssertEqual(again.status, .connected)
        XCTAssertEqual(again.reservedAddresses(on: 7), Set(stage.profile.keys.values))
        XCTAssertEqual(again.reservedAddresses(on: 8), [])
        again.shutdown()
    }

    func testALostInputEndsLearningAndFiresNothingUntilItReturns() throws {
        let devices = Devices(), store = UserDefaults(suiteName: "test.stage.\(UUID())")!
        let stage = make(devices, store)
        var steps: [PresetControlStep] = []
        stage.stepPreset = { steps.append($0) }
        stage.start(); stage.bind(devices.inputs[0])
        stage.learn(.presetNext); devices.opened.last!.send([0x90, 60, 100]); settle()
        let first = devices.opened.last!
        stage.learn(.presetPrevious)
        devices.inputs = []
        first.lost(); settle()
        XCTAssertEqual(stage.status, .missing)
        XCTAssertNil(stage.learning, "a lost input ends learning")
        first.send([0x90, 60, 100]); settle()
        XCTAssertTrue(steps.isEmpty, "the lost route fires nothing")
        devices.inputs = [.init(id: 7, name: "FCB")]
        devices.changed?(); settle()
        XCTAssertEqual(stage.status, .connected)
        devices.opened.last!.send([0x90, 60, 100]); settle()
        XCTAssertEqual(steps, [.next])
        stage.shutdown()
    }

    /// Codex 2e-2 B: a press-only controller key fires on every message; an
    /// on/off one on every rise.
    func testAPressOnlyControllerKeyFiresOnEveryMessage() throws {
        let devices = Devices(), store = UserDefaults(suiteName: "test.stage.\(UUID())")!
        let stage = make(devices, store)
        var steps: [PresetControlStep] = []
        stage.stepPreset = { steps.append($0) }
        stage.start(); stage.bind(devices.inputs[0])
        stage.learn(.presetNext); devices.opened.last!.send([0xB0, 20, 127]); settle()
        devices.opened.last!.send([0xB0, 20, 0, 20, 127, 20, 127]); settle()
        XCTAssertEqual(steps.count, 1, "on/off: one rise, the repeated high is no new press")
        stage.setPressOnly(.presetNext, true)
        devices.opened.last!.send([0xB0, 20, 127, 20, 127]); settle()
        XCTAssertEqual(steps.count, 3, "press only: every message")
        stage.shutdown()
        let again = make(devices, store)
        XCTAssertEqual(again.profile.pressOnly, [.presetNext], "kept on this Mac")
        again.shutdown()
    }

    /// Codex 2e-2 C: a stored profile is used only whole and valid.
    func testAnInvalidStoredProfileIsResetVisibly() throws {
        let store = UserDefaults(suiteName: "test.stage.\(UUID())")!
        var bad = StageNavigationModel.Profile()
        bad.keys = [.scene(Int.min): .init(channel: 0, message: .note(60))]
        store.set(try JSONEncoder().encode(bad), forKey: StageNavigationModel.key)
        let stage = make(Devices(), store)
        XCTAssertEqual(stage.profile, .init())
        XCTAssertEqual(stage.notice, "The stored stage control was invalid and was reset")
        var twice = StageNavigationModel.Profile()
        twice.keys = [.scene(1): .init(channel: 0, message: .note(60)), .scene(2): .init(channel: 0, message: .note(60))]
        XCTAssertFalse(twice.isValid, "one key, one action")
        stage.shutdown()
    }

    /// Codex 2e-2 D: a press already on its way when another preset is loaded
    /// (menu, recovery) does nothing; the profile's own steps do not end it.
    func testAPressQueuedBeforeAnotherPresetLoadDoesNothing() throws {
        let devices = Devices(), store = UserDefaults(suiteName: "test.stage.\(UUID())")!
        let stage = make(devices, store)
        var steps: [PresetControlStep] = []
        stage.stepPreset = { _ in steps.append(.next); stage.presetReplacing() } // its own load replaces the preset too
        stage.start(); stage.bind(devices.inputs[0])
        stage.learn(.presetNext); devices.opened.last!.send([0x90, 60, 100]); settle()
        devices.opened.last!.send([0x90, 60, 100, 0x80, 60, 0, 0x90, 60, 100]) // two presses, queued
        stage.presetReplacing()                                                 // the menu loads another preset first
        settle()
        XCTAssertTrue(steps.isEmpty, "queued presses never act on the newly loaded preset")
        devices.opened.last!.send([0x90, 60, 100, 0x80, 60, 0, 0x90, 60, 100]); settle()
        XCTAssertEqual(steps.count, 2, "two fresh presses: two steps, the profile's own load does not cancel the second")
        stage.shutdown()
    }
}
