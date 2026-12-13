import Foundation
import PlanariumMusicCore

/// Which part of an element an assignment listens to.
public enum ControllerZone: Codable, Hashable, Sendable {
    /// The whole element: a pressed button, a trigger beyond its threshold, a
    /// stick or touch beyond the rest radius.
    case whole
    /// One of `count` equal sectors of a stick or the touchpad, clockwise from
    /// straight up; sector 0 is centred on up.
    case sector(index: Int, count: Int)
    /// A trigger section (format 10): the layer plays while the travel is in
    /// `lower..<upper` (an upper bound of 1 includes full travel), with a small
    /// border hysteresis; its continuous value spans the section.
    case travel(lower: Double, upper: Double)
    /// A field of a stick or the touchpad (format 15, owner 22.11.2026 "Winkel
    /// UND Abstand wie beim Scanner"): sector `index` of `count` (count 1 = the
    /// full circle) between the distances `inner..<outer` from the centre
    /// (0…1, 1 includes full travel). Distances are whole thousandths, so a
    /// field's identity is exact; a band is at least 0.1 wide.
    case segment(index: Int, count: Int, inner: Double, outer: Double)
    /// A drawn area of a stick or the touchpad (format 17, owner 21.11.2026
    /// "Flächen selbst zeichnen"): one simple polygon of 3…32 corners in the
    /// stick square −1…1, in whole thousandths. A position outside the circle is
    /// projected onto it before the hit (`regionPoint`), so the part of an area
    /// beyond the circle is never reached, and an area drawn past the rim takes
    /// full travel (corners only inside the circle would leave the rim between
    /// two corners unplayable). Overlapping areas play
    /// together like overlapping fields; a shared control keeps its upper owner.
    case region(points: [ControllerPoint])

    public static let regionPointLimit = 32
    /// No two corners closer, no area smaller (normalized units).
    public static let regionMinimumSpacing = 0.02
    public static let regionMinimumArea = 0.005

    public var isValid: Bool {
        switch self {
        case .whole: return true
        case let .sector(index, count): return (2...16).contains(count) && (0..<count).contains(index)
        case let .travel(lower, upper): return lower.isFinite && upper.isFinite && lower >= 0 && lower < upper && upper <= 1
        case let .segment(index, count, inner, outer):
            // The whole range first: no multiplication or Int conversion before
            // 0 ≤ inner < outer ≤ 1 holds (Codex S2 A: a huge finite radius trapped).
            guard (1...16).contains(count), (0..<count).contains(index), inner.isFinite, outer.isFinite,
                  inner >= 0, inner < outer, outer <= 1 else { return false }
            return Self.isThousandth(inner) && Self.isThousandth(outer) && Self.thousandths(outer) - Self.thousandths(inner) >= 100
        case let .region(points):
            // Count and plain values first, before any geometry (Codex R3).
            guard (3...Self.regionPointLimit).contains(points.count),
                  points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && Self.isThousandth($0.x) && Self.isThousandth($0.y)
                                      && abs($0.x) <= 1 && abs($0.y) <= 1 }) else { return false }
            return PlanarPolygon.isSimple(Self.plane(points), minimumSpacing: Self.regionMinimumSpacing, minimumArea: Self.regionMinimumArea)
        }
    }

    static func plane(_ points: [ControllerPoint]) -> [PlanarPolygon.Point] { points.map { .init($0.x, $0.y) } }

    /// The point a drawn area is hit with: the position, projected radially onto
    /// the unit circle when it lies outside (a stick corner (1, 1) is full travel
    /// at 45°, the same as on the drawn circle).
    public static func regionPoint(_ point: ControllerPoint) -> PlanarPolygon.Point {
        let r = (point.x * point.x + point.y * point.y).squareRoot()
        return r > 1 ? .init(point.x / r, point.y / r) : .init(point.x, point.y)
    }

    /// The border margin of an area: leaving it needs this distance past its
    /// edge; small areas get less (never more than a quarter of their size).
    public static func regionMargin(_ points: [ControllerPoint]) -> Double {
        min(0.03, PlanarPolygon.area(plane(points)).squareRoot() / 4)
    }

    /// A drawn area needs format 17.
    public var needsFormat17: Bool { if case .region = self { return true }; return false }
    var needsFormat10: Bool { if case .travel = self { return true }; return false }
    /// A field by angle and distance needs format 15.
    public var needsFormat15: Bool { if case .segment = self { return true }; return false }

    static func thousandths(_ value: Double) -> Int { Int((value * 1_000).rounded()) }
    static func isThousandth(_ value: Double) -> Bool { abs(value * 1_000 - (value * 1_000).rounded()) < 1e-6 }

    /// The sector of `count` a stick position lies in, by the same rule the
    /// player uses (clockwise from straight up, sector 0 centred on up), without
    /// hysteresis. For drawing and picking a sector on the stick surface.
    public static func sector(at point: ControllerPoint, count: Int) -> Int {
        ControllerEngine.sector(of: point.bearingDegrees, count: count, previous: nil, hysteresis: 0)
    }
}

