import XCTest
import PlanariumDomain
@testable import PlanariumAudio

/// The host side of the buses: aux strips as children fed by their bus, the
/// solo table replacing the old any-solo rule, send rewiring behind the
/// strip's silent envelope, and aux lifetime.
@MainActor final class BusHostTests: XCTestCase {
    private func plugin() -> InstrumentPlugin {
        .init(identity: .init(componentType: 0x61756D75, componentSubType: 1, componentManufacturer: 2), state: Data([7]))
    }
    func testAuxStripsAreChildrenOnTheirBusAndSoloFollowsTheRoutingTable() throws {
        let h = try Harness()
        let second = UUID(), send = UUID()
        let aux = AuxChannel(bus: 2, name: "Hall")
        var channels = [InstrumentChannel(instrument: plugin()), InstrumentChannel(instrument: plugin(), id: second)]
        channels[1].sends = [ChannelSend(id: send, bus: 2, levelDecibels: -6, preFader: true)]
        try h.host.applyMixer(channels, aux: [aux], masterLevelDecibels: 0)
        let auxGraph = try XCTUnwrap(h.graph.branches.first { $0.auxBus == 2 })
        let lead = try XCTUnwrap(h.graph.branches.first { $0.auxBus == nil })
        XCTAssertNotNil(h.host.host(for: aux.id))
        XCTAssertEqual(lead.sends, [GraphSend(id: send, bus: 2, levelDecibels: -6, preFader: true, enabled: true)])
        XCTAssertFalse(auxGraph.muted)
        // Aux solo: the feeding strip runs upstream with its dry path closed; the other strip is silent.
        var soloAux = aux; soloAux.soloed = true
        try h.host.applyMixer(channels, aux: [soloAux], masterLevelDecibels: 0)
        XCTAssertTrue(h.graph.muted, "the root does not feed the soloed aux")
        XCTAssertFalse(lead.muted); XCTAssertFalse(lead.dryEnabled); XCTAssertEqual(lead.sends.map(\.enabled), [true])
        XCTAssertFalse(auxGraph.muted)
        // Strip solo: the root plays dry, the lead stops feeding, the aux closes.
        channels[0].soloed = true
        try h.host.applyMixer(channels, aux: [aux], masterLevelDecibels: 0)
        XCTAssertFalse(h.graph.muted); XCTAssertTrue(h.graph.dryEnabled)
        XCTAssertTrue(lead.muted); XCTAssertTrue(auxGraph.muted)
        XCTAssertFalse(try h.host.snapshotMixer()[1].muted, "routing never overwrites authored mute")
        XCTAssertEqual(try h.host.snapshotAux().map(\.id), [aux.id])
    }

