import Foundation
import PlanariumMusicCore

// MIDI controller source (owner 18.11.2026: "any MIDI controller", first the
// FCB1010 with UnO2/Wino2). Learned addresses, never values; impulses for
// messages without a release (program change, on-only CC). The playing rules
// are the shared `SourcePlayCore`; this file is the MIDI front end.

/// The learned physical address of one control of a MIDI device.
public struct MIDIControlAddress: Codable, Hashable, Sendable, Comparable {
    public enum Message: Codable, Hashable, Sendable {
        case note(UInt8)
        case controlChange(UInt8)
        case programChange(UInt8)
        case pitchBend
    }
    public var channel: UInt8
    public var message: Message
    public init(channel: UInt8, message: Message) { self.channel = channel; self.message = message }

    var sortKey: (UInt8, Int, Int) {
        switch message {
        case .note(let n): return (channel, 0, Int(n))
        case .controlChange(let n): return (channel, 1, Int(n))
        case .programChange(let n): return (channel, 2, Int(n))
        case .pitchBend: return (channel, 3, 0)
        }
    }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.sortKey < rhs.sortKey }

    // Explicit wire form (format 8): {"channel":0,"kind":"cc","number":7};
    // pitch bend has no number. Ranges are checked by the compiled layout.
    private enum CodingKeys: String, CodingKey { case channel, kind, number }
    private enum Kind: String, Codable { case note, cc, program, pitchBend }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        channel = try values.decode(UInt8.self, forKey: .channel)
        switch try values.decode(Kind.self, forKey: .kind) {
        case .note: message = .note(try values.decode(UInt8.self, forKey: .number))
        case .cc: message = .controlChange(try values.decode(UInt8.self, forKey: .number))
        case .program: message = .programChange(try values.decode(UInt8.self, forKey: .number))
        case .pitchBend:
            guard !values.contains(.number) else {
                throw DecodingError.dataCorruptedError(forKey: .number, in: values, debugDescription: "pitchBendHasNoNumber")
            }
            message = .pitchBend
        }
    }
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(channel, forKey: .channel)
        switch message {
        case .note(let n): try values.encode(Kind.note, forKey: .kind); try values.encode(n, forKey: .number)
        case .controlChange(let n): try values.encode(Kind.cc, forKey: .kind); try values.encode(n, forKey: .number)
        case .programChange(let n): try values.encode(Kind.program, forKey: .kind); try values.encode(n, forKey: .number)
        case .pitchBend: try values.encode(Kind.pitchBend, forKey: .kind)
        }
    }

    /// Short English name for the interface, e.g. "Ch 1 · CC 7".
    public var displayName: String {
        let ch = "Ch \(Int(channel) + 1)"
        switch message {
        case .note(let n): return "\(ch) · Note \(n)"
        case .controlChange(let n): return "\(ch) · CC \(n)"
        case .programChange(let n): return "\(ch) · PC \(Int(n) + 1)"
        case .pitchBend: return "\(ch) · Pitch Bend"
        }
    }
}

/// How an assignment reads its address.
public enum MIDIControlMode: String, Codable, Hashable, Sendable, CaseIterable {
    /// Played while held: a note between On and Off, a CC at 64 or above.
    case gate
    /// One event, never "held": a program change, an on-only CC. Plays once
    /// per event; notes only as Hold or Toggle.
    case impulse
    /// A value 0…1: CC 0…127, pitch bend (centre 0.5). Open once a value is known.
    case continuous
}

public struct MIDIControlAssignment: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var color: SpatialLayerColor
    public var address: MIDIControlAddress
    public var mode: MIDIControlMode
    public var routing: SpatialRouting
    /// Explicit CoreMIDI output for MIDI targets; nil uses the sum output.
    public var midiEndpointID: Int32?
    public var isActive: Bool
    public init(id: UUID = UUID(), name: String, color: SpatialLayerColor, address: MIDIControlAddress, mode: MIDIControlMode,
                routing: SpatialRouting, midiEndpointID: Int32? = nil, isActive: Bool = true) {
        self.id = id; self.name = name; self.color = color; self.address = address; self.mode = mode
        self.routing = routing; self.midiEndpointID = midiEndpointID; self.isActive = isActive
    }
}