/// A controller layer: one component of the controller (`element`), where on it
/// the layer listens (`zone`, the hit rule) and what it plays (`routing`, whose
/// program is the value evaluation). The routing is the same type the scanner
/// layers use. Order in the document is priority: the upper layer wins a shared
/// value and owns the light bar. On the wire a layer keeps the keys of the
/// former "assignment"; solo and lock need preset format 9 and are written only
/// when set, so documents without them keep their bytes.
public struct ControllerLayer: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var color: SpatialLayerColor
    public var element: ControllerElement
    public var zone: ControllerZone
    public var routing: SpatialRouting
    /// Explicit CoreMIDI output for MIDI targets; nil uses the sum output.
    public var midiEndpointID: Int32?
    /// Mute is `isActive == false`.
    public var isActive: Bool
    /// An active soloed layer silences the pad's layers that are not soloed
    /// (scanner solo is separate). It changes what plays, never who owns a target.
    public var isSoloed: Bool
    /// An editing lock: content, routing, zone, order and deletion are
    /// protected; it never changes what plays.
    public var isLocked: Bool
    /// Exchange group 1…8 of note layers on buttons (format 10): a fresh press
    /// of one member ends the notes of the other members of the group.
    public var exchangeGroup: Int?
    /// This trigger layer's own threshold (format 10); nil uses the document's.
    public var triggerThreshold: Double?
    /// The harmonic meaning of this layer's chord (root, key), needed only when
    /// a chord variation targets it. Format 11.
    public var chordContext: ChordContext?

    public init(id: UUID = UUID(), name: String, color: SpatialLayerColor, element: ControllerElement,
                zone: ControllerZone = .whole, routing: SpatialRouting, midiEndpointID: Int32? = nil, isActive: Bool = true,
                isSoloed: Bool = false, isLocked: Bool = false, exchangeGroup: Int? = nil, triggerThreshold: Double? = nil,
                chordContext: ChordContext? = nil) {
        self.id = id; self.name = name; self.color = color; self.element = element
        self.zone = zone; self.routing = routing; self.midiEndpointID = midiEndpointID; self.isActive = isActive
        self.isSoloed = isSoloed; self.isLocked = isLocked; self.exchangeGroup = exchangeGroup; self.triggerThreshold = triggerThreshold
        self.chordContext = chordContext
    }

    /// Everything that decides what this layer plays — not its name, colour or
    /// lock. The engine additionally compares the resolved trigger threshold.
    public func playsLike(_ other: ControllerLayer) -> Bool {
        id == other.id && element == other.element && zone == other.zone && routing == other.routing
            && midiEndpointID == other.midiEndpointID && isActive == other.isActive
            && exchangeGroup == other.exchangeGroup && triggerThreshold == other.triggerThreshold
            && chordContext == other.chordContext
    }
    /// Uses a format-10 feature.
    public var needsFormat10: Bool { zone.needsFormat10 || exchangeGroup != nil || triggerThreshold != nil }

    private enum CodingKeys: String, CodingKey { case id, name, color, element, zone, routing, midiEndpointID, isActive, isSoloed, isLocked, exchangeGroup, triggerThreshold, chordContext }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        color = try values.decode(SpatialLayerColor.self, forKey: .color)
        element = try values.decode(ControllerElement.self, forKey: .element)
        if element.isMotion, decoder.userInfo[.presetFormat12Allowed] as? Bool != true {
            throw DecodingError.dataCorruptedError(forKey: .element, in: values, debugDescription: "controllerMotionInputNeedsFormat12")
        }
        if element == .shake, decoder.userInfo[.presetFormat17Allowed] as? Bool != true {
            throw DecodingError.dataCorruptedError(forKey: .element, in: values, debugDescription: "controllerShakeInputNeedsFormat17")
        }
        zone = try values.decode(ControllerZone.self, forKey: .zone)
        if zone.needsFormat15, decoder.userInfo[.presetFormat15Allowed] as? Bool != true {
            throw DecodingError.dataCorruptedError(forKey: .zone, in: values, debugDescription: "controllerFieldNeedsFormat15")
        }
        if zone.needsFormat17, decoder.userInfo[.presetFormat17Allowed] as? Bool != true {
            throw DecodingError.dataCorruptedError(forKey: .zone, in: values, debugDescription: "controllerRegionNeedsFormat17")
        }
        if case let .region(points) = zone, points.count > ControllerZone.regionPointLimit {
            throw DecodingError.dataCorruptedError(forKey: .zone, in: values, debugDescription: "controllerRegionTooManyPoints")
        }
        routing = try values.decode(SpatialRouting.self, forKey: .routing)
        midiEndpointID = try values.decodeIfPresent(Int32.self, forKey: .midiEndpointID)
        isActive = try values.decode(Bool.self, forKey: .isActive)
        isSoloed = try values.decodeIfPresent(Bool.self, forKey: .isSoloed) ?? false
        isLocked = try values.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false
        exchangeGroup = try values.decodeIfPresent(Int.self, forKey: .exchangeGroup)
        triggerThreshold = try values.decodeIfPresent(Double.self, forKey: .triggerThreshold)
        if values.contains(.chordContext), decoder.userInfo[.presetFormat11Allowed] as? Bool != true {
            throw DecodingError.dataCorruptedError(forKey: .chordContext, in: values, debugDescription: "controllerChordContextNeedsFormat11")
        }
        chordContext = try values.decodeIfPresent(ChordContext.self, forKey: .chordContext)
        if needsFormat10, decoder.userInfo[.presetFormat10Allowed] as? Bool != true {
            throw DecodingError.dataCorruptedError(forKey: .zone, in: values, debugDescription: "controllerLayerFeatureNeedsFormat10")
        }
        if values.contains(.isSoloed) || values.contains(.isLocked), decoder.userInfo[.presetFormat9Allowed] as? Bool != true {
            throw DecodingError.dataCorruptedError(forKey: .isSoloed, in: values, debugDescription: "controllerLayerStateNeedsFormat9")
        }
    }
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(color, forKey: .color)
        if element.isMotion, encoder.userInfo[.presetFormat12Allowed] as? Bool != true { throw PresetFormat12Required("A tilt input") }
        if element == .shake, encoder.userInfo[.presetFormat17Allowed] as? Bool != true { throw PresetFormat17Required("A shake input") }
        try values.encode(element, forKey: .element)
        if zone.needsFormat15, encoder.userInfo[.presetFormat15Allowed] as? Bool != true { throw PresetFormat15Required("A stick field by angle and distance") }
        if zone.needsFormat17, encoder.userInfo[.presetFormat17Allowed] as? Bool != true { throw PresetFormat17Required("A drawn stick area") }
        try values.encode(zone, forKey: .zone)
        try values.encode(routing, forKey: .routing)
        try values.encodeIfPresent(midiEndpointID, forKey: .midiEndpointID)
        try values.encode(isActive, forKey: .isActive)
        if isSoloed || isLocked {
            guard encoder.userInfo[.presetFormat9Allowed] as? Bool == true else { throw PresetFormat9Required("Solo or lock on a controller layer") }
            if isSoloed { try values.encode(true, forKey: .isSoloed) }
            if isLocked { try values.encode(true, forKey: .isLocked) }
        }
        if let chordContext {
            guard encoder.userInfo[.presetFormat11Allowed] as? Bool == true else { throw PresetFormat11Required("A chord context") }
            try values.encode(chordContext, forKey: .chordContext)
        }
        if needsFormat10 {
            guard encoder.userInfo[.presetFormat10Allowed] as? Bool == true else { throw PresetFormat10Required("Trigger zones, exchange groups or layer thresholds") }
            try values.encodeIfPresent(exchangeGroup, forKey: .exchangeGroup)
            try values.encodeIfPresent(triggerThreshold, forKey: .triggerThreshold)
        }
    }
}

