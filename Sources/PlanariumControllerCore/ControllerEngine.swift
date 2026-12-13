import Foundation
import PlanariumMusicCore

/// The activation identity a controller gives one played element or sector.
/// A value change (stick travel, trigger pressure) keeps the identity; only a
/// new press, entry or sector change is a new musical entry.
public struct ControllerActivation: LedgerCell, Comparable {
    public let element: ControllerElement
    public let zone: UInt16
    public init(element: ControllerElement, zone: UInt16) { self.element = element; self.zone = zone }
    /// Controller elements are discrete: a Hold owner is never continued by a
    /// neighbouring element, a held chord survives until the next entry.
    public func continuesContact(from previous: ControllerActivation) -> Bool { false }
    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.element == rhs.element ? lhs.zone < rhs.zone : lhs.element < rhs.element
    }
}

public typealias ControllerRoutingEvaluation = RoutingEvaluation<ControllerActivation>

/// One raster of fields: a positional element divided into `count` sectors.
public struct FieldRaster: Hashable, Sendable {
    public let element: ControllerElement
    public let count: Int
    public init(element: ControllerElement, count: Int) { self.element = element; self.count = count }
}

/// Where a raster's position lies after hysteresis: sector and distance section.
public struct FieldPosition: Equatable, Sendable {
    public let sector: Int
    public let section: Int
    public let lower: Double
    public let upper: Double
    /// The section borders this position was measured against: a raster whose
    /// borders changed (a field added, moved, removed, another scene) starts
    /// afresh instead of reading an old section number against new borders.
    public let bounds: [Double]
}

/// The pure playing engine of one controller source. It owns this source's
/// note ledger only; the scanner keeps its own. Output destinations are data.
public struct ControllerEngine: Sendable {
    public private(set) var layout: CompiledControllerLayout?
    public private(set) var session: UUID?
    public private(set) var lastSequence: UInt64 = 0
    /// Measured state of the device; the on-screen simulation is merged on top.
    public private(set) var measured: ControllerState = .neutral
    public private(set) var simulated: ControllerState = .neutral
    /// Whether the last device report / simulation held the jolt (format 17).
    /// The jolt is an impulse like a MIDI on-only switch: it is open for the one
    /// evaluation of the report in which it newly appears and closed again at
    /// once, so a fixed value fires exactly once and returns, a toggle flips
    /// once, and later reports while the sensor still reads high fire nothing.
    private var shakeReported = false
    private var shakeSimulated = false
    /// Elements whose gate is open after hysteresis.
    public private(set) var activeElements: Set<ControllerElement> = []
    /// Current sector per positional element (after hysteresis), for display and sector assignments.
    public private(set) var sectors: [ControllerElement: (index: Int, count: Int)] = [:]
    /// Fields by angle and distance (format 15): per raster (element, sector
    /// count) the one sector and distance section after hysteresis, with that
    /// section's bounds. A disjoint raster has exactly one open field.
    public private(set) var fields: [FieldRaster: FieldPosition] = [:]
    private var scaleIndex: [UUID: Int] = [:]
    /// The chord variation each target chord layer (by layer id) sounds in now
    /// (VARIATION V2); absent = its stored base form. Running state only.
    private var appliedVariation: [UUID: ChordVariation] = [:]
    private var entryCounter: [UUID: UInt64] = [:]
    /// Trigger layers (by routing id) whose own threshold gate is closed/open
    /// after hysteresis, and whose whole hit rule (threshold and travel zone) is open.
    private var triggerContact: Set<UUID> = []
    /// Drawn areas (format 17) open by routing id, each with the element and
    /// shape it was measured against: a changed shape or another element starts
    /// afresh, without the old margin; every release empties it (Codex R3 A).
    private struct RegionContact: Equatable { let element: ControllerElement; let points: [ControllerPoint] }
    private var regionGates: [UUID: RegionContact] = [:]
    private var layerGates: Set<UUID> = []
    /// Routings open in the previous evaluation: a fresh entry is open now and not then.
    private var lastOpen: Set<UUID> = []
    /// Ledger, blocks, control receipts, program/scene requests and
    /// arpeggiator owners: the rules shared with every non-scanner source.
    private var core = SourcePlayCore<ControllerActivation>()
    /// Arpeggiator settings this source plays (rate, octaves, gate …) while
    /// their element is open; released, the editor's setting applies again.
    /// Two assignments on one setting: the upper one in the layout wins, and
    /// when it is released the next open one takes over (owner rule 18.11.).
    public var arpeggiatorValues: [SpatialRoutingTarget: Double] { core.arpeggiatorValues }
    /// The next device report is the first of a connection (or after an
    /// overload): what it holds is a baseline, not a press.
    private var awaitsFirstReport = false
    /// Touch gestures of the measured fingers, fed only with fresh touch samples.
    private var gestures = TouchGestureTracker()
    /// The same for the on-screen controller after an overload.
    private var awaitsFirstSimulation = false

    public init() {}

