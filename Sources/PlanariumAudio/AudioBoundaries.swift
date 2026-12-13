import AppKit
import AVFoundation
import PlanariumMusicCore
import PlanariumSoundCore

public struct PluginLoadError: Error, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    static let graphConstructionTimedOut = PluginLoadError("Audio setup timed out. Please try again.")
}

/// Every mutable AU/UI/graph value is Main-owned. Only the immutable
/// schedule boundary crosses to Q; it never consults a live AU tree there.
@MainActor public protocol PluginUnit: AnyObject {
    var audioNode: AVAudioUnit? { get }
    var parameterDescriptors: [AudioUnitParameterDescriptor] { get }
    /// Musical controls/preset identity, excluding editor geometry and meters.
    /// nil preserves exact opaque-state comparison for unsupported components.
    var musicalStateFingerprint: Data? { get }
    func readState() throws -> Data
    func setState(_ state: Data) throws
    func setBypass(_ bypassed: Bool)
    /// Callback may arrive on any thread. nil synchronously unregisters it.
    func observeBypass(_ changed: (@Sendable (Bool) -> Void)?)
    func scheduleBoundary(identity: SpatialAudioUnitIdentity) -> any AUScheduleBoundary
    /// Parameters only (an insert effect, P-A): captured after load/state
    /// restore; nil when the unit offers none.
    func parameterBoundary(identity: SpatialAudioUnitIdentity) -> (any AUScheduleBoundary)?
    func requestEditor(_ completion: @escaping @MainActor @Sendable (any PluginEditor) -> Void)
    /// Overdue Note-Ons the render ring dropped for this unit (cumulative).
    var lateNoteOns: UInt64 { get }
}

@MainActor public protocol PluginComponentSource {
    func load(_ identity: SpatialAudioUnitIdentity,
              completion: @escaping @MainActor @Sendable (Result<any PluginUnit, PluginLoadError>) -> Void)
}

@MainActor public protocol PluginEditor: AnyObject {
    var controller: NSViewController? { get }
    var initialSize: NSSize { get }
    /// Preferred-size and view-frame events supply THEIR size, not a cached
    /// preferred size. This lets frame-only plug-ins shrink as well as grow.
    func observeSize(_ handler: @escaping @MainActor (NSSize) -> Void)
    func stopObserving()
}

@MainActor public protocol PluginWindow: AnyObject {
    var contentSize: NSSize { get }
    func install(_ editor: any PluginEditor)
    func resize(_ size: NSSize)
    func show(offscreen: Bool)
    func close()
    func clearEditor()
    func observeClose(_ handler: @escaping @MainActor @Sendable () -> Void)
}

@MainActor public protocol PluginWindowFactory {
    func make(title: String, size: NSSize) -> any PluginWindow
}

public struct AudioHostConfiguration: Equatable, Sendable {
    /// nil = current system device. Manual rendering never opens a device.
    public var deviceID: UInt32?
    public var sampleRate: Double
    public var offline: Bool
    public init(deviceID: UInt32? = nil, sampleRate: Double = 48_000, offline: Bool = false) {
        self.deviceID = deviceID; self.sampleRate = sampleRate; self.offline = offline
    }
}

/// One send of a strip as the graph wires it. Structure (id, bus, tap) changes
/// rewire behind the strip's silent envelope; level and `enabled` are live.
public struct GraphSend: Equatable, Sendable {
    public var id: UUID
    public var bus: Int
    public var levelDecibels: Double
    public var preFader: Bool
    public var enabled: Bool
    public init(id: UUID, bus: Int, levelDecibels: Double, preFader: Bool, enabled: Bool) {
        self.id = id; self.bus = bus; self.levelDecibels = levelDecibels; self.preFader = preFader; self.enabled = enabled
    }
    /// −120 dB is the stored −∞: the gate closes instead of leaving −96 dB.
    public var sounding: Bool { enabled && levelDecibels > -120 }
    public var wiring: Wiring { Wiring(id: id, bus: bus, preFader: preFader) }
    public struct Wiring: Hashable, Sendable { public let id: UUID; public let bus: Int; public let preFader: Bool }
}

public struct AudioGraphConnectionResult: Sendable {
    public var rejected: [UUID: PluginLoadError] = [:]
    /// Sends whose path or bus could not be built; every other path is wired.
    public var rejectedSends: [UUID: PluginLoadError] = [:]
    public var failure: PluginLoadError?
    public init() {}
}

