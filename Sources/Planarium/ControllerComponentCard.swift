import AppKit
import Combine
import SwiftUI
import PlanariumMusicCore
import PlanariumControllerCore
import PlanariumApplication
import PlanariumRuntime
import PlanariumDomain

/// The settings card of one controller component (E2b): the same editor the
/// sidebar shows, opened at the drawn element by right-click or the card
/// button. One view, one draft state, whichever way it was opened; every
/// change goes through `setControllerLayout` (lock, undo).
struct ControllerComponentCard: View {
    @ObservedObject var instrument: SpatialInstrumentRuntimeModel
    let stage: ControllerStageModel
    let element: ControllerElement
    let display: PerformanceDisplayModel?

    var body: some View {
        let _ = ViewEvaluationProbe.current?.record("controller.cardBody")
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "slider.horizontal.below.rectangle").foregroundColor(StageTheme.amber)
                Text("Card").font(.caption).foregroundColor(.secondary)
                Spacer()
                Button { stage.selection.closeCard() } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.borderless).help("Close the card").accessibilityLabel("Close card")
                    .accessibilityIdentifier("controller.card.close")
            }
            ScrollViewReader { proxy in
                ScrollView {
                    ControllerAssignmentInspector(instrument: instrument, stage: stage, element: element, display: display,
                                                  scrollTo: { id in withAnimation { proxy.scrollTo(id, anchor: .bottom) } })
                }
            }
        }
        .padding(10)
        .frame(minWidth: 320, idealWidth: 360, maxWidth: 520, minHeight: 320, idealHeight: 480, maxHeight: 720)
        .background(StageTheme.workspace)
        .accessibilityIdentifier("controller.card")
    }
}

/// The E2 settings of a component above its layer cards: travel zones and
/// thresholds of a trigger, exchange groups of buttons.
struct ControllerComponentExtras: View {
    @ObservedObject var instrument: SpatialInstrumentRuntimeModel
    let stage: ControllerStageModel
    let element: ControllerElement
    let display: PerformanceDisplayModel?

    private var document: ControllerDocument { instrument.document.controller }
    private var layers: [ControllerLayer] { document.layers.filter { $0.element == element } }

    var body: some View {
        switch element.kind {
        case .trigger: triggerSettings
        case .button: groupSettings
        case .stick, .surface: EmptyView()
        }
    }

    // MARK: Trigger

    /// The layer the split and threshold buttons work on: the chosen layer on
    /// this trigger, else the first one.
    private var focus: ControllerLayer? {
        layers.first { $0.id == stage.selection.layerID } ?? layers.first
    }

    @ViewBuilder private var triggerSettings: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("TRAVEL").font(.caption2.bold()).foregroundColor(.secondary)
                Spacer()
                ForEach([2, 3, 4], id: \.self) { count in
                    Button { split(count) } label: { Image(systemName: "\(count).square") }
                        .buttonStyle(.borderless)
                        .disabled(focus == nil || focus?.isLocked == true || focus.map(isTravel) == true)
                        .help("Split \(focus?.name ?? "the layer") into \(count) travel steps")
                        .accessibilityLabel("Split into \(count) steps")
                }
            }
            TriggerTravelBar(instrument: instrument, selection: stage.selection, element: element, display: display)
                .frame(height: 34)
            if let focus { thresholdRow(focus) }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.04)))
        .accessibilityIdentifier("controller.card.travel")
    }

    private func isTravel(_ layer: ControllerLayer) -> Bool { if case .travel = layer.zone { return true }; return false }

    private func split(_ count: Int) {
        guard let focus else { return }
        instrument.splitControllerTravel(focus.id, into: count)
    }

    private func thresholdRow(_ layer: ControllerLayer) -> some View {
        ControllerThresholdRow(layer: layer, inherited: document.triggerThreshold, revision: instrument.document.revision) { value, started in
            // A draft from another document state (preset replaced, other edit) is dropped.
            instrument.commitControllerDraft(instrument.document.controller.updating(layer.id) { $0.triggerThreshold = value },
                                             startedAt: started, name: "Change layer threshold")
        }
        .id(layer.id)
        .disabled(layer.isLocked)
    }

    // MARK: Buttons

    @ViewBuilder private var groupSettings: some View {
        let notes = layers.filter(Self.playsNotes)
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("EXCHANGE GROUP").font(.caption2.bold()).foregroundColor(.secondary)
                    .help("A fresh press of one member ends the notes of the other members of its group")
                ForEach(notes) { layer in
                    HStack(spacing: 6) {
                        Circle().fill(Color(red: layer.color.red, green: layer.color.green, blue: layer.color.blue)).frame(width: 8, height: 8)
                        Text(layer.name).font(.caption).lineLimit(1)
                        Spacer()
                        Button { setGroup(layer, layer.exchangeGroup.map { $0 > 1 ? $0 - 1 : nil } ?? nil) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).disabled(layer.exchangeGroup == nil).help("Previous group / none")
                        Text(layer.exchangeGroup.map { "Group \($0)" } ?? "No group").font(.caption.monospacedDigit())
                            .frame(width: 64)
                        Button { setGroup(layer, min((layer.exchangeGroup ?? 0) + 1, 8)) } label: { Image(systemName: "plus.circle") }
                            .buttonStyle(.borderless).disabled(layer.exchangeGroup == 8).help("Next group")
                    }
                    .disabled(layer.isLocked)
                    if let group = layer.exchangeGroup {
                        let others = document.layers.filter { $0.exchangeGroup == group && $0.id != layer.id }
                        Text(others.isEmpty ? "Alone in group \(group) · give another button the same group"
                                            : "With " + others.map { "\($0.name) (\($0.element.displayName(on: display?.frame?.controller.deviceFamily)))" }.joined(separator: ", "))
                            .font(.caption2).foregroundColor(.secondary).lineLimit(2)
                    }
                }
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.04)))
            .accessibilityIdentifier("controller.card.groups")
        }
    }

    static func playsNotes(_ layer: ControllerLayer) -> Bool {
        switch layer.routing.program {
        case .singleNote, .chord, .scale, .randomScale: return true
        default: return false
        }
    }

    private func setGroup(_ layer: ControllerLayer, _ group: Int?) {
        instrument.setControllerLayout(document.updating(layer.id) { $0.exchangeGroup = group }, name: "Change exchange group")
    }
}

