import Combine
import Foundation
import PlanariumControllerCore
import PlanariumDomain
import PlanariumRuntime

/// The game controller part of the stage: the compiled assignments of the
/// instrument (with the ones the scanner already owns kept out) and the
/// on-screen controller. The runtime plays both through one path.
@MainActor public final class ControllerStageModel: ObservableObject {
    /// Which drawn element the editor works on and whether the mouse plays or
    /// selects. Session state, observed apart from the busy simulated state.
    public let selection = ControllerStageSelection()
    /// Assignments refused because another source owns their target class.
    @Published public private(set) var conflicts: [UUID: OutputConflict] = [:]
    /// What the on-screen controller holds right now (mouse simulation).
    @Published public private(set) var simulated: ControllerState = .neutral
    @Published public private(set) var installedLayout: ControllerDocument = .empty
    /// The connected controller's battery; nil without a controller or without a report.
    @Published public private(set) var battery: ControllerBattery?
    public func setBattery(_ next: ControllerBattery?) { if battery != next { battery = next } }
    /// The running scene's pad mute state, observed apart from the busy state.
    public let scene = ControllerSceneActivity()
    public func setSceneMembers(_ next: Set<UUID>?) { scene.set(next) }
    public func isUnmuted(_ layer: ControllerLayer) -> Bool { scene.isUnmuted(layer) }
    /// The pad layers a scene captured now plays: unmuted ones (not the solo result).
    public func sceneCapture(_ document: ControllerDocument) -> Set<UUID>? {
        document.layers.isEmpty ? nil : Set(document.layers.filter(scene.isUnmuted).map(\.id))
    }
    /// Mute/unmute inside the running scene where the document bit already agrees.
    public func setSceneActivity(_ id: UUID, active: Bool) { runtime.setPadSceneActivity(id, active: active) }

