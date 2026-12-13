import Foundation
import PlanariumDomain
import PlanariumMusicCore
import PlanariumControllerCore

/// Version 3, W3: pad and MIDI source layouts from the recipe, checked by the
/// production layout compilers in the product's order (scanner → pad → MIDI
/// sources in recipe order). Every ownership conflict is a recipe error here:
/// a factory preset must not ship a control that stays silent.
extension PatchCompiler {
    static func controllerLayouts(_ recipe: PatchRecipeV3, strips: [InstrumentChannel], stripIndex: [String: Int],
                                  sceneUUID: (String) -> UUID) -> (pad: ControllerDocument, midi: [MIDIControllerLayout]) {
        func routing(_ id: UUID, play: PatchRecipeV3.ControllerPlay, channel: String?, notes: [PatchNoteToken], velocity: Int) -> SpatialRouting {
            let target: SpatialRoutingTarget, program: SpatialValueProgram
            switch play {
            case .scene(let action):
                target = sceneTarget(action, dwellMs: 0, sceneUUID: sceneUUID); program = .constant(1)
            case .notes(let t):
                target = soundTarget(channel: channel!, control: nil, strips: strips, stripIndex: stripIndex)
                program = .chord(notes: notes.compactMap(\.midi), velocity: UInt8(velocity), transition: transition(t))
            case let .scale(scale, root, from, to, start, ascending, t):
                target = soundTarget(channel: channel!, control: nil, strips: strips, stripIndex: stripIndex)
                program = .scale(rootMIDINote: root.midi!, lowestMIDINote: from.midi!, highestMIDINote: to.midi!, scale: SpatialScale(rawValue: scale)!,
                                 directionDegrees: start ?? 90, ascending: ascending, transition: transition(t))
            case let .control(control, from, to, axis, curve):
                target = soundTarget(channel: channel!, control: control, strips: strips, stripIndex: stripIndex)
                program = .continuous(minimum: from, maximum: to, directionDegrees: axis ?? 90, curve: SpatialValueCurve(rawValue: curve)!)
            }
            return SpatialRouting(id: id, target: target, program: program)
        }
        var pad = ControllerDocument.empty
        if let recipePad = recipe.pad {
            let feel = recipePad.feel
            pad = ControllerDocument(layers: recipePad.assignments.map { a in
                ControllerLayer(id: PatchIdentity.uuid("padAssignment", a.id), name: a.label ?? a.id, color: PatchColor.parse(a.color)!,
                                     element: a.element, zone: a.zone,
                                     routing: routing(PatchIdentity.uuid("padRouting", a.id), play: a.play, channel: a.channel, notes: a.notes,
                                                      velocity: a.velocity ?? recipe.velocity))
            }, enterRadius: feel.enterRadius, exitRadius: feel.exitRadius, triggerThreshold: feel.triggerThreshold,
               sectorHysteresisDegrees: feel.sectorHysteresisDegrees)
        }
        let midi = recipe.midiSources.map { source in
            MIDIControllerLayout(id: PatchIdentity.uuid("midiSource", source.id), name: source.name, assignments: source.assignments.map { a in
                MIDIControlAssignment(id: PatchIdentity.uuid("midiAssignment", source.id, a.id), name: a.label ?? a.id,
                                      color: PatchColor.parse(a.color)!, address: PatchRecipeV3.productAddress(a.address), mode: a.mode,
                                      routing: routing(PatchIdentity.uuid("midiRouting", source.id, a.id), play: a.play, channel: a.channel,
                                                       notes: a.notes, velocity: a.velocity ?? recipe.velocity))
            })
        }
        return (pad, midi)
    }

    /// The product's ownership check with the recipe's names: one owner per
    /// strip and class (notes / controls), whatever the note or CC number and
    /// whatever scene a region plays in.
    static func checkOwnership(_ recipe: PatchRecipeV3, document: InstrumentDocument, scannerClaims: [OutputClaim],
                               strips: [InstrumentChannel]) throws {
        let stripName = Dictionary(uniqueKeysWithValues: zip(strips.map(\.id), recipe.channels.map(\.id)))
        func claimKey(_ target: SpatialRoutingTarget) -> String? {
            guard let outputClass = OutputOwnership.outputClass(of: target),
                  let key = OutputOwnership.key(of: target, midiEndpoint: nil, sumEndpoint: nil) else { return nil }
            return "\(key)|\(outputClass.rawValue)"
        }
        var owners: [String: [String]] = [:]   // claim → recipe names, per source
        func note(_ source: PlayingSourceID, _ name: String, _ target: SpatialRoutingTarget) {
            if let key = claimKey(target) { owners["\(source.rawValue)#\(key)", default: []].append(name) }
        }
        for (region, layer) in zip(recipe.regions, document.spatial.layers) { note(.scanner, "region \"\(region.id)\"", layer.routings[0].target) }
        let padNames = Dictionary(uniqueKeysWithValues: (recipe.pad?.assignments ?? []).map { (PatchIdentity.uuid("padAssignment", $0.id), $0.id) })
        for assignment in document.controller.layers { note(.controller(0), "pad \"\(padNames[assignment.id]!)\"", assignment.routing.target) }
        var midiNames: [UUID: String] = [:]
        for (source, layout) in zip(recipe.midiSources, document.midiControllers) {
            for (a, assignment) in zip(source.assignments, layout.assignments) {
                midiNames[assignment.id] = "MIDI source \"\(source.id)\" assignment \"\(a.id)\""
                note(layout.sourceID, midiNames[assignment.id]!, assignment.routing.target)
            }
        }
        func describe(_ conflict: OutputConflict, rejected: String) -> String {
            let strip: String
            if case .audioUnit(let id) = conflict.target { strip = "channel \"\(stripName[id] ?? "?")\"" } else { strip = "\(conflict.target)" }
            let owner = owners["\(conflict.owner.rawValue)#\(conflict.target)|\(conflict.outputClass.rawValue)"]?.joined(separator: ", ") ?? conflict.owner.rawValue
            return "\(rejected) cannot play the \(conflict.outputClass.rawValue) of \(strip): \(owner) already plays them — each channel has one source for its notes and one for its controls; give it its own channel"
        }
        var problems: [String] = []
        let pad = try CompiledControllerLayout(document.controller, source: .controller(0), sumEndpoint: nil, established: scannerClaims,
                                               arpeggiatedStrips: InstrumentChannel.arpeggiated(document.channels))
        for assignment in document.controller.layers { if let conflict = pad.conflicts[assignment.id] {
            problems.append(describe(conflict, rejected: "pad \"\(padNames[assignment.id]!)\""))
        } }
        let midi = try CompiledMIDIControllerLayout.compileInOrder(document.midiControllers, sumEndpoint: nil,
                                                                   established: scannerClaims + pad.establishedClaims)
        for (layout, compiledSource) in zip(document.midiControllers, midi) {
            for assignment in layout.assignments { if let conflict = compiledSource.conflicts[assignment.id] {
                problems.append(describe(conflict, rejected: midiNames[assignment.id]!))
            } }
        }
        guard problems.isEmpty else { throw PatchKitError(problems) }
    }

