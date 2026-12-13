import XCTest
@testable import PlanariumDataMigration

final class LegacyDataMigrationTests: XCTestCase {
    private var root: URL!
    private var oldDomain: String!
    private var newDomain: String!
    private let defaults = UserDefaults.standard

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("planarium-migration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        oldDomain = "de.planarium.tests.migration.old.\(UUID().uuidString)"
        newDomain = "de.planarium.tests.migration.new.\(UUID().uuidString)"
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: oldDomain)
        defaults.removePersistentDomain(forName: newDomain)
        try? FileManager.default.removeItem(at: root)
    }

    private var old: URL { root.appendingPathComponent("SickPLSMonitor", isDirectory: true) }
    private var new: URL { root.appendingPathComponent("Planarium", isDirectory: true) }

    private func plan() -> LegacyDataMigration.Plan {
        var plan = PlanariumDataMigration.app(support: root)
        plan.oldDomain = oldDomain; plan.newDomain = newDomain
        return plan
    }

    private func write(_ text: String, _ path: String, in base: URL, modified: Date? = nil) throws {
        let url = base.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
    }

    private func read(_ path: String, in base: URL) throws -> String {
        String(decoding: try Data(contentsOf: base.appendingPathComponent(path)), as: UTF8.self)
    }

    private func modified(_ path: String, in base: URL) throws -> Date {
        try FileManager.default.attributesOfItem(atPath: base.appendingPathComponent(path).path)[.modificationDate] as! Date
    }

    func testAFullOldStateMovesBytewiseWithNewExtensionDatesAndSettings() throws {
        let recoveryDate = Date(timeIntervalSince1970: 1_790_000_000)
        try write("{\"preset\":1}", "Presets/My Song.sickpreset.json", in: old)
        try write("{\"recovery\":1}", "Recovery/Recovery.json", in: old, modified: recoveryDate)
        try write("probe", "Controller probes/pad.txt", in: old)
        try write("half", "Presets/.new-1234.tmp", in: old)
        defaults.setPersistentDomain([
            "presetLastName": "My Song", "presetLastSaved": 1_790_000_100.0, "presetRecoveryGeneration": "G1",
            "reopenLastPreset": false, "de.sick.pls.scannerPassword": "pw",
        ], forName: oldDomain)

        guard case let .moved(report) = LegacyDataMigration(plan: plan()).run() else { return XCTFail("not moved") }

        XCTAssertEqual(report.copiedFiles, 3)
        XCTAssertEqual(report.conflicts, [])
        XCTAssertEqual(try read("Presets/My Song.planarium.json", in: new), "{\"preset\":1}")
        XCTAssertFalse(FileManager.default.fileExists(atPath: new.appendingPathComponent("Presets/My Song.sickpreset.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: new.appendingPathComponent("Presets/.new-1234.tmp").path))
        XCTAssertEqual(try read("Recovery/Recovery.json", in: new), "{\"recovery\":1}")
        XCTAssertEqual(try modified("Recovery/Recovery.json", in: new), recoveryDate, "the recovery start decision compares this date")
        XCTAssertEqual(try read("Controller probes/pad.txt", in: new), "probe")
        let domain = try XCTUnwrap(defaults.persistentDomain(forName: newDomain))
        XCTAssertEqual(domain["presetLastName"] as? String, "My Song")
        XCTAssertEqual(domain["presetLastSaved"] as? Double, 1_790_000_100.0)
        XCTAssertEqual(domain["presetRecoveryGeneration"] as? String, "G1", "moving never starts a new generation")
        XCTAssertEqual(domain["reopenLastPreset"] as? Bool, false)
        XCTAssertEqual(domain["de.planarium.scannerPassword"] as? String, "pw")
        XCTAssertNil(domain["de.sick.pls.scannerPassword"])
        // The old state stays as it was.
        XCTAssertEqual(try read("Presets/My Song.sickpreset.json", in: old), "{\"preset\":1}")
        XCTAssertEqual(defaults.persistentDomain(forName: oldDomain)?["presetLastName"] as? String, "My Song")
    }

    func testAnExplicitNewValueWinsAlsoFalseZeroAndEmpty() throws {
        defaults.setPersistentDomain(["reopenLastPreset": true, "count": 4, "name": "old", "only": "old"], forName: oldDomain)
        defaults.setPersistentDomain(["reopenLastPreset": false, "count": 0, "name": ""], forName: newDomain)
        defaults.register(defaults: ["only": "registered"])

        guard case .moved = LegacyDataMigration(plan: plan()).run() else { return XCTFail("not moved") }

        let domain = try XCTUnwrap(defaults.persistentDomain(forName: newDomain))
        XCTAssertEqual(domain["reopenLastPreset"] as? Bool, false)
        XCTAssertEqual(domain["count"] as? Int, 0)
        XCTAssertEqual(domain["name"] as? String, "")
        XCTAssertEqual(domain["only"] as? String, "old", "a registered default is not an explicit value")
    }

    func testAnExistingNewFileIsNeverReplacedAndADifferenceIsNamed() throws {
        try write("old", "Presets/Same.sickpreset.json", in: old)
        try write("old", "Presets/Other.sickpreset.json", in: old)
        try write("old", "Presets/Same.planarium.json", in: new)
        try write("newer", "Presets/Other.planarium.json", in: new)

        guard case let .moved(report) = LegacyDataMigration(plan: plan()).run() else { return XCTFail("not moved") }

        XCTAssertEqual(report.alreadyPresent, 1)
        XCTAssertEqual(report.conflicts, ["Presets/Other.sickpreset.json"])
        XCTAssertEqual(try read("Presets/Other.planarium.json", in: new), "newer")
        XCTAssertNotNil(PlanariumDataMigration.notice(for: .moved(report)))
    }

    func testAnInterruptedMoveResumesWhenTheNewFolderAlreadyExists() throws {
        try write("a", "Presets/A.sickpreset.json", in: old)
        try write("b", "Presets/B.sickpreset.json", in: old)
        try write("a", "Presets/A.planarium.json", in: new) // first run stopped after A, no marker

        guard case let .moved(report) = LegacyDataMigration(plan: plan()).run() else { return XCTFail("not moved") }

        XCTAssertEqual(report.copiedFiles, 1)
        XCTAssertEqual(try read("Presets/B.planarium.json", in: new), "b")
    }

    func testAFailedCopySetsNoMarkerAndTheNextStartFinishes() throws {
        try write("a", "Presets/A.sickpreset.json", in: old)
        try FileManager.default.createDirectory(at: new.appendingPathComponent("Presets"), withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: new.appendingPathComponent("Presets").path)

        let first = LegacyDataMigration(plan: plan()).run()
        guard case .failed = first else { return XCTFail("expected failure, got \(first)") }
        XCTAssertNil(defaults.persistentDomain(forName: newDomain)?[LegacyDataMigration.markerKey])
        XCTAssertNotNil(PlanariumDataMigration.notice(for: first))
        XCTAssertEqual(try read("Presets/A.sickpreset.json", in: old), "a")

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: new.appendingPathComponent("Presets").path)
        guard case .moved = LegacyDataMigration(plan: plan()).run() else { return XCTFail("retry did not finish") }
        XCTAssertEqual(try read("Presets/A.planarium.json", in: new), "a")
    }

    func testTheMoveRunsOnceAndAFreshInstallHasNothingToMove() throws {
        XCTAssertEqual(LegacyDataMigration(plan: plan()).run(), .nothingToMove)
        try write("late", "Presets/Late.sickpreset.json", in: old)
        XCTAssertEqual(LegacyDataMigration(plan: plan()).run(), .alreadyDone)
        XCTAssertFalse(FileManager.default.fileExists(atPath: new.appendingPathComponent("Presets/Late.planarium.json").path))
    }

    func testTheSetupMovesOnlyItsOwnSettingsAndItsWindowFrame() throws {
        var setup = PlanariumDataMigration.setup()
        setup.oldDomain = oldDomain; setup.newDomain = newDomain
        defaults.setPersistentDomain(["NSWindow Frame SickPLSSetupMeasurementWindow": "1 2 3 4"], forName: oldDomain)

        guard case .moved = LegacyDataMigration(plan: setup).run() else { return XCTFail("not moved") }

        XCTAssertEqual(defaults.persistentDomain(forName: newDomain)?["NSWindow Frame PlanariumScannerSetupMeasurementWindow"] as? String, "1 2 3 4")
        XCTAssertTrue(setup.folders.isEmpty)
    }

    // Start gate (Codex RENAME A): a failed move never reaches the normal start.
    func testAFailedMoveStopsTheStartUntilARetrySucceedsOrThePersonQuits() throws {
        try write("a", "Presets/A.sickpreset.json", in: old)
        try write("b", "Presets/B.sickpreset.json", in: old)
        defaults.setPersistentDomain(["presetLastName": "A"], forName: oldDomain)
        let presets = new.appendingPathComponent("Presets")
        try FileManager.default.createDirectory(at: presets, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: presets.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: presets.path) }

        var asked: [String] = []
        let quit = PlanariumDataMigration.gate(run: { LegacyDataMigration(plan: self.plan()).run() }, retry: { asked.append($0); return false })
        XCTAssertEqual(quit, .quit)
        XCTAssertEqual(asked.count, 1)
        XCTAssertNil(defaults.persistentDomain(forName: newDomain), "nothing was taken over or marked before the person quit")

        var attempts = 0
        let resumed = PlanariumDataMigration.gate(run: { LegacyDataMigration(plan: self.plan()).run() }, retry: { _ in
            attempts += 1
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: presets.path) // the person fixed it
            return true
        })
        XCTAssertEqual(resumed, .start(notice: nil))
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(try read("Presets/A.planarium.json", in: new), "a")
        XCTAssertEqual(try read("Presets/B.planarium.json", in: new), "b")
        XCTAssertEqual(defaults.persistentDomain(forName: newDomain)?["presetLastName"] as? String, "A")
    }

    func testASuccessfulMoveStartsWithoutAskingAndCarriesTheConflictNotice() throws {
        try write("old", "Presets/X.sickpreset.json", in: old)
        try write("new", "Presets/X.planarium.json", in: new)
        let gate = PlanariumDataMigration.gate(run: { LegacyDataMigration(plan: self.plan()).run() }, retry: { _ in XCTFail("asked"); return false })
        guard case let .start(notice) = gate else { return XCTFail("did not start") }
        XCTAssertTrue(notice?.contains("Presets/X.sickpreset.json") == true)
    }
}
