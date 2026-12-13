// Q shell: unchecked Sendable is confined to this owner. Musical state,
// router and deadline handles are touched only on the one serial Q. Ingress
// metadata is touched only under ingressLock. Immutable values cross queues.
// Public calls enqueue. Control acknowledgements and scene callbacks dispatch
// asynchronously to Main; note-producer callbacks explicitly execute on Q.
import Dispatch
import Foundation
import PlanariumDomain
@_exported import PlanariumControllerCore

public final class PerformanceRuntime: @unchecked Sendable {
    private enum Command: Sendable {
        case tempoChanged
        case timelineChanged
        case pulseBeat(epoch: UInt64, token: UInt64)
        case pulseEnd(epoch: UInt64, beat: Int)
        case arpeggioDeadline(UInt64)
        case monitorVisible(Bool)
        case play(PlayInput)
        case frame(ProfileFrame)
        case panic(Double)
        case attach(OutputPort)
        case retire(UUID, @Sendable () -> Void)
        case terminate(@Sendable () -> Void)
        case barrier(@Sendable () -> Void)
        case perform(@Sendable () -> Void)
        case beginPlan(UUID, CompiledActiveCell, @Sendable (NotePlanToken?) -> Void)
        case plan(PlannedNote, @Sendable (NotePlanResult) -> Void)
        case cancelPlans(UUID?)
        case noteDeadline(UInt64)
        case deadline(UInt64)
        case backlog(UUID)
        case controller(ControllerInputEvent)
        /// A simulated report and its acceptance time (like a device report's input time).
        case controllerSimulation(ControllerState, Double)
        case controllerInstall(CompiledControllerLayout?)
        case padSceneActivity(UUID, Bool)
        case controllerBacklog
        case installSources(CompiledInstrument, CompiledControllerLayout?, [CompiledMIDIControllerLayout], resetsPadScene: Bool)
        case midiInstall([CompiledMIDIControllerLayout])
        case sourcesInstall(CompiledControllerLayout?, [CompiledMIDIControllerLayout])
        case midiSource(PlayingSourceID, MIDISourceEvent)
        case midiBacklog(PlayingSourceID, session: UUID)
    }
    private let q = DispatchQueue(label: "de.planarium.performance", qos: .userInteractive)
    private let hostClock: HostMusicalClock
    private var tempoWake: DispatchSourceUserDataAdd?
    private var tempoWakeID: UUID?
    private var timelineWake: DispatchSourceUserDataAdd?
    private var timelineWakeID: UUID?
    // Q-only beat pulse state (BEWEGUNG G3b). `pulseEpoch` voids every timer of
    // a previous plan (stop, Panic, jump, setting/session change); `pulseToken`
    // voids a beat timer replaced by a re-plan of the same epoch (tempo change).
    private var pulseEpoch: UInt64 = 0
    private var pulseToken: UInt64 = 0
    private var pulseTimer: RuntimeCancellation?
    private var pulseEndTimer: RuntimeCancellation?
    private var pulsePending: BeatPulseSchedule.Beat?
    /// The clock's timeline revision the pending beat was planned on (Codex G3b C).
    private var pulsePendingTimeline: UInt64 = 0
    private var pulseLastBeat: Int?
    private var pulseActive: (beat: Int, until: Double, strength: Double, light: Bool)?
    /// The clock was seen moving since the last reset (a tempo change announced
    /// ahead continues on the old tempo; a start announced ahead does not).
    private var pulseSawMoving = false
    /// Panic or a user stop locks the pulse until the transport really starts
    /// again (the host clock's start count moves past this value).
    private var pulseBlockedStart: UInt64?
    private struct PulseKey: Equatable { let session: UUID?; let setting: ControllerBeatPulse?; let awake: Bool }
    private var pulseKey: PulseKey?
    private var arpeggios: [UUID: ArpeggioProducer] = [:]
    private var inhibitedArpeggios: Set<UUID> = []
    private var inhibitedInputs: [UUID: [ArpeggioProducer.Input]] = [:]
    private var failedArpeggios: Set<UUID> = []
    private var arpeggioTimer: RuntimeCancellation?
    private var arpeggioGeneration: UInt64 = 0
    private let clock: any RuntimeClock
    private let noteClock: any RuntimeClock
    private var noteTimer: RuntimeCancellation?
    private var noteTimerGeneration: UInt64 = 0
    private var planSources: [UUID: CompiledActiveCell] = [:]
    public let mailbox: DisplayFrameMailbox
    private var state = PlayState()
    /// The game controller and the MIDI controller sources: each its own
    /// engine and note ledger on Q, asked together through the registry.
    private var sources = PlayingSourceRegistry()
    private var sleeping = false
    /// Q-only: quit released everything; nothing asks for sensors afterwards.
    private var terminated = false
    private var router = OutputRouter()
    private let releaseJournal = OutputReleaseJournal()
    /// Runtime publishes scene state on Main after the measured control edge.
    /// It never calls authoring code synchronously from Q.
    public var onSceneChanged: (@Sendable (RuntimeSceneSnapshot) -> Void)? {
        get { ingressLock.lock(); defer { ingressLock.unlock() }; return sceneCallback }
        set { ingressLock.lock(); sceneCallback = newValue; ingressLock.unlock() }
    }
    private var sceneCallback: (@Sendable (RuntimeSceneSnapshot) -> Void)?
    /// Device status beside the display: the color of the controller assignment
    /// being played (nil: none), called on Q only on change. It never waits for
    /// the screen, so the light bar follows while the app is in the background.
    public var onControllerLight: (@Sendable (SpatialLayerColor?) -> Void)? {
        get { ingressLock.lock(); defer { ingressLock.unlock() }; return lightCallback }
        set { ingressLock.lock(); lightCallback = newValue; ingressLock.unlock() }
    }
    private var lightCallback: (@Sendable (SpatialLayerColor?) -> Void)?
    /// A controller's tap tempo press (TAP), called on Q once per press with the
    /// input time of its report (the runtime clock's epoch, shared by the tempo
    /// clock), the preset session it was played in and the tap epoch; Main runs
    /// the tap rule only while both are still current (`isCurrent`).
    public var onTempoTap: (@Sendable (TempoTapRequest) -> Void)? {
        get { ingressLock.lock(); defer { ingressLock.unlock() }; return tapCallback }
        set { ingressLock.lock(); tapCallback = newValue; ingressLock.unlock() }
    }
    private var tapCallback: (@Sendable (TempoTapRequest) -> Void)?
    /// Advanced on Q by Panic, a user stop, sleep, quit and a new preset session:
    /// a tap accepted before reaches Main invalid (under `ingressLock`).
    private var tapEpoch: UInt64 = 0
    /// Boundaries requested but not yet applied on Q (under `ingressLock`).
    private var pendingTapBoundaries = 0
    /// Whether a tap is still valid (any thread): its epoch is the current one
    /// and no stop, Panic, sleep, quit or new session is pending — a press Q
    /// reads between the request of a boundary and its application is void too.
    public func isCurrent(_ tap: TempoTapRequest) -> Bool {
        ingressLock.lock(); defer { ingressLock.unlock() }
        return tap.epoch == tapEpoch && pendingTapBoundaries == 0
    }
    /// A tap boundary (Codex TAP B): from its request every tap is void; the
    /// command enqueued right behind the boundary ends the pending state on Q and
    /// advances the epoch again, so a press read in between stays void for good.
    private func tapBoundary(if condition: Bool = true, _ enqueueBoundary: () -> Void) {
        guard condition else { enqueueBoundary(); return }
        ingressLock.lock(); pendingTapBoundaries += 1; tapEpoch &+= 1; ingressLock.unlock()
        enqueueBoundary()
        enqueue(.perform { [weak self] in
            guard let self else { return }
            self.ingressLock.lock(); self.pendingTapBoundaries -= 1; self.tapEpoch &+= 1; self.ingressLock.unlock()
        })
    }
    /// Advanced on Q by every boundary it applies (also those Q starts itself).
    private func advanceTapEpoch() { ingressLock.lock(); tapEpoch &+= 1; ingressLock.unlock() }
    /// The session last requested for install (under `ingressLock`): a new one is a tap boundary.
    private var requestedSession: UUID?
    private func isNewSession(_ instrument: CompiledInstrument) -> Bool {
        ingressLock.lock(); defer { ingressLock.unlock() }
        let new = requestedSession != nil && requestedSession != instrument.revision.session
        requestedSession = instrument.revision.session
        return new
    }
    /// Device demand beside the musical path: whether the effective pad plan
    /// plays the tilt, called on Q only on change (BEWEGUNG G1).
    public var onControllerMotionDemand: (@Sendable (ControllerMotionDemand) -> Void)? {
        get { ingressLock.lock(); defer { ingressLock.unlock() }; return motionDemandCallback }
        set { ingressLock.lock(); motionDemandCallback = newValue; ingressLock.unlock() }
    }
    private var motionDemandCallback: (@Sendable (ControllerMotionDemand) -> Void)?
    /// The pad's vibration (BEWEGUNG G3): the device session it is meant for and
    /// its strength 0…1, called on Q only on change (in steps of 1/100); 0 on
    /// every release, stop, Panic, sleep and quit. The device applies a strength
    /// above 0 only to that session (Codex G3a A: never to a pad that replaced it).
    public var onControllerHaptic: (@Sendable (ControllerHapticRequest) -> Void)? {
        get { ingressLock.lock(); defer { ingressLock.unlock() }; return hapticCallback }
        set { ingressLock.lock(); hapticCallback = newValue; ingressLock.unlock() }
    }
    private var hapticCallback: (@Sendable (ControllerHapticRequest) -> Void)?
    /// The beat pulse (G3b), called on Q only on change: vibration strength and
    /// flash colour for one device session until a time, or `.ended`. Separate
    /// from the layer vibration and colour, which the device keeps beneath it.
    public var onControllerPulse: (@Sendable (ControllerPulseRequest) -> Void)? {
        get { ingressLock.lock(); defer { ingressLock.unlock() }; return flashCallback }
        set { ingressLock.lock(); flashCallback = newValue; ingressLock.unlock() }
    }
    private var flashCallback: (@Sendable (ControllerPulseRequest) -> Void)?
    private var publishedFlash: ControllerPulseRequest?
    /// The adaptive triggers (R2), called on Q only on change: the feel of L2
    /// and R2 derived from the effective plan for one device session, off on
    /// sleep, quit and without a pad. After Panic or a user stop a trigger stays
    /// off until a later report shows it released (`triggerLocks`).
    public var onControllerTriggers: (@Sendable (ControllerTriggerRequest) -> Void)? {
        get { ingressLock.lock(); defer { ingressLock.unlock() }; return triggerCallback }
        set { ingressLock.lock(); triggerCallback = newValue; ingressLock.unlock() }
    }
    private var triggerCallback: (@Sendable (ControllerTriggerRequest) -> Void)?
    private var publishedTriggers: ControllerTriggerRequest?
    /// Q-only: triggers kept off since Panic or a user stop until released.
    private var triggerLocks: Set<ControllerElement> = []
    /// A trigger at or below this travel counts as released.
    static let triggerReleased = 0.02
    /// Q-only: the last request handed to `onControllerHaptic`.
    private var publishedHaptic: ControllerHapticRequest?
    /// Q-only: the last demand handed to `onControllerMotionDemand`.
    private var publishedMotionDemand: ControllerMotionDemand?
    /// Q-only: the last color handed to `onControllerLight`.
    private var publishedLight: SpatialLayerColor??
    public var unconfirmedNoteOffs: [UnconfirmedNoteOff] { releaseJournal.snapshot() }
    private var timer: RuntimeCancellation?
    private var scheduledDeadline: Double?
    private var timerGeneration: UInt64 = 0

