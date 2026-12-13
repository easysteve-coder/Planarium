import Foundation
@preconcurrency import GameController
import PlanariumControllerCore
import PlanariumMusicCore

/// The one owner of the game controller device (PS5 DualSense first, any
/// extended gamepad works). Exactly one controller is the source at a time;
/// it is identified by its object, so a second pad or its disconnect never
/// replaces or resets the first. Every report becomes one complete state on
/// one serial queue, in order, without coalescing button edges.
public final class GameControllerSource: @unchecked Sendable {
    public typealias Receive = @Sendable (ControllerInputEvent) -> Void

    private let queue = DispatchQueue(label: "de.planarium.controller-input", qos: .userInteractive)
    private let now: @Sendable () -> Double
    private var receive: Receive?
    // Touched only on `queue`.
    private var current: GCController?
    private var session: UUID?
    private var sequence: UInt64 = 0
    /// Finger contacts of the current controller; fresh on every connection.
    private var contacts = [TouchContact(), TouchContact()]
    private var observers: [NSObjectProtocol] = []
    /// Queue-only: start requests and stops in order; a pending start that a
    /// stop overtook does nothing.
    private var startGeneration: UInt64 = 0
    private var lightColor: SpatialLayerColor?
    /// The beat pulse over the layer vibration and colour (G3b), queue-only.
    private var pulse = ControllerPulseState()
    /// The layer vibration last applied (beneath the pulse), queue-only.
    private var baseStrength: Double = 0
    /// The pad's vibration motor (BEWEGUNG G3), queue-only.
    private lazy var rumble = ControllerRumble(queue: queue)
    /// An explicit stop ends the source; it never picks a replacement pad.
    private var stopping = false
    private var batteryHandler: (@Sendable (ControllerBattery?) -> Void)?
    private var lastBattery: ControllerBattery?
    private var batteryTimer: DispatchSourceTimer?
    /// A running read-only device probe (raw rows), nil otherwise.
    private var probe: ControllerDeviceProbe?
    // Motion (BEWEGUNG G1), queue-only. ONE motion handler serves the probe and
    // the tilt; the sensors run while either needs them and return to their
    // previous state when neither does.
    /// The motion inputs the effective plan plays (from Q via `setMotionDemand`).
    private var motionDemand = ControllerMotionDemand.none
    private var tilt = TiltEstimator()
    /// The tilt carried in every report; nil while not measured.
    private var tiltPosition: ControllerPoint?
    /// `sensorsActive` before this source switched them on; nil = untouched.
    private var sensorsBefore: Bool?
    /// The tilt is measured and played (the one decision, see `MotionPlan`).
    private var tiltLive = false
    private var tiltAvailability: (@Sendable (Bool) -> Void)?
    /// The jolt detector (format 17) and whether it plays; queue-only.
    private var shake = ShakeDetector()
    private var shakeLive = false
    /// The motor runs (layer vibration or beat pulse), and when it last stopped:
    /// the jolt is blocked meanwhile and `feedbackSettle` after (ShakeDetector).
    private var motorRunning = false
    private var motorStoppedAt: Double?
    static let feedbackSettle = 0.2
    /// The adaptive trigger feels last written to the device (R2), queue-only.
    private var appliedTriggers = (l2: ControllerTriggerFeel.off, r2: ControllerTriggerFeel.off)
    /// How often the battery is read while a controller is connected.
    static let batteryInterval: DispatchTimeInterval = .seconds(30)

    /// `now` is the runtime's monotonic clock, so report times share its epoch.
    public init(now: @escaping @Sendable () -> Double) { self.now = now }

    /// Starts listening; already connected controllers are picked up at once.
    /// GameController sets up its device monitor on the main queue: macOS 12
    /// asserts that (crash 18.11.2026 on the iMac, setting the flag on our own
    /// queue). The flag and the first look at connected controllers happen on
    /// Main; everything else stays on the source's queue.
    public func start(_ receive: @escaping Receive) {
        let token = queue.sync { () -> UInt64 in startGeneration += 1; return startGeneration }
        DispatchQueue.main.async { [weak self] in
            GCController.shouldMonitorBackgroundEvents = true
            let connected = GCController.controllers()
            self?.queue.async { [weak self] in self?.listen(receive, connected: connected, token: token) }
        }
    }

