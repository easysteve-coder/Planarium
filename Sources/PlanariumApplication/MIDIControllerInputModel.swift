import Combine
import Foundation
import PlanariumMIDI
import PlanariumRuntime
import PlanariumMusicCore
import PlanariumControllerCore

/// Which MIDI device plays one logical MIDI controller source on this Mac.
/// Kept locally (never in the preset): the preset names the source, each Mac
/// binds its own device. The name finds a device again whose id changed.
public struct MIDIControllerBinding: Codable, Equatable, Sendable {
    public var uniqueID: Int32
    public var name: String
    public init(uniqueID: Int32, name: String) { self.uniqueID = uniqueID; self.name = name }
}

/// The CoreMIDI input of the instrument's MIDI controller sources (stage 2d).
/// Each bound source has its own input route and session: "connected" reaches
/// the runtime before the first byte, bytes go straight from the CoreMIDI
/// thread to the runtime (never through Main), and a removed device ends its
/// session (its notes and controls end there). A device that comes back is
/// found again by its id, else by a name only it carries, and starts a new
/// session. Planarium's own virtual output is never offered.
@MainActor public final class MIDIControllerInputModel: ObservableObject {
    public enum Status: Equatable, Sendable {
        /// No device chosen on this Mac.
        case unbound
        /// The chosen device's CoreMIDI input is not there (unplugged, removed).
        /// A network session whose input stays listed while its peer is gone
        /// is not detected here.
        case missing
        case connected
        /// The chosen device is the audition keyboard's input (R4c): exclusive there.
        case reservedForAudition
    }
    @Published public private(set) var status: [UUID: Status] = [:]
    @Published public private(set) var bindings: [UUID: MIDIControllerBinding] = [:]
    /// The source waiting for its next press to learn an address.
    @Published public private(set) var learning: UUID? {
        didSet { if learning != oldValue { learningAttempt &+= 1 } }
    }
    /// Each learning attempt has its own number: a result of a cancelled,
    /// restarted or lost attempt is never delivered (Codex 2e-1 A).
    private var learningAttempt: UInt64 = 0

    public typealias Send = @Sendable (PlayingSourceID, MIDISourceEvent) -> Void
    private let defaults: UserDefaults
    private let factory: MIDIClockSourceFactory
    private let candidates: @MainActor () -> [MIDITargetDescription]
    private let send: Send
    private var observation: RuntimeCancellation?
    private var sources: [UUID] = []
    private var open: [UUID: (source: any MIDIClockSource, session: UUID, reserved: Set<MIDIControlAddress>, tap: MIDILearnTap)] = [:]
    /// Addresses of an input that another function owns (the panic
    /// footswitch); a source bound to that input never plays them.
    private let reservedOn: @MainActor (Int32) -> Set<MIDIControlAddress>
    private var generation: [UUID: UInt64] = [:]
    private var closed = false
    /// The input the audition keyboard owns; no source plays on it (R4c).
    public var exclusive: @MainActor () -> Int32? = { nil }

    public init(defaults: UserDefaults, factory: @escaping MIDIClockSourceFactory,
                candidates: @escaping @MainActor () -> [MIDITargetDescription],
                sourceChanges: MIDIClockSourceChanges? = nil,
                reservedOn: @escaping @MainActor (Int32) -> Set<MIDIControlAddress> = { _ in [] },
                send: @escaping Send) {
        self.defaults = defaults; self.factory = factory; self.candidates = candidates; self.send = send
        self.reservedOn = reservedOn
        observation = sourceChanges? { [weak self] in Task { @MainActor in self?.reconnectMissing() } }
    }

    static func key(_ id: UUID) -> String { "midiSourceBinding.\(id.uuidString)" }

    /// The document's sources, in order. A source no longer in it closes its
    /// input; a new one opens if this Mac has a binding for it.
    public func setSources(_ ids: [UUID]) {
        guard !closed else { return }
        for id in sources where !ids.contains(id) { close(id); status[id] = nil; bindings[id] = nil }
        sources = ids
        for id in ids where open[id] == nil {
            bindings[id] = defaults.data(forKey: Self.key(id)).flatMap { try? JSONDecoder().decode(MIDIControllerBinding.self, from: $0) }
            connect(id)
        }
    }