/// One logical MIDI controller source of an instrument. Its id is portable
/// (preset); which device plays it is bound locally on each Mac.
public struct MIDIControllerLayout: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var assignments: [MIDIControlAssignment]
    public init(id: UUID = UUID(), name: String, assignments: [MIDIControlAssignment] = []) {
        self.id = id; self.name = name; self.assignments = assignments
    }
    public var sourceID: PlayingSourceID { .init("midi.\(id.uuidString)") }

    public func claims(sumEndpoint: Int32?) -> [(assignmentID: UUID, claim: OutputClaim)] {
        assignments.filter(\.isActive).compactMap { assignment in
            guard let outputClass = OutputOwnership.outputClass(of: assignment.routing.target),
                  let key = OutputOwnership.key(of: assignment.routing.target, midiEndpoint: assignment.midiEndpointID, sumEndpoint: sumEndpoint)
            else { return nil }
            return (assignment.id, OutputClaim(source: sourceID, target: key, outputClass: outputClass))
        }
    }
}

public enum MIDIControllerLayoutError: Error, Equatable, Sendable {
    /// More sources per instrument, or assignments per source, than allowed.
    case tooMany
    case duplicateSourceID(UUID)
    case duplicateAssignmentID(UUID)
    case duplicateRoutingID(UUID)
    case nonFiniteValue(assignmentID: UUID)
    case unsupportedTarget(assignmentID: UUID)
    case invalidNumber(assignmentID: UUID)
    /// The address cannot be read this way (a program change has no release,
    /// pitch bend has no on/off), or an impulse would need a release to end notes.
    case unsupportedMode(assignmentID: UUID)
}

/// A validated MIDI controller plan; conflicts with established owners are
/// kept out and reported, never shared.
public struct CompiledMIDIControllerLayout: Equatable, Sendable {
    public let layout: MIDIControllerLayout
    public let playable: [MIDIControlAssignment]
    public let conflicts: [UUID: OutputConflict]
    public let ownedTargets: [OutputClass: Set<OutputTargetKey>]
    public let sumEndpoint: Int32?
    public var source: PlayingSourceID { layout.sourceID }

    public static let maximumSources = 8
    public static let maximumAssignments = 256

