import SwiftUI
import PlanariumApplication
import PlanariumControllerCore
import PlanariumDomain
import PlanariumMIDI

/// Pure editing rules of MIDI controller assignments, kept out of the view.
enum MIDIAssignmentEditing {
    /// What a source may play: no scale (a MIDI key has no position).
    static let kinds: [ControllerAssignmentKind] = [.note, .chord, .control, .scene, .tap]
    /// What a reading can play: tap tempo needs a press (gate or impulse), never a knob or bend.
    static func kinds(for mode: MIDIControlMode) -> [ControllerAssignmentKind] {
        mode == .continuous ? kinds.filter { $0 != .tap } : kinds
    }

    /// The ways an address can be read.
    static func modes(for address: MIDIControlAddress) -> [MIDIControlMode] {
        switch address.message {
        case .note: return [.gate, .impulse]
        case .controlChange: return [.gate, .impulse, .continuous]
        case .programChange: return [.impulse]
        case .pitchBend: return [.continuous]
        }
    }
    static func title(_ mode: MIDIControlMode) -> String {
        switch mode { case .gate: return "Held"; case .impulse: return "Press"; case .continuous: return "Pedal / knob" }
    }
    static func symbol(_ mode: MIDIControlMode) -> String {
        switch mode { case .gate: return "arrow.down.to.line"; case .impulse: return "bolt"; case .continuous: return "dial.min" }
    }
    static func help(_ mode: MIDIControlMode) -> String {
        switch mode {
        case .gate: return "Plays while the key or switch is held"
        case .impulse: return "One event per press, nothing is held (program change, on-only switch)"
        case .continuous: return "A value from 0 to 127 or pitch bend"
        }
    }

    /// A fresh assignment for a learned press: a held key plays a note, a
    /// press switches to the next scene, a pedal sends a controller.
    static func make(_ address: MIDIControlAddress, mode: MIDIControlMode, output: ControllerAssistantOutput,
                     color: SpatialLayerColor) -> MIDIControlAssignment {
        let kind: ControllerAssignmentKind = mode == .continuous ? .control : mode == .impulse ? .scene : .note
        var assignment = MIDIControlAssignment(name: address.displayName, color: color, address: address, mode: mode,
                                               routing: .init(target: .midiNote(channel: 0), program: .constant(0)))
        assignment.routing = routing(kind, mode: mode, output: output, keeping: nil)
        return assignment
    }

    static func routing(_ kind: ControllerAssignmentKind, mode: MIDIControlMode, output: ControllerAssistantOutput,
                        keeping old: SpatialRouting?) -> SpatialRouting {
        let id = old?.id ?? UUID()
        let note: SpatialRoutingTarget, cc: SpatialRoutingTarget
        switch output {
        case let .audioUnit(strip, channel):
            note = .audioUnitNote(channel: channel, stripID: strip); cc = .audioUnitCC(channel: channel, controller: 74, stripID: strip)
        case let .midi(channel):
            note = .midiNote(channel: channel); cc = .midiCC(channel: channel, controller: 74)
        }
        // A press without a release can only hold or toggle a note.
        let transition: SpatialNoteTransition = mode == .impulse ? .holdUntilNext : .retrigger
        switch kind {
        case .note, .scale: return .init(id: id, target: note, program: .singleNote(note: 60, velocity: 100, transition: transition))
        case .chord: return .init(id: id, target: note, program: .chord(notes: [60, 64, 67], velocity: 96, transition: transition))
        case .control:
            let program: SpatialValueProgram = mode == .continuous ? .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear) : .constant(1)
            return .init(id: id, target: cc, program: program)
        case .scene: return .init(id: id, target: .sceneSwitch(action: .next, dwellSeconds: 0), program: .constant(1))
        case .tap: return .init(id: id, target: .tempoTap, program: .constant(1))
        // A MIDI source has no variation engine and does not drive the pad's motor
        // (both refused by its compiler); never offered there.
        case .variation, .vibration: return .init(id: id, target: note, program: .singleNote(note: 60, velocity: 100, transition: transition))
        }
    }

    /// Another reading of the same address keeps what it plays where it can:
    /// the receiver (CC number, AU or arpeggiator parameter, bend, pressure)
    /// stays, only the value program changes; a note becomes a controller
    /// only when the new reading is a pedal (Codex 2e-1 C).
    static func setting(_ mode: MIDIControlMode, on assignment: MIDIControlAssignment) -> MIDIControlAssignment {
        var next = assignment
        next.mode = mode
        let output = ControllerAssignmentEditing.output(of: assignment.routing.target)
        let kind = ControllerAssignmentEditing.kind(of: assignment.routing)
        switch (mode, assignment.routing.program) {
        case (.continuous, .continuous): break
        case (.continuous, _) where kind == .control:
            next.routing.program = .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)
        case (.continuous, _): next.routing = routing(.control, mode: mode, output: output, keeping: assignment.routing)
        case (_, .continuous): next.routing.program = .constant(1)
        case (.impulse, .singleNote(let n, let v, .retrigger)): next.routing.program = .singleNote(note: n, velocity: v, transition: .holdUntilNext)
        case (.impulse, .chord(let notes, let v, .retrigger)): next.routing.program = .chord(notes: notes, velocity: v, transition: .holdUntilNext)
        default: break
        }
        return next
    }

    /// The first output that sounds: the first strip with an instrument,
    /// otherwise the MIDI output.
    static func defaultOutput(_ document: InstrumentDocument) -> ControllerAssistantOutput {
        document.channels.first { $0.instrument != nil }.map { .audioUnit(stripID: $0.id, channel: 0) } ?? .midi(channel: 0)
    }
}

