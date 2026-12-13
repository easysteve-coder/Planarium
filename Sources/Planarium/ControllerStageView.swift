import Combine
import SwiftUI
import PlanariumApplication
import PlanariumControllerCore
import PlanariumDomain
import PlanariumRuntime

/// Which playing sources the stage shows in its centre.
enum StageSourceChoice: String, CaseIterable {
    case scanner, controller, both
    var title: String {
        switch self {
        case .scanner: return "Stage: scanner"
        case .controller: return "Stage: game controller"
        case .both: return "Stage: scanner and game controller"
        }
    }
    /// Short caption when toolbar labels are shown.
    var caption: String {
        switch self {
        case .scanner: return "Scan"
        case .controller: return "Pad"
        case .both: return "Both"
        }
    }
    var symbol: String {
        switch self {
        case .scanner: return "scope"
        case .controller: return "gamecontroller"
        case .both: return "rectangle.split.2x1"
        }
    }
}

/// Where each element sits on the drawn controller, in a 420 × 260 design space.
struct ControllerStageGeometry {
    static let size = CGSize(width: 420, height: 260)

    static func frame(_ element: ControllerElement, family: ControllerFamily? = nil) -> CGRect {
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { .init(x: x - w / 2, y: y - h / 2, width: w, height: h) }
        // Xbox (§13): left stick high, d-pad low and inward; the Xbox button on
        // top between View and Menu. Everything else sits where the DualSense has it.
        if family == .xbox {
            switch element {
            case .leftStick, .l3: return rect(100, 112, 60, 60)
            case .dpadUp: return rect(158, 148, 22, 24)
            case .dpadDown: return rect(158, 192, 22, 24)
            case .dpadLeft: return rect(136, 170, 24, 22)
            case .dpadRight: return rect(180, 170, 24, 22)
            case .home: return rect(210, 70, 26, 26)
            case .create: return rect(176, 106, 18, 12)
            case .options: return rect(244, 106, 18, 12)
            default: break
            }
        }
        switch element {
        case .l2: return rect(92, 18, 76, 20)
        case .r2: return rect(328, 18, 76, 20)
        case .l1: return rect(92, 44, 76, 14)
        case .r1: return rect(328, 44, 76, 14)
        case .dpadUp: return rect(100, 90, 22, 24)
        case .dpadDown: return rect(100, 134, 22, 24)
        case .dpadLeft: return rect(78, 112, 24, 22)
        case .dpadRight: return rect(122, 112, 24, 22)
        case .triangle: return rect(320, 88, 28, 28)
        case .cross: return rect(320, 136, 28, 28)
        case .square: return rect(296, 112, 28, 28)
        case .circle: return rect(344, 112, 28, 28)
        case .create: return rect(140, 66, 12, 22)
        case .options: return rect(280, 66, 12, 22)
        case .touchpad: return rect(210, 88, 124, 64)
        case .touchpadButton: return rect(210, 128, 44, 10)
        case .home: return rect(210, 176, 18, 18)
        case .leftStick, .l3: return rect(158, 168, 62, 62)
        case .rightStick, .r3: return rect(262, 168, 62, 62)
        // Touch gestures and the second finger: two rows below the body, between the grips.
        case .touchpadTwistLeft: return rect(gestureColumn(0), 222, 38, 14)
        case .touchpadSpread: return rect(gestureColumn(1), 222, 38, 14)
        case .touchpadTwistRight: return rect(gestureColumn(2), 222, 38, 14)
        case .touchpadSecond: return rect(gestureColumn(3), 222, 38, 14)
        case .swipeLeft: return rect(gestureColumn(0), 241, 38, 14)
        case .swipeUp: return rect(gestureColumn(1), 241, 38, 14)
        case .swipeDown: return rect(gestureColumn(2), 241, 38, 14)
        case .swipeRight: return rect(gestureColumn(3), 241, 38, 14)
        // Motion: the whole pad's tilt, a round field in the left grip, labelled below.
        case .tilt: return rect(86, 186, 34, 34)
        // A jolt of the whole pad: the mirror field in the right grip.
        case .shake: return rect(334, 186, 34, 34)
        }
    }

    private static func gestureColumn(_ index: Int) -> CGFloat { 147 + CGFloat(index) * 42 }

    /// Short names inside the small gesture fields.
    static func shortName(_ element: ControllerElement) -> String? {
        switch element {
        case .touchpadTwistLeft: return "Twist ↺"
        case .touchpadSpread: return "Spread"
        case .touchpadTwistRight: return "Twist ↻"
        case .touchpadSecond: return "2nd"
        case .swipeLeft: return "← Swipe"
        case .swipeUp: return "↑ Swipe"
        case .swipeDown: return "↓ Swipe"
        case .swipeRight: return "Swipe →"
        default: return nil
        }
    }

    /// The elements drawn as their own control (L3/R3 are clicks on the sticks).
    static let drawn: [ControllerElement] = ControllerElement.allCases.filter { $0 != .l3 && $0 != .r3 }
    /// Only the parts the family has: an Xbox pad shows no touchpad or gestures.
    static func drawn(on family: ControllerFamily?) -> [ControllerElement] { drawn.filter { $0.isPresent(on: family) } }
    /// Xbox face letters and their printed colors (A green, B red, X blue, Y yellow).
    static func xboxFace(_ element: ControllerElement) -> (letter: String, color: Color)? {
        switch element {
        case .cross: return ("A", Color(red: 0.36, green: 0.78, blue: 0.30))
        case .circle: return ("B", Color(red: 0.92, green: 0.30, blue: 0.27))
        case .square: return ("X", Color(red: 0.25, green: 0.55, blue: 0.95))
        case .triangle: return ("Y", Color(red: 0.98, green: 0.80, blue: 0.20))
        default: return nil
        }
    }

    static func isRound(_ element: ControllerElement) -> Bool {
        [.triangle, .cross, .square, .circle, .home, .shake].contains(element)
    }
}

/// What one drawn element shows: its assignment color, whether it is held
/// and whether an assignment on it is sounding.
struct ControllerElementLook: Equatable {
    var color: SpatialLayerColor?
    var held: Bool
    var playing: Bool
    var value: Double
    var position: ControllerPoint?
    var sectors: [(index: Int, count: Int, color: SpatialLayerColor, playing: Bool)]
    /// On the touchpad: the second finger, drawn as a ring.
    var secondFinger: ControllerPoint? = nil