    public init(_ layout: MIDIControllerLayout, sumEndpoint: Int32?, established: [OutputClaim] = []) throws {
        guard layout.assignments.count <= Self.maximumAssignments else { throw MIDIControllerLayoutError.tooMany }
        var routingIDs = Set<UUID>(), assignmentIDs = Set<UUID>()
        for assignment in layout.assignments {
            guard assignmentIDs.insert(assignment.id).inserted else { throw MIDIControllerLayoutError.duplicateAssignmentID(assignment.id) }
            guard routingIDs.insert(assignment.routing.id).inserted else { throw MIDIControllerLayoutError.duplicateRoutingID(assignment.routing.id) }
            guard CompiledControllerLayout.isFinite(assignment.routing.program) else { throw MIDIControllerLayoutError.nonFiniteValue(assignmentID: assignment.id) }
            // A chord variation is a pad gesture (VARIATION V2): a MIDI source has no variation engine.
            if case .chordVariation = assignment.routing.target { throw MIDIControllerLayoutError.unsupportedTarget(assignmentID: assignment.id) }
            // A half-axis or radial sweep reads a stick position (S1b); a MIDI value has none.
            if case .continuous(_, _, _, _, _?) = assignment.routing.program { throw MIDIControllerLayoutError.unsupportedTarget(assignmentID: assignment.id) }
            // The pad's vibration belongs to the pad (BEWEGUNG G3); a MIDI source never drives it.
            if case .controllerHaptic = assignment.routing.target { throw MIDIControllerLayoutError.unsupportedTarget(assignmentID: assignment.id) }
            guard CompiledControllerLayout.fits(assignment.routing.program, assignment.routing.target) else {
                throw MIDIControllerLayoutError.unsupportedTarget(assignmentID: assignment.id)
            }
            guard CompiledControllerLayout.inRange(assignment.routing), assignment.address.channel <= 15, Self.numberInRange(assignment.address) else {
                throw MIDIControllerLayoutError.invalidNumber(assignmentID: assignment.id)
            }
            guard Self.reads(assignment) else { throw MIDIControllerLayoutError.unsupportedMode(assignmentID: assignment.id) }
            // Tap tempo needs a press: a gate or an impulse, never a continuous knob or bend.
            if case .tempoTap = assignment.routing.target, assignment.mode == .continuous {
                throw MIDIControllerLayoutError.unsupportedMode(assignmentID: assignment.id)
            }
        }
        let own = layout.claims(sumEndpoint: sumEndpoint)
        let found = OutputOwnership.conflicts(established + own.map(\.claim))
        var conflicts: [UUID: OutputConflict] = [:]
        for (id, claim) in own {
            if let conflict = found.first(where: { $0.rejected == layout.sourceID && $0.target == claim.target && $0.outputClass == claim.outputClass }) {
                conflicts[id] = conflict
            }
        }
        self.layout = layout; self.sumEndpoint = sumEndpoint; self.conflicts = conflicts
        playable = layout.assignments.filter { $0.isActive && conflicts[$0.id] == nil }
        var owned: [OutputClass: Set<OutputTargetKey>] = [:]
        for (id, claim) in own where conflicts[id] == nil { owned[claim.outputClass, default: []].insert(claim.target) }
        ownedTargets = owned
    }

    static func numberInRange(_ address: MIDIControlAddress) -> Bool {
        switch address.message {
        case .note(let n), .controlChange(let n), .programChange(let n): return n <= 127
        case .pitchBend: return true
        }
    }

    /// Which reading an address allows, and what an impulse may play.
    static func reads(_ assignment: MIDIControlAssignment) -> Bool {
        switch (assignment.address.message, assignment.mode) {
        case (.note, .gate), (.controlChange, .gate), (.controlChange, .continuous), (.pitchBend, .continuous): break
        case (.programChange, .impulse), (.controlChange, .impulse), (.note, .impulse): break
        default: return false
        }
        // An impulse has no release: notes only latched, never "while held".
        if assignment.mode == .impulse {
            switch assignment.routing.program {
            case let .singleNote(_, _, t), let .chord(_, _, t), let .scale(_, _, _, _, _, _, t), let .randomScale(_, _, _, _, _, t):
                return t == .holdUntilNext || t == .toggle
            default: return true
            }
        }
        return true
    }
}

/// The ledger identity of one MIDI control: a new event of the address is a
/// new entry; a value change of a continuous control is not.
public struct MIDIActivation: LedgerCell, Comparable {
    public let address: MIDIControlAddress
    public init(address: MIDIControlAddress) { self.address = address }
    public func continuesContact(from previous: MIDIActivation) -> Bool { false }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.address < rhs.address }
}

/// One decoded channel message.
public enum MIDIChannelMessage: Equatable, Sendable {
    case noteOn(channel: UInt8, note: UInt8, velocity: UInt8)
    case noteOff(channel: UInt8, note: UInt8)
    case controlChange(channel: UInt8, controller: UInt8, value: UInt8)
    case programChange(channel: UInt8, program: UInt8)
    case pitchBend(channel: UInt8, value: UInt16)
}

/// Byte stream to channel messages, across packet borders: running status,
/// real-time bytes between data bytes, SysEx and system common skipped,
/// note-on with velocity 0 is note-off. One decoder per input session.
public struct MIDIByteDecoder: Sendable {
    private var status: UInt8?
    private var data: [UInt8] = []
    private var inSysEx = false
    private var skipSystemBytes = 0
    public init() {}

