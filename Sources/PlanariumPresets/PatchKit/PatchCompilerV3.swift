import Foundation
import CryptoKit
import PlanariumDomain
import PlanariumMusicCore
import PlanariumControllerCore

/// Version 3 (point 4, W2): how regions play, scenes with a start scene, the
/// central preset writer. Version 1 and 2 keep their own paths and bytes.
extension PatchCompiler {
    public static func compile(recipe: PatchRecipeV3, catalog: SoundCatalog) throws -> PatchBuild {
        var problems = recipe.validate()
        let (sounds, stateFiles) = resolveSounds(recipe.channels, catalog: catalog, problems: &problems)
        guard problems.isEmpty else { throw PatchKitError(problems) }
        return try compileResolved(recipe: recipe, sounds: sounds, stateFiles: stateFiles)
    }

    /// Where a refusal comes from: the recipe (whoever wrote it can fix it) or
    /// this Mac's sounds (a catalog entry or state that does not read back).
    public struct Diagnosis: Error, Equatable, Sendable {
        public enum Origin: Equatable, Sendable { case recipe, localSounds }
        public let origin: Origin
        public let problems: [String]
    }
    /// One sound a build really used: identity and a digest of the exact state bytes.
    public struct SoundUse: Equatable, Sendable {
        public let alias: String, role: SoundCatalog.Role, identity: String, stateDigest: String
    }

    /// The same build as `compile`, with each refusal tagged by its phase:
    /// recipe rules and unknown sound names are `.recipe`; reading the used
    /// states is `.localSounds`. The build and `sounds` come from one reading.
    public static func diagnose(recipe: PatchRecipeV3, catalog: SoundCatalog) -> Result<(build: PatchBuild, sounds: [SoundUse]), Diagnosis> {
        let rules = recipe.validate()
        guard rules.isEmpty else { return .failure(.init(origin: .recipe, problems: rules)) }
        var names: [String] = []
        for channel in recipe.channels {
            for (alias, role) in [(channel.instrument, SoundCatalog.Role.instrument)] + channel.effects.map({ ($0, SoundCatalog.Role.effect) }) {
                guard let entry = catalog.entry(alias) else {
                    names.append("channel \"\(channel.id)\": sound \"\(alias)\" is not available on this Mac"); continue
                }
                if entry.role != role { names.append("channel \"\(channel.id)\": \"\(alias)\" is an \(entry.role.rawValue), not an \(role.rawValue)") }
            }
        }
        guard names.isEmpty else { return .failure(.init(origin: .recipe, problems: names)) }
        var local: [String] = []
        let (sounds, stateFiles) = resolveSounds(recipe.channels, catalog: catalog, problems: &local)
        guard local.isEmpty else { return .failure(.init(origin: .localSounds, problems: local)) }
        do {
            let build = try compileResolved(recipe: recipe, sounds: sounds, stateFiles: stateFiles)
            let uses = sounds.values.sorted { $0.alias < $1.alias }.map {
                SoundUse(alias: $0.alias, role: $0.role, identity: $0.identityText, stateDigest: PatchDigest.sha256($0.state))
            }
            return .success((build, uses))
        } catch let error as PatchKitError {
            return .failure(.init(origin: .recipe, problems: error.problems))
        } catch {
            return .failure(.init(origin: .recipe, problems: ["the kit refused the recipe"]))
        }
    }

