import SwiftUI
import Combine
import PlanariumApplication
import PlanariumControllerCore
import PlanariumDomain
import PlanariumKit

/// What an assignment plays, in the inspector's words.
enum ControllerAssignmentKind: String, CaseIterable {
    case note, scale, chord, control, scene, tap, vibration, variation
    var title: String {
        switch self {
        case .note: return "Note"
        case .scale: return "Scale"
        case .chord: return "Chord"
        case .control: return "Controller (CC)"
        case .scene: return "Scene switch"
        case .tap: return "Tap tempo"
        case .vibration: return "Vibration"
        case .variation: return "Chord variation"
        }
    }
    var symbol: String {
        switch self {
        case .note: return "music.note"
        case .scale: return "music.note.list"
        case .chord: return "pianokeys"
        case .control: return "slider.horizontal.3"
        case .scene: return "rectangle.stack"
        case .tap: return "hand.tap"
        case .vibration: return "waveform.path"
        case .variation: return "wand.and.stars"
        }
    }
}

/// What an assignment card edits, the same for the game controller and a MIDI
/// controller source. `zone` exists only for positional pad elements;
/// `impulse` limits notes to Hold and Toggle (a press without a release).
struct AssignmentCardValue: Equatable {
    var name: String
    var color: SpatialLayerColor
    var isActive: Bool
    var routing: SpatialRouting
    var zone: ControllerZone?
    var impulse = false
    /// The pad part it plays (nil for a MIDI source): a stick or touchpad gets a
    /// direction pointer, a trigger a pitch bend that rests unbent.
    var element: ControllerElement? = nil
}

/// The message a continuous control sends (STICKFLÄCHE S1).
enum ControlMessage: String, CaseIterable {
    case cc, pitchBend, pressure
    var title: String {
        switch self { case .cc: return "Controller (CC)"; case .pitchBend: return "Pitch bend"; case .pressure: return "Aftertouch" }
    }
    var symbol: String {
        switch self { case .cc: return "slider.horizontal.3"; case .pitchBend: return "arrow.up.and.down.square"; case .pressure: return "hand.point.down" }
    }
}

/// Pure editing rules of the inspector, kept out of the view for tests.
enum ControllerAssignmentEditing {
    static func kind(of assignment: ControllerLayer) -> ControllerAssignmentKind { kind(of: assignment.routing) }
    static func kind(of card: AssignmentCardValue) -> ControllerAssignmentKind { kind(of: card.routing) }
    static func kind(of routing: SpatialRouting) -> ControllerAssignmentKind {
        if case .sceneSwitch = routing.target { return .scene }
        if case .tempoTap = routing.target { return .tap }
        if case .controllerHaptic = routing.target { return .vibration }
        if case .chordVariation = routing.target { return .variation }
        switch routing.program {
        case .scale, .randomScale: return .scale
        case .chord: return .chord
        case .constant, .continuous, .programChange: return .control
        case .singleNote: return routing.target.isNoteTarget ? .note : .control
        }
    }

    /// The kinds the header offers for a part: a scale needs a position, a tap
    /// a press; a jolt (an impulse) plays no vibration and no chord variation.
    static func offers(_ kind: ControllerAssignmentKind, on element: ControllerElement) -> Bool {
        switch kind {
        case .scale: return element.isPositional
        case .tap: return !element.isPositional
        case .vibration, .variation: return element != .shake
        default: return true
        }
    }

    /// A fresh assignment for an element: buttons play a note, triggers and
    /// sticks send a controller unless asked otherwise.
    static func make(_ element: ControllerElement, kind: ControllerAssignmentKind, output: ControllerAssistantOutput,
                     color: SpatialLayerColor) -> ControllerLayer {
        var assignment = ControllerLayer(name: element.displayName, color: color, element: element,
                                              routing: .init(target: .midiNote(channel: 0), program: .constant(0)))
        assignment.routing = routing(kind, element: element, output: output, keeping: nil)
        return assignment
    }