    private let ingressLock = NSLock()
    private var commands: [Command?] = []
    private var commandHead = 0
    private var queuedProfiles = 0
    /// Ingress-locked: queued controller reports and the overload latch.
    private var queuedControllerReports = 0
    private var controllerOverloaded = false
    /// About two seconds of DualSense reports; far beyond normal Q latency.
    static let controllerBacklogLimit = 512
    /// Ingress-locked: queued byte packets per MIDI source AND input session,
    /// and their overload latch. Bytes of an old or foreign session never
    /// count against, refuse or release the current one (Codex 2c).
    private struct MIDIIngress: Hashable { let source: PlayingSourceID; let session: UUID }
    private var queuedMIDIPackets: [MIDIIngress: Int] = [:]
    private var midiOverloaded: Set<MIDIIngress> = []
    /// Far beyond what a pedal board or keyboard sends within Q latency.
    static let midiBacklogLimit = 1_024
    private var ingressSessionID: UUID?
    private let profileCapacity: Int
    /// PLS streams in both 90- and 361-point modes are measured at 25 Hz.
    public static let profileRateHz: Double = 25
    public static let latencyBudgetSeconds: Double = 2
    private var backlogStatus: InputBacklogStatus = .ready
    public var inputBacklogStatus: InputBacklogStatus {
        ingressLock.lock(); defer { ingressLock.unlock() }
        return backlogStatus
    }
    private var overflows: UInt64 = 0
    private var draining = false
    private var discarded: UInt64 = 0
    private var processed: UInt64 = 0
    private let timings = RuntimeTimingRecorder()
    public var diagnostics: RuntimeDiagnostics {
        ingressLock.lock()
        let counts = (processed, discarded, overflows)
        ingressLock.unlock()
        return timings.snapshot(processed: counts.0, discarded: counts.1, overflow: counts.2)
    }
    public var diagnosticTime: Double { clock.now }

