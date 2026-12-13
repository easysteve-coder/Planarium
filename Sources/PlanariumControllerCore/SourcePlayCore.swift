import Foundation
import PlanariumMusicCore

/// One assignment of a playing source in one evaluation, prepared by the
/// source's own front end (pad: gates, sectors, gestures; MIDI: learned
/// addresses, impulses). The core never looks at the device.
public struct SourcePlayItem<Cell: LedgerCell>: Sendable {
    public let routing: SpatialRouting
    /// The element is played now (after the front end's hysteresis).
    public let open: Bool
    /// What it plays while open and not blocked; ignored otherwise.
    public let value: SpatialEvaluatedValue
    public let cell: Cell
    /// The value a control returns to on release.
    public let rest: Double
    public init(routing: SpatialRouting, open: Bool, value: SpatialEvaluatedValue, cell: Cell, rest: Double) {
        self.routing = routing; self.open = open; self.value = value; self.cell = cell; self.rest = rest
    }
}

/// The shared playing core of every non-scanner source (Codex MIDI answer A,
/// 18.11.2026): one place for the release, block and ownership rules. It owns
/// this source's note ledger, scheduled offs, control receipts and requests.
/// Front ends decide what is open and what it plays; the core decides what
/// sounds, what returns and what stays silent.
public struct SourcePlayCore<Cell: LedgerCell>: Sendable {
    /// Physical shared-note ownership, as the scanner: two assignments on one
    /// pitch sound it once, and it ends only with its last owner.
    private var ledger = NoteLedger<Cell>(coalescesSharedNotes: true)
    private var pendingOffs: [(deadline: Double, command: SpatialOutputCommand)] = []
    private var lastTime: Double = 0
    /// Assignments that stay silent until their element is really released.
    private var blocked: Set<UUID> = []
    private var programSent: Set<UUID> = []
    /// Scene buttons already fired in their current press.
    private var sceneFired: Set<UUID> = []
    private var sceneRequests: [SpatialSceneSwitchAction] = []
    /// Tap tempo presses not yet read (TAP): one per real press, like a scene
    /// button, each with the input time of the report that carried it.
    private var tapRequests: [Double] = []
    private var arpeggiatorOwners: [SpatialRoutingTarget: (routingID: UUID, value: Double)] = [:]
    /// Every control this source sent, at the destination it was really sent to.
    private var sentControls: [ControlReceipt: UUID] = [:]
    /// Controls whose element is open and that win their target: on release
    /// they return to their rest value — unless another open routing of this
    /// source still serves the same target.
    private var openControls: [UUID: (receipt: ControlReceipt, rest: Double)] = [:]
    /// Open controls that a higher open routing outranks on the same target:
    /// silent, but they still serve the target when the winner leaves.
    private var outranked: [UUID: ControlReceipt] = [:]
    /// Resolved destination per routing id of the installed plan: the one
    /// truth for notes, programs, control receipts and MIDI values. A front end
    /// changes a destination only through `install` (releases at the old one first).
    private var destinations: [UUID: SpatialOutputDestination] = [:]

    struct ControlReceipt: Hashable, Sendable {
        let destination: SpatialOutputDestination
        let target: SpatialRoutingTarget
    }

    public init() {}

    public var soundingNoteCount: Int { ledger.soundingNoteCount }
    /// Vibration strength 0…1 (BEWEGUNG G3): the highest value of the open,
    /// unblocked vibration layers; 0 when none plays. Never from a forecast.
    public var hapticLevel: Double { hapticLevels.values.max() ?? 0 }
    private var hapticLevels: [UUID: Double] = [:]
    public var soundingEvents: [MusicEvent] { events(ledger.soundingCommands) }
    public var nextDeadline: Double? { pendingOffs.map(\.deadline).min() }
    /// Arpeggiator settings this source plays; the upper open assignment wins.
    public var arpeggiatorValues: [SpatialRoutingTarget: Double] { arpeggiatorOwners.mapValues(\.value) }
    public func isBlocked(_ routingID: UUID) -> Bool { blocked.contains(routingID) }
    /// Routings that own a sounding note now (a latched Hold included, overlap tails not).
    public var soundingRoutingIDs: Set<UUID> { Set(ledger.noteOwners.map(\.routingID)) }