    private func listen(_ receive: @escaping Receive, connected: [GCController], token: UInt64) {
        // A stop (or a newer start) since this start request wins.
        guard token == startGeneration else { return }
        self.removeObservers()
        self.stopping = false
        self.receive = receive
        let center = NotificationCenter.default
        self.observers = [
            center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: nil) { [weak self] note in
                guard let controller = note.object as? GCController, let source = self else { return }
                source.queue.async { [weak source] in source?.connect(controller) }
            },
            center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: nil) { [weak self] note in
                guard let controller = note.object as? GCController, let source = self else { return }
                source.queue.async { [weak source] in source?.disconnect(controller) }
            },
        ]
        for controller in connected { self.connect(controller) }
    }

    /// Stops listening and reports the end of a running session.
    public func stop() {
        queue.sync {
            startGeneration += 1
            stopping = true
            removeObservers()
            if let current { disconnect(current) }
            receive = nil
        }
    }

    private func removeObservers() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }

    /// Shows a color on the controller's light bar (the active scene or the
    /// played assignment); nil returns it to white.
    public func setLight(_ color: SpatialLayerColor?) {
        queue.async {
            self.lightColor = color
            self.applyLight()
        }
    }

    /// A beat pulse (Q, only on change): vibration and flash for one device
    /// session until a time on the runtime clock's epoch (uptime). It ends here
    /// by itself; a late or foreign one never starts.
    public func setPulse(session: UUID?, strength: Double, color: SpatialLayerColor?, until: Double) {
        queue.async {
            let before = self.pulse
            let now = Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
            if let rest = self.pulse.apply(session: session, strength: strength, color: color, until: until, current: self.session, now: now) {
                let token = self.pulse.token
                // Held at most for the pulse's rest (≤ 60 ms).
                self.queue.asyncAfter(deadline: .now() + rest) {
                    guard self.pulse.expire(token) else { return }
                    self.applyPulse()
                }
            }
            if self.pulse != before { self.applyPulse() }
        }
    }
    private func applyPulse() {
        applyLight()
        drive(pulse.motor(base: baseStrength))
    }

    /// The one way to the motor; it remembers when it ran for the jolt's block.
    private func drive(_ level: Double) {
        rumble.set(level)
        if level > 0 { motorRunning = true } else if motorRunning { motorRunning = false; motorStoppedAt = now() }
    }

    private func ownFeedback(at time: Double) -> Bool {
        motorRunning || motorStoppedAt.map { time - $0 < Self.feedbackSettle } ?? false
    }

    /// The vibration strength 0…1 from Q (only on change) for one device
    /// session; 0 always stops the motor, a strength above 0 is applied only
    /// to that session's pad, never to one that replaced it.
    public func setHaptic(session: UUID?, strength: Double) {
        queue.async {
            guard ControllerRumble.applies(strength: strength, meantFor: session, current: self.session) else { return }
            self.baseStrength = strength
            self.drive(self.pulse.motor(base: strength))
        }
    }

    /// The adaptive triggers (Q, only on change). A feel is applied only to
    /// that session's pad; off always applies. Only changes reach the device
    /// (its own mode/status report later and are not read back as confirmation).
    public func setTriggers(_ request: ControllerTriggerRequest) {
        queue.async {
            let off = request.l2 == .off && request.r2 == .off
            guard off || (request.session != nil && request.session == self.session) else { return }
            self.applyTriggers(l2: request.l2, r2: request.r2)
        }
    }

    private func applyTriggers(l2: ControllerTriggerFeel, r2: ControllerTriggerFeel) {
        guard let pad = current?.physicalInputProfile as? GCDualSenseGamepad else { appliedTriggers = (.off, .off); return }
        if appliedTriggers.l2 != l2 { Self.write(l2, to: pad.leftTrigger); appliedTriggers.l2 = l2 }
        if appliedTriggers.r2 != r2 { Self.write(r2, to: pad.rightTrigger); appliedTriggers.r2 = r2 }
    }

    /// macOS 11.3 modes only (feedback, weapon, off).
    static func write(_ feel: ControllerTriggerFeel, to trigger: GCDualSenseAdaptiveTrigger) {
        switch feel {
        case .off: trigger.setModeOff()
        case let .resistance(start, strength):
            trigger.setModeFeedbackWithStartPosition(Float(start), resistiveStrength: Float(strength))
        case let .click(start, end, strength):
            trigger.setModeWeaponWithStartPosition(Float(start), endPosition: Float(end), resistiveStrength: Float(strength))
        }
    }

    /// Which motion inputs the effective plan plays (Q, only on change). The
    /// sensors run only while one is played or a probe records.
    public func setMotionDemand(_ needed: ControllerMotionDemand) {
        queue.async {
            guard self.motionDemand != needed else { return }
            self.motionDemand = needed
            self.updateMotion()
        }
    }

    /// Whether the tilt is live (plan plays it, device can, connected), on the
    /// source's queue, only on change: the stage offers "Set tilt rest" then.
    public func observeTiltAvailability(_ handler: @escaping @Sendable (Bool) -> Void) {
        queue.async { self.tiltAvailability = handler; handler(self.tiltLive) }
    }

    /// The pad as it is held now becomes the tilt's rest position. The tilt is
    /// first released (one report without it), so the jump is no new playing;
    /// the next sample starts from 0/0. Without a measured angle nothing changes.
    public func setTiltRest() {
        queue.async {
            guard self.tiltLive, self.tilt.setRest() else { return }
            self.publishTilt(nil)
        }
    }

    /// Device status beside the musical path: the battery of the current
    /// controller, nil without one. Called on the source's queue, only on change.
    public func observeBattery(_ handler: @escaping @Sendable (ControllerBattery?) -> Void) {
        queue.async {
            self.batteryHandler = handler
            self.lastBattery = nil
            self.readBattery()
        }
    }

    private func readBattery() {
        let next = current?.battery.map { battery -> ControllerBattery in
            let charge: ControllerBattery.Charge
            switch battery.batteryState {
            case .charging: charge = .charging
            case .full: charge = .full
            case .discharging: charge = .discharging
            default: charge = .unknown
            }
            return ControllerBattery(level: Double(battery.batteryLevel), charge: charge)
        }
        guard next != lastBattery else { return }
        lastBattery = next
        batteryHandler?(next)
    }

    private func startBatteryTimer() {
        batteryTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.batteryInterval, repeating: Self.batteryInterval, leeway: .seconds(2))
        timer.setEventHandler { [weak self] in self?.readBattery() }
        timer.resume()
        batteryTimer = timer
    }

    // MARK: Device

    private func connect(_ controller: GCController) {
        guard current == nil, controller.extendedGamepad != nil else { return }
        current = controller
        let id = UUID()
        session = id; sequence = 0
        contacts = [TouchContact(), TouchContact()]
        controller.handlerQueue = queue
        receive?(.connected(session: id, name: controller.vendorName ?? "Game controller", family: Self.family(of: controller)))
        controller.extendedGamepad?.valueChangedHandler = { [weak self, weak controller] gamepad, _ in
            // Already on `queue` (handlerQueue): one complete state per report.
            guard let controller else { return }
            self?.report(gamepad, of: controller)
        }
        if let pad = controller.physicalInputProfile as? GCDualSenseGamepad {
            pad.touchpadPrimary.valueChangedHandler = { [weak self, weak controller] _, _, _ in
                guard let controller, let gamepad = controller.extendedGamepad else { return }
                self?.report(gamepad, of: controller)
            }
            pad.touchpadSecondary.valueChangedHandler = { [weak self, weak controller] _, _, _ in
                guard let controller, let gamepad = controller.extendedGamepad else { return }
                self?.report(gamepad, of: controller, origin: "finger2")
            }
        }
        applyLight()
        // A new pad starts without a feel; Q's next request sets it for this session.
        appliedTriggers = (.off, .off)
        if let pad = controller.physicalInputProfile as? GCDualSenseGamepad {
            pad.leftTrigger.setModeOff(); pad.rightTrigger.setModeOff()
        }
        rumble.attach(controller)
        tilt.reset(); tiltPosition = nil; sensorsBefore = nil; shake.reset()
        updateMotion()
        report(controller.extendedGamepad!, of: controller)
        readBattery(); startBatteryTimer()
    }

    private func disconnect(_ controller: GCController) {
        guard controller === current, let id = session else { return }
        controller.extendedGamepad?.valueChangedHandler = nil
        if let pad = controller.physicalInputProfile as? GCDualSenseGamepad {
            pad.touchpadPrimary.valueChangedHandler = nil
            pad.touchpadSecondary.valueChangedHandler = nil
        }
        finishProbe(reason: "controller disconnected")
        controller.motion?.valueChangedHandler = nil
        if let before = sensorsBefore { controller.motion?.sensorsActive = before }
        sensorsBefore = nil; tilt.reset(); tiltPosition = nil; shake.reset()
        rumble.detach()
        pulse.clear(); baseStrength = 0; motorRunning = false; motorStoppedAt = nil
        applyTriggers(l2: .off, r2: .off) // to the old pad, before its reference goes
        current = nil; session = nil
        updateMotion() // no device: the tilt is no longer live
        batteryTimer?.cancel(); batteryTimer = nil
        readBattery()
        receive?(.disconnected(session: id))
        // On hot-unplug a remaining controller may take over; never on stop.
        guard !stopping else { return }
        if let next = GCController.controllers().first(where: { $0 !== controller && $0.extendedGamepad != nil }) { connect(next) }
    }

    /// The one owner of the motion sensors: need = tilt demand OR a probe.
    private func updateMotion() {
        let motion = current?.motion
        let plan = MotionPlan(demand: motionDemand, connected: current != nil, hasMotion: motion != nil,
                              hasRotationRate: motion?.hasRotationRate ?? false, probing: probe != nil)
        if plan.tilt != tiltLive {
            tiltLive = plan.tilt
            tiltAvailability?(plan.tilt)
        }
        if !plan.tilt {
            tilt.reset()
            if tiltPosition != nil { publishTilt(nil) }
        }
        shakeLive = plan.shake
        // Not played (any more): a held jolt is released by one report.
        if !plan.shake, shake.isPressed { shake.reset(); publish(origin: "shake") } else if !plan.shake { shake.reset() }
        guard let controller = current, let motion else { return }
        guard plan.sensors else {
            motion.valueChangedHandler = nil
            if let before = sensorsBefore { motion.sensorsActive = before; sensorsBefore = nil }
            return
        }
        if motion.sensorsRequireManualActivation, !motion.sensorsActive {
            if sensorsBefore == nil { sensorsBefore = false }
            motion.sensorsActive = true
        }
        motion.valueChangedHandler = { [weak self, weak controller] motion in
            // On `queue` (handlerQueue).
            guard let self, let controller, controller === self.current else { return }
            if self.probe != nil { self.probeRow("motion", controller) }
            // A probe never plays an otherwise refused tilt or jolt.
            let a = motion.acceleration, time = self.now()
            if self.shakeLive {
                let was = self.shake.isPressed
                if self.shake.update(time: time, acceleration: (a.x, a.y, a.z), ownFeedback: self.ownFeedback(at: time)) != was { self.publish(origin: "shake") }
            }
            guard self.tiltLive else { return }
            let r = motion.rotationRate
            let next = self.tilt.update(time: time, acceleration: (a.x, a.y, a.z), rotation: (r.x, r.y, r.z))
            if next != self.tiltPosition { self.publishTilt(next) }
        }
    }

    /// One complete report with the new tilt (nil = released).
    private func publishTilt(_ next: ControllerPoint?) {
        tiltPosition = next
        publish(origin: "tilt")
    }

    /// One complete report of the current controller (motion changed).
    private func publish(origin: String) {
        guard let controller = current, let gamepad = controller.extendedGamepad else { return }
        report(gamepad, of: controller, origin: origin)
    }

    /// The family by the input profile GameController reports (macOS 11.3+):
    /// names, drawing and missing parts follow it, never the playing.
    static func family(of controller: GCController) -> ControllerFamily {
        let profile = controller.physicalInputProfile
        if profile is GCDualSenseGamepad { return .dualSense }
        if profile is GCXboxGamepad { return .xbox }
        return .generic
    }

    private func report(_ gamepad: GCExtendedGamepad, of controller: GCController, origin: String = "report") {
        guard controller === current, let id = session else { return }
        probeRow(origin, controller)
        sequence += 1
        receive?(.state(session: id, sequence: sequence, time: now(), Self.state(of: gamepad, controller: controller, contacts: &contacts, tilt: tiltPosition, shake: shake.isPressed)))
    }

    private func applyLight() {
        guard let light = current?.light else { return }
        let c = pulse.color ?? lightColor ?? SpatialLayerColor(red: 1, green: 1, blue: 1)
        light.color = GCColor(red: Float(c.red), green: Float(c.green), blue: Float(c.blue))
    }

    /// Reads one complete, normalized state. Pressed means the element's own
    /// pressed flag; triggers keep their analog travel.
    static func state(of gamepad: GCExtendedGamepad, controller: GCController, contacts: inout [TouchContact], tilt: ControllerPoint?, shake: Bool = false) -> ControllerState {
        var pressed = Set<ControllerElement>()
        func button(_ input: GCControllerButtonInput?, _ element: ControllerElement) {
            if input?.isPressed == true { pressed.insert(element) }
        }
        button(gamepad.buttonA, .cross); button(gamepad.buttonB, .circle)
        button(gamepad.buttonX, .square); button(gamepad.buttonY, .triangle)
        button(gamepad.dpad.up, .dpadUp); button(gamepad.dpad.down, .dpadDown)
        button(gamepad.dpad.left, .dpadLeft); button(gamepad.dpad.right, .dpadRight)
        button(gamepad.leftShoulder, .l1); button(gamepad.rightShoulder, .r1)
        button(gamepad.leftThumbstickButton, .l3); button(gamepad.rightThumbstickButton, .r3)
        button(gamepad.buttonMenu, .options); button(gamepad.buttonOptions, .create)
        button(gamepad.buttonHome, .home)
        var positions: [ControllerElement: ControllerPoint] = [
            .leftStick: .init(x: Double(gamepad.leftThumbstick.xAxis.value), y: Double(gamepad.leftThumbstick.yAxis.value)),
            .rightStick: .init(x: Double(gamepad.rightThumbstick.xAxis.value), y: Double(gamepad.rightThumbstick.yAxis.value)),
        ]
        if let pad = controller.physicalInputProfile as? GCDualSenseGamepad {
            button(pad.touchpadButton, .touchpadButton)
            // 0/0 means no finger; axes arrive one by one (see TouchContact).
            positions[.touchpad] = contacts[0].update(x: Double(pad.touchpadPrimary.xAxis.value), y: Double(pad.touchpadPrimary.yAxis.value))
            positions[.touchpadSecond] = contacts[1].update(x: Double(pad.touchpadSecondary.xAxis.value), y: Double(pad.touchpadSecondary.yAxis.value))
        }
        // The last measured tilt rides along in every report, so a button report keeps it.
        if let tilt { positions[.tilt] = tilt }
        if shake { pressed.insert(.shake) }
        return ControllerState(pressed: pressed,
                               values: [.l2: Double(gamepad.leftTrigger.value), .r2: Double(gamepad.rightTrigger.value)],
                               positions: positions)
    }
}