    static func routing(_ kind: ControllerAssignmentKind, element: ControllerElement, output: ControllerAssistantOutput,
                        keeping old: SpatialRouting?) -> SpatialRouting {
        let id = old?.id ?? UUID()
        let note: SpatialRoutingTarget, cc: SpatialRoutingTarget
        switch output {
        case let .audioUnit(strip, channel):
            note = .audioUnitNote(channel: channel, stripID: strip); cc = .audioUnitCC(channel: channel, controller: 74, stripID: strip)
        case let .midi(channel):
            note = .midiNote(channel: channel); cc = .midiCC(channel: channel, controller: 74)
        }
        // A jolt is an impulse without a release: its notes toggle.
        let transition: SpatialNoteTransition = element == .shake ? .toggle : element.isPositional ? .legato : .retrigger
        switch kind {
        case .note: return .init(id: id, target: note, program: .singleNote(note: 60, velocity: 100, transition: transition))
        case .scale: return .init(id: id, target: note, program: .scale(rootMIDINote: 60, lowestMIDINote: 60, highestMIDINote: 72, scale: .major,
                                                                         directionDegrees: 90, ascending: true, transition: .legato))
        case .chord: return .init(id: id, target: note, program: .chord(notes: [60, 64, 67], velocity: 96, transition: transition))
        case .control:
            let program: SpatialValueProgram = element.kind == .button ? .constant(1) : .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)
            return .init(id: id, target: cc, program: program)
        case .scene:
            // Fires once per press; no output channel, the play queue switches.
            return .init(id: id, target: .sceneSwitch(action: .next, dwellSeconds: 0), program: .constant(1))
        case .tap:
            // Taps once per press (TAP, format 13); no output channel.
            return .init(id: id, target: .tempoTap, program: .constant(1))
        case .vibration:
            // The pad vibrates while it plays (G3, format 14): a button at a fixed
            // strength, a trigger or stick by how far it moves.
            let program: SpatialValueProgram = element.kind == .button ? .constant(0.7) : .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)
            return .init(id: id, target: .controllerHaptic, program: program)
        case .variation:
            // Never added directly: the inspector collects a valid draft first (ChordVariationDraft).
            return .init(id: id, target: .chordVariation(kind: .sus4, targetLayers: []), program: .constant(1))
        }
    }

    /// The scene a press selects, in the inspector's words.
    static func sceneTitle(_ action: SpatialSceneSwitchAction, scenes: [SpatialScene]) -> String {
        switch action {
        case .next: return "Next scene"
        case .previous: return "Previous scene"
        case .scene(let id): return scenes.first { $0.id == id }.map { "Scene: \($0.name)" } ?? "Scene: missing"
        }
    }

    static func output(of target: SpatialRoutingTarget) -> ControllerAssistantOutput {
        let channel = target.midiChannel ?? 0
        if let strip = target.stripID { return .audioUnit(stripID: strip, channel: channel) }
        return .midi(channel: channel)
    }

    /// Moves the routing to another output, keeping what it plays (an
    /// arpeggiator control becomes the strip's CC 74).
    static func retarget(_ target: SpatialRoutingTarget, to output: ControllerAssistantOutput) -> SpatialRoutingTarget {
        // A pitch bend or aftertouch stays what it is on another output (S1: it
        // used to become a note because it has no controller number).
        if let message = message(of: target), message != .cc {
            switch output {
            case let .audioUnit(strip, channel): return make(message, channel: channel, stripID: strip, controller: 74)
            case let .midi(channel): return make(message, channel: channel, stripID: nil, controller: 74)
            }
        }
        var controller = target.ccNumber
        switch target { case .midiEffectParameter, .audioUnitParameter: controller = 74; default: break }
        switch (output, controller) {
        case let (.audioUnit(strip, channel), nil): return .audioUnitNote(channel: channel, stripID: strip)
        case let (.audioUnit(strip, channel), cc?): return .audioUnitCC(channel: channel, controller: cc, stripID: strip)
        case let (.midi(channel), nil): return .midiNote(channel: channel)
        case let (.midi(channel), cc?): return .midiCC(channel: channel, controller: cc)
        }
    }

    /// The message a control target sends; nil for notes and everything else.
    static func message(of target: SpatialRoutingTarget) -> ControlMessage? {
        switch target {
        case .midiCC, .audioUnitCC: return .cc
        case .midiPitchBend, .audioUnitPitchBend: return .pitchBend
        case .midiChannelPressure, .audioUnitChannelPressure: return .pressure
        default: return nil
        }
    }

    static func make(_ message: ControlMessage, channel: UInt8, stripID: UUID?, controller: UInt8) -> SpatialRoutingTarget {
        switch (message, stripID) {
        case let (.cc, strip?): return .audioUnitCC(channel: channel, controller: controller, stripID: strip)
        case (.cc, nil): return .midiCC(channel: channel, controller: controller)
        case let (.pitchBend, strip?): return .audioUnitPitchBend(channel: channel, stripID: strip)
        case (.pitchBend, nil): return .midiPitchBend(channel: channel)
        case let (.pressure, strip?): return .audioUnitChannelPressure(channel: channel, stripID: strip)
        case (.pressure, nil): return .midiChannelPressure(channel: channel)
        }
    }

    /// Switches a control to another message on the same channel and strip; a
    /// CC keeps its number, a pitch bend or aftertouch coming back to CC gets
    /// CC 74 (they store no number, Codex S1a). A
    /// pitch bend on a trigger plays 0.5…1, so the trigger at rest bends nothing;
    /// on a stick or touchpad it plays 0…1 linear, so the centre is unbent
    /// (Codex S1: a curve moves the centre to 0.25/0.75). nil = no change.
    static func setting(_ message: ControlMessage, on routing: SpatialRouting, element: ControllerElement?) -> SpatialRouting? {
        guard let current = self.message(of: routing.target), current != message, let channel = routing.target.midiChannel else { return nil }
        var next = routing
        next.target = make(message, channel: channel, stripID: routing.target.stripID, controller: routing.target.ccNumber ?? 74)
        if message == .pitchBend, case let .continuous(_, _, degrees, curve, span) = routing.program {
            if element?.kind == .trigger { next.program = .continuous(minimum: 0.5, maximum: 1, directionDegrees: degrees, curve: curve) }
            if element?.isPositional == true { next.program = neutralBend(degrees: degrees, span: span) }
        }
        return next
    }

    /// A stick's pitch bend at rest bends nothing: the full axis plays 0…1 linear
    /// (centre neutral), a half-axis or radial sweep starts at the neutral middle
    /// (Codex S1b: its rest is the first endpoint).
    static func neutralBend(degrees: Double, span: SpatialValueSpan?) -> SpatialValueProgram {
        span == nil ? .continuous(minimum: 0, maximum: 1, directionDegrees: degrees, curve: .linear)
                    : .continuous(minimum: 0.5, maximum: 1, directionDegrees: degrees, curve: .linear, span: span)
    }

    /// Full axis, half axis from the centre, or the distance in any direction
    /// (STICKFLÄCHE S1b, format 15); a pitch bend stays neutral at rest.
    static func settingSpan(_ span: SpatialValueSpan?, _ routing: SpatialRouting) -> SpatialValueProgram {
        guard case let .continuous(minimum, maximum, degrees, curve, current) = routing.program, current != span else { return routing.program }
        if message(of: routing.target) == .pitchBend { return neutralBend(degrees: degrees, span: span) }
        return .continuous(minimum: minimum, maximum: maximum, directionDegrees: degrees, curve: curve, span: span)
    }

    /// A curve on a stick's pitch bend would move its centre off neutral; only
    /// linear is offered there.
    static func offersCurve(_ curve: SpatialValueCurve, target: SpatialRoutingTarget, element: ControllerElement?) -> Bool {
        curve == .linear || !(message(of: target) == .pitchBend && element?.isPositional == true)
    }

    /// The stick direction a drag points to, 0° right, 90° up, in 5° steps;
    /// nil near the centre. `dx` to the right, `dy` upwards.
    static func directionDegrees(dx: Double, dy: Double) -> Double? {
        guard hypot(dx, dy) >= 4 else { return nil }
        let degrees = (atan2(dy, dx) * 180 / .pi / 5).rounded() * 5
        return (degrees + 360).truncatingRemainder(dividingBy: 360)
    }

    static func settingDirection(_ degrees: Double, _ program: SpatialValueProgram) -> SpatialValueProgram {
        guard case let .continuous(minimum, maximum, _, curve, span) = program else { return program }
        return .continuous(minimum: minimum, maximum: maximum, directionDegrees: degrees, curve: curve, span: span)
    }

    static func settingCurve(_ curve: SpatialValueCurve, _ program: SpatialValueProgram) -> SpatialValueProgram {
        guard case let .continuous(minimum, maximum, degrees, _, span) = program else { return program }
        return .continuous(minimum: minimum, maximum: maximum, directionDegrees: degrees, curve: curve, span: span)
    }

    /// The notes a keyboard shows for a note or chord program; nil for any other.
    static func keyboardNotes(of program: SpatialValueProgram) -> [Int]? {
        switch program {
        case let .singleNote(note, _, _): return [note]
        case let .chord(notes, _, _): return notes
        default: return nil
        }
    }

    /// Owner 21.11.2026 (notes and chords on a keyboard): a click on the
    /// keyboard of a single note moves it there; on a chord it adds or removes
    /// that note. A chord keeps at least one note; notes stay inside 0…127,
    /// sorted. nil = no change.
    static func applyingKeyboard(_ selected: Set<Int>, to program: SpatialValueProgram) -> SpatialValueProgram? {
        let notes = selected.filter { (0...127).contains($0) }
        switch program {
        case let .singleNote(note, velocity, transition):
            guard let next = notes.subtracting([note]).sorted().first else { return nil }
            return .singleNote(note: next, velocity: velocity, transition: transition)
        case let .chord(old, velocity, transition):
            let sorted = notes.sorted()
            guard !sorted.isEmpty, sorted != old else { return nil }
            return .chord(notes: sorted, velocity: velocity, transition: transition)
        default: return nil
        }
    }

    /// The octave a note keyboard opens at: the one holding the lowest note (C−1 = octave −1).
    static func keyboardOctave(showing notes: [Int]) -> Int {
        min(max(Int(floor(Double(notes.min() ?? 60) / 12)) - 1, -1), PianoKeyboardModel.highestOctave)
    }

    static func withVelocity(_ velocity: Int, _ program: SpatialValueProgram) -> SpatialValueProgram? {
        let value = UInt8(min(127, max(1, velocity)))
        switch program {
        case let .singleNote(note, old, transition): return old == value ? nil : .singleNote(note: note, velocity: value, transition: transition)
        case let .chord(notes, old, transition): return old == value ? nil : .chord(notes: notes, velocity: value, transition: transition)
        default: return nil
        }
    }

    static func noteName(_ number: Int) -> String {
        let names = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
        return "\(names[((number % 12) + 12) % 12])\(number / 12 - 1)"
    }
}