@MainActor public protocol AudioGraphBoundary: AnyObject {
    func setHostMusicalClock(_ clock: HostMusicalClock)
    /// nil unregisters immediately. A rebuilt engine has exactly one observer;
    /// notifications from retired/foreign engines never cross this boundary.
    func observeConfigurationChange(_ handler: (@MainActor @Sendable () -> Void)?)
    func configure(_ configuration: AudioHostConfiguration) throws
    func attach(_ instance: PluginInstance, instrument: Bool) throws
    func remove(_ instance: PluginInstance)
    /// The instance's native node could not be detached safely: it stays
    /// attached with its render binding, and must not be released yet.
    func holdsUndetached(_ instanceID: UUID) -> Bool
    /// Retries every node kept after a failed detach; returns the plug-in
    /// instances that are now detached for good.
    func retryUndetached() -> Set<UUID>
    /// Any node (plug-in or own stage) is still kept after a failed detach.
    var holdsAnyUndetached: Bool { get }
    /// The shared native engine has really stopped (synchronous engine state,
    /// not the scheduling availability, which a configuration notice clears early).
    var engineStopped: Bool { get }
    @discardableResult func connect(instrument: PluginInstance?, inserts: [PluginInstance]) -> AudioGraphConnectionResult
    func setPan(_ pan: Double)
    func setLevel(decibels: Double)
    /// Serial render acknowledgement, independent of wall-clock assumptions.
    @discardableResult func fade(silent: Bool) -> UInt32
    func fadeReached(_ token: UInt32) -> Bool
    /// Capture a lifetime-owned atomic receipt on Main; poll it off Main.
    /// The probe must never consult graph/AU objects or acquire render locks.
    func fadeCompletionProbe(_ token: UInt32) -> @Sendable () -> Bool
    /// Native engine availability, invalidated at notification ingress before
    /// Main handles the graph rebuild. No native object reads on Q.
    func scheduleAvailabilityProbe() -> @Sendable () -> Bool
    func setMuted(_ muted: Bool)
    func start() throws
    func stop()
    /// After retire/fade acknowledgement; releases only this branch's nodes.
    func close()
    /// Render calls with a NaN/Inf sample at this strip's fade, across rebuilds.
    var invalidRenderBlocks: UInt64 { get }
    /// Sends of this strip; applied with the next connect (structure) or at once (level, gate).
    func setSends(_ sends: [GraphSend])
    /// The dry path after pan and fader (solo of another path closes it).
    func setDryEnabled(_ enabled: Bool)
    /// The owning strip closes: nothing may open it again before detach.
    func beginClose()
    func installMeter(_ holder: PeakHolder) throws
    func removeMeter()
}

@MainActor public protocol AudioRuntimeBoundary: AnyObject {
    func attach(id: UUID, schedule: any AUScheduleBoundary)
    func attach(id: UUID, stripID: UUID, schedule: any AUScheduleBoundary)
    func attach(id: UUID, stripID: UUID, schedule: any AUScheduleBoundary, resetOnBind: Bool)
    func retire(id: UUID, ack: @escaping @MainActor @Sendable () -> Void)
    func releaseForConfigurationChange()
    /// Runs on the performance queue, in order with every other command.
    func onPerformanceQueue(_ work: @escaping @Sendable () -> Void)
    /// The same, then `ack` on Main once Q has finished `work` (and with it
    /// every send queued before it). Never waits.
    func onPerformanceQueue(_ work: @escaping @Sendable () -> Void, then ack: @escaping @MainActor @Sendable () -> Void)
}