    public init(clock: any RuntimeClock, mailbox: DisplayFrameMailbox, profileCapacity: Int? = nil, noteClock: (any RuntimeClock)? = nil, hostClock: HostMusicalClock = HostMusicalClock()) {
        let budgetCapacity = Int(Self.profileRateHz * Self.latencyBudgetSeconds)
        self.profileCapacity = max(1, min(profileCapacity ?? budgetCapacity, budgetCapacity))
        self.hostClock = hostClock
        self.clock = clock
        self.noteClock = noteClock ?? NotePlanningClock()
        self.mailbox = mailbox
        let wake = DispatchSource.makeUserDataAddSource(queue: q)
        wake.setEventHandler { [weak self] in self?.process(.tempoChanged) }
        wake.activate(); tempoWake = wake
        tempoWakeID = hostClock.addTempoWake(wake)
        let timeline = DispatchSource.makeUserDataAddSource(queue: q)
        timeline.setEventHandler { [weak self] in self?.process(.timelineChanged) }
        timeline.activate(); timelineWake = timeline
        timelineWakeID = hostClock.addTimelineWake(timeline)
    }
    deinit {
        if let id = tempoWakeID { hostClock.removeTempoWake(id) }
        if let id = timelineWakeID { hostClock.removeTimelineWake(id) }
        tempoWake?.cancel(); timelineWake?.cancel(); timer?.cancel(); noteTimer?.cancel(); arpeggioTimer?.cancel()
        pulseTimer?.cancel(); pulseEndTimer?.cancel()
    }
    /// The producer callback runs on Q and must never wait for Main.
    public func beginNotePlan(owner: UUID, source: CompiledActiveCell, ready: @escaping @Sendable (NotePlanToken?) -> Void) {
        enqueue(.beginPlan(owner, source, ready))
    }
    /// Completion is a Q-side queue-acceptance result, not a render receipt.
    public func planNote(_ note: PlannedNote, completion: @escaping @Sendable (NotePlanResult) -> Void = { _ in }) {
        enqueue(.plan(note, completion))
    }
    public func cancelNotePlans(owner: UUID? = nil) { enqueue(.cancelPlans(owner)) }
    public func setOutputMonitorVisible(_ visible: Bool) { enqueue(.monitorVisible(visible)) }
    public func frame(_ frame: ProfileFrame) {
        ingressLock.lock()
        guard frame.sessionID == ingressSessionID else {
            discarded &+= 1
            ingressLock.unlock()
            return
        }
        if backlogStatus == .overloaded {
            overflows &+= 1; discarded &+= 1
        } else if queuedProfiles < profileCapacity, clock.now - frame.time <= Self.latencyBudgetSeconds {
            commands.append(.frame(frame)); queuedProfiles += 1
        } else {
            overflows &+= 1
            discarded &+= 1
            beginBacklogLocked(session: frame.sessionID)
        }
        startDrainLocked()
        ingressLock.unlock()
    }
    /// Caller holds ingressLock. Keep every control/lifecycle command in FIFO
    /// order, discard only profiles, and enqueue a single complete release.
    private func beginBacklogLocked(session: UUID, enqueueRelease: Bool = true) {
        guard backlogStatus != .overloaded else { return }
        backlogStatus = .overloaded
        mailbox.notifyEvidenceChanged()
        for index in commandHead..<commands.count {
            if case .frame? = commands[index] {
                commands[index] = nil; discarded &+= 1
            }
        }
        commands = Array(commands[commandHead...].compactMap { $0 })
        commandHead = 0; queuedProfiles = 0
        if enqueueRelease { commands.append(.backlog(session)) }
    }
    public func install(_ instrument: CompiledInstrument) { tapBoundary(if: isNewSession(instrument)) { enqueue(.play(.install(instrument))) } }
    /// Scanner instrument, controller plan and MIDI source plans (document
    /// order) as ONE ownership change.
    /// `resetsPadScene`: a full document replacement (preset load) — the pad
    /// starts from the new document's mute state before its plan installs.
    public func install(_ instrument: CompiledInstrument, controller layout: CompiledControllerLayout?,
                        midi: [CompiledMIDIControllerLayout] = [], resetsPadScene: Bool = false) {
        tapBoundary(if: isNewSession(instrument)) { enqueue(.installSources(instrument, layout, midi, resetsPadScene: resetsPadScene)) }
    }
    public func sessionBegan(_ id: UUID) { enqueue(.play(.sessionBegan(id))) }
    public func sessionEnded(_ id: UUID, reason: InputSessionEndReason = .userRequested) { enqueue(.play(.sessionEnded(id, reason: reason))) }
    public func audition(_ point: MetricScanPoint?) { enqueue(.play(.audition(point, time: clock.now))) }
    public func panic() { tapBoundary { enqueue(.panic(clock.now)) } }
    public func releaseAudioForConfigurationChange() { enqueue(.play(.audioConfigurationChanged)) }
    public func releaseAudioChannel(_ id: UUID) { enqueue(.play(.releaseAudioChannel(id))) }
    public func stop() { tapBoundary { enqueue(.play(.stop)) } }
    public func selectScene(_ id: UUID) { enqueue(.play(.selectScene(id))) }
    public func sleep() { tapBoundary { enqueue(.play(.sleep)) } }
    public func wake() { enqueue(.play(.wake)) }
    public func terminate(ack: @escaping @Sendable () -> Void) { tapBoundary { enqueue(.terminate(ack)) } }
    public func acknowledge(_ ack: @escaping @Sendable () -> Void) { enqueue(.barrier(ack)) }
    public func perform(_ work: @escaping @Sendable () -> Void) { enqueue(.perform(work)) }
    public func attach(_ port: OutputPort) { enqueue(.attach(port)) }
    public func retire(_ id: UUID, ack: @escaping @Sendable () -> Void) { enqueue(.retire(id, ack)) }
    public func detectionChanged(_ instrument: CompiledInstrument) { enqueue(.play(.detectionChanged(instrument))) }
    public func roomContour(_ contour: SpatialRoomContour?) { enqueue(.play(.roomContour(contour))) }
    /// Reports of the game controller source, in their own order.
    public func controller(_ event: ControllerInputEvent) { enqueue(.controller(event)) }
    /// The on-screen controller; merged on top of the measured device state.
    public func simulateController(_ state: ControllerState) { enqueue(.controllerSimulation(state, clock.now)) }
    /// Mute or unmute one pad layer inside the running scene only (its document
    /// bit already says so); Q applies it to its current scene membership.
    public func setPadSceneActivity(_ layerID: UUID, active: Bool) { enqueue(.padSceneActivity(layerID, active)) }
    /// A compiled controller layout (or nil). Unchanged assignments keep sounding.
    public func installController(_ layout: CompiledControllerLayout?) { enqueue(.controllerInstall(layout)) }
    /// MIDI controller source plans in document order; a missing source ends.
    public func installMIDISources(_ layouts: [CompiledMIDIControllerLayout]) { enqueue(.midiInstall(layouts)) }
    /// Pad and MIDI source plans together, without a new scanner plan.
    public func installSources(controller layout: CompiledControllerLayout?, midi: [CompiledMIDIControllerLayout]) {
        enqueue(.sourcesInstall(layout, midi))
    }
    /// Input of one MIDI controller source, in its own order. A session's
    /// begin and end are never refused; bytes beyond the backlog are, and ONE
    /// source-local overload release follows.
    public func midiSource(_ id: PlayingSourceID, _ event: MIDISourceEvent) { enqueue(.midiSource(id, event)) }

