import AudioToolbox
import AVFoundation
import XCTest
import PlanariumDomain
@testable import PlanariumAudio

/// Rendered levels of sends and aux returns (BUSSE): pre/post taps, +6 dB,
/// −∞, the shared envelope, the dry gate and the summing of two sources.
@MainActor final class BusOfflineTests: XCTestCase {
    private let rate = 48_000.0
    private var right: [Float] = []
    private func property<T>(_ name: String, of graph: AVAudioGraph, as type: T.Type) throws -> T {
        try XCTUnwrap(Mirror(reflecting: graph).children.first { $0.label == name }?.value as? T)
    }
    /// Last sample after 100 ms: the 10 ms gates and the native EQ gain smoothing have settled.
    private func settled(_ root: AVAudioGraph) throws -> Float {
        var last: Float = 0
        for _ in 0..<10 {
            let buffer = try root.renderOffline(frames: 480)
            let data = try XCTUnwrap(buffer.floatChannelData)
            last = data[0][Int(buffer.frameLength) - 1]; right = [data[1][Int(buffer.frameLength) - 1]]
        }
        return last
    }
    private func installConstant(_ graph: AVAudioGraph, _ value: Float) throws -> AVAudioSourceNode {
        let engine = try property("engine", of: graph, as: AVAudioEngine.self)
        let converter = try property("converter", of: graph, as: AVAudioMixerNode.self)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let source = AVAudioSourceNode(format: format) { _, _, frames, list in
            for buffer in UnsafeMutableAudioBufferListPointer(list) {
                let samples = buffer.mData!.assumingMemoryBound(to: Float.self)
                for frame in 0..<Int(frames) { samples[frame] = value }
            }
            return noErr
        }
        engine.attach(source); engine.connect(source, to: converter, format: format)
        return source
    }
    private func send(_ id: UUID, bus: Int = 1, level: Double = 0, pre: Bool, enabled: Bool = true) -> GraphSend {
        GraphSend(id: id, bus: bus, levelDecibels: level, preFader: pre, enabled: enabled)
    }

    func testPreAndPostTapsFollowFaderPanMuteAndTheDryGate() throws {
        let root = AVAudioGraph(); try root.configure(.init(sampleRate: rate, offline: true))
        let aux = try XCTUnwrap(root.makeAuxGraph(bus: 1) as? AVAudioGraph)
        try aux.configure(.init(sampleRate: rate, offline: true))
        defer { aux.stop(); root.stop() }
        let source = try installConstant(root, 0.25); _ = source
        let id = UUID()
        root.setSends([send(id, pre: true)])
        for graph in [aux, root] { graph.connect(instrument: nil, inserts: []) }
        try root.start(); try aux.start()
        XCTAssertEqual(try settled(root), 0.5, accuracy: 1e-5, "dry 0.25 + pre send 0.25 through the aux")
        root.setLevel(decibels: -120)
        XCTAssertEqual(try settled(root), 0.25, accuracy: 1e-5, "fader −∞ leaves the pre send")
        root.setSends([send(id, level: 6, pre: true)])
        XCTAssertEqual(try settled(root), 0.25 * Float(pow(10, 6.0 / 20)), accuracy: 1e-4, "+6 dB is rendered, not clamped to unity")
        root.setSends([send(id, level: -120, pre: true)])
        XCTAssertEqual(try settled(root), 0, accuracy: 1e-7, "−∞ closes the gate exactly")
        // Post tap: rewired with the envelope silent, as the host does.
        root.setLevel(decibels: 0)
        _ = root.fade(silent: true); _ = try settled(root)
        root.setSends([send(id, pre: false)]); root.connect(instrument: nil, inserts: [])
        _ = root.fade(silent: false)
        XCTAssertEqual(try settled(root), 0.5, accuracy: 1e-5)
        root.setLevel(decibels: -120)
        XCTAssertEqual(try settled(root), 0, accuracy: 1e-7, "post follows the fader")
        root.setLevel(decibels: 0)
        XCTAssertEqual(try settled(root), 0.5, accuracy: 1e-5, "fader back")
        root.setPan(-1)
        let left = try settled(root)
        XCTAssertEqual(right[0], 0, accuracy: 1e-6, "post follows pan (balance): nothing right")
        XCTAssertEqual(left, 0.5, accuracy: 1e-5)
        root.setPan(0)
        root.setDryEnabled(false)
        XCTAssertEqual(try settled(root), 0.25, accuracy: 1e-5, "dry gate closed, send open")
        root.setDryEnabled(true); root.setMuted(true)
        XCTAssertEqual(try settled(root), 0, accuracy: 1e-7, "source mute silences dry and send")
        root.setMuted(false); aux.setMuted(true)
        XCTAssertEqual(try settled(root), 0.25, accuracy: 1e-5, "aux mute closes only the return")
    }