    public private(set) var deviceName: String?
    public private(set) var deviceFamily: ControllerFamily?
    public var isConnected: Bool { session != nil }
    /// The measured state with its derived touch gestures; the simulation on top
    /// (it sets gestures directly and never feeds the tracker).
    public var state: ControllerState { measuredWithGestures.merging(simulated) }
    private var measuredWithGestures: ControllerState {
        let derived = gestures.values, swipes = gestures.pressed
        guard !derived.isEmpty || !swipes.isEmpty else { return measured }
        return ControllerState(pressed: measured.pressed.union(swipes),
                               values: measured.values.merging(derived) { a, _ in a },
                               positions: measured.positions)
    }
    /// The earliest scheduled note-off of this source.
    public var nextDeadline: Double? { core.nextDeadline }
    /// Output channels whose controls (sustain, pitch bend …) this source owns.
    /// Another source's loss must not reset them.
    public var ownedControlChannels: [(destination: SpatialOutputDestination, channel: UInt8)] {
        guard let layout else { return [] }
        return layout.playable.compactMap { assignment in
            guard OutputOwnership.outputClass(of: assignment.routing.target) == .controls,
                  let channel = assignment.routing.target.midiChannel,
                  let destination = Self.destination(of: assignment, layout: layout) else { return nil }
            return (destination, channel)
        }
    }
    /// Audio Unit strips whose notes this source owns (their arpeggios belong to it).
    public var ownedNoteStrips: Set<UUID> {
        Set(layout?.ownedTargets[.notes]?.compactMap { key -> UUID? in
            if case .audioUnit(let strip) = key { return strip }
            return nil
        } ?? [])
    }
    public var soundingNoteCount: Int { core.soundingNoteCount }
    /// The pad's vibration strength now (BEWEGUNG G3), 0 = still.
    public var hapticLevel: Double { core.hapticLevel }
    public var soundingEvents: [MusicEvent] { core.soundingEvents }
    /// Assignment ids whose element is currently played (for the colored display).
    public var playingAssignmentIDs: Set<UUID> {
        guard let layout else { return [] }
        return Set(layout.playable.filter { isGateOpen($0) && !core.isBlocked($0.routing.id) }.map(\.id))
    }
    /// The motion inputs the effective plan (mute, solo and scene applied)
    /// plays: the controller source switches its motion sensors on only then.
    public var motionDemand: ControllerMotionDemand {
        guard let playable = layout?.playable else { return .none }
        return ControllerMotionDemand(tilt: playable.contains { $0.element == .tilt },
                                      shake: playable.contains { $0.element == .shake })
    }
    /// The color of the first played assignment in layout order (the light
    /// bar); a held layer kept silent (exchange group, block) does not count.
    public var playingColor: SpatialLayerColor? {
        layout?.playable.first { isGateOpen($0) && !core.isBlocked($0.routing.id) }?.color
    }

    // MARK: Inputs

    /// A new layout keeps the notes and controls of unchanged assignments
    /// (compared by what they play: name, colour and lock never release). A
    /// removed, changed or newly refused assignment is released at its OLD
    /// target first (notes, holds, toggles, sustain/bend/pressure); only then
    /// the new layout applies. A new or changed assignment whose element is
    /// already held stays silent until released: installing never strikes.
    public mutating func install(_ next: CompiledControllerLayout?, at time: Double) -> [MusicEvent] {
        // The document's mute bits are the authored base, never a scene's
        // mirror: a bit that changed between two installs is the user's own
        // mute/unmute (or its undo) and edits the running scene membership too.
        // An empty pad (nil plan) keeps the running scene: its layers may come back.
        var members = sceneMembers
        if var running = members {
            let before = Dictionary(layout?.layout.layers.map { ($0.id, $0.isActive) } ?? [], uniquingKeysWith: { a, _ in a })
            let previous = running
            let nextLayers = next?.layout.layers ?? []
            let kept = Set(nextLayers.map(\.id))
            // A layer that leaves remembers its membership in this scene, so
            // undoing its deletion brings it back as it played.
            for id in before.keys where !kept.contains(id) { departed[id] = previous.contains(id) }
            for layer in nextLayers {
                // A layer new to this document plays as its origin plays (split,
                // duplicate), as it played before it left (undo of a delete) in
                // this scene, or else as authored.
                guard let was = before[layer.id] else {
                    let plays = next?.origins[layer.id].map { previous.contains($0) } ?? departed[layer.id] ?? layer.isActive
                    if plays { running.insert(layer.id) }
                    departed[layer.id] = nil
                    continue
                }
                guard was != layer.isActive else { continue }
                if layer.isActive { running.insert(layer.id) } else { running.remove(layer.id) }
            }
            members = running.intersection(kept)
        }
        sceneMembers = members
        return installPlaying(next.map { $0.playing(scene: members) }, at: time)
    }

