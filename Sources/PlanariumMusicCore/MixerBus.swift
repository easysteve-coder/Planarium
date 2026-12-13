import Foundation

/// Format 18 (BUSSE): sends of a playing strip and the aux strips they feed.
/// Same contract as every format gate: a coder without the flag refuses the data.
public extension CodingUserInfoKey {
    static let presetFormat18Allowed = CodingUserInfoKey(rawValue: "PlanariumMusicCore.presetFormat18Allowed")!
}

public struct PresetFormat18Required: Error, Equatable, Sendable, CustomStringConvertible {
    public let feature: String
    public init(_ feature: String) { self.feature = feature }
    public var description: String { "\(feature) needs preset format 18" }
}

/// One send slot of a playing strip: a share of the strip's signal on a bus.
/// Pre taps after the inserts, before pan and fader; post taps after both.
/// −120 dB is the stored −∞ sentinel, the top is +6 dB.
public struct ChannelSend: Identifiable, Codable, Equatable, Sendable {
    public static let maximumPerChannel = 8
    public var id: UUID
    public var bus: Int
    public var levelDecibels: Double
    public var preFader: Bool
    public var bypassed: Bool

    public init(id: UUID = UUID(), bus: Int, levelDecibels: Double = 0, preFader: Bool = false, bypassed: Bool = false) {
        self.id = id; self.bus = bus; self.levelDecibels = levelDecibels
        self.preFader = preFader; self.bypassed = bypassed
    }
    private enum CodingKeys: String, CodingKey { case id, bus, levelDecibels, preFader, bypassed }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        bus = try values.decode(Int.self, forKey: .bus)
        levelDecibels = try values.decode(Double.self, forKey: .levelDecibels)
        preFader = try values.decodeIfPresent(Bool.self, forKey: .preFader) ?? false
        bypassed = try values.decodeIfPresent(Bool.self, forKey: .bypassed) ?? false
    }
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id); try values.encode(bus, forKey: .bus)
        try values.encode(levelDecibels, forKey: .levelDecibels)
        if preFader { try values.encode(preFader, forKey: .preFader) }
        if bypassed { try values.encode(bypassed, forKey: .bypassed) }
    }
}

/// The return strip of one bus: effects only, no sound source, no notes and no
/// sends of its own (the audio graph stays directed and loop-free).
public struct AuxChannel: Identifiable, Codable, Equatable, Sendable {
    public static let maximumCount = 16
    public static let busRange = 1...16
    public var id: UUID
    public var bus: Int
    public var name: String
    public var color: SpatialLayerColor
    /// Array order is signal order.
    public var inserts: [InstrumentInsert]
    public var levelDecibels: Double
    public var pan: Double
    public var muted: Bool
    public var soloed: Bool

    public init(id: UUID = UUID(), bus: Int, name: String? = nil, color: SpatialLayerColor = .blue,
                inserts: [InstrumentInsert] = [], levelDecibels: Double = 0, pan: Double = 0,
                muted: Bool = false, soloed: Bool = false) {
        self.id = id; self.bus = bus; self.name = name ?? "Aux \(bus)"; self.color = color
        self.inserts = inserts; self.levelDecibels = levelDecibels; self.pan = pan
        self.muted = muted; self.soloed = soloed
    }
    private enum CodingKeys: String, CodingKey { case id, bus, name, color, inserts, levelDecibels, pan, muted, soloed }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        bus = try values.decode(Int.self, forKey: .bus)
        name = try values.decode(String.self, forKey: .name)
        color = try values.decodeIfPresent(SpatialLayerColor.self, forKey: .color) ?? .blue
        inserts = try values.decodeIfPresent([InstrumentInsert].self, forKey: .inserts) ?? []
        levelDecibels = try values.decode(Double.self, forKey: .levelDecibels)
        pan = try values.decodeIfPresent(Double.self, forKey: .pan) ?? 0
        muted = try values.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        soloed = try values.decodeIfPresent(Bool.self, forKey: .soloed) ?? false
    }
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id); try values.encode(bus, forKey: .bus)
        try values.encode(name, forKey: .name); try values.encode(color, forKey: .color)
        if !inserts.isEmpty { try values.encode(inserts, forKey: .inserts) }
        try values.encode(levelDecibels, forKey: .levelDecibels)
        if pan != 0 { try values.encode(pan, forKey: .pan) }
        if muted { try values.encode(muted, forKey: .muted) }
        if soloed { try values.encode(soloed, forKey: .soloed) }
    }
}

/// Which signal paths of the mixer sound, derived from mute and solo alone.
/// Pure: the audio host applies it, tests prove it before any native node exists.
///
/// - No solo: explicit mutes apply, every other path is open.
/// - A soloed playing strip keeps its dry path, its active sends and the aux
///   returns they reach audible. Unsoloed strips stop feeding those returns.
/// - A soloed aux keeps the strips that feed it running upstream with their dry
///   path closed, and only the soloed returns open.
/// - Several solos open the union of the chosen paths; an explicit mute always wins.
/// - Mute of a playing strip closes its dry path and all its sends (pre included);
///   a return already ringing in its aux is the aux's own tail.
public struct MixerRouting: Equatable, Sendable {
    public struct Strip: Equatable, Sendable {
        /// The shared strip envelope before the first split: off silences dry and every send.
        public var source: Bool
        public var dry: Bool
        public var sends: [UUID: Bool]
        public init(source: Bool, dry: Bool, sends: [UUID: Bool]) { self.source = source; self.dry = dry; self.sends = sends }
    }
    public var strips: [UUID: Strip]
    /// Keyed by aux id.
    public var returns: [UUID: Bool]

    public static func derive(channels: [InstrumentChannel], aux: [AuxChannel]) -> MixerRouting {
        let auxByBus = Dictionary(aux.map { ($0.bus, $0) }, uniquingKeysWith: { first, _ in first })
        func feeds(_ send: ChannelSend) -> AuxChannel? { send.bypassed ? nil : auxByBus[send.bus] }
        let soloedStrips = Set(channels.filter(\.soloed).map(\.id))
        let soloedAux = Set(aux.filter(\.soloed).map(\.id))
        let anySolo = !soloedStrips.isEmpty || !soloedAux.isEmpty
        var reached = soloedAux
        for channel in channels where soloedStrips.contains(channel.id) && !channel.muted {
            for send in channel.sends { if let target = feeds(send) { reached.insert(target.id) } }
        }
        var strips: [UUID: Strip] = [:]
        for channel in channels {
            let soloed = soloedStrips.contains(channel.id)
            var sends: [UUID: Bool] = [:]
            for send in channel.sends {
                guard let target = feeds(send) else { sends[send.id] = false; continue }
                sends[send.id] = !anySolo || soloed || soloedAux.contains(target.id)
            }
            let source = !channel.muted && (!anySolo || soloed || sends.values.contains(true))
            strips[channel.id] = Strip(source: source, dry: source && (!anySolo || soloed),
                                       sends: source ? sends : sends.mapValues { _ in false })
        }
        var returns: [UUID: Bool] = [:]
        for item in aux { returns[item.id] = !item.muted && (!anySolo || reached.contains(item.id)) }
        return MixerRouting(strips: strips, returns: returns)
    }
}