    func testTwoSourcesSumInOneAuxOnSeparateInputs() throws {
        let root = AVAudioGraph(); try root.configure(.init(sampleRate: rate, offline: true))
        let second = try XCTUnwrap(root.makeChannelGraph() as? AVAudioGraph)
        let aux = try XCTUnwrap(root.makeAuxGraph(bus: 3) as? AVAudioGraph)
        for graph in [second, aux] { try graph.configure(.init(sampleRate: rate, offline: true)) }
        defer { aux.stop(); second.stop(); root.stop() }
        _ = try installConstant(root, 0.25); _ = try installConstant(second, 0.125)
        root.setSends([send(UUID(), bus: 3, pre: true)]); second.setSends([send(UUID(), bus: 3, pre: false)])
        root.setDryEnabled(false); second.setDryEnabled(false)
        for graph in [aux, root, second] { graph.connect(instrument: nil, inserts: []) }
        try root.start(); try second.start(); try aux.start()
        XCTAssertEqual(try settled(root), 0.375, accuracy: 1e-5, "each source once, summed in the aux")
        let busMixer = try XCTUnwrap(try property("busMixers", of: root, as: [Int: AVAudioMixerNode].self)[3])
        let engine = try property("engine", of: root, as: AVAudioEngine.self)
        let inputs = (0..<busMixer.numberOfInputs).compactMap { engine.inputConnectionPoint(for: busMixer, inputBus: $0) }
        XCTAssertEqual(inputs.count, 2, "two separate input buses")
        aux.setLevel(decibels: -6)
        XCTAssertEqual(try settled(root), 0.375 * Float(pow(10, -6.0 / 20)), accuracy: 1e-4, "aux fader scales the return")
        second.close()
        XCTAssertEqual(try settled(root), 0.25 * Float(pow(10, -6.0 / 20)), accuracy: 1e-4, "closing a source leaves its sibling's send")
    }

    func testAnEngineStopSettlesUnrenderedGatesBeforeRestart() throws {
        let root = AVAudioGraph(); try root.configure(.init(sampleRate: rate, offline: true))
        let aux = try XCTUnwrap(root.makeAuxGraph(bus: 1) as? AVAudioGraph)
        try aux.configure(.init(sampleRate: rate, offline: true))
        defer { aux.stop(); root.stop() }
        _ = try installConstant(root, 0.25)
        let id = UUID()
        root.setSends([send(id, pre: true)])
        for graph in [aux, root] { graph.connect(instrument: nil, inserts: []) }
        try root.start(); try aux.start()
        XCTAssertEqual(try settled(root), 0.5, accuracy: 1e-5)
        root.setDryEnabled(false); root.setSends([send(id, pre: true, enabled: false)]) // requested, never rendered
        aux.stop(); root.stop()
        try root.start(); try aux.start()
        let buffer = try root.renderOffline(frames: 16)
        let first = try XCTUnwrap(buffer.floatChannelData)[0][0]
        XCTAssertEqual(first, 0, accuracy: 1e-7, "a restart never plays the old dry or send gain")
    }