/// How far sticks and triggers must move before they play. These values are
/// shared by all sticks or all triggers of the pad; every rule keeps the layout
/// valid (`release ≤ start`, both inside 5…90 %), so the compiler never rejects
/// an edit made here.
enum ControllerFeelEditing {
    static let percentRange = 5...90
    static func percent(_ value: Double) -> Int { Int((value * 100).rounded()) }
    static func clamped(_ percent: Int) -> Double { Double(min(percentRange.upperBound, max(percentRange.lowerBound, percent))) / 100 }

    static func settingStickStart(_ layout: ControllerDocument, percent: Int) -> ControllerDocument {
        var next = layout
        next.enterRadius = clamped(percent)
        next.exitRadius = min(next.exitRadius, next.enterRadius)
        return next
    }
    static func settingStickRelease(_ layout: ControllerDocument, percent: Int) -> ControllerDocument {
        var next = layout
        next.exitRadius = min(clamped(percent), next.enterRadius)
        return next
    }
    static func settingTriggerThreshold(_ layout: ControllerDocument, percent: Int) -> ControllerDocument {
        var next = layout
        next.triggerThreshold = clamped(percent)
        return next
    }
    static func settingSectorHysteresis(_ layout: ControllerDocument, degrees: Int) -> ControllerDocument {
        var next = layout
        next.sectorHysteresisDegrees = Double(min(45, max(0, degrees)))
        return next
    }
    /// Output range of a continuous control in MIDI steps; low above high inverts.
    static func settingRange(_ program: SpatialValueProgram, low: Int? = nil, high: Int? = nil) -> SpatialValueProgram {
        guard case let .continuous(minimum, maximum, degrees, curve, span) = program else { return program }
        let lowValue = low.map { Double(min(127, max(0, $0))) / 127 } ?? minimum
        let highValue = high.map { Double(min(127, max(0, $0))) / 127 } ?? maximum
        guard lowValue != highValue else { return program }
        return .continuous(minimum: lowValue, maximum: highValue, directionDegrees: degrees, curve: curve, span: span)
    }
}

/// Dead zones of the selected element's kind (shared by both sticks or both triggers).
struct ControllerFeelEditor: View {
    @ObservedObject var instrument: SpatialInstrumentRuntimeModel
    let element: ControllerElement

    var body: some View {
        let layout = instrument.document.controller
        VStack(alignment: .leading, spacing: 2) {
            switch element.kind {
            case .stick:
                Stepper("Starts at \(ControllerFeelEditing.percent(layout.enterRadius)) %", value: Binding(
                    get: { ControllerFeelEditing.percent(layout.enterRadius) },
                    set: { apply(ControllerFeelEditing.settingStickStart(layout, percent: $0)) }), in: ControllerFeelEditing.percentRange, step: 5)
                    .help("How far a stick must leave the middle before it plays")
                Stepper("Releases below \(ControllerFeelEditing.percent(layout.exitRadius)) %", value: Binding(
                    get: { ControllerFeelEditing.percent(layout.exitRadius) },
                    set: { apply(ControllerFeelEditing.settingStickRelease(layout, percent: $0)) }), in: ControllerFeelEditing.percentRange, step: 5)
                    .help("Below this the stick stops playing; lower than the start, so it does not flicker")
                Stepper("Sector margin \(Int(layout.sectorHysteresisDegrees))°", value: Binding(
                    get: { Int(layout.sectorHysteresisDegrees) },
                    set: { apply(ControllerFeelEditing.settingSectorHysteresis(layout, degrees: $0)) }), in: 0...45)
                    .help("How far past a sector border the stick must move before the next sector plays")
                Text("Applies to both sticks").font(.caption2).foregroundColor(.secondary)
            case .trigger:
                Stepper("Plays from \(ControllerFeelEditing.percent(layout.triggerThreshold)) %", value: Binding(
                    get: { ControllerFeelEditing.percent(layout.triggerThreshold) },
                    set: { apply(ControllerFeelEditing.settingTriggerThreshold(layout, percent: $0)) }), in: ControllerFeelEditing.percentRange, step: 5)
                    .help("How far a trigger must be pulled before it plays")
                Text("Applies to both triggers").font(.caption2).foregroundColor(.secondary)
            case .button, .surface:
                EmptyView()
            }
        }
        .font(.caption)
        .accessibilityIdentifier("controller.feel")
    }

