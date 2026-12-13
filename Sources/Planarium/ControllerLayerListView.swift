import SwiftUI
import Combine
import PlanariumMusicCore
import PlanariumControllerCore
import PlanariumApplication

/// The pad's own layer list (E1), in the place where the scanner shows its
/// layers: every controller layer in priority order (top wins a shared value
/// and the light bar), with its component, mute, solo and lock. A click
/// selects the layer's component. Every change goes through
/// `setControllerLayout`, which refuses edits of locked layers.
struct ControllerLayerListView: View {
    @ObservedObject var instrument: SpatialInstrumentRuntimeModel
    @ObservedObject var selection: ControllerStageSelection
    @ObservedObject var scene: ControllerSceneActivity
    /// For the connected gamepad's names (A instead of Cross on an Xbox pad).
    var display: PerformanceDisplayModel? = nil
    @State private var family: ControllerFamily?

    private var document: ControllerDocument { instrument.document.controller }
    /// Solo over the running mute state (the scene's, if any).
    private var audibleIDs: Set<UUID> {
        var effective = document
        for index in effective.layers.indices { effective.layers[index].isActive = instrument.controllerStage.isUnmuted(effective.layers[index]) }
        return effective.audibleLayerIDs
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("CONTROLLER LAYERS").font(.caption.bold()).foregroundColor(.secondary)
                Spacer()
                Text("top wins").font(.caption2).foregroundColor(.secondary)
                    .help("A higher layer wins a shared value and colours the light bar")
            }
            if document.layers.isEmpty {
                Text("No layer yet · click a part of the controller and add one").font(.caption).foregroundColor(.secondary)
            }
            ForEach(Array(document.layers.enumerated()), id: \.element.id) { index, layer in
                row(layer, index: index)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.04)))
        .accessibilityIdentifier("controller.layers")
        .onAppear { family = display?.frame?.controller.deviceFamily }
        .onReceive(display.map { $0.$frame.map { $0?.controller.deviceFamily }.removeDuplicates().eraseToAnyPublisher() }
                   ?? Empty().eraseToAnyPublisher()) { next in if next != family { family = next } }
    }

    private func row(_ layer: ControllerLayer, index: Int) -> some View {
        let selected = selection.layerID == layer.id
        let onSelectedComponent = !selected && selection.layerID == nil && selection.element == layer.element
        let unmuted = instrument.controllerStage.isUnmuted(layer)
        let audible = unmuted && audibleIDs.contains(layer.id)
        return HStack(spacing: 6) {
            Circle().fill(Color(red: layer.color.red, green: layer.color.green, blue: layer.color.blue)).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 0) {
                Text(layer.name).font(.callout).lineLimit(1).truncationMode(.middle)
                    .foregroundColor(audible ? .primary : .secondary)
                Text(layer.element.displayName(on: family) + (layer.element.isPresent(on: family) ? "" : " · not on this controller"))
                    .font(.caption2).foregroundColor(layer.element.isPresent(on: family) ? .secondary : .orange).lineLimit(1)
                if case .chord = layer.routing.program, let display { ChordVariationBadge(layerID: layer.id, display: display) }
            }
            Spacer(minLength: 4)
            if let upper = document.outrankedBy[layer.id], let name = document.layers.first(where: { $0.id == upper })?.name {
                Image(systemName: "arrow.up.square").foregroundColor(.orange)
                    .help("Shares its target with \(name) above · while both are played, \(name) wins")
                    .accessibilityLabel("Outranked by \(name)")
            }
            HelmutChannelButton("M", isOn: !unmuted, activeColor: .orange, help: muteHelp(layer, unmuted: unmuted)) {
                instrument.toggleControllerLayerMute(layer.id)
            }.frame(width: 30, height: 22)
            HelmutChannelButton("S", isOn: layer.isSoloed, activeColor: .yellow,
                                help: layer.isSoloed ? "End solo" : "Solo layer · only soloed controller layers play") {
                change(layer.id, "Solo controller layer") { $0.isSoloed.toggle() }
            }.frame(width: 30, height: 22)
            Button { change(layer.id, layer.isLocked ? "Unlock controller layer" : "Lock controller layer") { $0.isLocked.toggle() } } label: {
                Image(systemName: layer.isLocked ? "lock.fill" : "lock.open").frame(width: 18)
            }
            .buttonStyle(.borderless)
            .help(layer.isLocked ? "Unlock layer" : "Lock layer · protects it from editing, it keeps playing")
            .accessibilityLabel(layer.isLocked ? "Unlock layer" : "Lock layer")
        }
        .padding(.vertical, 3).padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 5).fill(selected ? StageTheme.amber.opacity(0.18)
                                                           : onSelectedComponent ? StageTheme.amber.opacity(0.07) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { selection.selectLayer(layer.id, on: layer.element) }
        .contextMenu { menu(layer, index: index) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(layer.name), \(layer.element.displayName(on: family))")
    }

    @ViewBuilder private func menu(_ layer: ControllerLayer, index: Int) -> some View {
        Button("Move up") { instrument.applyControllerLayerEdit(.move(layer.id, by: -1, in: document), name: "Move controller layer") }
            .disabled(layer.isLocked || index == 0)
        Button("Move down") { instrument.applyControllerLayerEdit(.move(layer.id, by: 1, in: document), name: "Move controller layer") }
            .disabled(layer.isLocked || index == document.layers.count - 1)
        Divider()
        Button("Duplicate") { instrument.applyControllerLayerEdit(.duplicate(layer.id, in: document), name: "Duplicate controller layer") }
        Button("Delete") { instrument.applyControllerLayerEdit(.remove(layer.id, in: document), name: "Delete controller layer") }
            .disabled(layer.isLocked)
    }

    private func muteHelp(_ layer: ControllerLayer, unmuted: Bool) -> String {
        let verb = unmuted ? "Mute layer" : "Activate layer"
        guard scene.members != nil, !CompiledControllerLayout.steersScenes(layer) else { return verb }
        if !unmuted && !CompiledControllerLayout.isClaimable(layer, scenes: instrument.document.scenes) {
            return "Activate layer · it is in no scene yet, so this activates it for good (undoable)"
        }
        return verb + " in this scene · temporary, Update scene keeps it"
    }

    private func change(_ id: UUID, _ name: String, _ edit: (inout ControllerLayer) -> Void) {
        set(document.updating(id, edit), name)
    }
    private func set(_ next: ControllerDocument, _ name: String) {
        guard next != document else { return }
        instrument.setControllerLayout(next, name: name)
    }
}