    static func == (a: Self, b: Self) -> Bool {
        a.color == b.color && a.held == b.held && a.playing == b.playing && a.value == b.value && a.position == b.position &&
            a.secondFinger == b.secondFinger &&
            a.sectors.map { "\($0.index)/\($0.count)/\($0.playing)" } == b.sectors.map { "\($0.index)/\($0.count)/\($0.playing)" }
    }

    static func make(_ element: ControllerElement, layout: ControllerDocument, display: ControllerDisplay, simulated: ControllerState) -> Self {
        let state = display.state.merging(simulated)
        let own = layout.layers.filter { $0.isActive && ($0.element == element || (element.isPositional && $0.element == Self.click(of: element))) }
        let whole = own.first { $0.element == element && $0.zone == .whole } ?? own.first
        let sectors: [(Int, Int, SpatialLayerColor, Bool)] = own.compactMap { assignment in
            guard case let .sector(index, count) = assignment.zone else { return nil }
            return (index, count, assignment.color, display.playingAssignmentIDs.contains(assignment.id))
        }
        let clicked = Self.click(of: element).map { state.pressed.contains($0) } ?? false
        return .init(color: whole?.color, held: state.pressed.contains(element) || clicked || (state.values[element] ?? 0) > 0.05 || state.positions[element] != nil,
                     playing: own.contains { display.playingAssignmentIDs.contains($0.id) },
                     value: state.values[element] ?? 0, position: state.positions[element], sectors: sectors,
                     secondFinger: element == .touchpad ? state.positions[.touchpadSecond] : nil)
    }
    static func click(of element: ControllerElement) -> ControllerElement? {
        switch element {
        case .leftStick: return .l3
        case .rightStick: return .r3
        default: return nil
        }
    }
}

/// The animated controller in the centre of the stage. With the hand tool the
/// mouse plays it like the real device (the scanner's audition counterpart);
/// otherwise a click selects an element for its assignments.
/// Design space → view: the controller scaled to fit and centred.
struct ControllerStageFit: Equatable {
    let scale: CGFloat
    let origin: CGPoint
    init(_ size: CGSize) {
        let design = ControllerStageGeometry.size
        scale = max(0.01, min(size.width / design.width, size.height / design.height))
        origin = CGPoint(x: (size.width - design.width * scale) / 2, y: (size.height - design.height * scale) / 2)
    }
    var transform: CGAffineTransform { CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: scale, y: scale) }
    func rect(_ element: ControllerElement, family: ControllerFamily? = nil) -> CGRect {
        ControllerStageGeometry.frame(element, family: family).applying(transform)
    }
}

/// The animated controller in the centre of the stage. The picture is drawn on
/// a native live layer: a device report or a mouse move marks only that layer
/// for display, no SwiftUI view is rebuilt. Static, transparent hit areas on top
/// play it with the mouse like the real device (the scanner's audition
/// counterpart); without the hand tool a click selects an element.
struct ControllerStageView: View {
    let display: PerformanceDisplayModel
    @ObservedObject var instrument: SpatialInstrumentRuntimeModel
    /// Not observed: its simulated state changes with every mouse move and is
    /// drawn by the live layer; only the conflict count is read here.
    let stage: ControllerStageModel
    let editable: Bool
    @State private var deviceName: String?
    @State private var deviceFamily: ControllerFamily?
    @State private var battery: ControllerBattery?
    @State private var probeStatus: String?
    @State private var isProbing = false
    @State private var conflictCount = 0
    @State private var stageWidth: CGFloat = 900
    @State private var editingPulse = false
    @ObservedObject private var selection: ControllerStageSelection

    init(display: PerformanceDisplayModel, instrument: SpatialInstrumentRuntimeModel, stage: ControllerStageModel, editable: Bool,
         playsWithMouse: Bool? = nil, selected: ControllerElement? = nil) {
        self.display = display; self.instrument = instrument; self.stage = stage; self.editable = editable
        selection = stage.selection
        // Preset states for offline images only; the app passes none.
        if let playsWithMouse { stage.selection.playsWithMouse = playsWithMouse }
        if let selected { stage.selection.select(selected) }
        _deviceName = State(initialValue: display.frame?.controller.deviceName)
        _deviceFamily = State(initialValue: display.frame?.controller.deviceFamily)
        _conflictCount = State(initialValue: stage.conflicts.count)
    }

    /// Outside edit mode the mouse always plays.
    private var playsWithMouse: Bool { !editable || selection.playsWithMouse }

