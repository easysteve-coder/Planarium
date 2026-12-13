import Foundation

/// Persistierbare Farbe ohne Abhängigkeit von SwiftUI/AppKit.
public struct SpatialLayerColor: Codable, Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public static let blue = SpatialLayerColor(red: 0.18, green: 0.55, blue: 0.96)
    /// FIRSTofFIFTH-Amber als primäre Bühnenfarbe.
    public static let orange = SpatialLayerColor(red: 1.00, green: 0.55, blue: 0.00)
    public static let green = SpatialLayerColor(red: 0.25, green: 0.78, blue: 0.42)
    public static let purple = SpatialLayerColor(red: 0.67, green: 0.36, blue: 0.88)
    /// Three rows of eight distinct hues: vivid, medium and muted.
    /// Existing documents retain their stored RGB values.
    public static let palette: [SpatialLayerColor] = [
        .orange, .init(red: 0.94, green: 0.80, blue: 0.12), .init(red: 0.20, green: 0.82, blue: 0.32), .init(red: 0.12, green: 0.78, blue: 0.84),
        .blue, .init(red: 0.60, green: 0.30, blue: 0.94), .init(red: 0.93, green: 0.22, blue: 0.68), .init(red: 0.95, green: 0.18, blue: 0.18),
        .init(red: 0.92, green: 0.68, blue: 0.40), .init(red: 0.85, green: 0.86, blue: 0.36), .init(red: 0.53, green: 0.79, blue: 0.48), .init(red: 0.42, green: 0.79, blue: 0.74),
        .init(red: 0.47, green: 0.68, blue: 0.92), .init(red: 0.67, green: 0.53, blue: 0.85), .init(red: 0.89, green: 0.48, blue: 0.69), .init(red: 0.95, green: 0.50, blue: 0.45),
        .init(red: 0.65, green: 0.45, blue: 0.26), .init(red: 0.58, green: 0.59, blue: 0.28), .init(red: 0.31, green: 0.55, blue: 0.36), .init(red: 0.27, green: 0.53, blue: 0.55),
        .init(red: 0.32, green: 0.43, blue: 0.66), .init(red: 0.48, green: 0.36, blue: 0.62), .init(red: 0.61, green: 0.32, blue: 0.48), .init(red: 0.64, green: 0.32, blue: 0.28)
    ]

}


/// Stabile AU-Komponentenkennung an der räumlichen Routinggrenze.
public struct SpatialAudioUnitIdentity: Codable, Hashable, Sendable {
    public var componentType: UInt32
    public var componentSubType: UInt32
    public var componentManufacturer: UInt32

    public init(componentType: UInt32, componentSubType: UInt32, componentManufacturer: UInt32) {
        self.componentType = componentType
        self.componentSubType = componentSubType
        self.componentManufacturer = componentManufacturer
    }
}

/// Preset format 8 (owner 18.11.2026): parameter targets on insert effects,
/// MIDI controller sources and start programs. Older formats can carry none of
/// them; a coder without this flag refuses them instead of dropping them.
public extension CodingUserInfoKey {
    static let presetFormat8Allowed = CodingUserInfoKey(rawValue: "PlanariumMusicCore.presetFormat8Allowed")!
}

/// Thrown while coding a format-8 feature without the format-8 flag; the
/// preset writer then chooses format 8.
public struct PresetFormat8Required: Error, Equatable, Sendable, CustomStringConvertible {
    public let feature: String
    public init(_ feature: String) { self.feature = feature }
    public var description: String { "\(feature) needs preset format 8" }
}

/// Preset format 9 (E1, 20.11.2026): controller layer data that format 8
/// cannot carry — solo and lock on a controller layer, and later controller
/// scenes and drawn zones. Same contract as format 8: a coder without the flag
/// refuses the data instead of dropping it, and the writer then chooses 9.
public extension CodingUserInfoKey {
    static let presetFormat9Allowed = CodingUserInfoKey(rawValue: "PlanariumMusicCore.presetFormat9Allowed")!
}

/// Format 10 (E2): trigger travel zones, exchange groups and per-layer trigger
/// thresholds. Same contract: a coder without the flag refuses the data.
public extension CodingUserInfoKey {
    static let presetFormat10Allowed = CodingUserInfoKey(rawValue: "PlanariumMusicCore.presetFormat10Allowed")!
}

/// Format 11 (VARIATION V3): chord variation targets and the chord context of
/// controller layers. Same contract: a coder without the flag refuses the data.
public extension CodingUserInfoKey {
    static let presetFormat11Allowed = CodingUserInfoKey(rawValue: "PlanariumMusicCore.presetFormat11Allowed")!
}

