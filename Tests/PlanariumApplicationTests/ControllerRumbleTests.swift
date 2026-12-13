import XCTest
@testable import PlanariumControllerInput

/// BEWEGUNG G3: what the motor does for each new strength, with a fake motor
/// for its life cycle (the DualSense itself is the owner's test).
final class ControllerRumbleTests: XCTestCase {
    /// Behaves like the engine motor: a failed player stop stops the engine, and
    /// starts stay blocked by the same `EngineStopGate`.
    final class FakeMotor: RumbleMotor {
        var log: [String] = []
        var failStart = false, failChange = false, failPlayerStop = false
        var gate = EngineStopGate()
        /// Players by id; the motor holds only `current`, like the engine motor.
        var playing: Set<Int> = []
        var current: Int?
        private var made = 0
        var running: Bool { current != nil }
        var report: ((RumbleMotorEvent) -> Void)?
        func start(strength: Double) throws {
            stop()
            log.append("start \(strength)")
            if failStart || gate.blocksStart { throw CocoaError(.featureUnsupported) }
            made += 1; current = made; playing.insert(made)
        }
        func change(strength: Double) throws { log.append("change \(strength)"); if failChange { throw CocoaError(.featureUnsupported) } }
        func stop() {
            guard let id = current else { return }
            current = nil
            playing.remove(id)
            log.append("stop")
            if failPlayerStop { log.append("engine stop \(gate.begin())") }
        }
        func close() { log.append("close") }
        func settle(_ event: RumbleMotorEvent) -> Bool {
            switch gate.settle(event) {
            case .ready: return true
            case .waiting, .broken: return false
            case .retry: log.append("engine stop \(gate.begin())"); return false
            }
        }
    }

    func testStartChangeStopAndNothingForTheSameOrAnInvalidStrength() {
        XCTAssertEqual(ControllerRumble.step(from: 0, to: 0), .none)
        XCTAssertEqual(ControllerRumble.step(from: 0, to: 0.5), .start(0.5))
        XCTAssertEqual(ControllerRumble.step(from: 0.5, to: 0.5), .none)
        XCTAssertEqual(ControllerRumble.step(from: 0.5, to: 0.8), .change(0.8))
        XCTAssertEqual(ControllerRumble.step(from: 0.8, to: 0), .stop)
        XCTAssertEqual(ControllerRumble.step(from: 0, to: 2), .start(1), "clamped")
        XCTAssertEqual(ControllerRumble.step(from: 0.4, to: .nan), .stop, "a broken value stops the motor")
        XCTAssertEqual(ControllerRumble.step(from: 0, to: -1), .none)
    }

    /// Codex G3a A: a strength is applied only to the pad it was meant for; 0 always.
    func testAStrengthReachesOnlyItsOwnSession() {
        let a = UUID(), b = UUID()
        XCTAssertTrue(ControllerRumble.applies(strength: 0.5, meantFor: a, current: a))
        XCTAssertFalse(ControllerRumble.applies(strength: 0.5, meantFor: a, current: b), "pad B replaced A")
        XCTAssertFalse(ControllerRumble.applies(strength: 0.5, meantFor: nil, current: b))
        XCTAssertFalse(ControllerRumble.applies(strength: 0.5, meantFor: a, current: nil))
        XCTAssertTrue(ControllerRumble.applies(strength: 0, meantFor: nil, current: b), "stopping is always allowed")
    }

    /// Failures and a motor the system stopped leave it known as still; what is
    /// still wanted starts again, and a later 0 is never swallowed.
    func testFailuresAndASystemStopLeaveItStillAndRestartable() {
        let motor = FakeMotor()
        var made = 0
        let rumble = ControllerRumble(makeMotor: { _ in made += 1; return motor })
        motor.failStart = true
        rumble.set(0.5)
        XCTAssertEqual(rumble.strength, 0, "a failed start is not running")
        motor.failStart = false; motor.log = []
        rumble.set(0.5)
        XCTAssertEqual(rumble.strength, 0.5)
        motor.failChange = true
        rumble.set(0.8)
        XCTAssertEqual(rumble.strength, 0, "a failed change stops it")
        motor.failChange = false
        rumble.set(0.6)
        XCTAssertEqual(rumble.strength, 0.6, "started afresh")
        motor.log = []
        motor.report?(.system)
        XCTAssertEqual(motor.log, ["stop", "start 0.6"], "a system stop while wanted: the current player stops, then restarts")
        motor.report?(.system)
        motor.log = []
        rumble.set(0)
        XCTAssertEqual(motor.log, ["stop"], "0 is never swallowed")
        motor.log = []
        motor.report?(.system)
        XCTAssertEqual(motor.log, [], "a system stop while still starts nothing")
        rumble.set(0.4)
        motor.log = []
        rumble.detach()
        XCTAssertEqual(motor.log, ["stop", "close"])
        motor.report?(.system)
        XCTAssertEqual(motor.log, ["stop", "close"], "a report after detach does nothing")
        XCTAssertEqual(made, 1, "one motor per connection")
    }