    public mutating func decode(_ bytes: [UInt8]) -> [MIDIChannelMessage] {
        var messages: [MIDIChannelMessage] = []
        for byte in bytes {
            if byte >= 0xF8 { continue } // real-time: never interrupts a message
            if inSysEx {
                if byte == 0xF7 { inSysEx = false }
                else if byte & 0x80 != 0 { inSysEx = false; take(status: byte) }
                continue
            }
            if byte & 0x80 != 0 { take(status: byte); continue }
            if skipSystemBytes > 0 { skipSystemBytes -= 1; continue }
            guard let status else { continue } // data without status
            data.append(byte)
            let kind = status & 0xF0, channel = status & 0x0F
            let needed = (kind == 0xC0 || kind == 0xD0) ? 1 : 2
            guard data.count == needed else { continue }
            defer { data.removeAll(keepingCapacity: true) }
            switch kind {
            case 0x90: messages.append(data[1] == 0 ? .noteOff(channel: channel, note: data[0]) : .noteOn(channel: channel, note: data[0], velocity: data[1]))
            case 0x80: messages.append(.noteOff(channel: channel, note: data[0]))
            case 0xB0: messages.append(.controlChange(channel: channel, controller: data[0], value: data[1]))
            case 0xC0: messages.append(.programChange(channel: channel, program: data[0]))
            case 0xE0: messages.append(.pitchBend(channel: channel, value: UInt16(data[0]) | UInt16(data[1]) << 7))
            default: break // poly/channel pressure: not a learnable control here
            }
        }
        return messages
    }

    private mutating func take(status byte: UInt8) {
        data.removeAll(keepingCapacity: true)
        switch byte {
        case 0xF0: inSysEx = true; status = nil
        case 0xF1, 0xF3: status = nil; skipSystemBytes = 1
        case 0xF2: status = nil; skipSystemBytes = 2
        case 0xF4...0xF7: status = nil; skipSystemBytes = 0
        default: status = byte; skipSystemBytes = 0
        }
    }
}

/// The pure engine of one MIDI controller source on Q. MIDI arrives as deltas:
/// an unreported address is unknown (closed), the first real press after a
/// connection plays, nothing is a "first report" baseline.
public struct MIDIControllerEngine: Sendable {
    public private(set) var layout: CompiledMIDIControllerLayout?
    public private(set) var session: UUID?
    private var decoder = MIDIByteDecoder()
    private var reserved: Set<MIDIControlAddress> = []
    /// Held notes (with their velocity) and CC switches at or above 64.
    private var held: [MIDIControlAddress: UInt8] = [:]
    /// Last value 0…1 of every continuous address seen.
    private var values: [MIDIControlAddress: Double] = [:]
    private var scaleIndex: [UUID: Int] = [:]
    private var entryCounter: [UUID: UInt64] = [:]
    private var core = SourcePlayCore<MIDIActivation>()

    public init() {}

    public var isConnected: Bool { session != nil }
    public var soundingNoteCount: Int { core.soundingNoteCount }
    public var soundingEvents: [MusicEvent] { core.soundingEvents }
    public var nextDeadline: Double? { core.nextDeadline }
    public var arpeggiatorValues: [SpatialRoutingTarget: Double] { core.arpeggiatorValues }
    public mutating func takeSceneRequests() -> [SpatialSceneSwitchAction] { core.takeSceneRequests() }
    public mutating func takeTapRequests() -> [Double] { core.takeTapRequests() }
    /// Audio Unit strips whose notes this source owns.
    public var ownedNoteStrips: Set<UUID> {
        Set(layout?.ownedTargets[.notes]?.compactMap { key -> UUID? in
            if case .audioUnit(let strip) = key { return strip }
            return nil
        } ?? [])
    }
    /// Output channels whose controls this source owns.
    public var ownedControlChannels: [(destination: SpatialOutputDestination, channel: UInt8)] {
        guard let layout else { return [] }
        return layout.playable.compactMap { assignment in
            guard OutputOwnership.outputClass(of: assignment.routing.target) == .controls,
                  let channel = assignment.routing.target.midiChannel,
                  let destination = Self.destination(of: assignment, layout: layout) else { return nil }
            return (destination, channel)
        }
    }