    func testASendStructureChangeRewiresBehindTheSilentEnvelopeButALevelMoveDoesNot() async throws {
        let h = try Harness()
        let aux = [AuxChannel(bus: 1), AuxChannel(bus: 2)]
        var channels = [InstrumentChannel(instrument: plugin())]
        channels[0].sends = [ChannelSend(bus: 1)]
        try h.host.applyMixer(channels, aux: aux, masterLevelDecibels: 0)
        h.components.succeed(0, h.unit())
        try h.host.start()
        XCTAssertEqual(h.graph.wiredSends.map(\.bus), [1])
        let fades = h.graph.fadeRequests.count
        channels[0].sends[0].levelDecibels = -12
        try h.host.applyMixer(channels, aux: aux, masterLevelDecibels: 0)
        XCTAssertEqual(h.graph.fadeRequests.count, fades, "a level move is live, no rewire")
        XCTAssertEqual(h.graph.sends.map(\.levelDecibels), [-12])
        channels[0].sends[0].bus = 2
        try h.host.applyMixer(channels, aux: aux, masterLevelDecibels: 0)
        XCTAssertEqual(h.graph.fadeRequests.last, true, "the envelope goes silent first")
        XCTAssertEqual(h.graph.wiredSends.map(\.bus), [1], "no rewire before the silence is rendered")
        h.graph.reportFadeReached()
        let deadline = Date().addingTimeInterval(1)
        while h.graph.wiredSends.map(\.bus) != [2] && Date() < deadline { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(h.graph.wiredSends.map(\.bus), [2])
        XCTAssertEqual(h.graph.fadeRequests.last, false, "and opens again")
    }

    func testAnAuxOnANewBusIsANewStripAndARemovedAuxRetires() throws {
        let h = try Harness()
        var aux = AuxChannel(bus: 4)
        let channels = [InstrumentChannel()]
        try h.host.applyMixer(channels, aux: [aux], masterLevelDecibels: 0)
        let first = try XCTUnwrap(h.host.host(for: aux.id))
        aux.name = "Delay"
        try h.host.applyMixer(channels, aux: [aux], masterLevelDecibels: 0)
        XCTAssertTrue(h.host.host(for: aux.id) === first, "a rename keeps the strip")
        aux.bus = 5
        try h.host.applyMixer(channels, aux: [aux], masterLevelDecibels: 0)
        let moved = try XCTUnwrap(h.host.host(for: aux.id))
        XCTAssertFalse(moved === first)
        XCTAssertEqual(h.graph.branches.last?.auxBus, 5)
        try h.host.applyMixer(channels, aux: [], masterLevelDecibels: 0)
        XCTAssertNil(h.host.host(for: aux.id))
        XCTAssertThrowsError(try h.host.applyMixer(channels, aux: [AuxChannel(bus: 1), AuxChannel(bus: 1)], masterLevelDecibels: 0))
    }

    private func effect() -> InstrumentPlugin {
        .init(identity: .init(componentType: 0x61756678, componentSubType: 3, componentManufacturer: 4), state: Data([1]))
    }
    private func waitUntil(_ condition: @autoclosure () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(1)
        while !condition() && Date() < deadline { try await Task.sleep(nanoseconds: 1_000_000) }
    }

    /// Codex P2 A: a send whose path cannot be built is reported and left out,
    /// never published as wired; the rest plays; a changed structure retries.
    func testAFailedSendIsReportedNotWiredAndRetriedWhenItChanges() throws {
        let h = try Harness()
        let aux = [AuxChannel(bus: 1), AuxChannel(bus: 2)]
        let good = UUID(), bad = UUID()
        var channels = [InstrumentChannel(instrument: plugin())]
        channels[0].sends = [ChannelSend(id: good, bus: 1), ChannelSend(id: bad, bus: 2)]
        h.graph.failingSends = [bad]
        try h.host.applyMixer(channels, aux: aux, masterLevelDecibels: 0)
        XCTAssertEqual(h.graph.wiredSends.map(\.id), [good])
        XCTAssertEqual(h.host.sendFailures[bad], "send gate refused")
        XCTAssertEqual(h.graph.sends.map(\.id), [good], "the failed send is out of the graph's plan")
        let connections = h.graph.connections
        try h.host.applyMixer(channels, aux: aux, masterLevelDecibels: 0)
        XCTAssertEqual(h.graph.sends.map(\.id), [good], "an unchanged apply does not retry in a loop")
        _ = connections
        h.graph.failingSends = []
        channels[0].sends[1].preFader = true
        try h.host.applyMixer(channels, aux: aux, masterLevelDecibels: 0)
        XCTAssertEqual(Set(h.graph.wiredSends.map(\.id)), [good, bad])
        XCTAssertNil(h.host.sendFailures[bad])
    }

    /// Codex P2 D: without a rendered silence receipt the send structure stays;
    /// the change waits, says so, and the envelope opens again.
    func testASendRewireWithoutARenderReceiptKeepsTheOldStructure() async throws {
        let h = try Harness()
        let aux = [AuxChannel(bus: 1), AuxChannel(bus: 2)]
        var channels = [InstrumentChannel(instrument: plugin())]
        channels[0].sends = [ChannelSend(bus: 1)]
        try h.host.applyMixer(channels, aux: aux, masterLevelDecibels: 0)
        h.components.succeed(0, h.unit())
        try h.host.start()
        channels[0].sends[0].bus = 2
        try h.host.applyMixer(channels, aux: aux, masterLevelDecibels: 0)
        XCTAssertEqual(h.graph.fadeRequests.last, true)
        try await waitUntil(h.host.sendNotice != nil) // 80 ms deadline, never reported reached
        XCTAssertEqual(h.graph.wiredSends.map(\.bus), [1], "no live rewire without silence")
        XCTAssertEqual(h.graph.sends.map(\.enabled), [false], "the moved send only closes its gate")
        XCTAssertEqual(h.host.sendNotice, "Send change waits for rendered silence · click to try again")
        XCTAssertEqual(h.graph.fadeRequests.last, false, "the strip opens again")
        // The next boundary that renders completes the change.
        try h.host.applyMixer(channels, aux: aux, masterLevelDecibels: 0)
        h.graph.reportFadeReached()
        try await waitUntil(h.graph.wiredSends.map(\.bus) == [2])
        XCTAssertEqual(h.graph.wiredSends.map(\.bus), [2])
        XCTAssertNil(h.host.sendNotice)
    }

    /// Codex P2 B: an aux has no note release in front of its chain; removing a
    /// sounding aux renders its own silence before its inserts go.
    func testRemovingASoundingAuxFadesItsReturnBeforeItsInsertsGo() async throws {
        let h = try Harness()
        let aux = AuxChannel(bus: 1, inserts: [InstrumentInsert(id: UUID(), plugin: effect())])
        let channels = [InstrumentChannel(instrument: plugin())]
        try h.host.applyMixer(channels, aux: [aux], masterLevelDecibels: 0)
        h.components.succeed(0, h.unit()); h.components.succeed(1, h.unit())
        try h.host.start()
        let auxGraph = try XCTUnwrap(h.graph.branches.first { $0.auxBus == 1 })
        let auxHost = try XCTUnwrap(h.host.host(for: aux.id))
        XCTAssertEqual(auxHost.inserts.count, 1)
        h.trace.events.removeAll()
        try h.host.applyMixer(channels, aux: [], masterLevelDecibels: 0)
        XCTAssertEqual(auxGraph.fadeRequests.last, true, "the return fades first")
        XCTAssertFalse(h.trace.events.contains("graph-remove"), "no insert leaves before the silence is rendered")
        auxGraph.reportFadeReached()
        try await waitUntil(h.trace.events.contains("graph-remove"))
        XCTAssertEqual(h.trace.events.filter { $0 == "graph-remove" }.count, 1)
        XCTAssertLessThan(try XCTUnwrap(h.trace.events.firstIndex(of: "fade-reached")), try XCTUnwrap(h.trace.events.firstIndex(of: "graph-remove")))
    }

    /// Codex P2 B-Rest: a deadline without a receipt is no silence. The closing
    /// aux stays pending, never opens again and keeps its inserts while the
    /// engine runs; it finishes exactly once after a receipt, or after a global
    /// stop or shutdown that really stops the shared engine (product API only,
    /// a playing sibling keeps the engine running until then).
    func testAClosingAuxWithoutARenderReceiptStaysPendingUntilSilenceOrEngineStop() async throws {
        for end in ["receipt", "stop", "shutdown"] {
            let h = try Harness()
            let aux = AuxChannel(bus: 1, inserts: [InstrumentInsert(id: UUID(), plugin: effect())])
            let channels = [InstrumentChannel(instrument: plugin()), InstrumentChannel(instrument: plugin(), id: UUID())]
            try h.host.applyMixer(channels, aux: [aux], masterLevelDecibels: 0)
            for index in h.components.requests.indices { h.components.succeed(index, h.unit()) }
            try h.host.start()
            let auxGraph = try XCTUnwrap(h.graph.branches.first { $0.auxBus == 1 })
            let auxHost = try XCTUnwrap(h.host.host(for: aux.id))
            h.trace.events.removeAll()
            try h.host.applyMixer(channels, aux: [], masterLevelDecibels: 0)
            let fadesAtClose = auxGraph.fadeRequests.count
            try await Task.sleep(nanoseconds: 250_000_000) // three deadlines pass, no receipt
            XCTAssertFalse(h.trace.events.contains("aux-remove"), "\(end): no insert leaves without silence")
            XCTAssertTrue(auxHost.closePending)
            XCTAssertGreaterThan(auxGraph.fadeRequests.filter { $0 }.count, 1, "the fade is tried again while the engine runs")
            XCTAssertTrue(h.graph.engine.rendering)
            var done = 0
            switch end {
            case "receipt": auxGraph.reportFadeReached()
            case "stop":
                h.host.stop()
                for index in h.runtime.acknowledgements.indices { h.runtime.ack(index) }
            default:
                h.host.shutdown { done += 1 }
                for index in h.runtime.acknowledgements.indices { h.runtime.ack(index) }
                // Playing strips render their silence; the closing aux never gets a receipt.
                for graph in [h.graph] + h.graph.branches where graph !== auxGraph { graph.reportFadeReached() }
            }
            try await waitUntil(h.trace.events.contains("aux-remove"))
            if end != "receipt" {
                XCTAssertFalse(h.graph.engine.rendering, "\(end): the shared engine really stopped")
                XCTAssertLessThan(try XCTUnwrap(h.trace.events.firstIndex(of: "engine-stop")), try XCTUnwrap(h.trace.events.firstIndex(of: "aux-remove")),
                                  "\(end): the aux chain goes only after the engine stop")
            }
            XCTAssertFalse(auxHost.closePending)
            XCTAssertFalse(auxGraph.fadeRequests.dropFirst(fadesAtClose).contains(false), "\(end): a closing aux never opens again")
            if end == "shutdown" {
                try await waitUntil(done == 1)
                XCTAssertEqual(done, 1, "shutdown completes exactly once")
            }
        }
    }

    /// Codex P2 (8dfbc9b): the global shutdown must not wait on itself. Root
    /// with effects (with and without instrument), a playing sibling and a
    /// removed aux that waits for its close silence; no graph ever gets a fade
    /// receipt. The shared engine really stops before any aux or root insert
    /// goes, and the shutdown completes exactly once.
    func testAGlobalShutdownWithoutAnyReceiptStopsTheEngineAndCompletesOnce() async throws {
        for rootHasInstrument in [true, false] {
            let h = try Harness()
            let aux = AuxChannel(bus: 1, inserts: [InstrumentInsert(id: UUID(), plugin: effect())])
            var root = InstrumentChannel(instrument: rootHasInstrument ? plugin() : nil)
            root.inserts = [InstrumentInsert(id: UUID(), plugin: effect())]
            let channels = [root, InstrumentChannel(instrument: plugin(), id: UUID())]
            try h.host.applyMixer(channels, aux: [aux], masterLevelDecibels: 0)
            for index in h.components.requests.indices { h.components.succeed(index, h.unit()) }
            try h.host.start()
            XCTAssertEqual(h.host.inserts.count, 1)
            let auxGraph = try XCTUnwrap(h.graph.branches.first { $0.auxBus == 1 })
            try h.host.applyMixer(channels, aux: [], masterLevelDecibels: 0)
            try await Task.sleep(nanoseconds: 120_000_000)
            XCTAssertTrue(try XCTUnwrap(h.host.retiredHostsForTesting.first).closePending)
            h.trace.events.removeAll()
            var done = 0
            h.host.shutdown { done += 1 }
            let deadline = Date().addingTimeInterval(2)
            while done == 0 && Date() < deadline {
                for index in h.runtime.acknowledgements.indices { h.runtime.ack(index) }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            let label = rootHasInstrument ? "root with instrument" : "root with effect only"
            XCTAssertEqual(done, 1, "\(label): shutdown completes")
            XCTAssertFalse(h.graph.engine.rendering, "\(label): the shared engine really stopped")
            let engineStop = try XCTUnwrap(h.trace.events.firstIndex(of: "engine-stop"), label)
            XCTAssertFalse(auxGraph.removed.isEmpty, label)
            XCTAssertTrue(h.trace.events.contains("root-remove"), "\(label): the root's chain was released")
            XCTAssertFalse(h.trace.events[..<engineStop].contains("root-remove"), "\(label): no root insert goes before the engine stop")
            XCTAssertFalse(h.trace.events[..<engineStop].contains("aux-remove"), label)
            try await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertEqual(done, 1, "\(label): exactly once")
        }
    }

    /// Codex Schnitt-3 P2 B: a defined continuation for a waiting and a failed
    /// send, without a document change; still only behind rendered silence.
    func testRetryContinuesAWaitingSendChangeAndRebuildsAFailedSend() async throws {
        let h = try Harness()
        let aux = [AuxChannel(bus: 1), AuxChannel(bus: 2)]
        var channels = [InstrumentChannel(instrument: plugin())]
        channels[0].sends = [ChannelSend(bus: 1)]
        try h.host.applyMixer(channels, aux: aux, masterLevelDecibels: 0)
        h.components.succeed(0, h.unit())
        try h.host.start()
        channels[0].sends[0].bus = 2
        try h.host.applyMixer(channels, aux: aux, masterLevelDecibels: 0)
        try await waitUntil(h.host.sendNotice != nil) // no receipt: the change waits
        XCTAssertEqual(h.graph.wiredSends.map(\.bus), [1])
        h.host.retrySends()
        XCTAssertEqual(h.graph.fadeRequests.last, true, "the retry goes behind the envelope again")
        XCTAssertEqual(h.graph.wiredSends.map(\.bus), [1], "still no rewire without silence")
        h.graph.reportFadeReached()
        try await waitUntil(h.graph.wiredSends.map(\.bus) == [2])
        XCTAssertEqual(h.graph.wiredSends.map(\.bus), [2])
        XCTAssertNil(h.host.sendNotice)
        XCTAssertEqual(h.host.mixerChannels, channels, "no document change")
        // A transient build failure: the same wiring is built again on retry.
        h.host.stop()
        let send = channels[0].sends[0].id
        h.graph.failingSends = [send]
        h.host.retrySends()
        XCTAssertNotNil(h.host.sendFailures[send])
        XCTAssertEqual(h.graph.wiredSends, [])
        h.graph.failingSends = []
        h.host.retrySends()
        XCTAssertNil(h.host.sendFailures[send])
        XCTAssertEqual(h.graph.wiredSends.map(\.id), [send], "same wiring, rebuilt")
        XCTAssertEqual(h.host.mixerChannels, channels)
    }

    /// Codex P2 (b55ecda): a node the graph could not detach safely keeps its
    /// plug-in alive. The host does not end the plug-in (no finishRelease)
    /// until a retry has detached it, reports the state, and ends it exactly once.
    func testAPlugInWhoseNodeCouldNotBeDetachedStaysAliveUntilARetryFreesIt() async throws {
        let h = try Harness()
        var channel = InstrumentChannel(instrument: plugin())
        let insert = InstrumentInsert(id: UUID(), plugin: effect())
        channel.inserts = [insert]
        try h.host.applyMixer([channel], aux: [], masterLevelDecibels: 0)
        for index in h.components.requests.indices { h.components.succeed(index, h.unit()) }
        try h.host.start()
        let instance = try XCTUnwrap(h.host.inserts[insert.id])
        XCTAssertNotNil(instance.unit)
        h.graph.stuckRemoves = [instance.id]
        channel.inserts = []
        try h.host.applyMixer([channel], aux: [], masterLevelDecibels: 0)
        for _ in 0..<300 where !h.trace.events.contains("graph-remove-held") {
            h.graph.reportFadeReached()
            for index in h.runtime.acknowledgements.indices { h.runtime.ack(index) }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertTrue(h.trace.events.contains("graph-remove-held"), "the removal reached the graph")
        XCTAssertNotNil(instance.unit, "the plug-in stays alive while its node may still render")
        XCTAssertEqual(h.host.undetachedReleaseCountForTesting, 1)
        XCTAssertEqual(h.host.graphFailure, "An audio plug-in could not be detached safely")
        h.host.stop()  // an engine stop retries: still failing, still alive
        XCTAssertNotNil(instance.unit)
        h.graph.stuckRemoves = []
        try h.host.start(); h.host.stop()
        XCTAssertNil(instance.unit, "released once the node is detached")
        XCTAssertEqual(h.host.undetachedReleaseCountForTesting, 0)
        XCTAssertNil(h.host.graphFailure)
        XCTAssertEqual(h.trace.events.filter { $0 == "undetached-freed" }.count, 1, "detached and ended exactly once")
    }

    /// Gives every receipt until `done` holds. An open-ended wait (`{ false }`)
    /// runs 0.8 s; waits for an event allow 4 s under load and stop at once.
    private func drive(_ h: Harness, steps: Int = 400, until done: () -> Bool) async throws {
        for _ in 0..<steps where !done() {
            h.graph.reportFadeReached()
            for graph in h.graph.branches { graph.reportFadeReached() }
            for index in h.runtime.acknowledgements.indices { h.runtime.ack(index) }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    /// Codex P2 A (b342e27): a removed aux whose insert node could not be
    /// detached is not reported finished and not archived while a sibling keeps
    /// the engine running; its plug-in stays alive. Once the fault clears, the
    /// root's retry frees it and the aux is archived, each exactly once.
    func testARemovedAuxWithAHeldPlugInIsNotArchivedUntilItsNodeIsDetached() async throws {
        let h = try Harness()
        let aux = AuxChannel(bus: 1, inserts: [InstrumentInsert(id: UUID(), plugin: effect())])
        var lead = InstrumentChannel(instrument: plugin()); lead.sends = [ChannelSend(bus: 1)]
        try h.host.applyMixer([lead], aux: [aux], masterLevelDecibels: 0)
        for index in h.components.requests.indices { h.components.succeed(index, h.unit()) }
        try h.host.start()
        let auxGraph = try XCTUnwrap(h.graph.branches.first { $0.auxBus == 1 })
        let instance = try XCTUnwrap(auxGraph.instances.values.first)
        auxGraph.stuckAll = true
        lead.sends = []
        try h.host.applyMixer([lead], aux: [], masterLevelDecibels: 0)
        try await drive(h, steps: 2000) { h.trace.events.contains("graph-remove-held") }
        try await drive(h) { false } // every normal receipt given
        XCTAssertTrue(h.trace.events.contains("graph-remove-held"))
        XCTAssertNotNil(instance.unit, "the plug-in stays alive")
        XCTAssertEqual(h.host.retiredHostsForTesting.count, 1, "the aux host is not archived while it holds a node")
        auxGraph.stuckAll = false
        h.host.stop()                         // an engine stop of the root retries its retired children
        XCTAssertNil(instance.unit, "ended once detached")
        XCTAssertEqual(h.host.retiredHostsForTesting.count, 0, "archived after the release")
        XCTAssertEqual(h.trace.events.filter { $0 == "undetached-freed" }.count, 1)
    }

    /// Codex P2 A: the whole mixer shuts down while a node stays held for good.
    /// The shared engine really stops, then the held plug-in ends (nothing can
    /// render any more) and the shutdown completes exactly once.
    func testAGlobalShutdownWithAPermanentlyHeldNodeStopsTheEngineAndCompletesOnce() async throws {
        let h = try Harness()
        var channel = InstrumentChannel(instrument: plugin())
        channel.inserts = [InstrumentInsert(id: UUID(), plugin: effect())]
        try h.host.applyMixer([channel, InstrumentChannel(instrument: plugin(), id: UUID())], aux: [], masterLevelDecibels: 0)
        for index in h.components.requests.indices { h.components.succeed(index, h.unit()) }
        try h.host.start()
        try await drive(h, steps: 2000) { h.host.instrument != nil && h.host.inserts.count == 1 && h.components.requests.count == 3 }
        for index in h.components.requests.indices { h.components.succeed(index, h.unit()) }
        try await drive(h, steps: 2000) { h.graph.instances.count + h.graph.branches.reduce(0) { $0 + $1.instances.count } >= 3 }
        h.graph.stuckAll = true
        let held = Array(h.graph.instances.values)
        var done = 0
        h.host.shutdown { done += 1 }
        try await drive(h, steps: 2000) { done > 0 }
        XCTAssertEqual(done, 1, "held \(h.graph.undetachedIDs.count) stages \(h.graph.heldStages) rendering \(h.graph.engine.rendering) closed \(h.graph.closed) branches \(h.graph.branches.count) instances \(h.graph.instances.count) alive \(held.filter { $0.unit != nil }.count) loads \(h.components.requests.count) retired \(h.host.retiredHostsForTesting.count) | " + h.trace.events.filter { $0 != "fade-reached" && $0 != "ack" }.joined(separator: " "))
        XCTAssertFalse(h.graph.engine.rendering, "the shared engine stopped")
        XCTAssertTrue(held.allSatisfy { $0.unit == nil }, "held plug-ins end once nothing can render")
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(done, 1, "exactly once")
    }

    /// Codex P2 B: another retry (inside configure) may free the node and
    /// consume its id; the host still ends the plug-in exactly once and clears
    /// the notice. P3 C: own stages held without any plug-in are retried too.
    func testHeldReleasesReconcileAgainstTheGraphAndStagesAreRetriedAlone() async throws {
        let h = try Harness()
        var channel = InstrumentChannel(instrument: plugin())
        let insert = InstrumentInsert(id: UUID(), plugin: effect())
        channel.inserts = [insert]
        try h.host.applyMixer([channel], aux: [], masterLevelDecibels: 0)
        for index in h.components.requests.indices { h.components.succeed(index, h.unit()) }
        try h.host.start()
        let instance = try XCTUnwrap(h.host.inserts[insert.id])
        h.graph.stuckRemoves = [instance.id]
        channel.inserts = []
        try h.host.applyMixer([channel], aux: [], masterLevelDecibels: 0)
        try await drive(h, steps: 2000) { h.trace.events.contains("graph-remove-held") }
        XCTAssertNotNil(instance.unit)
        h.graph.stuckRemoves = []
        XCTAssertEqual(h.graph.retryUndetached(), [instance.id], "a graph-internal retry consumes the id")
        h.host.stop()
        XCTAssertNil(instance.unit, "the host still ends it")
        XCTAssertEqual(h.host.undetachedReleaseCountForTesting, 0)
        XCTAssertNil(h.host.graphFailure)
        // Only an own stage held, no plug-in: a stop retries it.
        h.graph.heldStages = 1
        try h.host.start(); h.host.stop()
        XCTAssertEqual(h.graph.heldStages, 0, "own stages are retried without a held plug-in")
    }

    /// Codex P2 A (4768443): a removed playing strip with an instrument and an
    /// older held insert. Freeing the insert through the root's retry while the
    /// instrument's retire is still unacknowledged never completes the strip:
    /// no archive and no graph close before the retire; then exactly once.
    func testFreeingAHeldInsertNeverCompletesAStripBeforeItsInstrumentRetires() async throws {
        let h = try Harness()
        let lead = InstrumentChannel(instrument: plugin())
        var second = InstrumentChannel(instrument: plugin(), id: UUID())
        second.inserts = [InstrumentInsert(id: UUID(), plugin: effect())]
        try h.host.applyMixer([lead, second], aux: [], masterLevelDecibels: 0)
        for index in h.components.requests.indices { h.components.succeed(index, h.unit()) }
        try h.host.start()
        let secondGraph = try XCTUnwrap(h.graph.branches.first { !$0.instances.isEmpty && $0.auxBus == nil })
        let insertInstance = try XCTUnwrap(secondGraph.instances.values.first { inst in second.inserts.contains { $0.plugin.identity == inst.identity } })
        secondGraph.stuckRemoves = [insertInstance.id]
        second.inserts = []
        try h.host.applyMixer([lead, second], aux: [], masterLevelDecibels: 0)
        try await drive(h, steps: 2000) { h.trace.events.contains("graph-remove-held") }
        XCTAssertNotNil(insertInstance.unit)
        // Remove the strip; its instrument retire stays unacknowledged.
        let acknowledged = h.runtime.acknowledgements.count
        try h.host.applyMixer([lead], aux: [], masterLevelDecibels: 0)
        for _ in 0..<50 { secondGraph.reportFadeReached(); h.graph.reportFadeReached(); try await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertGreaterThan(h.runtime.acknowledgements.count, acknowledged, "a retire was requested")
        XCTAssertEqual(h.host.retiredHostsForTesting.count, 1)
        secondGraph.stuckRemoves = []
        h.host.stop()                                  // root retry reaches the retired child
        XCTAssertNil(insertInstance.unit, "the held insert is released")
        XCTAssertEqual(h.host.retiredHostsForTesting.count, 1, "not completed before its instrument retires")
        XCTAssertFalse(h.trace.events.contains("graph-close"), "its graph is not closed early")
        try await drive(h, steps: 2000) { h.host.retiredHostsForTesting.isEmpty }
        XCTAssertEqual(h.host.retiredHostsForTesting.count, 0, "completed after the retire")
    }

    /// Codex P2 B: scheduling availability already cleared (configuration
    /// notice) while the shared engine still renders is no stop: a permanently
    /// held plug-in does not end and the global shutdown does not complete
    /// until the engine has really stopped.
    func testTheGlobalExceptionWaitsForARealEngineStopNotForSchedulingAvailability() async throws {
        let h = try Harness()
        var channel = InstrumentChannel(instrument: plugin())
        channel.inserts = [InstrumentInsert(id: UUID(), plugin: effect())]
        try h.host.applyMixer([channel], aux: [], masterLevelDecibels: 0)
        for index in h.components.requests.indices { h.components.succeed(index, h.unit()) }
        try h.host.start()
        h.graph.stuckAll = true
        let held = Array(h.graph.instances.values)
        h.graph.engine.schedulable = false; h.graph.engine.stopDelayed = true
        var done = 0
        h.host.shutdown { done += 1 }
        try await drive(h) { false }
        XCTAssertTrue(h.graph.engine.rendering)
        XCTAssertEqual(done, 0, "no completion while the engine still renders")
        XCTAssertTrue(held.contains { $0.unit != nil }, "the held plug-in stays alive")
        h.graph.engine.stopDelayed = false
        h.host.stop()
        XCTAssertFalse(h.graph.engine.rendering)
        XCTAssertEqual(done, 1, "completes once the engine really stopped")
        XCTAssertTrue(held.allSatisfy { $0.unit == nil })
    }

    /// Codex P2 (05a5d02): a stage that cannot leave during the final graph
    /// close. Removed aux without any held node before, a sibling keeps the
    /// engine running: no completion and no archive until a retry frees the
    /// stage, then exactly once. A permanent close failure in a global
    /// shutdown completes once after the real engine stop.
    func testAStageHeldByTheFinalCloseKeepsTheStripUntilARetryFreesIt() async throws {
        let h = try Harness()
        let aux = AuxChannel(bus: 1)
        var lead = InstrumentChannel(instrument: plugin()); lead.sends = [ChannelSend(bus: 1)]
        try h.host.applyMixer([lead], aux: [aux], masterLevelDecibels: 0)
        for index in h.components.requests.indices { h.components.succeed(index, h.unit()) }
        try h.host.start()
        let auxGraph = try XCTUnwrap(h.graph.branches.first { $0.auxBus == 1 })
        auxGraph.closeHoldsStages = true; auxGraph.stagesStuck = true
        lead.sends = []
        try h.host.applyMixer([lead], aux: [], masterLevelDecibels: 0)
        try await drive(h, steps: 2000) { auxGraph.closed }
        try await drive(h) { false }
        XCTAssertTrue(auxGraph.closed, "the final close ran")
        XCTAssertEqual(auxGraph.heldStages, 1)
        XCTAssertEqual(h.host.retiredHostsForTesting.count, 1, "not archived while the close holds a stage")
        auxGraph.stagesStuck = false
        h.host.stop()
        XCTAssertEqual(auxGraph.heldStages, 0)
        XCTAssertEqual(h.host.retiredHostsForTesting.count, 0, "archived after the retry")
        // Global: the root's final close holds a stage for good.
        h.graph.closeHoldsStages = true; h.graph.stagesStuck = true
        var done = 0
        h.host.shutdown { done += 1 }
        try await drive(h, steps: 2000) { done > 0 }
        XCTAssertFalse(h.graph.engine.rendering)
        XCTAssertEqual(done, 1, "completes once after the real engine stop")
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(done, 1)
    }

    /// Found by the wobbling global probe: the closed root with a held node
    /// waits for the real engine stop, and a sibling branch stops the engine
    /// last. That stop must wake the root; the shutdown completes exactly once.
    func testTheBranchThatStopsTheEngineLastWakesTheWaitingRoot() async throws {
        let h = try Harness()
        var root = InstrumentChannel(instrument: plugin())
        root.inserts = [InstrumentInsert(id: UUID(), plugin: effect())]
        try h.host.applyMixer([root, InstrumentChannel(instrument: plugin(), id: UUID())], aux: [], masterLevelDecibels: 0)
        for index in h.components.requests.indices { h.components.succeed(index, h.unit()) }
        try h.host.start()
        let sibling = try XCTUnwrap(h.graph.branches.first)
        h.graph.stuckAll = true
        let before = h.runtime.acknowledgements.count
        var done = 0
        h.host.shutdown { done += 1 }
        let requested = Array(before..<h.runtime.acknowledgements.count)
        XCTAssertEqual(requested.count, 2, "both instruments ask Q to retire (sibling first, root last)")
        // The root's retire first: it reaches its completion and waits while the
        // sibling, still unacknowledged, keeps the shared engine rendering.
        h.runtime.ack(requested[1])
        for _ in 0..<300 {
            h.graph.reportFadeReached(); sibling.reportFadeReached()
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertTrue(h.graph.engine.rendering, "the sibling still renders")
        XCTAssertEqual(done, 0, "the root waits for the real stop")
        h.runtime.ack(requested[0])
        for _ in 0..<1000 where done == 0 {
            h.graph.reportFadeReached(); sibling.reportFadeReached()
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertFalse(h.graph.engine.rendering, "the sibling stopped the engine last")
        XCTAssertEqual(done, 1, "its stop woke the root")
    }

    /// Codex P2 (e968ba0): the root holds nothing itself but waits for a
    /// removed aux whose node stays held for good; a healthy sibling stops the
    /// engine last. That stop wakes the root, which completes the held aux
    /// under the global exception; the shutdown completes exactly once.
    func testTheLastStopWakesTheRootWhenOnlyARetiredAuxIsHeld() async throws {
        let h = try Harness()
        let aux = AuxChannel(bus: 1, inserts: [InstrumentInsert(id: UUID(), plugin: effect())])
        var lead = InstrumentChannel(instrument: plugin()); lead.sends = [ChannelSend(bus: 1)]
        try h.host.applyMixer([lead, InstrumentChannel(instrument: plugin(), id: UUID())], aux: [aux], masterLevelDecibels: 0)
        for index in h.components.requests.indices { h.components.succeed(index, h.unit()) }
        try h.host.start()
        let auxGraph = try XCTUnwrap(h.graph.branches.first { $0.auxBus == 1 })
        let sibling = try XCTUnwrap(h.graph.branches.first { $0.auxBus == nil })
        auxGraph.stuckAll = true
        lead.sends = []
        try h.host.applyMixer([lead, InstrumentChannel(instrument: plugin(), id: h.host.mixerChannels[1].id)], aux: [], masterLevelDecibels: 0)
        try await drive(h, steps: 2000) { h.trace.events.contains("graph-remove-held") }
        try await drive(h) { false }
        XCTAssertEqual(h.host.retiredHostsForTesting.count, 1, "the removed aux is held")
        let before = h.runtime.acknowledgements.count
        var done = 0
        h.host.shutdown { done += 1 }
        let requested = Array(before..<h.runtime.acknowledgements.count)
        XCTAssertEqual(requested.count, 2, "sibling first, root last")
        h.runtime.ack(requested[1])
        for _ in 0..<300 { h.graph.reportFadeReached(); sibling.reportFadeReached(); auxGraph.reportFadeReached(); try await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertEqual(done, 0, "still waiting while the sibling renders")
        h.runtime.ack(requested[0])
        for _ in 0..<1000 where done == 0 { h.graph.reportFadeReached(); sibling.reportFadeReached(); auxGraph.reportFadeReached(); try await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertFalse(h.graph.engine.rendering)
        XCTAssertEqual(done, 1, "the sibling's last stop woke the root")
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(done, 1)
    }
}