/// The pad's pulse in time (BEWEGUNG G3b): the vibration motor and, if wanted,
/// the light bar flash on each beat or only on the bar's first beat. Feedback
/// only: it never plays a note or opens a gate. Stored from format 16 on.
public struct ControllerBeatPulse: Equatable, Sendable {
    public enum Accent: String, CaseIterable, Sendable { case everyBeat, downbeat }
    public var accent: Accent
    public var beatsPerBar: Int
    public var strength: Double
    public var light: Bool
    public init(accent: Accent = .everyBeat, beatsPerBar: Int = 4, strength: Double = 0.6, light: Bool = true) {
        self.accent = accent; self.beatsPerBar = beatsPerBar; self.strength = strength; self.light = light
    }
    public var isValid: Bool { (1...16).contains(beatsPerBar) && strength.isFinite && (0.05...1).contains(strength) }
}

extension ControllerBeatPulse: Codable {
    private enum CodingKeys: String, CodingKey { case accent, beatsPerBar, strength, light }
    public init(from decoder: Decoder) throws {
        guard decoder.userInfo[.presetFormat16Allowed] as? Bool == true else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "beatPulseNeedsFormat16"))
        }
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try values.decode(String.self, forKey: .accent)
        guard let accent = Accent(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(forKey: .accent, in: values, debugDescription: "unknownBeatPulseAccent")
        }
        self.init(accent: accent, beatsPerBar: try values.decode(Int.self, forKey: .beatsPerBar),
                  strength: try values.decode(Double.self, forKey: .strength), light: try values.decode(Bool.self, forKey: .light))
    }
    public func encode(to encoder: Encoder) throws {
        guard encoder.userInfo[.presetFormat16Allowed] as? Bool == true else { throw PresetFormat16Required("A beat pulse") }
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(accent.rawValue, forKey: .accent)
        try values.encode(beatsPerBar, forKey: .beatsPerBar)
        try values.encode(strength, forKey: .strength)
        try values.encode(light, forKey: .light)
    }
}

