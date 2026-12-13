import Foundation
import PlanariumDomain
import PlanariumMusicCore
import PlanariumControllerCore

/// Version 3, W3: the game controller and the MIDI sources a preset brings.
/// Fields exist only where the product evaluates them:
/// - pad scale on a stick or the touchpad runs **clockwise around** the element
///   from `startDegrees` (mathematical: 0° right, 90° up); on a trigger it runs
///   along the travel; a button has no scale.
/// - pad control on a stick or the touchpad projects on `axisDegrees`; a trigger
///   uses its travel; a button sends `to` while pressed and `from` after release.
/// - MIDI controls and scales follow the received value (`continuous`); a
///   switched control sends `to` while held and `from` after release. MIDI has
///   no angles. A key's played velocity is used, never a fixed one.
/// - Controller assignments are not part of scenes; they may switch scenes,
///   at once on the press (no dwell).
/// The MIDI source `id` is the stable key the Mac binds a device to: renaming,
/// reordering or changing assignments keeps the binding.
extension PatchRecipeV3 {
    public enum ControllerPlay: Equatable, Sendable {
        case notes(Transition)
        case scale(scale: String, root: PatchNoteToken, from: PatchNoteToken, to: PatchNoteToken,
                   startDegrees: Double?, ascending: Bool, transition: Transition)
        case control(target: ControlTarget, from: Double, to: Double, axisDegrees: Double?, curve: String)
        case scene(SceneAction)
        var isScene: Bool { if case .scene = self { return true }; return false }
        var playsNotes: Bool { switch self { case .notes, .scale: return true; default: return false } }
    }
    public struct PadFeel: Equatable, Sendable {
        public var enterRadius, exitRadius, triggerThreshold, sectorHysteresisDegrees: Double
        public static let standard: PadFeel = {
            let base = ControllerDocument()
            return .init(enterRadius: base.enterRadius, exitRadius: base.exitRadius,
                         triggerThreshold: base.triggerThreshold, sectorHysteresisDegrees: base.sectorHysteresisDegrees)
        }()
    }
    public struct PadAssignment: Equatable, Sendable {
        public var id: String
        public var label: String?
        public var element: ControllerElement
        public var zone: ControllerZone
        public var notes: [PatchNoteToken]
        public var channel: String?
        public var color: String
        public var velocity: Int?
        public var play: ControllerPlay
    }
    public struct Pad: Equatable, Sendable {
        public var feel: PadFeel
        public var assignments: [PadAssignment]
    }
    /// Human numbering as on the device: channel 1–16, program 1–128; note and CC 0–127.
    public struct MIDIAddress: Equatable, Sendable {
        public enum Message: Equatable, Sendable { case note(Int), cc(Int), program(Int), pitchBend }
        public var channel: Int
        public var message: Message
    }
    public struct MIDIAssignment: Equatable, Sendable {
        public var id: String
        public var label: String?
        public var address: MIDIAddress
        public var mode: MIDIControlMode
        public var notes: [PatchNoteToken]
        public var channel: String?
        public var color: String
        public var velocity: Int?
        public var play: ControllerPlay
    }
    public struct MIDISource: Equatable, Sendable {
        public var id: String
        public var name: String
        public var assignments: [MIDIAssignment]
    }

    static let maximumPadAssignments = 256

    // MARK: Reading