/// Format 17 (Controller-Abschluss): a shake input and drawn stick regions.
public extension CodingUserInfoKey {
    static let presetFormat17Allowed = CodingUserInfoKey(rawValue: "PlanariumMusicCore.presetFormat17Allowed")!
}

public struct PresetFormat17Required: Error, Equatable, Sendable, CustomStringConvertible {
    public let feature: String
    public init(_ feature: String) { self.feature = feature }
    public var description: String { "\(feature) needs preset format 17" }
}

/// Format 16 (BEWEGUNG G3b): the pad's beat pulse.
public extension CodingUserInfoKey {
    static let presetFormat16Allowed = CodingUserInfoKey(rawValue: "PlanariumMusicCore.presetFormat16Allowed")!
}

public struct PresetFormat16Required: Error, Equatable, Sendable, CustomStringConvertible {
    public let feature: String
    public init(_ feature: String) { self.feature = feature }
    public var description: String { "\(feature) needs preset format 16" }
}

/// Format 15 (STICKFLÄCHE): a half-axis or radial sweep of a continuous control.
public extension CodingUserInfoKey {
    static let presetFormat15Allowed = CodingUserInfoKey(rawValue: "PlanariumMusicCore.presetFormat15Allowed")!
}

public struct PresetFormat15Required: Error, Equatable, Sendable, CustomStringConvertible {
    public let feature: String
    public init(_ feature: String) { self.feature = feature }
    public var description: String { "\(feature) needs preset format 15" }
}

/// How a stick or touch position becomes a continuous value (STICKFLÄCHE S1b).
/// Absent (nil) is the full axis every older document plays: the centre gives
/// the middle of the range. Stored only from format 15 on.
public enum SpatialValueSpan: String, CaseIterable, Sendable {
    /// From the centre in the pointer's direction: centre, the opposite side and
    /// sideways give the first endpoint, full travel the second.
    case halfAxis
    /// The distance from the centre in any direction: centre gives the first
    /// endpoint, the rim the second.
    case radial
}

