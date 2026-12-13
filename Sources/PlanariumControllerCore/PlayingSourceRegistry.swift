import Foundation
import PlanariumMusicCore

/// One MIDI controller source's input on Q: a session begins and ends with its
/// device route; bytes belong to the session they arrived in.
public enum MIDISourceEvent: Sendable, Equatable {
    /// `reserved`: addresses of this input that belong to another function
    /// (the panic footswitch), never played by the source.
    case connected(session: UUID, reserved: Set<MIDIControlAddress> = [])
    case disconnected(session: UUID)
    case bytes(session: UUID, [UInt8], time: Double)
}

/// Every non-scanner playing source of the instrument on Q (Codex MIDI answer
/// §6, 18.11.2026): the game controller and the MIDI controller sources in
/// document order. The runtime asks this registry, never a source by name, for
/// what sounds, what each source owns and what ends on Panic, stop, an Audio
/// Unit release or a new plan. One source's loss or overload ends only it.
public struct PlayingSourceRegistry: Sendable {
    public private(set) var pad = ControllerEngine()
    /// The audition keyboard (R4b): plays the reserved strip, outside the document.
    public private(set) var audition = AuditionKeyboardEngine()
    /// MIDI sources in document order (the earlier one has priority).
    private var midi: [(id: PlayingSourceID, engine: MIDIControllerEngine)] = []

    public init() {}

    public var midiSourceIDs: [PlayingSourceID] { midi.map(\.id) }
    public func midiEngine(_ id: PlayingSourceID) -> MIDIControllerEngine? { midi.first { $0.id == id }?.engine }

    // MARK: Plans

    /// All plans as one ownership change. A MIDI source that is no longer in
    /// the plan ends first (its notes and controls); a kept one keeps its
    /// connection and what its unchanged assignments sound.
    public mutating func install(pad next: CompiledControllerLayout?, midi layouts: [CompiledMIDIControllerLayout], at time: Double) -> [MusicEvent] {
        var events = pad.install(next, at: time)
        events += installMIDI(layouts, at: time)
        return events
    }
    public mutating func installPad(_ next: CompiledControllerLayout?, at time: Double) -> [MusicEvent] {
        pad.install(next, at: time)
    }
    public mutating func installMIDI(_ layouts: [CompiledMIDIControllerLayout], at time: Double) -> [MusicEvent] {
        let wanted = Set(layouts.map(\.source))
        var events: [MusicEvent] = []
        for index in midi.indices where !wanted.contains(midi[index].id) {
            events += midi[index].engine.install(nil, at: time)
            events += midi[index].engine.stop()
        }
        var next: [(id: PlayingSourceID, engine: MIDIControllerEngine)] = []
        for layout in layouts {
            var engine = midi.first { $0.id == layout.source }?.engine ?? MIDIControllerEngine()
            events += engine.install(layout, at: time)
            next.append((layout.source, engine))
        }
        midi = next
        return events
    }

    // MARK: Input

    public mutating func midi(_ id: PlayingSourceID, _ event: MIDISourceEvent) -> [MusicEvent] {
        if id == .audition {
            switch event {
            case let .connected(session, reserved): return audition.connected(session: session, reserved: reserved)
            case .disconnected(let session): return audition.disconnected(session: session)
            case let .bytes(session, bytes, time): return audition.receive(session: session, bytes: bytes, at: time)
            }
        }
        guard let index = midi.firstIndex(where: { $0.id == id }) else { return [] }
        switch event {
        case let .connected(session, reserved): return midi[index].engine.connected(session: session, reserved: reserved)
        case .disconnected(let session): return midi[index].engine.disconnected(session: session)
        case let .bytes(session, bytes, time): return midi[index].engine.receive(session: session, bytes: bytes, at: time)
        }
    }
    /// Refused input of one MIDI source's session: that source alone ends,
    /// like Panic, and only while the refused session is still its current
    /// one (an old or foreign session's backlog never releases a newer one).
    public mutating func overloadMIDI(_ id: PlayingSourceID, session: UUID) -> [MusicEvent] {
        if id == .audition { return audition.session == session ? audition.stop() : [] }
        guard let index = midi.firstIndex(where: { $0.id == id }), midi[index].engine.session == session else { return [] }
        return midi[index].engine.overload()
    }
    public mutating func apply(_ event: ControllerInputEvent) -> [MusicEvent] { pad.apply(event) }
    /// The scanner's scene switch, in the same queue step: the pad follows.
    public mutating func selectPadScene(_ members: Set<UUID>?, at time: Double) -> [MusicEvent] { pad.selectScene(members, at: time) }
    public mutating func resetPadScene() { pad.resetScene() }
    public mutating func setPadSceneActivity(_ id: UUID, active: Bool, at time: Double) -> [MusicEvent] {
        pad.setSceneActivity(id, active: active, at: time)
    }
    public mutating func simulate(_ state: ControllerState, at time: Double) -> [MusicEvent] { pad.simulate(state, at: time) }
    public mutating func overloadPad() -> [MusicEvent] { pad.overload() }