    /// A scene's pad layers (Q, in the scene switch's own step): exactly these
    /// play from now on; nil (a scene without a pad part) changes nothing.
    public mutating func selectScene(_ next: Set<UUID>?, at time: Double) -> [MusicEvent] {
        // Any scene recall ends the old context, also one without a pad part:
        // memberships of deleted layers belonged to the old scene.
        departed = [:]
        guard let next else { return [] }
        return playScene(next, at: time)
    }
    private mutating func playScene(_ next: Set<UUID>, at time: Double) -> [MusicEvent] {
        sceneMembers = next
        guard let current = layout else { return [] }
        return installPlaying(current.playing(scene: next), at: time)
    }
    /// One layer muted or unmuted inside the running scene (no-op without one).
    public mutating func setSceneActivity(_ id: UUID, active: Bool, at time: Double) -> [MusicEvent] {
        guard var running = sceneMembers, let current = layout,
              let layer = current.layout.layers.first(where: { $0.id == id }) else { return [] }
        // Only a layer with a claim can be woken: no silent ownership.
        if active && !(layer.isActive || current.sceneMembers.contains(id)) { return [] }
        if active { running.insert(id) } else { running.remove(id) }
        return playScene(running, at: time)
    }
    /// A new preset session starts from its document's mute state.
    public mutating func resetScene() { sceneMembers = nil; departed = [:] }
    /// Running-scene membership of layers deleted in this scene (Q only).
    private var departed: [UUID: Bool] = [:]
    /// The running scene's pad layers, nil = the document's mute state.
    public private(set) var sceneMembers: Set<UUID>?

    private mutating func installPlaying(_ next: CompiledControllerLayout?, at time: Double) -> [MusicEvent] {
        let old = layout
        func resolved(_ compiled: CompiledControllerLayout?) -> [UUID: (ControllerLayer, SpatialOutputDestination?, Double?)] {
            guard let compiled else { return [:] }
            return Dictionary(compiled.playable.map { ($0.routing.id, ($0, Self.destination(of: $0, layout: compiled),
                                                                       Self.gateThreshold(of: $0, in: compiled.layout))) }, uniquingKeysWith: { a, _ in a })
        }
        let before = resolved(old), after = resolved(next)
        // A trigger's resolved threshold counts (an inherited one changes with the
        // document's); buttons, sticks and touch have none.
        let kept = Set(before.keys.filter { id in
            after[id].map { $0.0.playsLike(before[id]!.0) && $0.1 == before[id]!.1 && $0.2 == before[id]!.2 } ?? false
        })
        layerGates.formIntersection(kept); triggerContact.formIntersection(kept); lastOpen.formIntersection(kept)
        let events = core.install(destinations: after.mapValues(\.1), kept: kept)
        layout = next
        scaleIndex = scaleIndex.filter { kept.contains($0.key) }
        let present = Set(next?.layout.layers.map(\.id) ?? [])
        appliedVariation = appliedVariation.filter { present.contains($0.key) }
        if let next {
            updateGates(next.layout)
            core.block(Set(next.playable.filter { !kept.contains($0.routing.id) && isGateOpen($0) }.map(\.routing.id)))
        }
        return events + evaluate(at: time)
    }

    /// An Audio Unit strip is released (or the audio configuration changed for
    /// all strips): this source's notes and controls there end, its held
    /// elements stay silent until released (no replay of old ownership).
    /// MIDI notes are untouched.
    public mutating func releaseAudio(stripID: UUID?) -> [MusicEvent] {
        guard let layout else { return core.releaseAudio(stripID: stripID, openRoutings: []) }
        let open = layout.playable.filter { isGateOpen($0) }.map {
            (routingID: $0.routing.id, target: $0.routing.target, destination: Self.destination(of: $0, layout: layout))
        }
        return core.releaseAudio(stripID: stripID, openRoutings: open)
    }

    /// The scene switches of real presses, for the play queue; each once.
    public mutating func takeSceneRequests() -> [SpatialSceneSwitchAction] { core.takeSceneRequests() }
    public mutating func takeTapRequests() -> [Double] { core.takeTapRequests() }

    /// The runtime refused reports (input backlog): this source releases
    /// everything, and what is held stays silent until released, as after
    /// Panic. A refused press is lost; nothing keeps sounding from it.
    /// Reports were refused, so a press may hide in the refused part: the next
    /// device report and the next simulation state are baselines again.
    public mutating func overload() -> [MusicEvent] {
        let released = panic()
        awaitsFirstReport = true; awaitsFirstSimulation = true
        return released
    }

    /// Everything open in the current state stays silent until released.
    private mutating func blockHeld() {
        guard let layout else { return }
        updateGates(layout.layout)
        core.block(Set(layout.playable.filter { isGateOpen($0) }.map(\.routing.id)))
    }

    public mutating func apply(_ event: ControllerInputEvent) -> [MusicEvent] {
        switch event {
        case let .connected(id, name, family):
            // A new connection starts neutral: what is already held in its
            // first report does not fire until it is released and pressed again.
            let released = release(resetControls: true)
            session = id; lastSequence = 0; measured = .neutral; deviceName = name; deviceFamily = family; shakeReported = false
            gestures = TouchGestureTracker()
            awaitsFirstReport = true
            return released
        case let .state(id, sequence, time, value):
            guard id == session, sequence > lastSequence else { return [] }
            lastSequence = sequence
            let fingers = (value.position(.touchpad), value.position(.touchpadSecond))
            let fresh = awaitsFirstReport || fingers.0 != measured.position(.touchpad) || fingers.1 != measured.position(.touchpadSecond)
            var value = value
            let jolted = value.pressed.remove(.shake) != nil
            let edge = jolted && !shakeReported && !awaitsFirstReport
            shakeReported = jolted
            measured = value
            // Only a new touch sample moves the gestures, at its report time; a
            // button report never invents a swipe distance or speed.
            if fresh { gestures.update(primary: fingers.0, secondary: fingers.1, time: time) }
            if awaitsFirstReport { awaitsFirstReport = false; gestures.suppressUntilLift(); blockHeld() }
            return edge ? impulse(at: time, \.measured.pressed) : evaluate(at: time)
        case let .disconnected(id):
            guard id == session else { return [] }
            session = nil; measured = .neutral; deviceName = nil; deviceFamily = nil; shakeReported = false
            gestures = TouchGestureTracker()
            return release(resetControls: true)
        }
    }