    /// The scene switches of real presses, for the play queue; each once.
    public mutating func takeTapRequests() -> [Double] {
        defer { tapRequests = [] }
        return tapRequests
    }
    public mutating func takeSceneRequests() -> [SpatialSceneSwitchAction] {
        defer { sceneRequests = [] }
        return sceneRequests
    }

    /// A closed element is no longer held: its block ends here. Returns
    /// whether the routing stays silent now.
    public mutating func gate(_ routingID: UUID, open: Bool) -> Bool {
        if !open { blocked.remove(routingID) }
        return blocked.contains(routingID)
    }
    /// The given routings end everything they sound (notes, holds, toggles,
    /// overlap tails) without touching any other routing; `blocking` (still
    /// held) then stay silent until really released. An exchange group's
    /// fresh member uses this for the other members.
    public mutating func release(routingIDs ids: Set<UUID>, blocking: Set<UUID>) -> [MusicEvent] {
        guard !ids.isEmpty else { return [] }
        let keep = Set(destinations.keys).subtracting(ids)
        var commands = ledger.releaseLatched(routingIDs: ids)
        commands += ledger.retainToggles { routingID, _ in !ids.contains(routingID) }
        commands += ledger.retainSupported(by: [], preservingRoutingIDs: keep)
        blocked.formUnion(blocking)
        return events(commands)
    }
    /// A transient variation of the notes one routing already sounds (see
    /// `NoteLedger.reshape`): never a new entry, never a note for a silent routing.
    public mutating func reshape(routingID: UUID, to numbers: Set<UInt8>) -> [MusicEvent] {
        events(ledger.reshape(routingID: routingID, to: numbers))
    }
    /// The given routings stay silent until their element is released.
    public mutating func block(_ routingIDs: Set<UUID>) { blocked.formUnion(routingIDs) }
    /// A front end's explicit resume for a control without a release (MIDI
    /// continuous): the next fresh value at its own address.
    public mutating func unblock(_ routingID: UUID) { blocked.remove(routingID) }

    // MARK: Plan changes

    /// A new plan keeps the notes and controls of `kept` routings; every other
    /// one is released at its OLD destination first. Returns those releases.
    public mutating func install(destinations next: [UUID: SpatialOutputDestination?], kept: Set<UUID>) -> [MusicEvent] {
        let leaving = Set(destinations.keys).union(openControls.keys).subtracting(kept)
        var commands = ledger.releaseLatched(routingIDs: leaving)
        commands += ledger.retainToggles { routingID, _ in kept.contains(routingID) }
        // Overlap tails of leaving owners end here; their stale scheduled offs
        // then fail the ledger's generation check and are dropped.
        commands += ledger.retainSupported(by: [], preservingRoutingIDs: kept)
        var released = events(commands)
        // A target still served by a kept open routing gets no rest or reset in
        // between: the following evaluation sends that routing's value.
        var serving: [ControlReceipt: UUID] = [:]
        for (id, open) in openControls where kept.contains(id) { serving[open.receipt] = serving[open.receipt] ?? id }
        for (id, receipt) in outranked where kept.contains(id) { serving[receipt] = serving[receipt] ?? id }
        released += returnControls(of: leaving, except: serving) + controlResets(routingIDs: leaving, except: serving)
        outranked = outranked.filter { kept.contains($0.key) }
        destinations = next.compactMapValues { $0 }
        programSent = programSent.intersection(kept)
        sceneFired = sceneFired.intersection(kept)
        hapticLevels = hapticLevels.filter { kept.contains($0.key) }
        arpeggiatorOwners = arpeggiatorOwners.filter { kept.contains($0.value.routingID) }
        blocked = blocked.intersection(kept)
        return released
    }

    // MARK: Evaluation