    /// The build from already read sounds; everything after this point is about the recipe.
    static func compileResolved(recipe: PatchRecipeV3, sounds: [String: ResolvedSound], stateFiles: [URL]) throws -> PatchBuild {
        var problems: [String] = []
        var candidates = PatchKitLimits.maximumCandidateTests, budget = PatchKitLimits.maximumCellAssignments
        var drawn: [PatchDrawing.Region] = [], lines: [PatchPlan.RegionLine] = [], notices: [String] = []
        let area = recipe.playArea
        for region in recipe.regions {
            guard let (inside, generated, extent) = try place(id: region.id, shape: region.shape, transform: region.transform, area: area,
                                                              policy: recipe.outsidePolicy, candidates: &candidates, budget: &budget,
                                                              problems: &problems, notices: &notices) else { continue }
            let notes = region.notes.compactMap(\.midi)
            let channel = region.channel ?? "—"
            drawn.append(.init(id: region.id, label: region.label ?? region.id, channel: channel, color: region.color, notes: notes,
                               cells: inside, play: playText(region.play, notes: notes)))
            lines.append(.init(id: region.id, label: region.label ?? region.id, channel: channel, color: region.color,
                               velocity: region.velocity ?? recipe.velocity, notes: notes, shape: region.shape.summary,
                               placement: placement(.init(id: region.id, label: region.label, shape: region.shape, transform: region.transform,
                                                          notes: region.notes, channel: channel, color: region.color, velocity: region.velocity)),
                               extent: extent, generatedCells: generated, cells: inside.count, play: playText(region.play, notes: notes)))
        }
        guard problems.isEmpty else { throw PatchKitError(problems) }

        // Which regions can sound together: scene switches always; without
        // scenes every region; with scenes the members of each scene.
        let switches = Set(recipe.regions.filter { $0.play.isScene }.map(\.id))
        let together: [Set<String>] = recipe.scenes.isEmpty ? [Set(recipe.regions.map(\.id))]
            : recipe.scenes.map { Set($0.regions).union(switches) }
        func coActive(_ a: String, _ b: String) -> Bool { together.contains { $0.contains(a) && $0.contains(b) } }
        let byID = Dictionary(uniqueKeysWithValues: recipe.regions.map { ($0.id, $0) })

        let overlaps = Overlaps.find(drawn)
        for overlap in overlaps {
            guard let left = byID[overlap.left], let right = byID[overlap.right] else { continue }
            let both = coActive(left.id, right.id)
            if left.play.isScene && right.play.isScene {
                problems.append("scene switches \"\(left.id)\" and \"\(right.id)\" share \(overlap.cells) cells — one place would switch twice")
            } else if both, left.play.playsNotes, right.play.playsNotes, left.channel == right.channel {
                problems.append("regions \"\(left.id)\" and \"\(right.id)\" share \(overlap.cells) grid cells on the same channel and sound together — the same cell would trigger twice; move one, give it its own channel or put them in different scenes")
            } else if both {
                notices.append("regions \"\(left.id)\" and \"\(right.id)\" share \(overlap.cells) cells: both act there together (\(playText(left.play, notes: [])) + \(playText(right.play, notes: [])))")
            }
        }
        // One receiver, one controlling region at a time.
        let controls = recipe.regions.compactMap { region -> (String, String)? in
            guard case let .control(target, _, _, _, _) = region.play, let channel = region.channel else { return nil }
            return (region.id, controlKey(target, channel: channel))
        }
        for (index, left) in controls.enumerated() {
            for right in controls[(index + 1)...] where left.1 == right.1 && coActive(left.0, right.0) {
                problems.append("regions \"\(left.0)\" and \"\(right.0)\" control the same \(left.1) at the same time — the product does not mix two controls of one receiver; use one region or different scenes")
            }
        }
        guard problems.isEmpty else { throw PatchKitError(problems) }
        // A channel sounds when a region, a pad assignment or a MIDI assignment plays its notes.
        let notePlayers = Set(recipe.regions.filter(\.play.playsNotes).compactMap(\.channel)
            + (recipe.pad?.assignments ?? []).filter(\.play.playsNotes).compactMap(\.channel)
            + recipe.midiSources.flatMap(\.assignments).filter(\.play.playsNotes).compactMap(\.channel))
        for channel in recipe.channels where !notePlayers.contains(channel.id) {
            notices.append("channel \"\(channel.id)\": nothing plays its notes (no region, pad or MIDI assignment) — it stays silent")
        }
        if !recipe.scenes.isEmpty {
            let listed = Set(recipe.scenes.flatMap(\.regions))
            for region in recipe.regions where !region.play.isScene && !listed.contains(region.id) {
                notices.append("region \"\(region.id)\" is in no scene and never plays")
            }
        }

        let strips = strips(recipe.channels, sounds: sounds)
        let stripIndex = Dictionary(uniqueKeysWithValues: zip(recipe.channels.map(\.id), strips.indices))
        let start = recipe.scenes.first { $0.id == recipe.startScene }
        let startMembers = Set(start?.regions ?? [])
        let sceneUUID = { (id: String) in PatchIdentity.uuid("scene", id) }
        var layers: [SpatialDocumentLayer] = []
        for (region, shape) in zip(recipe.regions, drawn) {
            let routing = SpatialRouting(id: PatchIdentity.uuid("routing", region.id),
                                         target: target(region, strips: strips, stripIndex: stripIndex, sceneUUID: sceneUUID),
                                         program: program(region, notes: shape.notes, velocity: region.velocity ?? recipe.velocity))
            let active = recipe.scenes.isEmpty || region.play.isScene || startMembers.contains(region.id)
            layers.append(SpatialDocumentLayer(
                id: PatchIdentity.uuid("layer", region.id), name: region.label ?? region.id, color: PatchColor.parse(region.color)!,
                isVisible: true, isActive: active, isLocked: false, isSoloed: false,
                cells: Set(shape.cells), routings: [routing], cellOverrides: [:]))
        }
        let scenes = recipe.scenes.map { scene in
            SpatialScene(id: sceneUUID(scene.id), name: scene.name,
                         activeLayerIDs: Set(scene.regions.map { PatchIdentity.uuid("layer", $0) }))
        }
        let controllers = controllerLayouts(recipe, strips: strips, stripIndex: stripIndex, sceneUUID: sceneUUID)
        let (preset, data, format) = try encodeCentral(name: recipe.name, summary: recipe.summary, layers: layers, strips: strips,
                                                       scenes: scenes, currentScene: start.map { sceneUUID($0.id) },
                                                       controller: controllers.pad, midiSources: controllers.midi) { document, scannerClaims in
            try checkOwnership(recipe, document: document, scannerClaims: scannerClaims, strips: strips)
        }
        var plan = PatchPlan(name: recipe.name, channels: channelLines(recipe.channels, sounds: sounds), bands: [], notices: notices)
        plan.version = PatchRecipeV3.version
        plan.playArea = area.summary
        plan.outsidePolicy = recipe.outsidePolicy.rawValue
        plan.regions = lines
        plan.formatVersion = format
        plan.sceneLines = recipe.scenes.map { scene in
            (scene.id == recipe.startScene ? "▶ " : "  ") + "\(scene.id) \"\(scene.name)\": " + (scene.regions.isEmpty ? "(silence)" : scene.regions.joined(separator: ", "))
        }
        if !switches.isEmpty { plan.sceneLines.append("  scene switches are active in every scene: " + switches.sorted().joined(separator: ", ")) }
        plan.arpeggiatorLines = recipe.channels.compactMap { channel in
            channel.arpeggiator.map { "\(PatchKitText.pad(channel.id, 12)) plays its notes through the " + PatchRecipeV3.arpeggiatorText($0) }
        }
        plan.padLines = padLines(recipe)
        plan.midiLines = midiLines(recipe)
        plan.effectChecks = recipe.regions.compactMap { region in
            guard case let .control(.effect(slot, address, identifier, name), _, _, _, _) = region.play, let channel = region.channel,
                  let index = stripIndex[channel] else { return nil }
            let alias = recipe.channels[index].effects[slot - 1]
            return "region \"\(region.id)\": effect slot \(slot) (\(alias), \(sounds[alias]!.identityText)) parameter \(name) [address \(address), identifier \(identifier)] — not checked against the plug-in offline; unbound in the app if it does not exist"
        }
        var controlled: [(String, PatchRecipeV3.ControlTarget, String?)] = (recipe.pad?.assignments ?? []).compactMap {
            if case let .control(target, _, _, _, _) = $0.play { return ("pad \"\($0.id)\"", target, $0.channel) }; return nil
        }
        for source in recipe.midiSources {
            controlled += source.assignments.compactMap {
                if case let .control(target, _, _, _, _) = $0.play { return ("MIDI source \"\(source.id)\" assignment \"\($0.id)\"", target, $0.channel) }; return nil
            }
        }
        for (who, target, channel) in controlled {
            guard case let .effect(slot, address, identifier, name) = target, let channel, let index = stripIndex[channel] else { continue }
            let alias = recipe.channels[index].effects[slot - 1]
            plan.effectChecks.append("\(who): effect slot \(slot) (\(alias), \(sounds[alias]!.identityText)) parameter \(name) [address \(address), identifier \(identifier)] — not checked against the plug-in offline; unbound in the app if it does not exist")
        }
        return PatchBuild(preset: preset, data: data, plan: plan, inputStateFiles: stateFiles,
                          drawing: PatchDrawing(name: recipe.name, version: PatchRecipeV3.version, playArea: area, regions: drawn, overlaps: overlaps))
    }

