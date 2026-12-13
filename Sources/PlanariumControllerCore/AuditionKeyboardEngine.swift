import Foundation
import PlanariumMusicCore

/// The audition keyboard (R4b, owner 22.11.2026: "einen Channel Strip markieren
/// und den spielen, um Sounds einzustellen"): a MIDI keyboard plays the strip
/// reserved for it with its real pitches and velocities, no mapping. Target is
/// always the reserved strip (`setTarget`, from the installed plan on Q), MIDI
/// channel 1 there. Notes run through the strip's arpeggiator like any other
/// source (the runtime feeds it from `soundingEvents`).
///
/// Contract:
/// - A key is its input channel and note: an Off on channel 2 never ends a key
///   held on channel 1, though both sound the same output note, which ends only
///   when no key holds it. Velocity 0 is an Off. A second On of a held key
///   strikes its note again (Off, then On).
/// - Sustain (CC64 ≥ 64), pitch bend and the mod wheel (CC1) go natively to the
///   strip (it belongs to the keyboard alone while reserved); every release
///   returns those it moved to rest (pedal up, bend centre, wheel 0) at the
///   target it moved them on.
/// - A new target, a lost or new input, overload, Panic, stop and the strip's
///   audio release end every note at the old target one by one; nothing is
///   carried over to a new target, not even a partly received message or its
///   running status. Panic-footswitch addresses are never played.
public struct AuditionKeyboardEngine: Sendable {
    public struct Key: Hashable, Sendable { public let channel: UInt8; public let note: UInt8 }

    public private(set) var target: UUID?
    public private(set) var session: UUID?
    private var reserved: Set<MIDIControlAddress> = []
    private var decoder = MIDIByteDecoder()
    /// Keys down now, by the output note they sound.
    private var keys: [Key: UInt8] = [:]
    /// Sounding output notes with their velocity (target channel 1).
    private var sounding: [UInt8: UInt8] = [:]
    private var pedal = false
    /// Notes whose keys are up but the pedal holds them.
    private var pedalled: Set<UInt8> = []
    /// Controls moved away from rest at the target.
    private var movedSustain = false, movedBend = false, movedWheel = false

    public init() {}

    private static let channel: UInt8 = 0

    public var soundingEvents: [MusicEvent] {
        guard let target else { return [] }
        return sounding.sorted { $0.key < $1.key }.map {
            .noteOn(destination: .audioUnit(stripID: target), channel: Self.channel, note: .init(number: $0.key, velocity: $0.value))
        }
    }
    public var soundingNoteCount: Int { sounding.count }
    /// The strip it owns notes on (for arpeggio sparing), nil when silent.
    public var ownedNoteStrip: UUID? { sounding.isEmpty ? nil : target }

    // MARK: Lifecycle

    /// The reserved strip (or nil): everything at the old target ends first.
    public mutating func setTarget(_ strip: UUID?) -> [MusicEvent] {
        guard strip != target else { return [] }
        let released = releaseAll()
        target = strip
        return released
    }
    public mutating func connected(session: UUID, reserved: Set<MIDIControlAddress>) -> [MusicEvent] {
        let released = releaseAll()
        self.session = session; self.reserved = reserved; decoder = MIDIByteDecoder()
        return released
    }
    public mutating func disconnected(session: UUID) -> [MusicEvent] {
        guard session == self.session else { return [] }
        self.session = nil
        return releaseAll()
    }
    /// Panic, stop, overload: every note and control ends; keys still down stay silent until struck again.
    public mutating func stop() -> [MusicEvent] { releaseAll() }
    public mutating func releaseAudio(stripID: UUID?) -> [MusicEvent] {
        guard stripID == nil || stripID == target else { return [] }
        return releaseAll()
    }

    // MARK: Input

    public mutating func receive(session: UUID, bytes: [UInt8], at time: Double) -> [MusicEvent] {
        guard session == self.session else { return [] }
        var events: [MusicEvent] = []
        for message in decoder.decode(bytes) { events += play(message) }
        return events
    }

