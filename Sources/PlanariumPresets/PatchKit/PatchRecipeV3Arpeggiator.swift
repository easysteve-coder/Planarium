import Foundation
import PlanariumDomain
import PlanariumMusicCore

/// Version 3 (W2b): a channel may carry the product's arpeggiator, the MIDI
/// effect before its instrument. Notes of the channel then play as an
/// arpeggio; a control with target `{"arpeggiator": "rate|octaves|gate|swing|velocity"}`
/// steers it live (the stored settings stay). Values as in the product editor:
/// octaves 1–4, gate 10–100 %, swing 0–75 %, velocity 0 (keep the played one) or 1–127.
extension PatchRecipeV3 {
    struct ChannelV3Wire: Decodable {
        let value: PatchRecipe.Channel
        init(from decoder: Decoder) throws {
            let values = try PatchJSON.strictContainer(decoder, allowed: ["id", "name", "instrument", "effects", "levelDb", "arpeggiator"])
            value = PatchRecipe.Channel(
                id: try values.field(String.self, "id"),
                name: try values.optionalField(String.self, "name"),
                instrument: try values.field(String.self, "instrument"),
                effects: try values.optionalField([String].self, "effects") ?? [],
                levelDb: try values.optionalField(Double.self, "levelDb") ?? PatchKitLimits.defaultLevelDecibels,
                arpeggiator: try values.optionalField(ArpeggiatorWire.self, "arpeggiator")?.value)
        }
    }
    private struct ArpeggiatorWire: Decodable {
        let value: ArpeggiatorEffect
        init(from decoder: Decoder) throws {
            let values = try PatchJSON.strictContainer(decoder, allowed: ["direction", "rate", "octaves", "gate", "swing", "velocity", "syncToBeat"])
            var arp = ArpeggiatorEffect()
            if let text = try values.optionalField(String.self, "direction") {
                guard let direction = ArpeggiatorEffect.Direction(rawValue: text) else {
                    throw PatchKitError("arpeggiator direction \"\(text)\" is unknown — use \(ArpeggiatorEffect.Direction.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", "))")
                }
                arp.direction = direction
            }
            if let text = try values.optionalField(String.self, "rate") {
                guard let rate = ArpeggiatorEffect.Rate(rawValue: text) else {
                    throw PatchKitError("arpeggiator rate \"\(text)\" is unknown — use \(ArpeggiatorEffect.Rate.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", "))")
                }
                arp.rate = rate
            }
            arp.octaves = try values.optionalField(Int.self, "octaves") ?? arp.octaves
            arp.gate = try values.optionalField(Double.self, "gate") ?? arp.gate
            arp.swing = try values.optionalField(Double.self, "swing") ?? arp.swing
            arp.velocity = try values.optionalField(Int.self, "velocity") ?? arp.velocity
            arp.syncToBeat = try values.optionalField(Bool.self, "syncToBeat") ?? arp.syncToBeat
            value = arp
        }
    }

    func arpeggiatorProblems() -> [String] {
        channels.compactMap { channel -> String? in
            guard let arp = channel.arpeggiator else { return nil }
            var wrong: [String] = []
            if !(1...4).contains(arp.octaves) { wrong.append("octaves \(arp.octaves) (1–4)") }
            if !arp.gate.isFinite || !(10...100).contains(arp.gate) { wrong.append("gate \(arp.gate) (10–100 %)") }
            if !arp.swing.isFinite || !(0...75).contains(arp.swing) { wrong.append("swing \(arp.swing) (0–75 %)") }
            if !(0...127).contains(arp.velocity) { wrong.append("velocity \(arp.velocity) (0 keeps the played one, 1–127)") }
            return wrong.isEmpty ? nil : "channel \"\(channel.id)\" arpeggiator: " + wrong.joined(separator: ", ")
        }
    }

    static func arpeggiatorText(_ arp: ArpeggiatorEffect) -> String {
        "arpeggiator \(arp.direction.rawValue) \(arp.rate.rawValue) · \(arp.octaves) oct · gate \(PatchNumber.text(arp.gate)) % · swing \(PatchNumber.text(arp.swing)) % · "
            + (arp.velocity == 0 ? "played velocity" : "velocity \(arp.velocity)") + (arp.syncToBeat ? " · on the beat" : "")
    }
}