    var body: some View {
        let _ = ViewEvaluationProbe.current?.record("controller.stageBody")
        VStack(spacing: 8) {
            header
            if let probeStatus {
                Text(probeStatus).font(.caption2).foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("controller.probe.status")
            }
            GeometryReader { proxy in
                let fit = ControllerStageFit(proxy.size)
                ZStack(alignment: .topLeading) {
                    ControllerStaticLayer(family: deviceFamily)
                    ControllerLiveLayer(display: display, stage: stage, layout: instrument.document.controller,
                                        selected: playsWithMouse ? nil : selection.element)
                    ControllerStaticLayer(gloss: true, family: deviceFamily)
                    ForEach(ControllerStageGeometry.drawn(on: deviceFamily), id: \.self) { element in
                        ControllerHitArea(element: element, family: deviceFamily, rect: fit.rect(element, family: deviceFamily), playsWithMouse: playsWithMouse,
                                          editable: editable, stage: stage,
                                          // Owner 21.11.2026: one place for a part's settings, its card at the controller.
                                          select: { editable ? selection.openCard($0) : selection.select($0) },
                                          edit: { selection.playsWithMouse = false; selection.openCard($0) },
                                          openCard: { selection.playsWithMouse = false; selection.openCard($0) },
                                          cardShown: Binding(get: { selection.card == element && !ControllerCardPlacement.usesSheet(width: proxy.size.width) },
                                                             set: { if !$0 { selection.closeCard() } }),
                                          card: { AnyView(ControllerComponentCard(instrument: instrument, stage: stage, element: element, display: display)) },
                                          openZones: { selection.playsWithMouse = false; selection.openZones($0) })
                    }
                }
                .onAppear { stageWidth = proxy.size.width }
                .onChange(of: proxy.size.width) { stageWidth = $0 }
            }
            .frame(minHeight: 120)
            // Too narrow for a card beside the element: it comes as a sheet.
            .sheet(isPresented: Binding(get: { selection.zoneEditor != nil }, set: { if !$0 { selection.closeZones() } })) {
                if let element = selection.zoneEditor {
                    StickZoneEditor(instrument: instrument, stage: stage, element: element, display: display)
                }
            }
            .sheet(isPresented: Binding(get: { selection.card != nil && ControllerCardPlacement.usesSheet(width: stageWidth) },
                                        set: { if !$0 { selection.closeCard() } })) {
                if let element = selection.card {
                    ControllerComponentCard(instrument: instrument, stage: stage, element: element, display: display)
                }
            }
            if editable && !playsWithMouse {
                Text(selection.element == nil ? "Click a part of the controller to set it up · its card opens beside it"
                                              : "\(selection.element!.displayName(on: deviceFamily)) · settings in its card")
                    .font(.caption2).foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("controller.selection.hint")
            }
        }
        .onChange(of: playsWithMouse) { plays in
            // The mouse stops playing: nothing it held keeps sounding.
            if !plays { stage.releaseSimulation() }
        }
        .padding(8)
        .background(StageTheme.canvas)
        .onReceive(display.$frame.map { $0?.controller.deviceName }.removeDuplicates()) { name in
            if name != deviceName { deviceName = name }
        }
        .onReceive(display.$frame.map { $0?.controller.deviceFamily }.removeDuplicates()) { family in
            if family != deviceFamily { deviceFamily = family }
        }
        .onReceive(stage.$battery.removeDuplicates()) { next in
            if next != battery { battery = next }
        }
        .onReceive(stage.$probeStatus.removeDuplicates()) { next in
            if next != probeStatus { probeStatus = next }
        }
        .onReceive(stage.$isProbing.removeDuplicates()) { next in
            if next != isProbing { isProbing = next }
        }
        .onReceive(stage.$conflicts.map(\.count).removeDuplicates()) { count in
            if count != conflictCount { conflictCount = count }
        }
        .onDisappear { stage.releaseSimulation() }
        .accessibilityIdentifier("controller.stage")
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: deviceName == nil ? "gamecontroller" : "gamecontroller.fill")
                .foregroundColor(deviceName == nil ? .secondary : StageTheme.amberBright)
                .help(deviceName.map { "\($0) connected" } ?? "No game controller connected · the mouse plays the drawn one")
            Text(deviceName ?? "Simulation").font(.caption).foregroundColor(.secondary).lineLimit(1).truncationMode(.tail)
            if deviceName != nil, let battery { ControllerBatteryBadge(battery: battery) }
            Spacer()
            if deviceName != nil, stage.canProbe {
                Button { stage.startProbe() } label: {
                    Image(systemName: isProbing ? "record.circle.fill" : "waveform.path.ecg")
                        .foregroundColor(isProbing ? .red : .secondary)
                }
                .buttonStyle(.plain).disabled(isProbing)
                .help(probeStatus ?? "Device probe (20 s, read only): records two-finger touch and motion values to a file; plays nothing")
                .accessibilityLabel("Device probe").accessibilityIdentifier("controller.probe")
            }
            if deviceName != nil, stage.canSetTiltRest {
                Button { stage.setTiltRest() } label: { Image(systemName: "level").foregroundColor(.secondary) }
                    .buttonStyle(.plain)
                    .help("Set tilt rest: the pad as you hold it now reads as level")
                    .accessibilityLabel("Set tilt rest").accessibilityIdentifier("controller.tiltRest")
            }
            if conflictCount > 0 {
                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                    .help("\(conflictCount) assignment(s) silent: the scanner already plays that output")
            }
            if editable {
                Menu {
                    ForEach(ControllerAssistant.allCases, id: \.self) { assistant in
                        Button(assistant.title) { apply(assistant) }
                    }
                } label: { Image(systemName: "wand.and.stars") }
                .menuStyle(.borderlessButton).fixedSize()
                .help("Assistant: set up drums, a melody or chords in one step")
                Button { editingPulse.toggle() } label: {
                    Image(systemName: "metronome").foregroundColor(instrument.document.controller.beatPulse == nil ? .secondary : StageTheme.amberBright)
                }
                .buttonStyle(.plain)
                .help(ControllerPulseEditing.summary(instrument.document.controller.beatPulse))
                .accessibilityLabel("Beat pulse").accessibilityIdentifier("controller.pulse")
                .popover(isPresented: $editingPulse, arrowEdge: .bottom) { ControllerBeatPulseEditor(instrument: instrument).padding(12) }
                ControllerMouseModeSwitch(plays: $selection.playsWithMouse)
            }
        }
    }

    /// Assistants play on the first instrument strip, or MIDI channel 10 (drums) / 1 without one.
    private func apply(_ assistant: ControllerAssistant) {
        let strip = instrument.document.channels.first { $0.instrument != nil }
        let output: ControllerAssistantOutput = strip.map { .audioUnit(stripID: $0.id, channel: 0) }
            ?? .midi(channel: assistant == .drums ? 9 : 0)
        instrument.setControllerLayout(assistant.applied(to: instrument.document.controller, output: output),
                                       name: "Controller assistant: \(assistant.title)")
    }
}

/// The unchanging plastic of the controller on its own native layer: painted
/// once per size, never by device or mouse state. Below the live layer the
/// housing and caps, above it the gloss.
private struct ControllerStaticLayer: NSViewRepresentable {
    var gloss = false
    /// The gamepad family shapes the housing's parts; a change repaints once.
    var family: ControllerFamily?
    final class Coordinator { var family: ControllerFamily?? = .none }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> LiveLayerView { LiveLayerView() }
    func updateNSView(_ view: LiveLayerView, context: Context) {
        view.isPresenting = context.environment.presentationVisible
        guard context.coordinator.family != .some(family) else { return }
        context.coordinator.family = .some(family)
        let gloss = gloss, family = family
        view.paint = { canvas in
            ViewEvaluationProbe.current?.record("controller.staticDraw")
            if gloss { ControllerPainter.paintGloss(&canvas, family: family) } else { ControllerPainter.paintStatic(&canvas, family: family) }
        }
        view.needsDisplay = true
    }
}

/// The controller picture on a native live layer. The layout and selection
/// re-install the painter (document edits); device and mouse state only mark
/// the layer for display.
private struct ControllerLiveLayer: NSViewRepresentable {
    let display: PerformanceDisplayModel
    let stage: ControllerStageModel
    let layout: ControllerDocument
    let selected: ControllerElement?

