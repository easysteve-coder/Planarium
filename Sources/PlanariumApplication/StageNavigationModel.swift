import Combine
import Foundation
import PlanariumControllerCore
import PlanariumMIDI
import PlanariumRuntime

/// What a footswitch of the stage profile does, whatever preset is loaded.
public enum StageAction: Codable, Hashable, Sendable, CaseIterable {
    case presetNext, presetPrevious
    case scene(Int)
    public static let sceneSlots = 1...7
    public static var allCases: [StageAction] { [.presetNext, .presetPrevious] + sceneSlots.map { .scene($0) } }
    public var title: String {
        switch self {
        case .presetNext: return "Next preset"
        case .presetPrevious: return "Previous preset"
        case .scene(let slot): return "Scene \(slot)"
        }
    }
}

/// The stage profile "like MainStage" (stage 2e-2, owner 20.11.2026): one
/// MIDI input and the learned keys that step presets and select scene slots.
/// Kept on this Mac, never in a preset, so the same keys work in every preset.
/// It plays no music: its keys are reserved on its input for the MIDI
/// controller sources (like the panic footswitch, which stays separate).
@MainActor public final class StageNavigationModel: ObservableObject {
    public struct Profile: Codable, Equatable, Sendable {
        public var version = 1
        public var input: MIDIControllerBinding?
        public var keys: [StageAction: MIDIControlAddress] = [:]
        /// Controller keys that send only "on" (e.g. CC 127 per press, no
        /// release): every message is a press. Others fire on rising to 64.
        public var pressOnly: Set<StageAction> = []
        public init() {}

        /// A stored profile is used only whole and valid (Codex 2e-2 C).
        public var isValid: Bool {
            guard version == 1 else { return false }
            for (action, address) in keys {
                if case .scene(let slot) = action, !StageAction.sceneSlots.contains(slot) { return false }
                guard address.channel < 16 else { return false }
                switch address.message {
                case .note(let n), .controlChange(let n), .programChange(let n): guard n < 128 else { return false }
                case .pitchBend: return false
                }
            }
            guard pressOnly.isSubset(of: Set(keys.keys)) else { return false }
            return Set(keys.values).count == keys.count
        }
    }
    public enum Status: Equatable, Sendable { case unbound, missing, connected }

    @Published public private(set) var profile: Profile
    @Published public private(set) var status: Status = .unbound
    @Published public private(set) var learning: StageAction?
    @Published public private(set) var notice: String?

    /// Called synchronously when the reserved keys or the input change, after
    /// the old route is disarmed and before the new one is armed: a key never
    /// plays music and steps presets at once, in either direction.
    public var onReservationChange: (@MainActor () -> Void)?
    /// What the keys do (set by the composition and the app).
    public var stepPreset: (@MainActor (PresetControlStep) -> Void)?
    public var selectSceneSlot: (@MainActor (Int) -> Void)?
    /// Addresses another function owns on an input (the panic trigger).
    public var foreignReserved: @MainActor (Int32) -> Set<MIDIControlAddress> = { _ in [] }

    private let defaults: UserDefaults
    private let factory: MIDIClockSourceFactory
    private let candidates: @MainActor () -> [MIDITargetDescription]
    private var observation: RuntimeCancellation?
    private var route: (source: any MIDIClockSource, endpoint: Int32, parser: StageKeyParser)?
    private var generation: UInt64 = 0
    private var learningAttempt: UInt64 = 0
    private var closed = false
    static let key = "stageNavigation.v1"

