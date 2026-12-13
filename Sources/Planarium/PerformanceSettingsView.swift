import SwiftUI
import PlanariumMIDI
import PlanariumPresets
import PlanariumApplication

struct PerformanceSettingsView: View {
    @ObservedObject var footswitch: PanicFootswitchModel
    @ObservedObject var presets: PresetControlModel
    var sources: () -> [MIDITargetDescription]
    var stage: StageNavigationModel? = nil
    var audition: AuditionKeyboardInputModel? = nil
    var body: some View {
        ScrollView { content }
    }
    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            Toggle("Reopen last preset", isOn: $presets.reopenLastPreset)
                .help("Restore the last preset, scene and newer unsaved recovery on startup")
            Divider()
            Text("Panic Footswitch").font(.headline)
            Picker("MIDI source", selection: Binding(get: { footswitch.sourceID }, set: { footswitch.selectSource($0) })) {
                Text("None").tag(Int32(0))
                let available = sources()
                if footswitch.sourceID != 0 && !available.contains(where: { $0.id == footswitch.sourceID }) {
                    Text("Missing source (\(footswitch.sourceID))").tag(footswitch.sourceID)
                }
                ForEach(available, id: \.id) { source in Text(source.name).tag(source.id) }
            }
            HStack {
                Button { footswitch.learn() } label: { Image(systemName: "ear.badge.waveform") }.help("Learn the next Note On, controller press or program change").disabled(footswitch.sourceID == 0)
                Button { footswitch.clear() } label: { Image(systemName: "trash") }.help("Clear the learned footswitch")
                Text(footswitch.status).accessibilityLabel("Footswitch status: \(footswitch.status)")
            }
            if let trigger = footswitch.trigger {
                Text("Channel \(Int(trigger.status & 0x0f) + 1) · \(trigger.status & 0xf0 == 0x90 ? "Note \(trigger.number)" : trigger.status & 0xf0 == 0xc0 ? "PC \(Int(trigger.number) + 1)" : "CC \(trigger.number)")")
                    .font(.caption).foregroundColor(.secondary)
            }
            if let notice = presets.notice { Text(notice).font(.caption).foregroundColor(.secondary) }
            if let stage {
                Divider()
                StageNavigationSettings(stage: stage, footswitch: footswitch)
            }
            if let audition {
                Divider()
                AuditionKeyboardSettings(audition: audition)
            }
        }.padding(20).frame(minWidth: 300, idealWidth: 500, alignment: .leading)
    }
}