    /// The on-screen controller (mouse) plays through the same path.
    public mutating func simulate(_ value: ControllerState, at time: Double) -> [MusicEvent] {
        var value = value
        let held = value.pressed.remove(.shake) != nil
        let edge = held && !shakeSimulated && !awaitsFirstSimulation
        shakeSimulated = held
        simulated = value
        if awaitsFirstSimulation { awaitsFirstSimulation = false; blockHeld() }
        return edge ? impulse(at: time, \.simulated.pressed) : evaluate(at: time)
    }

    /// One jolt: open for one evaluation, then closed in the same step.
    private mutating func impulse(at time: Double, _ pressed: WritableKeyPath<ControllerEngine, Set<ControllerElement>>) -> [MusicEvent] {
        self[keyPath: pressed].insert(.shake)
        let opened = evaluate(at: time)
        self[keyPath: pressed].remove(.shake)
        return opened + evaluate(at: time)
    }

    /// Time passes without a report: scheduled offs become due.
    public mutating func advance(to time: Double) -> [MusicEvent] { core.advance(to: time) }

    /// Panic: everything this source sounds ends; held elements stay silent
    /// until they are released.
    public mutating func panic() -> [MusicEvent] {
        let held = Set(layout?.playable.filter { isGateOpen($0) }.map(\.routing.id) ?? [])
        let released = release(resetControls: true)
        core.block(held)
        // Touch gestures stay silent until their fingers are lifted (not merely
        // until a value falls back): Panic and overload bind to the contact.
        gestures.suppressUntilLift()
        return released
    }

    /// Stop or preset change: release without blocking.
    public mutating func stop() -> [MusicEvent] { release(resetControls: true) }

    // MARK: Evaluation

    private mutating func evaluate(at time: Double) -> [MusicEvent] {
        guard let layout else { return core.releaseAll(resetControls: false) + core.advance(to: time) }
        updateGates(layout.layout)
        // Exchange groups: only a fresh, playable entry claims its group; of
        // fresh entries in one report the upper member wins. The other members
        // end what they sound and, still held, stay silent until released.
        let openNow = Set(layout.playable.filter { isGateOpen($0) }.map(\.routing.id))
        let fresh = openNow.subtracting(lastOpen)
        lastOpen = openNow
        var winners: [Int: UUID] = [:]
        for layer in layout.playable {
            guard let group = layer.exchangeGroup, winners[group] == nil, fresh.contains(layer.routing.id),
                  !core.isBlocked(layer.routing.id) else { continue }
            winners[group] = layer.routing.id
        }
        var leading: [MusicEvent] = []
        if !winners.isEmpty {
            let losers = Set(layout.playable.compactMap { layer -> UUID? in
                guard let group = layer.exchangeGroup, let winner = winners[group], winner != layer.routing.id else { return nil }
                return layer.routing.id
            })
            leading = core.release(routingIDs: losers, blocking: losers.intersection(openNow))
        }
        // Chord variations, one lifetime decision with this report: a chord
        // struck now starts in the new form; every other one is evaluated in
        // the form it sounds in, so an ending owner only ends and a Hold
        // replaced now is only released. Only what still sounds afterwards is
        // reshaped (shared tones stay, no new entry, no intermediate notes).
        let variations = activeVariations(in: layout)
        var reshaped: [ControllerLayer] = []
        for target in layout.layout.layers where appliedVariation[target.id] != variations[target.id] {
            if fresh.contains(target.routing.id) { appliedVariation[target.id] = variations[target.id] } else { reshaped.append(target) }
        }
        var items: [SourcePlayItem<ControllerActivation>] = []
        for assignment in layout.playable {
            if case .chordVariation = assignment.routing.target { continue }
            let open = isGateOpen(assignment)
            let silent = core.gate(assignment.routing.id, open: open)
            let value = silent ? SourcePlayCore<ControllerActivation>.inactive(assignment.routing.program) : self.value(of: assignment, open: open)
            items.append(.init(routing: assignment.routing, open: open, value: value, cell: activation(of: assignment),
                               rest: restValue(of: assignment)))
        }
        var events = leading + core.evaluate(items, at: time)
        for target in reshaped {
            appliedVariation[target.id] = variations[target.id]
            guard case let .chord(notes, _, _) = target.routing.program else { continue }
            let shaped = Self.effectiveNotes(notes, of: target, variation: variations[target.id])
            events += core.reshape(routingID: target.routing.id, to: Set(shaped.map { UInt8(clamping: min(max($0, 0), 127)) }))
        }
        return events
    }