    public init(defaults: UserDefaults, factory: @escaping MIDIClockSourceFactory,
                candidates: @escaping @MainActor () -> [MIDITargetDescription],
                sourceChanges: MIDIClockSourceChanges? = nil) {
        self.defaults = defaults; self.factory = factory; self.candidates = candidates
        let stored = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Profile.self, from: $0) }
        if let stored, stored.isValid { profile = stored } else {
            profile = Profile()
            if defaults.data(forKey: Self.key) != nil { notice = "The stored stage control was invalid and was reset" }
        }
        observation = sourceChanges? { [weak self] in Task { @MainActor in self?.reconnectIfMissing() } }
    }

    /// Opens the stored input (after the composition wired its callbacks).
    public func start() { connect() }

    public func availableInputs() -> [MIDITargetDescription] { candidates() }

    /// The stage keys on `endpoint`: never music there.
    /// Follows the input the stage last resolved (Codex R4c B), not a fresh
    /// lookup: a fallback by name or an original id's return changes it only
    /// through `connect`, which tells the music sources before arming.
    public func reservedAddresses(on endpoint: Int32) -> Set<MIDIControlAddress> {
        guard reservedEndpoint == endpoint else { return [] }
        return Set(profile.keys.values)
    }
    /// The input the stage keys are reserved on (nil while unbound or missing).
    private var reservedEndpoint: Int32?
    /// The panic trigger changed: the stage keys skip the new one.
    public func foreignReservationsChanged() {
        guard !closed, let route, foreignReserved(route.endpoint) != route.parser.skip else { return }
        cancelLearning(); disarm(); connect()
    }

    public func bind(_ input: MIDITargetDescription) {
        guard !closed else { return }
        profile.input = .init(uniqueID: input.id, name: input.name); store()
        reopen()
    }
    public func unbind() {
        profile.input = nil; store()
        reopen()
    }
    public func clear(_ action: StageAction) {
        guard profile.keys[action] != nil else { return }
        profile.keys[action] = nil; profile.pressOnly.remove(action); store()
        reopen()
    }
    /// A controller key that sends only "on": each message is a press.
    public func setPressOnly(_ action: StageAction, _ on: Bool) {
        guard profile.keys[action] != nil, profile.pressOnly.contains(action) != on else { return }
        if on { profile.pressOnly.insert(action) } else { profile.pressOnly.remove(action) }
        store(); reopen()
    }

    /// Learns the next press on the profile's input for `action`. A key that
    /// already does something else moves to this action; the panic trigger is
    /// skipped.
    public func learn(_ action: StageAction) {
        guard !closed, let route else { return }
        cancelLearning()
        learning = action
        learningAttempt &+= 1
        let attempt = learningAttempt, generation = generation
        route.parser.armLearning { [weak self] address in
            Task { @MainActor [weak self] in self?.learned(address, for: action, attempt: attempt, generation: generation) }
        }
    }
    public func cancelLearning() {
        route?.parser.disarmLearning()
        learning = nil; learningAttempt &+= 1
    }

    public func shutdown() {
        closed = true
        cancelLearning()
        observation?.cancel(); observation = nil
        disarm()
    }

    // MARK: Route

    private func learned(_ address: MIDIControlAddress, for action: StageAction, attempt: UInt64, generation: UInt64) {
        guard learningAttempt == attempt, self.generation == generation, learning == action else { return }
        learning = nil
        for (other, key) in profile.keys where key == address { profile.keys[other] = nil; profile.pressOnly.remove(other) }
        profile.keys[action] = address; profile.pressOnly.remove(action); store()
        reopen()
    }

    private func store() { defaults.set(try? JSONEncoder().encode(profile), forKey: Self.key) }

    /// Disarm first, then let music sources take the new reservation, then
    /// arm: a key never does both (the order of Codex 2d B).
    private func reopen() {
        cancelLearning()
        disarm()
        connect()
    }

    private func disarm() {
        generation &+= 1
        guard let old = route else { return }
        route = nil
        old.parser.invalidate()
        old.source.close()
        if status == .connected { status = profile.input == nil ? .unbound : .missing }
    }

    private func resolve(_ binding: MIDIControllerBinding) -> Int32? {
        let inputs = candidates()
        if inputs.contains(where: { $0.id == binding.uniqueID }) { return binding.uniqueID }
        let named = inputs.filter { $0.name == binding.name }
        return named.count == 1 ? named[0].id : nil
    }

    /// Every (re)connection, also after a loss, a fallback by name or a
    /// return: the music sources take the reservation first, then the route arms.
    private func connect() {
        guard !closed, route == nil else { return }
        let endpoint = profile.input.flatMap(resolve)
        reservedEndpoint = endpoint
        onReservationChange?()
        guard profile.input != nil else { status = .unbound; return }
        guard let endpoint else { status = .missing; return }
        generation &+= 1
        let current = generation
        let parser = StageKeyParser(keys: profile.keys, pressOnly: profile.pressOnly, skip: foreignReserved(endpoint), epoch: epoch) { [weak self] action, epoch in
            Task { @MainActor [weak self] in self?.fire(action, generation: current, epoch: epoch) }
        }
        let source = factory(endpoint, { packet in parser.receive(packet.bytes) }, { [weak self] in
            parser.invalidate()
            Task { @MainActor [weak self] in
                guard let self, self.generation == current, let old = self.route else { return }
                self.route = nil; old.source.close()
                if self.learning != nil { self.learning = nil; self.learningAttempt &+= 1 }
                self.generation &+= 1
                self.status = .missing
                self.connect()
            }
        })
        guard let source else { parser.invalidate(); status = .missing; return }
        route = (source, endpoint, parser)
        status = .connected
    }

    private func reconnectIfMissing() {
        guard route == nil, profile.input != nil else { return }
        connect()
    }

    /// A preset replaced by anything but this profile ends the presses that
    /// were already on their way (Codex 2e-2): they never act on the new one.
    private var epoch: UInt64 = 0
    private var stepping = false
    public func presetReplacing() {
        guard !stepping else { return }
        epoch &+= 1
        route?.parser.setEpoch(epoch)
    }

    private func fire(_ action: StageAction, generation: UInt64, epoch: UInt64) {
        guard !closed, self.generation == generation, self.epoch == epoch else { return }
        stepping = true; defer { stepping = false }
        switch action {
        case .presetNext: stepPreset?(.next)
        case .presetPrevious: stepPreset?(.previous)
        case .scene(let slot): selectSceneSlot?(slot)
        }
    }

    deinit { observation?.cancel(); route?.parser.invalidate(); route?.source.close() }
}