/// The controller part of an instrument: its layers (top = priority) and playing feel.
public struct ControllerDocument: Codable, Equatable, Sendable {
    public var layers: [ControllerLayer]
    /// A stick or touch counts as played beyond this radius…
    public var enterRadius: Double
    /// …and keeps playing until it falls below this one.
    public var exitRadius: Double
    /// A trigger counts as pressed beyond this value and is released below half of it.
    public var triggerThreshold: Double
    /// A sector is left only this many degrees past its border (no flutter).
    public var sectorHysteresisDegrees: Double
    /// The pad pulses in time (BEWEGUNG G3b, format 16); nil = off.
    public var beatPulse: ControllerBeatPulse?

    public init(layers: [ControllerLayer] = [], enterRadius: Double = 0.4, exitRadius: Double = 0.3,
                triggerThreshold: Double = 0.12, sectorHysteresisDegrees: Double = 8, beatPulse: ControllerBeatPulse? = nil) {
        self.layers = layers; self.enterRadius = enterRadius; self.exitRadius = exitRadius
        self.triggerThreshold = triggerThreshold; self.sectorHysteresisDegrees = sectorHysteresisDegrees
        self.beatPulse = beatPulse
    }

    public static let empty = ControllerDocument()

    /// Wire keys are the format-6 keys (`assignments` is the layer list).
    private enum CodingKeys: String, CodingKey { case layers = "assignments", enterRadius, exitRadius, triggerThreshold, sectorHysteresisDegrees, beatPulse }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = ControllerDocument()
        self.init(layers: try values.decodeIfPresent([ControllerLayer].self, forKey: .layers) ?? [],
                  enterRadius: try values.decodeIfPresent(Double.self, forKey: .enterRadius) ?? fallback.enterRadius,
                  exitRadius: try values.decodeIfPresent(Double.self, forKey: .exitRadius) ?? fallback.exitRadius,
                  triggerThreshold: try values.decodeIfPresent(Double.self, forKey: .triggerThreshold) ?? fallback.triggerThreshold,
                  sectorHysteresisDegrees: try values.decodeIfPresent(Double.self, forKey: .sectorHysteresisDegrees) ?? fallback.sectorHysteresisDegrees,
                  beatPulse: try values.decodeIfPresent(ControllerBeatPulse.self, forKey: .beatPulse))
    }

    /// Whether any layer carries data that needs preset format 9.
    public var requiresLayerFormat: Bool { layers.contains { $0.isSoloed || $0.isLocked } }

    /// The layers that sound: active ones, and only the active soloed ones
    /// while any active layer is soloed (the scanner's audibility rule).
    public var audibleLayerIDs: Set<UUID> {
        let active = layers.filter(\.isActive)
        let soloed = active.filter(\.isSoloed)
        return Set((soloed.isEmpty ? active : soloed).map(\.id))
    }

    /// Own shared targets (E1 §10.4.6): for each layer whose control or
    /// program target an upper layer of this document also plays, that upper
    /// layer's id — while both are held, the upper one wins and this one is
    /// silent. Notes never conflict. Separate from foreign-source `conflicts`.
    public var outrankedBy: [UUID: UUID] {
        struct Key: Hashable { let target: SpatialRoutingTarget; let endpoint: Int32?; let program: Bool }
        var first: [Key: UUID] = [:], result: [UUID: UUID] = [:]
        for layer in layers {
            let program: Bool
            switch layer.routing.program {
            case .programChange: program = true
            case .constant, .continuous: program = false
            case .singleNote, .chord, .scale, .randomScale: continue
            }
            guard !layer.routing.target.isLayerControl else { continue }
            if case .sceneSwitch = layer.routing.target { continue }
            if case .tempoTap = layer.routing.target { continue }
            if case .controllerHaptic = layer.routing.target { continue }
            let key = Key(target: layer.routing.target, endpoint: layer.midiEndpointID, program: program)
            if let upper = first[key] { result[layer.id] = upper } else { first[key] = layer.id }
        }
        return result
    }

    /// The locked layers of `self` that `next` would change: content, name,
    /// colour, routing, zone, deletion or their order among the layers both
    /// keep. Mute, solo and the lock itself stay free. Empty = allowed.
    public func lockViolations(in next: ControllerDocument) -> Set<UUID> {
        func content(_ layer: ControllerLayer) -> ControllerLayer {
            var plain = layer; plain.isActive = true; plain.isSoloed = false; plain.isLocked = false; return plain
        }
        let after = Dictionary(next.layers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let kept = Set(after.keys)
        let oldOrder = layers.map(\.id).filter { kept.contains($0) }
        let newOrder = next.layers.map(\.id).filter { id in layers.contains { $0.id == id } }
        /// The kept layers above `id`: the same set before and after keeps every
        /// priority relation of a locked layer, also across a swap around it.
        func above(_ id: UUID, in order: [UUID]) -> Set<UUID> { Set(order.prefix { $0 != id }) }
        var violations = Set<UUID>()
        for layer in layers where layer.isLocked {
            guard let changed = after[layer.id], content(changed) == content(layer),
                  above(layer.id, in: oldOrder) == above(layer.id, in: newOrder) else { violations.insert(layer.id); continue }
        }
        return violations
    }

    /// Every sound target an active layer claims, for the exclusive ownership
    /// check. Solo does not change ownership.
    /// Claims of every layer that can play: active ones and every member of a
    /// scene (`sceneMembers`), so a scene switch never changes ownership.
    public func claims(source: PlayingSourceID, sumEndpoint: Int32?, sceneMembers: Set<UUID> = []) -> [(assignmentID: UUID, claim: OutputClaim)] {
        layers.filter { $0.isActive || sceneMembers.contains($0.id) }.compactMap { assignment in
            guard let outputClass = OutputOwnership.outputClass(of: assignment.routing.target),
                  let key = OutputOwnership.key(of: assignment.routing.target, midiEndpoint: assignment.midiEndpointID, sumEndpoint: sumEndpoint)
            else { return nil }
            return (assignment.id, OutputClaim(source: source, target: key, outputClass: outputClass))
        }
    }
}