    // MARK: Plan

    static func controllerPlayText(_ play: PatchRecipeV3.ControllerPlay, how: String) -> String {
        switch play {
        case .notes(let t): return "notes \(t.rawValue)"
        case let .scale(scale, _, from, to, _, ascending, t):
            return "scale \(scale) \(from.text)–\(to.text)\(ascending ? "" : " descending") \(t.rawValue) \(how)"
        case let .control(target, from, to, _, curve):
            return "control \(targetText(target)) \(PatchNumber.text(from))→\(PatchNumber.text(to)) \(curve) \(how)"
        case .scene(let action):
            switch action {
            case .next: return "scene switch next on the press"
            case .previous: return "scene switch previous on the press"
            case .scene(let id): return "scene switch \"\(id)\" on the press"
            }
        }
    }

    static func padLines(_ recipe: PatchRecipeV3) -> [String] {
        (recipe.pad?.assignments ?? []).map { a in
            let place = a.element.rawValue + (a.zone == .whole ? "" : " " + PatchRecipeV3.zoneText(a.zone))
            let how: String
            switch (a.play, a.element.kind) {
            case let (.scale(_, _, _, _, start, _, _), .stick), let (.scale(_, _, _, _, start, _, _), .surface):
                how = "clockwise around from \(PatchNumber.text(start ?? 90))°"
            case let (.control(_, from, to, axis, _), .stick), let (.control(_, from, to, axis, _), .surface):
                how = "on axis \(PatchNumber.text(axis ?? 90))°, rest at the centre (\(PatchNumber.text((from + to) / 2)) when linear)"
            case let (.control(_, from, _, _, _), .trigger): how = "along the travel, \(PatchNumber.text(from)) after release"
            case let (.control(_, from, to, _, _), .button): how = "\(PatchNumber.text(to)) while pressed, \(PatchNumber.text(from)) after release"
            case (.scale, .trigger): how = "along the travel"
            default: how = ""
            }
            var text = "\(PatchKitText.pad(a.id, 10)) \(PatchKitText.pad(place, 24)) " + controllerPlayText(a.play, how: how).trimmingCharacters(in: .whitespaces)
            if case .notes = a.play {
                text += " · " + a.notes.compactMap(\.midi).map { PatchNoteName.name(for: $0) + "=" + String($0) }.joined(separator: ",") + " · vel \(a.velocity ?? recipe.velocity)"
            }
            return text + (a.channel.map { " · channel \"\($0)\"" } ?? "")
        }
    }

    static func midiLines(_ recipe: PatchRecipeV3) -> [String] {
        recipe.midiSources.flatMap { source -> [String] in
            ["source \"\(source.id)\" (\(source.name))"] + source.assignments.map { a in
                let how: String
                switch (a.play, a.mode) {
                case (.scale, _): how = "by the input value"
                case (.control, .continuous): how = "by the input value"
                case let (.control(_, from, to, _, _), _): how = "\(PatchNumber.text(to)) while held, \(PatchNumber.text(from)) after release"
                default: how = ""
                }
                var text = "  \(PatchKitText.pad(a.id, 10)) \(PatchKitText.pad(PatchRecipeV3.addressText(a.address) + " " + a.mode.rawValue, 28)) "
                    + controllerPlayText(a.play, how: how).trimmingCharacters(in: .whitespaces)
                if case .notes = a.play {
                    text += " · " + a.notes.compactMap(\.midi).map { PatchNoteName.name(for: $0) + "=" + String($0) }.joined(separator: ",")
                    if case .note = a.address.message { text += " · key velocity" } else { text += " · vel \(a.velocity ?? recipe.velocity)" }
                }
                return text + (a.channel.map { " · channel \"\($0)\"" } ?? "")
            }
        }
    }
}