    // MARK: Parts

    static func playText(_ play: PatchRecipeV3.Play, notes: [Int]) -> String {
        switch play {
        case .notes(let t): return "notes \(t.rawValue)"
        case let .scale(scale, _, from, to, degrees, ascending, t):
            return "scale \(scale) \(from.text)–\(to.text) along \(PatchNumber.text(degrees))°\(ascending ? "" : " descending") \(t.rawValue)"
        case let .control(target, from, to, degrees, curve):
            return "control \(targetText(target)) \(PatchNumber.text(from))→\(PatchNumber.text(to)) along \(PatchNumber.text(degrees))° \(curve)"
        case let .scene(action, dwell):
            let what: String
            switch action { case .next: what = "next"; case .previous: what = "previous"; case .scene(let id): what = "\"\(id)\"" }
            return "scene switch \(what)" + (dwell > 0 ? " after \(dwell) ms" : "")
        }
    }
    static func targetText(_ target: PatchRecipeV3.ControlTarget) -> String {
        switch target {
        case .cc(let n): return "CC \(n)"
        case .pitchBend: return "pitch bend"
        case .pressure: return "pressure"
        case let .effect(slot, _, _, name): return "effect \(slot) \(name)"
        case .arpeggiator(let parameter): return "arpeggiator \(parameter.rawValue)"
        }
    }
    private static func controlKey(_ target: PatchRecipeV3.ControlTarget, channel: String) -> String {
        switch target {
        case .cc(let n): return "CC \(n) of channel \"\(channel)\""
        case .pitchBend: return "pitch bend of channel \"\(channel)\""
        case .pressure: return "pressure of channel \"\(channel)\""
        case let .effect(slot, address, identifier, _): return "parameter \(address)/\(identifier) of effect \(slot) on channel \"\(channel)\""
        case .arpeggiator(let parameter): return "arpeggiator \(parameter.rawValue) of channel \"\(channel)\""
        }
    }