    // MARK: Every source

    public mutating func panic() -> [MusicEvent] { each { $0.panic() } pad: { $0.panic() } + audition.stop() }
    public mutating func stop() -> [MusicEvent] { each { $0.stop() } pad: { $0.stop() } + audition.stop() }
    public mutating func releaseAudio(stripID: UUID?) -> [MusicEvent] {
        each { $0.releaseAudio(stripID: stripID) } pad: { $0.releaseAudio(stripID: stripID) } + audition.releaseAudio(stripID: stripID)
    }
    /// The strip reserved for the audition keyboard (from the installed plan).
    public mutating func setAuditionTarget(_ strip: UUID?) -> [MusicEvent] { audition.setTarget(strip) }
    public mutating func advance(to time: Double) -> [MusicEvent] { each { $0.advance(to: time) } pad: { $0.advance(to: time) } }
    /// Tap tempo presses of every source since the last read, by input time.
    public mutating func takeTapRequests() -> [Double] {
        var taps = pad.takeTapRequests()
        for index in midi.indices { taps += midi[index].engine.takeTapRequests() }
        return taps.sorted()
    }
    public mutating func takeSceneRequests() -> [SpatialSceneSwitchAction] {
        var requests = pad.takeSceneRequests()
        for index in midi.indices { requests += midi[index].engine.takeSceneRequests() }
        return requests
    }

    public var soundingEvents: [MusicEvent] { pad.soundingEvents + midi.flatMap(\.engine.soundingEvents) + audition.soundingEvents }
    public var soundingNoteCount: Int { pad.soundingNoteCount + midi.reduce(0) { $0 + $1.engine.soundingNoteCount } + audition.soundingNoteCount }
    public var nextDeadline: Double? { ([pad.nextDeadline] + midi.map(\.engine.nextDeadline)).compactMap { $0 }.min() }
    /// Audio Unit strips whose notes some source here owns.
    public var ownedNoteStrips: Set<UUID> {
        midi.reduce(pad.ownedNoteStrips) { $0.union($1.engine.ownedNoteStrips) }.union(audition.ownedNoteStrip.map { [$0] } ?? [])
    }
    public var ownedControlChannels: [(destination: SpatialOutputDestination, channel: UInt8)] {
        pad.ownedControlChannels + midi.flatMap(\.engine.ownedControlChannels)
            + (audition.target.map { [(SpatialOutputDestination.audioUnit(stripID: $0), UInt8(0))] } ?? [])
    }
    /// Ownership keeps each setting with one source; the pad, then document order.
    public var arpeggiatorValues: [SpatialRoutingTarget: Double] {
        midi.reduce(pad.arpeggiatorValues) { $0.merging($1.engine.arpeggiatorValues) { first, _ in first } }
    }

    private mutating func each(_ body: (inout MIDIControllerEngine) -> [MusicEvent],
                               pad padBody: (inout ControllerEngine) -> [MusicEvent]) -> [MusicEvent] {
        var events = padBody(&pad)
        for index in midi.indices { events += body(&midi[index].engine) }
        return events
    }
}

extension CompiledControllerLayout {
    /// What this plan owns, as claims later sources are compiled against.
    public var establishedClaims: [OutputClaim] {
        ownedTargets.sorted { $0.key.rawValue < $1.key.rawValue }.flatMap { outputClass, keys in
            keys.map { OutputClaim(source: source, target: $0, outputClass: outputClass) }
        }
    }
}

extension CompiledMIDIControllerLayout {
    public var establishedClaims: [OutputClaim] {
        ownedTargets.sorted { $0.key.rawValue < $1.key.rawValue }.flatMap { outputClass, keys in
            keys.map { OutputClaim(source: source, target: $0, outputClass: outputClass) }
        }
    }

    /// Compiles the sources in document order: each against the scanner, the
    /// pad and the earlier sources. Priority is the document's, never the
    /// order in which devices connect.
    public static func compileInOrder(_ layouts: [MIDIControllerLayout], sumEndpoint: Int32?,
                                      established: [OutputClaim]) throws -> [CompiledMIDIControllerLayout] {
        var claims = established
        return try layouts.map { layout in
            let compiled = try CompiledMIDIControllerLayout(layout, sumEndpoint: sumEndpoint, established: claims)
            claims += compiled.establishedClaims
            return compiled
        }
    }
}