/// The live variation of one chord layer (VARIATION V3d), read from Q's
/// display frame. Each row listens to its own entry only, so an analog value
/// never republishes the list; nothing is shown while the base form plays.
struct ChordVariationBadge: View {
    let layerID: UUID
    /// A plain reference: observing the model would re-evaluate the badge on
    /// every frame; only its own entry (onReceive below) may change it.
    let display: PerformanceDisplayModel
    @State private var show: ChordVariationShow?

    var body: some View {
        let _ = ViewEvaluationProbe.current?.record("controller.variationBadge")
        Group {
            if let show {
                // State first as a symbol, then the kind; only the pitches may be cut.
                HStack(spacing: 3) {
                    Image(systemName: show.sounding ? "waveform" : "pause.circle")
                    Text("→ " + ChordVariationPresentation.name(show.kind)).fixedSize()
                    Text(ChordVariationPresentation.pitches(show)).foregroundColor(.secondary).lineLimit(1).truncationMode(.tail)
                }
                .font(.caption2).foregroundColor(show.sounding ? StageTheme.amberBright : .secondary)
                .help(ChordVariationPresentation.help(show))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ChordVariationPresentation.line(show))
                .accessibilityIdentifier("controller.variation.\(layerID.uuidString)")
            }
        }
        .onAppear { show = display.frame?.controller.chordVariations[layerID] }
        .onReceive(display.$frame.map { [layerID] in $0?.controller.chordVariations[layerID] }.removeDuplicates()) { next in
            if next != show { show = next }
        }
    }
}

/// Words for a chord variation: the named kind and the actual pitches, never
/// an invented chord name (the base form may be minor or its own voicing).
enum ChordVariationPresentation {
    static func name(_ kind: ChordVariation) -> String {
        switch kind {
        case .sus4: return "sus4"
        case .diatonicSeventh: return "diatonic 7th"
        case .inversion1: return "1st inversion"
        case .inversion2: return "2nd inversion"
        }
    }
    static func pitches(_ show: ChordVariationShow) -> String {
        show.notes.map(ControllerAssignmentEditing.noteName).joined(separator: " ")
    }
    static func line(_ show: ChordVariationShow) -> String {
        "Base → \(name(show.kind)) · " + (show.sounding ? "sounding" : "ready") + " · " + pitches(show)
    }
    static func help(_ show: ChordVariationShow) -> String {
        (show.sounding ? "Sounding: the chord plays as \(name(show.kind)) now (\(pitches(show))); letting go of the gesture returns to the stored chord"
                       : "Ready: the gesture is held; the chord's next strike starts as \(name(show.kind)) (\(pitches(show)))")
    }
}