    struct PadWire: Decodable {
        let value: Pad
        init(from decoder: Decoder) throws {
            let values = try PatchJSON.strictContainer(decoder, allowed: ["feel", "assignments"])
            value = Pad(feel: try values.optionalField(FeelWire.self, "feel")?.value ?? .standard,
                        assignments: try values.field([PadAssignmentWire].self, "assignments").map(\.value))
        }
    }
    private struct FeelWire: Decodable {
        let value: PadFeel
        init(from decoder: Decoder) throws {
            let values = try PatchJSON.strictContainer(decoder, allowed: ["enterRadius", "exitRadius", "triggerThreshold", "sectorHysteresisDegrees"])
            let base = PadFeel.standard
            value = PadFeel(enterRadius: try values.optionalField(Double.self, "enterRadius") ?? base.enterRadius,
                            exitRadius: try values.optionalField(Double.self, "exitRadius") ?? base.exitRadius,
                            triggerThreshold: try values.optionalField(Double.self, "triggerThreshold") ?? base.triggerThreshold,
                            sectorHysteresisDegrees: try values.optionalField(Double.self, "sectorHysteresisDegrees") ?? base.sectorHysteresisDegrees)
        }
    }
    private struct ZoneWire: Decodable {
        let value: ControllerZone
        init(from decoder: Decoder) throws {
            let values = try PatchJSON.strictContainer(decoder, allowed: ["index", "count"])
            value = .sector(index: try values.field(Int.self, "index"), count: try values.field(Int.self, "count"))
        }
    }
    /// The note fields shared by pad and MIDI assignments: exactly one of note/notes for "notes".
    private static func notes(_ values: KeyedDecodingContainer<PatchKey>, play: ControllerPlay, who: String) throws -> [PatchNoteToken] {
        let single = try values.optionalField(PatchRecipe.NoteWire.self, "note")
        let several = try values.optionalField([PatchRecipe.NoteWire].self, "notes")
        guard case .notes = play else {
            guard single == nil, several == nil else { throw PatchKitError("\(who): \"note\"/\"notes\" belong to play kind \"notes\" only") }
            return []
        }
        switch (single, several) {
        case (let one?, nil): return [one.value]
        case (nil, let many?): return many.map(\.value)
        default: throw PatchKitError("\(who) plays notes and needs exactly one of \"note\" or \"notes\"")
        }
    }
    private struct PadAssignmentWire: Decodable {
        let value: PadAssignment
        init(from decoder: Decoder) throws {
            let values = try PatchJSON.strictContainer(decoder, allowed:
                ["id", "label", "element", "zone", "note", "notes", "channel", "color", "velocity", "play"],
                hints: ["address": "an address belongs to a MIDI source assignment — the pad names an \"element\""])
            let id = try values.field(String.self, "id")
            let elementText = try values.field(String.self, "element")
            guard let element = ControllerElement(rawValue: elementText) else {
                throw PatchKitError("pad assignment \"\(id)\": element \"\(elementText)\" is unknown — use one of \(ControllerElement.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            let play = try values.optionalField(ControllerPlayWire.self, "play")?.value ?? .notes(.legato)
            value = PadAssignment(id: id, label: try values.optionalField(String.self, "label"), element: element,
                                  zone: try values.optionalField(ZoneWire.self, "zone")?.value ?? .whole,
                                  notes: try PatchRecipeV3.notes(values, play: play, who: "pad assignment \"\(id)\""),
                                  channel: try values.optionalField(String.self, "channel"),
                                  color: try values.field(String.self, "color"),
                                  velocity: try values.optionalField(Int.self, "velocity"), play: play)
        }
    }
    struct MIDISourceWire: Decodable {
        let value: MIDISource
        init(from decoder: Decoder) throws {
            let values = try PatchJSON.strictContainer(decoder, allowed: ["id", "name", "assignments"])
            let id = try values.field(String.self, "id")
            value = MIDISource(id: id, name: try values.optionalField(String.self, "name") ?? id,
                               assignments: try values.field([MIDIAssignmentWire].self, "assignments").map(\.value))
        }
    }
    private struct AddressWire: Decodable {
        let value: MIDIAddress
        init(from decoder: Decoder) throws {
            let values = try PatchJSON.strictContainer(decoder, allowed: ["channel", "note", "cc", "program", "pitchBend"])
            let note = try values.optionalField(Int.self, "note"), cc = try values.optionalField(Int.self, "cc")
            let program = try values.optionalField(Int.self, "program"), bend = try values.optionalField(Bool.self, "pitchBend")
            guard [note != nil, cc != nil, program != nil, bend != nil].filter({ $0 }).count == 1 else {
                throw PatchKitError("a MIDI address needs exactly one of \"note\", \"cc\", \"program\" or \"pitchBend\"")
            }
            let message: MIDIAddress.Message
            if let note { message = .note(note) } else if let cc { message = .cc(cc) } else if let program { message = .program(program) }
            else { guard bend == true else { throw PatchKitError("\"pitchBend\" must be true") }; message = .pitchBend }
            value = MIDIAddress(channel: try values.field(Int.self, "channel"), message: message)
        }
    }
    private struct MIDIAssignmentWire: Decodable {
        let value: MIDIAssignment
        init(from decoder: Decoder) throws {
            let values = try PatchJSON.strictContainer(decoder, allowed:
                ["id", "label", "address", "mode", "note", "notes", "channel", "color", "velocity", "play"],
                hints: ["element": "an element belongs to the pad — a MIDI source assignment names an \"address\""])
            let id = try values.field(String.self, "id")
            let address = try values.field(AddressWire.self, "address").value
            let play = try values.optionalField(ControllerPlayWire.self, "play")?.value ?? .notes(.legato)
            let mode: MIDIControlMode
            if let text = try values.optionalField(String.self, "mode") {
                guard let given = MIDIControlMode(rawValue: text) else {
                    throw PatchKitError("MIDI assignment \"\(id)\": mode \"\(text)\" is unknown — use \"gate\", \"impulse\" or \"continuous\"")
                }
                mode = given
            } else {
                switch (address.message, play) {
                case (.note, _): mode = .gate
                case (.program, _): mode = .impulse
                case (.pitchBend, _): mode = .continuous
                case (.cc, .control), (.cc, .scale): mode = .continuous
                case (.cc, _): mode = .gate
                }
            }
            value = MIDIAssignment(id: id, label: try values.optionalField(String.self, "label"), address: address, mode: mode,
                                   notes: try PatchRecipeV3.notes(values, play: play, who: "MIDI assignment \"\(id)\""),
                                   channel: try values.optionalField(String.self, "channel"),
                                   color: try values.field(String.self, "color"),
                                   velocity: try values.optionalField(Int.self, "velocity"), play: play)
        }
    }
    private struct ControllerPlayWire: Decodable {
        let value: ControllerPlay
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
                    ["kind", "scale", "root", "from", "to", "startDegrees", "ascending", "transition"],
                    hints: ["directionDegrees": "on a controller a scale starts at \"startDegrees\" and runs clockwise around the stick or touchpad",
                            "axisDegrees": "\"axisDegrees\" belongs to a control; a scale starts at \"startDegrees\""])
                let t = try transition(try values.optionalField(String.self, "transition"))
                guard t != .toggle else { throw PatchKitError("a scale cannot toggle — use legato, retrigger or hold") }
                let from = try values.field(PatchRecipe.NoteWire.self, "from").value
                value = .scale(scale: try values.field(String.self, "scale"),
                               root: try values.optionalField(PatchRecipe.NoteWire.self, "root")?.value ?? from,
                               from: from, to: try values.field(PatchRecipe.NoteWire.self, "to").value,
                               startDegrees: try values.optionalField(Double.self, "startDegrees"),
                               ascending: try values.optionalField(Bool.self, "ascending") ?? true, transition: t)
            case "control":
                let values = try PatchJSON.strictContainer(decoder, allowed: ["kind", "target", "from", "to", "axisDegrees", "curve"],
                    hints: ["directionDegrees": "on a controller a control projects on \"axisDegrees\" (stick or touchpad only)",
                            "startDegrees": "\"startDegrees\" belongs to a scale; a control uses \"axisDegrees\""])
                value = .control(target: try values.field(PatchRecipeV3.ControlTargetWire.self, "target").value,
                                 from: try values.optionalField(Double.self, "from") ?? 0,
                                 to: try values.optionalField(Double.self, "to") ?? 1,
                                 axisDegrees: try values.optionalField(Double.self, "axisDegrees"),
                                 curve: try values.optionalField(String.self, "curve") ?? "linear")
            case "scene":
                let values = try PatchJSON.strictContainer(decoder, allowed: ["kind", "action"],
                    hints: ["dwellMs": "a controller switches scenes at once on the press; dwellMs belongs to scanner regions"])
                switch try values.field(String.self, "action") {
                case "next": value = .scene(.next)
                case "previous": value = .scene(.previous)
                case let id: value = .scene(.scene(id))
                }
            default:
                throw PatchKitError("play.kind \"\(kind)\" is unknown — use \"notes\", \"scale\", \"control\" or \"scene\"")
            }
        }
    }

    // MARK: Checks

    /// Every rule the builder relies on, also for values changed after reading.
    func controllerProblems(channelIDs: Set<String>, sceneIDs: Set<String>) -> [String] {
        var problems: [String] = []
        func common(_ at: String, label: String?, channel: String?, color: String, play: ControllerPlay, notes: [PatchNoteToken], velocity: Int?) {
            if let label, !PatchKitText.isPlainText(label, maximum: PatchKitLimits.maximumLabelCharacters) {
                problems.append("\(at): label must be 1–\(PatchKitLimits.maximumLabelCharacters) characters")
            }
            if PatchColor.parse(color) == nil { problems.append("\(at): color \"\(color)\" must look like #D4820A (# and six hex digits)") }
            if play.isScene {
                if channel != nil { problems.append("\(at): a scene switch takes no \"channel\" — it plays no sound") }
            } else if let channel {
                if !channelIDs.contains(channel) { problems.append("\(at): channel \"\(channel)\" is not defined in channels") }
            } else { problems.append("\(at): needs a \"channel\"") }
            if case .notes = play {
                if notes.isEmpty || notes.count > PatchKitLimits.maximumNotesPerBand {
                    problems.append("\(at): need 1–\(PatchKitLimits.maximumNotesPerBand) notes, found \(notes.count)")
                }
                problems.append(contentsOf: PatchRecipe.noteProblems(notes, at: at))
                if let velocity, !(1...127).contains(velocity) { problems.append("\(at): velocity \(velocity) is outside 1–127") }
            } else {
                if !notes.isEmpty { problems.append("\(at): \"note\"/\"notes\" belong to play kind \"notes\" only") }
                if velocity != nil { problems.append("\(at): \"velocity\" belongs to play kind \"notes\" only") }
            }
            switch play {
            case .notes: break
            case let .scale(scale, root, from, to, start, _, transition):
                problems.append(contentsOf: Self.scaleProblems(scale, root: root, from: from, to: to, at: at))
                if transition == .toggle { problems.append("\(at): a scale cannot toggle — use legato, retrigger or hold") }
                if let start, !start.isFinite { problems.append("\(at): startDegrees must be a finite number") }
            case let .control(target, from, to, axis, curve):
                problems.append(contentsOf: controlProblems(target, from: from, to: to, curve: curve, channel: channel, at: at))
                if let axis, !axis.isFinite { problems.append("\(at): axisDegrees must be a finite number") }
            case .scene(let action):
                if sceneIDs.isEmpty { problems.append("\(at): a scene switch needs scenes to switch between") }
                if case .scene(let id) = action, !sceneIDs.contains(id) {
                    problems.append("\(at): scene \"\(id)\" is not defined in scenes (or use \"next\"/\"previous\")")
                }
            }
        }

        if let pad {
            let feel = pad.feel
            if !(feel.exitRadius > 0 && feel.enterRadius >= feel.exitRadius && feel.enterRadius < 1) {
                problems.append("pad feel: need 0 < exitRadius ≤ enterRadius < 1")
            }
            if !(feel.triggerThreshold > 0 && feel.triggerThreshold < 1) { problems.append("pad feel: triggerThreshold must lie between 0 and 1") }
            if !(0...45).contains(feel.sectorHysteresisDegrees) { problems.append("pad feel: sectorHysteresisDegrees must lie in 0–45") }
            if pad.assignments.isEmpty || pad.assignments.count > Self.maximumPadAssignments {
                problems.append("pad: need 1–\(Self.maximumPadAssignments) assignments, found \(pad.assignments.count)")
            }
            var ids = Set<String>(), places = Set<String>()
            for assignment in pad.assignments {
                let at = "pad assignment \"\(assignment.id)\""
                if !PatchKitText.isHandle(assignment.id) { problems.append("\(at): id must be a handle (letters, digits, '.', '_', '-')") }
                else if !ids.insert(assignment.id).inserted { problems.append("\(at): duplicate pad assignment id") }
                let element = assignment.element
                if !assignment.zone.isValid { problems.append("\(at): a zone needs 2–16 sectors and an index from 0 below the count") }
                if case .sector = assignment.zone, !element.isPositional {
                    problems.append("\(at): only a stick or the touchpad has sectors — \(element.rawValue) is pressed as a whole")
                }
                if !places.insert("\(element.rawValue) \(assignment.zone)").inserted {
                    problems.append("\(at): \(element.rawValue) \(Self.zoneText(assignment.zone)) is assigned twice")
                }
                common(at, label: assignment.label, channel: assignment.channel, color: assignment.color, play: assignment.play,
                       notes: assignment.notes, velocity: assignment.velocity)
                switch assignment.play {
                case let .scale(_, _, _, _, start, _, _):
                    if element.kind == .button { problems.append("\(at): a button has no position — it would always play the lowest scale note; use a stick, the touchpad or a trigger") }
                    if start != nil, !element.isPositional { problems.append("\(at): startDegrees only works on a stick or the touchpad — a trigger runs along its travel") }
                case let .control(_, _, _, axis, _):
                    if axis != nil, !element.isPositional {
                        problems.append("\(at): axisDegrees only works on a stick or the touchpad — " + (element.kind == .trigger ? "a trigger uses its travel" : "a button sends \"to\" while pressed and \"from\" after release"))
                    }
                default: break
                }
            }
        }

        if midiSources.count > CompiledMIDIControllerLayout.maximumSources {
            problems.append("midiSources: at most \(CompiledMIDIControllerLayout.maximumSources), found \(midiSources.count)")
        }
        var sourceIDs = Set<String>()
        for source in midiSources {
            let who = "MIDI source \"\(source.id)\""
            if !PatchKitText.isHandle(source.id) { problems.append("\(who): id must be a handle (letters, digits, '.', '_', '-')") }
            else if !sourceIDs.insert(source.id).inserted { problems.append("\(who): duplicate MIDI source id") }
            if !PatchKitText.isPlainText(source.name, maximum: PatchKitLimits.maximumLabelCharacters) {
                problems.append("\(who): name must be 1–\(PatchKitLimits.maximumLabelCharacters) characters")
            }
            if source.assignments.isEmpty || source.assignments.count > CompiledMIDIControllerLayout.maximumAssignments {
                problems.append("\(who): need 1–\(CompiledMIDIControllerLayout.maximumAssignments) assignments, found \(source.assignments.count)")
            }
            var ids = Set<String>(), addresses = Set<String>()
            for assignment in source.assignments {
                let at = "\(who) assignment \"\(assignment.id)\""
                if !PatchKitText.isHandle(assignment.id) { problems.append("\(at): id must be a handle (letters, digits, '.', '_', '-')") }
                else if !ids.insert(assignment.id).inserted { problems.append("\(at): duplicate assignment id in this source") }
                let address = assignment.address
                if !(1...16).contains(address.channel) { problems.append("\(at): address channel \(address.channel) is outside 1–16 (the input channel as on the device)") }
                switch address.message {
                case .note(let n) where !(0...127).contains(n): problems.append("\(at): address note \(n) is outside 0–127")
                case .cc(let n) where !(0...127).contains(n): problems.append("\(at): address cc \(n) is outside 0–127")
                case .program(let n) where !(1...128).contains(n): problems.append("\(at): address program \(n) is outside 1–128 (numbered as on the device)")
                default: break
                }
                if !addresses.insert(Self.addressText(address)).inserted {
                    problems.append("\(at): \(Self.addressText(address)) is assigned twice in this source")
                }
                let mode = assignment.mode
                switch (address.message, mode) {
                case (.note, .gate), (.note, .impulse), (.cc, _), (.program, .impulse), (.pitchBend, .continuous): break
                case (.note, .continuous): problems.append("\(at): a key is gate or impulse, never continuous")
                case (.program, _): problems.append("\(at): a program change has no release — use mode \"impulse\"")
                case (.pitchBend, _): problems.append("\(at): pitch bend is a value — use mode \"continuous\"")
                }
                common(at, label: assignment.label, channel: assignment.channel, color: assignment.color, play: assignment.play,
                       notes: assignment.notes, velocity: assignment.velocity)
                if case .note = address.message, assignment.velocity != nil {
                    problems.append("\(at): a key plays with the velocity it is struck with — leave \"velocity\" out")
                }
                switch assignment.play {
                case let .notes(t):
                    if mode == .impulse, t != .hold, t != .toggle { problems.append("\(at): an impulse has no release — notes need transition \"hold\" or \"toggle\"") }
                    if mode == .continuous { problems.append("\(at): notes need a gate or an impulse, not a continuous value") }
                case let .scale(_, _, _, _, start, _, _):
                    if mode != .continuous { problems.append("\(at): a scale follows the received value — use a continuous cc or pitch bend (gate or impulse would always play one note)") }
                    if start != nil { problems.append("\(at): MIDI has no angles — leave startDegrees out") }
                case let .control(_, _, _, axis, _):
                    if axis != nil { problems.append("\(at): MIDI has no angles — leave axisDegrees out") }
                    if mode == .impulse {
                        problems.append("\(at): an impulse has no release — a control would jump back at once; use a gate (held) or a continuous value")
                    }
                case .scene:
                    if mode == .continuous { problems.append("\(at): a scene switch needs a press (gate or impulse), not a continuous value") }
                }
            }
        }
        return problems
    }

    func controlProblems(_ target: ControlTarget, from: Double, to: Double, curve: String, channel: String?, at: String) -> [String] {
        var problems: [String] = []
        if !from.isFinite || !to.isFinite || !(0...1).contains(from) || !(0...1).contains(to) {
            problems.append("\(at): control from/to must lie in 0…1")
        }
        if SpatialValueCurve(rawValue: curve) == nil {
            problems.append("\(at): curve \"\(curve)\" is unknown — use \"linear\", \"easeIn\" or \"easeOut\"")
        }
        switch target {
        case .cc(let number):
            if !(1...119).contains(number) || number == 32 {
                problems.append("\(at): cc \(number) cannot be a control — use 1–119 except 32 (bank select and channel mode messages belong to the notes)")
            }
        case let .effect(slot, _, identifier, name):
            if let channel, let defined = channels.first(where: { $0.id == channel }), !(1...max(1, defined.effects.count)).contains(slot) || defined.effects.isEmpty {
                problems.append("\(at): effect slot \(slot) does not exist — channel \"\(channel)\" has \(defined.effects.count) effect(s), slot 1 is the first")
            }
            if !PatchKitText.isPlainText(identifier, maximum: 255) || !PatchKitText.isPlainText(name, maximum: 255) {
                problems.append("\(at): effect identifier and name must be 1–255 characters")
            }
        case .arpeggiator:
            if let channel, let defined = channels.first(where: { $0.id == channel }), defined.arpeggiator == nil {
                problems.append("\(at): channel \"\(channel)\" has no arpeggiator — add \"arpeggiator\" to the channel")
            }
        case .pitchBend, .pressure: break
        }
        return problems
    }

    static func scaleProblems(_ scale: String, root: PatchNoteToken, from: PatchNoteToken, to: PatchNoteToken, at: String) -> [String] {
        var problems: [String] = []
        let known = SpatialScale(rawValue: scale)
        if known == nil {
            problems.append("\(at): scale \"\(scale)\" is unknown — use one of \(SpatialScale.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        problems.append(contentsOf: PatchRecipe.noteProblems([root], at: "\(at) root"))
        problems.append(contentsOf: PatchRecipe.noteProblems([from], at: "\(at) from"))
        problems.append(contentsOf: PatchRecipe.noteProblems([to], at: "\(at) to"))
        if let low = from.midi, let high = to.midi, low >= high {
            problems.append("\(at): a scale needs \"from\" below \"to\" (an empty or reversed range plays nothing; use ascending false to turn it)")
        } else if let low = from.midi, let high = to.midi, let base = root.midi, let known {
            // Same pitch-class rule as the product; an empty set would play note 0.
            let classes = Set(known.semitoneOffsets.map { (($0 + base) % 12 + 12) % 12 })
            if !(low...high).contains(where: { classes.contains($0 % 12) }) {
                problems.append("\(at): no note of \(scale) on \(root.text) lies between \(from.text) and \(to.text) — widen the range or change the root")
            }
        }
        return problems
    }

    static func zoneText(_ zone: ControllerZone) -> String {
        switch zone {
        case .whole: return "(whole)"
        case let .sector(index, count): return "sector \(index) of \(count)"
        case let .travel(lower, upper): return "travel \(Int((lower * 100).rounded()))–\(Int((upper * 100).rounded()))%"
        case let .segment(index, count, inner, outer):
            return "field \(index) of \(count) at \(Int((inner * 100).rounded()))–\(Int((outer * 100).rounded()))%"
        case let .region(points): return "drawn area of \(points.count) points"
        }
    }
    static func addressText(_ address: MIDIAddress) -> String {
        switch address.message {
        case .note(let n): return "Ch \(address.channel) · Note \(n)"
        case .cc(let n): return "Ch \(address.channel) · CC \(n)"
        case .program(let n): return "Ch \(address.channel) · PC \(n)"
        case .pitchBend: return "Ch \(address.channel) · Pitch Bend"
        }
    }
    /// Product address, converted once after the range check.
    static func productAddress(_ address: MIDIAddress) -> MIDIControlAddress {
        let channel = UInt8(address.channel - 1)
        switch address.message {
        case .note(let n): return .init(channel: channel, message: .note(UInt8(n)))
        case .cc(let n): return .init(channel: channel, message: .controlChange(UInt8(n)))
        case .program(let n): return .init(channel: channel, message: .programChange(UInt8(n - 1)))
        case .pitchBend: return .init(channel: channel, message: .pitchBend)
        }
    }
}