/// The stage profile "like MainStage": one input, learned keys for the preset
/// step and the scene slots. Kept on this Mac for every preset.
struct StageNavigationSettings: View {
    @ObservedObject var stage: StageNavigationModel
    @ObservedObject var footswitch: PanicFootswitchModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Stage Control").font(.headline)
            Text("Keys on a MIDI footboard that step presets and select scenes, like MainStage. Kept on this Mac and the same in every preset; these keys play no music.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Circle().fill(statusColor).frame(width: 9, height: 9).help(statusText)
                inputMenu
            }
            ForEach(StageAction.allCases, id: \.self) { action in row(action) }
            panicRow
            if let notice = stage.notice { Text(notice).font(.caption).foregroundColor(.orange) }
        }
        .onDisappear { stage.cancelLearning() }
    }

    private func row(_ action: StageAction) -> some View {
        let learningHere = stage.learning == action
        return HStack(spacing: 6) {
            Text(action.title).frame(width: 120, alignment: .leading)
            Text(learningHere ? "Press the key …" : stage.profile.keys[action]?.displayName ?? "—")
                .font(.caption.monospacedDigit()).foregroundColor(learningHere ? StageTheme.amberBright : .secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { learningHere ? stage.cancelLearning() : stage.learn(action) } label: {
                Image(systemName: learningHere ? "ear.trianglebadge.exclamationmark" : "ear.badge.waveform")
                    .foregroundColor(learningHere ? StageTheme.amberBright : .primary)
            }.buttonStyle(.borderless).help(learningHere ? "Waiting for a key · click to cancel" : "Learn: press the key on the footboard")
                .disabled(stage.status != .connected)
            if case .controlChange? = stage.profile.keys[action]?.message {
                let on = stage.profile.pressOnly.contains(action)
                Button { stage.setPressOnly(action, !on) } label: {
                    Image(systemName: "bolt").foregroundColor(on ? StageTheme.amberBright : .secondary)
                }.buttonStyle(.borderless)
                    .help(on ? "Press only: every message is a press (switch sends no release)" : "On and off: a press is the rise to 64 or more · click if the switch sends no release")
            }
            Button { stage.clear(action) } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless).help("Forget this key").disabled(stage.profile.keys[action] == nil)
        }
    }

    /// Panic stays the panic footswitch above; on the same input it only needs
    /// its own key learned there (never overwritten here).
    private var panicRow: some View {
        HStack(spacing: 6) {
            Text("Panic").frame(width: 120, alignment: .leading)
            Text(footswitch.trigger == nil ? "Panic Footswitch above · not learned" : "Panic Footswitch above · learned")
                .font(.caption).foregroundColor(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            if let input = stage.profile.input, footswitch.sourceID != input.uniqueID, stage.status == .connected {
                Button { footswitch.selectSource(input.uniqueID) } label: { Image(systemName: "arrow.up.to.line") }
                    .buttonStyle(.borderless).help("Use this input for the panic footswitch too (its key is learned above)")
            }
        }
    }

    private var statusColor: Color {
        switch stage.status { case .connected: return .green; case .missing: return .orange; case .unbound: return .secondary }
    }
    private var statusText: String {
        switch stage.status { case .connected: return "Connected"; case .missing: return "Input not found"; case .unbound: return "No input chosen" }
    }
    private var inputMenu: some View {
        let available = stage.availableInputs()
        let title = stage.profile.input.map { b in available.first { $0.id == b.uniqueID }?.name ?? "\(b.name) (missing)" } ?? "Choose a MIDI input"
        return Menu(title) {
            ForEach(available, id: \.id) { input in Button(input.name) { stage.bind(input) } }
            if available.isEmpty { Text("No MIDI input found") }
            if stage.profile.input != nil { Divider(); Button("None") { stage.unbind() } }
        }.frame(maxWidth: .infinity, alignment: .leading).help("Which MIDI input the stage keys come from")
    }
}

/// The audition keyboard (R4c): one MIDI input on this Mac that plays the
/// channel marked in the mixer (pianokeys button), to set up its sound.
struct AuditionKeyboardSettings: View {
    @ObservedObject var audition: AuditionKeyboardInputModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Audition Keyboard").font(.headline)
            Text("A MIDI keyboard that plays the channel marked in the mixer with its real notes and velocity, through its arpeggiator. Kept on this Mac. This input is not used by MIDI controller sources; the panic footswitch and stage keys on it play no notes.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Circle().fill(statusColor).frame(width: 9, height: 9).help(statusText)
                inputMenu
            }
        }
    }
    private var statusColor: Color {
        switch audition.status { case .connected: return .green; case .missing: return .orange; case .unbound: return .secondary }
    }
    private var statusText: String {
        switch audition.status { case .connected: return "Connected"; case .missing: return "Input not found"; case .unbound: return "No input chosen" }
    }
    private var inputMenu: some View {
        let available = audition.availableInputs()
        let title = audition.connectedInputName
            ?? audition.binding.map { b in available.first { $0.id == b.uniqueID }?.name ?? "\(b.name) (missing)" } ?? "Choose a MIDI input"
        return Menu(title) {
            ForEach(available, id: \.id) { input in Button(input.name) { audition.bind(input) } }
            if available.isEmpty { Text("No MIDI input found") }
            if audition.binding != nil { Divider(); Button("None") { audition.unbind() } }
        }.frame(maxWidth: .infinity, alignment: .leading).help("Which MIDI input the audition keyboard comes from")
    }
}
