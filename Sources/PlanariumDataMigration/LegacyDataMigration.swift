import Foundation

/// One-time move of the user's data from the names the program carried before
/// it was called Planarium (21.11.2026).
///
/// Contract:
/// - The old data stays untouched as a backup; nothing is moved or deleted.
/// - Files are copied one by one into the new folder. An existing target file is
///   never replaced: equal bytes count as already moved, different bytes are a
///   named conflict and the new file wins. Each copy is written to a hidden side
///   file and published under its final name by a hard link, so an interrupted
///   run leaves either the whole file or none. The modification date of the
///   source is kept (the recovery start decision compares it with
///   `presetLastSaved`).
/// - Settings come from the old persistent domain: every key the new persistent
///   domain does not hold explicitly is taken over (renamed keys under their
///   new name); an explicit new value always wins, also `false`, `0` or `""`.
///   Registered defaults are never consulted.
/// - The success marker is written last and only when every file and the
///   settings were taken over. After a failure the next start resumes; the
///   steps are idempotent.
///
/// The migration is started only by the two app entry points, never by a
/// module import, a test or a command line tool; every location is injected.
public struct LegacyDataMigration {
    public struct Plan {
        public var oldDomain: String
        public var newDomain: String
        /// Pairs of (old folder, new folder); `nil` for a process without files.
        public var folders: [(old: URL, new: URL)]
        /// Old setting key → new setting key.
        public var renamedKeys: [String: String]
        /// Old file name → new file name (e.g. preset extension).
        public var renamedFile: (String) -> String
        public var markerKey: String

        public init(oldDomain: String, newDomain: String, folders: [(old: URL, new: URL)],
                    renamedKeys: [String: String] = [:], renamedFile: @escaping (String) -> String = { $0 },
                    markerKey: String = LegacyDataMigration.markerKey) {
            self.oldDomain = oldDomain; self.newDomain = newDomain; self.folders = folders
            self.renamedKeys = renamedKeys; self.renamedFile = renamedFile; self.markerKey = markerKey
        }
    }

    public struct Report: Equatable {
        public var copiedFiles = 0
        public var alreadyPresent = 0
        public var takenSettings = 0
        /// Relative paths whose new file differs from the old one; the new one was kept.
        public var conflicts: [String] = []
    }

    public enum Outcome: Equatable {
        /// Marker present: the move ran before.
        case alreadyDone
        /// Nothing old was found; the marker is set.
        case nothingToMove
        case moved(Report)
        /// Nothing marked; the next start resumes. The old data is unchanged.
        case failed(String, Report)
    }

    public static let markerKey = "planarium.legacyDataMigration"
    public static let markerValue = 1

    public let plan: Plan
    private let fileManager: FileManager
    private let defaults: UserDefaults

    public init(plan: Plan, fileManager: FileManager = .default, defaults: UserDefaults = .standard) {
        self.plan = plan; self.fileManager = fileManager; self.defaults = defaults
    }

    public func run() -> Outcome {
        let current = defaults.persistentDomain(forName: plan.newDomain) ?? [:]
        if (current[plan.markerKey] as? Int) == Self.markerValue { return .alreadyDone }
        var report = Report()
        var foundOld = false
        for folder in plan.folders where fileManager.fileExists(atPath: folder.old.path) {
            foundOld = true
            do { try copyTree(from: folder.old, to: folder.new, relative: "", report: &report) }
            catch { return .failed(describe(error), report) }
        }
        let old = defaults.persistentDomain(forName: plan.oldDomain) ?? [:]
        if !old.isEmpty { foundOld = true }
        // Re-read: the files step may have taken time, a running instance may have written.
        var merged = defaults.persistentDomain(forName: plan.newDomain) ?? [:]
        for (key, value) in old {
            let target = plan.renamedKeys[key] ?? key
            guard target != plan.markerKey, merged[target] == nil else { continue }
            merged[target] = value; report.takenSettings += 1
        }
        merged[plan.markerKey] = Self.markerValue
        defaults.setPersistentDomain(merged, forName: plan.newDomain)
        guard (defaults.persistentDomain(forName: plan.newDomain)?[plan.markerKey] as? Int) == Self.markerValue else {
            return .failed("The settings could not be written.", report)
        }
        return foundOld ? .moved(report) : .nothingToMove
    }

