import Foundation
import PlanariumDomain

/// Version 3 patch recipe (point 4, W2): version 2 plus how each region plays
/// (notes with a transition, a scale, a continuous control, a scene switch)
/// and scenes with a start scene. Decoding is strict: unknown fields fail, and
/// each play kind accepts only its own fields.
///
/// Axis: `directionDegrees` is the product's value direction, a mathematical
/// angle in the fixed scanner/world coordinates: 0° = +x (right), 90° = +y
/// (forward, away from the scanner, the default), 180° = left. A region's
/// rotation does not turn it. Values run along it from the
/// region's first to its last finished cell in that direction (each cell is
/// projected, x·cos + y·sin). It is not a radius and not a scanner bearing.
/// Effect slots count from 1 (the first effect of the channel).
public struct PatchRecipeV3: Equatable, Sendable {
    public enum Transition: String, Equatable, Sendable { case legato, retrigger, hold, toggle }
    public enum ControlTarget: Equatable, Sendable {
        case cc(Int)
        case pitchBend
        case pressure
        case effect(slot: Int, address: UInt64, identifier: String, name: String)
        /// The channel's arpeggiator: rate, octaves, gate, swing or velocity.
        case arpeggiator(ArpeggiatorModulationTarget)
    }
    public enum SceneAction: Equatable, Sendable { case next, previous, scene(String) }
    public enum Play: Equatable, Sendable {
        case notes(Transition)
        case scale(scale: String, root: PatchNoteToken, from: PatchNoteToken, to: PatchNoteToken,
                   directionDegrees: Double, ascending: Bool, transition: Transition)
        case control(target: ControlTarget, from: Double, to: Double, directionDegrees: Double, curve: String)
        case scene(action: SceneAction, dwellMs: Int)
        var playsNotes: Bool { switch self { case .notes, .scale: return true; default: return false } }
    }
    public struct Region: Equatable, Sendable {
        public var id: String
        public var label: String?
        public var shape: PatchShape
        public var transform: PatchTransform
        public var notes: [PatchNoteToken]
        public var channel: String?
        public var color: String
        public var velocity: Int?
        public var play: Play
    }
    public struct Scene: Equatable, Sendable {
        public var id: String
        public var name: String
        public var regions: [String]
    }
    public var name: String
    public var summary: String
    public var velocity: Int
    public var channels: [PatchRecipe.Channel]
    public var playArea: PatchPlayArea
    public var outsidePolicy: PatchRecipeV2.OutsidePolicy
    public var regions: [Region]
    public var scenes: [Scene]
    public var startScene: String?
    /// W3: the game controller and MIDI sources the preset brings (see PatchRecipeV3Controllers).
    public var pad: Pad? = nil
    public var midiSources: [MIDISource] = []

    public static let version = 3
    static let maximumDwellMs = 10_000

    public static func decode(_ data: Data) throws -> PatchRecipeV3 {
        guard !data.isEmpty, data.count <= PatchKitLimits.maximumRecipeBytes else {
            throw PatchKitError("recipe file is empty or larger than \(PatchKitLimits.maximumRecipeBytes / 1024) KiB")
        }
        do { return try JSONDecoder().decode(Wire.self, from: data).recipe }
        catch { throw PatchJSON.describe(error, what: "recipe file") }
    }