extension SpatialValueSpan: Codable {
    public init(from decoder: Decoder) throws {
        guard decoder.userInfo[.presetFormat15Allowed] as? Bool == true else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "valueSpanNeedsFormat15"))
        }
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let value = SpatialValueSpan(rawValue: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknownValueSpan"))
        }
        self = value
    }
    public func encode(to encoder: Encoder) throws {
        guard encoder.userInfo[.presetFormat15Allowed] as? Bool == true else { throw PresetFormat15Required("A half-axis or radial sweep") }
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// Format 14 (BEWEGUNG G3): the vibration target of controller layers.
public extension CodingUserInfoKey {
    static let presetFormat14Allowed = CodingUserInfoKey(rawValue: "PlanariumMusicCore.presetFormat14Allowed")!
}

public struct PresetFormat14Required: Error, Equatable, Sendable, CustomStringConvertible {
    public let feature: String
    public init(_ feature: String) { self.feature = feature }
    public var description: String { "\(feature) needs preset format 14" }
}

/// Format 13 (TAP): the tap tempo target of controller layers.
public extension CodingUserInfoKey {
    static let presetFormat13Allowed = CodingUserInfoKey(rawValue: "PlanariumMusicCore.presetFormat13Allowed")!
}

public struct PresetFormat13Required: Error, Equatable, Sendable, CustomStringConvertible {
    public let feature: String
    public init(_ feature: String) { self.feature = feature }
    public var description: String { "\(feature) needs preset format 13" }
}

/// Format 12 (BEWEGUNG G1): controller layers on the motion input `tilt`.
public extension CodingUserInfoKey {
    static let presetFormat12Allowed = CodingUserInfoKey(rawValue: "PlanariumMusicCore.presetFormat12Allowed")!
}

public struct PresetFormat12Required: Error, Equatable, Sendable, CustomStringConvertible {
    public let feature: String
    public init(_ feature: String) { self.feature = feature }
    public var description: String { "\(feature) needs preset format 12" }
}

public struct PresetFormat11Required: Error, Equatable, Sendable, CustomStringConvertible {
    public let feature: String
    public init(_ feature: String) { self.feature = feature }
    public var description: String { "\(feature) needs preset format 11" }
}

public struct PresetFormat10Required: Error, Equatable, Sendable, CustomStringConvertible {
    public let feature: String
    public init(_ feature: String) { self.feature = feature }
    public var description: String { "\(feature) needs preset format 10" }
}

public struct PresetFormat9Required: Error, Equatable, Sendable, CustomStringConvertible {
    public let feature: String
    public init(_ feature: String) { self.feature = feature }
    public var description: String { "\(feature) needs preset format 9" }
}

public struct SpatialAudioUnitParameterTarget: Codable, Hashable, Sendable {
    public var stripID: UUID
    /// nil: the strip's instrument; else the insert effect with this slot id
    /// (never an array position: reordering keeps the receiver). Format 8.
    public var insertID: UUID?
    public var component: SpatialAudioUnitIdentity
    public var address: UInt64
    /// Herstellerkennung als zweite, menschenlesbare Prüfkante. Die Adresse
    /// bleibt autoritativ; bei Widerspruch wird nie still neu zugeordnet.
    public var identifier: String
    public var displayName: String

    public init(component: SpatialAudioUnitIdentity, address: UInt64, identifier: String, displayName: String, stripID: UUID,
                insertID: UUID? = nil) {
        self.stripID = stripID
        self.insertID = insertID
        self.component = component
        self.address = address
        self.identifier = identifier
        self.displayName = displayName
    }

    private enum CodingKeys: String, CodingKey { case stripID, insertID, component, address, identifier, displayName }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        stripID = try values.decodeIfPresent(UUID.self, forKey: .stripID) ?? SpatialRoutingTarget.missingStripID
        insertID = try values.decodeIfPresent(UUID.self, forKey: .insertID)
        if insertID != nil, decoder.userInfo[.presetFormat8Allowed] as? Bool != true {
            throw DecodingError.dataCorruptedError(forKey: .insertID, in: values, debugDescription: "insertTargetNeedsFormat8")
        }
        component = try values.decode(SpatialAudioUnitIdentity.self, forKey: .component)
        address = try values.decode(UInt64.self, forKey: .address)
        identifier = try values.decode(String.self, forKey: .identifier)
        displayName = try values.decode(String.self, forKey: .displayName)
    }
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        if encoder.userInfo[SpatialRoutingTarget.legacyWireKey] as? Bool != true { try values.encode(stripID, forKey: .stripID) }
        if let insertID {
            guard encoder.userInfo[.presetFormat8Allowed] as? Bool == true else { throw PresetFormat8Required("An insert effect target") }
            try values.encode(insertID, forKey: .insertID)
        }
        try values.encode(component, forKey: .component)
        try values.encode(address, forKey: .address)
        try values.encode(identifier, forKey: .identifier)
        try values.encode(displayName, forKey: .displayName)
    }
}

public enum SpatialRoutingDestination: Equatable, Sendable {
    case audioUnit
    case midi
    case other
}