    private func enqueue(_ command: Command) {
        ingressLock.lock()
        switch command {
        case .play(.sessionBegan(let id)): ingressSessionID = id
        case .play(.sessionEnded(let id, _)):
            if ingressSessionID == id { ingressSessionID = nil }
        case .terminate: ingressSessionID = nil
        default: break
        }
        // Controller reports keep their order and every edge. A backlog beyond
        // the limit is not thinned (that could drop a musical entry or exit):
        // further reports are refused and ONE source-local overload release
        // follows, like the scanner's backlog. Held elements then stay silent
        // until released; Panic and Disconnect are never queued behind more.
        switch command {
        case .controller(.state), .controllerSimulation:
            let device: Bool
            if case .controller = command { device = true } else { device = false }
            if controllerOverloaded {
                overflows &+= 1
                if device { timings.recordRefusedControllerReport() }
                ingressLock.unlock(); return
            }
            if queuedControllerReports >= Self.controllerBacklogLimit {
                controllerOverloaded = true; overflows &+= 1
                if device { timings.recordRefusedControllerReport() }
                commands.append(.controllerBacklog)
                startDrainLocked()
                ingressLock.unlock()
                return
            }
            queuedControllerReports += 1
        case .midiSource(let id, .bytes(let session, _, _)):
            let key = MIDIIngress(source: id, session: session)
            if midiOverloaded.contains(key) { overflows &+= 1; ingressLock.unlock(); return }
            if queuedMIDIPackets[key, default: 0] >= Self.midiBacklogLimit {
                midiOverloaded.insert(key); overflows &+= 1
                commands.append(.midiBacklog(id, session: session))
                startDrainLocked()
                ingressLock.unlock()
                return
            }
            queuedMIDIPackets[key, default: 0] += 1
        default: break
        }
        commands.append(command)
        startDrainLocked()
        ingressLock.unlock()
    }
    private func startDrainLocked() {
        guard !draining else { return }
        draining = true
        q.async { self.drainOne() }
    }
    private func drainOne() {
        ingressLock.lock()
        let command = commandHead < commands.count ? commands[commandHead] : nil
        if let command {
            // A consumed attach must release its captured boundary NOW, not
            // retain an AU behind queued commands after retire has acknowledged.
            commands[commandHead] = nil
            commandHead += 1
            if commandHead == commands.count {
                commands.removeAll(keepingCapacity: true)
                commandHead = 0
            } else if commandHead >= 1_024 && commandHead >= commands.count / 2 {
                commands.removeFirst(commandHead)
                commandHead = 0
            }
            if case .frame = command { queuedProfiles -= 1 }
            switch command {
            case .controller(.state), .controllerSimulation: queuedControllerReports -= 1
            case .controllerBacklog: controllerOverloaded = false
            case .midiSource(let id, .bytes(let session, _, _)):
                let key = MIDIIngress(source: id, session: session)
                queuedMIDIPackets[key, default: 1] -= 1
                if queuedMIDIPackets[key] == 0 { queuedMIDIPackets[key] = nil }
            case .midiBacklog(let id, let session): midiOverloaded.remove(MIDIIngress(source: id, session: session))
            default: break
            }
            ingressLock.unlock()
            process(command)
        } else {
            if backlogStatus == .overloaded { backlogStatus = .recovered; mailbox.notifyEvidenceChanged() }
            draining = false
            ingressLock.unlock()
            return
        }
        // One item per dispatch lets the deadline callback enter in order.
        q.async { self.drainOne() }
    }
    private func process(_ command: Command) {
        switch command {
        case .beginPlan(let owner, let source, let ready):
            guard source.revision == state.instrument?.revision, sourceIsActive(source) else { ready(nil); return }
            planSources[owner] = source
            let token = router.beginNotePlan(owner: owner, now: noteClock.now)
            ready(token)
            scheduleNoteDeadline()
        case .plan(let note, let completion):
            completion(router.plan(note, now: noteClock.now))
            scheduleNoteDeadline()
            publish()
        case .cancelPlans(let owner):
            if let owner { planSources.removeValue(forKey: owner) } else { planSources.removeAll(keepingCapacity: true) }
            router.cancelNotePlans(owner: owner, now: noteClock.now)
            scheduleNoteDeadline()
            publish()
        case .noteDeadline(let generation):
            guard generation == noteTimerGeneration else { return }
            noteTimer?.cancel(); noteTimer = nil
            router.advanceNotePlans(now: noteClock.now)
            scheduleNoteDeadline()
            publish()
        case .frame(let frame):
            if !sleeping, state.sessionID == frame.sessionID {
                let began = clock.now
                if began - frame.time > Self.latencyBudgetSeconds {
                    ingressLock.lock()
                    overflows &+= 1; discarded &+= 1
                    beginBacklogLocked(session: frame.sessionID, enqueueRelease: false)
                    ingressLock.unlock()
                    apply(.stop, scannerOnly: true) // RELEASE: backlog-age
                    return
                }
                let count = state.processedProfileCount
                let ended = apply(.frame(frame))
                if state.processedProfileCount > count {
                    timings.record(.init(requestedAt: frame.time, completedAt: ended,
                        queueMilliseconds: max(0, began - frame.time) * 1_000,
                        totalMilliseconds: max(0, ended - frame.time) * 1_000))
                }
            }
            else {
                ingressLock.lock(); discarded &+= 1; ingressLock.unlock()
                apply(.portsChanged)
            }
        case .tempoChanged:
            updateArpeggios()
            planPulse(keepingLate: true)
        case .timelineChanged:
            resetPulse(); publish()
        case let .pulseBeat(epoch, token):
            firePulse(epoch: epoch, token: token)
        case let .pulseEnd(epoch, beat):
            guard epoch == pulseEpoch, pulseActive?.beat == beat else { return }
            pulseActive = nil; pulseEndTimer = nil
            publish()
        case .arpeggioDeadline(let generation):
            guard generation == arpeggioGeneration else { return }
            updateArpeggios()
        case .monitorVisible(let visible):
            router.setMonitorVisible(visible)
            publish()
        case .panic(let requested):
            let began = clock.now
            let ended = apply(.panic)
            timings.record(.init(requestedAt: requested, completedAt: ended,
                queueMilliseconds: max(0, began - requested) * 1_000,
                totalMilliseconds: max(0, ended - requested) * 1_000), panic: true)
        case .play(let input):
            if case .sleep = input { sleeping = true }
            if case .wake = input { sleeping = false }
            apply(input)
        case .attach(let port):
            var port = port; port.terminationJournal = releaseJournal
            router.attach(port)
            apply(.portsChanged)
        case .retire(let id, let ack):
            let receipt = router.retire(id, now: noteClock.now)
            if let strip = receipt?.destination.stripID { cancelArpeggios(stripID: strip) }
            apply(.portsChanged, retiredPort: receipt)
            DispatchQueue.main.async(execute: ack) // RETIRE: ack-after-off
        case .terminate(let ack):
            terminated = true
            apply(.terminate)
            DispatchQueue.main.async(execute: ack)
        case .barrier(let ack): DispatchQueue.main.async(execute: ack)
        case .perform(let work): work()
        case .deadline(let generation):
            guard generation == timerGeneration else { return }
            timer?.cancel()
            timer = nil
            scheduledDeadline = nil
            let now = clock.now
            routeController(sources.advance(to: now))
            apply(.timeAdvanced(now))
        case .backlog(let session):
            // An obsolete session cannot release a newer session. Overflow
            // deliberately releases Hold/Toggle too; ordinary input loss does not.
            guard state.sessionID == session else { return }
            apply(.stop, scannerOnly: true) // RELEASE: backlog
        case .controller(let event):
            guard !sleeping || !Self.isMusicalReport(event) else { return }
            let began = clock.now
            // Only a report the pad engine takes (its session, a newer sequence)
            // may free a locked trigger; an old or foreign one never (Codex R2 A).
            var accepted = false
            if case let .state(id, sequence, _, _) = event { accepted = id == sources.pad.session && sequence > sources.pad.lastSequence }
            applyController(sources.apply(event))
            if case let .state(_, _, _, reported) = event, accepted, !triggerLocks.isEmpty {
                // Only a report after the lock can free a trigger: the finger let go.
                triggerLocks = triggerLocks.filter { (reported.values[$0] ?? 0) > Self.triggerReleased }
                publish()
            }
            if case let .state(session, _, received, _) = event {
                timings.recordControllerReport(session: session, received: received, began: began, completed: clock.now)
            }
        case let .controllerSimulation(simulated, time):
            guard !sleeping else { return }
            applyController(sources.simulate(simulated, at: time))
        case .controllerInstall(let layout):
            applyController(sources.installPad(layout, at: clock.now))
        case let .padSceneActivity(id, active):
            applyController(sources.setPadSceneActivity(id, active: active, at: clock.now))
        case .controllerBacklog:
            applyController(sources.overloadPad())
        case .midiInstall(let layouts):
            applyController(sources.installMIDI(layouts, at: clock.now))
        case let .sourcesInstall(layout, midi):
            applyController(sources.install(pad: layout, midi: midi, at: clock.now))
        case let .midiSource(id, event):
            // Asleep, MIDI plays nothing; its session still begins and ends.
            if case .bytes = event, sleeping { return }
            applyController(sources.midi(id, event))
        case let .midiBacklog(id, session):
            applyController(sources.overloadMIDI(id, session: session))
        case let .installSources(instrument, layout, midi, resetsPadScene):
            // One command: the sources' old ownership is released (at their old
            // targets) BEFORE the new scanner plan applies, and the new source
            // plans are the ones compiled against it. No report of any source
            // can run between them.
            // A new preset session starts from its document's mute state.
            if resetsPadScene || state.instrument?.revision.session != instrument.revision.session { sources.resetPadScene() }
            apply(.install(instrument), leading: sources.install(pad: layout, midi: midi, at: clock.now))
        }
    }
    /// `scannerOnly`: a scanner-local stop (input backlog) leaves the controller source alone.
    @discardableResult private func apply(_ input: PlayInput, retiredPort: OutputPortDisplay? = nil, scannerOnly: Bool = false,
                                          leading: [MusicEvent] = []) -> Double {
        // Every source ends on Panic, a user stop, sleep and quit, and with a new
        // preset session. Scanner input loss and backlog release the scanner only.
        // `leading`: the pad's releases of an ownership change, routed before
        // anything of the new scanner plan.
        var controllerEvents: [MusicEvent] = leading
        switch input {
        case .panic: controllerEvents += sources.panic(); advanceTapEpoch(); blockPulse(); triggerLocks = [.l2, .r2]
        case .stop where !scannerOnly, .sleep, .terminate:
            controllerEvents += sources.stop(); advanceTapEpoch()
            if case .stop = input { blockPulse(); triggerLocks = [.l2, .r2] }
        case .install(let replacement) where state.instrument != nil && state.instrument?.revision.session != replacement.revision.session:
            controllerEvents += sources.stop(); advanceTapEpoch()
            sources.resetPadScene()
            resetPulse() // a new preset ends the old pulse, also with the same setting (Codex G3b F)
            controllerEvents += sources.setAuditionTarget(replacement.reservedStrips.sorted { $0.uuidString < $1.uuidString }.first)
        // R4b: the audition keyboard plays the strip the installed plan reserves;
        // a changed reservation ends its notes at the old target first.
        case .install(let replacement):
            controllerEvents += sources.setAuditionTarget(replacement.reservedStrips.sorted { $0.uuidString < $1.uuidString }.first)
        // An Audio Unit release reaches every source's ledger; MIDI notes stay.
        case .releaseAudioChannel(let id): controllerEvents += sources.releaseAudio(stripID: id)
        case .audioConfigurationChanged: controllerEvents += sources.releaseAudio(stripID: nil)
        default: break
        }
        // Arpeggios belong to the source that owns their strip's notes.
        let padStrips = sources.ownedNoteStrips
        let spared = scannerOnly || Self.isScannerLocal(input) ? controllerControlChannels : []
        switch input {
        case .stop where scannerOnly:
            cancelArpeggios(sparing: padStrips); cancelAllNotePlans()
        case .panic, .stop, .sleep, .wake, .terminate:
            cancelArpeggios(); cancelAllNotePlans()
        case .install(let replacement):
            if replacement.revision != state.instrument?.revision {
                if state.instrument?.revision.session != replacement.revision.session { cancelArpeggios() }
                else {
                    for old in state.instrument?.channels ?? [] {
                        let new = replacement.channels.first { $0.id == old.id }
                        if new?.midiEffects != old.midiEffects || new?.instrument?.identity != old.instrument?.identity || new == nil {
                            cancelArpeggios(stripID: old.id)
                        }
                    }
                }
                cancelAllNotePlans()
            }
            // R4: a strip that changes hands between the audition keyboard and
            // the other sources ends its arpeggio and its note plans; no other strip.
            if let old = state.instrument, old.revision.session == replacement.revision.session {
                for strip in old.reservedStrips.symmetricDifference(replacement.reservedStrips) {
                    cancelArpeggios(stripID: strip); cancelAudioNotePlans(stripID: strip)
                }
            }
        case .audioConfigurationChanged:
            cancelArpeggios(); cancelAudioNotePlans()
        case .releaseAudioChannel(let id):
            cancelArpeggios(stripID: id)
            cancelAudioNotePlans(stripID: id)
        case .sessionEnded(let id, .userRequested):
            if state.sessionID == nil || state.sessionID == id { cancelArpeggios(sparing: padStrips); cancelAllNotePlans() }
        default: break
        }
        switch input {
        case .stop, .panic, .sleep, .wake, .terminate, .sessionEnded(_, .userRequested): router.resetPrograms()
        case .install(let replacement), .detectionChanged(let replacement):
            let layerTargetChanged = replacement.layers.contains { layer in
                guard let previous = state.instrument?.layers.first(where: { $0.id == layer.id }) else { return false }
                return previous.midiTarget != layer.midiTarget
            }
            if state.instrument?.revision.session != replacement.revision.session || state.instrument?.midiTarget != replacement.midiTarget ||
                layerTargetChanged { cancelAllNotePlans(); router.resetPrograms() }
        default: break
        }
        switch input {
        case .stop, .sleep, .wake, .terminate, .inputLost, .sessionEnded, .sessionBegan:
            router.releaseControllers(sparing: spared)
        case .releaseAudioChannel(let id):
            router.releaseControllers(destination: .audioUnit(stripID: id))
        case .install(let replacement), .detectionChanged(let replacement):
            if let old = state.instrument {
                if old.revision.session != replacement.revision.session { router.releaseControllers() }
                else {
                    if old.midiTarget != replacement.midiTarget { router.releaseControllers(destination: .midi) }
                    for layer in old.layers {
                        let next = replacement.layers.first { $0.id == layer.id }
                        guard layer.routings.map(\.target) != next?.routings.map(\.target) || layer.midiTarget != next?.midiTarget else { continue }
                        let midiDestination: SpatialOutputDestination = layer.midiTarget.flatMap {
                            $0.uniqueID == (old.midiTarget?.uniqueID ?? 0) ? nil : .midiEndpoint(uniqueID: $0.uniqueID)
                        } ?? .midi
                        for routing in layer.routings {
                            guard let channel = routing.target.midiChannel else { continue }
                            let destination = routing.target.stripID.map { SpatialOutputDestination.audioUnit(stripID: $0) } ?? midiDestination
                            router.releaseControllers(destination: destination, channel: channel, sparing: controllerControlChannels)
                        }
                    }
                    for strip in old.channels where replacement.channels.first(where: { $0.id == strip.id })?.instrument?.identity != strip.instrument?.identity || !replacement.channels.contains(where: { $0.id == strip.id }) {
                        router.releaseControllers(destination: .audioUnit(stripID: strip.id))
                    }
                    // R4: the standard controls of a strip changing hands (CC64,
                    // CC1, pressure, bend) return to rest there only, before the
                    // new owner's first note (Codex R4a C).
                    for strip in old.reservedStrips.symmetricDifference(replacement.reservedStrips) {
                        router.neutralizeStandardControls(destination: .audioUnit(stripID: strip))
                    }
                }
            }
        default: break
        }
        let oldCount = state.processedProfileCount
        let previousScene = state.sceneSnapshot
        let hadProfile = state.displayProfile != nil
        let next = PlayEngine.step(state, input)
        state = next.0
        if hadProfile && state.displayProfile == nil { router.releaseControllers(sparing: controllerControlChannels) }
        if previousScene?.generation != state.sceneSnapshot?.generation { cancelArpeggios(sparing: padStrips) }
        if previousScene != state.sceneSnapshot { cancelAllNotePlans() }
        switch input {
        case .install, .detectionChanged:
            let live = Set(state.instrument?.channels.map(\.id) ?? [])
            inhibitedArpeggios.formIntersection(live); failedArpeggios.formIntersection(live)
            inhibitedInputs = inhibitedInputs.filter { live.contains($0.key) }
        default: break
        }
        // A scene switch on Q (Q/dwell, scene button of any source, UI) takes
        // the pad along in the same step: its releases go before any new
        // note. A scene without a pad part leaves the pad as it is.
        // Only a real recall (`activateScene`'s `.sceneChanged`), never an
        // install that merely advances the scene generation.
        for case let .sceneChanged(id?) in next.1 {
            guard let stored = state.instrument?.scenes.first(where: { $0.id == id }) else { continue }
            controllerEvents += sources.selectPadScene(stored.activeControllerLayerIDs, at: clock.now)
        }
        for (owner, source) in planSources where !sourceIsActive(source) {
            router.cancelNotePlans(owner: owner, now: noteClock.now)
            planSources.removeValue(forKey: owner)
        }
        if let scene = state.sceneSnapshot, scene != previousScene {
            let callback = onSceneChanged
            DispatchQueue.main.async { callback?(scene) }
        }
        if case .audioConfigurationChanged = input {
            router.panic(audioOnly: true, releasing: next.1 + controllerEvents, now: noteClock.now)
        } else if case .panic = input {
            // Pure engine events describe document ownership. Physical PANIC
            // is sent once per actual binding by its sole port owner.
            // Finish each preceding healthy port (Offs + all 16 channels)
            // before a later misbehaving boundary can block the queue.
            router.panic(releasing: next.1 + controllerEvents, now: noteClock.now)
        } else {
            router.route((controllerEvents + next.1).filter { !isArpeggiatedNote($0) }, sounding: allSoundingEvents.filter { !isArpeggiatedNote($0) },
                         allowOn: state.processedProfileCount != oldCount, now: noteClock.now)
        }
        updateArpeggios()
        let routedAt = clock.now
        scheduleNextDeadline()
        scheduleNoteDeadline()
        publish(retiredPort: retiredPort)
        return routedAt
    }
    /// Every source's sounding notes: the router reconciles every port against
    /// the whole set, so one source never turns another's notes off.
    private var allSoundingEvents: [MusicEvent] { state.soundingEvents + sources.soundingEvents }
    private var controllerControlChannels: Set<OutputChannelKey> {
        Set(sources.ownedControlChannels.map { OutputChannelKey(destination: $0.destination, channel: $0.channel) })
    }
    private static func isScannerLocal(_ input: PlayInput) -> Bool {
        switch input {
        case .inputLost, .sessionEnded, .sessionBegan, .frame, .timeAdvanced, .detectionChanged, .roomContour, .audition: return true
        default: return false
        }
    }
    private static func isMusicalReport(_ event: ControllerInputEvent) -> Bool {
        if case .state = event { return true }
        return false
    }
    /// A controller report is measured input: its note-ons are allowed.
    private func routeController(_ events: [MusicEvent]) {
        guard !events.isEmpty else { return }
        router.route(events.filter { !isArpeggiatedNote($0) }, sounding: allSoundingEvents.filter { !isArpeggiatedNote($0) },
                     allowOn: true, now: noteClock.now)
    }
    private func applyController(_ events: [MusicEvent]) {
        routeController(events)
        // A scene button's press switches on this queue, after its own releases.
        for action in sources.takeSceneRequests() { apply(.sceneAction(action)) }
        let taps = sources.takeTapRequests()
        if !taps.isEmpty, let session = state.instrument?.revision.session {
            ingressLock.lock(); let tap = tapCallback, epoch = tapEpoch; ingressLock.unlock()
            for time in taps { tap?(TempoTapRequest(time: time, session: session, epoch: epoch)) }
        }
        updateArpeggios()
        scheduleNextDeadline()
        publish()
    }
    private func isArpeggiatedNote(_ event: MusicEvent) -> Bool {
        let destination: SpatialOutputDestination
        switch event {
        case .noteOn(let d, _, _), .noteOff(let d, _, _): destination = d
        default: return false
        }
        guard let id = destination.stripID else { return false }
        return state.instrument?.channels.first { $0.id == id }?.midiEffects.contains { !$0.bypassed && $0.kind == .arpeggiator } == true
    }
    /// `sparing`: strips whose notes another source owns keep their arpeggio.
    private func cancelArpeggios(sparing spared: Set<UUID>) {
        guard !spared.isEmpty else { cancelArpeggios(); return }
        for id in Set(arpeggios.keys).subtracting(spared) { cancelArpeggios(stripID: id) }
        for strip in state.instrument?.channels ?? [] where arpeggios[strip.id] == nil && !spared.contains(strip.id) {
            router.invalidateSampleNotes(stripID: strip.id)
        }
    }
    private func cancelArpeggios(stripID: UUID? = nil) {
        router.invalidateSampleNotes(stripID: stripID)
        if let stripID {
            if let producer = arpeggios[stripID] { inhibitedArpeggios.insert(stripID); inhibitedInputs[stripID] = producer.inputs }
            arpeggios.removeValue(forKey: stripID); failedArpeggios.remove(stripID)
        } else {
            for (id, producer) in arpeggios { inhibitedInputs[id] = producer.inputs }
            inhibitedArpeggios.formUnion(arpeggios.keys)
            arpeggios.removeAll(keepingCapacity: true)
            failedArpeggios.removeAll(keepingCapacity: true)
        }
        arpeggioTimer?.cancel(); arpeggioTimer = nil
        arpeggioGeneration &+= 1
    }
    private func updateArpeggios() {
        arpeggioTimer?.cancel(); arpeggioTimer = nil; arpeggioGeneration &+= 1
        let now = noteClock.now
        let snapshot = hostClock.snapshot
        let tempo = max(1, now < snapshot.seconds ? snapshot.previousTempo : snapshot.tempo)
        // The arp keeps the last tempo when external transport stops.
        let beat = snapshot.beat + (now - snapshot.seconds) * tempo / 60
        var nextWake: Double?
        for strip in state.instrument?.channels ?? [] {
            let active = strip.midiEffects.filter { !$0.bypassed }
            guard let stage = active.firstIndex(where: { $0.kind == .arpeggiator }) else { continue }
            guard router.hasSampleBoundary(stripID: strip.id) else { continue }
            // Scanner and pad never control one strip together (exclusive controls).
            let scanned = state.arpeggiatorModulation.applying(to: active[stage].arpeggiator, stripID: strip.id, slotID: active[stage].id)
            let effect = ArpeggiatorModulationState.applying(sources.arpeggiatorValues, to: scanned, stripID: strip.id, slotID: active[stage].id)
            let inputs: [ArpeggioProducer.Input] = allSoundingEvents.compactMap {
                guard case let .noteOn(.audioUnit(id), channel, note) = $0, id == strip.id else { return nil }
                return .init(channel: channel, note: note)
            }
            var producer = arpeggios[strip.id] ?? .init()
            producer.retime(tempo: tempo, changedAt: snapshot.seconds)
            producer.modulateRate(effect.rate, tempo: tempo, notBefore: now)
            let wasActive = !producer.inputs.isEmpty
            producer.update(inputs, at: now, effect: effect, beat: beat, tempo: tempo)
            if inputs.isEmpty {
                if wasActive { router.invalidateSampleNotes(stripID: strip.id) }
                arpeggios.removeValue(forKey: strip.id)
                failedArpeggios.remove(strip.id)
                inhibitedArpeggios.remove(strip.id)
                inhibitedInputs.removeValue(forKey: strip.id)
                continue
            }
            if let blocked = inhibitedInputs[strip.id],
               blocked.count != inputs.count || !blocked.allSatisfy({ inputs.contains($0) }) {
                inhibitedArpeggios.remove(strip.id); inhibitedInputs.removeValue(forKey: strip.id)
            }
            if failedArpeggios.contains(strip.id) || inhibitedArpeggios.contains(strip.id) { continue }
            if snapshot.seconds > now && snapshot.tempo != snapshot.previousTempo {
                nextWake = min(nextWake ?? .infinity, snapshot.seconds)
            }
            var failed = false
            var overflow = false
            // Capacity is checked by the C producer. This bound also prevents
            // an overdue cursor from monopolizing Q after a long suspension.
            for _ in 0..<256 {
                guard let deadline = producer.next, deadline <= now + 0.05 else { break }
                var candidate = producer
                guard let (input, on, off, immediate) = candidate.step(effect: effect, tempo: tempo) else { break }
                var pitches = [Int(input.note.number)]
                for slot in active.dropFirst(stage + 1) where slot.kind == .chord {
                    pitches = Array(Set(pitches.flatMap { slot.chord.notes(for: $0) })).sorted()
                }
                for pitch in pitches {
                    let result = router.enqueueSampleNote(stripID: strip.id, bytes: [0x90 | input.channel, UInt8(pitch), input.note.velocity], deadline: on, immediate: immediate)
                    if result != .sent { failed = true; overflow = result == .faulted; break }
                }
                if !failed {
                    for pitch in pitches {
                        let result = router.enqueueSampleNote(stripID: strip.id, bytes: [0x80 | input.channel, UInt8(pitch), 0], deadline: off, immediate: false)
                        if result != .sent { failed = true; overflow = result == .faulted; break }
                    }
                }
                if failed { router.invalidateSampleNotes(stripID: strip.id); break }
                producer = candidate
            }
            if failed {
                arpeggios.removeValue(forKey: strip.id)
                if overflow { failedArpeggios.insert(strip.id) }
                else { nextWake = min(nextWake ?? .infinity, now + 0.005) }
            } else {
                arpeggios[strip.id] = producer
                if let deadline = producer.next { nextWake = min(nextWake ?? .infinity, max(now + 0.005, deadline - 0.05)) }
            }
        }
        guard let deadline = nextWake else { return }
        let generation = arpeggioGeneration
        let action: @Sendable () -> Void = { [weak self] in self?.process(.arpeggioDeadline(generation)) }
        if let bounded = noteClock as? NotePlanningClock {
            arpeggioTimer = bounded.trySchedule(at: deadline, on: q, action)
            if arpeggioTimer == nil { cancelArpeggios() }
        } else {
            arpeggioTimer = noteClock.schedule(at: deadline, on: q, action)
        }
    }
    private func cancelAllNotePlans() {
        router.cancelNotePlans(now: noteClock.now)
        planSources.removeAll(keepingCapacity: true)
    }
    private func cancelAudioNotePlans(stripID: UUID? = nil) {
        for owner in router.cancelAudioNotePlans(stripID: stripID, now: noteClock.now) {
            planSources.removeValue(forKey: owner)
        }
    }
    private func sourceIsActive(_ source: CompiledActiveCell) -> Bool {
        if state.selection.activeHandles[source.layerID]?.cell == source.cell,
           state.soundingNoteOwners.contains(where: { $0.layerID == source.layerID && !$0.latched }) { return true }
        return state.heldCells.contains { $0.layerID == source.layerID && $0.cell == source.cell }
    }
    private func scheduleNoteDeadline() {
        noteTimer?.cancel(); noteTimer = nil
        noteTimerGeneration &+= 1
        guard let deadline = router.nextPlannedDeadline else { return }
        let generation = noteTimerGeneration
        let action: @Sendable () -> Void = { [weak self] in
            self?.process(.noteDeadline(generation))
        }
        if let bounded = noteClock as? NotePlanningClock {
            noteTimer = bounded.trySchedule(at: deadline, on: q, action)
            if noteTimer == nil { cancelAllNotePlans() }
        } else {
            noteTimer = noteClock.schedule(at: deadline, on: q, action)
        }
    }
    private func scheduleNextDeadline() {
        let next = [state.nextDeadline, sources.nextDeadline].compactMap { $0 }.min()
        guard next != scheduledDeadline else { return }
        timer?.cancel()
        timer = nil
        scheduledDeadline = next
        timerGeneration &+= 1
        guard let deadline = scheduledDeadline else { return }
        let generation = timerGeneration
        timer = clock.schedule(at: deadline, on: q) { [weak self] in
            self?.enqueue(.deadline(generation))
        }
    }
    // MARK: Beat pulse (BEWEGUNG G3b)

