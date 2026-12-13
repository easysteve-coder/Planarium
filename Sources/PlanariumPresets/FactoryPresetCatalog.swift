import Foundation

/// What a preset is about, for the grouped preset menu (owner 18.11.2026).
public enum PresetCategory: String, Codable, CaseIterable, Sendable {
    case firstSteps, harmony, soundscapes, rhythm, scenePieces, controller, templates

    public var title: String {
        switch self {
        case .firstSteps: return "First Steps"
        case .harmony: return "Harmony"
        case .soundscapes: return "Soundscapes & Filters"
        case .rhythm: return "Rhythm & Arpeggio"
        case .scenePieces: return "Scene Pieces"
        case .controller: return "Controller"
        case .templates: return "Templates"
        }
    }
}

/// Which input a preset is played with.
public enum PresetSource: String, Codable, CaseIterable, Sendable {
    case scanner, controller, both

    public var title: String {
        switch self {
        case .scanner: return "Scanner"
        case .controller: return "Controller"
        case .both: return "Scanner + Controller"
        }
    }
}

/// The menu filter: a preset for both inputs shows under either input.
public enum PresetSourceFilter: String, CaseIterable, Sendable {
    case all, scanner, controller

    public var title: String {
        switch self {
        case .all: return "All presets"
        case .scanner: return "Scanner presets"
        case .controller: return "Controller presets"
        }
    }

    public func admits(_ source: PresetSource?) -> Bool {
        switch (self, source) {
        case (.all, _), (_, nil), (_, .both?): return true
        case (.scanner, let value?): return value == .scanner
        case (.controller, let value?): return value == .controller
        }
    }
}

/// Category and input of every factory preset, beside the preset files. The
/// files keep their format; only the menu reads this catalog.
public struct FactoryPresetCatalog: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let name: String
        public let category: PresetCategory
        public let source: PresetSource
        public init(name: String, category: PresetCategory, source: PresetSource) {
            self.name = name; self.category = category; self.source = source
        }
    }

    /// A catalog of another schema version is never interpreted as this one.
    public struct UnsupportedVersion: Error, Equatable, CustomStringConvertible {
        public let version: Int
        public var description: String { "unsupported catalog version \(version)" }
    }

    public enum Problem: Error, Equatable, CustomStringConvertible {
        case duplicate(String)
        case missingFile(String)
        case uncatalogued(String)

        public var description: String {
            switch self {
            case .duplicate(let name): return "\"\(name)\" is listed twice"
            case .missingFile(let name): return "\"\(name)\" has no preset file"
            case .uncatalogued(let name): return "\"\(name)\" has no category"
            }
        }
    }

    public static let currentVersion = 1
    public let version: Int
    /// In menu order within each category.
    public let entries: [Entry]

    public init(entries: [Entry]) { version = Self.currentVersion; self.entries = entries }

    public func entry(named name: String) -> Entry? { entries.first { $0.name == name } }

    /// Everything that does not fit the preset files; empty when the catalog is complete.
    public func problems(presetNames: [String]) -> [Problem] {
        var found: [Problem] = []
        var seen = Set<String>()
        for entry in entries where !seen.insert(entry.name).inserted { found.append(.duplicate(entry.name)) }
        let files = Set(presetNames)
        found += entries.map(\.name).filter { !files.contains($0) }.map(Problem.missingFile)
        found += presetNames.filter { !seen.contains($0) }.sorted().map(Problem.uncatalogued)
        return found
    }

    /// Decodes without trapping: an unreadable catalog or another schema version
    /// is a failure, and the menu stays uncategorised.
    public static func read(_ data: Data) -> Result<FactoryPresetCatalog, Error> {
        Result {
            let value = try JSONDecoder().decode(FactoryPresetCatalog.self, from: data)
            guard value.version == currentVersion else { throw UnsupportedVersion(version: value.version) }
            return value
        }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// One line of the preset menu: `identity` loads, `title` is shown.
public struct PresetMenuEntry: Equatable, Sendable {
    public let identity: String
    public let title: String
    public let source: PresetSource?
    public init(identity: String, title: String, source: PresetSource?) {
        self.identity = identity; self.title = title; self.source = source
    }
}

/// A titled group of the preset menu (a category, the owner's presets, or "Other").
public struct PresetMenuSection: Equatable, Sendable {
    public let title: String
    public let entries: [PresetMenuEntry]
    public init(title: String, entries: [PresetMenuEntry]) { self.title = title; self.entries = entries }

    /// Factory presets grouped by category in catalog order, uncatalogued factory
    /// presets under "Other", then the owner's presets. The filter hides factory
    /// presets of the other input only; the owner's presets always show.
    public static func sections(names: [String], factoryName: (String) -> String?, catalog: FactoryPresetCatalog?,
                                filter: PresetSourceFilter) -> [PresetMenuSection] {
        var byCategory: [PresetCategory: [(order: Int, entry: PresetMenuEntry)]] = [:]
        var other: [PresetMenuEntry] = [], own: [PresetMenuEntry] = []
        for identity in names {
            guard let factory = factoryName(identity) else {
                own.append(.init(identity: identity, title: identity, source: nil)); continue
            }
            if let index = catalog?.entries.firstIndex(where: { $0.name == factory }), let entry = catalog?.entries[index] {
                guard filter.admits(entry.source) else { continue }
                byCategory[entry.category, default: []].append((index, .init(identity: identity, title: factory, source: entry.source)))
            } else {
                other.append(.init(identity: identity, title: factory, source: nil))
            }
        }
        var result = PresetCategory.allCases.compactMap { category -> PresetMenuSection? in
            guard let items = byCategory[category], !items.isEmpty else { return nil }
            return .init(title: category.title, entries: items.sorted { $0.order < $1.order }.map(\.entry))
        }
        if !other.isEmpty { result.append(.init(title: "Other", entries: other)) }
        if !own.isEmpty { result.append(.init(title: "My Presets", entries: own)) }
        return result
    }
}