    /// The variation each target plays now: of the open, unblocked variation
    /// layers the upper one wins per target. A gesture kept silent (installed
    /// while held, after Panic) acts only after it was released.
    private mutating func activeVariations(in layout: CompiledControllerLayout) -> [UUID: ChordVariation] {
        var result: [UUID: ChordVariation] = [:]
        for layer in layout.playable {
            guard case let .chordVariation(kind, targets) = layer.routing.target else { continue }
            let open = isGateOpen(layer)
            guard !core.gate(layer.routing.id, open: open), open else { continue }
            for target in targets where result[target] == nil { result[target] = kind }
        }
        return result
    }
    /// A chord's pitches in a variation, always from its stored base form; the
    /// compiled layout guarantees the variation is defined there.
    static func effectiveNotes(_ base: [Int], of layer: ControllerLayer, variation: ChordVariation?) -> [Int] {
        guard let variation, let context = layer.chordContext, let shaped = try? variation.applied(to: base, context: context) else { return base }
        return shaped
    }

    /// A trigger layer's threshold: its own, else the document's.
    static func threshold(of layer: ControllerLayer, in document: ControllerDocument) -> Double {
        layer.triggerThreshold ?? document.triggerThreshold
    }
    /// The threshold that decides this layer's gate: only a trigger has one.
    static func gateThreshold(of layer: ControllerLayer, in document: ControllerDocument) -> Double? {
        layer.element.kind == .trigger ? threshold(of: layer, in: document) : nil
    }

    private mutating func updateGates(_ feel: ControllerDocument) {
        let current = state
        var next: Set<ControllerElement> = []
        for element in ControllerElement.allCases {
            let wasOpen = activeElements.contains(element)
            switch element.kind {
            case .button:
                if current.pressed.contains(element) { next.insert(element) }
            case .trigger:
                let value = current.value(element)
                if value >= feel.triggerThreshold || (wasOpen && value >= feel.triggerThreshold / 2) { next.insert(element) }
            case .stick, .surface:
                guard let point = current.position(element) else { sectors[element] = nil; continue }
                let radius = element.kind == .surface ? 0 : (wasOpen ? feel.exitRadius : feel.enterRadius)
                if point.magnitude >= radius && (element.kind == .surface || point.magnitude > 0) { next.insert(element) }
                else { sectors[element] = nil }
            }
        }
        activeElements = next
        // Trigger layers gate on their own: the resolved threshold with the
        // usual half-threshold release, and a travel zone with a border margin
        // min(threshold/2, width/4); at the margin itself the zone stays open.
        var contacts = Set<UUID>(), gates = Set<UUID>()
        for layer in layout?.playable ?? [] where layer.element.kind == .trigger {
            let id = layer.routing.id, value = current.value(layer.element)
            let threshold = Self.threshold(of: layer, in: feel)
            guard value >= threshold || (triggerContact.contains(id) && value >= threshold / 2) else { continue }
            contacts.insert(id)
            switch layer.zone {
            case let .travel(lower, upper):
                let margin = min(threshold / 2, (upper - lower) / 4)
                let inside = layerGates.contains(id)
                    ? value >= lower - margin && value <= upper + margin
                    : value >= lower && (value < upper || (upper >= 1 && value <= 1))
                if inside { gates.insert(id) }
            case .whole, .sector, .segment, .region:
                gates.insert(id)
            }
        }
        triggerContact = contacts; layerGates = gates
        // Sector after hysteresis for every sector count in use on an element.
        var counts: [ControllerElement: Set<Int>] = [:]
        for assignment in layout?.playable ?? [] {
            if case let .sector(_, count) = assignment.zone { counts[assignment.element, default: []].insert(count) }
        }
        for (element, set) in counts {
            guard next.contains(element), let point = current.position(element), let count = set.max() else { sectors[element] = nil; continue }
            sectors[element] = (Self.sector(of: point.bearingDegrees, count: count, previous: sectors[element].flatMap { $0.count == count ? $0.index : nil },
                                            hysteresis: feel.sectorHysteresisDegrees), count)
        }
        // Fields: one sector and one distance section per raster, each with its
        // own hysteresis; the section bounds are every field border of the raster
        // plus 0 and 1, so an uncovered gap is a section of its own.
        var marks: [FieldRaster: Set<Int>] = [:]
        for layer in layout?.playable ?? [] {
            if case let .segment(_, count, inner, outer) = layer.zone {
                marks[.init(element: layer.element, count: count), default: [0, 1_000]]
                    .formUnion([ControllerZone.thousandths(inner), ControllerZone.thousandths(outer)])
            }
        }
        var nextFields: [FieldRaster: FieldPosition] = [:]
        for (raster, set) in marks {
            guard next.contains(raster.element), let point = current.position(raster.element) else { continue }
            let bounds = set.sorted().map { Double($0) / 1_000 }
            // Codex S2 B: the kept section only means the same distance under the same borders.
            let previous = fields[raster].flatMap { $0.bounds == bounds ? $0 : nil }
            let width = 360 / Double(raster.count)
            let sector = raster.count == 1 ? 0 : Self.sector(of: point.bearingDegrees, count: raster.count, previous: previous?.sector,
                                                             hysteresis: max(0, min(feel.sectorHysteresisDegrees, width / 2 - 0.5)))
            let section = Self.section(of: point.magnitude, bounds: bounds, previous: previous?.section)
            nextFields[raster] = .init(sector: sector, section: section, lower: bounds[section], upper: bounds[section + 1], bounds: bounds)
        }
        fields = nextFields
        // Drawn areas: entry from the real position inside (edge included),
        // exit only past the margin from the nearest real edge; contact loss
        // and the dead centre close them (the element gate above).
        var nextRegions: [UUID: RegionContact] = [:]
        for layer in layout?.playable ?? [] {
            guard case let .region(points) = layer.zone, next.contains(layer.element),
                  let point = current.position(layer.element) else { continue }
            let id = layer.routing.id, q = ControllerZone.regionPoint(point), plane = ControllerZone.plane(points)
            let contact = RegionContact(element: layer.element, points: points)
            let held = regionGates[id] == contact
            if PlanarPolygon.contains(q, plane) || (held && PlanarPolygon.boundaryDistance(q, plane) <= ControllerZone.regionMargin(points)) {
                nextRegions[id] = contact
            }
        }
        regionGates = nextRegions
    }