extension SpatialRoutingTarget {
    /// Wire-only compatibility. Live AU targets always carry a concrete ID.
    public static let missingStripID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    public static let legacyWireKey = CodingUserInfoKey(rawValue: "planarium.legacyTargetWire")!
    private enum Wire: Codable {
        case midiEffectParameter(stripID: UUID, slotID: UUID, parameter: ArpeggiatorModulationTarget)
        case audioUnitParameter(SpatialAudioUnitParameterTarget)
        case audioUnitNote(channel: UInt8, stripID: UUID?)
        case audioUnitAllNotesOff(channel: UInt8, stripID: UUID?)
        case audioUnitCC(channel: UInt8, controller: UInt8, stripID: UUID)
        case audioUnitProgramChange(channel: UInt8, stripID: UUID)
        case audioUnitPitchBend(channel: UInt8, stripID: UUID)
        case audioUnitChannelPressure(channel: UInt8, stripID: UUID)
        case midiNote(channel: UInt8)
        case midiCC(channel: UInt8, controller: UInt8)
        case midiProgramChange(channel: UInt8)
        case midiPitchBend(channel: UInt8)
        case midiChannelPressure(channel: UInt8)
        case midiAllNotesOff(channel: UInt8)
        case sceneSwitch(action: SpatialSceneSwitchAction, dwellSeconds: Double)
        case releaseLayer(layerID: UUID)
        case boolean(name: String)
        case chordVariation(kind: ChordVariation, targetLayers: [UUID])
        case tempoTap
        case controllerHaptic
    }
    public init(from decoder: Decoder) throws {
        switch try Wire(from: decoder) {
        case .midiEffectParameter(let id, let slot, let parameter): self = .midiEffectParameter(stripID: id, slotID: slot, parameter: parameter)
        case .audioUnitParameter(let value): self = .audioUnitParameter(value)
        case .audioUnitNote(let channel, let id): self = .audioUnitNote(channel: channel, stripID: id ?? Self.missingStripID)
        case .audioUnitAllNotesOff(let channel, let id): self = .audioUnitAllNotesOff(channel: channel, stripID: id ?? Self.missingStripID)
        case .audioUnitCC(let channel, let controller, let id): self = .audioUnitCC(channel: channel, controller: controller, stripID: id)
        case .audioUnitProgramChange(let channel, let id): self = .audioUnitProgramChange(channel: channel, stripID: id)
        case .audioUnitPitchBend(let channel, let id): self = .audioUnitPitchBend(channel: channel, stripID: id)
        case .audioUnitChannelPressure(let channel, let id): self = .audioUnitChannelPressure(channel: channel, stripID: id)
        case .midiNote(let channel): self = .midiNote(channel: channel)
        case .midiCC(let channel, let controller): self = .midiCC(channel: channel, controller: controller)
        case .midiProgramChange(let channel): self = .midiProgramChange(channel: channel)
        case .midiPitchBend(let channel): self = .midiPitchBend(channel: channel)
        case .midiChannelPressure(let channel): self = .midiChannelPressure(channel: channel)
        case .midiAllNotesOff(let channel): self = .midiAllNotesOff(channel: channel)
        case .sceneSwitch(let action, let dwell): self = .sceneSwitch(action: action, dwellSeconds: dwell)
        case .releaseLayer(let id): self = .releaseLayer(layerID: id)
        case .boolean(let name): self = .boolean(name: name)
        case .chordVariation(let kind, let targets):
            guard decoder.userInfo[.presetFormat11Allowed] as? Bool == true else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "chordVariationNeedsFormat11"))
            }
            self = .chordVariation(kind: kind, targetLayers: targets)
        case .tempoTap:
            guard decoder.userInfo[.presetFormat13Allowed] as? Bool == true else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "tempoTapNeedsFormat13"))
            }
            self = .tempoTap
        case .controllerHaptic:
            guard decoder.userInfo[.presetFormat14Allowed] as? Bool == true else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "controllerHapticNeedsFormat14"))
            }
            self = .controllerHaptic
        }
    }
    public func encode(to encoder: Encoder) throws {
        if encoder.userInfo[Self.legacyWireKey] as? Bool == true {
            switch self {
            case .audioUnitNote(let channel, _), .audioUnitAllNotesOff(let channel, _):
                var root = encoder.container(keyedBy: LegacyKeys.self)
                var payload = root.nestedContainer(keyedBy: LegacyKeys.self, forKey: {
                    if case .audioUnitNote = self { return .audioUnitNote }; return .audioUnitAllNotesOff
                }())
                try payload.encode(channel, forKey: .channel)
                return
            default: break
            }
        }
        let value: Wire
        switch self {
        case .midiEffectParameter(let id, let slot, let parameter): value = .midiEffectParameter(stripID: id, slotID: slot, parameter: parameter)
        case .audioUnitParameter(let target): value = .audioUnitParameter(target)
        case .audioUnitNote(let channel, let id): value = .audioUnitNote(channel: channel, stripID: id)
        case .audioUnitAllNotesOff(let channel, let id): value = .audioUnitAllNotesOff(channel: channel, stripID: id)
        case .audioUnitCC(let channel, let controller, let id): value = .audioUnitCC(channel: channel, controller: controller, stripID: id)
        case .audioUnitProgramChange(let channel, let id): value = .audioUnitProgramChange(channel: channel, stripID: id)
        case .audioUnitPitchBend(let channel, let id): value = .audioUnitPitchBend(channel: channel, stripID: id)
        case .audioUnitChannelPressure(let channel, let id): value = .audioUnitChannelPressure(channel: channel, stripID: id)
        case .midiNote(let channel): value = .midiNote(channel: channel)
        case .midiCC(let channel, let controller): value = .midiCC(channel: channel, controller: controller)
        case .midiProgramChange(let channel): value = .midiProgramChange(channel: channel)
        case .midiPitchBend(let channel): value = .midiPitchBend(channel: channel)
        case .midiChannelPressure(let channel): value = .midiChannelPressure(channel: channel)
        case .midiAllNotesOff(let channel): value = .midiAllNotesOff(channel: channel)
        case .sceneSwitch(let action, let dwell): value = .sceneSwitch(action: action, dwellSeconds: dwell)
        case .releaseLayer(let id): value = .releaseLayer(layerID: id)
        case .boolean(let name): value = .boolean(name: name)
        case .chordVariation(let kind, let targets):
            guard encoder.userInfo[.presetFormat11Allowed] as? Bool == true else { throw PresetFormat11Required("A chord variation") }
            value = .chordVariation(kind: kind, targetLayers: targets)
        case .tempoTap:
            guard encoder.userInfo[.presetFormat13Allowed] as? Bool == true else { throw PresetFormat13Required("A tap tempo layer") }
            value = .tempoTap
        case .controllerHaptic:
            guard encoder.userInfo[.presetFormat14Allowed] as? Bool == true else { throw PresetFormat14Required("A vibration layer") }
            value = .controllerHaptic
        }
        try value.encode(to: encoder)
    }
    private enum LegacyKeys: String, CodingKey { case audioUnitNote, audioUnitAllNotesOff, channel }
}