    /// Read-only device probe (raw finger 2 and motion values to a file). Set by
    /// the composition when a real controller source exists.
    public typealias ProbeRecorder = @Sendable (_ seconds: Double, _ url: URL, _ done: @escaping @Sendable (ControllerDeviceProbeOutcome) -> Void) -> Void
    var probeRecorder: ProbeRecorder?
    /// What the probe last did, for the stage header; nil before the first probe.
    @Published public private(set) var probeStatus: String?
    @Published public private(set) var isProbing = false
    public var canProbe: Bool { probeRecorder != nil }
    /// Sets the pad's current tilt as its rest position (source command); set by
    /// the composition when a real controller source exists.
    var tiltRest: (@Sendable () -> Void)?
    /// Offered exactly while the source measures and plays the tilt (effective
    /// plan with scenes and solo, device capability, connection).
    @Published public private(set) var canSetTiltRest = false
    public func setTiltLive(_ live: Bool) { if canSetTiltRest != live { canSetTiltRest = live } }
    public func setTiltRest() { tiltRest?() }
    /// Where probes are written: beside the presets, never inside the repository.
    nonisolated public static func probeDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Planarium/Controller probes", isDirectory: true)
    }

    public func startProbe(seconds: Double = 20, now: Date = Date()) {
        guard let probeRecorder, !isProbing else { return }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = Self.probeDirectory().appendingPathComponent("controller-probe-\(formatter.string(from: now)).csv")
        isProbing = true
        probeStatus = "Probe running (\(Int(seconds)) s): touch with two fingers, tilt and turn the controller"
        probeRecorder(seconds, url) { [weak self] outcome in
            Task { @MainActor [weak self] in self?.finishProbe(outcome) }
        }
    }

    func finishProbe(_ outcome: ControllerDeviceProbeOutcome) {
        isProbing = false
        switch outcome {
        case .saved(let rows, let name, let note):
            probeStatus = "Probe saved: \(rows) rows in \(name)" + (note.map { " (\($0))" } ?? "")
        case .failed(let reason):
            probeStatus = "Probe failed: \(reason)"
        }
    }
    private let runtime: PerformanceRuntime

    init(runtime: PerformanceRuntime) { self.runtime = runtime }

    /// Compiles the layout against the scanner instrument's targets and installs
    /// it. Throws only for an invalid layout; conflicts are reported, not thrown.
    func install(_ layout: ControllerDocument, scanner: CompiledInstrument) throws {
        runtime.installController(try prepare(layout, scanner: scanner))
    }

    /// Compiles and records the plan without installing it; the caller hands it
    /// to the runtime together with the scanner plan it was compiled against.
    func prepare(_ layout: ControllerDocument, scanner: CompiledInstrument, origins: [UUID: UUID] = [:]) throws -> CompiledControllerLayout? {
        var compiled = try Self.compile(layout, scanner: scanner)
        compiled.origins = origins
        installedLayout = layout
        if conflicts != compiled.conflicts { conflicts = compiled.conflicts }
        selection.follow(layout.layers)
        // A beat pulse alone is a plan too (G3b): it plays nothing but pulses.
        return layout.layers.isEmpty && layout.beatPulse == nil ? nil : compiled
    }

    /// MIDI source assignments refused because an earlier owner holds their
    /// target class, per source.
    @Published public private(set) var midiConflicts: [PlayingSourceID: [UUID: OutputConflict]] = [:]

    /// MIDI controller sources compiled after the scanner and the pad, in
    /// document order; recorded, not installed. Sources without assignments
    /// are still installed: their connection and later edits keep their engine.
    func prepareMIDI(_ layouts: [MIDIControllerLayout], scanner: CompiledInstrument,
                     pad: CompiledControllerLayout?) throws -> [CompiledMIDIControllerLayout] {
        let compiled = try CompiledMIDIControllerLayout.compileInOrder(layouts, sumEndpoint: scanner.sumMIDIEndpoint,
            established: scanner.outputClaims() + (pad?.establishedClaims ?? []))
        let conflicts = Dictionary(compiled.map { ($0.source, $0.conflicts) }, uniquingKeysWith: { a, _ in a })
            .filter { !$0.value.isEmpty }
        if midiConflicts != conflicts { midiConflicts = conflicts }
        return compiled
    }

    /// Pad and MIDI sources against an unchanged scanner plan, as one change.
    func installSources(_ layout: ControllerDocument, midi: [MIDIControllerLayout], scanner: CompiledInstrument,
                        origins: [UUID: UUID] = [:]) throws {
        let pad = try prepare(layout, scanner: scanner, origins: origins)
        runtime.installSources(controller: pad, midi: try prepareMIDI(midi, scanner: scanner, pad: pad))
    }

    static func compile(_ layout: ControllerDocument, scanner: CompiledInstrument) throws -> CompiledControllerLayout {
        try CompiledControllerLayout(layout, source: .controller(0), sumEndpoint: scanner.sumMIDIEndpoint,
                                     established: scanner.outputClaims(), scenes: scanner.scenes.map(\.activeControllerLayerIDs),
                                     arpeggiatedStrips: InstrumentChannel.arpeggiated(scanner.channels))
    }

    /// Presses, moves or releases elements of the on-screen controller.
    public func simulate(_ state: ControllerState) {
        guard state != simulated else { return }
        simulated = state
        runtime.simulateController(state)
    }
    public func press(_ element: ControllerElement, _ down: Bool) {
        var next = simulated
        if down { next.pressed.insert(element) } else { next.pressed.remove(element) }
        simulate(next)
    }
    public func setValue(_ element: ControllerElement, _ value: Double?) {
        var next = simulated
        next.values[element] = value.map { min(max($0, 0), 1) }
        simulate(next)
    }
    public func setPosition(_ element: ControllerElement, _ point: ControllerPoint?) {
        var next = simulated
        next.positions[element] = point
        simulate(next)
    }
    /// Lets go of everything on the on-screen controller.
    public func releaseSimulation() { simulate(.neutral) }
}