    /// The distance section `r` lies in: `bounds` are ascending from 0 to 1,
    /// lower bound inclusive, 1 inclusive. The previous section is kept until `r`
    /// is past its border by min(0.03, a quarter of the section and of the
    /// neighbour on that side) (Codex 22.11.2026).
    static func section(of distance: Double, bounds: [Double], previous: Int?) -> Int {
        let r = min(max(distance, 0), 1), sections = bounds.count - 1
        let raw = min(bounds.lastIndex { $0 <= r } ?? 0, sections - 1)
        guard let previous, previous < sections, previous != raw else { return raw }
        let width = bounds[previous + 1] - bounds[previous]
        let below = previous > 0 ? bounds[previous] - bounds[previous - 1] : .infinity
        let above = previous + 2 <= sections ? bounds[previous + 2] - bounds[previous + 1] : .infinity
        let low = min(0.03, width / 4, below / 4), high = min(0.03, width / 4, above / 4)
        return r >= bounds[previous] - low && r < bounds[previous + 1] + high ? previous : raw
    }

    private func isGateOpen(_ assignment: ControllerLayer) -> Bool {
        if assignment.element.kind == .trigger { return layerGates.contains(assignment.routing.id) }
        guard activeElements.contains(assignment.element) else { return false }
        switch assignment.zone {
        case .whole: return true
        case .travel: return false
        case let .segment(index, count, inner, outer):
            // Open when its raster's field lies in this sector and inside its band.
            guard let field = fields[.init(element: assignment.element, count: count)], field.sector == index else { return false }
            return inner <= field.lower + 1e-9 && outer >= field.upper - 1e-9
        case let .sector(index, count):
            guard let current = sectors[assignment.element] else { return false }
            if current.count == count { return current.index == index }
            // A coarser division of the same element: derive from the bearing.
            guard let point = state.position(assignment.element) else { return false }
            return Self.sector(of: point.bearingDegrees, count: count, previous: nil, hysteresis: 0) == index
        case let .region(points):
            return regionGates[assignment.routing.id] == RegionContact(element: assignment.element, points: points)
        }
    }

    private func activation(of assignment: ControllerLayer) -> ControllerActivation {
        switch assignment.zone {
        case .whole: return .init(element: assignment.element, zone: 0)
        case let .sector(index, _): return .init(element: assignment.element, zone: UInt16(index + 1))
        // Stable per (layer, zone): its lower bound in thousandths, never the travel now.
        case let .travel(lower, _): return .init(element: assignment.element, zone: UInt16(1_000 + Int((lower * 1_000).rounded())))
        // A field: its sector and its inner distance in whole thousandths (exact by validation).
        case let .segment(index, _, inner, _): return .init(element: assignment.element, zone: UInt16(30_000 + index * 1_001 + ControllerZone.thousandths(inner)))
        // A drawn area: one stable identity per layer (its routing tells the
        // areas apart), never derived from the position now.
        case .region: return .init(element: assignment.element, zone: 64_000)
        }
    }

    private mutating func value(of assignment: ControllerLayer, open: Bool) -> SpatialEvaluatedValue {
        let program = assignment.routing.program
        let id = assignment.routing.id
        guard open else {
            scaleIndex[id] = nil
            return Self.inactive(program)
        }
        switch program {
        case .programChange: return .inactive
        case .constant(let value): return .scalar(value)
        case let .singleNote(note, velocity, transition):
            return .notes([.init(number: UInt8(clamping: min(max(note, 0), 127)), velocity: velocity)], transition: transition)
        case let .chord(base, velocity, transition):
            let notes = Self.effectiveNotes(base, of: assignment, variation: appliedVariation[assignment.id])
            return .notes(Set(notes.map { SpatialPlayedNote(number: UInt8(clamping: min(max($0, 0), 127)), velocity: velocity) }), transition: transition)
        case let .continuous(minimum, maximum, degrees, curve, span):
            let fraction = continuousFraction(assignment, programDegrees: degrees, span: span)
            return .scalar(minimum + (maximum - minimum) * Self.shaped(fraction, curve))
        case let .scale(root, low, high, scale, degrees, ascending, transition):
            let notes = Self.allowedNotes(root: root, low: low, high: high, scale: scale)
            guard !notes.isEmpty else { return .notes([], transition: transition) }
            let index = scaleNoteIndex(assignment, count: notes.count, startBearing: SurfaceBearing.fromProgram(degrees), ascending: ascending)
            return .notes([.init(number: UInt8(clamping: notes[index]), velocity: Self.velocity(assignment, state: state))], transition: transition)
        case let .randomScale(root, low, high, scale, seed, transition):
            let notes = Self.allowedNotes(root: root, low: low, high: high, scale: scale)
            guard !notes.isEmpty else { return .notes([], transition: transition) }
            if scaleIndex[id] == nil {
                entryCounter[id, default: 0] &+= 1
                scaleIndex[id] = Int(Self.mix(seed ^ entryCounter[id]!) % UInt64(notes.count))
            }
            return .notes([.init(number: UInt8(clamping: notes[scaleIndex[id]!]), velocity: Self.velocity(assignment, state: state))], transition: transition)
        }
    }