/// A scene is an ordered, named snapshot of the audible layer set.  Control
/// layers are deliberately excluded by `SpatialInstrumentWorkspace`.
/// `activeControllerLayerIDs` (format 9): nil leaves the pad untouched (every
/// older scene), an empty set mutes every pad layer, a set plays exactly these.
public struct SpatialScene: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var activeLayerIDs: Set<UUID>
    public var activeControllerLayerIDs: Set<UUID>?

    private enum CodingKeys: String, CodingKey { case id, name, activeLayerIDs, activeControllerLayerIDs }

    public init(id: UUID = UUID(), name: String, activeLayerIDs: Set<UUID>, activeControllerLayerIDs: Set<UUID>? = nil) {
        self.id = id
        self.name = name
        self.activeLayerIDs = activeLayerIDs
        self.activeControllerLayerIDs = activeControllerLayerIDs
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        activeLayerIDs = try values.decode(Set<UUID>.self, forKey: .activeLayerIDs)
        activeControllerLayerIDs = try values.decodeIfPresent(Set<UUID>.self, forKey: .activeControllerLayerIDs)
        if values.contains(.activeControllerLayerIDs), decoder.userInfo[.presetFormat9Allowed] as? Bool != true {
            throw DecodingError.dataCorruptedError(forKey: .activeControllerLayerIDs, in: values, debugDescription: "controllerSceneNeedsFormat9")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(activeLayerIDs.sorted { $0.uuidString < $1.uuidString }, forKey: .activeLayerIDs)
        if let controller = activeControllerLayerIDs {
            guard encoder.userInfo[.presetFormat9Allowed] as? Bool == true else { throw PresetFormat9Required("Controller layers in a scene") }
            try values.encode(controller.sorted { $0.uuidString < $1.uuidString }, forKey: .activeControllerLayerIDs)
        }
    }
}

public enum SpatialSceneSwitchAction: Codable, Hashable, Sendable {
    case next
    case previous
    case scene(UUID)
}

/// Gleichrangige Ziele des räumlichen Instruments.
public enum SpatialRoutingTarget: Codable, Hashable, Sendable {
    case midiEffectParameter(stripID: UUID, slotID: UUID, parameter: ArpeggiatorModulationTarget)
    case audioUnitParameter(SpatialAudioUnitParameterTarget)
    /// Noten ausschließlich an das im Kanalzug geladene AU-Instrument.
    case audioUnitNote(channel: UInt8, stripID: UUID)
    case audioUnitAllNotesOff(channel: UInt8, stripID: UUID)
    /// MIDI controls exclusively to the instrument of the selected strip.
    case audioUnitCC(channel: UInt8, controller: UInt8, stripID: UUID)
    case audioUnitProgramChange(channel: UInt8, stripID: UUID)
    case audioUnitPitchBend(channel: UInt8, stripID: UUID)
    case audioUnitChannelPressure(channel: UInt8, stripID: UUID)
    /// Notes exclusively to the selected CoreMIDI output.
    case midiNote(channel: UInt8)
    case midiCC(channel: UInt8, controller: UInt8)
    case midiProgramChange(channel: UInt8)
    case midiPitchBend(channel: UInt8)
    case midiChannelPressure(channel: UInt8)
    case midiAllNotesOff(channel: UInt8)
    /// A measured control-cell.  It is consumed by the runtime and never sent
    /// to MIDI or an audio unit.
    case sceneSwitch(action: SpatialSceneSwitchAction, dwellSeconds: Double)
    case releaseLayer(layerID: UUID)
    case boolean(name: String)
    /// A transient chord variation (VARIATION V2): while its gesture plays, the
    /// named chord layers of the same controller sound in this variation. It
    /// sends nothing and owns no output. Not yet storable (format 11, V3).
    case chordVariation(kind: ChordVariation, targetLayers: [UUID])
    /// A press taps the tempo, like the T key (TAP, format 13). Fired once per
    /// real press on the play queue; it sends nothing and owns no output.
    case tempoTap
    /// The pad vibrates while the layer plays, its strength the layer's value
    /// (BEWEGUNG G3, format 14). Sends no message and owns no sound output.
    case controllerHaptic

