import SwiftUI
import PlanariumApplication
import PlanariumControllerCore
import PlanariumDomain

/// The inspector's editor for a chord variation draft (VARIATION V3b): kind as
/// symbols, the offered chords to tick, each chord's root (a suggestion is
/// marked until confirmed), the key only for the diatonic seventh. Nothing
/// reaches the document before "Apply", which is ONE undoable edit; a document
/// that changed meanwhile (another edit, a preset) drops the draft.
struct ChordVariationDraftEditor: View {
    @ObservedObject var instrument: SpatialInstrumentRuntimeModel
    @Binding var draft: ChordVariationDraft?
    let startedAt: SpatialDocumentRevision

    var body: some View {
        if let current = draft {
            let document = instrument.document.controller
            let problem = current.problem(in: document, arpeggiatedStrips: InstrumentChannel.arpeggiated(instrument.document.channels))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: ControllerAssignmentKind.variation.symbol)
                    Text(current.layerID == nil ? "New chord variation" : "Edit chord variation").font(.callout.bold())
                    Spacer()
                }
                kindRow(current)
                Text("Chords it varies while the gesture is held").font(.caption2).foregroundColor(.secondary)
                let offered = ChordVariationDraft.candidates(in: document, excluding: current.layerID)
                if offered.isEmpty {
                    Text("No chord to vary · add a chord (Hold, Play while held) first").font(.caption).foregroundColor(.orange)
                }
                ForEach(offered) { layer in chordRow(layer, current) }
                if current.needsDraftKey(in: document) { keyRow(current) }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("controller.variation.draft.problem")
                }
                HStack {
                    Spacer()
                    Button { draft = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).help("Discard the draft · nothing changes")
                        .accessibilityLabel("Discard")
                    Button { apply(current) } label: { Image(systemName: "checkmark.circle.fill") }
                        .buttonStyle(.borderless).foregroundColor(problem == nil ? StageTheme.amberBright : .secondary)
                        .disabled(problem != nil)
                        .help(problem == nil ? "Apply as one change (undoable)" : problem!)
                        .accessibilityLabel("Apply").accessibilityIdentifier("controller.variation.draft.apply")
                }
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 6).stroke(problem == nil ? StageTheme.amber.opacity(0.6) : Color.orange, lineWidth: 1))
            .accessibilityIdentifier("controller.variation.draft")
        }
    }

    private func kindRow(_ current: ChordVariationDraft) -> some View {
        HStack(spacing: 4) {
            ForEach(ChordVariation.allCases, id: \.self) { kind in
                Button { draft?.kind = kind } label: {
                    Image(systemName: ChordVariationEditorSymbols.symbol(kind))
                        .foregroundColor(current.kind == kind ? StageTheme.amberBright : .secondary)
                }
                .buttonStyle(.borderless)
                .help(ChordVariationEditorSymbols.help(kind))
                .accessibilityLabel(ChordVariationPresentation.name(kind))
            }
            Text(ChordVariationPresentation.name(current.kind)).font(.caption).foregroundColor(.secondary).lineLimit(1)
        }
    }

    private func chordRow(_ layer: ControllerLayer, _ current: ChordVariationDraft) -> some View {
        let chosen = current.targets.contains(layer.id)
        let root = current.roots[layer.id] ?? 0
        let suggested = current.unconfirmed.contains(layer.id)
        return HStack(spacing: 5) {
            Button {
                if chosen { draft?.targets.remove(layer.id) } else { draft?.targets.insert(layer.id) }
            } label: { Image(systemName: chosen ? "checkmark.square.fill" : "square") }
                .buttonStyle(.borderless).help(chosen ? "Do not vary \(layer.name)" : "Vary \(layer.name)")
            Circle().fill(Color(red: layer.color.red, green: layer.color.green, blue: layer.color.blue)).frame(width: 8, height: 8)
            Text(layer.name).font(.caption).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 2)
            if chosen {
                Button { draft?.setRoot(root - 1, of: layer.id) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.borderless).help("Root a semitone lower")
                Text("Root " + ChordVariationEditorSymbols.pitchClass(root)).font(.caption.monospacedDigit())
                    .foregroundColor(suggested ? .orange : .primary).frame(minWidth: 52)
                Button { draft?.setRoot(root + 1, of: layer.id) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.borderless).help("Root a semitone higher")
                if suggested {
                    Button { draft?.confirmRoot(of: layer.id) } label: { Image(systemName: "checkmark.seal") }
                        .buttonStyle(.borderless).foregroundColor(.orange)
                        .help("Suggested from the lowest note · confirm it is the chord's root (in an inversion it is not)")
                        .accessibilityLabel("Confirm root of \(layer.name)")
                }
            }
        }
    }

    private func keyRow(_ current: ChordVariationDraft) -> some View {
        let minor = current.key.scale == .naturalMinor
        return HStack(spacing: 5) {
            Text("Key").font(.caption).foregroundColor(.secondary)
                .help("For the chosen chords that have no key yet · a chord's own key stays")
            Button { draft?.key.tonic = (current.key.tonic + 11) % 12 } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.borderless).help("Key a semitone lower")
            Text(ChordVariationEditorSymbols.pitchClass(current.key.tonic)).font(.caption.monospacedDigit()).frame(minWidth: 20)
            Button { draft?.key.tonic = (current.key.tonic + 1) % 12 } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.borderless).help("Key a semitone higher")
            Button { draft?.key.scale = minor ? .major : .naturalMinor } label: {
                HStack(spacing: 5) {
                    Text("Major").font(.caption2).foregroundColor(minor ? .secondary : StageTheme.amber)
                    ModeSwitch(right: minor).frame(width: 26, height: 14)
                    Text("Minor").font(.caption2).foregroundColor(minor ? StageTheme.amber : .secondary)
                }
            }
            .buttonStyle(.plain)
            .help("The key whose seventh is added (major or natural minor)")
            .accessibilityLabel("Key mode").accessibilityValue(minor ? "Minor" : "Major")
        }
    }

    private func apply(_ current: ChordVariationDraft) {
        guard instrument.document.revision == startedAt else {
            instrument.setControllerNotice("The instrument changed meanwhile · the variation draft was discarded")
            draft = nil
            return
        }
        let document = instrument.document.controller
        let used = document.layers.map(\.color)
        let color = SpatialLayerColor.palette.first { !used.contains($0) } ?? .orange
        let edit = current.edit(in: document, name: ChordVariationPresentation.name(current.kind), color: color)
        if instrument.applyControllerLayerEdit(edit, name: current.layerID == nil ? "Add chord variation" : "Change chord variation") {
            draft = nil
        }
    }
}

/// Symbols and words of the variation kinds in the editor.
enum ChordVariationEditorSymbols {
    static func symbol(_ kind: ChordVariation) -> String {
        switch kind {
        case .sus4: return "4.circle"
        case .diatonicSeventh: return "7.circle"
        case .inversion1: return "1.circle"
        case .inversion2: return "2.circle"
        }
    }
    static func help(_ kind: ChordVariation) -> String {
        switch kind {
        case .sus4: return "sus4 · the third becomes the fourth"
        case .diatonicSeventh: return "Diatonic seventh · adds the key's seventh above the root (major 7 on C in C major, minor 7 on G)"
        case .inversion1: return "1st inversion · the third goes to the bass"
        case .inversion2: return "2nd inversion · the fifth goes to the bass"
        }
    }
    static func pitchClass(_ value: Int) -> String {
        ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"][((value % 12) + 12) % 12]
    }
}