    @MainActor final class Coordinator {
        private(set) var shown: ControllerDisplay = .idle
        private(set) var simulated: ControllerState = .neutral
        private var sources: [ObjectIdentifier] = []
        private var subscriptions: [AnyCancellable] = []
        /// Delivered values are stored: `@Published` emits before it assigns.
        func observe(_ display: PerformanceDisplayModel, _ stage: ControllerStageModel, view: LiveLayerView) {
            let identities = [ObjectIdentifier(display), ObjectIdentifier(stage)]
            guard identities != sources else { return }
            sources = identities
            shown = display.frame?.controller ?? .idle
            simulated = stage.simulated
            subscriptions = [
                display.$frame.map { $0?.controller ?? .idle }.removeDuplicates().sink { [weak self, weak view] next in
                    MainActor.assumeIsolated { guard let self, self.shown != next else { return }; self.shown = next; view?.needsDisplay = true }
                },
                stage.$simulated.removeDuplicates().sink { [weak self, weak view] next in
                    MainActor.assumeIsolated { guard let self, self.simulated != next else { return }; self.simulated = next; view?.needsDisplay = true }
                },
            ]
        }
        func cancel() { subscriptions.removeAll(); sources.removeAll() }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> LiveLayerView { LiveLayerView() }
    func updateNSView(_ view: LiveLayerView, context: Context) {
        let coordinator = context.coordinator
        coordinator.observe(display, stage, view: view)
        view.isPresenting = context.environment.presentationVisible
        let layout = layout, selected = selected
        view.paint = { [weak coordinator] canvas in
            guard let coordinator else { return }
            ViewEvaluationProbe.current?.record("controller.liveDraw")
            ControllerPainter.paint(&canvas, layout: layout, display: coordinator.shown, simulated: coordinator.simulated, selected: selected)
        }
        view.needsDisplay = true
    }
    static func dismantleNSView(_ view: LiveLayerView, coordinator: Coordinator) { coordinator.cancel() }
}

/// Draws the controller as vector shapes in design space, fitted to the canvas.
@MainActor enum ControllerPainter {
    static func paint(_ canvas: inout LiveCanvas, layout: ControllerDocument, display: ControllerDisplay,
                      simulated: ControllerState, selected: ControllerElement?) {
        let fit = ControllerStageFit(canvas.size), family = display.deviceFamily
        for element in ControllerStageGeometry.drawn(on: family) {
            let look = ControllerElementLook.make(element, layout: layout, display: display, simulated: simulated)
            draw(element, look: look, in: &canvas, fit: fit, family: family)
        }
        if let selected, selected.isPresent(on: family) {
            let rect = fit.rect(selected, family: family).insetBy(dx: -3, dy: -3)
            canvas.stroke(Path(roundedRect: rect, cornerRadius: 6), with: .color(StageTheme.amberBright), lineWidth: 2)
        }
    }

    /// What never changes while playing (housing, cap shadows and plastic,
    /// sunk wells): its own layer, repainted only when the size changes.
    static func paintStatic(_ canvas: inout LiveCanvas, family: ControllerFamily? = nil) {
        let fit = ControllerStageFit(canvas.size), s = fit.scale
        paintBody(&canvas, body.applying(fit.transform), fit: fit)
        for element in ControllerStageGeometry.drawn(on: family) {
            let rect = fit.rect(element, family: family)
            switch element.kind {
            case .button:
                let round = ControllerStageGeometry.isRound(element)
                cap(&canvas, { round ? Path(ellipseIn: $0) : Path(roundedRect: $0, cornerRadius: min(4 * s, $0.height / 2)) }, rect: rect, s: s)
                if element.isMotion {
                    canvas.draw(text: element.displayName(on: family), font: .system(size: max(6, 8 * s), weight: .semibold),
                                color: Color.white.opacity(0.55), at: CGPoint(x: rect.midX, y: rect.maxY + 8 * s))
                }
            case .trigger:
                cap(&canvas, { Path(roundedRect: $0, cornerRadius: min(5 * s, $0.height / 2)) }, rect: rect, s: s)
            case .stick, .surface:
                let shape = element.kind == .stick ? Path(ellipseIn: rect)
                    : Path(roundedRect: rect, cornerRadius: (element == .touchpadSecond ? 5 : 10) * s)
                // Sunk into the housing: a dark well whose lower edge catches the light.
                canvas.fill(shape, with: .color(Color.black.opacity(element.kind == .stick ? 0.42 : 0.3)))
                canvas.stroke(shape.offsetBy(dx: 0, dy: 1.4 * s), with: .color(Color.white.opacity(0.07)), lineWidth: 1.2)
                if element.isMotion {
                    canvas.draw(text: element.displayName(on: family), font: .system(size: max(6, 8 * s), weight: .semibold),
                                color: Color.white.opacity(0.55), at: CGPoint(x: rect.midX, y: rect.maxY + 8 * s))
                }
            }
        }
    }

    /// The housing as moulded plastic: a soft drop shadow, a lit upper half,
    /// darker grips and a light rim on top. Only these three fills are clipped.
    private static func paintBody(_ canvas: inout LiveCanvas, _ shape: Path, fit: ControllerStageFit) {
        let s = fit.scale, box = shape.boundingRect
        canvas.fill(shape.offsetBy(dx: 0, dy: 12 * s), with: .color(Color.black.opacity(0.28)))
        canvas.fill(shape.offsetBy(dx: 0, dy: 5 * s), with: .color(Color.black.opacity(0.32)))
        canvas.fill(shape, with: .color(Color(white: 0.165)))
        // Light from above: concentric faint ellipses fade in towards the top,
        // and the grips fall into shade the same way (soft, no hard edge).
        canvas.withClip(shape) { inner in
            for step in 0..<4 {
                let k = CGFloat(step) / 4
                inner.fill(Path(ellipseIn: CGRect(x: box.minX + box.width * (0.04 + 0.1 * k), y: box.minY - box.height * (0.45 - 0.1 * k),
                                                  width: box.width * (0.92 - 0.2 * k), height: box.height * (1.0 - 0.22 * k))),
                           with: .color(Color.white.opacity(0.016)))
                inner.fill(Path(ellipseIn: CGRect(x: box.minX - box.width * (0.25 - 0.05 * k), y: box.minY + box.height * (0.55 + 0.08 * k),
                                                  width: box.width * (1.5 - 0.1 * k), height: box.height * 0.9)),
                           with: .color(Color.black.opacity(0.04)))
            }
        }
        canvas.stroke(shape.offsetBy(dx: 0, dy: 1.2 * s), with: .color(Color.black.opacity(0.45)), lineWidth: 1.5)
        canvas.stroke(shape, with: .color(Color.white.opacity(0.13)), lineWidth: 1.2)
    }