// MARK: - Device probe (read only)

/// Raw rows of one probe. Nothing of it reaches the musical path.
struct ControllerDeviceProbe {
    let url: URL
    let started: Double
    let done: @Sendable (ControllerDeviceProbeOutcome) -> Void
    var rows: [String]
    static let header = "t_s,source,f1x,f1y,f2x,f2y,touchpad_pressed,gravity_x,gravity_y,gravity_z,user_x,user_y,user_z,accel_x,accel_y,accel_z,rot_x,rot_y,rot_z,att_w,att_x,att_y,att_z"
    static let maximumRows = 200_000
}

extension GameControllerSource {
    /// Records raw touchpad fingers 1 and 2 and the motion sensors of the
    /// current controller for `seconds` into a CSV file. Read only: it plays
    /// nothing and changes no assignment; motion sensors are switched on only
    /// for the probe and returned to their previous state afterwards.
    public func recordProbe(seconds: Double, to url: URL, done: @escaping @Sendable (ControllerDeviceProbeOutcome) -> Void) {
        queue.async { [self] in self.beginProbe(seconds: seconds, url: url, done: done) }
    }
}

private extension GameControllerSource {
    func beginProbe(seconds: Double, url: URL, done: @escaping @Sendable (ControllerDeviceProbeOutcome) -> Void) {
        guard probe == nil else { done(.failed("A probe is already running.")); return }
        guard let controller = current else { done(.failed("No game controller connected.")); return }
        var capabilities = "vendor=\(controller.vendorName ?? "?") dualsense=\(controller.physicalInputProfile is GCDualSenseGamepad)"
        if let motion = controller.motion {
            capabilities += " motion=yes manual_activation=\(motion.sensorsRequireManualActivation) gravity_user=\(motion.hasGravityAndUserAcceleration) rotation=\(motion.hasRotationRate) attitude=\(motion.hasAttitude)"
        } else { capabilities += " motion=no" }
        probe = ControllerDeviceProbe(url: url, started: now(), done: done,
                                      rows: ["# Planarium controller probe, read only. " + capabilities, ControllerDeviceProbe.header])
        updateMotion()
        probeRow("start", controller)
        queue.asyncAfter(deadline: .now() + max(1, min(seconds, 120))) { [weak self] in self?.finishProbe(reason: nil) }
    }

