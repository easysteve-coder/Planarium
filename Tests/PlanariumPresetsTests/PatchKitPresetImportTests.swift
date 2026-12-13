import Foundation
import XCTest
import PlanariumDomain
import PlanariumMusicCore
@testable import PlanariumPresets

/// Point 5 / Studio: a plug-in state taken out of a saved Planarium preset,
/// offline and byte for byte, with the same checks as a state file.
final class PatchKitPresetImportTests: XCTestCase {
    private var directory: URL!
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private var evidence: URL { repo.appendingPathComponent("Tests/PlanariumPresetsTests/Fixtures/EaglePatch") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("PatchKitPresetImportTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    /// A preset as Planarium writes it: two strips, "Keys" with Surge + Eagle delay, "Pad" with Surge.
    private func savedPreset(_ change: ((inout InstrumentPresetV6) -> Void)? = nil) throws -> URL {
        let catalog = directory.appendingPathComponent("source/sounds.json")
        if !FileManager.default.fileExists(atPath: catalog.path) {
            _ = try SoundCatalog.importState(catalog: catalog, state: evidence.appendingPathComponent("surge-default-state.plist"),
                                             alias: "surge.init", role: .instrument, description: "")
            _ = try SoundCatalog.importState(catalog: catalog, state: evidence.appendingPathComponent("delay-eagle-state.plist"),
                                             alias: "apple.delay.eagle", role: .effect, description: "")
        }
        let recipe = ##"{"version":3,"name":"Saved","channels":[{"id":"keys","name":"Keys","instrument":"surge.init","effects":["apple.delay.eagle"]},{"id":"pad","name":"Pad","instrument":"surge.init"}],"playArea":{"type":"rectangle","xMinCm":-100,"xMaxCm":100,"yMinCm":0,"yMaxCm":200},"regions":[{"id":"a","shape":{"type":"circle","radiusCm":10},"transform":{"xCm":0,"yCm":60},"note":"C4","channel":"keys","color":"#4CAF50"},{"id":"b","shape":{"type":"circle","radiusCm":10},"transform":{"xCm":40,"yCm":60},"note":"E4","channel":"pad","color":"#2196F3"}]}"##
        var preset = try PatchCompiler.compile(try PatchKitRecipe.decode(Data(recipe.utf8)), catalog: try SoundCatalog.load(from: catalog)).preset
        change?(&preset)
        let url = directory.appendingPathComponent("Saved-\(UUID().uuidString.prefix(6)).sickpreset.json")
        try PresetDocumentWriter.encode(preset).write(to: url)
        return url
    }
    private var target: URL { directory.appendingPathComponent("studio/sounds.json") }

    func testInstrumentAndEffectComeOutByteForByteByNumberOrName() throws {
        let preset = try savedPreset()
        let before = try Data(contentsOf: preset)
        let organ = try SoundCatalog.importFromPreset(catalog: target, preset: preset, channel: "1", slot: .instrument, alias: "keys.surge", description: "from a saved preset")
        let delay = try SoundCatalog.importFromPreset(catalog: target, preset: preset, channel: "Keys", slot: .insert(1), alias: "keys.delay", description: "")
        XCTAssertEqual(organ.role, .instrument); XCTAssertEqual(delay.role, .effect)
        let catalog = try SoundCatalog.load(from: target)
        XCTAssertEqual(try Data(contentsOf: try catalog.stateURL(for: catalog.entry("keys.surge")!)), try Data(contentsOf: evidence.appendingPathComponent("surge-default-state.plist")))
        XCTAssertEqual(try Data(contentsOf: try catalog.stateURL(for: catalog.entry("keys.delay")!)), try Data(contentsOf: evidence.appendingPathComponent("delay-eagle-state.plist")))
        XCTAssertEqual(try Data(contentsOf: preset), before, "the preset is only read")
        // The imported sounds build again.
        XCTAssertNoThrow(try SoundCatalog.load(from: target).inspectAll().forEach { _ = try $0.1.get() })
    }

    func testClearRefusals() throws {
        let preset = try savedPreset()
        func refuse(_ channel: String, _ slot: SoundCatalog.PresetSlot, _ needle: String, preset url: URL? = nil, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertThrowsError(try SoundCatalog.importFromPreset(catalog: target, preset: url ?? preset, channel: channel, slot: slot, alias: "x\(UUID().uuidString.prefix(4))", description: "")) {
                XCTAssertTrue("\($0)".contains(needle), "“\(needle)” not in \($0)", file: file, line: line)
            }
        }
        refuse("3", .instrument, "channel 3 does not exist — the preset has 2 channel strip(s): 1 \"Keys\", 2 \"Pad\"")
        refuse("Lead", .instrument, "no channel strip is named \"Lead\"")
        refuse("Pad", .insert(1), "channel strip \"Pad\" has 0 effect(s)")
        refuse("Keys", .insert(2), "has 1 effect(s)")
        let twins = try savedPreset { $0.document.channels[1].name = "Keys" }
        refuse("Keys", .instrument, "2 channel strips are named \"Keys\" — give its number instead", preset: twins)
        let empty = try savedPreset { $0.document.channels[1].instrument = nil }
        refuse("2", .instrument, "channel strip \"Pad\" has no instrument", preset: empty)
        // The strip names another plug-in than the stored state belongs to.
        let lying = try savedPreset { $0.document.channels[0].inserts[0].plugin.identity = $0.document.channels[1].instrument!.identity }
        refuse("1", .insert(1), "not imported", preset: lying)
        // The blank factory preset has a strip whose instrument stored no state.
        refuse("1", .instrument, "stores no state for",
               preset: repo.appendingPathComponent("Sources/PlanariumPresets/Resources/Factory 00 Blank Channel.planarium.json"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path), "no refusal wrote a catalog")
    }

    func testTheCommandLine() throws {
        let preset = try savedPreset()
        var out = "", err = ""
        let code = PatchKitCommand.run(["import-preset", "--catalog", target.path, "--preset", preset.path, "--channel", "Pad", "--slot", "instrument", "--alias", "pad.surge"],
                                       out: { out += $0 }, err: { err += $0 })
        XCTAssertEqual(code, 0, err)
        XCTAssertTrue(out.contains("Imported pad.surge (instrument"), out)
        XCTAssertEqual(PatchKitCommand.run(["import-preset", "--catalog", target.path, "--preset", preset.path, "--channel", "Pad", "--slot", "first", "--alias", "q"],
                                           out: { _ in }, err: { err = $0 }), 2)
        XCTAssertTrue(err.contains("--slot must be instrument or an effect number"))
    }
}