/// A trigger layer's own threshold, or the document's. The slider edits
/// locally and commits once at the end of the drag (one undo step).
struct ControllerThresholdRow: View {
    let layer: ControllerLayer
    let inherited: Double
    /// The document state this row shows; a draft remembers where it began.
    let revision: SpatialDocumentRevision
    let commit: (Double?, SpatialDocumentRevision) -> Void
    @State private var draft: Double?
    @State private var draftStart: SpatialDocumentRevision?

    var body: some View {
        HStack(spacing: 6) {
            Toggle(isOn: Binding(get: { layer.triggerThreshold != nil },
                                 set: { commit($0 ? (layer.triggerThreshold ?? inherited) : nil, revision) })) {
                Text("\(layer.name) · own threshold").font(.caption).lineLimit(1)
            }
            .toggleStyle(.checkbox)
            .help("Off: \(layer.name) uses the trigger threshold of the controller (\(Int((inherited * 100).rounded())) %)")
            Slider(value: Binding(get: { draft ?? layer.triggerThreshold ?? inherited }, set: { draft = $0 }), in: 0.05...0.95,
                   onEditingChanged: { editing in
                       if editing { draftStart = revision; return }
                       guard let value = draft, let started = draftStart else { draft = nil; return }
                       draft = nil; draftStart = nil
                       commit((value * 100).rounded() / 100, started)
                   })
                .disabled(layer.triggerThreshold == nil)
            Text("\(Int(((draft ?? layer.triggerThreshold ?? inherited) * 100).rounded())) %").font(.caption.monospacedDigit()).frame(width: 40)
        }
        .accessibilityIdentifier("controller.card.threshold")
    }
}

/// The trigger's travel 0…100 % left to right: the travel zones of its layers
/// as coloured sections, their shared borders as handles, the live travel as a
/// line. A border drag is local and commits once at its end.
struct TriggerTravelBar: View {
    @ObservedObject var instrument: SpatialInstrumentRuntimeModel
    @ObservedObject var selection: ControllerStageSelection
    let element: ControllerElement
    let display: PerformanceDisplayModel?
    @State private var dragging: (lower: UUID, upper: UUID, at: Double)?
    /// The document state a border drag began on; a later commit against another one is dropped.
    @State private var dragStart: SpatialDocumentRevision?

    private var document: ControllerDocument { instrument.document.controller }