    func probeRow(_ source: String, _ controller: GCController) {
        guard var running = probe, running.rows.count < ControllerDeviceProbe.maximumRows else { return }
        func f(_ v: Double) -> String { String(format: "%.5f", v) }
        var cols = [f(now() - running.started), source]
        if let pad = controller.physicalInputProfile as? GCDualSenseGamepad {
            cols += [pad.touchpadPrimary.xAxis.value, pad.touchpadPrimary.yAxis.value,
                     pad.touchpadSecondary.xAxis.value, pad.touchpadSecondary.yAxis.value].map { f(Double($0)) }
            cols.append(pad.touchpadButton.isPressed ? "1" : "0")
        } else { cols += ["", "", "", "", ""] }
        if let m = controller.motion {
            cols += [m.gravity.x, m.gravity.y, m.gravity.z, m.userAcceleration.x, m.userAcceleration.y, m.userAcceleration.z,
                     m.acceleration.x, m.acceleration.y, m.acceleration.z,
                     m.rotationRate.x, m.rotationRate.y, m.rotationRate.z,
                     m.attitude.w, m.attitude.x, m.attitude.y, m.attitude.z].map(f)
        } else { cols += Array(repeating: "", count: 16) }
        running.rows.append(cols.joined(separator: ","))
        probe = running
    }

