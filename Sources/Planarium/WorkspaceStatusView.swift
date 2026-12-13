import SwiftUI
import PlanariumDomain
import PlanariumApplication
import PlanariumInput
import PlanariumPresets
import PlanariumSimulationControl
import PlanariumKit

struct WorkspaceStatusView: View {
    let input: InputOwner
    let simulation: SimulationConnectionControlModel
    @ObservedObject var workspace: WorkspaceControlModel
    let presets: PresetControlModel
    let instrument: SpatialInstrumentRuntimeModel
    static var buildLabel: String { "Build \(PlanariumBuildIdentity.current.buildNumber)" }
    var body: some View {
        let _ = ViewEvaluationProbe.current?.record("header.buttons")
        GeometryReader { geometry in
        HStack(spacing: 0) {
            HStack(spacing: 12) {
                WorkspaceInputStatusView(input: input, simulation: simulation, workspace: workspace)
                if workspace.mode != .perform || geometry.size.width >= 1200 {
                    WorkspaceDocumentStatusView(presets: presets, instrument: instrument)
                }
                TempoHeaderView(instrument: instrument)
                Button { OutputMonitorWindowController.shared.show() } label: {
                    InstrumentKeyboard(notes: Array(60..<72), labels: false).frame(width: 36, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Output Monitor (⌘⇧M)").accessibilityLabel("Output Monitor")
                ForEach([WorkspaceLayout.Area.setup, .layers, .cell, .channelStrip], id: \.self) { area in
                    Button { workspace.setVisible(area, !workspace.preferences.visibility[area]) } label: {
                        FieldToolbarIconLabel(title: area.rawValue == "channelStrip" ? "Strip" : area.rawValue.capitalized, symbol: symbol(area))
                        .frame(width: 36).frame(minHeight: 24)
                        .background(workspace.preferences.visibility[area] ? StageTheme.amber.opacity(0.22) : .clear)
                        .cornerRadius(4)
                        // A clear background is not a hit region in SwiftUI.
                        // Keep the symbol's complete framed button area active
                        // in both visibility states.
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).help(tooltip(area)).iconAccessibility(tooltip(area), caption: area.rawValue == "channelStrip" ? "Strip" : area.rawValue.capitalized)
                    .accessibilityIdentifier("workspace.toggle.\(area.rawValue)")
                    .disabled(workspace.mode == .perform)
                }
                StageSourcePicker()
            }.padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)
            HStack(spacing: 12) {
                if workspace.mode == .perform {
                    Text("PERFORM · ⌘⇧P to edit")
                    .font(.system(size: 22, weight: .bold)).foregroundColor(.black)
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("workspace.perform-banner")
                    Button { workspace.togglePerformance(canvas: instrument.canvas) } label: {
                        Label("Edit  ⌘⇧P", systemImage: "pencil")
                        .font(.system(size: 13, weight: .bold)).fixedSize()
                        .foregroundColor(StageTheme.amber).padding(.horizontal, 10).padding(.vertical, 6)
                        .background(StageTheme.canvas).cornerRadius(5)
                    }.buttonStyle(.plain).help("Leave Perform mode and restore the previous editing layout (⌘⇧P).")
                    .accessibilityLabel("Edit ⌘⇧P")
                    .accessibilityIdentifier("workspace.edit").fixedSize()
                } else {
                    Spacer(minLength: 8)
                    Text(Self.buildLabel)
                    .font(.system(size: 10)).foregroundColor(.secondary).fixedSize()
                    .help(PlanariumBuildIdentity.current.aboutVersionText)
                    .accessibilityIdentifier("workspace.build")
                    IconActionButton("Perform (⌘⇧P)", symbol: "music.mic") { workspace.togglePerformance(canvas: instrument.canvas) }
                    .help("Enter Perform mode: lock field editing (⌘⇧P).")
                }
            }.padding(.horizontal, 12).frame(width: workspace.mode == .perform ? geometry.size.width * 0.44 : 220, height: 44)
            .background(workspace.mode == .perform ? StageTheme.amber : Color.clear)
        }.font(.system(size: 11))
        }.frame(height: 44)
        .background(workspace.mode == .perform && workspace.inputLost ? Color.red.opacity(0.45) : StageTheme.canvas)
    }

    private func symbol(_ area: WorkspaceLayout.Area) -> String {
        switch area {
        case .setup: return "sidebar.left"
        case .layers: return "square.stack.3d.up"
        case .cell: return "square.dashed"
        case .channelStrip: return "slider.vertical.3"
        case .field: return "waveform"
        }
    }
    func tooltip(_ area: WorkspaceLayout.Area) -> String {
        if workspace.mode == .perform { return InstrumentAction.performanceLockReason }
        switch area {
        case .setup: return "Show or hide Setup (⌘1)"
        case .layers: return "Show or hide Layers (⌘2)"
        case .cell: return "Show or hide Cell (⌘3)"
        case .channelStrip: return "Show or hide Channel strip (⌘4)"
        case .field: return "Measurement field"
        }
    }
}
struct TempoHeaderView: View {
    @ObservedObject var instrument: SpatialInstrumentRuntimeModel
    @ObservedObject private var clock: ClockDisplayState
    init(instrument: SpatialInstrumentRuntimeModel) {
        self.instrument = instrument; clock = instrument.clockDisplay
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 5) {
            // Owner 22.11.2026: no text cursor and no letters; drag up/down or the arrows.
            TempoValueControl(value: instrument.displayedBeatsPerMinute,
                              editable: !(instrument.isReceivingClock || (instrument.canvas.isPerformanceLocked && !InstrumentAction.tempo.allowedInPerformance)),
                              set: { instrument.setBeatsPerMinute($0) })
                .help(instrument.isReceivingClock ? "Tempo follows the external MIDI clock; switch to Off or Send to edit the preset BPM."
                                                  : "Tempo, 30–300 BPM · drag up or down (Shift: tenths) or use the arrows · saved in the preset")
                .accessibilityIdentifier("tempo.bpm")
            if instrument.isReceivingClock {
                Label("Ext", systemImage: "arrow.down.circle").help("External MIDI clock · \(instrument.clockSourceName)")
            } else { Text("BPM").font(.caption.weight(.semibold)).foregroundColor(.secondary) }
            IconActionButton("Tap Tempo (T)", symbol: "hand.tap") { instrument.tapTempo() }
                .disabled(instrument.isReceivingClock || (instrument.canvas.isPerformanceLocked && !InstrumentAction.tempo.allowedInPerformance))
                .help(instrument.isReceivingClock ? "Tap is unavailable while following an external MIDI clock." : "Tap Tempo (T) · average of the last four intervals; resets after a two-second pause")
                .accessibilityIdentifier("tempo.tap")
            IconActionButton(instrument.clockTransportPlaying ? "Stop transport" : "Play transport",
                             symbol: instrument.clockTransportPlaying ? "stop.fill" : "play.fill",
                             emergencyFirstMouse: instrument.clockTransportPlaying) {
                if instrument.clockTransportPlaying { instrument.stopClockTransport() } else { instrument.startClockTransport() }
            }.disabled(instrument.isReceivingClock)
                .help(instrument.isReceivingClock ? "Transport follows the external MIDI clock." : "Start or stop MIDI Clock independently of audio playback.")
                .accessibilityIdentifier("tempo.transport")
        }
        if instrument.isReceivingClock && clock.value.isLost {
            Text("External clock lost").font(.caption).foregroundColor(.orange)
        }
        }
    }
    private static let formatter: NumberFormatter = {
        let value = NumberFormatter(); value.numberStyle = .decimal; value.maximumFractionDigits = 1
        value.minimum = 30; value.maximum = 300; return value
    }()
}
private struct WorkspaceDocumentStatusView: View {
    @ObservedObject var presets: PresetControlModel
    @ObservedObject var instrument: SpatialInstrumentRuntimeModel
    var body: some View {
        Text(presets.lastLoadedName ?? "Untitled").lineLimit(1).help("Current preset")
        Text(instrument.canvas.workspace.scenes.first { $0.id == instrument.canvas.workspace.currentSceneID }?.name ?? "No scene")
            .lineLimit(1).foregroundColor(.secondary).help("Active scene")
    }
}
/// Fixed height keeps a rejection from moving the canvas during a gesture.
struct WorkspaceDocumentNotice: View {
    @ObservedObject private var notices: InstrumentNoticeState
    init(instrument: SpatialInstrumentRuntimeModel) {
        notices = instrument.notices
    }
    var body: some View {
        Text(notices.text ?? "").font(.system(size: 11)).foregroundColor(.orange)
            .lineLimit(1).help(notices.text ?? "")
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).frame(height: 20)
            .accessibilityIdentifier("workspace.document-notice")
    }
}
private struct WorkspaceInputStatusView: View {
    let input: InputOwner
    let simulation: SimulationConnectionControlModel
    let workspace: WorkspaceControlModel
    @State private var inputChoice: SimulationInputChoice = .scanner
    var body: some View {
        let _ = ViewEvaluationProbe.current?.record("header.input.button")
        Button { workspace.setVisible(.setup, true) } label: {
            WorkspaceInputLiveStatus(input: input, workspace: workspace, inputChoice: inputChoice)
                .frame(minHeight: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).help("Show input setup")
        .onReceive(simulation.$input.removeDuplicates()) { if inputChoice != $0 { inputChoice = $0 } }
    }
}
private struct WorkspaceInputLiveStatus: View {
    let input: InputOwner
    @ObservedObject var workspace: WorkspaceControlModel
    let inputChoice: SimulationInputChoice
    @State private var status: MeasurementSessionStatus = .idle
    var body: some View {
        let _ = ViewEvaluationProbe.current?.record("header.liveRate")
        HStack(spacing: 5) {
            Circle().fill(ready ? Color.green : lost ? Color.red : Color.gray).frame(width: 7, height: 7)
            Text(inputChoice == .scanner ? "Scanner" : "iPhone Simulation")
            Group {
                if workspace.mode == .perform && workspace.inputLost { Text("Input lost") }
                else if ready {
                    ProfileRateText(rate: input.profileRateDisplay) { value in
                        value.map { "\(Int($0.rounded())) Hz" } ?? "— Hz"
                    }
                } else { Text(rateText) }
            }.monospacedDigit().foregroundColor(workspace.mode == .perform && workspace.inputLost ? .white : .secondary)
        }.onReceive(input.measurementSessionStatusChanges) { value in
            if value != status { status = value }
            workspace.accept(value)
        }
    }
    private var ready: Bool {
        switch status { case .streaming, .simulation(.streaming): return true; default: return false }
    }
    private var lost: Bool {
        switch status { case .failed, .simulation(.failed): return true; default: return false }
    }
    private var rateText: String {
        switch status {
        case .streaming, .simulation(.streaming): return "— Hz"
        case .idle: return "Disconnected"
        case .failed, .simulation(.failed): return "Input lost"
        case .opening, .simulation(.opening): return "Connecting"
        case .openWithoutProfile, .simulation(.openWithoutProfile): return "Waiting for profiles"
        }
    }
}

/// The tempo rules of the BPM display (owner 22.11.2026): whole BPM per 4
/// points of vertical drag, tenths with Shift, ±1 per arrow, 30…300.
enum TempoEditing {
    static let range = 30.0...300.0
    static let pointsPerStep = 4.0
    static func clamped(_ value: Double) -> Double { min(max(value, range.lowerBound), range.upperBound) }
    /// `dy` is the drag's downward travel (screen points): up raises the tempo.
    static func dragged(from start: Double, dy: Double, fine: Bool) -> Double {
        let step = fine ? 0.1 : 1
        let steps = (-dy / pointsPerStep).rounded(.towardZero)
        let base = fine ? (start * 10).rounded() / 10 : start.rounded()
        return clamped(((base + steps * step) * 10).rounded() / 10)
    }
    static func stepped(_ value: Double, by delta: Double) -> Double { clamped((value + delta).rounded()) }