    /// The pulse setting while it may pulse at all: a connected pad, awake, not
    /// locked out by Panic or a user stop since the last real transport start.
    private var pulseSetting: ControllerBeatPulse? {
        guard !sleeping, !terminated, sources.pad.session != nil,
              let setting = sources.pad.layout?.layout.beatPulse, setting.isValid else { return nil }
        if let blocked = pulseBlockedStart {
            guard blocked != hostClock.startCount else { return nil }
            pulseBlockedStart = nil
        }
        return setting
    }
    private func blockPulse() {
        pulseBlockedStart = hostClock.startCount
        resetPulse()
    }
    /// Voids the running plan, its pulse and every queued timer, then plans afresh.
    private func resetPulse() {
        pulseEpoch &+= 1
        pulseTimer?.cancel(); pulseTimer = nil; pulsePending = nil
        pulseEndTimer?.cancel(); pulseEndTimer = nil
        pulseActive = nil; pulseLastBeat = nil; pulseSawMoving = false
        planPulse()
    }
    /// Plans the next beat in the current epoch (a tempo change keeps the pulse
    /// that runs and the beats already played). `keepingLate`: a re-plan beside
    /// a due timer keeps a beat whose pulse still has time left (Codex G3b D).
    private func planPulse(keepingLate: Bool = false) {
        guard let setting = pulseSetting else {
            pulseTimer?.cancel(); pulseTimer = nil; pulsePending = nil; pulseToken &+= 1
            return
        }
        let (snapshot, timeline) = hostClock.timelineSnapshot, now = clock.now
        var beat = BeatPulseSchedule.next(snapshot, pulse: setting, notBefore: now, after: pulseLastBeat, continuing: pulseSawMoving)
        // Only the beat already pending on this timeline keeps its late rest;
        // no earlier beat that was never due comes back (Codex G3b D).
        if keepingLate, let pending = pulsePending, pulseTimer != nil, pulsePendingTimeline == timeline,
           let rescued = BeatPulseSchedule.next(snapshot, pulse: setting, notBefore: now - BeatPulseSchedule.duration + BeatPulseSchedule.minimumRest,
                                                after: pending.index - 1, continuing: pulseSawMoving),
           rescued.index == pending.index { beat = rescued }
        if snapshot.moving != 0 && now >= snapshot.seconds { pulseSawMoving = true }
        // An ordinary tempo wake that leaves the next beat where it is changes nothing.
        if let beat, let pending = pulsePending, pulseTimer != nil, pending.index == beat.index, pulsePendingTimeline == timeline,
           abs(pending.deadline - beat.deadline) < 0.001, pending.strength == beat.strength { return }
        pulseTimer?.cancel(); pulseTimer = nil; pulseToken &+= 1
        pulsePending = beat; pulsePendingTimeline = timeline
        guard let beat else { return }
        let epoch = pulseEpoch, token = pulseToken
        pulseTimer = clock.schedule(at: beat.deadline, on: q) { [weak self] in self?.process(.pulseBeat(epoch: epoch, token: token)) }
    }
    private func firePulse(epoch: UInt64, token: UInt64) {
        guard epoch == pulseEpoch, token == pulseToken, let beat = pulsePending else { return }
        pulseTimer = nil; pulsePending = nil
        // A jump, stop or restart published before its wake reached Q: the old
        // phase never pulses (the wake re-plans).
        let (snapshot, timeline) = hostClock.timelineSnapshot
        guard let setting = pulseSetting, snapshot.moving != 0, timeline == pulsePendingTimeline else { return }
        let now = clock.now, end = beat.deadline + BeatPulseSchedule.duration
        pulseLastBeat = beat.index
        // Late on Q: only the rest of the 60 ms, and none when too little is left.
        if end - now >= BeatPulseSchedule.minimumRest {
            pulseActive = (beat.index, end, beat.strength, setting.light)
            pulseEndTimer?.cancel()
            let index = beat.index
            pulseEndTimer = clock.schedule(at: end, on: q) { [weak self] in self?.process(.pulseEnd(epoch: epoch, beat: index)) }
        }
        planPulse()
        publish()
    }
    /// A changed pad session, pulse setting or wakefulness starts the pulse afresh.
    private func refreshPulseKey() {
        let key = PulseKey(session: sources.pad.session, setting: sources.pad.layout?.layout.beatPulse, awake: !sleeping && !terminated)
        guard key != pulseKey else { return }
        pulseKey = key
        resetPulse()
    }

