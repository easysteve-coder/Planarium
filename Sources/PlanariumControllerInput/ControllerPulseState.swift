import Foundation
import PlanariumMusicCore

/// The device side of the beat pulse (BEWEGUNG G3b), queue-confined: a pulse
/// is applied only to its own session and only while time is left, and ends
/// by its own timer. An end always applies; a pulse meant for another session
/// leaves the running one alone. The layer vibration stays beneath it.
struct ControllerPulseState: Equatable {
    private(set) var strength: Double = 0
    private(set) var color: SpatialLayerColor?
    /// Moves with every start and end: only the matching timer ends a pulse.
    private(set) var token: UInt64 = 0
    var isActive: Bool { strength > 0 || color != nil }
    static let minimumRest = 0.005

    /// Applies a request; returns the time left when a pulse starts (the
    /// caller ends it after that with `expire(token)`), nil otherwise.
    mutating func apply(session: UUID?, strength: Double, color: SpatialLayerColor?, until: Double,
                        current: UUID?, now: Double) -> Double? {
        let starts = strength > 0 || color != nil
        guard starts else { clear(); return nil }
        guard let session, session == current else { return nil }
        let rest = until - now
        guard rest.isFinite, rest > Self.minimumRest, strength.isFinite else { clear(); return nil }
        token &+= 1
        self.strength = min(1, max(0, strength)); self.color = color
        return rest
    }
    mutating func clear() {
        guard isActive else { return }
        token &+= 1; strength = 0; color = nil
    }
    /// Ends the pulse its timer was set for; false if a later one runs or none.
    mutating func expire(_ token: UInt64) -> Bool {
        guard token == self.token, isActive else { return false }
        clear(); return true
    }
    /// The motor: the stronger of the layer vibration and the pulse.
    func motor(base: Double) -> Double { max(base, strength) }
}