public enum ControllerLayoutError: Error, Equatable, Sendable {
    case invalidZone(assignmentID: UUID)
    case zoneNeedsPositionalElement(assignmentID: UUID)
    case nonFiniteValue(assignmentID: UUID)
    case duplicateRoutingID(UUID)
    /// Two layers share one id: mute, solo, lock and selection need unique layers.
    case duplicateLayerID(UUID)
    /// A travel zone or threshold off a trigger, or an exchange group off a
    /// button note layer, or a value out of range.
    case invalidLayerSetting(assignmentID: UUID)
    case invalidFeel
    /// The program cannot play on this target (e.g. a program change on a
    /// controller target), or the target is not playable from a controller.
    case unsupportedTarget(assignmentID: UUID)
    /// Channel, controller, note or velocity outside the MIDI range.
    case invalidNumber(assignmentID: UUID)
    /// A chord variation without valid targets: each must be another chord layer
    /// of this pad (legato, retrigger or hold; never toggle or an arpeggiated
    /// strip) with a chord context in which every variation of it is defined.
    case invalidVariation(assignmentID: UUID)
}

/// A validated layout, ready for the engine. Assignments whose target another
/// source owns in the same class are kept out and reported, never silently
/// shared.
public struct CompiledControllerLayout: Equatable, Sendable {
    public let source: PlayingSourceID
    public let layout: ControllerDocument
    public private(set) var playable: [ControllerLayer]
    public let conflicts: [UUID: OutputConflict]
    /// Layers some scene plays (claims included); a scene may only wake these.
    public let sceneMembers: Set<UUID>
    /// The running scene's pad layers; nil = the document's mute state.
    public private(set) var members: Set<UUID>?
    /// New layer → the layer whose running scene membership it takes in this
    /// install (`ControllerLayerEdit.origins`). Not part of the document.
    public var origins: [UUID: UUID] = [:]
    /// Sound targets this source owns per class, for a source-local release.
    public let ownedTargets: [OutputClass: Set<OutputTargetKey>]
    public let sumEndpoint: Int32?