    static func transition(_ t: PatchRecipeV3.Transition) -> SpatialNoteTransition {
        switch t { case .legato: return .legato; case .retrigger: return .retrigger; case .hold: return .holdUntilNext; case .toggle: return .toggle }
    }

    private static func target(_ region: PatchRecipeV3.Region, strips: [InstrumentChannel], stripIndex: [String: Int],
                               sceneUUID: (String) -> UUID) -> SpatialRoutingTarget {
        switch region.play {
        case let .scene(action, dwell): return sceneTarget(action, dwellMs: dwell, sceneUUID: sceneUUID)
        case let .control(target, _, _, _, _): return soundTarget(channel: region.channel!, control: target, strips: strips, stripIndex: stripIndex)
        case .notes, .scale: return soundTarget(channel: region.channel!, control: nil, strips: strips, stripIndex: stripIndex)
        }
    }

    static func sceneTarget(_ action: PatchRecipeV3.SceneAction, dwellMs: Int, sceneUUID: (String) -> UUID) -> SpatialRoutingTarget {
        let switchAction: SpatialSceneSwitchAction
        switch action { case .next: switchAction = .next; case .previous: switchAction = .previous; case .scene(let id): switchAction = .scene(sceneUUID(id)) }
        return .sceneSwitch(action: switchAction, dwellSeconds: Double(dwellMs) / 1000)
    }