    public var isProgramChange: Bool {
        switch self { case .midiProgramChange, .audioUnitProgramChange: return true; default: return false }
    }
    public var controllerNumber: UInt8? {
        switch self { case .midiCC(_, let cc), .audioUnitCC(_, let cc, _): return cc; default: return nil }
    }
    public func withControllerNumber(_ cc: UInt8) -> Self {
        switch self {
        case .midiCC(let ch, _): return .midiCC(channel: ch, controller: cc)
        case .audioUnitCC(let ch, _, let id): return .audioUnitCC(channel: ch, controller: cc, stripID: id)
        default: return self
        }
    }
    /// Retarget the same MIDI message and values between a strip and CoreMIDI.
    public func retargeted(to destination: SpatialRoutingDestination, stripID: UUID) -> Self {
        if self.destination == destination {
            return destination == .audioUnit ? withStripID(stripID) : self
        }
        let channel = midiChannel ?? 0
        switch (self, destination) {
        case (.midiCC(_, let cc), .audioUnit): return .audioUnitCC(channel: channel, controller: cc, stripID: stripID)
        case (.midiProgramChange, .audioUnit): return .audioUnitProgramChange(channel: channel, stripID: stripID)
        case (.midiPitchBend, .audioUnit): return .audioUnitPitchBend(channel: channel, stripID: stripID)
        case (.midiChannelPressure, .audioUnit): return .audioUnitChannelPressure(channel: channel, stripID: stripID)
        case (.midiAllNotesOff, .audioUnit): return .audioUnitAllNotesOff(channel: channel, stripID: stripID)
        case (.audioUnitCC(_, let cc, _), .midi): return .midiCC(channel: channel, controller: cc)
        case (.audioUnitProgramChange, .midi): return .midiProgramChange(channel: channel)
        case (.audioUnitPitchBend, .midi): return .midiPitchBend(channel: channel)
        case (.audioUnitChannelPressure, .midi): return .midiChannelPressure(channel: channel)
        case (.audioUnitAllNotesOff, .midi): return .midiAllNotesOff(channel: channel)
        case (_, .audioUnit): return .audioUnitNote(channel: channel, stripID: stripID)
        case (_, .midi): return .midiNote(channel: channel)
        case (_, .other): return self
        }
    }

    public var isLayerControl: Bool {
        switch self {
        case .sceneSwitch, .releaseLayer: return true
        default: return false
        }
    }

    public var stripID: UUID? {
        switch self {
        case .audioUnitNote(_, let id), .audioUnitAllNotesOff(_, let id), .audioUnitCC(_, _, let id),
             .audioUnitProgramChange(_, let id), .audioUnitPitchBend(_, let id), .audioUnitChannelPressure(_, let id): return id
        case .midiEffectParameter(let id, _, _): return id
        case .audioUnitParameter(let target): return target.stripID
        default: return nil
        }
    }
    public func withStripID(_ id: UUID) -> Self {
        switch self {
        case .audioUnitNote(let channel, _): return .audioUnitNote(channel: channel, stripID: id)
        case .audioUnitAllNotesOff(let channel, _): return .audioUnitAllNotesOff(channel: channel, stripID: id)
        case .audioUnitCC(let ch, let cc, _): return .audioUnitCC(channel: ch, controller: cc, stripID: id)
        case .audioUnitProgramChange(let ch, _): return .audioUnitProgramChange(channel: ch, stripID: id)
        case .audioUnitPitchBend(let ch, _): return .audioUnitPitchBend(channel: ch, stripID: id)
        case .audioUnitChannelPressure(let ch, _): return .audioUnitChannelPressure(channel: ch, stripID: id)
        case .midiEffectParameter(_, let slot, let parameter): return .midiEffectParameter(stripID: id, slotID: slot, parameter: parameter)
        case .audioUnitParameter(var target): target.stripID = id; return .audioUnitParameter(target)
        default: return self
        }
    }

