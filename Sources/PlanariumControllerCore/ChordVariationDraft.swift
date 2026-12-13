import Foundation
import PlanariumMusicCore

/// The inspector's draft of a chord variation (VARIATION V3b). It is never a
/// document: kind, targets and their harmonic contexts are collected here,
/// checked by the same compiler rule, and applied as ONE layer edit (the
/// variation layer and every changed target context together, one undo).
/// Locked chords are never offered and never changed; a root suggested from a
/// chord's lowest note must be confirmed (in an inversion that is the third or
/// fifth, not the root).
public struct ChordVariationDraft: Equatable, Sendable {
    /// The variation layer being edited; nil adds a new one.
    public let layerID: UUID?
    public let element: ControllerElement
    public var kind: ChordVariation
    /// Chosen target chord layers, in document order when applied.
    public var targets: Set<UUID>
    /// Root pitch class 0…11 per offered chord (stored or suggested).
    public var roots: [UUID: Int]
    /// Chords whose root is only a suggestion until confirmed.
    public var unconfirmed: Set<UUID>
    /// The key for the diatonic seventh, given only to chosen chords that have
    /// none yet; a chord's own key is never replaced (chords may sit in different keys).
    public var key: ChordKey

    /// A chord layer a variation may target: a chord, legato/retrigger/hold,
    /// not locked. (Arpeggiated strips are reported as a problem, not hidden.)
    public static func candidates(in document: ControllerDocument, excluding id: UUID? = nil) -> [ControllerLayer] {
        document.layers.filter { layer in
            guard layer.id != id, !layer.isLocked, case let .chord(_, _, transition) = layer.routing.program else { return false }
            if case .chordVariation = layer.routing.target { return false }
            switch transition {
            case .legato, .retrigger, .holdUntilNext: return true
            case .toggle, .overlap: return false
            }
        }
    }

    public static func adding(on element: ControllerElement, in document: ControllerDocument) -> ChordVariationDraft {
        var draft = ChordVariationDraft(layerID: nil, element: element, kind: .sus4, targets: [], roots: [:], unconfirmed: [],
                                        key: .init(tonic: 0, scale: .major))
        draft.offer(document)
        return draft
    }

    /// Editing an existing variation layer; nil if the layer is no variation.
    public static func editing(_ layer: ControllerLayer, in document: ControllerDocument) -> ChordVariationDraft? {
        guard case let .chordVariation(kind, targets) = layer.routing.target else { return nil }
        var draft = ChordVariationDraft(layerID: layer.id, element: layer.element, kind: kind, targets: Set(targets), roots: [:],
                                        unconfirmed: [], key: .init(tonic: 0, scale: .major))
        draft.offer(document)
        if let key = targets.lazy.compactMap({ id in document.layers.first { $0.id == id }?.chordContext?.key }).first { draft.key = key }
        return draft
    }

    private init(layerID: UUID?, element: ControllerElement, kind: ChordVariation, targets: Set<UUID>, roots: [UUID: Int],
                 unconfirmed: Set<UUID>, key: ChordKey) {
        self.layerID = layerID; self.element = element; self.kind = kind; self.targets = targets
        self.roots = roots; self.unconfirmed = unconfirmed; self.key = key
    }

    /// Stored roots stay; a chord without one gets its lowest note's pitch
    /// class as an unconfirmed suggestion.
    private mutating func offer(_ document: ControllerDocument) {
        for layer in Self.candidates(in: document, excluding: layerID) {
            if let context = layer.chordContext { roots[layer.id] = context.root; continue }
            guard case let .chord(notes, _, _) = layer.routing.program, let lowest = notes.min() else { continue }
            roots[layer.id] = ((lowest % 12) + 12) % 12
            unconfirmed.insert(layer.id)
        }
    }

    public mutating func setRoot(_ pitchClass: Int, of id: UUID) {
        roots[id] = ((pitchClass % 12) + 12) % 12
        unconfirmed.remove(id)
    }
    public mutating func confirmRoot(of id: UUID) { unconfirmed.remove(id) }

    /// The context a target gets: its root; its own key if it has one (never
    /// replaced or dropped), otherwise the draft's key only where the kind needs one.
    private func context(of layer: ControllerLayer) -> ChordContext? {
        guard let root = roots[layer.id] else { return layer.chordContext }
        return .init(root: root, key: layer.chordContext?.key ?? (kind.needsKey ? key : nil))
    }
    /// Whether the key row matters: a chosen chord without its own key needs it.
    public func needsDraftKey(in document: ControllerDocument) -> Bool {
        kind.needsKey && document.layers.contains { targets.contains($0.id) && !$0.isLocked && $0.chordContext?.key == nil }
    }

    /// Why the draft cannot be applied yet, in the inspector's words; nil = ready.
    public func problem(in document: ControllerDocument, arpeggiatedStrips: Set<UUID>) -> String? {
        let chosen = document.layers.filter { targets.contains($0.id) }
        guard !chosen.isEmpty else { return "Choose at least one chord to vary" }
        for layer in chosen {
            if layer.isLocked, layer.chordContext == nil { return "\(layer.name) is locked and has no root · unlock it first" }
            if unconfirmed.contains(layer.id), !layer.isLocked { return "Confirm the root of \(layer.name) (suggested from its lowest note)" }
            guard case let .chord(notes, _, _) = layer.routing.program, let context = layer.isLocked ? layer.chordContext : context(of: layer) else {
                return "\(layer.name) no longer plays a chord"
            }
            if case let .audioUnitNote(_, strip) = layer.routing.target, arpeggiatedStrips.contains(strip) {
                return "\(layer.name) plays on a strip with an arpeggiator · a variation cannot play under it"
            }
            do { _ = try kind.applied(to: notes, context: context) } catch {
                return "\(layer.name): " + Self.reason(error as? ChordVariationError, kind: kind)
            }
        }
        return nil
    }

    static func reason(_ error: ChordVariationError?, kind: ChordVariation) -> String {
        switch error {
        case .rootMissing: return "the chosen root is not in the chord"
        case .thirdMissing: return "it has no single third to \(kind == .sus4 ? "suspend" : "put in the bass")"
        case .fifthMissing: return "it has no fifth to put in the bass"
        case .rootNotInKey: return "its root is not in the chosen key"
        case .outOfRange: return "the variation would leave the MIDI range"
        case .needsKey, .invalidContext, .invalidChord, nil: return "this variation is not defined for it"
        }
    }

    /// The one edit: the variation layer (new or changed) and the contexts of
    /// its unlocked targets. Locked chords keep everything.
    public func edit(in document: ControllerDocument, name: String, color: SpatialLayerColor,
                     newLayerID: UUID = UUID(), routingID: UUID = UUID()) -> ControllerLayerEdit {
        var next = document
        let ordered = document.layers.filter { targets.contains($0.id) }.map(\.id)
        for id in ordered {
            next = next.updating(id) { layer in
                guard !layer.isLocked, let context = context(of: layer) else { return }
                layer.chordContext = context
            }
        }
        let target = SpatialRoutingTarget.chordVariation(kind: kind, targetLayers: ordered)
        if let layerID {
            next = next.updating(layerID) { $0.routing = .init(id: $0.routing.id, target: target, program: .constant(1)) }
        } else {
            // New layers go on top: a gesture added last wins over older ones on a shared chord.
            next.layers.insert(.init(id: newLayerID, name: name, color: color, element: element,
                                     routing: .init(id: routingID, target: target, program: .constant(1))), at: 0)
        }
        return .replacing(with: next)
    }
}