extension SpatialInstrumentRuntimeModel {
    /// Replaces the controller layers as one undoable edit. An edit that would
    /// change a locked layer (beyond mute, solo and the lock) is refused here,
    /// whichever control asked for it; undo, redo and loading a preset do not
    /// pass through this method.
    @discardableResult public func setControllerLayout(_ layout: ControllerDocument, name: String = "Controller assignment") -> Bool {
        applyControllerLayerEdit(.replacing(with: layout), name: name)
    }
    /// Every layer-list operation (K-EDIT): lock rule, compile check, the
    /// controller and the stored scenes (a new layer joins its origin's scenes,
    /// a deleted one leaves all) as ONE undoable edit; the origins go
    /// explicitly to the Q install (running membership) and to the history (redo).
    @discardableResult public func applyControllerLayerEdit(_ change: ControllerLayerEdit, name: String) -> Bool {
        guard change.controller != document.controller else { return false }
        guard document.controller.lockViolations(in: change.controller).isEmpty else {
            setControllerNotice("Locked layer · unlock it first")
            return false
        }
        do {
            _ = try ControllerStageModel.compile(change.controller, scanner: compiledInstrument)
            try editController(name: name, origins: change.origins) { document in
                document.scenes = change.scenes(document.scenes)
                document.controller = change.controller
            }
            return true
        } catch ControllerLayoutError.invalidVariation(let id) {
            // A variation's targets are a contract of the edit (VARIATION V3c):
            // deleting, re-kinding or arpeggiating a target is refused, never repaired silently.
            let name = change.controller.layers.first { $0.id == id }?.name ?? "A chord variation"
            setControllerNotice("Rejected · \(name) varies this chord · change or remove the variation first")
            return false
        } catch {
            setControllerNotice("Controller assignment rejected")
            return false
        }
    }
    /// The layer list's M: one contract per state. While a scene runs the pad,
    /// it mutes in that scene only (temporary, no undo; "Update scene" keeps
    /// it); otherwise, and always for scene buttons, it edits the layer (undoable).
    /// Exception: waking a layer that neither the document nor any scene uses
    /// needs ownership first, so it activates the layer in the document
    /// (undoable, checked against every source), which the running scene takes over.
    /// Returns whether it was a scene-only change.
    @discardableResult public func toggleControllerLayerMute(_ id: UUID) -> Bool {
        guard let layer = document.controller.layers.first(where: { $0.id == id }) else { return false }
        let waking = !controllerStage.isUnmuted(layer)
        if controllerStage.scene.members != nil && !CompiledControllerLayout.steersScenes(layer)
            && (!waking || CompiledControllerLayout.isClaimable(layer, scenes: document.scenes)) {
            controllerStage.setSceneActivity(id, active: !controllerStage.isUnmuted(layer))
            return true
        }
        setControllerLayout(document.controller.updating(id) { $0.isActive.toggle() }, name: "Change controller layer activity")
        return false
    }
    /// A card draft (threshold slider, border drag) commits only onto the
    /// document state it began on: a replaced preset or any edit in between
    /// drops it, even when the new document reuses the ids.
    @discardableResult public func commitControllerDraft(_ next: ControllerDocument, startedAt revision: SpatialDocumentRevision, name: String) -> Bool {
        guard document.revision == revision else { return false }
        return setControllerLayout(next, name: name)
    }

    /// Splits a trigger layer into travel steps as one undoable edit: the new
    /// steps take the original's settings, its stored scene memberships and,
    /// in the running scene, its current membership.
    @discardableResult public func splitControllerTravel(_ id: UUID, into count: Int) -> Bool {
        let ids = (1..<max(count, 2)).map { _ in (layer: UUID(), routing: UUID()) }
        return applyControllerLayerEdit(.split(id, into: count, in: document.controller, ids: ids), name: "Split trigger into steps")
    }
    public func updateControllerAssignment(_ assignment: ControllerLayer) {
        var layout = document.controller
        if let index = layout.layers.firstIndex(where: { $0.id == assignment.id }) { layout.layers[index] = assignment }
        else { layout.layers.append(assignment) }
        setControllerLayout(layout)
    }
    public func removeControllerAssignment(_ id: UUID) {
        applyControllerLayerEdit(.remove(id, in: document.controller), name: "Remove controller assignment")
    }
}

/// The stage's editing focus (owner 19.11.2026: settings in the sidebar, a
/// click selects by default, playing with the mouse is chosen explicitly).
/// The running scene's pad layers as Q reports them; nil = the document's mute state.
@MainActor public final class ControllerSceneActivity: ObservableObject {
    @Published public private(set) var members: Set<UUID>?
    public init() {}
    func set(_ next: Set<UUID>?) { if members != next { members = next } }
    /// Unmuted right now: the running scene's choice, except for scene buttons
    /// and layer controls, which follow the document.
    public func isUnmuted(_ layer: ControllerLayer) -> Bool {
        guard let members, !CompiledControllerLayout.steersScenes(layer) else { return layer.isActive }
        return members.contains(layer.id)
    }
}