    public var destination: SpatialRoutingDestination {
        switch self {
        case .audioUnitParameter, .audioUnitNote, .audioUnitAllNotesOff, .audioUnitCC,
             .audioUnitProgramChange, .audioUnitPitchBend, .audioUnitChannelPressure:
            return .audioUnit
        case .midiNote, .midiCC, .midiProgramChange, .midiPitchBend, .midiChannelPressure, .midiAllNotesOff:
            return .midi
        case .midiEffectParameter, .sceneSwitch, .releaseLayer, .boolean, .chordVariation, .tempoTap, .controllerHaptic:
            return .other
        }
    }

    public var midiChannel: UInt8? {
        switch self {
        case .audioUnitCC(let channel, _, _), .audioUnitProgramChange(let channel, _),
             .audioUnitPitchBend(let channel, _), .audioUnitChannelPressure(let channel, _),
             .audioUnitNote(let channel, _), .audioUnitAllNotesOff(let channel, _): return channel
        case .midiNote(let channel): return channel
        case .midiCC(let channel, _): return channel
        case .midiProgramChange(let channel): return channel
        case .midiPitchBend(let channel): return channel
        case .midiChannelPressure(let channel): return channel
        case .midiAllNotesOff(let channel): return channel
        case .midiEffectParameter, .audioUnitParameter, .sceneSwitch, .releaseLayer, .boolean, .chordVariation, .tempoTap, .controllerHaptic:
            return nil
        }
    }

    public func withMIDIChannel(_ channel: UInt8) -> SpatialRoutingTarget {
        switch self {
        case .midiEffectParameter: return self
        case .audioUnitParameter(let parameter):
            return .audioUnitParameter(parameter)
        case .audioUnitNote(_, let id):
            return .audioUnitNote(channel: channel, stripID: id)
        case .audioUnitAllNotesOff(_, let id):
            return .audioUnitAllNotesOff(channel: channel, stripID: id)
        case .audioUnitCC(_, let cc, let id): return .audioUnitCC(channel: channel, controller: cc, stripID: id)
        case .audioUnitProgramChange(_, let id): return .audioUnitProgramChange(channel: channel, stripID: id)
        case .audioUnitPitchBend(_, let id): return .audioUnitPitchBend(channel: channel, stripID: id)
        case .audioUnitChannelPressure(_, let id): return .audioUnitChannelPressure(channel: channel, stripID: id)
        case .midiNote:
            return .midiNote(channel: channel)
        case .midiCC(_, let controller):
            return .midiCC(channel: channel, controller: controller)
        case .midiProgramChange: return .midiProgramChange(channel: channel)
        case .midiPitchBend:
            return .midiPitchBend(channel: channel)
        case .midiChannelPressure:
            return .midiChannelPressure(channel: channel)
        case .midiAllNotesOff:
            return .midiAllNotesOff(channel: channel)
        case .sceneSwitch(let action, let dwellSeconds):
            return .sceneSwitch(action: action, dwellSeconds: dwellSeconds)
        case .releaseLayer, .chordVariation, .tempoTap, .controllerHaptic: return self
        case .boolean(let name):
            return .boolean(name: name)
        }
    }
}

public enum SpatialScale: String, Codable, CaseIterable, Sendable {
    case chromatic
    case major
    case naturalMinor
    case majorPentatonic
    case minorPentatonic

    public var semitoneOffsets: [Int] {
        switch self {
        case .chromatic: return Array(0..<12)
        case .major: return [0, 2, 4, 5, 7, 9, 11]
        case .naturalMinor: return [0, 2, 3, 5, 7, 8, 10]
        case .majorPentatonic: return [0, 2, 4, 7, 9]
        case .minorPentatonic: return [0, 3, 5, 7, 10]
        }
    }
}

/// English musical note names for the interface. MIDI note numbers remain the
/// canonical internal representation.
public enum MIDINoteName {
    private static let pitchClasses = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]

    public static func pitchClassName(for note: Int) -> String {
        let clamped = min(max(note, 0), 127)
        return pitchClasses[clamped % 12]
    }

    public static func displayName(for note: Int) -> String {
        let clamped = min(max(note, 0), 127)
        return "\(pitchClassName(for: clamped))\(clamped / 12 - 1)"
    }
}

public enum SpatialChordPreset: String, Codable, CaseIterable, Sendable {
    case major, minor, power, diminished, augmented, suspended2, suspended4
    case dominant7, major7, minor7

    public var displayName: String {
        switch self {
        case .major: return "Major"
        case .minor: return "Minor"
        case .power: return "Power Chord"
        case .diminished: return "Diminished"
        case .augmented: return "Augmented"
        case .suspended2: return "Sus2"
        case .suspended4: return "Sus4"
        case .dominant7: return "Dominant 7"
        case .major7: return "Major 7"
        case .minor7: return "Minor 7"
        }
    }