    /// The MIDI inputs a source can be bound to (Planarium's own excluded).
    public func availableInputs() -> [MIDITargetDescription] { candidates() }

    public func bind(_ id: UUID, to input: MIDITargetDescription) {
        guard !closed, sources.contains(id) else { return }
        let binding = MIDIControllerBinding(uniqueID: input.id, name: input.name)
        defaults.set(try? JSONEncoder().encode(binding), forKey: Self.key(id))
        bindings[id] = binding
        close(id); connect(id)
    }
    public func unbind(_ id: UUID) {
        defaults.removeObject(forKey: Self.key(id))
        bindings[id] = nil
        close(id)
        if sources.contains(id) { status[id] = .unbound }
    }

    /// The audition keyboard took or gave back an input: a source on the taken
    /// one closes, a source waiting for the freed one opens.
    public func exclusionChanged() {
        guard !closed else { return }
        let taken = exclusive()
        for id in sources {
            guard let binding = bindings[id] else { continue }
            let endpoint = resolve(binding)
            if open[id] != nil, endpoint != nil, endpoint == taken { close(id); status[id] = .reservedForAudition }
            else if open[id] == nil { connect(id) }
        }
    }

    /// The reserved addresses changed (panic footswitch learned, moved or
    /// cleared): a route whose reservation differs opens a new session.
    public func reservationsChanged() {
        guard !closed else { return }
        for id in sources {
            guard let route = open[id], let binding = bindings[id], let endpoint = resolve(binding),
                  reservedOn(endpoint) != route.reserved else { continue }
            close(id); connect(id)
        }
    }

    /// Learns the next press on the source's bound input: its address and a
    /// suggested mode (a note or a switch CC is held, a program change is an
    /// impulse, a CC in between or pitch bend is continuous). The panic
    /// footswitch's trigger is skipped. Only one source learns at a time.
    public func learn(_ id: UUID, _ done: @escaping @MainActor (MIDIControlAddress, MIDIControlMode) -> Void) {
        guard !closed, let route = open[id] else { return }
        cancelLearning()
        learning = id
        learningAttempt &+= 1
        let attempt = learningAttempt, session = route.session
        learningDone = done
        // The CoreMIDI thread only reports what it found; Main checks the
        // attempt and holds the callback.
        route.tap.arm { [weak self] address, mode in
            Task { @MainActor [weak self] in self?.learned(address, mode, attempt: attempt, source: id, session: session) }
        }
    }
    private var learningDone: (@MainActor (MIDIControlAddress, MIDIControlMode) -> Void)?
    private func learned(_ address: MIDIControlAddress, _ mode: MIDIControlMode, attempt: UInt64, source id: UUID, session: UUID) {
        guard learningAttempt == attempt, learning == id, open[id]?.session == session, let done = learningDone else { return }
        learningDone = nil
        learning = nil
        done(address, mode)
    }
    public func cancelLearning() {
        if let id = learning { open[id]?.tap.disarm() }
        learning = nil
        learningAttempt &+= 1
    }

    public func shutdown() {
        closed = true
        cancelLearning()
        observation?.cancel(); observation = nil
        for id in Array(open.keys) { close(id) }
    }

    // MARK: Routes

    /// The bound device: by its id, else by a name exactly one input carries.
    func resolve(_ binding: MIDIControllerBinding) -> Int32? {
        let inputs = candidates()
        if inputs.contains(where: { $0.id == binding.uniqueID }) { return binding.uniqueID }
        let named = inputs.filter { $0.name == binding.name }
        return named.count == 1 ? named[0].id : nil
    }