@MainActor public final class ControllerStageSelection: ObservableObject {
    @Published public var element: ControllerElement?
    /// In edit mode a click selects unless the mouse is set to play. Outside
    /// edit mode the mouse always plays.
    @Published public var playsWithMouse = false
    /// The layer chosen in the pad's layer list; its component is `element`.
    /// Selecting another component clears it.
    @Published public private(set) var layerID: UUID?
    public init() {}
    public func select(_ next: ControllerElement?) {
        if element != next { element = next }
        if card != nil && card != next { card = nil }
        if zoneEditor != nil && zoneEditor != next { zoneEditor = nil }
        if layerID != nil { layerID = nil }
    }
    /// After any document change (edit, undo, preset): a chosen layer that is
    /// gone clears the layer choice; one that moved to another component takes
    /// its component along.
    public func follow(_ layers: [ControllerLayer]) {
        guard let id = layerID else { return }
        guard let layer = layers.first(where: { $0.id == id }) else { layerID = nil; return }
        if element != layer.element { element = layer.element }
        if card != nil && card != layer.element { card = nil }
        if zoneEditor != nil && zoneEditor != layer.element { zoneEditor = nil }
    }
    /// The component whose settings card is open at the drawn controller.
    @Published public private(set) var card: ControllerElement?
    /// Opens the card of a component (and selects it); one card at a time.
    public func openCard(_ component: ControllerElement) {
        if element != component { select(component) }
        // One open editor at a time: the card replaces the surface.
        if zoneEditor != nil { zoneEditor = nil }
        if card != component { card = component }
    }
    public func closeCard() { if card != nil { card = nil } }
    /// The enlarged stick surface (owner 21.11.2026: right-click opens it),
    /// where a stick's or the touchpad's zones are picked. nil = closed.
    @Published public private(set) var zoneEditor: ControllerElement?
    public func openZones(_ component: ControllerElement) {
        guard component.isPositional else { return }
        if element != component { select(component) }
        // One open editor at a time: the surface replaces the card.
        if card != nil { card = nil }
        if zoneEditor != component { zoneEditor = component }
    }
    public func closeZones() { if zoneEditor != nil { zoneEditor = nil } }
    public func selectLayer(_ id: UUID, on component: ControllerElement) {
        if element != component { element = component }
        if card != nil && card != component { card = nil }
        if zoneEditor != nil && zoneEditor != component { zoneEditor = nil }
        if layerID != id { layerID = id }
    }
}

extension SpatialInstrumentRuntimeModel {
    /// Replaces the MIDI controller sources as one undoable edit; a plan that
    /// does not compile is refused with a notice (conflicts only silence).
    @discardableResult public func setMIDIControllers(_ layouts: [MIDIControllerLayout], name: String = "MIDI controller") -> Bool {
        do {
            let pad = try? ControllerStageModel.compile(document.controller, scanner: compiledInstrument)
            var probe = document; probe.midiControllers = layouts
            try probe.validateMIDIControllers()
            _ = try CompiledMIDIControllerLayout.compileInOrder(layouts, sumEndpoint: compiledInstrument.sumMIDIEndpoint,
                established: compiledInstrument.outputClaims() + (pad?.establishedClaims ?? []))
            try edit(name: name) { $0.midiControllers = layouts }
            return true
        } catch {
            setControllerNotice("MIDI controller assignment rejected")
            return false
        }
    }
    /// A new, empty MIDI controller source at the end (lowest priority).
    @discardableResult public func addMIDIController(name: String) -> UUID? {
        guard document.midiControllers.count < CompiledMIDIControllerLayout.maximumSources else { return nil }
        let layout = MIDIControllerLayout(name: name)
        return setMIDIControllers(document.midiControllers + [layout], name: "Add MIDI controller") ? layout.id : nil
    }
    public func removeMIDIController(_ id: UUID) {
        setMIDIControllers(document.midiControllers.filter { $0.id != id }, name: "Remove MIDI controller")
    }
    public func renameMIDIController(_ id: UUID, to name: String) {
        updateMIDIController(id, name: "Rename MIDI controller") { $0.name = name }
    }
    @discardableResult public func updateMIDIAssignment(_ assignment: MIDIControlAssignment, in source: UUID) -> Bool {
        updateMIDIController(source) { layout in
            if let index = layout.assignments.firstIndex(where: { $0.id == assignment.id }) { layout.assignments[index] = assignment }
            else { layout.assignments.append(assignment) }
        }
    }
    public func removeMIDIAssignment(_ id: UUID, in source: UUID) {
        updateMIDIController(source, name: "Remove MIDI controller assignment") { $0.assignments.removeAll { $0.id == id } }
    }
    @discardableResult private func updateMIDIController(_ id: UUID, name: String = "MIDI controller assignment",
                                                         _ change: (inout MIDIControllerLayout) -> Void) -> Bool {
        var layouts = document.midiControllers
        guard let index = layouts.firstIndex(where: { $0.id == id }) else { return false }
        change(&layouts[index])
        guard layouts != document.midiControllers else { return true }
        return setMIDIControllers(layouts, name: name)
    }
}