    var body: some View {
        let _ = ViewEvaluationProbe.current?.record("controller.travelBar")
        GeometryReader { proxy in
            let width = proxy.size.width, height = proxy.size.height
            let shown = dragging.map { document.movingTravelBorder(lower: $0.lower, upper: $0.upper, to: $0.at) } ?? document
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.06))
                ForEach(shown.layers.filter { $0.element == element }) { layer in
                    let (lower, upper) = Self.bounds(layer.zone)
                    let color = Color(red: layer.color.red, green: layer.color.green, blue: layer.color.blue)
                    let whole = Self.isWhole(layer.zone), chosen = selection.layerID == layer.id
                    // Steps fill the bar; a whole-travel layer is a strip below them.
                    RoundedRectangle(cornerRadius: 3)
                        .fill(color.opacity(chosen ? 0.8 : 0.45))
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(chosen ? StageTheme.amber : Color.clear, lineWidth: 2))
                        .frame(width: max(2, (upper - lower) * width - 2), height: whole ? 5 : height - 14)
                        .offset(x: lower * width + 1, y: whole ? height - 7 : 3)
                        .onTapGesture { selection.selectLayer(layer.id, on: element) }
                        .help("\(layer.name): \(Int((lower * 100).rounded()))–\(Int((upper * 100).rounded())) % · click to choose")
                }
                // Native layer: live values move it without SwiftUI (LIVE-NATIV).
                TravelLiveLine(display: display, element: element)
                    .frame(width: width, height: height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                // Only the chosen step run shows handles: two runs never share one.
                let run = selection.layerID.map { shown.travelRun(containing: $0, on: element) }
                ForEach(shown.travelBorders(of: element).filter { run == nil || run!.contains($0.lower) }, id: \.lower) { border in
                    Circle().fill(Color.white).frame(width: 12, height: 12)
                        .overlay(Circle().stroke(Color.black.opacity(0.4)))
                        .offset(x: border.at * width - 6, y: (height - 14) / 2 - 3)
                        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("travel"))
                            .onChanged { value in
                                if dragging == nil { dragStart = instrument.document.revision }
                                dragging = (border.lower, border.upper, value.location.x / max(width, 1))
                            }
                            .onEnded { value in
                                let at = (value.location.x / max(width, 1) * 100).rounded() / 100
                                let started = dragStart
                                dragging = nil; dragStart = nil
                                guard let started else { return }
                                instrument.commitControllerDraft(instrument.document.controller.movingTravelBorder(lower: border.lower, upper: border.upper, to: at),
                                                                 startedAt: started, name: "Move trigger step border")
                            })
                        .help("Drag to move the border between the two steps")
                        .accessibilityLabel("Step border at \(Int((border.at * 100).rounded())) percent")
                }
            }
            .coordinateSpace(name: "travel")
        }
        .accessibilityIdentifier("controller.card.travelBar")
    }

    static func bounds(_ zone: ControllerZone) -> (Double, Double) {
        if case let .travel(lower, upper) = zone { return (lower, upper) }
        return (0, 1)
    }
    static func isWhole(_ zone: ControllerZone) -> Bool { if case .travel = zone { return false }; return true }
}

/// The live travel line of the card's bar as a native layer: it follows the
/// display's controller value directly, so a trigger sweep neither evaluates a
/// SwiftUI body nor lays out the hosting view.
struct TravelLiveLine: NSViewRepresentable {
    let display: PerformanceDisplayModel?
    let element: ControllerElement

    func makeNSView(context: Context) -> TravelLiveLineView {
        let view = TravelLiveLineView()
        view.observe(display, element: element)
        return view
    }
    func updateNSView(_ view: TravelLiveLineView, context: Context) {
        view.observe(display, element: element)
    }
}

final class TravelLiveLineView: NSView {
    private(set) var element: ControllerElement?
    private let line = CALayer()
    private var value: Double = 0
    private var subscription: AnyCancellable?
    private weak var observed: PerformanceDisplayModel?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        line.backgroundColor = NSColor(StageTheme.amber).cgColor
        line.actions = ["position": NSNull(), "bounds": NSNull()]
        layer?.addSublayer(line)
    }
    required init?(coder: NSCoder) { nil }

    /// Binds to one display AND one component; a change of either cancels the
    /// old subscription and shows the new component's current value at once
    /// (the published frame replays on subscribe).
    func observe(_ display: PerformanceDisplayModel?, element: ControllerElement) {
        guard display !== observed || element != self.element || subscription == nil else { return }
        subscription?.cancel()
        observed = display; self.element = element
        show(0)
        subscription = display?.$frame
            .map { [element] in $0?.controller.state.value(element) ?? 0 }
            .removeDuplicates()
            .sink { [weak self] in self?.show($0) }
    }
    private func show(_ next: Double) {
        value = min(max(next, 0), 1)
        place()
    }
    override func layout() { super.layout(); place() }
    private func place() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        line.frame = CGRect(x: value * bounds.width - 1, y: 0, width: 2, height: bounds.height)
        CATransaction.commit()
    }
}
