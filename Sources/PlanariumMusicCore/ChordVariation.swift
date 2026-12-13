import Foundation

/// The harmonic meaning of a stored chord, given explicitly by its author: the
/// pitch notes alone never decide it (C–E–G may be I in C, IV in G or V in F,
/// and an inverted voicing's lowest note is not its root). Only a chord that is
/// the target of a variation needs it; every other chord plays as before.
public struct ChordContext: Codable, Equatable, Hashable, Sendable {
    /// Pitch class 0…11 of the harmonic root (0 = C).
    public var root: Int
    /// Key for diatonic variations: tonic pitch class and a seven-step scale.
    public var key: ChordKey?
    public init(root: Int, key: ChordKey? = nil) { self.root = root; self.key = key }
    private enum CodingKeys: String, CodingKey { case root, key }
    /// Pitch classes 0…11 and, with a key, a seven-step scale. One rule for
    /// compiling, writing and reading, referenced by a variation or not.
    public var isValid: Bool { (0...11).contains(root) && (key?.isValid ?? true) }
    public func encode(to encoder: Encoder) throws {
        guard isValid else { throw EncodingError.invalidValue(self, .init(codingPath: encoder.codingPath, debugDescription: "invalidChordContext")) }
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(root, forKey: .root)
        try values.encodeIfPresent(key, forKey: .key)
    }
    /// A stored context is checked on reading, referenced or not.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        root = try values.decode(Int.self, forKey: .root)
        key = try values.decodeIfPresent(ChordKey.self, forKey: .key)
        guard isValid else { throw DecodingError.dataCorruptedError(forKey: .root, in: values, debugDescription: "invalidChordContext") }
    }
}

public struct ChordKey: Codable, Equatable, Hashable, Sendable {
    public var tonic: Int
    public var scale: SpatialScale
    public init(tonic: Int, scale: SpatialScale) { self.tonic = tonic; self.scale = scale }
    private enum CodingKeys: String, CodingKey { case tonic, scale }
    public var isValid: Bool { (0...11).contains(tonic) && scale.semitoneOffsets.count == 7 }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        tonic = try values.decode(Int.self, forKey: .tonic)
        scale = try values.decode(SpatialScale.self, forKey: .scale)
        guard isValid else { throw DecodingError.dataCorruptedError(forKey: .tonic, in: values, debugDescription: "invalidChordKey") }
    }
}

/// A transient musical variation of a chord (Owner 20.11.2026, VARIATION): a
/// gesture lays it over the stored base form for as long as it lasts; the base
/// form itself never changes. Each kind is a named contract, never a guess:
/// - `sus4`: the third (minor or major) becomes the perfect fourth above the root;
/// - `diatonicSeventh`: adds the key's seventh above the root (Cmaj7, G7, Am7 in C);
/// - `inversion1` / `inversion2`: the third / fifth becomes the lowest voice,
///   voices below it move up whole octaves; the harmonic root stays.
public enum ChordVariation: String, Codable, CaseIterable, Sendable {
    case sus4
    case diatonicSeventh
    case inversion1
    case inversion2

    public var title: String {
        switch self {
        case .sus4: return "sus4"
        case .diatonicSeventh: return "7"
        case .inversion1: return "1st inversion"
        case .inversion2: return "2nd inversion"
        }
    }

    /// Whether this kind needs the key in the context.
    public var needsKey: Bool { self == .diatonicSeventh }

    /// The varied pitches, always built from the base form (never from an
    /// already varied set, so repeated reports cannot drift). Sorted, unique.
    public func applied(to base: [Int], context: ChordContext) throws -> [Int] {
        let pitches = Array(Set(base)).sorted()
        guard !pitches.isEmpty, pitches.allSatisfy({ (0...127).contains($0) }) else { throw ChordVariationError.invalidChord }
        guard (0...11).contains(context.root) else { throw ChordVariationError.invalidContext }
        func interval(_ note: Int) -> Int { ((note - context.root) % 12 + 12) % 12 }
        guard pitches.contains(where: { interval($0) == 0 }) else { throw ChordVariationError.rootMissing }
        let thirds = Set(pitches.map(interval).filter { $0 == 3 || $0 == 4 })
        let result: [Int]
        switch self {
        case .sus4:
            guard thirds.count == 1 else { throw ChordVariationError.thirdMissing }
            result = pitches.map { thirds.contains(interval($0)) ? $0 + (5 - interval($0)) : $0 }
        case .diatonicSeventh:
            guard let key = context.key else { throw ChordVariationError.needsKey }
            let steps = key.scale.semitoneOffsets
            guard steps.count == 7, (0...11).contains(key.tonic) else { throw ChordVariationError.invalidContext }
            let classes = steps.map { (key.tonic + $0) % 12 }
            guard let degree = classes.firstIndex(of: context.root) else { throw ChordVariationError.rootNotInKey }
            let seventh = ((classes[(degree + 6) % 7] - context.root) % 12 + 12) % 12
            let lowestRoot = pitches.first { interval($0) == 0 }!
            result = pitches + [lowestRoot + seventh]
        case .inversion1, .inversion2:
            let wanted: Set<Int> = self == .inversion1 ? thirds : [7]
            guard self == .inversion2 || thirds.count == 1 else { throw ChordVariationError.thirdMissing }
            guard let bass = pitches.first(where: { wanted.contains(interval($0)) }) else {
                throw self == .inversion1 ? ChordVariationError.thirdMissing : ChordVariationError.fifthMissing
            }
            result = pitches.map { note in
                guard note < bass else { return note }
                return note + 12 * Int(((Double(bass - note)) / 12).rounded(.up))
            }
        }
        let unique = Array(Set(result)).sorted()
        guard unique.allSatisfy({ (0...127).contains($0) }) else { throw ChordVariationError.outOfRange }
        return unique
    }
}

public enum ChordVariationError: Error, Equatable, Sendable {
    case invalidChord, invalidContext, rootMissing, thirdMissing, fifthMissing, needsKey, rootNotInKey, outOfRange
}
