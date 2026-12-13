import Foundation
import PlanariumDomain
import PlanariumHostClockDSP
import PlanariumControllerCore

/// The pad's beat pulse arithmetic (BEWEGUNG G3b): which beat pulses next, when,
/// and how strongly. Pure; the runtime owns timers, epochs and the lock-out.
enum BeatPulseSchedule {
    /// A pulse lasts 60 ms from its beat; a late one only keeps what is left.
    static let duration = 0.060
    /// A pulse that would last less than this is skipped, never started late.
    static let minimumRest = 0.005

    struct Beat: Equatable {
        let index: Int
        let deadline: Double
        let strength: Double
    }

    /// The first pulsing beat after `after` whose time is not before `notBefore`.
    /// `continuing`: the clock was seen moving on the tempo before
    /// `snapshot.seconds` (a tempo change announced ahead); otherwise nothing
    /// pulses before `snapshot.seconds` (a start announced ahead: beat 0 never early).
    static func next(_ snapshot: PlanariumHostClockSnapshot, pulse: ControllerBeatPulse,
                     notBefore: Double, after: Int?, continuing: Bool) -> Beat? {
        guard snapshot.moving != 0, pulse.isValid,
              snapshot.tempo.isFinite, snapshot.tempo > 0, snapshot.previousTempo.isFinite, snapshot.previousTempo > 0,
              snapshot.beat.isFinite, snapshot.seconds.isFinite, notBefore.isFinite else { return nil }
        func position(at time: Double) -> Double {
            snapshot.beat + (time - snapshot.seconds) * (time < snapshot.seconds ? snapshot.previousTempo : snapshot.tempo) / 60
        }
        func time(of beat: Double) -> Double {
            snapshot.seconds + (beat - snapshot.beat) * 60 / (beat < snapshot.beat ? snapshot.previousTempo : snapshot.tempo)
        }
        let earliest = continuing ? notBefore : max(notBefore, snapshot.seconds)
        let start = position(at: earliest)
        guard start.isFinite, start < 1e12 else { return nil }
        var index = max(0, Int((start - 1e-9).rounded(.up)))
        if let after { index = max(index, after + 1) }
        let bar = pulse.beatsPerBar
        if pulse.accent == .downbeat { index = (index + bar - 1) / bar * bar }
        let downbeat = index % bar == 0
        let strength = downbeat ? pulse.strength : pulse.strength * 0.6
        return .init(index: index, deadline: time(of: Double(index)), strength: (strength * 100).rounded() / 100)
    }

    /// The flash colour: white over a coloured base; amber where the base is
    /// white or bright (nil = the pad's white rest light), so the flash is seen.
    static func flash(over base: SpatialLayerColor?) -> SpatialLayerColor {
        let c = base ?? SpatialLayerColor(red: 1, green: 1, blue: 1)
        let luminance = 0.2126 * c.red + 0.7152 * c.green + 0.0722 * c.blue
        return luminance > 0.6 ? SpatialLayerColor(red: 1, green: 0.35, blue: 0) : SpatialLayerColor(red: 1, green: 1, blue: 1)
    }
}

/// The beat pulse for one device session (G3b): vibration strength and an
/// optional flash colour until `until` (runtime clock epoch = uptime). The
/// device applies it only to that session, never after `until`, and ends it
/// there by itself even when the end message comes late (Codex G3b E).
public struct ControllerPulseRequest: Equatable, Sendable {
    public let session: UUID?
    public let strength: Double
    public let color: SpatialLayerColor?
    public let until: Double
    public init(session: UUID?, strength: Double, color: SpatialLayerColor?, until: Double) {
        self.session = session; self.strength = strength; self.color = color; self.until = until
    }
    public static let ended = ControllerPulseRequest(session: nil, strength: 0, color: nil, until: 0)
}