    private mutating func play(_ message: MIDIChannelMessage) -> [MusicEvent] {
        switch message {
        case let .noteOn(channel, note, velocity):
            guard !reserved.contains(.init(channel: channel, message: .note(note))) else { return [] }
            return press(Key(channel: channel, note: note), velocity: velocity)
        case let .noteOff(channel, note):
            guard !reserved.contains(.init(channel: channel, message: .note(note))) else { return [] }
            return lift(Key(channel: channel, note: note))
        case let .controlChange(channel, controller, value):
            guard !reserved.contains(.init(channel: channel, message: .controlChange(controller))) else { return [] }
            switch controller {
            case 64: return setPedal(value >= 64)
            case 1:
                guard let target else { return [] }
                movedWheel = value != 0
                return [control(.audioUnitCC(channel: Self.channel, controller: 1, stripID: target), Double(value) / 127, at: target)]
            default: return []
            }
        case let .pitchBend(channel, value):
            guard !reserved.contains(.init(channel: channel, message: .pitchBend)) else { return [] }
            guard let target else { return [] }
            movedBend = value != 8192
            return [control(.audioUnitPitchBend(channel: Self.channel, stripID: target), Double(value) / 16383, at: target)]
        case .programChange:
            return [] // sound design happens in the plug-in, not by program changes
        }
    }

    private mutating func press(_ key: Key, velocity: UInt8) -> [MusicEvent] {
        guard let target else { return [] }
        let destination = SpatialOutputDestination.audioUnit(stripID: target)
        var events: [MusicEvent] = []
        if let old = sounding[key.note] {
            // Struck again (same key twice or another key on the same note): Off, then On.
            events.append(.noteOff(destination: destination, channel: Self.channel, note: .init(number: key.note, velocity: old)))
        }
        keys[key] = key.note
        pedalled.remove(key.note)
        sounding[key.note] = velocity
        events.append(.noteOn(destination: destination, channel: Self.channel, note: .init(number: key.note, velocity: velocity)))
        return events
    }

    private mutating func lift(_ key: Key) -> [MusicEvent] {
        guard let note = keys.removeValue(forKey: key) else { return [] }
        guard !keys.values.contains(note) else { return [] } // another key still holds this note
        if pedal { pedalled.insert(note); return [] }
        return end(note)
    }

    private mutating func setPedal(_ down: Bool) -> [MusicEvent] {
        guard let target, down != pedal else { return [] }
        pedal = down
        var events = [MusicEvent.midiValue(destination: .audioUnit(stripID: target),
                                           target: .audioUnitCC(channel: Self.channel, controller: 64, stripID: target), value: down ? 1 : 0)]
        movedSustain = down
        if !down {
            for note in pedalled.sorted() { events += end(note) }
            pedalled.removeAll()
        }
        return events
    }

    private func control(_ routingTarget: SpatialRoutingTarget, _ value: Double, at target: UUID) -> MusicEvent {
        .midiValue(destination: .audioUnit(stripID: target), target: routingTarget, value: value)
    }

    private mutating func end(_ note: UInt8) -> [MusicEvent] {
        guard let target, let velocity = sounding.removeValue(forKey: note) else { return [] }
        return [.noteOff(destination: .audioUnit(stripID: target), channel: Self.channel, note: .init(number: note, velocity: velocity))]
    }

    /// Every note at the current target, one by one, then the moved controls to
    /// rest. A partly received message is dropped with them (Codex R4b): its
    /// rest never completes as a stale note at a new target or after a loss.
    private mutating func releaseAll() -> [MusicEvent] {
        defer {
            keys.removeAll(); sounding.removeAll(); pedalled.removeAll(); pedal = false; movedSustain = false; movedBend = false; movedWheel = false
            decoder = MIDIByteDecoder()
        }
        guard let target else { return [] }
        let destination = SpatialOutputDestination.audioUnit(stripID: target)
        var events = sounding.sorted { $0.key < $1.key }.map {
            MusicEvent.noteOff(destination: destination, channel: Self.channel, note: .init(number: $0.key, velocity: $0.value))
        }
        if movedSustain { events.append(.midiValue(destination: destination, target: .audioUnitCC(channel: Self.channel, controller: 64, stripID: target), value: 0)) }
        if movedBend { events.append(.midiValue(destination: destination, target: .audioUnitPitchBend(channel: Self.channel, stripID: target), value: 8192.0 / 16383)) }
        if movedWheel { events.append(.midiValue(destination: destination, target: .audioUnitCC(channel: Self.channel, controller: 1, stripID: target), value: 0)) }
        return events
    }
}