    public mutating func evaluate(_ items: [SourcePlayItem<Cell>], at time: Double) -> [MusicEvent] {
        lastTime = max(lastTime, time)
        var commands: [SpatialOutputCommand] = []
        let due = pendingOffs.filter { $0.deadline <= time }
        pendingOffs.removeAll { $0.deadline <= time }
        commands += due.compactMap { ledger.completeScheduledOff($0.command) }
        var evaluations: [RoutingEvaluation<Cell>] = []
        var programs: [MusicEvent] = []
        // The upper open routing wins each control target and each program
        // channel (owner 18.11.: top layer wins); notes are never outranked.
        var controlWinners: [ControlReceipt: UUID] = [:]
        var programWinners: [ControlReceipt: UUID] = [:]
        for item in items where item.open && !blocked.contains(item.routing.id) {
            guard let destination = destinations[item.routing.id] else { continue }
            let receipt = ControlReceipt(destination: destination, target: item.routing.target)
            if case .programChange = item.routing.program {
                if programWinners[receipt] == nil { programWinners[receipt] = item.routing.id }
            } else if case .scalar = item.value, controlWinners[receipt] == nil {
                controlWinners[receipt] = item.routing.id
            }
        }
        var leavingControls: [(id: UUID, receipt: ControlReceipt, rest: Double)] = []
        for (order, item) in items.enumerated() {
            let routing = item.routing
            let destination = destinations[routing.id]
            let blocked = gate(routing.id, open: item.open)
            if case .programChange(let selection) = routing.program {
                if item.open && !blocked && !programSent.contains(routing.id),
                   let destination, let channel = routing.target.midiChannel {
                    // An outranked press is consumed: no late program when the upper is released.
                    programSent.insert(routing.id)
                    if programWinners[ControlReceipt(destination: destination, target: routing.target)] == routing.id {
                        programs.append(.programChange(destination: destination, channel: channel, selection: selection))
                    }
                } else if !item.open { programSent.remove(routing.id) }
                continue
            }
            // A scene button fires once per real press: never from a held
            // baseline, after Panic, or again while held.
            if case .sceneSwitch(let action, _) = routing.target {
                if item.open && !blocked && !sceneFired.contains(routing.id) {
                    sceneFired.insert(routing.id); sceneRequests.append(action)
                } else if !item.open { sceneFired.remove(routing.id) }
                continue
            }
            // A vibration layer drives the pad's motor while it plays; it sends no message.
            if case .controllerHaptic = routing.target {
                if item.open && !blocked, case let .scalar(value) = item.value, value.isFinite, value > 0 {
                    hapticLevels[routing.id] = min(1, value)
                } else { hapticLevels[routing.id] = nil }
                continue
            }
            // A tap button taps once per real press, by the same rule as a scene button.
            if case .tempoTap = routing.target {
                if item.open && !blocked && !sceneFired.contains(routing.id) {
                    sceneFired.insert(routing.id); tapRequests.append(time)
                } else if !item.open { sceneFired.remove(routing.id) }
                continue
            }
            guard !routing.target.isLayerControl, OutputOwnership.outputClass(of: routing.target) != nil else { continue }
            var value = blocked || !item.open ? Self.inactive(routing.program) : item.value
            // Controls follow their element: while open (and winning) they send,
            // on release they return to the element's rest value once — unless
            // another open routing of this source serves the target. Other
            // sources' controls are never touched.
            if case .scalar = value, let destination {
                let receipt = ControlReceipt(destination: destination, target: routing.target)
                if controlWinners[receipt] != routing.id {
                    outranked[routing.id] = receipt
                    value = .inactive
                } else {
                    outranked[routing.id] = nil
                    openControls[routing.id] = (receipt, item.rest)
                }
            } else {
                outranked[routing.id] = nil
            }
            if case .scalar = value {} else if let open = openControls.removeValue(forKey: routing.id) {
                leavingControls.append((routing.id, open.receipt, open.rest))
            }
            if case .inactive = value, case .scalar = item.value, item.open, !blocked { continue }
            // A toggle is reported only while its element is played, as the scanner
            // reports toggle cells only while occupied.
            if case .notes(let notes, .toggle) = value, notes.isEmpty { continue }
            // A press is a new attack (owner 18.11.): only legato glides.
            let commonNotes: SpatialCommonNotes
            if case .notes(_, .legato) = value { commonNotes = .keep } else { commonNotes = .retrigger }
            var evaluation = RoutingEvaluation<Cell>(routingID: routing.id, target: routing.target, value: value,
                                                     cell: item.cell, toggleGuardSeconds: ToggleGuard.defaultSeconds,
                                                     commonNotes: commonNotes)
            evaluation.midiDestination = destination ?? .midi
            evaluation.representativeDistanceSquared = Double(order)
            evaluations.append(evaluation)
        }
        commands += ledger.apply(evaluations, profileTime: time)
        updateArpeggiatorOwners(evaluations)
        var immediate: [SpatialOutputCommand] = []
        for command in commands {
            if case .scheduleOff(_, _, _, _, let delay) = command {
                pendingOffs.append((time + delay / 1_000, command))
            } else { immediate.append(command) }
        }
        for case let .scalar(id, target, _) in immediate {
            if let destination = openControls[id]?.receipt.destination { sentControls[ControlReceipt(destination: destination, target: target)] = id }
        }
        var returns: [MusicEvent] = []
        for leaving in leavingControls where controlWinners[leaving.receipt] == nil {
            returns.append(Self.controlEvent(leaving.receipt, routingID: leaving.id, value: leaving.rest))
            if Self.resetValue(leaving.receipt.target) == leaving.rest { sentControls[leaving.receipt] = nil }
        }
        return returns + events(immediate) + programs
    }

