import Combine
import Foundation
import PlanariumMIDI
import PlanariumRuntime
import PlanariumMusicCore
import PlanariumControllerCore

/// The CoreMIDI input of the audition keyboard (R4c, owner 22.11.2026): one
/// input on this Mac (never in a preset) that plays the strip marked in the
/// mixer. "Connected" reaches the runtime before the first byte; bytes go
/// straight from the CoreMIDI thread to the runtime. The input is exclusive:
/// no MIDI controller source plays on it while it is chosen
/// (`MIDIControllerInputModel.exclusive`), and the panic footswitch's trigger
/// and the stage keys on it are never played (`reservedOn`). A lost device
/// ends its session; it is found again by its id, else by a name only it carries.
@MainActor public final class AuditionKeyboardInputModel: ObservableObject {
    public enum Status: Equatable, Sendable { case unbound, missing, connected }
    @Published public private(set) var status: Status = .unbound
    @Published public private(set) var binding: MIDIControllerBinding?

    public typealias Send = @Sendable (PlayingSourceID, MIDISourceEvent) -> Void
    static let key = "auditionKeyboardBinding"
    private let defaults: UserDefaults
    private let factory: MIDIClockSourceFactory
    private let candidates: @MainActor () -> [MIDITargetDescription]
    private let reservedOn: @MainActor (Int32) -> Set<MIDIControlAddress>
    private let send: Send
    private var observation: RuntimeCancellation?
    private var route: (source: any MIDIClockSource, session: UUID, endpoint: Int32, reserved: Set<MIDIControlAddress>)?
    private var generation: UInt64 = 0
    private var closed = false
    /// The chosen input changed hands: the MIDI controller sources take the
    /// new exclusion before this input opens (old binding off first, then new on).
    public var onExclusiveChange: (@MainActor () -> Void)?

    public init(defaults: UserDefaults, factory: @escaping MIDIClockSourceFactory,
                candidates: @escaping @MainActor () -> [MIDITargetDescription],
                sourceChanges: MIDIClockSourceChanges? = nil,
                reservedOn: @escaping @MainActor (Int32) -> Set<MIDIControlAddress> = { _ in [] },
                send: @escaping Send) {
        self.defaults = defaults; self.factory = factory; self.candidates = candidates
        self.reservedOn = reservedOn; self.send = send
        binding = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(MIDIControllerBinding.self, from: $0) }
        observation = sourceChanges? { [weak self] in Task { @MainActor in self?.reconnectIfMissing() } }
    }

    public func start() { connect() }
    public func availableInputs() -> [MIDITargetDescription] { candidates() }

    /// The input this keyboard owns: the one it last resolved and opens or
    /// holds open (Codex R4c A), never a fresh lookup. It changes only in
    /// `connect`, which closes the controller sources there before opening.
    public private(set) var exclusiveEndpoint: Int32?

    public func bind(_ input: MIDITargetDescription) {
        guard !closed else { return }
        let next = MIDIControllerBinding(uniqueID: input.id, name: input.name)
        defaults.set(try? JSONEncoder().encode(next), forKey: Self.key)
        disconnect()
        binding = next
        // A chosen device that is not there gives the old input back at once (Codex R4c Rest).
        if resolve(next) == nil { claim(nil) }
        connect()
    }
    public func unbind() {
        defaults.removeObject(forKey: Self.key)
        disconnect()
        binding = nil
        status = .unbound
        claim(nil)
    }

    /// The panic trigger or the stage keys changed: a route whose reserved
    /// addresses differ opens a new session.
    public func reservationsChanged() {
        guard !closed, let route, reservedOn(route.endpoint) != route.reserved else { return }
        disconnect(); connect()
    }

    public func shutdown() {
        closed = true
        observation?.cancel(); observation = nil
        disconnect()
    }

    private func resolve(_ binding: MIDIControllerBinding) -> Int32? {
        let inputs = candidates()
        if inputs.contains(where: { $0.id == binding.uniqueID }) { return binding.uniqueID }
        let named = inputs.filter { $0.name == binding.name }
        return named.count == 1 ? named[0].id : nil
    }

    private func connect() {
        guard !closed, route == nil else { return }
        guard let binding else { status = .unbound; return }
        guard let endpoint = resolve(binding) else { status = .missing; return }
        // A newly taken input (bind, fallback by name, return of the original
        // id after a loss): its controller sources close first.
        claim(endpoint)
        generation &+= 1
        let current = generation, session = UUID(), send = send
        let reserved = reservedOn(endpoint)
        send(.audition, .connected(session: session, reserved: reserved))
        let input = factory(endpoint, { packet in
            send(.audition, .bytes(session: session, packet.bytes, time: packet.arrival))
        }, { [weak self] in
            // Lost on the CoreMIDI thread: the session ends at once; Main closes.
            send(.audition, .disconnected(session: session))
            Task { @MainActor [weak self] in
                guard let self, self.generation == current, let old = self.route else { return }
                self.route = nil; old.source.close()
                self.generation &+= 1
                self.status = .missing
                self.connect()
            }
        })
        guard let input else {
            send(.audition, .disconnected(session: session))
            status = .missing
            return
        }
        route = (input, session, endpoint, reserved)
        status = .connected
    }

    private func claim(_ endpoint: Int32?) {
        guard endpoint != exclusiveEndpoint else { return }
        exclusiveEndpoint = endpoint
        onExclusiveChange?()
    }

    /// The input the keyboard plays from now, for display.
    public var connectedInputName: String? {
        guard status == .connected, let id = route?.endpoint else { return nil }
        return candidates().first { $0.id == id }?.name
    }

    private func disconnect() {
        generation &+= 1
        guard let old = route else { return }
        route = nil
        old.source.close()
        send(.audition, .disconnected(session: old.session))
        if status == .connected { status = binding == nil ? .unbound : .missing }
    }

    private func reconnectIfMissing() {
        guard route == nil, binding != nil else { return }
        connect()
    }

    deinit { observation?.cancel(); route?.source.close() }
}
