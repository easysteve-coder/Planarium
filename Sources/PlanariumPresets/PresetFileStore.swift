import Foundation

/// Fehler der Ablage -- benannt, nie still.
public enum PresetStoreError: Error, Equatable {
    /// Nur Buchstaben, Ziffern, Leerzeichen, `-` und `_`, 1…64 Zeichen.
    case invalidName(String)
    case notFound(String)
    case ioFailed(String)
}

/// Die Preset-Ablage: eine Datei je Preset, **atomar** geschrieben
/// (`Data.write(.atomic)`: erst vollständig in eine Nebendatei, dann
/// umbenannt). Ein abgebrochener Schreibvorgang hinterlässt nie ein
/// halbes Preset.
///
/// Standardort: `~/Library/Application Support/Planarium/Presets`.
/// Tests geben ein eigenes Verzeichnis.
///
/// Neue Dateien heißen `<Name>.planarium.json`. Dateien mit der früheren
/// Endung `.sickpreset.json` werden weiter gelesen: ein Name erscheint
/// einmal, die neue Endung hat Vorrang, Speichern schreibt die neue Endung
/// und räumt die alte desselben Namens weg, Löschen entfernt beide, und
/// `saveNew` betrachtet einen Namen mit alter Datei als belegt.
public final class PresetFileStore {
    public static let fileExtension = "planarium.json"
    public static let legacyFileExtension = "sickpreset.json"
    /// Strips either extension from a file name, or returns `nil`.
    public static func presetName(ofFile fileName: String) -> String? {
        for ext in [fileExtension, legacyFileExtension] where fileName.hasSuffix(".\(ext)") {
            return String(fileName.dropLast(ext.count + 1))
        }
        return nil
    }

    public let directory: URL
    private let fileManager: FileManager

    public init(directory: URL, fileManager: FileManager = .default) {
        self.directory = directory
        self.fileManager = fileManager
    }

    /// Die Standardablage im Application-Support-Verzeichnis des Nutzers.
    public static func standard(fileManager: FileManager = .default) -> PresetFileStore {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return PresetFileStore(directory: base.appendingPathComponent("Planarium/Presets", isDirectory: true), fileManager: fileManager)
    }

    public static func isValidName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 64 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        return name.unicodeScalars.allSatisfy { allowed.contains($0) } && name.trimmingCharacters(in: .whitespaces) == name
    }

    public func url(for name: String) throws -> URL {
        guard Self.isValidName(name) else { throw PresetStoreError.invalidName(name) }
        return directory.appendingPathComponent("\(name).\(Self.fileExtension)")
    }

    private func legacyURL(for name: String) -> URL {
        directory.appendingPathComponent("\(name).\(Self.legacyFileExtension)")
    }

    /// The file that holds `name`: the new extension first, then the old one.
    private func existingURL(for name: String) throws -> URL? {
        let current = try url(for: name)
        if fileManager.fileExists(atPath: current.path) { return current }
        let legacy = legacyURL(for: name)
        return fileManager.fileExists(atPath: legacy.path) ? legacy : nil
    }

    /// Alle Presetnamen, alphabetisch.
    public func list() throws -> [String] {
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        do {
            let names = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .compactMap { Self.presetName(ofFile: $0.lastPathComponent) }
                .filter(Self.isValidName)
            return Set(names).sorted()
        } catch {
            throw PresetStoreError.ioFailed(String(describing: error))
        }
    }

    public func save(_ data: Data, as name: String) throws {
        let target = try url(for: name)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
        } catch {
            throw PresetStoreError.ioFailed(String(describing: error))
        }
        // The new file now holds the name; an old one would only reappear after a delete.
        try? fileManager.removeItem(at: legacyURL(for: name))
    }

    /// Creates a new preset file and never replaces one: the bytes are written
    /// in full to a hidden side file, then hard-linked under the target name,
    /// which the file system refuses if the name exists — also when another
    /// writer took it a moment ago. `false` = the name is taken, nothing changed.
    public func saveNew(_ data: Data, as name: String) throws -> Bool {
        let target = try url(for: name)
        if fileManager.fileExists(atPath: legacyURL(for: name).path) { return false }
        let side = directory.appendingPathComponent(".new-\(UUID().uuidString).tmp")
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: side, options: .atomic)
        } catch {
            throw PresetStoreError.ioFailed(String(describing: error))
        }
        defer { try? fileManager.removeItem(at: side) }
        if Darwin.link(side.path, target.path) == 0 { return true }
        let code = errno
        if code == EEXIST { return false }
        throw PresetStoreError.ioFailed(String(cString: strerror(code)))
    }

    public func load(_ name: String) throws -> Data {
        guard let source = try existingURL(for: name) else { throw PresetStoreError.notFound(name) }
        do {
            return try Data(contentsOf: source)
        } catch {
            throw PresetStoreError.ioFailed(String(describing: error))
        }
    }

    public func delete(_ name: String) throws {
        let targets = [try url(for: name), legacyURL(for: name)].filter { fileManager.fileExists(atPath: $0.path) }
        guard !targets.isEmpty else { throw PresetStoreError.notFound(name) }
        do {
            for target in targets { try fileManager.removeItem(at: target) }
        } catch {
            throw PresetStoreError.ioFailed(String(describing: error))
        }
    }
}