    /// A raised cap at rest: shadow below and grey plastic (static layer).
    private static func cap(_ canvas: inout LiveCanvas, _ make: (CGRect) -> Path, rect: CGRect, s: CGFloat) {
        canvas.fill(make(rect.offsetBy(dx: 0, dy: 2.6 * s)), with: .color(Color.black.opacity(0.55)))
        canvas.fill(make(rect), with: .color(Color(white: 0.235)))
    }
    /// Pressed in: the cap's plastic darkens (live layer, over the static cap).
    private static func pressedCap(_ canvas: inout LiveCanvas, _ shape: Path) {
        canvas.fill(shape, with: .color(Color(white: 0.17)))
    }
    /// The sheen on the upper part of every cap: a static layer ABOVE the live
    /// one, so it lies on the tint without being repainted while playing.
    static func paintGloss(_ canvas: inout LiveCanvas, family: ControllerFamily? = nil) {
        let fit = ControllerStageFit(canvas.size), s = fit.scale
        for element in ControllerStageGeometry.drawn(on: family) where element.kind == .button || element.kind == .trigger {
            let rect = fit.rect(element, family: family)
            let round = element.kind == .button && ControllerStageGeometry.isRound(element)
            let g = round ? CGRect(x: rect.minX + rect.width * 0.18, y: rect.minY + rect.height * 0.08, width: rect.width * 0.64, height: rect.height * 0.4)
                          : CGRect(x: rect.minX + 2, y: rect.minY + 1.5, width: rect.width - 4, height: rect.height * 0.45)
            let shape = round ? Path(ellipseIn: g) : Path(roundedRect: g, cornerRadius: min(4 * s, g.height / 2))
            canvas.fill(shape, with: .color(Color.white.opacity(0.075)))
        }
    }

    private static func color(_ value: SpatialLayerColor?) -> Color {
        guard let value else { return Color.white.opacity(0.35) }
        return Color(red: value.red, green: value.green, blue: value.blue)
    }

    private static func draw(_ element: ControllerElement, look: ControllerElementLook, in canvas: inout LiveCanvas, fit: ControllerStageFit,
                             family: ControllerFamily?) {
        let rect = fit.rect(element, family: family)
        let tint = color(look.color)
        let restOpacity = look.color == nil ? 0.12 : 0.3
        let line: CGFloat = look.playing ? 2 : 1
        switch element.kind {
        case .button:
            let shrink = look.held ? rect.width * 0.05 : 0
            let r = rect.insetBy(dx: shrink, dy: shrink)
            let round = ControllerStageGeometry.isRound(element)
            let make: (CGRect) -> Path = { round ? Path(ellipseIn: $0) : Path(roundedRect: $0, cornerRadius: min(4 * fit.scale, $0.height / 2)) }
            let shape = make(r)
            if look.held { pressedCap(&canvas, shape) }
            canvas.fill(shape, with: .color(tint.opacity(look.playing ? 1 : (look.held ? 0.7 : restOpacity))))
            canvas.stroke(shape, with: .color(tint.opacity(0.9)), lineWidth: line)
            if family == .xbox, let face = ControllerStageGeometry.xboxFace(element) {
                // Unassigned: the printed letter color; assigned: the layer color leads.
                let ink = look.playing ? StageTheme.readableInk(on: tint) : (look.color == nil ? face.color : tint)
                canvas.draw(text: face.letter, font: .system(size: max(7, 13 * fit.scale), weight: .bold), color: ink,
                            at: CGPoint(x: r.midX, y: r.midY))
            } else if family == .xbox, element == .home {
                canvas.stroke(Path(ellipseIn: r.insetBy(dx: r.width * 0.28, dy: r.height * 0.28)), with: .color(Color.white.opacity(0.7)),
                              lineWidth: max(1, 1.4 * fit.scale))
            } else if family == .xbox, element == .create || element == .options {
                // View: two offset windows; Menu: three lines (Codex P3: never an empty cap).
                let c = CGPoint(x: r.midX, y: r.midY), w = r.height * 0.36, ink = look.playing ? StageTheme.readableInk(on: tint) : Color.white.opacity(0.75)
                var mark = Path()
                if element == .create {
                    mark.addRect(CGRect(x: c.x - w * 0.9, y: c.y - w * 0.7, width: w * 1.1, height: w * 0.9))
                    mark.addRect(CGRect(x: c.x - w * 0.2, y: c.y - w * 0.2, width: w * 1.1, height: w * 0.9))
                } else {
                    for k in -1...1 {
                        let y = c.y + CGFloat(k) * w * 0.55
                        mark.move(to: CGPoint(x: c.x - w, y: y)); mark.addLine(to: CGPoint(x: c.x + w, y: y))
                    }
                }
                canvas.stroke(mark, with: .color(ink), lineWidth: max(0.8, 1.1 * fit.scale))
            } else if let symbol = symbol(element, in: r) {
                let ink = look.playing ? StageTheme.readableInk(on: tint) : tint
                canvas.stroke(symbol, with: .color(ink), style: StrokeStyle(lineWidth: max(1, 1.8 * fit.scale), lineCap: .round, lineJoin: .round))
            }
            if [.l1, .r1].contains(element) || element.isTouchGesture {
                canvas.draw(text: ControllerStageGeometry.shortName(element) ?? element.displayName(on: family),
                            font: .system(size: max(6, (element.isTouchGesture ? 6.5 : 8) * fit.scale), weight: .semibold),
                            color: Color.white.opacity(0.75), at: CGPoint(x: r.midX, y: r.midY))
            }
        case .trigger:
            let shape = Path(roundedRect: rect, cornerRadius: 5 * fit.scale)
            if look.value > 0.5 { pressedCap(&canvas, shape) }
            canvas.fill(shape, with: .color(tint.opacity(look.color == nil ? 0.12 : 0.25)))
            if look.value > 0 {
                let height = rect.height * CGFloat(look.value)
                canvas.withClip(shape) { inner in
                    inner.fill(Path(CGRect(x: rect.minX, y: rect.maxY - height, width: rect.width, height: height)),
                               with: .color(tint.opacity(look.playing ? 1 : 0.7)))
                }
            }
            canvas.stroke(shape, with: .color(tint.opacity(0.9)), lineWidth: line)
            canvas.draw(text: ControllerStageGeometry.shortName(element) ?? element.displayName(on: family),
                        font: .system(size: max(6, (element.isTouchGesture ? 6.5 : 9) * fit.scale), weight: .semibold),
                        color: Color.white.opacity(0.8), at: CGPoint(x: rect.midX, y: rect.midY))
        case .stick, .surface:
            let shape = element.kind == .stick ? Path(ellipseIn: rect)
                : Path(roundedRect: rect, cornerRadius: (element == .touchpadSecond ? 5 : 10) * fit.scale)
            canvas.fill(shape, with: .color(tint.opacity(look.color == nil ? 0.10 : 0.2)))
            canvas.withClip(shape) { inner in
                for sector in look.sectors {
                    inner.fill(wedge(index: sector.index, count: sector.count, in: rect),
                               with: .color(color(sector.color).opacity(sector.playing ? 0.95 : 0.3)))
                }
            }
            canvas.stroke(shape, with: .color(tint.opacity(0.9)), lineWidth: line)
            if element.kind == .stick {
                let point = look.position ?? .init(x: 0, y: 0)
                let knob = rect.width * 0.45
                let center = CGPoint(x: rect.midX + CGFloat(point.x) * rect.width * 0.28, y: rect.midY - CGFloat(point.y) * rect.height * 0.28)
                let k = CGRect(x: center.x - knob / 2, y: center.y - knob / 2, width: knob, height: knob)
                // A domed cap with a concave thumb rest.
                canvas.fill(Path(ellipseIn: k.offsetBy(dx: 0, dy: 3.5 * fit.scale)), with: .color(Color.black.opacity(0.55)))
                canvas.fill(Path(ellipseIn: k), with: .color(Color(white: 0.27)))
                canvas.fill(Path(ellipseIn: k), with: .color(tint.opacity(look.playing ? 1 : (look.color == nil ? 0.25 : 0.6))))
                canvas.fill(Path(ellipseIn: k.insetBy(dx: knob * 0.16, dy: knob * 0.16).offsetBy(dx: 0, dy: knob * 0.03)),
                            with: .color(Color.black.opacity(0.16)))
                canvas.fill(Path(ellipseIn: CGRect(x: k.minX + knob * 0.24, y: k.minY + knob * 0.08, width: knob * 0.52, height: knob * 0.26)),
                            with: .color(Color.white.opacity(0.13)))
            } else {
                if element == .touchpadSecond {
                    canvas.draw(text: "2nd", font: .system(size: max(6, 6.5 * fit.scale), weight: .semibold),
                                color: Color.white.opacity(0.6), at: CGPoint(x: rect.midX, y: rect.midY))
                }
                // The touchpad also shows where the second finger lies, as a ring.
                if element == .touchpad, let second = look.secondFinger {
                    let ring = 12 * fit.scale
                    let center = CGPoint(x: rect.midX + CGFloat(second.x) * rect.width / 2, y: rect.midY - CGFloat(second.y) * rect.height / 2)
                    canvas.stroke(Path(ellipseIn: CGRect(x: center.x - ring / 2, y: center.y - ring / 2, width: ring, height: ring)),
                                  with: .color(tint), lineWidth: max(1, 2 * fit.scale))
                }
            }
            if element.kind == .surface, let point = look.position {
                let dot = (element == .touchpadSecond ? 6 : 12) * fit.scale
                let center = CGPoint(x: rect.midX + CGFloat(point.x) * rect.width / 2, y: rect.midY - CGFloat(point.y) * rect.height / 2)
                canvas.fill(Path(ellipseIn: CGRect(x: center.x - dot / 2, y: center.y - dot / 2, width: dot, height: dot)), with: .color(tint))
            }
        }
    }