    /// Codex P2 C: every stored level below −96 dB renders as stored, not raised to −96.
    func testLevelsBelowNinetySixDecibelsRenderAsStored() throws {
        let root = AVAudioGraph(); try root.configure(.init(sampleRate: rate, offline: true))
        let aux = try XCTUnwrap(root.makeAuxGraph(bus: 1) as? AVAudioGraph)
        try aux.configure(.init(sampleRate: rate, offline: true))
        defer { aux.stop(); root.stop() }
        _ = try installConstant(root, 0.25)
        let id = UUID()
        root.setDryEnabled(false)
        root.setSends([send(id, level: -100, pre: true)])
        for graph in [aux, root] { graph.connect(instrument: nil, inserts: []) }
        try root.start(); try aux.start()
        for level in [-100.0, -108, -119.9, 6] {
            root.setSends([send(id, level: level, pre: true)])
            let value = try settled(root)
            let expected = 0.25 * Float(pow(10, level / 20))
            XCTAssertEqual(value / expected, 1, accuracy: 0.02, "\(level) dB")
        }
        root.setSends([send(id, level: -120, pre: true)])
        XCTAssertEqual(try settled(root), 0, accuracy: 1e-9)
    }

    /// Codex P2 B: an older aux of a bus that closes after its successor wired
    /// the same bus mixer never cuts the successor's return.
    func testAnOlderAuxOfTheSameBusNeverCutsItsSuccessor() throws {
        let root = AVAudioGraph(); try root.configure(.init(sampleRate: rate, offline: true))
        let old = try XCTUnwrap(root.makeAuxGraph(bus: 2) as? AVAudioGraph)
        let new = try XCTUnwrap(root.makeAuxGraph(bus: 2) as? AVAudioGraph)
        for graph in [old, new] { try graph.configure(.init(sampleRate: rate, offline: true)) }
        defer { new.stop(); root.stop() }
        _ = try installConstant(root, 0.25)
        root.setDryEnabled(false)
        root.setSends([send(UUID(), bus: 2, pre: true)])
        old.connect(instrument: nil, inserts: []); root.connect(instrument: nil, inserts: [])
        try root.start(); try old.start()
        XCTAssertEqual(try settled(root), 0.25, accuracy: 1e-5)
        new.connect(instrument: nil, inserts: []); try new.start()
        XCTAssertEqual(try settled(root), 0.25, accuracy: 1e-5, "the successor took the bus")
        old.stop(); old.close()
        XCTAssertEqual(try settled(root), 0.25, accuracy: 1e-5, "the old close leaves the new return")
    }

    /// A closing strip never opens again before detach: not by a later open
    /// request, not by its own branch stop while a sibling keeps the engine running.
    func testAClosingReturnStaysSilentThroughOpenRequestsAndItsOwnStop() throws {
        let root = AVAudioGraph(); try root.configure(.init(sampleRate: rate, offline: true))
        let aux = try XCTUnwrap(root.makeAuxGraph(bus: 1) as? AVAudioGraph)
        try aux.configure(.init(sampleRate: rate, offline: true))
        defer { aux.stop(); root.stop() }
        _ = try installConstant(root, 0.25)
        root.setDryEnabled(false)
        root.setSends([send(UUID(), pre: true)])
        for graph in [aux, root] { graph.connect(instrument: nil, inserts: []) }
        try root.start(); try aux.start()
        XCTAssertEqual(try settled(root), 0.25, accuracy: 1e-5)
        aux.beginClose()
        _ = aux.fade(silent: true)
        XCTAssertEqual(try settled(root), 0, accuracy: 1e-7)
        _ = aux.fade(silent: false)
        XCTAssertEqual(try settled(root), 0, accuracy: 1e-7, "an open request does not open a closing strip")
        aux.stop()
        XCTAssertEqual(try settled(root), 0, accuracy: 1e-7, "its branch stop does not open it while the engine runs")
    }