    private func publish(retiredPort: OutputPortDisplay? = nil) {
        refreshPulseKey()
        ingressLock.lock()
        processed = state.processedProfileCount
        let dropped = discarded
        let overflowCount = overflows
        let light = lightCallback
        let motionDemand = motionDemandCallback
        let haptic = hapticCallback
        let flash = flashCallback
        let triggers = triggerCallback
        ingressLock.unlock()
        let color = sources.pad.playingColor
        if let light, publishedLight != .some(color) {
            publishedLight = .some(color)
            light(color)
        }
        // Sleep and quit end the demand (a wake starts afresh from the pad as held);
        // a user stop releases the tilt like a stick and the next sample plays on.
        let demand = sleeping || terminated ? ControllerMotionDemand.none : sources.pad.motionDemand
        if let motionDemand, publishedMotionDemand != demand {
            publishedMotionDemand = demand
            motionDemand(demand)
        }
        // The motor follows the playing vibration layers; asleep or quit it is still.
        let session = sources.pad.session
        let strength = sleeping || terminated || session == nil ? 0 : (sources.pad.hapticLevel * 100).rounded() / 100
        let request = ControllerHapticRequest(session: strength > 0 ? session : nil, strength: strength)
        if let haptic, publishedHaptic != request {
            publishedHaptic = request
            haptic(request)
        }
        // The beat pulse goes with its end time; the device mixes it over the
        // layer vibration and ends it there by itself (Codex G3b E).
        let pulseRequest: ControllerPulseRequest
        if let pulse = pulseActive, let session {
            pulseRequest = .init(session: session, strength: pulse.strength,
                                 color: pulse.light ? BeatPulseSchedule.flash(over: color) : nil, until: pulse.until)
        } else {
            pulseRequest = .ended
        }
        if let flash, publishedFlash != pulseRequest {
            publishedFlash = pulseRequest
            flash(pulseRequest)
        }
        let triggerRequest: ControllerTriggerRequest
        if sleeping || terminated || session == nil {
            triggerRequest = .off
        } else {
            func feel(_ element: ControllerElement) -> ControllerTriggerFeel {
                triggerLocks.contains(element) ? .off : ControllerTriggerFeel.of(element, in: sources.pad.layout)
            }
            triggerRequest = .init(session: session, l2: feel(.l2), r2: feel(.r2))
        }
        if let triggers, publishedTriggers != triggerRequest {
            publishedTriggers = triggerRequest
            triggers(triggerRequest)
        }
        let monitor = router.monitorSnapshots
        mailbox.write(.init(arpeggiatorModulation: state.arpeggiatorModulation, profile: state.displayProfile, contour: state.roomContour, selection: state.selection,
                            revision: state.instrument?.revision, scene: state.sceneSnapshot, sessionID: state.sessionID,
                            processedProfiles: state.processedProfileCount,
                            discardedProfiles: dropped, overflowProfiles: overflowCount, soundingNoteOwners: state.soundingNoteOwners, outputMonitor: monitor, heldCells: state.heldCells, ports: router.display, retiredPort: retiredPort,
                            partitionOwners: state.instrument?.partitionOwner ?? [:], controller: sources.pad.display))
    }
}