    private func apply(_ layout: ControllerDocument) {
        guard layout != instrument.document.controller else { return }
        instrument.setControllerLayout(layout, name: "Controller feel")
    }
}

extension SpatialRoutingTarget {
    var isNoteTarget: Bool {
        switch self {
        case .midiNote, .audioUnitNote: return true
        default: return false
        }
    }
    var ccNumber: UInt8? {
        switch self {
        case let .midiCC(_, controller), let .audioUnitCC(_, controller, _): return controller
        default: return nil
        }
    }
}

/// Assignments of one selected element: kind, output, what it plays, color.
struct ControllerAssignmentInspector: View {
    @ObservedObject var instrument: SpatialInstrumentRuntimeModel
    let stage: ControllerStageModel
    let element: ControllerElement
    var display: PerformanceDisplayModel? = nil
    /// Scrolls the enclosing scroll view (the card's) to a layer card; the
    /// reader must wrap that real ScrollView, so the card hands it in.
    var scrollTo: ((UUID) -> Void)? = nil
    @State private var conflicts: [UUID: OutputConflict] = [:]
    /// A chord variation being drafted on this element (never in the document until applied).
    @State private var variationDraft: ChordVariationDraft?
    @State private var draftRevision: SpatialDocumentRevision?
    /// The connected gamepad's family, for its names; changes only on (dis)connect.
    @State private var family: ControllerFamily?
    /// A layer just added with the symbols above: the card scrolls to it.
    @State private var added: UUID?

    private var assignments: [ControllerLayer] { instrument.document.controller.layers.filter { $0.element == element } }

    var body: some View {
        content
            .onChange(of: assignments.map(\.id)) { ids in
                guard let added, ids.contains(added) else { return }
                self.added = nil
                scrollTo?(added)
            }
            .onAppear { family = display?.frame?.controller.deviceFamily }
            // A draft belongs to its element: choosing another one discards it (Codex V3b B).
            .onChange(of: element) { _ in variationDraft = nil; draftRevision = nil }
            .onReceive(display.map { $0.$frame.map { $0?.controller.deviceFamily }.removeDuplicates().eraseToAnyPublisher() }
                       ?? Empty().eraseToAnyPublisher()) { next in if next != family { family = next } }
    }

    @ViewBuilder private var content: some View {
        let _ = ViewEvaluationProbe.current?.record("controller.inspectorBody")
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(element.displayName(on: family)).font(.headline)
                Spacer()
                if element.isPositional {
                    Button { stage.selection.openZones(element) } label: { Image(systemName: "circle.grid.cross") }
                        .buttonStyle(.borderless).help("Zones: place the layers on the enlarged surface")
                        .accessibilityLabel("Zones of \(element.displayName)").accessibilityIdentifier("controller.zones.open")
                    Divider().frame(height: 14)
                }
                ForEach(ControllerAssignmentKind.allCases, id: \.self) { kind in
                    if ControllerAssignmentEditing.offers(kind, on: element) {
                        Button { add(kind) } label: { Image(systemName: kind.symbol) }
                            .buttonStyle(.borderless).help("Add: \(kind.title)").accessibilityLabel("Add: \(kind.title)")
                    }
                }
            }
            if !element.isPresent(on: family) {
                Label("Not on this controller · its layers stay and play again on a DualSense", systemImage: "nosign")
                    .font(.caption2).foregroundColor(.orange).accessibilityIdentifier("controller.element.absent")
            }
            if element.kind == .stick || element.kind == .trigger {
                ControllerFeelEditor(instrument: instrument, element: element)
            }
            if (element == .l2 || element == .r2) && (family == nil || family == .dualSense) {
                Label("Adaptive trigger: the upper layer sets the feel · a sweep resists, a press clicks at its threshold",
                      systemImage: "hand.point.up.left").font(.caption2).foregroundColor(.secondary)
                    .accessibilityIdentifier("controller.trigger.feel")
            }
            ControllerComponentExtras(instrument: instrument, stage: stage, element: element, display: display)
            if variationDraft?.element == element, let draftRevision {
                ChordVariationDraftEditor(instrument: instrument, draft: $variationDraft, startedAt: draftRevision)
            }
            if assignments.isEmpty && variationDraft == nil {
                Text("No assignment · add one with the symbols above").font(.caption).foregroundColor(.secondary)
            }
            ForEach(assignments) { assignment in
                if let upper = instrument.document.controller.outrankedBy[assignment.id],
                   let name = instrument.document.controller.layers.first(where: { $0.id == upper })?.name {
                    Label("Same target as \(name) above · while both are played, \(name) wins", systemImage: "arrow.up.square")
                        .font(.caption2).foregroundColor(.orange)
                }
                if assignment.isLocked {
                    Label("\(assignment.name) is locked · unlock it in the layer list to edit", systemImage: "lock.fill")
                        .font(.caption2).foregroundColor(.secondary)
                }
                AssignmentCard(instrument: instrument,
                    card: .init(name: assignment.name, color: assignment.color, isActive: assignment.isActive, routing: assignment.routing,
                                zone: assignment.element.isPositional ? assignment.zone : nil, impulse: assignment.element == .shake, element: assignment.element),
                    conflict: conflicts[assignment.id] ?? stage.conflicts[assignment.id],
                    update: { card in
                        var next = assignment
                        next.name = card.name; next.color = card.color; next.isActive = card.isActive; next.routing = card.routing
                        if let zone = card.zone { next.zone = zone }
                        if next != assignment { instrument.updateControllerAssignment(next) }
                    },
                    remove: { instrument.removeControllerAssignment(assignment.id) })
                    .disabled(assignment.isLocked)
                    .overlay(RoundedRectangle(cornerRadius: 8)
                        .stroke(StageTheme.amber, lineWidth: stage.selection.layerID == assignment.id ? 2 : 0))
                    .id(assignment.id)
                if !assignment.isLocked, variationDraft?.layerID != assignment.id,
                   let draft = ChordVariationDraft.editing(assignment, in: instrument.document.controller) {
                    Button { startDraft(draft) } label: { Label("Edit variation", systemImage: "pencil") }
                        .buttonStyle(.borderless).font(.caption).help("Change the kind, the chords it varies and their roots")
                        .accessibilityIdentifier("controller.variation.edit")
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.04)))
        .accessibilityIdentifier("controller.inspector")
        .onReceive(stage.$conflicts) { if $0 != conflicts { conflicts = $0 } }
    }

    private func startDraft(_ draft: ChordVariationDraft) {
        draftRevision = instrument.document.revision
        variationDraft = draft
    }

    private func add(_ kind: ControllerAssignmentKind) {
        if kind == .variation {
            startDraft(.adding(on: element, in: instrument.document.controller))
            return
        }
        let used = instrument.document.controller.layers.map(\.color)
        let color = SpatialLayerColor.palette.first { !used.contains($0) } ?? .orange
        let strip = instrument.document.channels.first { $0.instrument != nil }
        let output: ControllerAssistantOutput = strip.map { .audioUnit(stripID: $0.id, channel: 0) } ?? .midi(channel: 0)
        let layer = ControllerAssignmentEditing.make(element, kind: kind, output: output, color: color)
        added = layer.id
        instrument.updateControllerAssignment(layer)
    }
}

