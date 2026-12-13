import AudioToolbox
import AVFoundation
import XCTest
import PlanariumDomain
@testable import PlanariumAudio

@MainActor private final class OfflineEffectSource: PluginComponentSource {
    let effect: AVAudioUnit
    init(_ effect: AVAudioUnit) { self.effect = effect }
    func load(_ identity: SpatialAudioUnitIdentity,
              completion: @escaping @MainActor @Sendable (Result<any PluginUnit, PluginLoadError>) -> Void) {
        completion(.success(SystemPluginUnit(unit: effect)))
    }
}

@MainActor final class FadeOfflineTests: XCTestCase {
    private var rightSamples: [Float] = []
    private func property<T>(_ name: String, of graph: AVAudioGraph, as type: T.Type) throws -> T {
        try XCTUnwrap(Mirror(reflecting: graph).children.first { $0.label == name }?.value as? T)
    }
    private func samples(_ graph: AVAudioGraph, frames: UInt32 = 48) throws -> [Float] {
        let buffer = try graph.renderOffline(frames: frames)
        let data = try XCTUnwrap(buffer.floatChannelData)
        rightSamples = Array(UnsafeBufferPointer(start: data[1], count: Int(buffer.frameLength)))
        return Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
    }
    private func jump(_ samples: [Float]) -> Float {
        zip(samples, samples.dropFirst()).map { abs($0 - $1) }.max() ?? 0
    }
    private func installSource(_ graph: AVAudioGraph, rate: Double, constant: Bool,
                               phase: UnsafeMutablePointer<Double>) throws -> AVAudioSourceNode {
        let engine = try property("engine", of: graph, as: AVAudioEngine.self)
        let converter = try property("converter", of: graph, as: AVAudioMixerNode.self)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let increment = 2 * Double.pi * 440 / rate
        let source = AVAudioSourceNode(format: format) { _, _, frames, list in
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            for frame in 0..<Int(frames) {
                let value: Float = constant ? 0.25 : 0.25 * Float(sin(phase.pointee))
                phase.pointee += increment
                if phase.pointee > 2 * Double.pi { phase.pointee -= 2 * Double.pi }
                for buffer in buffers { buffer.mData!.assumingMemoryBound(to: Float.self)[frame] = value }
            }
            return noErr
        }
        engine.attach(source); engine.connect(source, to: converter, format: format)
        return source
    }
    func testSampleExactStereoRampsAtBothRatesAndMuteSharesTheUnit() throws {
        for rate in [44_100.0, 48_000.0] {
            let graph = AVAudioGraph(); try graph.configure(.init(sampleRate: rate, offline: true))
            let phase = UnsafeMutablePointer<Double>.allocate(capacity: 1); phase.initialize(to: 0)
            defer { graph.stop(); phase.deinitialize(count: 1); phase.deallocate() }
            let source = try installSource(graph, rate: rate, constant: true, phase: phase)
            _ = source
            graph.connect(instrument: nil, inserts: []); try graph.start()
            _ = try samples(graph)
            let duration = Int((rate * 0.01).rounded())
            let token = graph.fade(silent: true)
            XCTAssertFalse(graph.fadeReached(token), "A command alone cannot acknowledge rendering")
            var down = try samples(graph, frames: UInt32(duration - 1))
            XCTAssertEqual(down, rightSamples, "Stereo gain is identical on both channels")
            XCTAssertFalse(graph.fadeReached(token), "Ack cannot precede final ramp sample")
            down += try samples(graph, frames: 1)
            XCTAssertTrue(graph.fadeReached(token))
            for i in down.indices { XCTAssertEqual(down[i], 0.25 * (1 - Float(i + 1) / Float(duration)), accuracy: 3e-6) }
            let upToken = graph.fade(silent: false)
            XCTAssertFalse(graph.fadeReached(upToken))
            let up = try samples(graph, frames: UInt32(duration))
            XCTAssertEqual(up, rightSamples)
            XCTAssertTrue(graph.fadeReached(upToken))
            for i in up.indices { XCTAssertEqual(up[i], 0.25 * Float(i + 1) / Float(duration), accuracy: 3e-6) }
            graph.setMuted(true)
            let muted = try samples(graph, frames: UInt32(duration))
            XCTAssertEqual(muted.last!, 0, accuracy: 1e-8)
            graph.stop(); try graph.start()
            XCTAssertEqual(try samples(graph).max()!, 0, accuracy: 1e-8)
            graph.setMuted(false)
            XCTAssertEqual(try samples(graph, frames: UInt32(duration)).last!, 0.25, accuracy: 3e-6)
            print("AUDIO-FADE rate=\(rate) frames=\(duration), envelope down=\(stride(from: 0, to: duration, by: duration/5).map { down[$0] }), last=\(down.last!), upLast=\(up.last!)")
        }
    }
    /// Two strips share one engine. Stopping or muting one strip while its
    /// sibling keeps the engine rendering must not write render-owned fade
    /// fields (C reset): its gain moves only through the atomic ramp, and the
    /// receipt comes from rendering. Once the whole engine has stopped, the
    /// reset jump is safe again and a restart begins at the stored mute.
    func testStoppingOneStripWhileASiblingRendersRampsInsteadOfResetting() throws {
        let rate = 48_000.0, duration = 480
        let root = AVAudioGraph(); try root.configure(.init(sampleRate: rate, offline: true))
        let first = try XCTUnwrap(root.makeChannelGraph() as? AVAudioGraph)
        let second = try XCTUnwrap(root.makeChannelGraph() as? AVAudioGraph)
        try first.configure(.init(sampleRate: rate, offline: true))
        try second.configure(.init(sampleRate: rate, offline: true))
        let phases = (0..<2).map { _ -> UnsafeMutablePointer<Double> in
            let phase = UnsafeMutablePointer<Double>.allocate(capacity: 1); phase.initialize(to: 0); return phase
        }
        defer {
            second.stop(); first.stop(); root.stop()
            for phase in phases { phase.deinitialize(count: 1); phase.deallocate() }
        }
        _ = try installSource(first, rate: rate, constant: true, phase: phases[0])
        _ = try installSource(second, rate: rate, constant: true, phase: phases[1])
        for graph in [root, first, second] { graph.connect(instrument: nil, inserts: []); try graph.start() }
        XCTAssertEqual(try samples(root).last!, 0.5, accuracy: 3e-6, "Both strips sum at the master")

        // Silence the second strip, then stop it while the first keeps rendering.
        let down = second.fade(silent: true)
        _ = try samples(root, frames: UInt32(duration))
        XCTAssertTrue(second.fadeReached(down))
        XCTAssertEqual(try samples(root, frames: 1)[0], 0.25, accuracy: 3e-6)
        second.stop()
        let afterStop = second.fade(silent: false)
        XCTAssertNotEqual(afterStop, down, "Stop restores the audible target")
        XCTAssertFalse(second.fadeReached(afterStop),
                       "Main never acknowledges a strip the shared engine still renders")
        let ramp = try samples(root, frames: UInt32(duration))
        XCTAssertEqual(ramp[0], 0.25 + 0.25 / Float(duration), accuracy: 3e-6,
                       "No jump: the stopped strip rises by one ramp step")
        XCTAssertLessThanOrEqual(jump(ramp), 0.25 / Float(duration) + 3e-6)
        XCTAssertEqual(ramp.last!, 0.5, accuracy: 3e-6)
        XCTAssertTrue(second.fadeReached(afterStop), "The receipt comes from rendering")

        // Mute on the stopped strip while the sibling still renders.
        second.setMuted(true)
        let muted = second.fade(silent: false) // returns the current silent command
        XCTAssertFalse(second.fadeReached(muted))
        let mutedRamp = try samples(root, frames: UInt32(duration))
        XCTAssertLessThanOrEqual(jump(mutedRamp), 0.25 / Float(duration) + 3e-6)
        XCTAssertEqual(mutedRamp.last!, 0.25, accuracy: 3e-6)
        XCTAssertTrue(second.fadeReached(muted))

        // The last running graph stops the engine; reset is allowed again.
        first.stop(); root.stop()
        first.setMuted(true)
        let quiet = first.fade(silent: false)
        XCTAssertTrue(first.fadeReached(quiet), "A stopped engine takes the reset jump at once")
        for graph in [root, first, second] { try graph.start() }
        XCTAssertEqual(try samples(root).max()!, 0, accuracy: 1e-8, "Restart begins at the stored mute")
        print("AUDIO-FADE-SIBLING first=\(ramp[0]) maxStep=\(jump(ramp)) mutedLast=\(mutedRamp.last!)")
    }
    /// AudioHost order: children stop before the root, and on start the root
    /// starts the engine before the children apply mute. A mute requested
    /// while rendering but never rendered must not play its old gain after
    /// the restart: the graph that stops the engine settles every fade.
    func testEngineStopSettlesUnrenderedSiblingFadesBeforeRestart() throws {
        let rate = 48_000.0
        let root = AVAudioGraph(); try root.configure(.init(sampleRate: rate, offline: true))
        let first = try XCTUnwrap(root.makeChannelGraph() as? AVAudioGraph)
        let second = try XCTUnwrap(root.makeChannelGraph() as? AVAudioGraph)
        try first.configure(.init(sampleRate: rate, offline: true))
        try second.configure(.init(sampleRate: rate, offline: true))
        let phases = (0..<2).map { _ -> UnsafeMutablePointer<Double> in
            let phase = UnsafeMutablePointer<Double>.allocate(capacity: 1); phase.initialize(to: 0); return phase
        }
        defer {
            second.stop(); first.stop(); root.stop()
            for phase in phases { phase.deinitialize(count: 1); phase.deallocate() }
        }
        _ = try installSource(first, rate: rate, constant: true, phase: phases[0])
        _ = try installSource(second, rate: rate, constant: true, phase: phases[1])
        for graph in [root, first, second] { graph.connect(instrument: nil, inserts: []); try graph.start() }
        XCTAssertEqual(try samples(root).last!, 0.5, accuracy: 3e-6)
        second.setMuted(true) // requested while rendering, never rendered
        first.stop(); second.stop(); root.stop()
        let settled = second.fade(silent: false) // current command: silent (muted)
        XCTAssertTrue(second.fadeReached(settled), "The engine stop settled the sibling's fade")
        try root.start(); try first.start()
        second.setMuted(true); try second.start()
        let restart = try samples(root, frames: 48)
        XCTAssertEqual(restart[0], 0.25, accuracy: 3e-6, "The muted strip is silent from the first sample")
        XCTAssertEqual(restart.max()!, 0.25, accuracy: 3e-6)
    }
    /// Renderdiagnose: one count per render call in which a NaN/Inf sample
    /// reaches the strip's fade, also while muted; finite audio never counts;
    /// the total survives a rebuild of the strip.
    func testNonFiniteStripOutputCountsOneBlockPerRenderCall() throws {
        let rate = 48_000.0
        let graph = AVAudioGraph(); try graph.configure(.init(sampleRate: rate, offline: true))
        let mode = UnsafeMutablePointer<Int>.allocate(capacity: 1); mode.initialize(to: 0)
        defer { graph.stop(); mode.deinitialize(count: 1); mode.deallocate() }
        let engine = try property("engine", of: graph, as: AVAudioEngine.self)
        let converter = try property("converter", of: graph, as: AVAudioMixerNode.self)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let source = AVAudioSourceNode(format: format) { _, _, frames, list in
            let bad: [Float] = [0.25, .nan, .infinity, -.infinity]
            for (index, buffer) in UnsafeMutableAudioBufferListPointer(list).enumerated() {
                let samples = buffer.mData!.assumingMemoryBound(to: Float.self)
                for frame in 0..<Int(frames) { samples[frame] = 0.25 }
                // Only the right channel, only frame 3: one bad sample per call.
                if index == 1 && frames > 3 { samples[3] = bad[mode.pointee] }
            }
            return noErr
        }
        engine.attach(source); engine.connect(source, to: converter, format: format)
        graph.connect(instrument: nil, inserts: []); try graph.start()
        for _ in 0..<3 { _ = try graph.renderOffline(frames: 48) }
        XCTAssertEqual(graph.invalidRenderBlocks, 0, "Finite audio never counts")
        for value in 1...3 {
            mode.pointee = value
            _ = try graph.renderOffline(frames: 48); _ = try graph.renderOffline(frames: 48)
        }
        XCTAssertEqual(graph.invalidRenderBlocks, 6, "NaN, +Inf and -Inf: one count per render call")
        graph.setMuted(true)
        for _ in 0..<(480 / 48 + 2) { _ = try graph.renderOffline(frames: 48) }
        XCTAssertEqual(graph.invalidRenderBlocks, 18, "Gain 0 still sees the strip's invalid input")
        mode.pointee = 0
        _ = try graph.renderOffline(frames: 48)
        XCTAssertEqual(graph.invalidRenderBlocks, 18)
        graph.stop(); try graph.configure(.init(sampleRate: rate, offline: true))
        XCTAssertEqual(graph.invalidRenderBlocks, 18, "A rebuilt strip keeps the archived total")
    }
    func testAppleDelayBypassKeepsSignalInEveryFiveMillisecondWindow() throws {
        let effect = AVAudioUnitDelay()
        effect.delayTime = 0.25; effect.feedback = 0; effect.wetDryMix = 50
        let graph = AVAudioGraph()
        let trace = Trace()
        let host = try AudioHost(components: OfflineEffectSource(effect), graph: graph,
            runtime: FakeRuntime(trace: trace), windows: FakeWindows(trace: trace), configuration: .init(offline: true))
        let phase = UnsafeMutablePointer<Double>.allocate(capacity: 1); phase.initialize(to: 0)
        defer { host.shutdown(); phase.deinitialize(count: 1); phase.deallocate() }
        let desc = effect.audioComponentDescription
        let insert = InstrumentInsert(id: UUID(), plugin: .init(identity: .init(componentType: desc.componentType,
            componentSubType: desc.componentSubType, componentManufacturer: desc.componentManufacturer)))
        var channel = InstrumentChannel(inserts: [insert]); host.apply(channel)
        _ = try installSource(graph, rate: 48_000, constant: false, phase: phase)
        try host.start()
        for _ in 0..<150 { _ = try samples(graph, frames: 512) }
        let window = 240 // 5 ms at 48 kHz
        for bypass in [true, false] {
            channel.inserts[0].bypassed = bypass; host.apply(channel)
            XCTAssertEqual(host.status[.insert(insert.id)], bypass ? .bypass : .loaded)
            var signal: [Float] = []
            for _ in 0..<16 { signal += try samples(graph, frames: 512) }
            let lowestWindowPeak = stride(from: 0, through: signal.count - window, by: window).map {
                signal[$0..<$0 + window].map(abs).max() ?? 0
            }.min() ?? 0
            XCTAssertGreaterThan(lowestWindowPeak, 0.025, "Bypass must not make a >= 5 ms hole")
            print("AUDIO-BYPASS Apple Delay off=\(bypass) smallest-5ms-peak=\(lowestWindowPeak)")
        }
    }
    func testRenderSourceCapturesOnlyPointerAndCPathHasNoRealtimeAllocationOrLocks() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let swift = try String(contentsOf: root.appendingPathComponent("Sources/PlanariumAudio/PlanariumFade.swift"))
        let start = try XCTUnwrap(swift.range(of: "override var internalRenderBlock"))
        let end = try XCTUnwrap(swift.range(of: "    func reset", range: start.upperBound..<swift.endIndex))
        let render = String(swift[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(render.contains("let state = state")); XCTAssertTrue(render.contains("planarium_fade_render(state, outputData, frames)"))
        for forbidden in ["self", "[weak", "[unowned", "Array", "allocate", "print(", "NSLock", "Dispatch"] {
            XCTAssertFalse(render.contains(forbidden), "Render closure cannot contain \(forbidden)")
        }
        let c = try String(contentsOf: root.appendingPathComponent("Sources/PlanariumFadeDSP/PlanariumFadeDSP.c"))
        let cStart = try XCTUnwrap(c.range(of: "void planarium_fade_render("))
        let cRender = String(c[cStart.lowerBound...])
        for forbidden in ["malloc", "calloc", "free(", "printf", "mutex", "lock("] { XCTAssertFalse(cRender.contains(forbidden)) }
        XCTAssertTrue(cRender.contains("memory_order_acquire")); XCTAssertTrue(cRender.contains("memory_order_release"))
    }
}

extension FadeOfflineTests {
    func testRundeACatalogExcludesRegisteredInternalFadeWithoutInstantiatingIt() {
        let description = AudioComponentDescription(componentType: kAudioUnitType_Effect,
            componentSubType: 0x50666465, componentManufacturer: 0x506c6e6d, componentFlags: 0, componentFlagsMask: 0)
        AUAudioUnit.registerSubclass(PlanariumFade.self, as: description, name: "Planarium: Fade", version: 1)
        XCTAssertFalse(AVAudioUnitComponentManager.shared().components(matching: description).isEmpty)
        let catalog = AudioUnitEffectCatalog(source: SystemAudioUnitComponentSource())
        XCTAssertFalse(catalog.availableEffects().contains { $0.identity.componentManufacturer == 0x506c6e6d })
        XCTAssertFalse(catalog.availableInstruments().contains { $0.identity.componentManufacturer == 0x506c6e6d })
    }
}
