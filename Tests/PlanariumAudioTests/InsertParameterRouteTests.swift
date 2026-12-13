import XCTest
import PlanariumDomain
@testable import PlanariumAudio

/// P-A (owner 18.11.2026): a parameter target with an insert slot id reaches
/// exactly that insert through the strip's one port; the instrument target is
/// unchanged; a removed or replaced slot is never served by another one.
final class InsertParameterRouteTests: XCTestCase {
    @MainActor private func target(_ insert: UUID?, sub: UInt32, strip: UUID, address: UInt64 = 7) -> SpatialAudioUnitParameterTarget {
        .init(component: identity(sub, instrument: insert == nil), address: address, identifier: "p", displayName: "P", stripID: strip, insertID: insert)
    }

    @MainActor func testTwoEqualInsertsAreAddressedBySlotAndSurviveReordering() throws {
        let h = try Harness(); defer { h.finish() }
        let recorderA = ParameterRecorder(), recorderB = ParameterRecorder()
        let a = InstrumentInsert(id: UUID(), plugin: plugin(3, instrument: false)), b = InstrumentInsert(id: UUID(), plugin: plugin(3, instrument: false))
        h.host.apply(.init(instrument: plugin(), inserts: [a, b]))
        let ua = h.unit(), ub = h.unit(), ui = h.unit()
        ua.parameterRecorder = recorderA; ub.parameterRecorder = recorderB
        h.components.succeed(0, ua); h.components.succeed(1, ub); h.components.succeed(2, ui)
        try h.host.start()
        let port = try XCTUnwrap(h.runtime.schedules[try XCTUnwrap(h.host.instrument).id])
        let strip = h.host.channel.id
        XCTAssertEqual(port.scheduleParameter(target(a.id, sub: 3, strip: strip), normalizedValue: 0.25), .sent)
        XCTAssertEqual(recorderA.received.map(\.value), [0.25]); XCTAssertTrue(recorderB.received.isEmpty, "only A")
        h.host.apply(.init(instrument: plugin(), inserts: [b, a]))
        XCTAssertEqual(port.scheduleParameter(target(a.id, sub: 3, strip: strip), normalizedValue: 0.5), .sent)
        XCTAssertEqual(recorderA.received.map(\.value), [0.25, 0.5], "reordering keeps the receiver")
        XCTAssertEqual(port.scheduleParameter(target(nil, sub: 1, strip: strip), normalizedValue: 0.5), .sent, "the instrument as before")
        XCTAssertEqual(port.scheduleParameter(target(UUID(), sub: 3, strip: strip), normalizedValue: 0.5), .unbound, "an unknown slot")
        XCTAssertEqual(port.scheduleParameter(target(a.id, sub: 9, strip: strip), normalizedValue: 0.5), .unbound, "a component mismatch")
    }

