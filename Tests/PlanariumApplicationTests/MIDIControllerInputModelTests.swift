import XCTest
import PlanariumMIDI
import PlanariumRuntime
import PlanariumMusicCore
import PlanariumControllerCore
@testable import PlanariumApplication

/// MIDI source stage 2d: each bound source has its own input route and
/// session; "connected" comes before the first byte, a lost device ends its
/// session, a returning one starts a new session; bindings stay on this Mac.
@MainActor final class MIDIControllerInputModelTests: XCTestCase {
    final class Sent: @unchecked Sendable {
        let lock = NSLock(); var events: [(PlayingSourceID, MIDISourceEvent)] = []
        func add(_ id: PlayingSourceID, _ e: MIDISourceEvent) { lock.lock(); events.append((id, e)); lock.unlock() }
        var all: [MIDISourceEvent] { lock.lock(); defer { lock.unlock() }; return events.map(\.1) }
    }
    final class FakeInput: MIDIClockSource, @unchecked Sendable {
        let receive: @Sendable (MIDIClockPacket) -> Void, lost: @Sendable () -> Void
        var closed = false
        init(receive: @escaping @Sendable (MIDIClockPacket) -> Void, lost: @escaping @Sendable () -> Void) { self.receive = receive; self.lost = lost }
        func close() { closed = true }
    }
    final class Devices: @unchecked Sendable {
        var inputs: [MIDITargetDescription] = []
        var opened: [(Int32, FakeInput)] = []
        var changed: (@Sendable () -> Void)?
        /// Bytes the device sends while it is being opened (CoreMIDI may deliver at once).
        var burst: [UInt8]?
    }
    private let source = UUID(uuidString: "2D000000-0000-0000-0000-0000000000A1")!