    /// What a jolt (format 17) may play: it is an impulse like a MIDI on-only
    /// switch, so notes only latched (Hold until next, Toggle), never "while
    /// held" with a jolt-long note; a scene, a tap or a controller value fire
    /// once. No sweep (a jolt has no travel), no chord variation (it lasts
    /// while held) and no vibration (the motor would jolt the sensor itself).
    static func playsAsImpulse(_ routing: SpatialRouting) -> Bool {
        switch routing.target {
        case .controllerHaptic, .chordVariation: return false
        default: break
        }
        switch routing.program {
        case let .singleNote(_, _, t), let .chord(_, _, t), let .scale(_, _, _, _, _, _, t), let .randomScale(_, _, _, _, _, t):
            return t == .holdUntilNext || t == .toggle
        case .continuous: return false
        default: return true
        }
    }

    /// `established` are the claims of sources that already own their targets
    /// (the scanner instrument); they win every conflict.
    /// `scenes`: the controller parts of the instrument's scenes (nil entries
    /// leave the pad untouched and claim nothing).
    public init(_ layout: ControllerDocument, source: PlayingSourceID, sumEndpoint: Int32?,
                established: [OutputClaim] = [], scenes: [Set<UUID>?] = [], arpeggiatedStrips: Set<UUID> = []) throws {
        guard layout.exitRadius > 0, layout.enterRadius >= layout.exitRadius, layout.enterRadius < 1,
              layout.triggerThreshold > 0, layout.triggerThreshold < 1,
              (0...45).contains(layout.sectorHysteresisDegrees), layout.beatPulse?.isValid ?? true else { throw ControllerLayoutError.invalidFeel }
        var routingIDs = Set<UUID>(), layerIDs = Set<UUID>()
        for assignment in layout.layers {
            guard layerIDs.insert(assignment.id).inserted else { throw ControllerLayoutError.duplicateLayerID(assignment.id) }
            guard assignment.zone.isValid else { throw ControllerLayoutError.invalidZone(assignmentID: assignment.id) }
            if case .sector = assignment.zone, !assignment.element.isPositional {
                throw ControllerLayoutError.zoneNeedsPositionalElement(assignmentID: assignment.id)
            }
            if case .segment = assignment.zone, !assignment.element.isPositional {
                throw ControllerLayoutError.zoneNeedsPositionalElement(assignmentID: assignment.id)
            }
            if case .region = assignment.zone, !assignment.element.isPositional {
                throw ControllerLayoutError.zoneNeedsPositionalElement(assignmentID: assignment.id)
            }
            if case .travel = assignment.zone, assignment.element.kind != .trigger {
                throw ControllerLayoutError.invalidLayerSetting(assignmentID: assignment.id)
            }
            if let threshold = assignment.triggerThreshold,
               assignment.element.kind != .trigger || !threshold.isFinite || threshold <= 0 || threshold >= 1 {
                throw ControllerLayoutError.invalidLayerSetting(assignmentID: assignment.id)
            }
            if let group = assignment.exchangeGroup {
                let notes: Bool
                switch assignment.routing.program {
                case .singleNote, .chord, .scale, .randomScale: notes = true
                default: notes = false
                }
                guard (1...8).contains(group), assignment.element.kind == .button, notes else {
                    throw ControllerLayoutError.invalidLayerSetting(assignmentID: assignment.id)
                }
            }
            guard routingIDs.insert(assignment.routing.id).inserted else {
                throw ControllerLayoutError.duplicateRoutingID(assignment.routing.id)
            }
            guard Self.isFinite(assignment.routing.program) else { throw ControllerLayoutError.nonFiniteValue(assignmentID: assignment.id) }
            guard Self.fits(assignment.routing.program, assignment.routing.target) else {
                throw ControllerLayoutError.unsupportedTarget(assignmentID: assignment.id)
            }
            // A half-axis or radial sweep reads a position: sticks, the touchpad and the tilt only (S1b).
            if case .continuous(_, _, _, _, _?) = assignment.routing.program, !assignment.element.isPositional {
                throw ControllerLayoutError.unsupportedTarget(assignmentID: assignment.id)
            }
            // Tap tempo is a press: buttons and triggers only, never a stick, the touchpad or the tilt.
            if case .tempoTap = assignment.routing.target, assignment.element.isPositional {
                throw ControllerLayoutError.unsupportedTarget(assignmentID: assignment.id)
            }
            if assignment.element == .shake, !Self.playsAsImpulse(assignment.routing) {
                throw ControllerLayoutError.unsupportedTarget(assignmentID: assignment.id)
            }
            guard Self.inRange(assignment.routing) else { throw ControllerLayoutError.invalidNumber(assignmentID: assignment.id) }
        }
        try Self.checkVariations(layout, arpeggiatedStrips: arpeggiatedStrips)
        let known = Set(layout.layers.map(\.id))
        let sceneMembers = Set(scenes.compactMap { $0 }.flatMap { $0 }).intersection(known)
        let own = layout.claims(source: source, sumEndpoint: sumEndpoint, sceneMembers: sceneMembers)
        let found = OutputOwnership.conflicts(established + own.map(\.claim))
        var conflicts: [UUID: OutputConflict] = [:]
        for (id, claim) in own {
            if let conflict = found.first(where: { $0.rejected == source && $0.target == claim.target && $0.outputClass == claim.outputClass }) {
                conflicts[id] = conflict
            }
        }
        self.source = source
        self.layout = layout
        self.sumEndpoint = sumEndpoint
        self.conflicts = conflicts
        self.sceneMembers = sceneMembers
        members = nil
        playable = Self.playable(layout, members: nil, claimed: [], conflicts: conflicts)
        var owned: [OutputClass: Set<OutputTargetKey>] = [:]
        for (id, claim) in own where conflicts[id] == nil { owned[claim.outputClass, default: []].insert(claim.target) }
        ownedTargets = owned
    }