    /// One drag gesture (Codex 22.11.2026): pressing or releasing Shift during
    /// the drag continues from the tempo reached so far, never rescales the
    /// whole way already dragged.
    struct Drag: Equatable {
        private(set) var start: Double
        private(set) var origin: Double
        private(set) var fine: Bool
        init(value: Double, translation: Double, fine: Bool) { start = value; origin = translation; self.fine = fine }
        mutating func update(translation dy: Double, fine nowFine: Bool, current: Double) -> Double {
            if nowFine != fine { start = current; origin = dy; fine = nowFine }
            return TempoEditing.dragged(from: start, dy: dy - origin, fine: fine)
        }
    }
    static func text(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }
}

/// The large tempo display (FoF style): a value, never a text field, changed by
/// dragging it up or down or by the arrows beside it.
struct TempoValueControl: View {
    let value: Double
    let editable: Bool
    let set: (Double) -> Void
    @State private var drag: TempoEditing.Drag?
    @State private var cursorPushed = false

    var body: some View {
        // Number and arrows share the 64-point box, so the header keeps its width.
        HStack(spacing: 0) {
            Text(TempoEditing.text(value))
                .font(.system(size: 22, weight: .semibold, design: .monospaced)).foregroundColor(StageTheme.amber)
                .lineLimit(1).minimumScaleFactor(0.55)
                .frame(width: 49, height: 32)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2).onChanged { gesture in
                    guard editable else { return }
                    let dy = Double(gesture.translation.height), fine = NSEvent.modifierFlags.contains(.shift)
                    var current = drag ?? .init(value: value, translation: 0, fine: fine)
                    let next = current.update(translation: dy, fine: fine, current: value)
                    drag = current
                    if next != value { set(next) }
                }.onEnded { _ in drag = nil })
                .onHover { inside in
                    // Only pop what this view pushed (Codex P3).
                    if inside && editable && !cursorPushed { NSCursor.resizeUpDown.push(); cursorPushed = true }
                    else if !inside && cursorPushed { NSCursor.pop(); cursorPushed = false }
                }
                .onDisappear { if cursorPushed { NSCursor.pop(); cursorPushed = false } }
                .onChange(of: editable) { now in
                    // Locked under the pointer (external clock, Perform lock): end the drag, restore the cursor.
                    guard !now else { return }
                    drag = nil
                    if cursorPushed { NSCursor.pop(); cursorPushed = false }
                }
            VStack(spacing: 0) {
                Button { set(TempoEditing.stepped(value, by: 1)) } label: { Image(systemName: "chevron.up").font(.system(size: 8, weight: .bold)).frame(width: 14, height: 15) }
                Button { set(TempoEditing.stepped(value, by: -1)) } label: { Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).frame(width: 14, height: 15) }
            }
            .buttonStyle(.borderless).foregroundColor(.secondary)
        }
        .frame(width: 64, height: 32)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.55)))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(drag == nil ? 0.15 : 0.5)))
        .opacity(editable ? 1 : 0.6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tempo")
        .accessibilityValue("\(TempoEditing.text(value)) BPM")
        .accessibilityAdjustableAction { direction in
            guard editable else { return }
            switch direction {
            case .increment: set(TempoEditing.stepped(value, by: 1))
            case .decrement: set(TempoEditing.stepped(value, by: -1))
            @unknown default: break
            }
        }
        .disabled(!editable)
    }
}