    /// Time passes without input: scheduled offs become due.
    public mutating func advance(to time: Double) -> [MusicEvent] {
        lastTime = max(lastTime, time)
        let due = pendingOffs.filter { $0.deadline <= time }
        pendingOffs.removeAll { $0.deadline <= time }
        return events(due.compactMap { ledger.completeScheduledOff($0.command) })
    }

    /// Everything this source sounds ends. A consumed scene press stays
    /// consumed until it is really released; unread requests are dropped.
    public mutating func releaseAll(resetControls: Bool) -> [MusicEvent] {
        let commands = ledger.releaseAll()
        pendingOffs.removeAll()
        programSent.removeAll()
        sceneRequests.removeAll()
        tapRequests = []
        hapticLevels.removeAll()
        arpeggiatorOwners.removeAll()
        outranked.removeAll()
        var released = events(commands)
        if resetControls { released += returnControls(of: nil) + controlResets(routingIDs: nil) }
        return released
    }

    /// An Audio Unit strip is released (nil: every strip): notes, controls and
    /// arpeggiator settings there end; `openRoutings` (held now) stay silent
    /// until released. MIDI notes are untouched.
    public mutating func releaseAudio(stripID: UUID?, openRoutings: [(routingID: UUID, target: SpatialRoutingTarget, destination: SpatialOutputDestination?)]) -> [MusicEvent] {
        func affected(_ destination: SpatialOutputDestination) -> Bool {
            guard case .audioUnit(let strip) = destination else { return false }
            return stripID == nil || strip == stripID
        }
        func arpAffected(_ target: SpatialRoutingTarget) -> Bool {
            guard case .midiEffectParameter(let strip, _, _) = target else { return false }
            return affected(.audioUnit(stripID: strip))
        }
        // Every sounding note counts, overlap tails included.
        let noteDestinations = Set(ledger.soundingCommands.compactMap { command -> SpatialOutputDestination? in
            if case let .noteOn(destination, _, _) = command, affected(destination) { return destination }
            return nil
        })
        var commands: [SpatialOutputCommand] = []
        for destination in noteDestinations.sorted(by: { "\($0)" < "\($1)" }) { commands += ledger.release(destination: destination) }
        pendingOffs.removeAll { if case let .scheduleOff(destination, _, _, _, _) = $0.command { return affected(destination) }; return false }
        let routings = Set(openControls.filter { affected($0.value.receipt.destination) }.keys)
            .union(sentControls.filter { affected($0.key.destination) }.values)
        let controlEvents = returnControls(of: routings) + controlResets(routingIDs: routings)
        for open in openRoutings where open.destination.map(affected) == true || arpAffected(open.target) {
            blocked.insert(open.routingID)
        }
        arpeggiatorOwners = arpeggiatorOwners.filter { !arpAffected($0.key) }
        return events(commands) + controlEvents
    }

    // MARK: Internals