    /// Sector `index` of `count`, clockwise from up, sector 0 centred on up.
    static func wedge(index: Int, count: Int, in rect: CGRect) -> Path {
        let width = 360 / Double(max(count, 1))
        let start = Double(index) * width - width / 2 - 90
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.move(to: center)
        path.addArc(center: center, radius: hypot(rect.width, rect.height), startAngle: .degrees(start), endAngle: .degrees(start + width), clockwise: false)
        path.closeSubpath()
        return path
    }

    /// The face symbols and arrows, drawn as strokes.
    private static func symbol(_ element: ControllerElement, in rect: CGRect) -> Path? {
        let c = CGPoint(x: rect.midX, y: rect.midY), s = min(rect.width, rect.height) * 0.22
        var path = Path()
        switch element {
        case .cross:
            path.move(to: CGPoint(x: c.x - s, y: c.y - s)); path.addLine(to: CGPoint(x: c.x + s, y: c.y + s))
            path.move(to: CGPoint(x: c.x + s, y: c.y - s)); path.addLine(to: CGPoint(x: c.x - s, y: c.y + s))
        case .circle: path.addEllipse(in: CGRect(x: c.x - s, y: c.y - s, width: 2 * s, height: 2 * s))
        case .square: path.addRect(CGRect(x: c.x - s, y: c.y - s, width: 2 * s, height: 2 * s))
        case .triangle:
            path.move(to: CGPoint(x: c.x, y: c.y - s * 1.1)); path.addLine(to: CGPoint(x: c.x + s * 1.1, y: c.y + s * 0.8))
            path.addLine(to: CGPoint(x: c.x - s * 1.1, y: c.y + s * 0.8)); path.closeSubpath()
        case .dpadUp, .dpadDown, .dpadLeft, .dpadRight:
            let a: CGFloat = s * 1.2
            let tips: [CGPoint]
            switch element {
            case .dpadUp: tips = [CGPoint(x: c.x, y: c.y - a), CGPoint(x: c.x + a, y: c.y + a * 0.6), CGPoint(x: c.x - a, y: c.y + a * 0.6)]
            case .dpadDown: tips = [CGPoint(x: c.x, y: c.y + a), CGPoint(x: c.x + a, y: c.y - a * 0.6), CGPoint(x: c.x - a, y: c.y - a * 0.6)]
            case .dpadLeft: tips = [CGPoint(x: c.x - a, y: c.y), CGPoint(x: c.x + a * 0.6, y: c.y - a), CGPoint(x: c.x + a * 0.6, y: c.y + a)]
            default: tips = [CGPoint(x: c.x + a, y: c.y), CGPoint(x: c.x - a * 0.6, y: c.y - a), CGPoint(x: c.x - a * 0.6, y: c.y + a)]
            }
            path.addLines(tips); path.closeSubpath()
        case .home: path.addEllipse(in: CGRect(x: c.x - s * 0.8, y: c.y - s * 0.8, width: 1.6 * s, height: 1.6 * s))
        default: return nil
        }
        return path
    }