/// One assignment's card: name, on/off, output, what it plays, color.
struct AssignmentCard<Accessory: View>: View {
    @ObservedObject var instrument: SpatialInstrumentRuntimeModel
    let assignment: AssignmentCardValue
    let conflict: OutputConflict?
    let update: (AssignmentCardValue) -> Void
    let remove: () -> Void
    /// An extra line under the name (a MIDI source shows its learned address).
    let accessory: Accessory
    /// The octave the note keyboard shows after the player moved it.
    @State private var keyboardOctave: Int?

    init(instrument: SpatialInstrumentRuntimeModel, card: AssignmentCardValue, conflict: OutputConflict?,
         update: @escaping (AssignmentCardValue) -> Void, remove: @escaping () -> Void,
         @ViewBuilder accessory: () -> Accessory) {
        self.instrument = instrument; self.assignment = card; self.conflict = conflict
        self.update = update; self.remove = remove; self.accessory = accessory()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: ControllerAssignmentEditing.kind(of: assignment).symbol)
                TextField("Name", text: Binding(get: { assignment.name }, set: { name in change { $0.name = name } }))
                    .textFieldStyle(.roundedBorder).frame(minWidth: 80, maxWidth: .infinity)
                Toggle(isOn: Binding(get: { assignment.isActive }, set: { on in change { $0.isActive = on } })) {
                    Image(systemName: "power")
                }.toggleStyle(.button).help(assignment.isActive ? "Active" : "Inactive")
                Button { remove() } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help("Remove assignment")
            }
            accessory
            // Output on its own line: long target names fit the sidebar.
            Group {
                switch assignment.routing.target {
                case .sceneSwitch: sceneMenu
                case .chordVariation: EmptyView()  // no output of its own: it varies chords
                case .tempoTap: EmptyView()  // no output of its own: it taps the tempo
                case .controllerHaptic: EmptyView()  // the pad's own motor
                default: outputMenu
                }
            }
            programEditor
            // The zone gets its own line: the card fits the sidebar width.
            if assignment.zone != nil { zoneMenu }
            HStack(spacing: 3) {
                ForEach(Array(SpatialLayerColor.palette.prefix(12).enumerated()), id: \.offset) { _, color in
                    Circle().fill(Color(red: color.red, green: color.green, blue: color.blue))
                        .frame(width: 14, height: 14)
                        .overlay(Circle().stroke(Color.white, lineWidth: color == assignment.color ? 2 : 0))
                        .onTapGesture { change { $0.color = color } }
                }
            }
            if let conflict {
                Label(conflict.owner == .audition ? "Silent: this strip is reserved for the audition keyboard"
                      : "Silent: the \(conflict.owner == .scanner ? "scanner" : "other source") already plays this output", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundColor(.orange)
            }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).stroke(Color(red: assignment.color.red, green: assignment.color.green, blue: assignment.color.blue).opacity(0.6)))
    }

    private func change(_ edit: (inout AssignmentCardValue) -> Void) {
        var next = assignment; edit(&next)
        guard next != assignment else { return }
        update(next)
    }

    private var outputMenu: some View {
        let current = ControllerAssignmentEditing.output(of: assignment.routing.target)
        let strips = instrument.document.channels
        let title: String = {
            if case let .midiEffectParameter(strip, _, parameter) = assignment.routing.target {
                return "\(strips.first { $0.id == strip }?.name ?? "Strip") · Arp \(parameter.title)"
            }
            if case let .audioUnitParameter(target) = assignment.routing.target {
                let place = target.insertID.flatMap { id in strips.first { $0.id == target.stripID }?.inserts.firstIndex { $0.id == id } }
                    .map { "Insert \($0 + 1)" } ?? (target.insertID == nil ? "Instrument" : "Insert missing")
                return "\(strips.first { $0.id == target.stripID }?.name ?? "Strip") · \(place) · \(target.displayName)"
            }
            switch current {
            case let .audioUnit(strip, channel): return "\(strips.first { $0.id == strip }?.name ?? "Strip") · Ch \(channel + 1)"
            case let .midi(channel): return "MIDI · Ch \(channel + 1)"
            }
        }()
        return Menu(title) {
            ForEach(strips) { strip in
                Button(strip.name) { change { $0.routing.target = ControllerAssignmentEditing.retarget($0.routing.target, to: .audioUnit(stripID: strip.id, channel: $0.routing.target.midiChannel ?? 0)) } }
            }
            let arps = strips.compactMap { strip in strip.midiEffects.first { $0.kind == .arpeggiator && !$0.bypassed }.map { (strip, $0) } }
            if ControllerAssignmentEditing.kind(of: assignment) == .control && !arps.isEmpty {
                Menu("Arpeggiator") {
                    ForEach(arps, id: \.1.id) { strip, slot in
                        ForEach(ArpeggiatorModulationTarget.allCases, id: \.self) { parameter in
                            Button("\(strip.name) · \(parameter.title)") {
                                change { $0.routing.target = .midiEffectParameter(stripID: strip.id, slotID: slot.id, parameter: parameter) }
                            }
                        }
                    }
                }
            }
            // P-A: a parameter of an insert effect (filter sweep, reverb amount …).
            let effects = strips.flatMap { strip -> [(InstrumentChannel, Int, InstrumentInsert, [AudioUnitParameterDescriptor])] in
                guard let host = instrument.audio.host(for: strip.id) else { return [] }
                return strip.inserts.enumerated().compactMap { index, insert in
                    guard let loaded = host.inserts[insert.id], loaded.identity == insert.plugin.identity, !loaded.parameters.isEmpty else { return nil }
                    return (strip, index, insert, loaded.parameters)
                }
            }
            if ControllerAssignmentEditing.kind(of: assignment) == .control && !effects.isEmpty {
                Menu("Effect parameter") {
                    ForEach(effects, id: \.2.id) { strip, index, insert, parameters in
                        Menu("\(strip.name) · Insert \(index + 1)") {
                            ForEach(parameters, id: \.self) { parameter in
                                Button(parameter.displayName) {
                                    change { $0.routing.target = .audioUnitParameter(.init(
                                        component: insert.plugin.identity, address: parameter.address, identifier: parameter.identifier,
                                        displayName: parameter.displayName, stripID: strip.id, insertID: insert.id)) }
                                }
                            }
                        }
                    }
                }
            }
            Button("MIDI output") { change { $0.routing.target = ControllerAssignmentEditing.retarget($0.routing.target, to: .midi(channel: $0.routing.target.midiChannel ?? 0)) } }
            // An arpeggiator setting or an AU parameter has no MIDI channel.
            if assignment.routing.target.midiChannel != nil { Divider() }
            if assignment.routing.target.midiChannel != nil { channelMenu }
        }.frame(maxWidth: .infinity, alignment: .leading).help("Output and channel")
    }

    private var channelMenu: some View {
            Menu("Channel") {
                ForEach(0..<16, id: \.self) { channel in
                    Button("Channel \(channel + 1)") {
                        change {
                            let output: ControllerAssistantOutput
                            switch ControllerAssignmentEditing.output(of: $0.routing.target) {
                            case let .audioUnit(strip, _): output = .audioUnit(stripID: strip, channel: UInt8(channel))
                            case .midi: output = .midi(channel: UInt8(channel))
                            }
                            $0.routing.target = ControllerAssignmentEditing.retarget($0.routing.target, to: output)
                        }
                    }
                }
            }
    }

    private var sceneMenu: some View {
        let scenes = instrument.document.scenes
        let current: SpatialSceneSwitchAction = {
            if case .sceneSwitch(let action, _) = assignment.routing.target { return action }
            return .next
        }()
        func set(_ action: SpatialSceneSwitchAction) { change { $0.routing.target = .sceneSwitch(action: action, dwellSeconds: 0) } }
        return Menu(ControllerAssignmentEditing.sceneTitle(current, scenes: scenes)) {
            Button("Next scene") { set(.next) }
            Button("Previous scene") { set(.previous) }
            if !scenes.isEmpty { Divider() }
            ForEach(scenes) { scene in Button(scene.name) { set(.scene(scene.id)) } }
        }.fixedSize().help(scenes.isEmpty ? "The preset has no scenes yet" : "Which scene a press selects")
    }

    /// Where on the surface the layer plays, as a summary; it is set on the
    /// stick surface (owner 21.11.2026: the sector menu was too awkward).
    private var zoneMenu: some View {
        let title: String = {
            if case let .sector(index, count) = assignment.zone { return "Sector \(index + 1) of \(count)" }
            if case let .segment(index, count, inner, outer) = assignment.zone {
                let distance = "\(Int((inner * 100).rounded()))–\(Int((outer * 100).rounded())) %"
                return count == 1 ? "Ring \(distance)" : "Field \(index + 1) of \(count) · \(distance)"
            }
            return "Whole surface"
        }()
        return Label(title, systemImage: "circle.grid.cross").font(.caption).foregroundColor(.secondary)
            .help("Where on the surface this layer plays · set it with the Zones button above")
            .accessibilityIdentifier("controller.zone.summary")
    }

    /// The keyboard of a note or chord (owner 21.11.2026): click a key to play
    /// that note; on a chord a click adds or removes it.
    @ViewBuilder private var noteKeyboard: some View {
        if let notes = ControllerAssignmentEditing.keyboardNotes(of: assignment.routing.program) {
            PianoKeyboardView(
                model: Binding(
                    // Octave −1 holds MIDI 0…11 (Codex 21.11.2026): every MIDI note is reachable.
                    get: { PianoKeyboardModel(octave: keyboardOctave ?? ControllerAssignmentEditing.keyboardOctave(showing: notes),
                                              selectedNotes: Set(notes), minimumOctave: -1) },
                    set: { model in
                        keyboardOctave = model.octave
                        if let next = ControllerAssignmentEditing.applyingKeyboard(model.selectedNotes, to: assignment.routing.program) {
                            change { $0.routing.program = next }
                        }
                    }),
                velocity: Binding(
                    get: { if case let .singleNote(_, v, _) = assignment.routing.program { return Double(v) }
                           if case let .chord(_, v, _) = assignment.routing.program { return Double(v) }
                           return 100 },
                    set: { value in
                        if let next = ControllerAssignmentEditing.withVelocity(Int(value.rounded()), assignment.routing.program) {
                            change { $0.routing.program = next }
                        }
                    }),
                transition: .constant(.retrigger), supportsNoteTransition: false)
            .accessibilityIdentifier("controller.note.keyboard")
        }
    }

    @ViewBuilder private var programEditor: some View {
        switch assignment.routing.program {
        case let .singleNote(note, velocity, transition):
            HStack {
                Text(ControllerAssignmentEditing.noteName(note)).font(.body.monospacedDigit().weight(.semibold))
                    .accessibilityIdentifier("controller.note.name")
                Spacer(minLength: 4)
                transitionMenu(transition) { t in .singleNote(note: note, velocity: velocity, transition: t) }
            }
            noteKeyboard
        case let .chord(notes, velocity, transition):
            HStack {
                Text(notes.map(ControllerAssignmentEditing.noteName).joined(separator: " · "))
                    .font(.body.monospacedDigit().weight(.semibold)).lineLimit(1).truncationMode(.tail)
                    .help("Click keys to add or remove chord notes").accessibilityIdentifier("controller.chord.names")
                Spacer(minLength: 4)
                transitionMenu(transition) { t in .chord(notes: notes, velocity: velocity, transition: t) }
            }
            noteKeyboard
        case let .scale(root, low, high, scale, degrees, ascending, transition):
            HStack {
                Picker("", selection: Binding(get: { scale }, set: { next in
                    change { $0.routing.program = .scale(rootMIDINote: root, lowestMIDINote: low, highestMIDINote: high, scale: next, directionDegrees: degrees, ascending: ascending, transition: transition) } })) {
                    ForEach(SpatialScale.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.frame(maxWidth: 140)
                Stepper("From \(ControllerAssignmentEditing.noteName(low))", value: Binding(get: { low }, set: { next in
                    let shift = next - low
                    guard (0...127).contains(high + shift) else { return }
                    change { $0.routing.program = .scale(rootMIDINote: root + shift, lowestMIDINote: next, highestMIDINote: high + shift, scale: scale, directionDegrees: degrees, ascending: ascending, transition: transition) } }), in: 0...127)
            }
        case let .continuous(minimum, maximum, degrees, curve, span):
            if ControllerAssignmentEditing.message(of: assignment.routing.target) != nil { messagePicker }
            HStack {
                ccStepper
                Stepper("\(Int((minimum * 127).rounded()))", value: Binding(get: { Int((minimum * 127).rounded()) }, set: { next in
                    change { $0.routing.program = ControllerFeelEditing.settingRange($0.routing.program, low: next) } }), in: 0...127)
                    .help("First endpoint")
                Text("…").foregroundColor(.secondary)
                Stepper("\(Int((maximum * 127).rounded()))", value: Binding(get: { Int((maximum * 127).rounded()) }, set: { next in
                    change { $0.routing.program = ControllerFeelEditing.settingRange($0.routing.program, high: next) } }), in: 0...127)
                    .help("Second endpoint: where the pointer's direction leads")
                Button { change { $0.routing.program = .continuous(minimum: maximum, maximum: minimum, directionDegrees: degrees, curve: curve, span: span) } } label: {
                    Image(systemName: "arrow.left.arrow.right")
                }.buttonStyle(.borderless).help("Invert the range")
            }
            HStack(spacing: 10) {
                if assignment.element?.isPositional == true { spanPicker(span) }
                if assignment.element?.isPositional == true, span != .radial {
                    StickDirectionDial(degrees: degrees) { next in change { $0.routing.program = ControllerAssignmentEditing.settingDirection(next, $0.routing.program) } }
                        .help("Drag the pointer: the direction that raises the value (\(Int(degrees))°)")
                        .accessibilityIdentifier("controller.direction")
                }
                curvePicker(curve)
                Spacer(minLength: 0)
            }
        case .constant where ControllerAssignmentEditing.kind(of: assignment) == .variation:
            Text(variationSummary).font(.caption).foregroundColor(.secondary).lineLimit(2)
                .accessibilityIdentifier("controller.variation.summary")
        case .constant where ControllerAssignmentEditing.kind(of: assignment) == .scene:
            Text("Switches once per press").font(.caption).foregroundColor(.secondary)
        case .constant where ControllerAssignmentEditing.kind(of: assignment) == .tap:
            Text("Each press taps the tempo, like the T key").font(.caption).foregroundColor(.secondary)
        case let .constant(value) where ControllerAssignmentEditing.kind(of: assignment) == .vibration:
            Stepper("Strength \(Int((value * 100).rounded())) %", value: Binding(get: { Int((value * 100).rounded()) }, set: { next in
                change { $0.routing.program = .constant(Double(min(100, max(5, next))) / 100) } }), in: 5...100, step: 5)
                .help("How strongly the pad vibrates while the button is held")
        case let .constant(value):
            HStack {
                ccStepper
                Stepper("Value \(Int(value * 127))", value: Binding(get: { Int(value * 127) }, set: { next in
                    change { $0.routing.program = .constant(Double(min(127, max(0, next))) / 127) } }), in: 0...127)
            }
        default:
            Text("Edited in the layer inspector format").font(.caption).foregroundColor(.secondary)
        }
    }

    /// "sus4 · varies C, F while held" from the stored targets (by id).
    private var variationSummary: String {
        guard case let .chordVariation(kind, targets) = assignment.routing.target else { return "" }
        let names = targets.compactMap { id in instrument.document.controller.layers.first { $0.id == id }?.name }
        return ChordVariationPresentation.name(kind) + " · varies " + names.joined(separator: ", ") + " while held"
    }

    @ViewBuilder private var ccStepper: some View {
        switch assignment.routing.target {
        case .midiEffectParameter, .audioUnitParameter: EmptyView()
        case .controllerHaptic: Text("Strength").font(.caption).foregroundColor(.secondary)
        case .midiPitchBend, .audioUnitPitchBend, .midiChannelPressure, .audioUnitChannelPressure: EmptyView()
        default: plainCCStepper
        }
    }

    /// CC, pitch bend or aftertouch as pictograms (owner: no dropdowns).
    private var messagePicker: some View {
        let current = ControllerAssignmentEditing.message(of: assignment.routing.target)
        return HStack(spacing: 4) {
            ForEach(ControlMessage.allCases, id: \.self) { message in
                Button {
                    change { card in
                        if let next = ControllerAssignmentEditing.setting(message, on: card.routing, element: card.element) { card.routing = next }
                    }
                } label: {
                    Image(systemName: message.symbol).frame(width: 22, height: 18)
                        .foregroundColor(current == message ? StageTheme.amberBright : .secondary)
                }.buttonStyle(.borderless).help(message.title).accessibilityLabel(message.title)
            }
            Text(current?.title ?? "").font(.caption).foregroundColor(.secondary)
        }
    }

    /// Full axis, from the centre, or by distance (STICKFLÄCHE S1b) as pictograms.
    private func spanPicker(_ current: SpatialValueSpan?) -> some View {
        let options: [(SpatialValueSpan?, String, String)] = [
            (nil, "arrow.up.and.down", "Whole axis: one side plays the first value, the other the second, the centre lies between (with a curve, off the middle)"),
            (.halfAxis, "arrow.up", "From the centre: rest plays the first value, pushing in the pointer's direction the second"),
            (.radial, "circle.circle", "By distance: rest plays the first value, the rim the second, in any direction"),
        ]
        return VStack(spacing: 2) {
            ForEach(options, id: \.1) { option in
                Button { change { $0.routing.program = ControllerAssignmentEditing.settingSpan(option.0, $0.routing) } } label: {
                    Image(systemName: option.1).frame(width: 20, height: 14)
                        .foregroundColor(current == option.0 ? StageTheme.amberBright : .secondary)
                }.buttonStyle(.borderless).help(option.2).accessibilityLabel(option.2)
            }
        }
    }

    private func curvePicker(_ current: SpatialValueCurve) -> some View {
        HStack(spacing: 4) {
            // A loaded curve stays visible even where it is no longer offered (Codex S1a).
            ForEach(SpatialValueCurve.allCases.filter { $0 == current || ControllerAssignmentEditing.offersCurve($0, target: assignment.routing.target, element: assignment.element) },
                    id: \.self) { curve in
                Button { change { $0.routing.program = ControllerAssignmentEditing.settingCurve(curve, $0.routing.program) } } label: {
                    CurveGlyph(curve: curve).stroke(current == curve ? StageTheme.amberBright : Color.secondary, lineWidth: 1.5)
                        .frame(width: 18, height: 14).padding(2)
                }.buttonStyle(.borderless)
                .help(ControllerAssignmentEditing.offersCurve(curve, target: assignment.routing.target, element: assignment.element)
                      ? (curve == .linear ? "Even response" : curve == .easeIn ? "Fine at the start, fast at the end" : "Fast at the start, fine at the end")
                      : "This curve moves the stick's centre off neutral · choose the straight line")
                .accessibilityLabel("Curve \(curve.rawValue)")
            }
        }
    }

    private var plainCCStepper: some View {
        let cc = Int(assignment.routing.target.ccNumber ?? 74)
        return Stepper("CC \(cc)", value: Binding(get: { cc }, set: { next in
            let number = UInt8(min(119, max(1, next)))
            change {
                switch $0.routing.target {
                case let .midiCC(channel, _): $0.routing.target = .midiCC(channel: channel, controller: number)
                case let .audioUnitCC(channel, _, strip): $0.routing.target = .audioUnitCC(channel: channel, controller: number, stripID: strip)
                default: break
                }
            } }), in: 1...119).help("Controller number (CC0/32 and 120–127 belong to the note owner)")
    }

    private func transitionMenu(_ current: SpatialNoteTransition, _ make: @escaping (SpatialNoteTransition) -> SpatialValueProgram) -> some View {
        let options: [(SpatialNoteTransition, String, String)] = [
            (.retrigger, "Play while held", "hand.tap"), (.holdUntilNext, "Hold until next", "pin"), (.toggle, "Toggle", "repeat.1"),
        ].filter { !assignment.impulse || $0.0 != .retrigger }
        return HStack(spacing: 2) {
            ForEach(options, id: \.1) { option in
                Button { change { $0.routing.program = make(option.0) } } label: {
                    Image(systemName: option.2).foregroundColor(current == option.0 ? StageTheme.amberBright : .secondary)
                }.buttonStyle(.borderless).help(option.1)
            }
        }
    }
}

extension AssignmentCard where Accessory == EmptyView {
    init(instrument: SpatialInstrumentRuntimeModel, card: AssignmentCardValue, conflict: OutputConflict?,
         update: @escaping (AssignmentCardValue) -> Void, remove: @escaping () -> Void) {
        self.init(instrument: instrument, card: card, conflict: conflict, update: update, remove: remove) { EmptyView() }
    }
}

/// The response curve as a tiny graph (low left, high right).
struct CurveGlyph: Shape {
    let curve: SpatialValueCurve
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for step in 0...12 {
            let x = Double(step) / 12
            let y: Double
            switch curve {
            case .linear: y = x
            case .easeIn: y = x * x
            case .easeOut: y = 1 - pow(1 - x, 2)
            }
            let point = CGPoint(x: rect.minX + rect.width * x, y: rect.maxY - rect.height * y)
            step == 0 ? path.move(to: point) : path.addLine(to: point)
        }
        return path
    }
}

/// The stick direction that raises a continuous value: drag the pointer around
/// the stick circle (STICKFLÄCHE S1). 0° right, 90° up, as the pad reads it.
struct StickDirectionDial: View {
    let degrees: Double
    let set: (Double) -> Void
    private let size: CGFloat = 44
    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.6), lineWidth: 1)
            Path { path in
                let centre = CGPoint(x: size / 2, y: size / 2)
                let radians = degrees * .pi / 180
                path.move(to: centre)
                path.addLine(to: CGPoint(x: centre.x + cos(radians) * (size / 2 - 3), y: centre.y - sin(radians) * (size / 2 - 3)))
            }.stroke(StageTheme.amberBright, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            Circle().fill(StageTheme.amberBright).frame(width: 6, height: 6)
                .offset(x: cos(degrees * .pi / 180) * (size / 2 - 3), y: -sin(degrees * .pi / 180) * (size / 2 - 3))
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
            let dx = Double(drag.location.x - size / 2), dy = Double(size / 2 - drag.location.y)
            if let next = ControllerAssignmentEditing.directionDegrees(dx: dx, dy: dy), next != degrees { set(next) }
        })
    }
}

