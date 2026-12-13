import AudioToolbox
import AVFoundation
import Foundation
import PlanariumMusicCore
import PlanariumObjCCatch
@_spi(AudioHost) import PlanariumSoundCore
import PlanariumHostClockDSP

/// Sole native-engine adapter, owned by AudioHost. The persistent converter
/// mixer preserves the instrument's native channel count (DLS is mono), as
/// in AVAudioEngineOutputHost. Connections change only at differing edges.
@MainActor public final class AVAudioGraph: MixerGraphBoundary {
    private var engine: AVAudioEngine
    private let makeEngine: @MainActor () -> AVAudioEngine
    private let selectDevice: @MainActor (AVAudioEngine, UInt32) throws -> Void
    private let converter = AVAudioMixerNode()
    private let channelMixer = AVAudioMixerNode()
    private let channelGain = AVAudioUnitEQ(numberOfBands: 0)
    private weak var parent: AVAudioGraph?
    private final class WeakGraph { weak var value: AVAudioGraph?; init(_ value: AVAudioGraph) { self.value = value } }
    private var branches: [WeakGraph] = []
    private var masterMeterInstalled = false
    private let gain = AVAudioUnitEQ(numberOfBands: 0)
    private var fadeNode: AVAudioUnit?
    private var fadeUnit: PlanariumFade? { fadeNode?.auAudioUnit as? PlanariumFade }
    private var transitionSilent = false
    /// Set when the owning strip begins to close: from then until detach no
    /// request, stop or mute settle ever opens this strip again.
    private var closing = false
    public func beginClose() { closing = true }
    /// Counts of fade units this graph has already dropped (rebuild/close).
    /// Archived only after the node is detached (no later render can add).
    private var retiredInvalidBlocks: UInt64 = 0
    public var invalidRenderBlocks: UInt64 { retiredInvalidBlocks &+ (fadeUnit?.invalidBlocks ?? 0) }
    private func retireFadeCount() { retiredInvalidBlocks &+= fadeUnit?.invalidBlocks ?? 0 }
    private var muted = false
    private var nodes: [UUID: AVAudioUnit] = [:]
    private var hostClock = HostMusicalClock()
    private var hostBindings: [UUID: PlanariumHostClockBinding] = [:]
    public func setHostMusicalClock(_ clock: HostMusicalClock) {
        precondition(nodes.isEmpty, "Install host clock before attaching plug-ins")
        hostClock = clock
    }
    private var instrumentIDs: Set<UUID> = []
    private var formats: [UUID: AVAudioFormat] = [:]
    private var format: AVAudioFormat?
    private var configuration: AudioHostConfiguration?
    private var meterInstalled = false
    private var running = false
    private var engineAvailability = ScheduleAvailability()
    private var explicitDeviceAttempted = false
    private var changeHandler: (@MainActor @Sendable () -> Void)?
    private let observation = EngineConfigurationObservation()
    private var observationGeneration: UInt64 = 0
    private var changePending = false
    /// One output bus and its complete destination set (fan-out). AVAudioEngine
    /// replaces the whole set on every connect, so the plan owns it whole.
    private struct Edge {
        let source: AVAudioNode
        let destinations: [AVAudioNode]
        let format: AVAudioFormat
        init(source: AVAudioNode, destination: AVAudioNode, format: AVAudioFormat) {
            self.source = source; destinations = [destination]; self.format = format
        }
        init(source: AVAudioNode, destinations: [AVAudioNode], format: AVAudioFormat) {
            self.source = source; self.destinations = destinations; self.format = format
        }
        var destination: AVAudioNode { destinations[0] }
        func matches(_ other: Edge) -> Bool {
            source === other.source && destinations.count == other.destinations.count
                && zip(destinations, other.destinations).allSatisfy { $0 === $1 } && format == other.format
        }
    }
    /// A send of this strip: its own gain over the whole stored range (−120…+6 dB,
    /// two stages because one native gain stops at −96 dB) and its own 10 ms gate
    /// for solo, ending at the root's summing mixer of its bus.
    private final class SendPath {
        let id: UUID
        let bus: Int
        let preFader: Bool
        let gain = AVAudioUnitEQ(numberOfBands: 0)
        let trim = AVAudioUnitEQ(numberOfBands: 0)
        let gate: AVAudioUnit
        func setLevel(_ decibels: Double) {
            let level = min(decibels, InstrumentChannel.maximumLevelDecibels)
            let main = max(level, -96)
            gain.globalGain = Float(main)
            trim.globalGain = Float(max(level - main, -96))
        }
        var gateUnit: PlanariumFade? { gate.auAudioUnit as? PlanariumFade }
        var open: Bool
        init(_ send: GraphSend, gate: AVAudioUnit) {
            id = send.id; bus = send.bus; preFader = send.preFader; self.gate = gate; open = send.sounding
        }
    }
    private var sendPaths: [UUID: SendPath] = [:]
    private var desiredSends: [GraphSend] = []
    /// The dry gate after pan and fader (solo); the meter reads its output.
    private var dryNode: AVAudioUnit?
    private var dryUnit: PlanariumFade? { dryNode?.auAudioUnit as? PlanariumFade }
    private var dryEnabled = true
    /// An aux branch is fed by the root's summing mixer of this bus instead of an instrument.
    private var auxBus: Int?
    /// Root only: one summing mixer per used bus; sends feed it, its aux strip pulls it.
    private var busMixers: [Int: AVAudioMixerNode] = [:]
    private var edges: [ObjectIdentifier: Edge] = [:]
    public convenience init() {
        self.init(makeEngine: { AVAudioEngine() }, selectDevice: { engine, requested in
            guard let output = engine.outputNode.audioUnit else { throw PluginLoadError("No audio output device") }
            var device = requested
            let result = AudioUnitSetProperty(output, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                               &device, UInt32(MemoryLayout<UInt32>.size))
            guard result == noErr else { throw PluginLoadError("Audio device selection failed (\(result))") }
        })
    }
    /// Native construction/device application seams; tests never select a
    /// physical output or start a device engine.
    internal init(makeEngine: @escaping @MainActor () -> AVAudioEngine,
                  selectDevice: @escaping @MainActor (AVAudioEngine, UInt32) throws -> Void) {
        self.makeEngine = makeEngine; self.selectDevice = selectDevice; engine = makeEngine()
    }
    private init(parent: AVAudioGraph) {
        self.parent = parent; engine = parent.engine
        hostClock = parent.hostClock
        engineAvailability = parent.engineAvailability
        makeEngine = parent.makeEngine; selectDevice = parent.selectDevice
    }
    public func makeChannelGraph() -> any AudioGraphBoundary {
        let root = parent ?? self
        let branch = AVAudioGraph(parent: root)
        root.branches.append(WeakGraph(branch))
        return branch
    }
    public func makeAuxGraph(bus: Int) -> any AudioGraphBoundary {
        let root = parent ?? self
        let branch = AVAudioGraph(parent: root)
        branch.auxBus = bus
        root.branches.append(WeakGraph(branch))
        return branch
    }
    /// Root only, created on first use while configured; detached with the root's nodes.
    private func busMixer(_ bus: Int) -> AVAudioMixerNode? {
        let root = parent ?? self
        if let existing = root.busMixers[bus] { return existing }
        guard root.format != nil else { return nil }
        let mixer = AVAudioMixerNode()
        do { try root.catching { root.engine.attach(mixer) } } catch { return nil }
        root.busMixers[bus] = mixer
        return mixer
    }
    /// Root only: the aux branch whose return currently pulls each bus mixer.
    private var busOwners: [Int: ObjectIdentifier] = [:]
    /// The root's bus mixer output belongs to the aux branch that wired it last;
    /// an older branch of the same bus (retiring while its successor already
    /// plays) never cuts its successor's return.
    private func disconnectOwned(_ node: AVAudioNode) {
        guard node.engine === engine else { return }
        if let auxBus, let root = parent, root.busMixers[auxBus] === node {
            guard root.busOwners[auxBus] == ObjectIdentifier(self) else { return }
            root.busOwners[auxBus] = nil
        }
        releaseOutput(node)
    }
    private func detachBusMixers() {
        busOwners.removeAll()
        for mixer in busMixers.values where mixer.engine === engine { safeDetach(mixer) }
        busMixers.removeAll()
    }
    public func setSends(_ sends: [GraphSend]) {
        desiredSends = sends
        for send in sends {
            guard let path = sendPaths[send.id], path.bus == send.bus, path.preFader == send.preFader else { continue }
            path.setLevel(send.levelDecibels)
            path.open = send.sounding
            settle(path.gateUnit, silent: !path.open)
        }
    }
    public func setDryEnabled(_ enabled: Bool) {
        dryEnabled = enabled
        settle(dryUnit, silent: !enabled)
    }
    /// Detached send paths of this strip that the desired set no longer has in
    /// the same shape (bus or tap changed, removed). Only called while the
    /// source envelope is silent or nothing renders.
    @discardableResult private func reconcileSendPaths() -> [UUID: PluginLoadError] {
        var failures: [UUID: PluginLoadError] = [:]
        guard let format else { return failures }
        let wanted = Dictionary(desiredSends.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, path) in sendPaths where wanted[id].map({ $0.bus != path.bus || $0.preFader != path.preFader }) ?? true {
            detach(path); sendPaths[id] = nil
        }
        for send in desiredSends where sendPaths[send.id] == nil {
            do {
                let gate = try PlanariumFade.makeNode()
                guard let unit = gate.auAudioUnit as? PlanariumFade else { throw PluginLoadError("Invalid send gate") }
                try unit.inputBusses[0].setFormat(format)
                try unit.outputBusses[0].setFormat(format)
                let path = SendPath(send, gate: gate)
                // Not yet attached: nothing renders it, the jump is safe.
                unit.reset(sampleRate: format.sampleRate, silent: !path.open)
                path.setLevel(send.levelDecibels)
                do { try catching { engine.attach(path.gain) }; try catching { engine.attach(path.trim) }; try catching { engine.attach(gate) } }
                catch { detach(path); throw error }
                sendPaths[send.id] = path
            } catch {
                failures[send.id] = error as? PluginLoadError ?? PluginLoadError("Send unavailable")
            }
        }
        return failures
    }
    private func detach(_ path: SendPath) {
        // From the tap downstream: the fan-out into the gain shrinks first.
        for node in [path.gain as AVAudioNode, path.trim, path.gate] {
            if let key = edges.keys.first(where: { edges[$0]?.source === node }) { edges[key] = nil }
            safeDetach(node)
        }
    }
    public func setMasterLevel(decibels: Double) {
        guard decibels.isFinite else { return }
        let root = parent ?? self
        root.gain.globalGain = Float(min(max(decibels, -96), InstrumentChannel.maximumLevelDecibels))
        root.engine.mainMixerNode.outputVolume = decibels < -96 ? 0 : 1
    }
    public func observeConfigurationChange(_ handler: (@MainActor @Sendable () -> Void)?) {
        guard parent == nil else { return }
        removeConfigurationObserver()
        changeHandler = handler
        if handler != nil { installConfigurationObserver() }
    }
    private func removeConfigurationObserver() {
        observationGeneration &+= 1
        changePending = false
        observation.remove()
    }
    private func installConfigurationObserver() {
        guard changeHandler != nil else { return }
        let generation = observationGeneration
        let availability = engineAvailability
        observation.token = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
            object: engine, queue: nil) { [weak self] _ in
            availability.set(false)
            Task { @MainActor [weak self] in
                guard let self, generation == self.observationGeneration, !self.changePending else { return }
                self.changePending = true
                // A notification may be posted inside an engine operation.
                // Leave that stack before retiring/rebuilding the graph.
                Task { @MainActor [weak self] in
                    guard let self, generation == self.observationGeneration else { return }
                    self.changePending = false
                    self.running = false
                    self.changeHandler?()
                }
            }
        }
    }
    private func catching(_ body: () -> Void) throws {
        do { try PlanariumObjCCatch.perform(body) }
        catch { throw PluginLoadError((error as NSError).localizedDescription) }
    }
    public func configure(_ configuration: AudioHostConfiguration) throws {
        if let parent { engine = parent.engine }
        guard configuration.sampleRate.isFinite, configuration.sampleRate > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: configuration.sampleRate, channels: 2),
              !(configuration.offline && configuration.deviceID != nil) else { throw PluginLoadError("Invalid audio configuration") }
        removeConfigurationObserver()
        stop()
        if let parent { engineAvailability = parent.engineAvailability }
        else { engineAvailability.set(false); engineAvailability = ScheduleAvailability() }
        for edge in edges.values { disconnectOwned(edge.source) }
        edges.removeAll()
        for (id, node) in nodes { safeDetach(node, instance: id) }
        hostBindings.removeAll()
        nodes.removeAll(); formats.removeAll(); instrumentIDs.removeAll()
        if parent == nil, gain.engine != nil { safeDetach(gain) }
        if let fadeNode, fadeNode.engine != nil { safeDetach(fadeNode) }
        retireFadeCount(); fadeNode = nil
        if let dryNode, dryNode.engine != nil { safeDetach(dryNode) }
        dryNode = nil
        for path in sendPaths.values { detach(path) }
        sendPaths.removeAll()
        if parent == nil { detachBusMixers() }
        if converter.engine != nil { safeDetach(converter) }
        if channelMixer.engine != nil { safeDetach(channelMixer) }
        if channelGain.engine != nil { safeDetach(channelGain) }
        self.format = nil; self.configuration = nil
        // A node that could not leave safely is never attached again or carried
        // into a new engine: the graph stays unconfigured until a retry frees it.
        _ = retryUndetached()
        guard undetached.isEmpty else { throw PluginLoadError("Audio graph teardown incomplete") }
        if parent == nil, engine.isInManualRenderingMode { engine.disableManualRenderingMode() }
        if parent == nil, configuration.deviceID == nil, explicitDeviceAttempted {
            // A fresh engine has the same system-following output policy as
            // program startup. All old taps, edges and nodes are detached above.
            engine = makeEngine()
            explicitDeviceAttempted = false
        }
        if parent != nil { /* The root owns output format and device selection. */ }
        else if configuration.offline {
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        } else if let requested = configuration.deviceID {
            explicitDeviceAttempted = true
            try selectDevice(engine, requested)
        }
        do {
            try catching { engine.attach(converter) }
            try catching { engine.attach(channelMixer) }
            try catching { engine.attach(channelGain) }
            if parent == nil { try catching { engine.attach(gain) }; setMasterLevel(decibels: 0) }
            let fadeNode = try PlanariumFade.makeNode()
            self.fadeNode = fadeNode
            guard let fade = fadeNode.auAudioUnit as? PlanariumFade else { throw PluginLoadError("Invalid fade unit") }
            try fade.inputBusses[0].setFormat(format)
            try fade.outputBusses[0].setFormat(format)
            fade.reset(sampleRate: format.sampleRate, silent: muted)
            try catching { engine.attach(fadeNode) }
            let dryNode = try PlanariumFade.makeNode()
            self.dryNode = dryNode
            guard let dry = dryNode.auAudioUnit as? PlanariumFade else { throw PluginLoadError("Invalid fade unit") }
            try dry.inputBusses[0].setFormat(format)
            try dry.outputBusses[0].setFormat(format)
            dry.reset(sampleRate: format.sampleRate, silent: !dryEnabled)
            try catching { engine.attach(dryNode) }
        } catch {
            for node in [converter as AVAudioNode, channelMixer, channelGain, parent == nil ? gain : nil, self.fadeNode, self.dryNode].compactMap({ $0 }) where node.engine === engine {
                safeDetach(node)
            }
            retireFadeCount(); self.fadeNode = nil; self.dryNode = nil; self.format = nil
            throw error
        }
        self.format = format; self.configuration = configuration
        installConfigurationObserver()
    }
    public func attach(_ instance: PluginInstance, instrument: Bool) throws {
        guard let node = instance.unit?.audioNode, let format else { throw PluginLoadError("Missing Audio Unit or format") }
        let au = node.auAudioUnit
        guard au.outputBusses.count > 0 else { throw PluginLoadError("Audio Unit has no output bus") }
        let offered: AVAudioFormat
        if instrument {
            guard let native = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate,
                                            channels: au.outputBusses[0].format.channelCount) else { throw PluginLoadError("Invalid instrument format") }
            offered = native
        } else {
            guard au.inputBusses.count > 0 else { throw PluginLoadError("Insert has no input bus") }
            offered = format
        }
        if au.renderResourcesAllocated { au.deallocateRenderResources() }
        let binding = try instance.bindHostClock(hostClock, sampleRate: offered.sampleRate, offline: configuration?.offline == true)
        if !instrument { try au.inputBusses[0].setFormat(offered) }
        try au.outputBusses[0].setFormat(offered)
        do { try catching { engine.attach(node) } }
        catch {
            safeDetach(node)
            throw error
        }
        nodes[instance.id] = node; formats[instance.id] = offered
        hostBindings[instance.id] = binding
        if instrument { instrumentIDs.insert(instance.id) }
    }
    public func remove(_ instance: PluginInstance) {
        guard let node = nodes.removeValue(forKey: instance.id) else { return }
        for (key, edge) in edges where edge.source === node || edge.destination === node {
            disconnectOwned(edge.source); edges[key] = nil
        }
        safeDetach(node, instance: instance.id); formats[instance.id] = nil; instrumentIDs.remove(instance.id)
        hostBindings[instance.id] = nil
    }
    @discardableResult public func connect(instrument: PluginInstance?, inserts: [PluginInstance]) -> AudioGraphConnectionResult {
        var result = AudioGraphConnectionResult()
        guard let format, let fadeNode, let dryNode else { return result }
        result.rejectedSends = reconcileSendPaths()
        for send in desiredSends where sendPaths[send.id] != nil && busMixer(send.bus) == nil {
            result.rejectedSends[send.id] = PluginLoadError("Bus \(send.bus) unavailable")
        }
        var accepted = inserts
        var acceptedInstrument = instrument
        // Each failed local edge removes one candidate. Rebuild the remaining
        // chain in the same call, never publish a half-wired edges dictionary.
        while true {
            var ordered: [Edge] = []
            if let auxBus {
                guard let input = busMixer(auxBus) else { result.failure = PluginLoadError("Bus input unavailable"); return result }
                ordered.append(Edge(source: input, destination: converter, format: format))
            } else if let instrument = acceptedInstrument, let node = nodes[instrument.id], let native = formats[instrument.id] {
                ordered.append(Edge(source: node, destination: converter, format: native))
            }
            var source: AVAudioNode = converter
            for instance in accepted {
                guard let node = nodes[instance.id] else { continue }
                ordered.append(Edge(source: source, destination: node, format: format))
                source = node
            }
            // Inserts → shared envelope → pre taps | pan → fader → post taps | dry gate → master.
            let paths = desiredSends.filter { result.rejectedSends[$0.id] == nil }.compactMap { sendPaths[$0.id] }
            ordered.append(Edge(source: source, destination: fadeNode, format: format))
            ordered.append(Edge(source: fadeNode, destinations: [channelMixer] + paths.filter(\.preFader).map(\.gain), format: format))
            ordered.append(Edge(source: channelMixer, destination: channelGain, format: format))
            ordered.append(Edge(source: channelGain, destinations: [dryNode] + paths.filter { !$0.preFader }.map(\.gain), format: format))
            ordered.append(Edge(source: dryNode, destination: engine.mainMixerNode, format: format))
            for path in paths {
                guard let target = busMixer(path.bus) else { continue } // rejected above
                ordered.append(Edge(source: path.gain, destination: path.trim, format: format))
                ordered.append(Edge(source: path.trim, destination: path.gate, format: format))
                ordered.append(Edge(source: path.gate, destination: target, format: format))
            }
            if parent == nil {
                ordered.append(Edge(source: engine.mainMixerNode, destination: gain, format: format))
                ordered.append(Edge(source: gain, destination: engine.outputNode, format: format))
            }
            let desired = Dictionary(uniqueKeysWithValues: ordered.map { (ObjectIdentifier($0.source), $0) })
            for (key, old) in edges where desired[key].map({ old.matches($0) }) != true {
                disconnectOwned(old.source)
                edges[key] = nil
            }
            var rejectedEdge: Edge?
            var rejection: PluginLoadError?
            for edge in ordered {
                let key = ObjectIdentifier(edge.source)
                guard edges[key].map({ $0.matches(edge) }) != true else { continue }
                do {
                    try wire(edge)
                    edges[key] = edge
                    if let auxBus, let root = parent, root.busMixers[auxBus] === edge.source { root.busOwners[auxBus] = ObjectIdentifier(self) }
                } catch {
                    rejectedEdge = edge
                    rejection = error as? PluginLoadError ?? PluginLoadError("Graph connection failed")
                    break
                }
            }
            // A running engine silently drops a new strip's edge into the
            // main mixer (strip added during playback, Owner 20.10.2026);
            // edges inside a strip are applied with the next render. Verify
            // the master edge, rewire it with the engine stopped, and reject
            // it like a native failure if it still does not exist.
            // The same holds for every edge into a summing mixer (master and
            // bus inputs) and for fan-outs: verify the whole destination set.
            let mixers = Set([ObjectIdentifier(engine.mainMixerNode)] + (parent ?? self).busMixers.values.map(ObjectIdentifier.init))
            let unwired = ordered.filter { edge in
                edge.source.engine === engine && !isWired(edge)
                    && (edge.destinations.count > 1 || edge.destinations.contains { mixers.contains(ObjectIdentifier($0)) })
            }
            if rejectedEdge == nil, !unwired.isEmpty {
                let resume = engine.isRunning
                if resume { engine.stop() }
                for edge in unwired { try? wire(edge) }
                if resume {
                    planarium_host_clock_reset_render_epoch(hostClock.storage)
                    do { try catching { engine.prepare() }; try engine.start() }
                    catch { result.failure = error as? PluginLoadError ?? PluginLoadError("Audio restart failed"); return result }
                }
                if let lost = unwired.first(where: { !isWired($0) }) {
                    rejectedEdge = lost; rejection = PluginLoadError(lost.destination === engine.mainMixerNode ? "Master connection failed" : "Send connection failed")
                }
            }
            guard let rejectedEdge, let rejection else { return result }
            // Includes the failing source: connect may have changed it before
            // raising. No stale edge survives the failed transaction.
            for edge in ordered { disconnectOwned(edge.source) }
            edges.removeAll()
            if let failed = accepted.first(where: { nodes[$0.id] === rejectedEdge.destination }) ??
                accepted.first(where: { nodes[$0.id] === rejectedEdge.source }) {
                result.rejected[failed.id] = rejection
                accepted.removeAll { $0.id == failed.id }
            } else if let failed = acceptedInstrument, nodes[failed.id] === rejectedEdge.source {
                result.rejected[failed.id] = rejection
                acceptedInstrument = nil
            } else {
                result.failure = rejection
                return result
            }
        }
    }
    /// A failed connection query is no proof of "not wired": it counts as unwired
    /// (the caller rewires or rejects) and is counted.
    private func isWired(_ edge: Edge) -> Bool {
        guard let points = try? outputPoints(edge.source) else { connectionRuleFailures += 1; return false }
        return edge.destinations.allSatisfy { node in points.contains { $0.node === node } }
    }
    /// A single destination keeps the engine's own bus choice; a fan-out keeps
    /// the input bus of every destination it already feeds and names a fresh
    /// input bus on a new summing mixer (bus 0 elsewhere). Connecting a set of
    /// points replaces the source's whole set, so a fan-out is never cut first.
    private func wire(_ edge: Edge) throws {
        let current = try outputPoints(edge.source)
        if edge.destinations.count == 1, current.count <= 1 {
            try catching { engine.connect(edge.source, to: edge.destination, format: edge.format) }
            return
        }
        let points = edge.destinations.map { node in
            current.first { $0.node === node }
                ?? AVAudioConnectionPoint(node: node, bus: (node as? AVAudioMixerNode)?.nextAvailableInputBus ?? 0)
        }
        try catching { engine.connect(edge.source, to: points, fromBus: 0, format: edge.format) }
    }

    // MARK: Native connection rule
    //
    // AVAudioEngine fails (measured in FIRSTofFIFTH 1.20.158/159) when a node
    // with several destinations is cut whole and a former destination is later
    // detached, and when a destination is detached while a fan-out still points
    // at it. Every disconnect and detach of this graph goes through these three
    // functions: a fan-out first shrinks to one destination before it is cut,
    // and a node leaves only after every fan-out into it has dropped it. A
    // failed connection query never counts as "unconnected": the node stays.

    /// Native operation seam for the contract probes (nil in production); a
    /// probe may raise to stand for a native failure at exactly that step.
    internal var nativeOperation: ((NativeOperation, AVAudioNode) throws -> Void)?
    internal enum NativeOperation { case query, disconnectOutput, detach }
    /// Native connection steps that raised (each counted once, where it is handled).
    public private(set) var connectionRuleFailures = 0
    /// Nodes the rule could not detach safely. They stay attached and managed,
    /// a plug-in node together with its render binding, until a retry detaches
    /// them; the host releases such a plug-in only then.
    private var undetached: [ObjectIdentifier: (node: AVAudioNode, instance: UUID?, binding: PlanariumHostClockBinding?)] = [:]
    public func holdsUndetached(_ instanceID: UUID) -> Bool { undetached.values.contains { $0.instance == instanceID } }
    public var holdsAnyUndetached: Bool { !undetached.isEmpty }
    public var engineStopped: Bool { !engine.isRunning }
    public func retryUndetached() -> Set<UUID> {
        var freed: Set<UUID> = []
        for (key, entry) in undetached {
            guard entry.node.engine == nil || detachNow(entry.node) else { continue }
            undetached[key] = nil
            if let id = entry.instance { freed.insert(id) }
        }
        return freed
    }

    private func outputPoints(_ node: AVAudioNode) throws -> [AVAudioConnectionPoint] {
        var points: [AVAudioConnectionPoint] = []
        try nativeOperation?(.query, node)
        try catching { points = engine.outputConnectionPoints(for: node, outputBus: 0) }
        return points
    }
    /// Cuts the output of `node`; a fan-out first shrinks to its first destination.
    @discardableResult private func releaseOutput(_ node: AVAudioNode) -> Bool {
        guard node.engine === engine else { return true }
        do {
            let points = try outputPoints(node)
            guard !points.isEmpty else { return true }
            if points.count > 1 { try catching { engine.connect(node, to: [points[0]], fromBus: 0, format: nil) } }
            try nativeOperation?(.disconnectOutput, node)
            try catching { engine.disconnectNodeOutput(node) }
            return true
        } catch { connectionRuleFailures += 1; return false }
    }
    /// Every fan-out that feeds `node` continues to its other destinations only.
    private func releaseInputs(_ node: AVAudioNode) -> Bool {
        do {
            for bus in 0..<node.numberOfInputs {
                var point: AVAudioConnectionPoint?
                try catching { point = engine.inputConnectionPoint(for: node, inputBus: bus) }
                guard let point, let source = point.node else { continue }
                let points = try outputPoints(source).filter { $0.node != nil }
                guard points.count > 1 else { continue }
                let rest = points.filter { $0.node !== node }
                try catching { engine.connect(source, to: rest, fromBus: point.bus, format: nil) }
                // The cached plan of that edge no longer holds; the next connect rewires it.
                for graph in [parent ?? self] + (parent ?? self).branches.compactMap(\.value) {
                    graph.edges[ObjectIdentifier(source)] = nil
                }
            }
            return true
        } catch { connectionRuleFailures += 1; return false }
    }
    /// Detaches `node` under the rule. A node whose connections could not be
    /// read or released stays attached and is kept in `undetached` (with the
    /// render binding of its plug-in) instead of being detached unsafely.
    @discardableResult private func safeDetach(_ node: AVAudioNode, instance: UUID? = nil) -> Bool {
        guard node.engine === engine else { return true }
        if detachNow(node) { return true }
        undetached[ObjectIdentifier(node)] = (node, instance, instance.flatMap { hostBindings[$0] })
        return false
    }
    private func detachNow(_ node: AVAudioNode) -> Bool {
        guard releaseInputs(node), releaseOutput(node) else { return false }
        do {
            try nativeOperation?(.detach, node)
            try catching { engine.detach(node) }
            return true
        } catch { connectionRuleFailures += 1; return false }
    }
    public func setPan(_ pan: Double) { channelMixer.pan = Float(min(max(pan, -1), 1)) }
    public func setLevel(decibels: Double) {
        guard decibels.isFinite else { return }
        channelGain.globalGain = Float(min(max(decibels, -96), InstrumentChannel.maximumLevelDecibels))
        channelMixer.outputVolume = decibels < -96 ? 0 : 1
    }
    public func start() throws {
        if !engine.isRunning { planarium_host_clock_reset_render_epoch(hostClock.storage) }
        try catching { engine.prepare() }; try engine.start(); running = true
        engineAvailability.set(true)
    }
    public func stop() {
        removeMeter(); running = false; transitionSilent = closing
        let root = parent ?? self
        if !root.running && !root.branches.contains(where: { $0.value?.running == true }) {
            root.removeMasterMeter(); engine.stop()
            engineAvailability.set(false)
            // Siblings stopped earlier only requested their ramp while the
            // engine still ran; it may be unrendered or half done. Now that
            // nothing renders, every fade of this engine takes its target so
            // a restart never plays up to 10 ms of the old gain.
            for graph in [root] + root.branches.compactMap(\.value) where graph !== self {
                graph.settleFade(silent: graph.muted || graph.transitionSilent)
                graph.settleGates()
            }
        }
        settleFade(silent: muted || closing)
        settleGates()
    }
    private func settleGates() {
        settle(dryUnit, silent: !dryEnabled)
        for path in sendPaths.values { settle(path.gateUnit, silent: !path.open) }
    }
    private func settle(_ unit: PlanariumFade?, silent: Bool) {
        if engine.isRunning { _ = unit?.request(silent: silent) }
        else { unit?.reset(sampleRate: configuration?.sampleRate ?? 48_000, silent: silent) }
    }
    /// `planarium_fade_reset` writes the render-owned fields and is safe only
    /// while nothing pulls this node. A branch shares the root's engine: when
    /// a sibling (or the root) keeps it running, this strip is still rendered
    /// and only the atomic request may change its gain. Once the engine has
    /// stopped (synchronous) the jump to the target is safe again.
    private func settleFade(silent: Bool) { settle(fadeUnit, silent: silent) }
    public func close() {
        stop(); removeConfigurationObserver(); changeHandler = nil
        for edge in edges.values { disconnectOwned(edge.source) }
        edges.removeAll()
        for (id, node) in nodes { safeDetach(node, instance: id) }
        hostBindings.removeAll()
        nodes.removeAll(); formats.removeAll(); instrumentIDs.removeAll()
        for path in sendPaths.values { detach(path) }
        sendPaths.removeAll()
        for node in [converter as AVAudioNode, channelMixer, channelGain, fadeNode, dryNode, parent == nil ? gain : nil].compactMap({ $0 }) { safeDetach(node) }
        if parent == nil { detachBusMixers() }
        retireFadeCount(); fadeNode = nil; dryNode = nil; format = nil; configuration = nil
    }
    @discardableResult public func fade(silent: Bool) -> UInt32 {
        transitionSilent = silent || closing
        return fadeUnit?.request(silent: transitionSilent || muted) ?? 0
    }
    public func fadeReached(_ token: UInt32) -> Bool { fadeUnit?.reached(token) ?? false }
    public func fadeCompletionProbe(_ token: UInt32) -> @Sendable () -> Bool {
        guard let fadeUnit else { return { false } }
        return fadeUnit.completionProbe(token)
    }
    public func scheduleAvailabilityProbe() -> @Sendable () -> Bool {
        { [engineAvailability] in engineAvailability.isRunning }
    }
    public func setMuted(_ muted: Bool) {
        self.muted = muted
        settleFade(silent: muted || transitionSilent || closing)
    }
    public func installMeter(_ holder: PeakHolder) throws {
        guard running, !meterInstalled else { return }
        guard let dryNode else { return }
        try catching {
            dryNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in holder.accumulate(buffer) }
        }
        meterInstalled = true
    }
    public func removeMeter() {
        guard meterInstalled else { return }
        dryNode?.removeTap(onBus: 0)
        meterInstalled = false
    }
    public func installMasterMeter(_ holder: PeakHolder) throws {
        guard parent == nil else { return }
        let root = parent ?? self
        guard !root.masterMeterInstalled else { return }
        try catching { root.gain.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in holder.accumulate(buffer) } }
        root.masterMeterInstalled = true
    }
    public func removeMasterMeter() {
        guard parent == nil else { return }
        let root = parent ?? self
        guard root.masterMeterInstalled else { return }
        root.gain.removeTap(onBus: 0); root.masterMeterInstalled = false
    }
    /// Offline-only evidence, with no output-node start on a real device.
    public func renderOffline(frames: AVAudioFrameCount = 512) throws -> AVAudioPCMBuffer {
        guard configuration?.offline == true, frames <= engine.manualRenderingMaximumFrameCount,
              let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: frames) else {
            throw PluginLoadError("Offline renderer unavailable")
        }
        switch try engine.renderOffline(frames, to: buffer) {
        case .success: return buffer
        case .insufficientDataFromInputNode: throw PluginLoadError("Offline input exhausted")
        case .cannotDoInCurrentContext: throw PluginLoadError("Offline render busy")
        case .error: throw PluginLoadError("Offline render failed")
        @unknown default: throw PluginLoadError("Unknown offline render result")
        }
    }
}

/// Lifetime cleanup also covers dropping a graph without explicit shutdown.
private final class EngineConfigurationObservation {
    var token: NSObjectProtocol?
    func remove() {
        if let token { NotificationCenter.default.removeObserver(token) }
        token = nil
    }
    deinit { remove() }
}