    /// One outline: a wide top, two grips and the bridge between them.
    static let body: Path = {
        var path = Path()
        path.move(to: CGPoint(x: 120, y: 30))
        path.addLine(to: CGPoint(x: 300, y: 30))
        path.addCurve(to: CGPoint(x: 400, y: 120), control1: CGPoint(x: 370, y: 30), control2: CGPoint(x: 395, y: 70))
        path.addCurve(to: CGPoint(x: 360, y: 248), control1: CGPoint(x: 408, y: 180), control2: CGPoint(x: 400, y: 245))
        path.addCurve(to: CGPoint(x: 296, y: 210), control1: CGPoint(x: 330, y: 252), control2: CGPoint(x: 312, y: 228))
        path.addCurve(to: CGPoint(x: 124, y: 210), control1: CGPoint(x: 260, y: 196), control2: CGPoint(x: 160, y: 196))
        path.addCurve(to: CGPoint(x: 60, y: 248), control1: CGPoint(x: 108, y: 228), control2: CGPoint(x: 90, y: 252))
        path.addCurve(to: CGPoint(x: 20, y: 120), control1: CGPoint(x: 20, y: 245), control2: CGPoint(x: 12, y: 180))
        path.addCurve(to: CGPoint(x: 120, y: 30), control1: CGPoint(x: 25, y: 70), control2: CGPoint(x: 50, y: 30))
        path.closeSubpath()
        return path
    }()
}

/// A transparent mouse area over one drawn element. It never reads live state,
/// so device reports do not rebuild it.
struct ControllerHitArea: View {
    let element: ControllerElement
    let family: ControllerFamily?
    let rect: CGRect
    let playsWithMouse: Bool
    let editable: Bool
    let stage: ControllerStageModel
    let select: (ControllerElement) -> Void
    /// Right-click: select it for editing, even while the mouse plays.
    let edit: (ControllerElement) -> Void
    let openCard: (ControllerElement) -> Void
    /// The card of this element, anchored here (wide stage only).
    let cardShown: Binding<Bool>
    let card: () -> AnyView
    /// Right-click on a stick, the touchpad or the tilt: its enlarged surface.
    var openZones: (ControllerElement) -> Void = { _ in }
    @State private var dragging = false

    var body: some View {
        Color.clear
            .frame(width: rect.width, height: rect.height)
            .contentShape(Rectangle())
            // The drag reads its location in the element's own frame (owner 21.11.2026:
            // after .position the local space was the whole stage, every stick went right-down).
            .gesture(gesture)
            .popover(isPresented: cardShown, arrowEdge: .bottom) { card() }
            .position(x: rect.midX, y: rect.midY)
            .contextMenu {
                if editable {
                    Button("Card of \(element.displayName(on: family))") { edit(element) }
                    if element.isPositional {
                        Button("Zones of \(element.displayName(on: family))") { openZones(element) }
                    }
                }
            }
            .help(element.displayName(on: family))
            .accessibilityElement()
            .accessibilityLabel(element.displayName(on: family))
            .accessibilityAddTraits(.isButton)
    }

    private var gesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                guard playsWithMouse else { return }
                switch element.kind {
                case .button:
                    if !dragging { dragging = true; stage.press(element, true) }
                case .trigger:
                    dragging = true
                    // Dragging down pulls the trigger; the start counts as a light touch.
                    stage.setValue(element, Double(max(0.15, min(1, value.translation.height / (2 * rect.height) + 0.15))))
                case .stick, .surface:
                    dragging = true
                    let x = Double((value.location.x - rect.width / 2) / (rect.width / 2))
                    let y = Double(-(value.location.y - rect.height / 2) / (rect.height / 2))
                    stage.setPosition(element, .init(x: x, y: y))
                }
            }
            .onEnded { value in
                // A gesture that began playing always releases what it holds,
                // even if the mode changed meanwhile (Codex 19.11.2026).
                guard ControllerGestureEnd.make(began: dragging, playsWithMouse: playsWithMouse) == .release else {
                    select(element); return
                }
                dragging = false
                switch element.kind {
                case .button: stage.press(element, false)
                case .trigger: stage.setValue(element, nil)
                case .stick, .surface:
                    stage.setPosition(element, nil)
                    // A click without movement is the stick click (L3/R3).
                    if playsWithMouse, hypot(value.translation.width, value.translation.height) < 2, let click = ControllerElementLook.click(of: element) {
                        stage.press(click, true)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { stage.press(click, false) }
                    }
                }
            }
    }
}

/// The controller's battery in the stage header: symbol and percent, red when low.
struct ControllerBatteryBadge: View {
    let battery: ControllerBattery
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: battery.symbol)
            Text(battery.text).font(.caption.monospacedDigit())
        }
        .foregroundColor(battery.isLow ? .red : .secondary)
        .help(battery.isLow ? "Controller battery low: \(battery.text)" : "Controller battery: \(battery.text)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Controller battery").accessibilityValue(battery.text)
        .accessibilityIdentifier("controller.battery")
    }
}

/// „Select | Play“ for the mouse on the drawn controller (owner 18.11.2026:
/// two modes are a slide switch). Its width is fixed for the header.
struct ControllerMouseModeSwitch: View {
    @Binding var plays: Bool
    nonisolated static let width: CGFloat = 112
    var body: some View {
        Button { plays.toggle() } label: {
            HStack(spacing: 7) {
                name("Select", on: !plays)
                ModeSwitch(right: plays).frame(width: 30, height: 16)
                name("Play", on: plays)
            }
            .padding(6).frame(width: Self.width).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(HelmutChrome.control).cornerRadius(4)
        .help(plays ? "The mouse plays the drawn controller · click to select parts for editing"
                    : "A click selects a part for editing · click to play the drawn controller with the mouse")
        .accessibilityLabel("Mouse mode").accessibilityValue(plays ? "Play" : "Select")
        .accessibilityIdentifier("controller.mouse.mode")
    }
    private func name(_ text: String, on: Bool) -> some View {
        Text(text).font(.system(size: 10, weight: on ? .semibold : .regular)).lineLimit(1).fixedSize()
            .foregroundColor(on ? StageTheme.amber : .secondary)
    }
}

/// The sidebar of the pad: the controller layer list, and below it the
/// layers of the selected part, in the place where the scanner shows its
/// layers. On the pad stage it is always there; with both stages it takes the
/// scanner's place only while a controller part is selected.
struct ControllerInspectorPane: View {
    /// The same stage decision as `MeasurementPane` (an unknown stage choice is the scanner).
    static func isShown(editable: Bool, editsDeviceFields: Bool, stageSource: String, hasSelection: Bool) -> Bool {
        guard editable, !editsDeviceFields else { return false }
        switch StageSourceChoice(rawValue: stageSource) ?? .scanner {
        case .scanner: return false
        case .controller: return true
        case .both: return hasSelection
        }
    }
    @ObservedObject var instrument: SpatialInstrumentRuntimeModel
    let stage: ControllerStageModel
    @ObservedObject var selection: ControllerStageSelection
    var display: PerformanceDisplayModel? = nil
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "gamecontroller").foregroundColor(StageTheme.amber)
                    Text("Game controller").font(.caption).foregroundColor(.secondary)
                    Spacer()
                    if let element = selection.element, selection.card != element {
                        Button { stage.selection.openCard(element) } label: { Image(systemName: "slider.horizontal.below.rectangle") }
                            .buttonStyle(.borderless).help("Open the card of \(element.displayName) at the controller")
                            .accessibilityLabel("Open card").accessibilityIdentifier("controller.card.open")
                    }
                    if selection.element != nil {
                        Button { stage.selection.select(nil) } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.borderless).help("Close · back to the layers")
                            .accessibilityLabel("Close controller settings").accessibilityIdentifier("controller.inspector.close")
                    }
                }
                ControllerLayerListView(instrument: instrument, selection: selection, scene: stage.scene, display: display)
                // The settings themselves live only in the card at the controller (owner 21.11.2026).
            }.padding(8)
        }
        .accessibilityIdentifier("controller.inspector")
    }
}