    private func connect(_ id: UUID) {
        guard !closed, open[id] == nil else { return }
        guard let binding = bindings[id] else { status[id] = .unbound; return }
        guard let endpoint = resolve(binding) else { status[id] = .missing; return }
        guard endpoint != exclusive() else { status[id] = .reservedForAudition; return }
        generation[id, default: 0] &+= 1
        let current = generation[id]!
        let session = UUID(), source = MIDIControllerLayout(id: id, name: "").sourceID
        let send = send
        let reserved = reservedOn(endpoint)
        let tap = MIDILearnTap(reserved: reserved)
        // Connected first: the first byte of the new session is already its own.
        send(source, .connected(session: session, reserved: reserved))
        let input = factory(endpoint, { packet in
            send(source, .bytes(session: session, packet.bytes, time: packet.arrival))
            tap.offer(packet.bytes)
        }, { [weak self] in
            // Lost on the CoreMIDI thread: the session ends at once; Main closes.
            send(source, .disconnected(session: session))
            Task { @MainActor [weak self] in
                guard let self, self.generation[id] == current, let route = self.open.removeValue(forKey: id) else { return }
                route.source.close()
                // A lost device ends its learning attempt (Codex 2e-1 B).
                if self.learning == id { route.tap.disarm(); self.learning = nil; self.learningAttempt &+= 1 }
                self.generation[id, default: 0] &+= 1
                // A quick return may have been announced before this cleanup:
                // resolve again against the current inputs (Codex 2d C).
                self.status[id] = .missing
                self.connect(id)
            }
        })
        guard let input else {
            send(source, .disconnected(session: session))
            status[id] = .missing
            return
        }
        open[id] = (input, session, reserved, tap)
        status[id] = .connected
    }

    private func close(_ id: UUID) {
        if learning == id { open[id]?.tap.disarm(); learning = nil; learningAttempt &+= 1 }
        generation[id, default: 0] &+= 1
        guard let route = open.removeValue(forKey: id) else { return }
        route.source.close()
        send(MIDIControllerLayout(id: id, name: "").sourceID, .disconnected(session: route.session))
    }

    private func reconnectMissing() {
        for id in sources where open[id] == nil && bindings[id] != nil { connect(id) }
    }

    deinit { observation?.cancel(); for route in open.values { route.source.close() } }
}

extension PanicFootswitchModel {
    /// The learned trigger as a MIDI controller address on `endpoint`: a MIDI
    /// controller source on the same input never plays it.
    public func reservedAddresses(on endpoint: Int32) -> Set<MIDIControlAddress> {
        guard endpoint == sourceID, let trigger else { return [] }
        let channel = trigger.status & 0x0f
        switch trigger.status & 0xf0 {
        case 0x90: return [.init(channel: channel, message: .note(trigger.number))]
        case 0xb0: return [.init(channel: channel, message: .controlChange(trigger.number))]
        case 0xc0: return [.init(channel: channel, message: .programChange(trigger.number))]
        default: return []
        }
    }
}

/// Watches one input route for the next press while armed (CoreMIDI thread);
/// keeps its own decoder so running status across packets is understood.
final class MIDILearnTap: @unchecked Sendable {
    private let lock = NSLock()
    private var decoder = MIDIByteDecoder()
    private var done: (@Sendable (MIDIControlAddress, MIDIControlMode) -> Void)?
    private let reserved: Set<MIDIControlAddress>
    init(reserved: Set<MIDIControlAddress>) { self.reserved = reserved }
    func arm(_ done: @escaping @Sendable (MIDIControlAddress, MIDIControlMode) -> Void) { lock.lock(); self.done = done; lock.unlock() }
    func disarm() { lock.lock(); done = nil; lock.unlock() }
    func offer(_ bytes: [UInt8]) {
        lock.lock()
        let messages = decoder.decode(bytes)
        guard let deliver = done else { lock.unlock(); return }
        for message in messages {
            guard let found = Self.learned(message), !reserved.contains(found.0) else { continue }
            done = nil; lock.unlock()
            deliver(found.0, found.1)
            return
        }
        lock.unlock()
    }
    static func learned(_ message: MIDIChannelMessage) -> (MIDIControlAddress, MIDIControlMode)? {
        let address = MIDIControllerEngine.address(of: message)
        switch message {
        case .noteOn: return (address, .gate)
        case .noteOff: return nil
        case .programChange: return (address, .impulse)
        case .pitchBend: return (address, .continuous)
        case let .controlChange(_, _, value): return (address, value == 0 || value == 127 ? .gate : .continuous)
        }
    }
}