    private struct Wire: Decodable {
        let recipe: PatchRecipeV3
        init(from decoder: Decoder) throws {
            let values = try PatchJSON.strictContainer(decoder, allowed:
                ["version", "name", "summary", "velocity", "channels", "playArea", "outsidePolicy", "regions", "scenes", "startScene", "pad", "midiSources"],
                hints: ["mode": "version 3 says per region how it plays — use \"play\" in the region",
                        "bands": "bands belong to recipe version 1 — version 3 describes regions with shapes"])
            let version = try values.field(Int.self, "version")
            guard version == PatchRecipeV3.version else {
                throw PatchKitError("unsupported recipe version \(version) — this decoder reads version \(PatchRecipeV3.version)")
            }
            let policyText = try values.optionalField(String.self, "outsidePolicy") ?? "error"
            guard let policy = PatchRecipeV2.OutsidePolicy(rawValue: policyText) else {
                throw PatchKitError("outsidePolicy \"\(policyText)\" is unknown — use \"error\" or \"clip\"")
            }
            recipe = PatchRecipeV3(
                name: try values.field(String.self, "name"),
                summary: try values.optionalField(String.self, "summary") ?? "",
                velocity: try values.optionalField(Int.self, "velocity") ?? PatchKitLimits.defaultVelocity,
                channels: try values.field([ChannelV3Wire].self, "channels").map(\.value),
                playArea: try values.field(PatchRecipeV2.PlayAreaWire.self, "playArea").value,
                outsidePolicy: policy,
                regions: try values.field([RegionWire].self, "regions").map(\.value),
                scenes: try values.optionalField([SceneWire].self, "scenes")?.map(\.value) ?? [],
                startScene: try values.optionalField(String.self, "startScene"),
                pad: try values.optionalField(PadWire.self, "pad")?.value,
                midiSources: try values.optionalField([MIDISourceWire].self, "midiSources")?.map(\.value) ?? [])
        }
    }

    private struct SceneWire: Decodable {
        let value: Scene
        init(from decoder: Decoder) throws {
            let values = try PatchJSON.strictContainer(decoder, allowed: ["id", "name", "regions"])
            let id = try values.field(String.self, "id")
            value = Scene(id: id, name: try values.optionalField(String.self, "name") ?? id, regions: try values.field([String].self, "regions"))
        }
    }

    private struct RegionWire: Decodable {
        let value: Region
        init(from decoder: Decoder) throws {
            let values = try PatchJSON.strictContainer(decoder, allowed:
                ["id", "label", "shape", "transform", "note", "notes", "channel", "color", "velocity", "play"],
                hints: ["fromCm": "distance bands are version 1 — put fromCm/toCm into a \"sector\" shape"])
            let id = try values.field(String.self, "id")
            let play = try values.optionalField(PlayWire.self, "play")?.value ?? .notes(.legato)
            let single = try values.optionalField(PatchRecipe.NoteWire.self, "note")
            let several = try values.optionalField([PatchRecipe.NoteWire].self, "notes")
            let channel = try values.optionalField(String.self, "channel")
            let velocity = try values.optionalField(Int.self, "velocity")
            var notes: [PatchNoteToken] = []
            switch play {
            case .notes:
                switch (single, several) {
                case (let one?, nil): notes = [one.value]
                case (nil, let many?): notes = many.map(\.value)
                default: throw PatchKitError("region \"\(id)\" plays notes and needs exactly one of \"note\" or \"notes\"")
                }
            case .scale, .control, .scene:
                guard single == nil, several == nil else {
                    throw PatchKitError("region \"\(id)\": \"note\"/\"notes\" belong to play kind \"notes\" only — a scale takes from/to/root inside \"play\"")
                }
                if velocity != nil {
                    throw PatchKitError("region \"\(id)\": \"velocity\" belongs to play kind \"notes\" only (a scale plays at the fixed velocity 100)")
                }
            }
            if case .scene = play, channel != nil {
                throw PatchKitError("region \"\(id)\": a scene switch plays no sound and takes no \"channel\"")
            }
            if !(play.isScene), channel == nil {
                throw PatchKitError("region \"\(id)\" needs a \"channel\"")
            }
            value = Region(id: id,
                label: try values.optionalField(String.self, "label"),
                shape: try values.field(PatchRecipeV2.ShapeWire.self, "shape").value,
                transform: try values.optionalField(PatchRecipeV2.TransformWire.self, "transform")?.value ?? .identity,
                notes: notes, channel: channel,
                color: try values.field(String.self, "color"),
                velocity: velocity, play: play)
        }
    }