    /// FoF 1.20.158/159 (measured there): AVAudioEngine fails when a fan-out is
    /// cut whole and a former destination is detached later, or when a node is
    /// detached while a fan-out still points at it. Every native disconnect and
    /// detach of our graphs is checked against the live engine at the moment it
    /// happens, through the send changes, a reconfigure and both closes; the
    /// remaining paths keep rendering.
    func testNoFanOutIsCutWholeAndNoDestinationLeavesWhileAFanOutFeedsIt() throws {
        let root = AVAudioGraph(); try root.configure(.init(sampleRate: rate, offline: true))
        let second = try XCTUnwrap(root.makeChannelGraph() as? AVAudioGraph)
        let aux1 = try XCTUnwrap(root.makeAuxGraph(bus: 1) as? AVAudioGraph)
        let aux2 = try XCTUnwrap(root.makeAuxGraph(bus: 2) as? AVAudioGraph)
        for graph in [second, aux1, aux2] { try graph.configure(.init(sampleRate: rate, offline: true)) }
        let engine = try property("engine", of: root, as: AVAudioEngine.self)
        var violations: [String] = [], checked = 0
        let check: (AVAudioGraph.NativeOperation, AVAudioNode) -> Void = { operation, node in
            checked += 1
            switch operation {
            case .query: checked -= 1
            case .disconnectOutput:
                let count = engine.outputConnectionPoints(for: node, outputBus: 0).count
                if count > 1 { violations.append("fan-out of \(count) cut whole: \(node)") }
            case .detach:
                for other in engine.attachedNodes where other !== node {
                    let points = engine.outputConnectionPoints(for: other, outputBus: 0)
                    if points.count > 1, points.contains(where: { $0.node === node }) {
                        violations.append("\(node) detached while the fan-out of \(other) feeds it")
                    }
                }
            }
        }
        for graph in [root, second, aux1, aux2] { graph.nativeOperation = check }
        _ = try installConstant(root, 0.25); _ = try installConstant(second, 0.125)
        let a = UUID(), b = UUID(), c = UUID()
        root.setSends([send(a, bus: 1, pre: true), send(b, bus: 2, pre: true), send(c, bus: 1, pre: false)])
        second.setSends([send(UUID(), bus: 1, pre: false)])
        root.setDryEnabled(false); second.setDryEnabled(false)
        for graph in [aux1, aux2, root, second] { graph.connect(instrument: nil, inserts: []) }
        try root.start(); try second.start(); try aux1.start(); try aux2.start()
        XCTAssertEqual(try settled(root), 0.25 * 3 + 0.125, accuracy: 1e-4, "three sends of the root, one of the sibling")
        let fade = try XCTUnwrap(try property("fadeNode", of: root, as: AVAudioUnit?.self))
        XCTAssertEqual(engine.outputConnectionPoints(for: fade, outputBus: 0).count, 3, "pre fan-out: pan stage and two sends")
        func rewire(_ change: () -> Void) throws {
            _ = root.fade(silent: true); _ = try settled(root)
            change(); root.connect(instrument: nil, inserts: [])
            _ = root.fade(silent: false)
        }
        // One of two pre sends leaves: the fan-out shrinks from three to two.
        try rewire { root.setSends([send(a, bus: 1, pre: true), send(c, bus: 1, pre: false)]) }
        XCTAssertEqual(try settled(root), 0.25 * 2 + 0.125, accuracy: 1e-4)
        XCTAssertEqual(engine.outputConnectionPoints(for: fade, outputBus: 0).count, 2)
        // The last pre send moves post and to another bus.
        try rewire { root.setSends([send(a, bus: 2, pre: false), send(c, bus: 1, pre: false)]) }
        XCTAssertEqual(try settled(root), 0.25 * 2 + 0.125, accuracy: 1e-4)
        XCTAssertEqual(engine.outputConnectionPoints(for: fade, outputBus: 0).count, 1, "no pre tap left")
        // Every send of the root leaves.
        try rewire { root.setSends([]) }
        XCTAssertEqual(try settled(root), 0.125, accuracy: 1e-4, "the sibling's send stays")
        try rewire { root.setSends([send(a, bus: 1, pre: true), send(b, bus: 2, pre: false)]) }
        XCTAssertEqual(try settled(root), 0.25 * 2 + 0.125, accuracy: 1e-4)
        // A strip with fan-outs is reconfigured, then closed while the others play.
        second.setSends([send(UUID(), bus: 1, pre: true), send(UUID(), bus: 2, pre: true)])
        second.connect(instrument: nil, inserts: [])
        second.stop(); try second.configure(.init(sampleRate: rate, offline: true))
        second.close()
        XCTAssertEqual(try settled(root), 0.25 * 2, accuracy: 1e-4, "the root's sends survive the sibling's close")
        aux2.close()
        XCTAssertEqual(try settled(root), 0.25, accuracy: 1e-4, "bus 1 still returns")
        aux1.close(); root.close()
        XCTAssertGreaterThan(checked, 10, "the rule saw the teardown")
        XCTAssertEqual(violations, [])
        XCTAssertEqual(root.connectionRuleFailures, 0)
    }