    // MARK: Inputs

    /// Kept assignments keep their notes and controls; others release at their
    /// old destination first. A changed assignment whose control is held now
    /// stays silent until released.
    public mutating func install(_ next: CompiledMIDIControllerLayout?, at time: Double) -> [MusicEvent] {
        func resolved(_ compiled: CompiledMIDIControllerLayout?) -> [UUID: (MIDIControlAssignment, SpatialOutputDestination?)] {
            guard let compiled else { return [:] }
            return Dictionary(compiled.playable.map { ($0.routing.id, ($0, Self.destination(of: $0, layout: compiled))) }, uniquingKeysWith: { a, _ in a })
        }
        let before = resolved(layout), after = resolved(next)
        let kept = Set(before.keys.filter { id in after[id].map { $0.0 == before[id]!.0 && $0.1 == before[id]!.1 } ?? false })
        let released = core.install(destinations: after.mapValues(\.1), kept: kept)
        layout = next
        scaleIndex = scaleIndex.filter { kept.contains($0.key) }
        if let next {
            core.block(Set(next.playable.filter { !kept.contains($0.routing.id) && isOpen($0, impulses: []) }.map(\.routing.id)))
        }
        return released + evaluate(impulses: [], at: time)
    }

    /// A new input session starts with nothing known; the old one's sounds end.
    /// `reserved`: addresses of this input that belong to another function
    /// (the panic footswitch on the same device). They play nothing here, in
    /// either arrival order of the two functions; other controls still play.
    public mutating func connected(session id: UUID, reserved: Set<MIDIControlAddress> = []) -> [MusicEvent] {
        let released = release()
        session = id; decoder = MIDIByteDecoder(); self.reserved = reserved
        return released
    }
    public mutating func disconnected(session id: UUID) -> [MusicEvent] {
        guard id == session else { return [] }
        session = nil
        return release()
    }

    /// Bytes of the current session, in arrival order. Each decoded message is
    /// evaluated on its own, so an impulse plays exactly once.
    public mutating func receive(session id: UUID, bytes: [UInt8], at time: Double) -> [MusicEvent] {
        guard id == session else { return [] }
        var events: [MusicEvent] = []
        for message in decoder.decode(bytes) {
            if !reserved.isEmpty, reserved.contains(Self.address(of: message)) { continue }
            var impulses: Set<MIDIControlAddress> = []
            switch message {
            case let .noteOn(channel, note, velocity):
                let address = MIDIControlAddress(channel: channel, message: .note(note))
                let wasHeld = held[address] != nil
                held[address] = velocity; impulses.insert(address)
                // A repeated On of a held note is a new attack for its unblocked
                // gate assignments: close, then open. A blocked one stays silent
                // until a real Off (never released by this internal close).
                if wasHeld { events += evaluate(closing: [address], at: time) }
            case let .noteOff(channel, note):
                held[MIDIControlAddress(channel: channel, message: .note(note))] = nil
            case let .controlChange(channel, controller, value):
                let address = MIDIControlAddress(channel: channel, message: .controlChange(controller))
                values[address] = Double(value) / 127
                resume(continuousAt: address)
                // Every On is an impulse (an on-only switch sends only Ons); the
                // gate state of the same address is kept apart.
                if value >= 64 { impulses.insert(address); held[address] = value }
                else { held[address] = nil }
            case let .programChange(channel, program):
                impulses.insert(MIDIControlAddress(channel: channel, message: .programChange(program)))
            case let .pitchBend(channel, value):
                let address = MIDIControlAddress(channel: channel, message: .pitchBend)
                values[address] = Double(value) / 16383
                resume(continuousAt: address)
            }
            // Only addresses an impulse assignment reads are impulses here.
            impulses = impulses.filter { address in layout?.playable.contains { $0.mode == .impulse && $0.address == address } ?? false }
            events += evaluate(impulses: impulses, at: time)
            // The impulse is over: impulse assignments close again.
            if !impulses.isEmpty { events += evaluate(impulses: [], at: time) }
        }
        return events
    }

