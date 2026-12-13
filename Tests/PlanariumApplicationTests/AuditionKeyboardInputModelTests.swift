import XCTest
import PlanariumMIDI
import PlanariumRuntime
import PlanariumMusicCore
import PlanariumControllerCore
@testable import PlanariumApplication

/// R4c: the audition keyboard's input is local, plays as `.audition`, and is
/// exclusive against the MIDI controller sources; taking an input closes the
/// controller source there before the keyboard opens it.
@MainActor final class AuditionKeyboardInputModelTests: XCTestCase {
    typealias Fakes = MIDIControllerInputModelTests
    private let source = UUID(uuidString: "4C000000-0000-0000-0000-0000000000C1")!
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "test.audition.\(UUID())")! }

    private func factory(_ devices: Fakes.Devices) -> MIDIClockSourceFactory {
        { id, receive, lost in
            guard devices.inputs.contains(where: { $0.id == id }) else { return nil }
            let input = Fakes.FakeInput(receive: receive, lost: lost)
            devices.opened.append((id, input)); return input
        }
    }
    private func rig(_ devices: Fakes.Devices, _ sent: Fakes.Sent, store: UserDefaults = UserDefaults(suiteName: "test.audition.\(UUID())")!,
                     reserved: @escaping @MainActor (Int32) -> Set<MIDIControlAddress> = { _ in [] })
        -> (AuditionKeyboardInputModel, MIDIControllerInputModel) {
        let audition = AuditionKeyboardInputModel(defaults: store, factory: factory(devices), candidates: { devices.inputs },
            sourceChanges: { changed in devices.changed = changed; return RuntimeCancellation {} }, reservedOn: reserved, send: { sent.add($0, $1) })
        let controllers = MIDIControllerInputModel(defaults: defaults(), factory: factory(devices), candidates: { devices.inputs },
            send: { sent.add($0, $1) })
        controllers.exclusive = { [weak audition] in audition?.exclusiveEndpoint }
        audition.onExclusiveChange = { [weak controllers] in controllers?.exclusionChanged() }
        return (audition, controllers)
    }
    private func label(_ e: (PlayingSourceID, MIDISourceEvent)) -> String {
        let who = e.0 == .audition ? "audition" : "source"
        switch e.1 {
        case .connected: return "\(who) on"
        case .disconnected: return "\(who) off"
        case .bytes(_, let b, _): return "\(who) \(b)"
        }
    }

    func testTheKeyboardPlaysAsAuditionAndIsFoundAgainAfterALoss() throws {
        let devices = Fakes.Devices(), sent = Fakes.Sent(), store = defaults()
        devices.inputs = [.init(id: 5, name: "Keys")]
        let reserved: Set<MIDIControlAddress> = [.init(channel: 0, message: .note(36))]
        let (audition, _) = rig(devices, sent, store: store, reserved: { $0 == 5 ? reserved : [] })
        audition.start()
        XCTAssertEqual(audition.status, .unbound)
        audition.bind(.init(id: 5, name: "Keys"))
        XCTAssertEqual(audition.status, .connected)
        guard case .connected(_, let passed)? = sent.events.last?.1 else { return XCTFail("connected first") }
        XCTAssertEqual(passed, reserved, "the panic trigger and stage keys are never played")
        devices.opened.last?.1.receive(.init(bytes: [0x90, 60, 90], timestamp: 0, arrival: 1))
        XCTAssertEqual(sent.events.suffix(2).map(label), ["audition on", "audition [144, 60, 90]"])
        devices.inputs = []
        devices.opened.last?.1.lost()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(audition.status, .missing)
        XCTAssertEqual(sent.events.last.map(label), "audition off")
        devices.inputs = [.init(id: 9, name: "Keys")]
        devices.changed?(); RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(audition.status, .connected, "found again by its name")
        // Kept on this Mac.
        let (again, _) = rig(devices, Fakes.Sent(), store: store)
        XCTAssertEqual(again.binding?.name, "Keys")
        audition.unbind()
        XCTAssertEqual(audition.status, .unbound)
        XCTAssertEqual(sent.events.last.map(label), "audition off")
    }

    func testTakingAnInputClosesTheControllerSourceThereFirstAndGivingItBackReopensIt() throws {
        let devices = Fakes.Devices(), sent = Fakes.Sent()
        devices.inputs = [.init(id: 5, name: "Keys"), .init(id: 6, name: "Pads")]
        let (audition, controllers) = rig(devices, sent)
        controllers.setSources([source])
        controllers.bind(source, to: .init(id: 5, name: "Keys"))
        XCTAssertEqual(controllers.status[source], .connected)
        let start = sent.events.count
        audition.bind(.init(id: 5, name: "Keys"))
        XCTAssertEqual(sent.events.dropFirst(start).map(label), ["source off", "audition on"], "old binding off first, then the new one on")
        XCTAssertEqual(controllers.status[source], .reservedForAudition)
        controllers.bind(source, to: .init(id: 5, name: "Keys"))
        XCTAssertEqual(controllers.status[source], .reservedForAudition, "no double binding")
        let moved = sent.events.count
        audition.bind(.init(id: 6, name: "Pads"))
        XCTAssertEqual(sent.events.dropFirst(moved).map(label), ["audition off", "source on", "audition on"])
        XCTAssertEqual(controllers.status[source], .connected)
        audition.unbind()
        XCTAssertEqual(controllers.status[source], .connected, "another input: untouched")
    }

    // MARK: Codex R4c A/B: automatic resolution

    final class Observers: @unchecked Sendable {
        var all: [@Sendable () -> Void] = []
        func fire(reversed: Bool) { for o in (reversed ? all.reversed() : all) { o() } }
    }
    private func wired(_ devices: Fakes.Devices, _ sent: Fakes.Sent, _ observers: Observers, auditionStore: UserDefaults,
                       stageStore: UserDefaults? = nil) -> (AuditionKeyboardInputModel, MIDIControllerInputModel, StageNavigationModel) {
        let changes: MIDIClockSourceChanges = { changed in observers.all.append(changed); return RuntimeCancellation {} }
        let stage = StageNavigationModel(defaults: stageStore ?? defaults(), factory: factory(devices), candidates: { devices.inputs }, sourceChanges: changes)
        let audition = AuditionKeyboardInputModel(defaults: auditionStore, factory: factory(devices), candidates: { devices.inputs },
            sourceChanges: changes, reservedOn: { [weak stage] in stage?.reservedAddresses(on: $0) ?? [] }, send: { sent.add($0, $1) })
        let controllers = MIDIControllerInputModel(defaults: defaults(), factory: factory(devices), candidates: { devices.inputs },
            sourceChanges: changes, reservedOn: { [weak stage] in stage?.reservedAddresses(on: $0) ?? [] }, send: { sent.add($0, $1) })
        controllers.exclusive = { [weak audition] in audition?.exclusiveEndpoint }
        audition.onExclusiveChange = { [weak controllers] in controllers?.exclusionChanged() }
        stage.onReservationChange = { [weak controllers, weak audition] in controllers?.reservationsChanged(); audition?.reservationsChanged() }
        return (audition, controllers, stage)
    }
    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    private func store(_ binding: MIDIControllerBinding) -> UserDefaults {
        let d = defaults(); d.set(try? JSONEncoder().encode(binding), forKey: AuditionKeyboardInputModel.key); return d
    }
    /// Open routes per endpoint (not closed).
    private func openRoutes(_ devices: Fakes.Devices) -> [Int32: Int] {
        devices.opened.filter { !$0.1.closed }.reduce(into: [:]) { $0[$1.0, default: 0] += 1 }
    }

    /// A: the original id returns beside the open fallback: the keyboard keeps
    /// its route and its exclusion; the controller source there stays closed.
    func testTheOriginalIdReturningBesideTheFallbackMovesNoExclusion() throws {
        for reversed in [false, true] {
            let devices = Fakes.Devices(), sent = Fakes.Sent(), observers = Observers()
            devices.inputs = [.init(id: 9, name: "Keys")]
            let (audition, controllers, _) = wired(devices, sent, observers, auditionStore: store(.init(uniqueID: 5, name: "Keys")))
            audition.start()
            XCTAssertEqual(audition.exclusiveEndpoint, 9, "fallback by name")
            controllers.setSources([source]); controllers.bind(source, to: .init(id: 9, name: "Keys"))
            XCTAssertEqual(controllers.status[source], .reservedForAudition)
            devices.inputs = [.init(id: 9, name: "Keys"), .init(id: 5, name: "Keys")]
            observers.fire(reversed: reversed); settle()
            XCTAssertEqual(audition.exclusiveEndpoint, 9, "the exclusion stays with the open route")
            XCTAssertEqual(controllers.status[source], .reservedForAudition)
            XCTAssertEqual(openRoutes(devices)[9], 1, "one musical route on the input (reversed: \(reversed))")
        }
    }

    /// A: the keyboard's device is lost and it falls back by name onto an input
    /// a controller source has open: that source closes before the keyboard opens.
    func testAFallbackOntoAControllersOpenInputClosesTheControllerFirst() throws {
        for reversed in [false, true] {
            let devices = Fakes.Devices(), sent = Fakes.Sent(), observers = Observers()
            devices.inputs = [.init(id: 5, name: "Keys"), .init(id: 9, name: "Pads")]
            let (audition, controllers, _) = wired(devices, sent, observers, auditionStore: store(.init(uniqueID: 5, name: "Keys")))
            audition.start()
            controllers.setSources([source]); controllers.bind(source, to: .init(id: 9, name: "Pads"))
            XCTAssertEqual(controllers.status[source], .connected)
            // 5 goes; 9 is renamed "Keys" (the only one now): the keyboard falls back onto it.
            devices.inputs = [.init(id: 9, name: "Keys")]
            let start = sent.events.count
            devices.opened.first { $0.0 == 5 }?.1.lost(); settle()
            observers.fire(reversed: reversed); settle()
            let order = sent.events.dropFirst(start).map(label)
            let sourceOff = try XCTUnwrap(order.firstIndex(of: "source off"), "\(order)")
            let auditionOn = try XCTUnwrap(order.lastIndex(of: "audition on"), "\(order)")
            XCTAssertLessThan(sourceOff, auditionOn, "controller off before the keyboard opens (reversed: \(reversed))")
            XCTAssertEqual(audition.exclusiveEndpoint, 9)
            XCTAssertEqual(controllers.status[source], .reservedForAudition)
            XCTAssertEqual(openRoutes(devices)[9], 1)
        }
    }

    /// B: the stage loses its input and finds a same-named one the keyboard
    /// plays on: the keyboard opens a new session with the stage key reserved
    /// before the stage arms; other notes stay free.
    func testTheStageFallingBackOntoTheKeyboardsInputReservesItsKeysThereFirst() throws {
        let devices = Fakes.Devices(), sent = Fakes.Sent(), observers = Observers()
        devices.inputs = [.init(id: 5, name: "Keys"), .init(id: 9, name: "Keys")]
        let stageStore = defaults()
        var profile = StageNavigationModel.Profile()
        profile.input = .init(uniqueID: 5, name: "Keys")
        profile.keys = [.scene(1): .init(channel: 0, message: .note(60))]
        stageStore.set(try JSONEncoder().encode(profile), forKey: StageNavigationModel.key)
        let (audition, _, stage) = wired(devices, sent, observers, auditionStore: store(.init(uniqueID: 9, name: "Keys")), stageStore: stageStore)
        stage.start(); audition.start()
        guard case .connected(_, let before)? = sent.events.last(where: { $0.0 == .audition })?.1 else { return XCTFail() }
        XCTAssertTrue(before.isEmpty, "the stage is on 5")
        devices.inputs = [.init(id: 9, name: "Keys")]
        let opened = devices.opened.count
        devices.opened.first { $0.0 == 5 }?.1.lost(); settle()
        guard case .connected(_, let after)? = sent.events.last(where: { $0.0 == .audition })?.1 else { return XCTFail() }
        XCTAssertEqual(after, [.init(channel: 0, message: .note(60))], "a new session with the stage key reserved")
        XCTAssertFalse(after.contains(.init(channel: 0, message: .note(61))))
        // The keyboard's new route opened before the stage's.
        let newRoutes = devices.opened.dropFirst(opened).map(\.0)
        XCTAssertEqual(newRoutes, [9, 9], "keyboard reopened, then the stage armed")
        XCTAssertEqual(stage.status, .connected)
    }

    /// Codex R4c rest: binding a device that is not there gives the old input back.
    func testBindingAMissingDeviceGivesTheOldInputBack() throws {
        let devices = Fakes.Devices(), sent = Fakes.Sent()
        devices.inputs = [.init(id: 5, name: "Keys")]
        let (audition, controllers) = rig(devices, sent)
        controllers.setSources([source]); controllers.bind(source, to: .init(id: 5, name: "Keys"))
        audition.bind(.init(id: 5, name: "Keys"))
        XCTAssertEqual(controllers.status[source], .reservedForAudition)
        audition.bind(.init(id: 7, name: "Gone"))
        XCTAssertEqual(audition.status, .missing)
        XCTAssertNil(audition.exclusiveEndpoint)
        XCTAssertEqual(controllers.status[source], .connected, "the old input is free again")
    }
}