/// Where a component card opens: beside its element, or as a sheet when the
/// stage is too narrow for a card next to the drawing.
enum ControllerCardPlacement {
    static let sheetBelowWidth: CGFloat = 560
    static func usesSheet(width: CGFloat) -> Bool { width < sheetBelowWidth }
}

/// What the end of a mouse gesture on a drawn element does.
enum ControllerGestureEnd: Equatable {
    case release, select
    /// A gesture that began playing releases; otherwise the current mode decides.
    static func make(began playing: Bool, playsWithMouse: Bool) -> Self {
        playing || playsWithMouse ? .release : .select
    }
}

/// The pad's beat pulse settings (BEWEGUNG G3b); pure, so tests run the same
/// edit as the popover.
enum ControllerPulseEditing {
    static let beatsRange = 1...16
    static let strengthRange = 5...100
    static func setting(_ layout: ControllerDocument, accent: ControllerBeatPulse.Accent?) -> ControllerDocument {
        var next = layout
        if let accent {
            var pulse = layout.beatPulse ?? ControllerBeatPulse()
            pulse.accent = accent
            next.beatPulse = pulse
        } else {
            next.beatPulse = nil
        }
        return next
    }
    static func setting(_ layout: ControllerDocument, beats: Int? = nil, strengthPercent: Int? = nil, light: Bool? = nil) -> ControllerDocument {
        guard var pulse = layout.beatPulse else { return layout }
        if let beats { pulse.beatsPerBar = min(beatsRange.upperBound, max(beatsRange.lowerBound, beats)) }
        if let strengthPercent { pulse.strength = Double(min(strengthRange.upperBound, max(strengthRange.lowerBound, strengthPercent))) / 100 }
        if let light { pulse.light = light }
        var next = layout; next.beatPulse = pulse
        return next
    }
    static func summary(_ pulse: ControllerBeatPulse?) -> String {
        guard let pulse else { return "Beat pulse: off · the pad can vibrate and flash in time with the transport" }
        let when = pulse.accent == .everyBeat ? "every beat (bar start stronger)" : "each bar start"
        return "Beat pulse: \(when), \(pulse.beatsPerBar) beats per bar, \(Int((pulse.strength * 100).rounded())) %\(pulse.light ? ", light flashes" : "")"
    }
}

/// Popover of the stage header's metronome: when the pad pulses, how strongly,
/// with or without the light bar. Pulses only while the transport runs.
struct ControllerBeatPulseEditor: View {
    @ObservedObject var instrument: SpatialInstrumentRuntimeModel

    var body: some View {
        let layout = instrument.document.controller
        let pulse = layout.beatPulse
        VStack(alignment: .leading, spacing: 8) {
            Text("Beat pulse").font(.headline)
            HStack(spacing: 6) {
                choice("speaker.slash", "Off", selected: pulse == nil) { apply(ControllerPulseEditing.setting(layout, accent: nil)) }
                choice("metronome", "Every beat", selected: pulse?.accent == .everyBeat) { apply(ControllerPulseEditing.setting(layout, accent: .everyBeat)) }
                choice("1.circle", "Bar start only", selected: pulse?.accent == .downbeat) { apply(ControllerPulseEditing.setting(layout, accent: .downbeat)) }
            }
            if let pulse {
                Stepper("\(pulse.beatsPerBar) beats per bar", value: Binding(
                    get: { pulse.beatsPerBar },
                    set: { apply(ControllerPulseEditing.setting(layout, beats: $0)) }), in: ControllerPulseEditing.beatsRange)
                    .help("Groups the beats: the first of each group is the strong one")
                HStack {
                    Image(systemName: "waveform.path").foregroundColor(.secondary)
                    Stepper("\(Int((pulse.strength * 100).rounded())) %", value: Binding(
                        get: { Int((pulse.strength * 100).rounded()) },
                        set: { apply(ControllerPulseEditing.setting(layout, strengthPercent: $0)) }), in: ControllerPulseEditing.strengthRange, step: 5)
                }
                .help("How strongly the pad vibrates on the strong beat; the others at 60 %")
                Toggle(isOn: Binding(get: { pulse.light }, set: { apply(ControllerPulseEditing.setting(layout, light: $0)) })) {
                    Label("Light bar flashes", systemImage: "lightbulb")
                }
                .help("The light bar flashes briefly on each pulse")
            }
            Text("Pulses only while the transport runs (tempo Send or Receive). Panic or Stop pause it until the next start.")
                .font(.caption2).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .frame(width: 260, alignment: .leading)
        .accessibilityIdentifier("controller.pulse.editor")
    }

    private func choice(_ symbol: String, _ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 30, height: 24)
                .background(RoundedRectangle(cornerRadius: 5).fill(selected ? StageTheme.amber.opacity(0.35) : Color.white.opacity(0.06)))
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }

    private func apply(_ layout: ControllerDocument) {
        guard layout != instrument.document.controller else { return }
        instrument.setControllerLayout(layout, name: "Beat pulse")
    }
}