    private func make(_ devices: Devices, _ sent: Sent, defaults: UserDefaults,
                      reserved: @escaping @MainActor (Int32) -> Set<MIDIControlAddress> = { _ in [] }) -> MIDIControllerInputModel {
        MIDIControllerInputModel(defaults: defaults, factory: { id, receive, lost in
            guard devices.inputs.contains(where: { $0.id == id }) else { return nil }
            let input = FakeInput(receive: receive, lost: lost)
            if let burst = devices.burst { receive(.init(bytes: burst, timestamp: 0, arrival: 0)) }
            devices.opened.append((id, input)); return input
        }, candidates: { devices.inputs }, sourceChanges: { changed in
            devices.changed = changed; return RuntimeCancellation {}
        }, reservedOn: reserved, send: { sent.add($0, $1) })
    }
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "test.midiControllers.\(UUID())")! }
    private func session(_ e: MIDISourceEvent) -> UUID? {
        switch e { case .connected(let s, _), .disconnected(let s): return s; case .bytes(let s, _, _): return s }
    }
    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

    func testBindConnectsBeforeBytesLossEndsTheSessionAndReturnStartsANewOne() throws {
        let devices = Devices(), sent = Sent(), store = defaults()
        devices.inputs = [.init(id: 7, name: "UnO2 WLAN")]
        devices.burst = [0xB0, 7, 64]
        let model = make(devices, sent, defaults: store)
        model.setSources([source])
        XCTAssertEqual(model.status[source], .unbound)
        model.bind(source, to: .init(id: 7, name: "UnO2 WLAN"))
        XCTAssertEqual(model.status[source], .connected)
        let first = try XCTUnwrap(devices.opened.last?.1)
        devices.burst = nil
        first.receive(.init(bytes: [0x90, 36, 100], timestamp: 0, arrival: 1))
        guard case .connected(let s1, _) = sent.all.first, case .bytes(let b1, let bytes, _) = sent.all.last else { return XCTFail("\(sent.all)") }
        XCTAssertEqual(s1, b1); XCTAssertEqual(bytes, [0x90, 36, 100])
        guard case .bytes(let early, let burst, _) = sent.all[1] else { return XCTFail("\(sent.all)") }
        XCTAssertEqual(early, s1, "a byte during opening already belongs to the announced session")
        XCTAssertEqual(burst, [0xB0, 7, 64])

        // WLAN gone: the session ends at once, Main marks the source missing.
        devices.inputs = []
        first.lost()
        XCTAssertEqual(sent.all.last, .disconnected(session: s1))
        settle()
        XCTAssertEqual(model.status[source], .missing)
        XCTAssertTrue(first.closed)

        // Back: a new session, opened before its bytes.
        devices.inputs = [.init(id: 7, name: "UnO2 WLAN")]
        devices.changed?()
        settle()
        XCTAssertEqual(model.status[source], .connected)
        guard case .connected(let s2, _) = sent.all.last else { return XCTFail("\(sent.all)") }
        XCTAssertNotEqual(s1, s2)

        // The binding is local and survives a new model (a restart).
        let again = make(devices, Sent(), defaults: store)
        again.setSources([source])
        XCTAssertEqual(again.status[source], .connected)
        XCTAssertEqual(again.bindings[source], .init(uniqueID: 7, name: "UnO2 WLAN"))
        again.shutdown(); model.shutdown()
    }

    func testRemovalFromTheDocumentAndUnbindCloseTheRoute() throws {
        let devices = Devices(), sent = Sent()
        devices.inputs = [.init(id: 7, name: "FCB")]
        let model = make(devices, sent, defaults: defaults())
        model.setSources([source]); model.bind(source, to: devices.inputs[0])
        let input = try XCTUnwrap(devices.opened.last?.1)
        model.unbind(source)
        XCTAssertTrue(input.closed)
        guard case .disconnected = sent.all.last else { return XCTFail() }
        XCTAssertEqual(model.status[source], .unbound)
        model.bind(source, to: devices.inputs[0])
        let second = try XCTUnwrap(devices.opened.last?.1)
        model.setSources([])
        XCTAssertTrue(second.closed, "a source no longer in the document closes its input")
        XCTAssertNil(model.status[source])
        // A late loss of the closed route changes nothing.
        let count = sent.all.count
        second.lost(); settle()
        XCTAssertNil(model.status[source])
        XCTAssertEqual(sent.all.count, count + 1, "only the (ignored) end of the old session")
    }

    func testANewIDIsFoundByAUniqueNameButNeverByAnAmbiguousOne() {
        let devices = Devices(), store = defaults()
        let binding = MIDIControllerBinding(uniqueID: 7, name: "FCB")
        store.set(try? JSONEncoder().encode(binding), forKey: MIDIControllerInputModel.key(source))
        devices.inputs = [.init(id: 9, name: "FCB")]
        let model = make(devices, Sent(), defaults: store)
        model.setSources([source])
        XCTAssertEqual(model.status[source], .connected)
        XCTAssertEqual(devices.opened.last?.0, 9)
        model.shutdown()
        devices.inputs = [.init(id: 9, name: "FCB"), .init(id: 10, name: "FCB")]
        let ambiguous = make(devices, Sent(), defaults: store)
        ambiguous.setSources([source])
        XCTAssertEqual(ambiguous.status[source], .missing, "two inputs of that name: no guess")
    }

    /// Codex 2d C: the device returns and its "added" notice reaches Main
    /// before the cleanup of its loss: the source still reconnects.
    func testAQuickReturnAnnouncedBeforeTheLossCleanupStillReconnects() throws {
        let devices = Devices(), sent = Sent()
        devices.inputs = [.init(id: 7, name: "FCB")]
        let model = make(devices, sent, defaults: defaults())
        model.setSources([source]); model.bind(source, to: devices.inputs[0])
        let first = try XCTUnwrap(devices.opened.last?.1)
        guard case .connected(let s1, _) = sent.all.first else { return XCTFail() }
        devices.changed?()      // the return notice reaches Main first …
        first.lost()            // … before the cleanup of the loss
        settle()
        XCTAssertEqual(model.status[source], .connected)
        XCTAssertEqual(devices.opened.count, 2, "a new route")
        guard case .connected(let s2, _) = sent.all.last else { return XCTFail("\(sent.all)") }
        XCTAssertNotEqual(s1, s2)
        // A repeated loss of the old route closes nothing new.
        first.lost(); settle()
        XCTAssertEqual(model.status[source], .connected)
        XCTAssertFalse(devices.opened[1].1.closed)
        model.shutdown()
    }

    /// Codex 2d B: the panic trigger on the bound input is reserved in the
    /// session; learning another trigger opens a new session with it.
    func testThePanicTriggerOfTheSameInputIsReservedAndFollowsItsChange() throws {
        let devices = Devices(), sent = Sent()
        devices.inputs = [.init(id: 7, name: "FCB"), .init(id: 8, name: "Other")]
        var reserved: [Int32: Set<MIDIControlAddress>] = [7: [.init(channel: 0, message: .note(36))]]
        let model = make(devices, sent, defaults: defaults(), reserved: { reserved[$0] ?? [] })
        model.setSources([source]); model.bind(source, to: devices.inputs[0])
        guard case .connected(_, let r1) = sent.all.last else { return XCTFail() }
        XCTAssertEqual(r1, [.init(channel: 0, message: .note(36))])
        let count = sent.all.count
        model.reservationsChanged()
        XCTAssertEqual(sent.all.count, count, "unchanged reservation: the session stays")
        reserved[7] = [.init(channel: 0, message: .controlChange(64))]
        model.reservationsChanged()
        guard case .connected(_, let r2) = sent.all.last else { return XCTFail() }
        XCTAssertEqual(r2, [.init(channel: 0, message: .controlChange(64))])
        model.shutdown()
    }

    func testTheLearnedPanicTriggerBecomesAnAddressOnlyOnItsInput() throws {
        let store = defaults()
        let empty = PanicFootswitchModel(defaults: store, factory: { _, _, _ in nil }, panic: {})
        XCTAssertEqual(empty.reservedAddresses(on: 0), [], "nothing learned")
        empty.shutdown()
        store.set(7, forKey: "panicFootswitch.source")
        store.set(try JSONEncoder().encode(PanicFootswitchTrigger(status: 0x92, number: 36, value: 100)!), forKey: "panicFootswitch.trigger")
        let note = PanicFootswitchModel(defaults: store, factory: { _, _, _ in nil }, panic: {})
        XCTAssertEqual(note.reservedAddresses(on: 7), [.init(channel: 2, message: .note(36))])
        XCTAssertEqual(note.reservedAddresses(on: 8), [], "another input keeps its key")
        note.shutdown()
        store.set(try JSONEncoder().encode(PanicFootswitchTrigger(status: 0xB0, number: 64, value: 127)!), forKey: "panicFootswitch.trigger")
        let cc = PanicFootswitchModel(defaults: store, factory: { _, _, _ in nil }, panic: {})
        XCTAssertEqual(cc.reservedAddresses(on: 7), [.init(channel: 0, message: .controlChange(64))])
        cc.shutdown()
    }

    /// 2e-1: learning takes the next press on the bound input (address and a
    /// suggested mode), skips releases and the panic trigger, understands
    /// running status across packets, and ends with the route.
    func testLearningTakesTheNextPressAndSkipsReleasesAndThePanicTrigger() throws {
        let devices = Devices(), sent = Sent()
        devices.inputs = [.init(id: 7, name: "FCB")]
        let model = make(devices, sent, defaults: defaults(), reserved: { _ in [.init(channel: 0, message: .note(36))] })
        model.setSources([source]); model.bind(source, to: devices.inputs[0])
        let input = try XCTUnwrap(devices.opened.last?.1)
        var learned: [(MIDIControlAddress, MIDIControlMode)] = []
        func learn() { model.learn(source) { learned.append(($0, $1)) } }
        learn()
        XCTAssertEqual(model.learning, source)
        input.receive(.init(bytes: [0x80, 40, 0], timestamp: 0, arrival: 0))   // a release
        input.receive(.init(bytes: [0x90, 36, 100], timestamp: 0, arrival: 0)) // the panic key
        input.receive(.init(bytes: [0xC1, 4], timestamp: 0, arrival: 0))
        settle()
        XCTAssertEqual(learned.map(\.0), [.init(channel: 1, message: .programChange(4))])
        XCTAssertEqual(learned.map(\.1), [.impulse])
        XCTAssertNil(model.learning)
        input.receive(.init(bytes: [0xC1, 5], timestamp: 0, arrival: 0)); settle()
        XCTAssertEqual(learned.count, 1, "one press per learning")

        learn()
        input.receive(.init(bytes: [0xB2], timestamp: 0, arrival: 0))
        input.receive(.init(bytes: [7, 90], timestamp: 0, arrival: 0)); settle()
        XCTAssertEqual(learned.last?.0, .init(channel: 2, message: .controlChange(7)))
        XCTAssertEqual(learned.last?.1, .continuous, "a value in between: a pedal")
        learn()
        input.receive(.init(bytes: [0xB0, 80, 127], timestamp: 0, arrival: 0)); settle()
        XCTAssertEqual(learned.last?.1, .gate, "0/127: a switch")
        learn()
        input.receive(.init(bytes: [0xE0, 0, 64], timestamp: 0, arrival: 0)); settle()
        XCTAssertEqual(learned.last?.1, .continuous)

        learn()
        model.unbind(source)
        XCTAssertNil(model.learning, "learning ends with the route")
        input.receive(.init(bytes: [0x90, 50, 100], timestamp: 0, arrival: 0)); settle()
        XCTAssertEqual(learned.count, 4)
        model.shutdown()
    }

    /// Codex 2e-1 A/B: a cancelled attempt never delivers into a new one on
    /// the same route; a lost device ends its attempt, a returning one does
    /// not appear to be learning.
    func testACancelledOrLostLearningAttemptNeverDelivers() throws {
        let devices = Devices(), sent = Sent()
        devices.inputs = [.init(id: 7, name: "FCB")]
        let model = make(devices, sent, defaults: defaults())
        model.setSources([source]); model.bind(source, to: devices.inputs[0])
        let input = try XCTUnwrap(devices.opened.last?.1)
        var a: [MIDIControlAddress] = [], b: [MIDIControlAddress] = []
        model.learn(source) { addr, _ in a.append(addr) }
        input.receive(.init(bytes: [0x90, 40, 100], timestamp: 0, arrival: 0)) // A's result is queued …
        model.cancelLearning()                                                  // … cancelled …
        model.learn(source) { addr, _ in b.append(addr) }                        // … and B starts, before Main runs
        settle()
        XCTAssertTrue(a.isEmpty, "the cancelled attempt delivers nothing")
        XCTAssertEqual(model.learning, source, "B still waits")
        input.receive(.init(bytes: [0x90, 41, 100], timestamp: 0, arrival: 0)); settle()
        XCTAssertEqual(b, [.init(channel: 0, message: .note(41))])

        model.learn(source) { addr, _ in b.append(addr) }
        devices.inputs = []
        input.lost(); settle()
        XCTAssertNil(model.learning, "the lost device ends its attempt")
        devices.inputs = [.init(id: 7, name: "FCB")]
        devices.changed?(); settle()
        XCTAssertEqual(model.status[source], .connected)
        XCTAssertNil(model.learning, "the returning device is not learning")
        input.receive(.init(bytes: [0x90, 42, 100], timestamp: 0, arrival: 0)); settle()
        XCTAssertEqual(b.count, 1)
        let back = try XCTUnwrap(devices.opened.last?.1)
        model.learn(source) { addr, _ in b.append(addr) }
        back.receive(.init(bytes: [0x90, 43, 100], timestamp: 0, arrival: 0)); settle()
        XCTAssertEqual(b.last, .init(channel: 0, message: .note(43)), "a new attempt works")
        model.shutdown()
    }
}