    public var intervals: [Int] {
        switch self {
        case .major: return [0, 4, 7]
        case .minor: return [0, 3, 7]
        case .power: return [0, 7]
        case .diminished: return [0, 3, 6]
        case .augmented: return [0, 4, 8]
        case .suspended2: return [0, 2, 7]
        case .suspended4: return [0, 5, 7]
        case .dominant7: return [0, 4, 7, 10]
        case .major7: return [0, 4, 7, 11]
        case .minor7: return [0, 3, 7, 10]
        }
    }

    public func notes(root: Int) -> [Int] {
        intervals.map { min(max(root + $0, 0), 127) }
    }
}

public enum SpatialValueCurve: String, Codable, CaseIterable, Sendable {
    case linear
    case easeIn
    case easeOut
}

/// Shared pitches on a musical transition; old documents default to Keep.
public enum SpatialCommonNotes: String, Codable, CaseIterable, Sendable {
    case keep
    case retrigger
}

public enum SpatialNoteTransition: Codable, Equatable, Hashable, Sendable {
    case retrigger
    case legato
    case overlap(milliseconds: Double)
    /// Ton/Akkord bleibt nach Verlassen der Fläche stehen und wird erst
    /// durch den nächsten gehaltenen Klang desselben Kanals ersetzt.
    case holdUntilNext
    /// Each measured cell entry flips its own persistent note ownership.
    case toggle
}

/// Wiederholbare Assistentendefinition. Werte werden daraus am Raster neu
/// berechnet; eine Rasteränderung skaliert daher keine Farben oder MIDI-Werte.
public enum SpatialValueProgram: Codable, Equatable, Sendable {
    case programChange(SpatialProgramChange)
    case constant(Double)
    /// `span` nil = full axis (every document before format 15).
    case continuous(minimum: Double, maximum: Double, directionDegrees: Double, curve: SpatialValueCurve, span: SpatialValueSpan? = nil)
    case scale(rootMIDINote: Int, lowestMIDINote: Int, highestMIDINote: Int, scale: SpatialScale,
               directionDegrees: Double, ascending: Bool, transition: SpatialNoteTransition)
    case randomScale(rootMIDINote: Int, lowestMIDINote: Int, highestMIDINote: Int, scale: SpatialScale,
                     seed: UInt64, transition: SpatialNoteTransition)
    case chord(notes: [Int], velocity: UInt8, transition: SpatialNoteTransition)
    case singleNote(note: Int, velocity: UInt8, transition: SpatialNoteTransition)

    public var supportsToggle: Bool {
        switch self {
        case .singleNote, .chord: return true
        case .scale, .randomScale, .constant, .continuous, .programChange: return false
        }
    }

    /// Compatibility normalization at the load/editor boundary.
    public var replacingUnsupportedToggle: Self {
        switch self {
        case let .scale(root, low, high, scale, direction, ascending, .toggle):
            return .scale(rootMIDINote: root, lowestMIDINote: low, highestMIDINote: high,
                          scale: scale, directionDegrees: direction, ascending: ascending, transition: .retrigger)
        case let .randomScale(root, low, high, scale, seed, .toggle):
            return .randomScale(rootMIDINote: root, lowestMIDINote: low, highestMIDINote: high,
                                scale: scale, seed: seed, transition: .retrigger)
        default: return self
        }
    }
}

public struct SpatialRouting: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var target: SpatialRoutingTarget
    /// Chord spelling independent of inversion bass; absent means the legacy lowest note.
    public var chordRootMIDINote: Int?
    public var program: SpatialValueProgram

    public init(id: UUID = UUID(), target: SpatialRoutingTarget, program: SpatialValueProgram, chordRootMIDINote: Int? = nil) {
        self.id = id
        self.target = target
        self.program = program
        self.chordRootMIDINote = chordRootMIDINote
    }
}

public enum SpatialCellValue: Codable, Equatable, Sendable {
    case programChange(SpatialProgramChange)
    case scalar(Double)
    case note(number: Int, velocity: UInt8)
    case chord(notes: [Int], velocity: UInt8)
    case boolean(Bool)
    case sceneSwitch(action: SpatialSceneSwitchAction)
    case releaseLayer(layerID: UUID)
}

public struct SpatialCellAction: Codable, Equatable, Sendable {
    public var target: SpatialRoutingTarget
    public var value: SpatialCellValue

    public init(target: SpatialRoutingTarget, value: SpatialCellValue) {
        self.target = target
        self.value = value
    }
}