    /// Codex G3a B, probes 1–3: an own engine stop blocks starts until ITS
    /// completion succeeded; a system report never lifts it; a failed
    /// completion stops again; 0 or detach before the completion: no restart.
    func testAnOwnEngineStopBlocksUntilItsOwnCompletionSucceeded() {
        let motor = FakeMotor()
        let rumble = ControllerRumble(makeMotor: { _ in motor })
        rumble.set(0.5)
        motor.failPlayerStop = true
        rumble.set(0)                               // the player refuses: engine stop 1
        motor.failPlayerStop = false
        rumble.set(0.7)
        XCTAssertEqual(rumble.strength, 0, "blocked: the start fails")
        motor.log = []
        motor.report?(.system)                      // probe 1
        XCTAssertEqual(motor.log, [], "a system report never lifts the own stop")
        motor.report?(.stopCompleted(token: 99, succeeded: true))
        XCTAssertEqual(motor.log, [], "a foreign completion never lifts it")
        motor.report?(.stopCompleted(token: 1, succeeded: false))   // probe 2
        XCTAssertEqual(motor.log, ["engine stop 2"], "a failed completion stops again, no player")
        XCTAssertEqual(rumble.strength, 0)
        motor.log = []
        motor.report?(.stopCompleted(token: 2, succeeded: true))
        XCTAssertEqual(motor.log, ["start 0.7"], "a good completion of its own stop restarts what is wanted")
        XCTAssertEqual(rumble.strength, 0.7)
        // Probe 3: pending stop, then 0, then a good completion: no restart.
        motor.failPlayerStop = true
        rumble.set(0)
        motor.failPlayerStop = false
        motor.log = []
        motor.report?(.stopCompleted(token: 3, succeeded: true))
        XCTAssertEqual(motor.log, [], "0 before the completion: nothing restarts")
        // … and detach before the completion: nothing either.
        rumble.set(0.4)
        motor.failPlayerStop = true
        rumble.set(0)
        rumble.set(0.4)
        rumble.detach()
        motor.log = []
        motor.report?(.stopCompleted(token: 4, succeeded: true))
        XCTAssertEqual(motor.log, [], "after detach nothing restarts")
    }

    /// Codex G3a B: a late system report after a restart stops exactly the
    /// current player before the next starts; a later 0 leaves none playing.
    func testALateSystemReportNeverLeavesAnUntrackedPlayerRunning() {
        let motor = FakeMotor()
        let rumble = ControllerRumble(makeMotor: { _ in motor })
        rumble.set(0.5)
        XCTAssertEqual(motor.playing, [1])
        motor.report?(.system)                     // an early report: restart
        XCTAssertEqual(motor.playing, [2])
        motor.report?(.system)                     // a late report of the first stop
        XCTAssertEqual(motor.playing, [3], "the current player was stopped, not lost")
        rumble.set(0)
        XCTAssertEqual(motor.playing, [], "0 leaves no player running")
    }

    func testTheGateGivesUpAfterRepeatedFailedStops() {
        var gate = EngineStopGate()
        let first = gate.begin()
        XCTAssertTrue(gate.blocksStart)
        XCTAssertEqual(gate.settle(.system), .waiting)
        XCTAssertEqual(gate.settle(.stopCompleted(token: first, succeeded: false)), .retry)
        let second = gate.begin()
        XCTAssertEqual(gate.settle(.stopCompleted(token: first, succeeded: true)), .waiting, "the old token is stale")
        XCTAssertEqual(gate.settle(.stopCompleted(token: second, succeeded: false)), .retry)
        let third = gate.begin()
        XCTAssertEqual(gate.settle(.stopCompleted(token: third, succeeded: false)), .broken)
        XCTAssertTrue(gate.blocksStart, "given up: still for this connection")
        XCTAssertEqual(gate.settle(.system), .broken)
        var fresh = EngineStopGate()
        XCTAssertEqual(fresh.settle(.system), .ready, "no own stop: a system report allows a restart")
    }

    /// A player that refuses to stop stops the whole engine.
    func testAFailedPlayerStopFallsBackToStoppingTheEngine() {
        var engineStops = 0
        XCTAssertFalse(HapticEngineMotor.halt(stopPlayer: {}, stopEngine: { engineStops += 1 }))
        XCTAssertEqual(engineStops, 0, "a stopped player leaves the engine running")
        XCTAssertTrue(HapticEngineMotor.halt(stopPlayer: { throw CocoaError(.featureUnsupported) }, stopEngine: { engineStops += 1 }))
        XCTAssertEqual(engineStops, 1, "the engine stops when the player refuses")
    }

    func testWithoutADeviceTheMotorNeverStarts() {
        let rumble = ControllerRumble(makeMotor: { _ in nil })
        rumble.set(0.7)
        XCTAssertEqual(rumble.strength, 0, "no device: nothing starts")
    }
}
