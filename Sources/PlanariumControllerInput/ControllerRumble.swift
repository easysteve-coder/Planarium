import Foundation
import CoreHaptics
@preconcurrency import GameController

/// What a motor reports (on any thread); the rumble handles it on its queue.
enum RumbleMotorEvent: Equatable, Sendable {
    /// The system stopped or reset the engine (its own handlers).
    case system
    /// The engine stop this motor started itself has completed; `token` names
    /// which stop, `succeeded` whether it reports no error.
    case stopCompleted(token: UInt64, succeeded: Bool)
}

/// One vibration motor as the rumble drives it: start (or restart) at a
/// strength, change it, stop it, close it for good. Errors are reported, never
/// swallowed. `stop` stops the player only; when that fails the motor stops its
/// engine itself and stays blocked until exactly that stop completed well.
protocol RumbleMotor: AnyObject {
    func start(strength: Double) throws
    func change(strength: Double) throws
    func stop()
    func close()
    /// Handles a report on the rumble's queue; true when the motor may be
    /// started now (no own engine stop is still pending or failed).
    func settle(_ event: RumbleMotorEvent) -> Bool
    var report: ((RumbleMotorEvent) -> Void)? { get set }
}

/// The engine-stop rule (Codex G3a B, pure): an own engine stop blocks every
/// start until the completion with ITS token reports success. A system report
/// never lifts it; a failed completion stops again (twice at most), after which
/// the engine is given up and the motor stays still for this connection.
struct EngineStopGate: Equatable {
    static let retries = 2
    private(set) var pending: UInt64?
    private(set) var broken = false
    private var nextToken: UInt64 = 0
    private var failures = 0
    var blocksStart: Bool { pending != nil || broken }

    /// A new own engine stop; returns the token its completion carries.
    mutating func begin() -> UInt64 {
        nextToken &+= 1
        pending = nextToken
        return nextToken
    }

    enum Outcome: Equatable { case ready, waiting, retry, broken }
    mutating func settle(_ event: RumbleMotorEvent) -> Outcome {
        if broken { return .broken }
        guard case let .stopCompleted(token, succeeded) = event, token == pending else {
            return pending == nil ? .ready : .waiting
        }
        if succeeded { pending = nil; failures = 0; return .ready }
        failures += 1
        guard failures <= Self.retries else { pending = nil; broken = true; return .broken }
        return .retry
    }
}

/// The pad's vibration (BEWEGUNG G3). It holds the strength Q wants and the
/// motor's real state apart: a failed start, a failed change and a motor the
/// system stopped or reset all leave the motor still and known as still, so
/// the next strength starts it afresh. The motor is made only at the first
/// strength above 0 (a preset without vibration never touches it) and ends
/// with the controller. Used only on the controller source's queue.
/// `@unchecked Sendable`: every member is touched only on the source's queue
/// (a motor report hops onto it first).
final class ControllerRumble: @unchecked Sendable {
    /// The strength the motor really runs at, 0…1 (0 = still).
    private(set) var strength: Double = 0
    /// The strength Q wants now (Codex G3a B: kept apart from the motor's state,
    /// so a loss restarts what is still wanted and a later 0 is never swallowed).
    private var wanted: Double = 0
    private let queue: DispatchQueue?
    private let makeMotor: (GCController?) -> RumbleMotor?
    private weak var controller: GCController?
    private var motor: RumbleMotor?
    /// Bumped by attach/detach: a late report of an earlier motor does nothing.
    private var generation: UInt64 = 0

    init(queue: DispatchQueue? = nil, makeMotor: @escaping (GCController?) -> RumbleMotor? = HapticEngineMotor.make) {
        self.queue = queue; self.makeMotor = makeMotor
    }

    /// What the motor does for a new strength (pure).
    enum Step: Equatable { case none, start(Double), change(Double), stop }
    static func step(from current: Double, to next: Double) -> Step {
        let next = next.isFinite ? min(1, max(0, next)) : 0
        switch (current > 0, next > 0) {
        case (false, false): return .none
        case (false, true): return .start(next)
        case (true, false): return .stop
        case (true, true): return current == next ? .none : .change(next)
        }
    }

    /// Codex G3a A: 0 always applies; a strength above 0 only to the session it was meant for.
    static func applies(strength: Double, meantFor session: UUID?, current: UUID?) -> Bool {
        !(strength > 0) || (session != nil && session == current)
    }

    /// A new controller: the old one's motor is stopped first.
    func attach(_ controller: GCController?) {
        detach()
        self.controller = controller
    }

    func set(_ next: Double) {
        wanted = next.isFinite ? min(1, max(0, next)) : 0
        drive()
    }