    /// FoF 1.20.162 (measured there): a mixer attached while the engine runs
    /// and wired through connection points kept 44.1 kHz, the sum resampled and
    /// pulled its sources twice (heard as tremolo). Here the engine already
    /// renders at 48 kHz (and at 96 kHz) before the aux, pre and post sends and
    /// a second strip appear: every new node carries the engine rate, and each
    /// source is pulled exactly once per rendered frame.
    func testBusesAddedWhileRenderingKeepTheEngineRateAndPullEachSourceOnce() throws {
        for rate in [48_000.0, 96_000.0] {
            let root = AVAudioGraph(); try root.configure(.init(sampleRate: rate, offline: true))
            let engine = try property("engine", of: root, as: AVAudioEngine.self)
            let converter = try property("converter", of: root, as: AVAudioMixerNode.self)
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
            final class Pulls: @unchecked Sendable { var frames = [0, 0] }
            let pulls = Pulls()
            func source(_ index: Int, _ value: Float) -> AVAudioSourceNode {
                AVAudioSourceNode(format: format) { _, _, frames, list in
                    pulls.frames[index] += Int(frames)
                    for buffer in UnsafeMutableAudioBufferListPointer(list) {
                        let samples = buffer.mData!.assumingMemoryBound(to: Float.self)
                        for frame in 0..<Int(frames) { samples[frame] = value }
                    }
                    return noErr
                }
            }
            let first = source(0, 0.25)
            engine.attach(first); engine.connect(first, to: converter, format: format)
            root.connect(instrument: nil, inserts: [])
            try root.start()
            for _ in 0..<5 { _ = try root.renderOffline(frames: 480) }
            // While rendering: an aux, a pre and a post send and a second strip with a send.
            let aux = try XCTUnwrap(root.makeAuxGraph(bus: 1) as? AVAudioGraph)
            let second = try XCTUnwrap(root.makeChannelGraph() as? AVAudioGraph)
            for graph in [aux, second] { try graph.configure(.init(sampleRate: rate, offline: true)) }
            let secondConverter = try property("converter", of: second, as: AVAudioMixerNode.self)
            let other = source(1, 0.125)
            engine.attach(other); engine.connect(other, to: secondConverter, format: format)
            aux.connect(instrument: nil, inserts: []); try aux.start()
            second.setSends([send(UUID(), bus: 1, pre: false)])
            second.connect(instrument: nil, inserts: []); try second.start()
            _ = root.fade(silent: true); _ = try settled(root)
            root.setSends([send(UUID(), bus: 1, pre: true), send(UUID(), bus: 1, pre: false)])
            root.connect(instrument: nil, inserts: [])
            _ = root.fade(silent: false)
            XCTAssertEqual(try settled(root), 0.25 * 3 + 0.125 * 2, accuracy: 1e-4, "\(rate): dry and sends of both strips")
            let busMixer = try XCTUnwrap(try property("busMixers", of: root, as: [Int: AVAudioMixerNode].self)[1])
            var nodes: [AVAudioNode] = [busMixer]
            for graph in [root, second] {
                let paths = try property("sendPaths", of: graph, as: [UUID: Any].self)
                for path in paths.values {
                    for label in ["gain", "trim", "gate"] {
                        nodes.append(try XCTUnwrap(Mirror(reflecting: path).children.first { $0.label == label }?.value as? AVAudioNode))
                    }
                }
            }
            XCTAssertEqual(nodes.count, 1 + 9)
            for node in nodes {
                XCTAssertEqual(node.outputFormat(forBus: 0).sampleRate, rate, "\(rate): \(node) output")
                for bus in 0..<node.numberOfInputs where engine.inputConnectionPoint(for: node, inputBus: bus) != nil {
                    XCTAssertEqual(node.inputFormat(forBus: bus).sampleRate, rate, "\(rate): \(node) input \(bus)")
                }
            }
            pulls.frames = [0, 0]
            for _ in 0..<20 { _ = try root.renderOffline(frames: 480) }
            XCTAssertEqual(pulls.frames, [20 * 480, 20 * 480], "\(rate): each source rendered once per frame, no resampling")
            second.close(); aux.close(); root.close()
        }
    }