    /// The same plan with a scene's pad layers as the mute state (nil: the
    /// document's). Scene buttons and layer controls stay as the document has
    /// them, so a scene never switches off its own way back.
    public func playing(scene next: Set<UUID>?) -> Self {
        var copy = self
        copy.members = next
        copy.playable = Self.playable(layout, members: next, claimed: sceneMembers, conflicts: conflicts)
        return copy
    }

    /// Only a layer with a claim (active in the document or a scene member)
    /// can be woken by a scene.
    static func playable(_ layout: ControllerDocument, members: Set<UUID>?, claimed: Set<UUID>,
                         conflicts: [UUID: OutputConflict]) -> [ControllerLayer] {
        var effective = layout
        if let members {
            for index in effective.layers.indices where !Self.steersScenes(effective.layers[index]) {
                let layer = effective.layers[index]
                effective.layers[index].isActive = members.contains(layer.id) && (layer.isActive || claimed.contains(layer.id))
            }
        }
        let audible = effective.audibleLayerIDs
        return effective.layers.filter { $0.isActive && audible.contains($0.id) && conflicts[$0.id] == nil }
    }

    /// Whether a running scene may wake this layer: it holds a claim (active in
    /// the document or a member of some stored scene).
    public static func isClaimable(_ layer: ControllerLayer, scenes: [SpatialScene]) -> Bool {
        layer.isActive || scenes.contains { $0.activeControllerLayerIDs?.contains(layer.id) == true }
    }

    /// Scene buttons, tap buttons and layer controls: never switched by a scene.
    public static func steersScenes(_ layer: ControllerLayer) -> Bool {
        if case .sceneSwitch = layer.routing.target { return true }
        if case .tempoTap = layer.routing.target { return true }
        return layer.routing.target.isLayerControl
    }