    /// The named strip on MIDI channel 1: its notes, or one of its controls.
    static func soundTarget(channel: String, control: PatchRecipeV3.ControlTarget?, strips: [InstrumentChannel],
                            stripIndex: [String: Int]) -> SpatialRoutingTarget {
        let strip = strips[stripIndex[channel]!]
        switch control {
        case nil: return .audioUnitNote(channel: 0, stripID: strip.id)
        case .cc(let n)?: return .audioUnitCC(channel: 0, controller: UInt8(n), stripID: strip.id)
        case .pitchBend?: return .audioUnitPitchBend(channel: 0, stripID: strip.id)
        case .pressure?: return .audioUnitChannelPressure(channel: 0, stripID: strip.id)
        case .arpeggiator(let parameter)?:
            return .midiEffectParameter(stripID: strip.id, slotID: strip.midiEffects[0].id, parameter: parameter)
        case let .effect(slot, address, identifier, name)?:
            // The insert the kit just built: its id and its component.
            let insert = strip.inserts[slot - 1]
            return .audioUnitParameter(.init(component: insert.plugin.identity, address: address, identifier: identifier,
                                             displayName: name, stripID: strip.id, insertID: insert.id))
        }
    }

    private static func program(_ region: PatchRecipeV3.Region, notes: [Int], velocity: Int) -> SpatialValueProgram {
        switch region.play {
        case .notes(let t): return .chord(notes: notes, velocity: UInt8(velocity), transition: transition(t))
        case let .scale(scale, root, from, to, degrees, ascending, t):
            return .scale(rootMIDINote: root.midi!, lowestMIDINote: from.midi!, highestMIDINote: to.midi!, scale: SpatialScale(rawValue: scale)!,
                          directionDegrees: degrees, ascending: ascending, transition: transition(t))
        case let .control(_, from, to, degrees, curve):
            return .continuous(minimum: from, maximum: to, directionDegrees: degrees, curve: SpatialValueCurve(rawValue: curve)!)
        case .scene: return .constant(1)
        }
    }

    /// The document through the central writer (the lowest format that carries
    /// it), read back with the full reader and written again byte for byte;
    /// the production compiler must accept it unchanged.
    private static func encodeCentral(name: String, summary: String, layers: [SpatialDocumentLayer], strips: [InstrumentChannel],
                                      scenes: [SpatialScene], currentScene: UUID?, controller: ControllerDocument, midiSources: [MIDIControllerLayout],
                                      check: (InstrumentDocument, [OutputClaim]) throws -> Void) throws -> (InstrumentPresetV6, Data, Int) {
        do {
            // Without scanner regions: the product's empty layer (as a controller-only document).
            let present = layers.isEmpty ? try FactoryPresetDocument.empty().spatial.layers : layers
            let spatial = try SpatialDocument(latticeVersion: .polarDeviceV2, layers: present, selectedLayerID: present[0].id)
            var document = InstrumentDocument(spatial: spatial, channel: .init(),
                revision: .init(session: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!, counter: 0),
                channels: strips, masterLevelDecibels: 0)
            document.scenes = scenes
            document.currentSceneID = currentScene
            document.controller = controller
            document.midiControllers = midiSources
            try check(document, try InstrumentCompiler.scannerOutputClaims(document))
            let preset = InstrumentPresetV6(name: name, document: document, includesChannel: true, summary: summary)
            let data = try PresetDocumentWriter.encode(preset)
            let reading = try PresetDocumentReader.read(data).get()
            let back: InstrumentPresetV6
            switch reading.sourceVersion {
            case 6: back = try PresetV6Codec.decode(data)
            case 7: back = try PresetV7Codec.decode(data)
            case 8: back = try PresetV8Codec.decode(data)
            case 9: back = try PresetV9Codec.decode(data)
            case 10: back = try PresetV10Codec.decode(data)
            case 11: back = try PresetV11Codec.decode(data)
            case 12: back = try PresetV12Codec.decode(data)
            case 13: back = try PresetV13Codec.decode(data)
            case 14: back = try PresetV14Codec.decode(data)
            case 15: back = try PresetV15Codec.decode(data)
            case 16: back = try PresetV16Codec.decode(data)
            case 17: back = try PresetV17Codec.decode(data)
            default: back = try PresetV18Codec.decode(data)
            }
            guard back == preset, try PresetDocumentWriter.encode(back) == data else {
                throw PatchKitError("internal check failed: the written preset does not read back identically")
            }
            return (preset, data, reading.sourceVersion)
        } catch let error as PatchKitError { throw error }
        catch { throw PatchKitError("the production preset codec or compiler rejected the patch: \(error)") }
    }
}

extension PatchNoteToken {
    var text: String {
        switch self { case .number(let n): return String(n); case .name(let s): return s }
    }
}

enum PatchDigest {
    static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