    func finishProbe(reason: String?) {
        guard let running = probe else { return }
        probe = nil
        updateMotion()
        let note = reason ?? (running.rows.count >= ControllerDeviceProbe.maximumRows ? "row limit reached" : nil)
        do {
            try FileManager.default.createDirectory(at: running.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try (running.rows.joined(separator: "\n") + "\n").write(to: running.url, atomically: true, encoding: .utf8)
            running.done(.saved(rows: running.rows.count - 2, fileName: running.url.lastPathComponent, note: note))
        } catch {
            running.done(.failed("Could not save the probe: \(error.localizedDescription)"))
        }
    }
}

/// The one motion decision of the source (BEWEGUNG G1, shake format 17): the
/// tilt plays only when the effective plan asks for it and a connected device
/// measures both acceleration and rotation; the jolt needs acceleration only.
/// The sensors run for either or for a probe, and a probe alone never makes
/// them play.
struct MotionPlan: Equatable {
    let tilt: Bool
    let shake: Bool
    let sensors: Bool
    init(demand: ControllerMotionDemand, connected: Bool, hasMotion: Bool, hasRotationRate: Bool, probing: Bool) {
        tilt = demand.tilt && connected && hasMotion && hasRotationRate
        shake = demand.shake && connected && hasMotion
        sensors = connected && hasMotion && (tilt || shake || probing)
    }
}