    /// Chord variations (VARIATION V2): a binary gesture (`.constant`) on at
    /// least one, unique, other chord layer of this pad. Every target plays a
    /// chord with legato, retrigger or hold (toggle has no continuous owner),
    /// never on a strip with an arpeggiator (it re-voices on its own), and its
    /// chord context defines every variation aimed at it on its base form.
    static func checkVariations(_ layout: ControllerDocument, arpeggiatedStrips: Set<UUID>) throws {
        let byID = Dictionary(layout.layers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for layer in layout.layers {
            // Every stored context, referenced or not, the same rule as the codec.
            if let context = layer.chordContext, !context.isValid { throw ControllerLayoutError.invalidLayerSetting(assignmentID: layer.id) }
            guard case let .chordVariation(kind, targets) = layer.routing.target else { continue }
            let invalid = ControllerLayoutError.invalidVariation(assignmentID: layer.id)
            guard !targets.isEmpty, Set(targets).count == targets.count, targets.count <= 16 else { throw invalid }
            for id in targets {
                guard id != layer.id, let target = byID[id], let context = target.chordContext,
                      case let .chord(notes, _, transition) = target.routing.program else { throw invalid }
                if case .chordVariation = target.routing.target { throw invalid }
                switch transition {
                case .legato, .retrigger, .holdUntilNext: break
                case .toggle, .overlap: throw invalid
                }
                if case let .audioUnitNote(_, strip) = target.routing.target, arpeggiatedStrips.contains(strip) { throw invalid }
                do { _ = try kind.applied(to: notes, context: context) } catch { throw invalid }
            }
        }
    }

    /// The message a controller sends is decided by the target class and the
    /// program together; both must name the same kind of message, so the
    /// ownership class of the target is the class of what is really sent.
    static func fits(_ program: SpatialValueProgram, _ target: SpatialRoutingTarget) -> Bool {
        switch program {
        case .singleNote, .chord, .scale, .randomScale:
            switch target { case .midiNote, .audioUnitNote: return true; default: return false }
        case .programChange:
            switch target { case .midiProgramChange, .audioUnitProgramChange: return true; default: return false }
        case .constant where { if case .chordVariation = target { return true }; return false }():
            // A gesture switches its variation on while it plays.
            return true
        case .constant where { if case .sceneSwitch = target { return true }; return false }():
            // A button switches scenes on its press (owner 18.11.2026).
            return true
        case .constant where { if case .tempoTap = target { return true }; return false }():
            // A press taps the tempo (TAP, owner 21.11.2026).
            return true
        case .constant where { if case .controllerHaptic = target { return true }; return false }(),
             .continuous where { if case .controllerHaptic = target { return true }; return false }():
            // The pad vibrates at the layer's value (BEWEGUNG G3); `where` binds each pattern.
            return true
        case .constant, .continuous:
            switch target {
            case .midiCC, .audioUnitCC, .midiPitchBend, .audioUnitPitchBend, .midiChannelPressure, .audioUnitChannelPressure,
                 .audioUnitParameter, .midiEffectParameter: return true
            default: return false
            }
        }
    }

    static func inRange(_ routing: SpatialRouting) -> Bool {
        if let channel = routing.target.midiChannel, channel > 15 { return false }
        if let cc = routing.target.controllerNumber, cc > 127 { return false }
        func note(_ value: Int) -> Bool { (0...127).contains(value) }
        func velocity(_ value: UInt8) -> Bool { (1...127).contains(value) }
        switch routing.program {
        case let .singleNote(n, v, _): return note(n) && velocity(v)
        case let .chord(notes, v, _): return !notes.isEmpty && notes.allSatisfy(note) && velocity(v)
        case let .scale(root, low, high, _, _, _, _), let .randomScale(root, low, high, _, _, _):
            return note(root) && note(low) && note(high)
        case .constant, .continuous, .programChange: return true
        }
    }

    static func isFinite(_ program: SpatialValueProgram) -> Bool {
        switch program {
        case .constant(let value): return value.isFinite
        case let .continuous(minimum, maximum, degrees, _, _): return minimum.isFinite && maximum.isFinite && degrees.isFinite
        case let .scale(_, _, _, _, degrees, _, _): return degrees.isFinite
        case .randomScale, .chord, .singleNote, .programChange: return true
        }
    }
}