    private func copyTree(from source: URL, to target: URL, relative: String, report: inout Report) throws {
        try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        let entries = try fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = entry.lastPathComponent
            if name.hasPrefix(".") { continue } // side files of an interrupted writer, Finder metadata
            let values = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { continue }
            let path = relative.isEmpty ? name : relative + "/" + name
            if values.isDirectory == true {
                try copyTree(from: entry, to: target.appendingPathComponent(name, isDirectory: true), relative: path, report: &report)
                continue
            }
            let destination = target.appendingPathComponent(plan.renamedFile(name))
            if fileManager.fileExists(atPath: destination.path) {
                if fileManager.contentsEqual(atPath: entry.path, andPath: destination.path) { report.alreadyPresent += 1 }
                else { report.conflicts.append(path) }
                continue
            }
            let side = target.appendingPathComponent(".migration-\(UUID().uuidString).tmp")
            defer { try? fileManager.removeItem(at: side) }
            try fileManager.copyItem(at: entry, to: side)
            if let date = try fileManager.attributesOfItem(atPath: entry.path)[.modificationDate] as? Date {
                try fileManager.setAttributes([.modificationDate: date], ofItemAtPath: side.path)
            }
            if Darwin.link(side.path, destination.path) == 0 { report.copiedFiles += 1; continue }
            let code = errno
            guard code == EEXIST else { throw MigrationError.link(path, String(cString: strerror(code))) }
            // Another writer took the name meanwhile: the new file wins.
            if fileManager.contentsEqual(atPath: entry.path, andPath: destination.path) { report.alreadyPresent += 1 }
            else { report.conflicts.append(path) }
        }
    }

    private enum MigrationError: Error { case link(String, String) }

    private func describe(_ error: Error) -> String {
        if case let MigrationError.link(path, reason) = error { return "\(path): \(reason)" }
        return (error as NSError).localizedDescription
    }
}

/// The concrete moves of the two programs.
public enum PlanariumDataMigration {
    public static let legacyPresetExtension = ".sickpreset.json"
    public static let presetExtension = ".planarium.json"

    public static func applicationSupport(_ fileManager: FileManager = .default) -> URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
    }

    /// Planarium: presets (with the new extension), recovery, controller probes and settings.
    public static func app(support: URL = applicationSupport()) -> LegacyDataMigration.Plan {
        .init(oldDomain: "de.sick.pls.monitor", newDomain: "de.planarium.app",
              folders: [(support.appendingPathComponent("SickPLSMonitor", isDirectory: true),
                         support.appendingPathComponent("Planarium", isDirectory: true))],
              renamedKeys: ["de.sick.pls.scannerPassword": "de.planarium.scannerPassword"],
              renamedFile: { name in
                  name.hasSuffix(legacyPresetExtension)
                      ? String(name.dropLast(legacyPresetExtension.count)) + presetExtension : name
              })
    }

    /// Scanner setup: settings only (it keeps no files).
    public static func setup() -> LegacyDataMigration.Plan {
        .init(oldDomain: "de.sick.pls.setup", newDomain: "de.planarium.setup", folders: [],
              renamedKeys: ["NSWindow Frame SickPLSSetupMeasurementWindow": "NSWindow Frame PlanariumScannerSetupMeasurementWindow"])
    }

    public enum StartGate: Equatable {
        /// Data is complete under the new names; show `notice` once after launch.
        case start(notice: String?)
        /// The move failed and the person chose to quit. Nothing may start.
        case quit
    }

    /// The start decision of both programs, taken before any model, store or
    /// setting is read: a failed move never lets the program run on a partial
    /// new state. `retry` shows the reason and returns `true` for another try.
    public static func gate(run: () -> LegacyDataMigration.Outcome, retry: (String) -> Bool) -> StartGate {
        while true {
            let outcome = run()
            guard case .failed = outcome else { return .start(notice: notice(for: outcome)) }
            guard retry(notice(for: outcome) ?? "") else { return .quit }
        }
    }

    /// The text shown once after the move, or `nil` when there is nothing to say.
    public static func notice(for outcome: LegacyDataMigration.Outcome) -> String? {
        switch outcome {
        case .alreadyDone, .nothingToMove: return nil
        case let .moved(report):
            guard !report.conflicts.isEmpty else { return nil }
            return "Your data was moved to the new Planarium folder. These files already existed there and were kept; the old versions remain in the SickPLSMonitor folder: "
                + report.conflicts.joined(separator: ", ")
        case let .failed(reason, _):
            return "Moving your data to the new Planarium folder did not finish (\(reason)). Your old data is unchanged in the SickPLSMonitor folder; nothing else was changed."
        }
    }
}