    /// The upper open assignment owns each arpeggiator setting; a new owner
    /// starts without the old owner's step hysteresis.
    private mutating func updateArpeggiatorOwners(_ evaluations: [RoutingEvaluation<Cell>]) {
        var next: [SpatialRoutingTarget: (routingID: UUID, value: Double)] = [:]
        for evaluation in evaluations {
            guard case .midiEffectParameter(_, _, let parameter) = evaluation.target, case .scalar(let scalar) = evaluation.value,
                  next[evaluation.target] == nil else { continue }
            let previous = arpeggiatorOwners[evaluation.target].flatMap { $0.routingID == evaluation.routingID ? $0.value : nil }
            var scratch = ArpeggiatorEffect()
            next[evaluation.target] = (evaluation.routingID, parameter.apply(scalar, to: &scratch, previous: previous))
        }
        arpeggiatorOwners = next
    }

    /// Open controls of the given routings (all for nil) return to their rest
    /// value; a target in `except` is still served and only changes hands.
    private mutating func returnControls(of routingIDs: Set<UUID>?, except serving: [ControlReceipt: UUID] = [:]) -> [MusicEvent] {
        var released: [MusicEvent] = []
        for (id, open) in openControls.sorted(by: { $0.key.uuidString < $1.key.uuidString }) where routingIDs?.contains(id) ?? true {
            openControls[id] = nil
            if serving[open.receipt] != nil { continue }
            released.append(Self.controlEvent(open.receipt, routingID: id, value: open.rest))
            if Self.resetValue(open.receipt.target) == open.rest { sentControls[open.receipt] = nil }
        }
        return released
    }

    /// Source-local control reset at the destination each control was really
    /// sent to: sustain and modulation to 0, pitch bend to its centre, pressure
    /// to 0. Other controls keep their last value. Only this source's receipts.
    private mutating func controlResets(routingIDs: Set<UUID>?, except serving: [ControlReceipt: UUID] = [:]) -> [MusicEvent] {
        var released: [MusicEvent] = []
        for (receipt, id) in sentControls.sorted(by: { "\($0.key)" < "\($1.key)" }) where routingIDs?.contains(id) ?? true {
            if let heir = serving[receipt] { sentControls[receipt] = heir; continue }
            sentControls[receipt] = nil
            guard let reset = Self.resetValue(receipt.target) else { continue }
            released.append(Self.controlEvent(receipt, routingID: id, value: reset))
        }
        return released
    }

    static func resetValue(_ target: SpatialRoutingTarget) -> Double? {
        switch target {
        case .midiCC(_, 64), .audioUnitCC(_, 64, _), .midiCC(_, 1), .audioUnitCC(_, 1, _): return 0
        case .midiPitchBend, .audioUnitPitchBend: return 8192.0 / 16383
        case .midiChannelPressure, .audioUnitChannelPressure: return 0
        default: return nil
        }
    }

    static func controlEvent(_ receipt: ControlReceipt, routingID: UUID, value: Double) -> MusicEvent {
        receipt.target.destination == .midi
            ? .midiValue(destination: receipt.destination, target: receipt.target, value: value)
            : .scalar(routingID: routingID, target: receipt.target, value: value)
    }

    public static func inactive(_ program: SpatialValueProgram) -> SpatialEvaluatedValue {
        switch program {
        case let .singleNote(_, _, transition), let .chord(_, _, transition),
             let .scale(_, _, _, _, _, _, transition), let .randomScale(_, _, _, _, _, transition):
            return .notes([], transition: transition)
        case .constant, .continuous, .programChange: return .inactive
        }
    }

    func events(_ commands: [SpatialOutputCommand]) -> [MusicEvent] {
        commands.compactMap { command in
            switch command {
            case let .noteOn(destination, channel, note): return .noteOn(destination: destination, channel: channel, note: note)
            case let .noteOff(destination, channel, note): return .noteOff(destination: destination, channel: channel, note: note)
            case let .scalar(id, target, value):
                let clamped = min(max(value, 0), 1)
                if target.destination == .midi {
                    return .midiValue(destination: destinations[id] ?? .midi, target: target, value: clamped)
                }
                return .scalar(routingID: id, target: target, value: clamped)
            case let .boolean(id, target, value):
                if target.destination == .midi {
                    return .midiValue(destination: destinations[id] ?? .midi, target: target, value: value ? 1 : 0)
                }
                return .boolean(routingID: id, target: target, value: value)
            case let .allNotesOff(destination, channel): return .allNotesOff(destination: destination, channel: channel)
            case .scheduleOff: return nil
            }
        }
    }
}