    /// Brings the motor to the wanted strength from its real state.
    private func drive() {
        switch Self.step(from: strength, to: wanted) {
        case .none: return
        case .start(let value):
            guard let motor = motor ?? makeMotor(controller).map(adopt) else { return }
            do { try motor.start(strength: value); strength = value } catch { halt() }
        case .change(let value):
            do { try motor?.change(strength: value); strength = value } catch { halt() }
        case .stop:
            halt()
        }
    }

    /// The controller is gone or the source stops: the motor stands still and is released.
    func detach() {
        halt()
        motor?.close()
        motor = nil
        controller = nil
        wanted = 0
        generation &+= 1
    }

    /// A motor report (on the queue): the motor is still now; what is still
    /// wanted starts again only once the motor may be started.
    func motorReported(_ event: RumbleMotorEvent) {
        guard let motor else { return }
        let ready = motor.settle(event)
        halt()
        if ready { drive() }
    }

    private func halt() {
        motor?.stop()
        strength = 0
    }

    private func adopt(_ made: RumbleMotor) -> RumbleMotor {
        let generation = generation
        made.report = { [weak self] event in
            let work: @Sendable () -> Void = { [weak self] in
                guard let self, self.generation == generation else { return }
                self.motorReported(event)
            }
            if let queue = self?.queue { queue.async(execute: work) } else { work() }
        }
        motor = made
        return made
    }
}

/// The DualSense's motor through Core Haptics: one engine per connection, one
/// looping continuous event whose intensity is the strength.
/// `@unchecked Sendable`: `player` and `gate` are touched only on the rumble's
/// queue; the engine's handlers and completions only report.
final class HapticEngineMotor: RumbleMotor, @unchecked Sendable {
    private let engine: CHHapticEngine
    private var player: CHHapticAdvancedPatternPlayer?
    private var gate = EngineStopGate()
    var report: ((RumbleMotorEvent) -> Void)?

    static func make(_ controller: GCController?) -> RumbleMotor? {
        guard let haptics = controller?.haptics, let engine = haptics.createEngine(withLocality: .default) else { return nil }
        return HapticEngineMotor(engine)
    }

    private init(_ engine: CHHapticEngine) {
        self.engine = engine
        engine.isAutoShutdownEnabled = false
        engine.playsHapticsOnly = true
        // Only report: the player is touched solely on the source's queue.
        engine.stoppedHandler = { [weak self] _ in self?.report?(.system) }
        engine.resetHandler = { [weak self] in self?.report?(.system) }
    }

    func start(strength: Double) throws {
        stop()
        // Codex G3a B: never restart an engine whose own stop has not completed well.
        guard !gate.blocksStart else { throw CocoaError(.featureUnsupported) }
        try engine.start()
        let event = CHHapticEvent(eventType: .hapticContinuous,
                                  parameters: [CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                                               CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.3)],
                                  relativeTime: 0, duration: 30)
        let made = try engine.makeAdvancedPlayer(with: CHHapticPattern(events: [event], parameters: []))
        made.loopEnabled = true
        try made.start(atTime: CHHapticTimeImmediate)
        player = made
        try change(strength: strength)
    }

    func change(strength: Double) throws {
        guard let player else { throw CocoaError(.featureUnsupported) }
        try player.sendParameters([CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: Float(strength), relativeTime: 0)],
                                  atTime: CHHapticTimeImmediate)
    }

    /// Stops the player only; the engine runs on. A player that refuses to stop
    /// (Codex G3a B) stops the whole engine instead, and starts stay blocked
    /// until that stop completed well.
    func stop() {
        let player = self.player
        self.player = nil
        guard let player else { return }
        Self.halt(stopPlayer: { try player.stop(atTime: CHHapticTimeImmediate) }, stopEngine: stopEngine)
    }

    /// The engine's own stop calls no stoppedHandler: its completion is the report.
    private func stopEngine() {
        let token = gate.begin()
        engine.stop { [weak self] error in self?.report?(.stopCompleted(token: token, succeeded: error == nil)) }
    }

    /// Keeps the player: a late system report may arrive after a restart, and
    /// the rumble's halt then stops exactly the current one (Codex G3a B).
    func settle(_ event: RumbleMotorEvent) -> Bool {
        switch gate.settle(event) {
        case .ready: return true
        case .waiting, .broken: return false
        case .retry: stopEngine(); return false
        }
    }

    /// The stop rule: the player first, the engine as the fallback when that fails.
    /// Returns whether the engine had to stop.
    @discardableResult
    static func halt(stopPlayer: () throws -> Void, stopEngine: () -> Void) -> Bool {
        do { try stopPlayer(); return false } catch { stopEngine(); return true }
    }

    func close() {
        stop()
        engine.stoppedHandler = { _ in }
        engine.resetHandler = {}
        engine.stop(completionHandler: nil)
    }
}