    /// Codex P2 (b55ecda): when a native step of the rule fails, the node is
    /// never detached unsafely and never forgotten. It stays attached and
    /// managed, the other paths keep rendering, a reconfigure refuses to reuse
    /// the graph, and a later retry detaches it exactly once.
    func testANodeThatCannotLeaveSafelyStaysManagedUntilARetryDetachesIt() throws {
        for failing in [AVAudioGraph.NativeOperation.query, .disconnectOutput, .detach] {
            let root = AVAudioGraph(); try root.configure(.init(sampleRate: rate, offline: true))
            let aux = try XCTUnwrap(root.makeAuxGraph(bus: 1) as? AVAudioGraph)
            try aux.configure(.init(sampleRate: rate, offline: true))
            _ = try installConstant(root, 0.25)
            let kept = UUID(), dropped = UUID()
            root.setSends([send(kept, bus: 1, pre: true), send(dropped, bus: 1, pre: true)])
            root.setDryEnabled(false)
            for graph in [aux, root] { graph.connect(instrument: nil, inserts: []) }
            try root.start(); try aux.start()
            XCTAssertEqual(try settled(root), 0.5, accuracy: 1e-4)
            let paths = try property("sendPaths", of: root, as: [UUID: Any].self)
            let gain = try XCTUnwrap(Mirror(reflecting: try XCTUnwrap(paths[dropped])).children.first { $0.label == "gain" }?.value as? AVAudioNode)
            var armed = true
            root.nativeOperation = { operation, node in
                if armed, operation == failing, node === gain { throw PluginLoadError("injected \(failing)") }
            }
            _ = root.fade(silent: true); _ = try settled(root)
            root.setSends([send(kept, bus: 1, pre: true)]); root.connect(instrument: nil, inserts: [])
            _ = root.fade(silent: false)
            XCTAssertNotNil(gain.engine, "\(failing): the node was not detached unsafely")
            XCTAssertGreaterThan(root.connectionRuleFailures, 0, "\(failing)")
            XCTAssertEqual(try settled(root), 0.25, accuracy: 1e-4, "\(failing): the kept send still returns")
            root.stop(); aux.stop()
            if failing == .disconnectOutput {
                // Its downstream stage has left meanwhile: the retry inside configure
                // finds no output to cut and detaches it without the failing step.
                XCTAssertNoThrow(try root.configure(.init(sampleRate: rate, offline: true)))
                XCTAssertNil(gain.engine)
                aux.close(); root.close(); continue
            }
            XCTAssertThrowsError(try root.configure(.init(sampleRate: rate, offline: true)), "\(failing): no reuse while a node is held")
            XCTAssertNotNil(gain.engine)
            armed = false
            XCTAssertEqual(root.retryUndetached(), [], "a send node is no plug-in instance")
            XCTAssertNil(gain.engine, "\(failing): the retry detached it")
            XCTAssertNoThrow(try root.configure(.init(sampleRate: rate, offline: true)), "\(failing)")
            aux.close(); root.close()
        }
    }
}