    /// 0…1 for a continuous control: a trigger's travel, a stick's or touch
    /// position projected on the program axis, 1 for a pressed button.
    private func continuousFraction(_ assignment: ControllerLayer, programDegrees: Double, span: SpatialValueSpan?) -> Double {
        switch assignment.element.kind {
        case .button: return 1
        case .trigger: return travelFraction(assignment)
        case .stick, .surface:
            guard let point = state.position(assignment.element) else { return Self.restFraction(span) }
            return Self.sweepFraction(point, degrees: programDegrees, span: span)
        }
    }

    /// 0…1 of a stick or touch position (STICKFLÄCHE S1b), one rule for play and
    /// rest: p = x·cos θ + y·sin θ; the full axis (nil) maps −1…1, the half axis
    /// 0…1 from the centre, radial the distance from the centre.
    public static func sweepFraction(_ point: ControllerPoint, degrees: Double, span: SpatialValueSpan?) -> Double {
        let radians = degrees * .pi / 180
        let projection = point.x * cos(radians) + point.y * sin(radians)
        switch span {
        case nil: return min(max((projection + 1) / 2, 0), 1)
        case .halfAxis?: return min(max(projection, 0), 1)
        case .radial?: return min(max(point.magnitude, 0), 1)
        }
    }

    /// Where a positional sweep rests: the middle of the full axis, the first
    /// endpoint of a half-axis or radial sweep.
    static func restFraction(_ span: SpatialValueSpan?) -> Double { span == nil ? 0.5 : 0 }

    /// The response curve, shared by the played and the rest value.
    static func shaped(_ fraction: Double, _ curve: SpatialValueCurve) -> Double {
        switch curve {
        case .linear: return fraction
        case .easeIn: return fraction * fraction
        case .easeOut: return 1 - pow(1 - fraction, 2)
        }
    }

    /// Scale notes around a stick (clockwise from the start bearing), along a
    /// trigger's travel, or the lowest note for a button. The note changes only
    /// after the position moved clearly into the neighbouring step.
    private mutating func scaleNoteIndex(_ assignment: ControllerLayer, count: Int, startBearing: Double, ascending: Bool) -> Int {
        let id = assignment.routing.id
        let fraction: Double
        switch assignment.element.kind {
        case .button: fraction = 0
        case .trigger: fraction = travelFraction(assignment)
        case .stick, .surface:
            guard let point = state.position(assignment.element) else { fraction = 0; break }
            let relative = (point.bearingDegrees - startBearing + 720).truncatingRemainder(dividingBy: 360)
            fraction = relative / 360
        }
        let adjusted = ascending ? fraction : 1 - fraction
        let raw = min(Int((adjusted * Double(count)).rounded(.down)), count - 1)
        if let previous = scaleIndex[id], previous != raw {
            // Hysteresis: stay unless the position is a quarter step beyond the border.
            let position = adjusted * Double(count)
            let lower = Double(previous) - 0.25, upper = Double(previous + 1) + 0.25
            if position >= lower && position <= upper { return previous }
        }
        scaleIndex[id] = raw
        return raw
    }

    /// A trigger's travel, spread over its travel zone (clamped, also inside
    /// the border margin); the whole trigger keeps its plain travel.
    private func travelFraction(_ assignment: ControllerLayer) -> Double {
        let value = state.value(assignment.element)
        guard case let .travel(lower, upper) = assignment.zone else { return value }
        return min(max((value - lower) / (upper - lower), 0), 1)
    }

    private mutating func release(resetControls: Bool) -> [MusicEvent] {
        activeElements.removeAll(); sectors.removeAll(); fields.removeAll(); scaleIndex.removeAll()
        triggerContact.removeAll(); layerGates.removeAll(); lastOpen.removeAll(); regionGates.removeAll()
        simulated = .neutral; appliedVariation.removeAll()
        return core.releaseAll(resetControls: resetControls)
    }

    /// The value a control returns to when its element is let go: a switched
    /// control (constant) to 0, a continuous one to its value at rest
    /// (trigger up, stick or touch centred, button up).
    private func restValue(of assignment: ControllerLayer) -> Double {
        switch assignment.routing.program {
        case let .continuous(minimum, maximum, _, curve, span):
            let fraction: Double = assignment.element.isPositional ? Self.restFraction(span) : 0
            return min(max(minimum + (maximum - minimum) * Self.shaped(fraction, curve), 0), 1)
        default: return 0
        }
    }

    // MARK: Helpers

    static func inactive(_ program: SpatialValueProgram) -> SpatialEvaluatedValue { SourcePlayCore<ControllerActivation>.inactive(program) }