    /// Removing a running insert fades first; until then the old chain (and its
    /// route) stays live, afterwards the slot is gone.
    @MainActor private func settleFade(_ h: Harness) async throws {
        guard h.graph.transitionSilent else { return }
        h.graph.reportFadeReached()
        for _ in 0..<200 where h.graph.transitionSilent { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertFalse(h.graph.transitionSilent)
    }

    @MainActor func testARemovedOrReplacedSlotIsNeverServedByAnother() async throws {
        let h = try Harness(); defer { h.finish() }
        let first = ParameterRecorder(), second = ParameterRecorder()
        let a = InstrumentInsert(id: UUID(), plugin: plugin(3, instrument: false)), b = InstrumentInsert(id: UUID(), plugin: plugin(3, instrument: false))
        h.host.apply(.init(instrument: plugin(), inserts: [a, b]))
        let ua = h.unit(), ub = h.unit()
        ua.parameterRecorder = first; ub.parameterRecorder = second
        h.components.succeed(0, ua); h.components.succeed(1, ub); h.components.succeed(2, h.unit())
        try h.host.start()
        let port = try XCTUnwrap(h.runtime.schedules[try XCTUnwrap(h.host.instrument).id])
        let strip = h.host.channel.id
        h.host.apply(.init(instrument: plugin(), inserts: [b]))
        try await settleFade(h)
        XCTAssertEqual(port.scheduleParameter(target(a.id, sub: 3, strip: strip), normalizedValue: 0.3), .unbound, "removed: not B")
        XCTAssertTrue(second.received.isEmpty)
        // The same slot id with another effect: only after the new one has loaded.
        let replaced = InstrumentInsert(id: b.id, plugin: plugin(5, instrument: false))
        h.host.apply(.init(instrument: plugin(), inserts: [replaced]))
        try await settleFade(h)
        XCTAssertEqual(port.scheduleParameter(target(b.id, sub: 3, strip: strip), normalizedValue: 0.3), .unbound, "old effect gone")
        let fresh = ParameterRecorder(), uc = h.unit(); uc.parameterRecorder = fresh
        h.components.succeed(h.components.requests.count - 1, uc)
        try await settleFade(h) // wiring the new effect in fades too
        XCTAssertEqual(port.scheduleParameter(target(b.id, sub: 5, strip: strip), normalizedValue: 0.3), .sent)
        XCTAssertEqual(fresh.received.map(\.value), [0.3]); XCTAssertTrue(second.received.isEmpty)
    }

    @MainActor func testAStateRestoreTakesAFreshSnapshotWithoutRebindingTheNotePort() throws {
        let h = try Harness(); defer { h.finish() }
        let recorder = ParameterRecorder()
        var a = InstrumentInsert(id: UUID(), plugin: plugin(3, instrument: false, state: 1))
        h.host.apply(.init(instrument: plugin(), inserts: [a]))
        let ua = h.unit(); ua.parameterRecorder = recorder
        h.components.succeed(0, ua); h.components.succeed(1, h.unit())
        try h.host.start()
        let attachments = h.runtime.attachments
        let port = try XCTUnwrap(h.runtime.schedules[try XCTUnwrap(h.host.instrument).id])
        a.plugin.state = Data([2])
        h.host.apply(.init(instrument: plugin(), inserts: [a]))
        XCTAssertEqual(h.runtime.attachments, attachments, "no new note port")
        _ = port.scheduleParameter(target(a.id, sub: 3, strip: h.host.channel.id), normalizedValue: 0.9)
        XCTAssertEqual(recorder.received.last?.snapshot, ua.parameterSnapshots, "the snapshot after the restore")
        XCTAssertGreaterThan(ua.parameterSnapshots, 1)
    }

    // MARK: Codex P-A review A/B

    /// A: Q gives the old route up before Main writes the insert's state; a send
    /// queued before that still reaches the old snapshot, none after it.
    @MainActor func testAStateWriteWaitsForQToGiveUpTheOldRoute() throws {
        let h = try Harness(); defer { h.runtime.holdsQueue = false; h.runtime.drainQueue(); h.finish() }
        let recorder = ParameterRecorder()
        var a = InstrumentInsert(id: UUID(), plugin: plugin(3, instrument: false, state: 1))
        h.host.apply(.init(instrument: plugin(), inserts: [a]))
        let ua = h.unit(); ua.parameterRecorder = recorder
        h.components.succeed(0, ua); h.components.succeed(1, h.unit())
        try h.host.start()
        let port = try XCTUnwrap(h.runtime.schedules[try XCTUnwrap(h.host.instrument).id])
        let strip = h.host.channel.id
        h.runtime.holdsQueue = true
        a.plugin.state = Data([2])
        h.host.apply(.init(instrument: plugin(), inserts: [a]))
        XCTAssertEqual(ua.states.last, Data([1]), "no state write before Q's ack")
        XCTAssertEqual(port.scheduleParameter(target(a.id, sub: 3, strip: strip), normalizedValue: 0.1), .sent, "Q before the withdrawal")
        let old = recorder.received.last?.snapshot
        h.runtime.queued.first.map { $0.work() }; let ack = h.runtime.queued.removeFirst().ack
        XCTAssertEqual(port.scheduleParameter(target(a.id, sub: 3, strip: strip), normalizedValue: 0.2), .unbound, "withdrawn")
        XCTAssertEqual(ua.states.last, Data([1]), "still no write until Main hears the ack")
        ack?()
        XCTAssertEqual(ua.states.last, Data([2]), "written after the ack")
        h.runtime.drainQueue()
        XCTAssertEqual(port.scheduleParameter(target(a.id, sub: 3, strip: strip), normalizedValue: 0.3), .sent)
        XCTAssertNotEqual(recorder.received.last?.snapshot, old, "the snapshot taken after the write")
    }

    /// A: a removal waits for the ack too, and other slots keep their route.
    @MainActor func testARemovalWaitsForQAndKeepsTheOtherSlot() async throws {
        let h = try Harness(); defer { h.runtime.holdsQueue = false; h.runtime.drainQueue(); h.finish() }
        let ra = ParameterRecorder(), rb = ParameterRecorder()
        let a = InstrumentInsert(id: UUID(), plugin: plugin(3, instrument: false)), b = InstrumentInsert(id: UUID(), plugin: plugin(4, instrument: false))
        h.host.apply(.init(instrument: plugin(), inserts: [a, b]))
        let ua = h.unit(), ub = h.unit(); ua.parameterRecorder = ra; ub.parameterRecorder = rb
        h.components.succeed(0, ua); h.components.succeed(1, ub); h.components.succeed(2, h.unit())
        try h.host.start()
        let port = try XCTUnwrap(h.runtime.schedules[try XCTUnwrap(h.host.instrument).id])
        let strip = h.host.channel.id
        h.runtime.holdsQueue = true
        h.host.apply(.init(instrument: plugin(), inserts: [b]))
        try await settleFade(h)
        XCTAssertNotNil(h.host.inserts[a.id], "not released before the ack")
        h.runtime.drainQueue()
        XCTAssertNil(h.host.inserts[a.id], "released after the ack")
        XCTAssertEqual(port.scheduleParameter(target(a.id, sub: 3, strip: strip), normalizedValue: 0.5), .unbound)
        XCTAssertEqual(port.scheduleParameter(target(b.id, sub: 4, strip: strip), normalizedValue: 0.5), .sent, "B kept")
        XCTAssertTrue(ra.received.isEmpty)
    }

    /// B: restoring the same stored bytes over an edited live AU writes it again
    /// and renews the snapshot (generation, not bytes, decides).
    @MainActor func testRestoringTheSameBytesOverAnEditedEffectRenewsTheSnapshot() throws {
        let h = try Harness(); defer { h.finish() }
        let recorder = ParameterRecorder()
        let a = InstrumentInsert(id: UUID(), plugin: plugin(3, instrument: false, state: 1))
        h.host.apply(.init(instrument: plugin(), inserts: [a]))
        let ua = h.unit(); ua.parameterRecorder = recorder
        h.components.succeed(0, ua); h.components.succeed(1, h.unit())
        try h.host.start()
        let port = try XCTUnwrap(h.runtime.schedules[try XCTUnwrap(h.host.instrument).id])
        let before = ua.parameterSnapshots
        ua.state = Data([9]) // edited inside the AU's own editor
        h.host.apply(.init(instrument: plugin(), inserts: [a]), restoringPluginStates: true)
        XCTAssertEqual(ua.states.last, Data([1]), "written again")
        _ = port.scheduleParameter(target(a.id, sub: 3, strip: h.host.channel.id), normalizedValue: 0.4)
        XCTAssertGreaterThan(recorder.received.last?.snapshot ?? 0, before, "a fresh snapshot after the restore")
    }

    /// A-rest: an insert Q already routes and the graph later rejects is released
    /// only after Q gave the route up; the other slot keeps its route.
    @MainActor func testARejectedPublishedInsertIsReleasedOnlyAfterQGaveItUp() throws {
        let h = try Harness(); defer { h.runtime.holdsQueue = false; h.runtime.drainQueue(); h.finish() }
        let ra = ParameterRecorder(), rb = ParameterRecorder()
        let a = InstrumentInsert(id: UUID(), plugin: plugin(3, instrument: false)), b = InstrumentInsert(id: UUID(), plugin: plugin(4, instrument: false))
        h.host.apply(.init(instrument: plugin(), inserts: [a, b]))
        let ua = h.unit(), ub = h.unit(); ua.parameterRecorder = ra; ub.parameterRecorder = rb
        h.components.succeed(0, ua); h.components.succeed(1, ub); h.components.succeed(2, h.unit())
        try h.host.start()
        let port = try XCTUnwrap(h.runtime.schedules[try XCTUnwrap(h.host.instrument).id])
        let strip = h.host.channel.id
        XCTAssertEqual(port.scheduleParameter(target(a.id, sub: 3, strip: strip), normalizedValue: 0.1), .sent)
        h.runtime.holdsQueue = true
        h.graph.connectionFailures[a.plugin.identity] = .init("format")
        let removalsBefore = h.trace.events.filter { $0.contains("remove") }.count
        h.host.apply(h.host.channel)
        XCTAssertEqual(h.trace.events.filter { $0.contains("remove") }.count, removalsBefore, "not released before Q's ack")
        XCTAssertEqual(port.scheduleParameter(target(a.id, sub: 3, strip: strip), normalizedValue: 0.2), .sent, "Q before the withdrawal")
        let withdrawal = h.runtime.queued.removeFirst()
        withdrawal.work()
        XCTAssertEqual(port.scheduleParameter(target(a.id, sub: 3, strip: strip), normalizedValue: 0.3), .unbound, "withdrawn")
        XCTAssertEqual(port.scheduleParameter(target(b.id, sub: 4, strip: strip), normalizedValue: 0.3), .sent, "B kept")
        XCTAssertEqual(h.trace.events.filter { $0.contains("remove") }.count, removalsBefore, "still not released")
        withdrawal.ack?()
        XCTAssertGreaterThan(h.trace.events.filter { $0.contains("remove") }.count, removalsBefore, "released after the ack")
        h.runtime.drainQueue()
        XCTAssertEqual(port.scheduleParameter(target(a.id, sub: 3, strip: strip), normalizedValue: 0.4), .unbound, "never republished")
    }
}