    private struct PlayWire: Decodable {
        let value: Play
        init(from decoder: Decoder) throws {
            let kind = try decoder.container(keyedBy: PatchKey.self).field(String.self, "kind")
            func transition(_ text: String?) throws -> Transition {
                guard let text else { return .legato }
                guard let value = Transition(rawValue: text) else {
                    throw PatchKitError("transition \"\(text)\" is unknown — use \"legato\", \"retrigger\", \"hold\" or \"toggle\"")
                }
                return value
            }
            switch kind {
            case "notes":
                let values = try PatchJSON.strictContainer(decoder, allowed: ["kind", "transition"])
                value = .notes(try transition(try values.optionalField(String.self, "transition")))
            case "scale":
                let values = try PatchJSON.strictContainer(decoder, allowed:
                    ["kind", "scale", "root", "from", "to", "directionDegrees", "ascending", "transition"])
                let t = try transition(try values.optionalField(String.self, "transition"))
                guard t != .toggle else {
                    throw PatchKitError("a scale cannot toggle — the product plays a scale only while held, legato, retrigger or hold")
                }
                let from = try values.field(PatchRecipe.NoteWire.self, "from").value
                value = .scale(scale: try values.field(String.self, "scale"),
                               root: try values.optionalField(PatchRecipe.NoteWire.self, "root")?.value ?? from,
                               from: from, to: try values.field(PatchRecipe.NoteWire.self, "to").value,
                               directionDegrees: try values.optionalField(Double.self, "directionDegrees") ?? 90,
                               ascending: try values.optionalField(Bool.self, "ascending") ?? true, transition: t)
            case "control":
                let values = try PatchJSON.strictContainer(decoder, allowed: ["kind", "target", "from", "to", "directionDegrees", "curve"])
                value = .control(target: try values.field(ControlTargetWire.self, "target").value,
                                 from: try values.optionalField(Double.self, "from") ?? 0,
                                 to: try values.optionalField(Double.self, "to") ?? 1,
                                 directionDegrees: try values.optionalField(Double.self, "directionDegrees") ?? 90,
                                 curve: try values.optionalField(String.self, "curve") ?? "linear")
            case "scene":
                let values = try PatchJSON.strictContainer(decoder, allowed: ["kind", "action", "dwellMs"])
                let action: SceneAction
                switch try values.field(String.self, "action") {
                case "next": action = .next
                case "previous": action = .previous
                case let id: action = .scene(id)
                }
                value = .scene(action: action, dwellMs: try values.optionalField(Int.self, "dwellMs") ?? 0)
            default:
                throw PatchKitError("play.kind \"\(kind)\" is unknown — use \"notes\", \"scale\", \"control\" or \"scene\"")
            }
        }
    }

    struct ControlTargetWire: Decodable {
        let value: ControlTarget
        init(from decoder: Decoder) throws {
            let values = try PatchJSON.strictContainer(decoder, allowed: ["cc", "pitchBend", "pressure", "effect", "arpeggiator"])
            let cc = try values.optionalField(Int.self, "cc")
            let bend = try values.optionalField(Bool.self, "pitchBend")
            let pressure = try values.optionalField(Bool.self, "pressure")
            let effect = try values.optionalField(EffectWire.self, "effect")
            let arp = try values.optionalField(String.self, "arpeggiator")
            let given = [cc != nil, bend != nil, pressure != nil, effect != nil, arp != nil].filter { $0 }.count
            guard given == 1 else {
                throw PatchKitError("a control target needs exactly one of \"cc\", \"pitchBend\", \"pressure\", \"effect\" or \"arpeggiator\"")
            }
            if let arp {
                guard let parameter = ArpeggiatorModulationTarget(rawValue: arp) else {
                    throw PatchKitError("arpeggiator parameter \"\(arp)\" is unknown — use \(ArpeggiatorModulationTarget.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", "))")
                }
                value = .arpeggiator(parameter); return
            }
            if let bend { guard bend else { throw PatchKitError("\"pitchBend\" must be true") }; value = .pitchBend }
            else if let pressure { guard pressure else { throw PatchKitError("\"pressure\" must be true") }; value = .pressure }
            else if let cc { value = .cc(cc) }
            else { value = effect!.value }
        }
    }