/// Settings tab "MIDI Controllers" (stage 2e-1): the instrument's MIDI
/// controller sources. The sources and what they play are in the preset;
/// which device plays each one is chosen on this Mac.
struct MIDIControllersSettingsView: View {
    @ObservedObject var instrument: SpatialInstrumentRuntimeModel
    @ObservedObject var inputs: MIDIControllerInputModel
    @ObservedObject var stage: ControllerStageModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("MIDI Controllers").font(.headline)
                    Spacer()
                    Button { _ = instrument.addMIDIController(name: "MIDI controller \(instrument.document.midiControllers.count + 1)") } label: {
                        Image(systemName: "plus")
                    }.help("Add a MIDI controller source")
                        .disabled(instrument.document.midiControllers.count >= CompiledMIDIControllerLayout.maximumSources)
                }
                Text("Keys, switches and pedals of a MIDI device play assignments like the game controller. The preset keeps what they play; the device is chosen on this Mac.")
                    .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                if instrument.document.midiControllers.isEmpty {
                    Text("No MIDI controller · add one with +").font(.caption).foregroundColor(.secondary)
                }
                ForEach(instrument.document.midiControllers) { layout in
                    MIDIControllerSourceCard(instrument: instrument, inputs: inputs, stage: stage, layout: layout)
                }
            }.padding(20)
        }.frame(minWidth: 360, idealWidth: 520, maxWidth: .infinity, minHeight: 420, alignment: .topLeading)
        // Learning belongs to this page: leaving it ends a waiting attempt.
        .onDisappear { inputs.cancelLearning() }
    }
}

struct MIDIControllerSourceCard: View {
    @ObservedObject var instrument: SpatialInstrumentRuntimeModel
    @ObservedObject var inputs: MIDIControllerInputModel
    @ObservedObject var stage: ControllerStageModel
    let layout: MIDIControllerLayout

    private var status: MIDIControllerInputModel.Status { inputs.status[layout.id] ?? .unbound }
    private var learningHere: Bool { inputs.learning == layout.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(statusColor).frame(width: 9, height: 9).help(statusText)
                TextField("Name", text: Binding(get: { layout.name }, set: { instrument.renameMIDIController(layout.id, to: $0) }))
                    .textFieldStyle(.roundedBorder).frame(minWidth: 100, maxWidth: .infinity)
                Button { instrument.removeMIDIController(layout.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help("Remove this MIDI controller source")
            }
            inputMenu
            HStack(spacing: 6) {
                Button { learnNew() } label: {
                    Image(systemName: learningHere ? "ear.trianglebadge.exclamationmark" : "ear.badge.waveform")
                        .foregroundColor(learningHere ? StageTheme.amberBright : .primary)
                }.help(learningHere ? "Waiting for a press · click to cancel" : "Learn: press a key or move a pedal on the device")
                    .disabled(status != .connected)
                Text(learningHere ? "Press a key or move a pedal …" : statusText).font(.caption).foregroundColor(.secondary)
            }
            if layout.assignments.isEmpty {
                Text("No assignment · learn one with the ear").font(.caption).foregroundColor(.secondary)
            }
            ForEach(layout.assignments) { assignment in
                AssignmentCard(instrument: instrument,
                    card: .init(name: assignment.name, color: assignment.color, isActive: assignment.isActive,
                                routing: assignment.routing, zone: nil, impulse: assignment.mode == .impulse),
                    conflict: stage.midiConflicts[layout.sourceID]?[assignment.id],
                    update: { card in
                        var next = assignment
                        next.name = card.name; next.color = card.color; next.isActive = card.isActive; next.routing = card.routing
                        if next != assignment { instrument.updateMIDIAssignment(next, in: layout.id) }
                    },
                    remove: { instrument.removeMIDIAssignment(assignment.id, in: layout.id) }) {
                    MIDIAssignmentAddressLine(instrument: instrument, inputs: inputs, source: layout.id, assignment: assignment)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.04)))
        .accessibilityIdentifier("midiController.source")
    }