    public mutating func advance(to time: Double) -> [MusicEvent] { core.advance(to: time) }

    public static func address(of message: MIDIChannelMessage) -> MIDIControlAddress {
        switch message {
        case let .noteOn(channel, note, _): return .init(channel: channel, message: .note(note))
        case let .noteOff(channel, note): return .init(channel: channel, message: .note(note))
        case let .controlChange(channel, controller, _): return .init(channel: channel, message: .controlChange(controller))
        case let .programChange(channel, program): return .init(channel: channel, message: .programChange(program))
        case let .pitchBend(channel, _): return .init(channel: channel, message: .pitchBend)
        }
    }

    /// Panic: everything ends; what is held stays silent until released. An
    /// impulse control is never blocked (it has no release).
    public mutating func panic() -> [MusicEvent] {
        let open = Set(layout?.playable.filter { $0.mode != .impulse && isOpen($0, impulses: []) }.map(\.routing.id) ?? [])
        let released = core.releaseAll(resetControls: true)
        scaleIndex.removeAll()
        core.block(open)
        return released
    }
    public mutating func stop() -> [MusicEvent] { scaleIndex.removeAll(); return core.releaseAll(resetControls: true) }
    /// Refused input (backlog): like Panic, and the decoder starts clean.
    public mutating func overload() -> [MusicEvent] { decoder = MIDIByteDecoder(); return panic() }

    public mutating func releaseAudio(stripID: UUID?) -> [MusicEvent] {
        guard let layout else { return core.releaseAudio(stripID: stripID, openRoutings: []) }
        let open = layout.playable.filter { $0.mode != .impulse && isOpen($0, impulses: []) }.map {
            (routingID: $0.routing.id, target: $0.routing.target, destination: Self.destination(of: $0, layout: layout))
        }
        return core.releaseAudio(stripID: stripID, openRoutings: open)
    }

    // MARK: Evaluation

    private mutating func release() -> [MusicEvent] {
        held.removeAll(); values.removeAll(); scaleIndex.removeAll()
        return core.releaseAll(resetControls: true)
    }

    /// A blocked continuous control has no release: it resumes with the next
    /// fresh value at its own address. Other addresses never resume it.
    private mutating func resume(continuousAt address: MIDIControlAddress) {
        for assignment in layout?.playable ?? [] where assignment.mode == .continuous && assignment.address == address {
            core.unblock(assignment.routing.id)
        }
    }

    private func isOpen(_ assignment: MIDIControlAssignment, impulses: Set<MIDIControlAddress>, closing: Set<MIDIControlAddress> = []) -> Bool {
        if closing.contains(assignment.address), assignment.mode == .gate, !core.isBlocked(assignment.routing.id) { return false }
        switch assignment.mode {
        case .gate: return held[assignment.address] != nil
        case .impulse: return impulses.contains(assignment.address)
        case .continuous: return values[assignment.address] != nil
        }
    }

    private mutating func evaluate(closing: Set<MIDIControlAddress>, at time: Double) -> [MusicEvent] {
        guard let layout, layout.playable.contains(where: { closing.contains($0.address) && $0.mode == .gate }) else { return [] }
        return evaluate(impulses: [], closing: closing, at: time)
    }

    private mutating func evaluate(impulses: Set<MIDIControlAddress>, closing: Set<MIDIControlAddress> = [], at time: Double) -> [MusicEvent] {
        guard let layout else { return core.releaseAll(resetControls: false) + core.advance(to: time) }
        var items: [SourcePlayItem<MIDIActivation>] = []
        for assignment in layout.playable {
            let open = isOpen(assignment, impulses: impulses, closing: closing)
            let silent = core.gate(assignment.routing.id, open: open)
            let value = silent ? SourcePlayCore<MIDIActivation>.inactive(assignment.routing.program) : self.value(of: assignment, open: open)
            items.append(.init(routing: assignment.routing, open: open, value: value, cell: .init(address: assignment.address),
                               rest: restValue(of: assignment)))
        }
        return core.evaluate(items, at: time)
    }