/// The two preset step directions (kept here so the stage profile needs no
/// preset module).
public enum PresetControlStep: Sendable { case next, previous }

/// Reads one stage input on the CoreMIDI thread: a key fires once per press
/// (note-on, controller rising to 64 or above, every program change); a
/// learning attempt takes the next press instead.
final class StageKeyParser: @unchecked Sendable {
    private let lock = NSLock()
    private var decoder = MIDIByteDecoder()
    private let actions: [MIDIControlAddress: StageAction]
    private let pressOnly: Set<MIDIControlAddress>
    let skip: Set<MIDIControlAddress>
    private let fire: @Sendable (StageAction, UInt64) -> Void
    private var epoch: UInt64
    private var learn: (@Sendable (MIDIControlAddress) -> Void)?
    private var high: Set<MIDIControlAddress> = []
    private var valid = true

    init(keys: [StageAction: MIDIControlAddress], pressOnly: Set<StageAction>, skip: Set<MIDIControlAddress>, epoch: UInt64,
         fire: @escaping @Sendable (StageAction, UInt64) -> Void) {
        actions = Dictionary(keys.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
        self.pressOnly = Set(pressOnly.compactMap { keys[$0] })
        self.skip = skip; self.fire = fire; self.epoch = epoch
    }
    func setEpoch(_ value: UInt64) { lock.lock(); epoch = value; lock.unlock() }
    func invalidate() { lock.lock(); valid = false; learn = nil; lock.unlock() }
    func armLearning(_ done: @escaping @Sendable (MIDIControlAddress) -> Void) { lock.lock(); if valid { learn = done }; lock.unlock() }
    func disarmLearning() { lock.lock(); learn = nil; lock.unlock() }

    func receive(_ bytes: [UInt8]) {
        var fired: [StageAction] = [], learned: (MIDIControlAddress, @Sendable (MIDIControlAddress) -> Void)?
        lock.lock()
        let epoch = epoch
        guard valid else { lock.unlock(); return }
        for message in decoder.decode(bytes) {
            let address = MIDIControllerEngine.address(of: message)
            let pressed: Bool
            switch message {
            case let .noteOn(_, _, velocity): pressed = velocity > 0
            case .noteOff: pressed = false
            case .programChange: pressed = true
            case let .controlChange(_, _, value) where pressOnly.contains(address):
                pressed = value >= 64
            case let .controlChange(_, _, value):
                pressed = value >= 64 && !high.contains(address)
                if value >= 64 { high.insert(address) } else { high.remove(address) }
            case .pitchBend: pressed = false
            }
            guard pressed, !skip.contains(address) else { continue }
            if let done = learn { learn = nil; learned = (address, done); break }
            if let action = actions[address] { fired.append(action) }
        }
        lock.unlock()
        if let (address, done) = learned { done(address) }
        for action in fired { fire(action, epoch) }
    }
}