/// Production adapter, asynchronous in both directions. No Main/Q waits.
@MainActor public final class PerformanceAudioPort: AudioRuntimeBoundary {
    private let runtime: any OutputPortHost
    public init(runtime: any OutputPortHost) { self.runtime = runtime }
    public func attach(id: UUID, schedule: any AUScheduleBoundary) {
        runtime.attach(RuntimePorts.audioUnit(id: id, boundary: schedule))
    }
    public func attach(id: UUID, stripID: UUID, schedule: any AUScheduleBoundary) {
        runtime.attach(RuntimePorts.audioUnit(id: id, stripID: stripID, boundary: schedule))
    }
    public func attach(id: UUID, stripID: UUID, schedule: any AUScheduleBoundary, resetOnBind: Bool) {
        runtime.attach(RuntimePorts.audioUnit(id: id, stripID: stripID, boundary: schedule, resetOnBind: resetOnBind))
    }
    public func retire(id: UUID, ack: @escaping @MainActor @Sendable () -> Void) {
        runtime.retire(id) { Task { @MainActor in ack() } }
    }
    public func releaseForConfigurationChange() { runtime.releaseAudioForConfigurationChange() }
    public func onPerformanceQueue(_ work: @escaping @Sendable () -> Void) { runtime.perform(work) }
    public func onPerformanceQueue(_ work: @escaping @Sendable () -> Void, then ack: @escaping @MainActor @Sendable () -> Void) {
        runtime.perform { work(); Task { @MainActor in ack() } }
    }
}

public extension PluginUnit {
    func parameterBoundary(identity: SpatialAudioUnitIdentity) -> (any AUScheduleBoundary)? { nil }
}

public extension AudioRuntimeBoundary {
    func attach(id: UUID, stripID: UUID, schedule: any AUScheduleBoundary, resetOnBind: Bool) {
        attach(id: id, stripID: stripID, schedule: schedule)
    }
    func releaseForConfigurationChange() {}
    /// Test runtimes have no queue: the work runs at once.
    func onPerformanceQueue(_ work: @escaping @Sendable () -> Void) { work() }
    func onPerformanceQueue(_ work: @escaping @Sendable () -> Void, then ack: @escaping @MainActor @Sendable () -> Void) { work(); ack() }
    func attach(id: UUID, stripID: UUID, schedule: any AUScheduleBoundary) { attach(id: id, schedule: schedule) }
}

@MainActor public protocol MixerGraphBoundary: AudioGraphBoundary {
    func makeChannelGraph() -> any AudioGraphBoundary
    /// A return strip fed by the summing mixer of `bus`.
    func makeAuxGraph(bus: Int) -> any AudioGraphBoundary
    func setMasterLevel(decibels: Double)
    func installMasterMeter(_ holder: PeakHolder) throws
    func removeMasterMeter()
}

public extension PluginUnit {
    var parameterDescriptors: [AudioUnitParameterDescriptor] { [] }
    var musicalStateFingerprint: Data? { nil }
    func observeBypass(_ changed: (@Sendable (Bool) -> Void)?) {}
    var lateNoteOns: UInt64 { 0 }
}
public extension PluginWindow {
    func observeClose(_ handler: @escaping @MainActor @Sendable () -> Void) {}
}
public extension AudioGraphBoundary {
    func holdsUndetached(_ instanceID: UUID) -> Bool { false }
    func retryUndetached() -> Set<UUID> { [] }
    var holdsAnyUndetached: Bool { false }
    var engineStopped: Bool { false }
    func setHostMusicalClock(_ clock: HostMusicalClock) {}
    func scheduleAvailabilityProbe() -> @Sendable () -> Bool { { true } }
    func fadeCompletionProbe(_ token: UInt32) -> @Sendable () -> Bool { { false } }
    func close() {}
    var invalidRenderBlocks: UInt64 { 0 }
    func setSends(_ sends: [GraphSend]) {}
    func setDryEnabled(_ enabled: Bool) {}
    func beginClose() {}
    func setPan(_ pan: Double) {}
    func observeConfigurationChange(_ handler: (@MainActor @Sendable () -> Void)?) {}
}

/// Native callbacks publish one scalar. At most one Main delivery is queued;
/// cancellation rejects both queued and late native callbacks.
final class PluginBypassMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: Bool?
    private var queued = false
    private var handler: (@MainActor @Sendable (Bool) -> Void)?
    init(_ handler: @escaping @MainActor @Sendable (Bool) -> Void) { self.handler = handler }
    func send(_ value: Bool) {
        lock.lock()
        guard handler != nil else { lock.unlock(); return }
        pending = value
        let enqueue = !queued; queued = true
        lock.unlock()
        if enqueue { Task { @MainActor [weak self] in self?.deliver() } }
    }
    @MainActor private func deliver() {
        lock.lock()
        let value = pending, callback = handler
        pending = nil; queued = false
        lock.unlock()
        if let value { callback?(value) }
    }
    func cancel() {
        lock.lock(); handler = nil; pending = nil; lock.unlock()
    }
}