    private mutating func value(of assignment: MIDIControlAssignment, open: Bool) -> SpatialEvaluatedValue {
        let program = assignment.routing.program, id = assignment.routing.id
        guard open else { scaleIndex[id] = nil; return SourcePlayCore<MIDIActivation>.inactive(program) }
        // A key's velocity plays; other controls play the program's velocity.
        func velocity(_ fixed: UInt8) -> UInt8 {
            if case .note = assignment.address.message, let played = held[assignment.address], played > 0 { return played }
            return fixed
        }
        switch program {
        case .programChange: return .inactive
        case .constant(let value): return .scalar(value)
        case let .singleNote(note, v, transition):
            return .notes([.init(number: UInt8(clamping: min(max(note, 0), 127)), velocity: velocity(v))], transition: transition)
        case let .chord(notes, v, transition):
            return .notes(Set(notes.map { SpatialPlayedNote(number: UInt8(clamping: min(max($0, 0), 127)), velocity: velocity(v)) }), transition: transition)
        case let .continuous(minimum, maximum, _, curve, _):
            let fraction = assignment.mode == .continuous ? (values[assignment.address] ?? 0) : 1
            return .scalar(minimum + (maximum - minimum) * Self.shaped(fraction, curve))
        case let .scale(root, low, high, scale, _, ascending, transition):
            let notes = ControllerEngine.allowedNotes(root: root, low: low, high: high, scale: scale)
            guard !notes.isEmpty else { return .notes([], transition: transition) }
            let fraction = assignment.mode == .continuous ? (values[assignment.address] ?? 0) : 0
            var index = min(notes.count - 1, Int(fraction * Double(notes.count)))
            if !ascending { index = notes.count - 1 - index }
            return .notes([.init(number: UInt8(clamping: notes[index]), velocity: velocity(100))], transition: transition)
        case let .randomScale(root, low, high, scale, seed, transition):
            let notes = ControllerEngine.allowedNotes(root: root, low: low, high: high, scale: scale)
            guard !notes.isEmpty else { return .notes([], transition: transition) }
            if scaleIndex[id] == nil {
                entryCounter[id, default: 0] &+= 1
                scaleIndex[id] = Int(ControllerEngine.mix(seed ^ entryCounter[id]!) % UInt64(notes.count))
            }
            return .notes([.init(number: UInt8(clamping: notes[scaleIndex[id]!]), velocity: velocity(100))], transition: transition)
        }
    }

    /// A switched control returns to 0, a continuous one to its minimum; pitch
    /// bend to its centre.
    private func restValue(of assignment: MIDIControlAssignment) -> Double {
        guard case let .continuous(minimum, maximum, _, curve, _) = assignment.routing.program else { return 0 }
        let fraction: Double = assignment.address.message == .pitchBend ? 0.5 : 0
        return min(max(minimum + (maximum - minimum) * Self.shaped(fraction, curve), 0), 1)
    }

    static func shaped(_ fraction: Double, _ curve: SpatialValueCurve) -> Double {
        switch curve {
        case .linear: return fraction
        case .easeIn: return fraction * fraction
        case .easeOut: return 1 - pow(1 - fraction, 2)
        }
    }

    static func destination(of assignment: MIDIControlAssignment, layout: CompiledMIDIControllerLayout) -> SpatialOutputDestination? {
        let target = assignment.routing.target
        if let strip = target.stripID, target.destination == .audioUnit { return .audioUnit(stripID: strip) }
        guard target.destination == .midi else { return nil }
        if let endpoint = assignment.midiEndpointID, endpoint != layout.sumEndpoint { return .midiEndpoint(uniqueID: endpoint) }
        return .midi
    }
}