    private var statusColor: Color {
        switch status { case .connected: return .green; case .missing, .reservedForAudition: return .orange; case .unbound: return .secondary }
    }
    private var statusText: String {
        switch status {
        case .connected: return "Connected"
        case .missing: return "Device not found"
        case .unbound: return "No device chosen on this Mac"
        case .reservedForAudition: return "Used by the audition keyboard"
        }
    }

    private var inputMenu: some View {
        let available = inputs.availableInputs()
        let binding = inputs.bindings[layout.id]
        let title = binding.map { b in available.first { $0.id == b.uniqueID }?.name ?? "\(b.name) (missing)" } ?? "Choose a MIDI input"
        return Menu(title) {
            ForEach(available, id: \.id) { input in Button(input.name) { inputs.bind(layout.id, to: input) } }
            if available.isEmpty { Text("No MIDI input found") }
            if binding != nil {
                Divider()
                Button("None") { inputs.unbind(layout.id) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).help("Which MIDI input plays this source on this Mac")
    }

    private func learnNew() {
        if learningHere { inputs.cancelLearning(); return }
        let id = layout.id
        inputs.learn(id) { [weak instrument] address, mode in
            guard let instrument, let layout = instrument.document.midiControllers.first(where: { $0.id == id }) else { return }
            if let existing = layout.assignments.first(where: { $0.address == address }) {
                // The same key again: no second assignment, show the existing one.
                instrument.setControllerNotice("\(address.displayName) already plays “\(existing.name)”")
                return
            }
            let used = layout.assignments.map(\.color)
            let color = SpatialLayerColor.palette.first { !used.contains($0) } ?? .orange
            instrument.updateMIDIAssignment(MIDIAssignmentEditing.make(address, mode: mode,
                output: MIDIAssignmentEditing.defaultOutput(instrument.document), color: color), in: id)
        }
    }
}

/// The learned address of one assignment, how it is read, and what it plays.
struct MIDIAssignmentAddressLine: View {
    @ObservedObject var instrument: SpatialInstrumentRuntimeModel
    @ObservedObject var inputs: MIDIControllerInputModel
    let source: UUID
    let assignment: MIDIControlAssignment

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(assignment.address.displayName).font(.caption.monospacedDigit())
                Button { relearn() } label: { Image(systemName: "ear") }
                    .buttonStyle(.borderless).help("Learn this assignment's key again")
                    .disabled(inputs.status[source] != .connected)
                Spacer()
                ForEach(MIDIAssignmentEditing.modes(for: assignment.address), id: \.self) { mode in
                    Button { set(MIDIAssignmentEditing.setting(mode, on: assignment)) } label: {
                        Image(systemName: MIDIAssignmentEditing.symbol(mode))
                            .foregroundColor(assignment.mode == mode ? StageTheme.amberBright : .secondary)
                    }.buttonStyle(.borderless).help("\(MIDIAssignmentEditing.title(mode)): \(MIDIAssignmentEditing.help(mode))")
                }
            }
            HStack(spacing: 6) {
                ForEach(MIDIAssignmentEditing.kinds(for: assignment.mode), id: \.self) { kind in
                    let current = ControllerAssignmentEditing.kind(of: assignment.routing) == kind
                    Button {
                        var next = assignment
                        next.routing = MIDIAssignmentEditing.routing(kind, mode: assignment.mode,
                            output: ControllerAssignmentEditing.output(of: assignment.routing.target), keeping: assignment.routing)
                        set(next)
                    } label: {
                        Image(systemName: kind.symbol).foregroundColor(current ? StageTheme.amberBright : .secondary)
                    }.buttonStyle(.borderless).help("Plays: \(kind.title)")
                }
            }
        }
    }

    private func set(_ next: MIDIControlAssignment) {
        guard next != assignment else { return }
        instrument.updateMIDIAssignment(next, in: source)
    }
    private func relearn() {
        let id = assignment.id, source = source
        inputs.learn(source) { [weak instrument] address, mode in
            guard let instrument, let layout = instrument.document.midiControllers.first(where: { $0.id == source }),
                  var next = layout.assignments.first(where: { $0.id == id }) else { return }
            next.address = address
            if !MIDIAssignmentEditing.modes(for: address).contains(next.mode) { next = MIDIAssignmentEditing.setting(mode, on: next) }
            instrument.updateMIDIAssignment(next, in: source)
        }
    }
}