public enum ProfileSourceEvent: Sendable {
    case began(UUID), frame(ProfileFrame), ended(UUID, reason: InputSessionEndReason = .userRequested)
}
/// P5's InputOwner supplies this boundary. Binding neither opens a device nor
/// waits for Runtime. The source owns its subscription/lifetime, not Runtime.
/// A physical session gets a fresh UUID; identifiers are never reused for
/// a later connection. Profile times share RuntimeClock's monotonic epoch.
public protocol RuntimeProfileSource {
    func bind(_ receive: @escaping @Sendable (ProfileSourceEvent) -> Void)
}
public struct PerformanceComposition: Sendable {
    public let runtime: PerformanceRuntime
    public let mailbox: DisplayFrameMailbox
}
/// The same construction path is used by tests and by the future P5 root.
public enum PerformanceRuntimeFactory {
    public static func make(clock: any RuntimeClock = MonotonicRuntimeClock(),
                            ports: [OutputPort] = [], hostClock: HostMusicalClock = HostMusicalClock(),
                            source: (any RuntimeProfileSource)? = nil) -> PerformanceComposition {
        let mailbox = DisplayFrameMailbox()
        let runtime = PerformanceRuntime(clock: clock, mailbox: mailbox, hostClock: hostClock)
        for port in ports { runtime.attach(port) }
        source?.bind { [weak runtime] event in
            switch event {
            case .began(let id): runtime?.sessionBegan(id)
            case .frame(let frame): runtime?.frame(frame)
            case .ended(let id, let reason): runtime?.sessionEnded(id, reason: reason)
            }
        }
        return .init(runtime: runtime, mailbox: mailbox)
    }
}

/// The runtime is the one host every sound module binds its ports to.
extension PerformanceRuntime: OutputPortHost {}

/// One tap tempo press of a controller (TAP), handed from Q to Main.
public struct TempoTapRequest: Equatable, Sendable {
    /// The input time of the report that carried the press (runtime clock epoch).
    public let time: Double
    /// The preset session the press was played in.
    public let session: UUID
    /// The runtime's tap epoch at acceptance (see `PerformanceRuntime.isCurrent`).
    public let epoch: UInt64
    public init(time: Double, session: UUID, epoch: UInt64) { self.time = time; self.session = session; self.epoch = epoch }
}

/// The pad's vibration as Q wants it (BEWEGUNG G3): `strength` 0…1 for the
/// device session `session` (nil exactly when the strength is 0).
public struct ControllerHapticRequest: Equatable, Sendable {
    public let session: UUID?
    public let strength: Double
    public init(session: UUID?, strength: Double) { self.session = session; self.strength = strength }
}