    /// A trigger played as a note uses its travel at entry as velocity; other
    /// elements play the fixed velocity 100. No pressure is invented.
    static func velocity(_ assignment: ControllerLayer, state: ControllerState) -> UInt8 {
        guard assignment.element.kind == .trigger else { return 100 }
        return UInt8(clamping: max(1, Int((state.value(assignment.element) * 127).rounded())))
    }

    static func allowedNotes(root: Int, low: Int, high: Int, scale: SpatialScale) -> [Int] {
        let lower = min(max(min(low, high), 0), 127), upper = min(max(max(low, high), 0), 127)
        let classes = Set(scale.semitoneOffsets.map { (($0 + root) % 12 + 12) % 12 })
        return Array(lower...upper).filter { classes.contains(($0 % 12 + 12) % 12) }
    }

    static func sector(of bearing: Double, count: Int, previous: Int?, hysteresis: Double) -> Int {
        let width = 360 / Double(count)
        let shifted = (bearing + width / 2).truncatingRemainder(dividingBy: 360)
        let raw = Int(shifted / width) % count
        guard let previous, previous != raw else { return raw }
        // Stay in the previous sector until the bearing is `hysteresis` past its border.
        let centre = Double(previous) * width
        var delta = abs(bearing - centre).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta = 360 - delta }
        return delta <= width / 2 + hysteresis ? previous : raw
    }

    static func mix(_ seed: UInt64) -> UInt64 {
        var value = seed &* 0x9E3779B97F4A7C15
        value ^= value >> 30; value &*= 0xBF58476D1CE4E5B9
        value ^= value >> 27; value &*= 0x94D049BB133111EB
        return value ^ (value >> 31)
    }

    static func destination(of assignment: ControllerLayer, layout: CompiledControllerLayout) -> SpatialOutputDestination? {
        let target = assignment.routing.target
        if let strip = target.stripID, target.destination == .audioUnit { return .audioUnit(stripID: strip) }
        guard target.destination == .midi else { return nil }
        if let endpoint = assignment.midiEndpointID, endpoint != layout.sumEndpoint { return .midiEndpoint(uniqueID: endpoint) }
        return .midi
    }

}

/// Program angle (mathematical, counter-clockwise from +x) to bearing
/// (clockwise from straight up), the convention of `SurfaceAxis`.
enum SurfaceBearing {
    static func fromProgram(_ degrees: Double) -> Double {
        let bearing = (90 - degrees).truncatingRemainder(dividingBy: 360)
        return bearing < 0 ? bearing + 360 : bearing
    }
}

/// What the stage shows of a controller source: its merged state, the colored
/// assignments now playing and the selected sectors.
/// A chord layer's variation as the display shows it (VARIATION V3): the
/// winning variation from Q, whether the chord sounds in it now or is only
/// ready (its next strike starts varied), and the pitches of that form.
public struct ChordVariationShow: Equatable, Sendable {
    public let kind: ChordVariation
    public let sounding: Bool
    public let notes: [Int]
    public init(kind: ChordVariation, sounding: Bool, notes: [Int]) { self.kind = kind; self.sounding = sounding; self.notes = notes }
}

public struct ControllerDisplay: Equatable, Sendable {
    public let state: ControllerState
    public let playingAssignmentIDs: Set<UUID>
    public let sectors: [ControllerElement: Int]
    public let deviceName: String?
    /// The connected gamepad's family; nil without a device (DualSense drawing).
    public let deviceFamily: ControllerFamily?
    /// The running scene's unmuted pad layers; nil = the document's mute state.
    public let sceneMembers: Set<UUID>?
    /// Chord layer id → its variation now; absent = base form.
    public let chordVariations: [UUID: ChordVariationShow]
    public init(state: ControllerState = .neutral, playingAssignmentIDs: Set<UUID> = [], sectors: [ControllerElement: Int] = [:], deviceName: String? = nil,
                deviceFamily: ControllerFamily? = nil, sceneMembers: Set<UUID>? = nil, chordVariations: [UUID: ChordVariationShow] = [:]) {
        self.state = state; self.playingAssignmentIDs = playingAssignmentIDs; self.sectors = sectors; self.deviceName = deviceName
        self.deviceFamily = deviceFamily
        self.sceneMembers = sceneMembers
        self.chordVariations = chordVariations
    }
    public static let idle = ControllerDisplay()
}

extension ControllerEngine {
    public var display: ControllerDisplay {
        .init(state: state, playingAssignmentIDs: playingAssignmentIDs, sectors: sectors.mapValues(\.index), deviceName: deviceName,
              deviceFamily: deviceFamily, sceneMembers: sceneMembers, chordVariations: chordVariationShows)
    }
    /// The variations Q decided, each marked sounding only while the chord's
    /// routing owns notes (a latched Hold after its key was let go included).
    public var chordVariationShows: [UUID: ChordVariationShow] {
        guard let layout else { return [:] }
        let sounding = core.soundingRoutingIDs
        var result: [UUID: ChordVariationShow] = [:]
        for layer in layout.layout.layers {
            guard let kind = appliedVariation[layer.id], case let .chord(notes, _, _) = layer.routing.program else { continue }
            result[layer.id] = .init(kind: kind, sounding: sounding.contains(layer.routing.id),
                                     notes: Self.effectiveNotes(notes, of: layer, variation: kind))
        }
        return result
    }
}