    private struct EffectWire: Decodable {
        let value: ControlTarget
        init(from decoder: Decoder) throws {
            let values = try PatchJSON.strictContainer(decoder, allowed: ["slot", "address", "identifier", "name"])
            let identifier = try values.field(String.self, "identifier")
            value = .effect(slot: try values.field(Int.self, "slot"), address: try values.field(UInt64.self, "address"),
                            identifier: identifier, name: try values.optionalField(String.self, "name") ?? identifier)
        }
    }

    /// Everything that can be judged without the sound catalog and without rasterising.
    func validate() -> [String] {
        var problems: [String] = []
        if !PatchKitText.isPlainText(name, maximum: PatchKitLimits.maximumNameCharacters) {
            problems.append("name must be 1–\(PatchKitLimits.maximumNameCharacters) characters without control characters")
        }
        if !PatchKitText.isPlainText(summary, maximum: InstrumentPresetV6.maximumSummaryCharacters, allowEmpty: true) {
            problems.append("summary must be at most \(InstrumentPresetV6.maximumSummaryCharacters) characters without control characters")
        }
        if !(1...127).contains(velocity) { problems.append("velocity \(velocity) is outside 1–127") }
        if channels.isEmpty || channels.count > PatchKitLimits.maximumChannels {
            problems.append("channels: need 1–\(PatchKitLimits.maximumChannels), found \(channels.count)")
        }
        // A controller-only patch has no scanner region (the product keeps one empty layer then).
        let controllerOnly = pad != nil || !midiSources.isEmpty
        if (regions.isEmpty && !controllerOnly) || regions.count > PatchKitLimits.maximumRegions {
            problems.append(controllerOnly ? "regions: at most \(PatchKitLimits.maximumRegions), found \(regions.count)"
                                           : "regions: need 1–\(PatchKitLimits.maximumRegions), found \(regions.count) (without regions a patch needs a pad or MIDI source)")
        }
        let channelIDs = PatchRecipe.channelProblems(channels, allowsArpeggiator: true, into: &problems)
        problems.append(contentsOf: playArea.kitProblems())
        let sceneIDs = scenes.map(\.id)
        var regionIDs = Set<String>()
        for (index, region) in regions.enumerated() {
            let at = "regions[\(index)] (\(region.id))"
            if !PatchKitText.isHandle(region.id) {
                problems.append("regions[\(index)]: id \"\(region.id)\" must be 1–48 letters, digits, '.', '_' or '-', starting with a letter or digit")
            } else if !regionIDs.insert(region.id).inserted {
                problems.append("\(at): duplicate region id")
            }
            if let label = region.label, !PatchKitText.isPlainText(label, maximum: PatchKitLimits.maximumLabelCharacters) {
                problems.append("\(at): label must be 1–\(PatchKitLimits.maximumLabelCharacters) characters")
            }
            problems.append(contentsOf: region.shape.kitProblems(transform: region.transform).map { "\(at): shape \($0)" })
            if let channel = region.channel, !channelIDs.contains(channel) {
                problems.append("\(at): channel \"\(channel)\" is not defined in channels")
            }
            if PatchColor.parse(region.color) == nil {
                problems.append("\(at): color \"\(region.color)\" must look like #D4820A (# and six hex digits)")
            }
            if let velocity = region.velocity, !(1...127).contains(velocity) {
                problems.append("\(at): velocity \(velocity) is outside 1–127")
            }
            // The kind rules again here: the recipe value is public and may be
            // changed after reading, and the compiler relies on them.
            if region.play.isScene {
                if region.channel != nil { problems.append("\(at): a scene switch takes no \"channel\" — it plays no sound") }
            } else if region.channel == nil {
                problems.append("\(at): needs a \"channel\"")
            }
            if case .notes = region.play {} else {
                if !region.notes.isEmpty { problems.append("\(at): \"note\"/\"notes\" belong to play kind \"notes\" only") }
                if region.velocity != nil { problems.append("\(at): \"velocity\" belongs to play kind \"notes\" only") }
            }
            switch region.play {
            case .notes:
                if region.notes.isEmpty || region.notes.count > PatchKitLimits.maximumNotesPerBand {
                    problems.append("\(at): need 1–\(PatchKitLimits.maximumNotesPerBand) notes, found \(region.notes.count)")
                }
                problems.append(contentsOf: PatchRecipe.noteProblems(region.notes, at: at))
            case let .scale(scale, root, from, to, degrees, _, transition):
                problems.append(contentsOf: Self.scaleProblems(scale, root: root, from: from, to: to, at: at))
                if transition == .toggle { problems.append("\(at): a scale cannot toggle — use legato, retrigger or hold") }
                if !degrees.isFinite { problems.append("\(at): directionDegrees must be a finite number") }
            case let .control(target, from, to, degrees, curve):
                if !degrees.isFinite { problems.append("\(at): directionDegrees must be a finite number") }
                problems.append(contentsOf: controlProblems(target, from: from, to: to, curve: curve, channel: region.channel, at: at))
            case let .scene(action, dwell):
                if !(0...Self.maximumDwellMs).contains(dwell) {
                    problems.append("\(at): dwellMs \(dwell) must lie in 0–\(Self.maximumDwellMs)")
                }
                if case .scene(let id) = action, !sceneIDs.contains(id) {
                    problems.append("\(at): scene \"\(id)\" is not defined in scenes (or use \"next\"/\"previous\")")
                }
            }
        }
        // Scenes: deterministic order (next/previous), a start scene, known regions.
        var seenScenes = Set<String>()
        for scene in scenes {
            if !PatchKitText.isHandle(scene.id) { problems.append("scene id \"\(scene.id)\" must be a handle (letters, digits, '.', '_', '-')") }
            else if !seenScenes.insert(scene.id).inserted { problems.append("scene \"\(scene.id)\": duplicate scene id") }
            if !PatchKitText.isPlainText(scene.name, maximum: PatchKitLimits.maximumLabelCharacters) {
                problems.append("scene \"\(scene.id)\": name must be 1–\(PatchKitLimits.maximumLabelCharacters) characters")
            }
            for id in scene.regions where !regionIDs.contains(id) { problems.append("scene \"\(scene.id)\": region \"\(id)\" does not exist") }
            if Set(scene.regions).count != scene.regions.count { problems.append("scene \"\(scene.id)\": a region is listed twice") }
            for id in scene.regions where regions.first(where: { $0.id == id })?.play.isScene == true {
                problems.append("scene \"\(scene.id)\": \"\(id)\" switches scenes and is always reachable — do not list it in a scene")
            }
        }
        switch (scenes.isEmpty, startScene) {
        case (true, let start?): problems.append("startScene \"\(start)\" given but there are no scenes")
        case (false, nil): problems.append("scenes need a \"startScene\" — the scene that plays after loading")
        case (false, let start?) where !sceneIDs.contains(start): problems.append("startScene \"\(start)\" is not defined in scenes")
        default: break
        }
        if scenes.isEmpty, regions.contains(where: { $0.play.isScene }) {
            problems.append("a scene switch region needs scenes to switch between")
        }
        problems.append(contentsOf: controllerProblems(channelIDs: channelIDs, sceneIDs: Set(sceneIDs)))
        problems.append(contentsOf: arpeggiatorProblems())
        return problems
    }
}

extension PatchRecipeV3.Play {
    var isScene: Bool { if case .scene = self { return true }; return false }
}
