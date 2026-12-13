import Foundation
import XCTest
import PlanariumPresets
@testable import PlanariumPatchAssistant

/// Patch assistant core (point 7, A1): request, strict answer reading, checked frozen proposal.
/// No model, network or key is involved; answers are written here by hand.
final class PatchAssistantTests: XCTestCase {
    private var directory: URL!
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("PatchAssistantTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private func catalog() throws -> SoundCatalog {
        let url = directory.appendingPathComponent("my-sounds/sounds.json")
        let evidence = repo.appendingPathComponent("Tests/PlanariumPresetsTests/Fixtures/EaglePatch")
        if !FileManager.default.fileExists(atPath: url.path) {
            _ = try SoundCatalog.importState(catalog: url, state: evidence.appendingPathComponent("surge-default-state.plist"), alias: "surge.init", role: .instrument, description: "Surge XT default saw")
            _ = try SoundCatalog.importState(catalog: url, state: evidence.appendingPathComponent("delay-eagle-state.plist"), alias: "apple.delay.eagle", role: .effect, description: "Apple delay 25 %")
        }
        return try SoundCatalog.load(from: url)
    }
    private let recipe = ##"{"version":3,"name":"Wish","channels":[{"id":"a","instrument":"surge.init","effects":["apple.delay.eagle"]}],"playArea":{"type":"rectangle","xMinCm":-100,"xMaxCm":100,"yMinCm":0,"yMaxCm":200},"regions":[{"id":"r","shape":{"type":"circle","radiusCm":20},"transform":{"xCm":0,"yCm":80},"notes":["C4","E4","G4"],"channel":"a","color":"#4CAF50","play":{"kind":"notes","transition":"hold"}}]}"##

    /// The bundled guide and examples are the repository's, byte for byte, and the examples build.
    func testTheBundledGuideIsTheKitsAndItsExamplesBuild() throws {
        let guide = try PatchAssistant.Guide.bundled()
        XCTAssertEqual(guide.text, try String(contentsOf: repo.appendingPathComponent("PatchKit/README.md"), encoding: .utf8), "copy PatchKit/README.md into Sources/PlanariumPatchAssistant/Resources/patchkit-guide.md")
        XCTAssertEqual(guide.examples, try ["scenes-and-sweep", "controllers"].map {
            try String(contentsOf: repo.appendingPathComponent("PatchKit/examples/\($0).recipe.json"), encoding: .utf8)
        })
        for example in guide.examples {
            if case .proposal = PatchAssistant.check(answer: example, catalog: try catalog()) {} else { XCTFail("example does not build") }
        }
    }

    func testTheRequestCarriesWishSoundsAndRulesButNothingLocal() throws {
        let request = try PatchAssistant.request(wish: "Ein warmer Akkord in der Mitte", sounds: PatchAssistant.offers(from: try catalog()), guide: try .bundled())
        XCTAssertTrue(request.contains("Ein warmer Akkord in der Mitte"))
        XCTAssertTrue(request.contains("- `surge.init` (instrument): Surge XT default saw"))
        XCTAssertTrue(request.contains("- `apple.delay.eagle` (effect): Apple delay 25 %"))
        XCTAssertTrue(request.contains("exactly one JSON object"))
        XCTAssertFalse(request.contains(directory.path), "no local path")
        XCTAssertFalse(request.contains("my-sounds"), "no catalog folder")
        XCTAssertFalse(request.contains("bplist") || request.contains("<data>"), "no state content")
        XCTAssertThrowsError(try PatchAssistant.request(wish: "  ", sounds: PatchAssistant.offers(from: try catalog()), guide: try .bundled()))
        XCTAssertThrowsError(try PatchAssistant.request(wish: "x", sounds: [], guide: try .bundled()))
    }

    func testTheAnswerIsReadStrictly() throws {
        XCTAssertNoThrow(try PatchAssistant.recipeData(fromAnswer: "  " + recipe + "\n"))
        XCTAssertNoThrow(try PatchAssistant.recipeData(fromAnswer: "Here it is:\n```json\n\(recipe)\n```\nEnjoy."))
        XCTAssertNoThrow(try PatchAssistant.recipeData(fromAnswer: "```\n\(recipe)\n```"))
        func refuse(_ answer: String, _ error: PatchAssistant.AnswerError, line: UInt = #line) {
            XCTAssertThrowsError(try PatchAssistant.recipeData(fromAnswer: answer), line: line) { XCTAssertEqual($0 as? PatchAssistant.AnswerError, error, line: line) }
        }
        refuse("", .empty)
        refuse("I cannot help with that.", .noJSON)
        refuse("```json\n\(recipe)\n```\nor\n```json\n\(recipe)\n```", .severalBlocks)
        refuse("```swift\nlet x = 1\n```", .noJSON)
        refuse("[" + recipe + "]", .noJSON)
        refuse("{\"version\": 3, \"name\": ", .notAnObject)
        refuse("Sure! " + recipe, .noJSON, line: #line)
        refuse(String(repeating: " ", count: PatchAssistant.maximumAnswerBytes + 1), .tooLarge)
    }

    func testACheckedProposalIsFrozenAndRefusalsAreSortedRepairOrLocal() throws {
        let catalog = try catalog()
        guard case .proposal(let proposal) = PatchAssistant.check(answer: recipe, catalog: catalog) else { return XCTFail() }
        let direct = try PatchCompiler.compile(try PatchKitRecipe.decode(Data(recipe.utf8)), catalog: catalog)
        XCTAssertEqual(proposal.presetData, direct.data, "the proposal carries the exact preset bytes")
        XCTAssertEqual(proposal.plan, direct.plan.render())
        XCTAssertTrue(proposal.svg.contains("<svg"))
        XCTAssertEqual(proposal.presetName, "Wish")
        XCTAssertEqual(proposal.skillVersion, PatchAssistant.skillVersion)
        XCTAssertTrue(proposal.catalogFingerprint.hasPrefix("apple.delay.eagle:effect:aufx/dely/appl:"), proposal.catalogFingerprint)
        XCTAssertTrue(proposal.catalogFingerprint.contains(";surge.init:instrument:aumu/SgXT/VmbA:"), proposal.catalogFingerprint)

        // An unknown sound: repairable, in a clean text without local paths.
        guard case .repair(let problems, let request) = PatchAssistant.check(answer: recipe.replacingOccurrences(of: "surge.init", with: "piano"), catalog: catalog) else { return XCTFail() }
        XCTAssertEqual(problems, ["channel \"a\": sound \"piano\" is not available on this Mac"])
        XCTAssertFalse(request.contains("/"), request)
        // A wrong role and a rule of the kit: repairable.
        guard case .repair(let roles, _) = PatchAssistant.check(answer: recipe.replacingOccurrences(of: "\"instrument\":\"surge.init\"", with: "\"instrument\":\"apple.delay.eagle\""), catalog: catalog) else { return XCTFail() }
        XCTAssertEqual(roles, ["channel \"a\": \"apple.delay.eagle\" is an effect, not an instrument"])
        guard case .repair(let rules, _) = PatchAssistant.check(answer: recipe.replacingOccurrences(of: "\"hold\"", with: "\"sometimes\""), catalog: catalog) else { return XCTFail() }
        XCTAssertTrue(rules[0].contains("transition \"sometimes\" is unknown"), "\(rules)")
        let v2 = recipe.replacingOccurrences(of: "\"version\":3", with: "\"version\":2").replacingOccurrences(of: ",\"play\":{\"kind\":\"notes\",\"transition\":\"hold\"}", with: "")
        guard case .repair(let version, _) = PatchAssistant.check(answer: v2, catalog: catalog) else { return XCTFail() }
        XCTAssertEqual(version, ["write recipe version 3 (\"version\": 3)"])
        // Codex A1 B: origin decides, not the wording — recipe problems quoting a slash stay repairable.
        guard case .repair(let slash, _) = PatchAssistant.check(answer: recipe.replacingOccurrences(of: "\"name\":\"Wish\"", with: "\"name\":\"Wish\",\"/extra\":1"), catalog: catalog) else { return XCTFail("an unknown field is the model's to fix") }
        XCTAssertTrue(slash[0].contains("/extra"), "\(slash)")
        guard case .repair = PatchAssistant.check(answer: recipe.replacingOccurrences(of: "\"hold\"", with: "\"/hold\""), catalog: catalog) else { return XCTFail() }
        // A local problem (a state file vanished after the catalog was read): shown here, not sent.
        try FileManager.default.removeItem(at: directory.appendingPathComponent("my-sounds/states/surge.init.plist"))
        guard case .local(let local) = PatchAssistant.check(answer: recipe, catalog: catalog) else { return XCTFail("a missing state file is not the model's to repair") }
        XCTAssertTrue(local.joined().contains("state file"), "\(local)")
    }

    /// Codex A1 A: the fingerprint follows the exact state bytes built in, not their size, and not the catalog order.
    func testTheFingerprintFollowsStateContentNotSizeOrOrder() throws {
        let evidence = repo.appendingPathComponent("Tests/PlanariumPresetsTests/Fixtures/EaglePatch")
        // A second delay state of the same size with one payload byte changed.
        let original = try Data(contentsOf: evidence.appendingPathComponent("delay-eagle-state.plist"))
        var format = PropertyListSerialization.PropertyListFormat.binary
        var dictionary = try XCTUnwrap(try PropertyListSerialization.propertyList(from: original, options: [], format: &format) as? [String: Any])
        var payload = try XCTUnwrap(dictionary["data"] as? Data)
        payload[payload.startIndex] ^= 0x01
        dictionary["data"] = payload
        let changed = try PropertyListSerialization.data(fromPropertyList: dictionary, format: format, options: 0)
        XCTAssertEqual(changed.count, original.count, "same size")
        XCTAssertNotEqual(changed, original)
        let changedURL = directory.appendingPathComponent("changed-delay.plist"); try changed.write(to: changedURL)
        func make(_ name: String, delay: URL, delayFirst: Bool) throws -> SoundCatalog {
            let url = directory.appendingPathComponent("\(name)/sounds.json")
            let surge = { _ = try SoundCatalog.importState(catalog: url, state: evidence.appendingPathComponent("surge-default-state.plist"), alias: "surge.init", role: .instrument, description: "") }
            let echo = { _ = try SoundCatalog.importState(catalog: url, state: delay, alias: "apple.delay.eagle", role: .effect, description: "") }
            if delayFirst { try echo(); try surge() } else { try surge(); try echo() }
            return try SoundCatalog.load(from: url)
        }
        func print(_ catalog: SoundCatalog) -> String? {
            if case .proposal(let p) = PatchAssistant.check(answer: recipe, catalog: catalog) { return p.catalogFingerprint }; return nil
        }
        let a = try XCTUnwrap(print(try make("a", delay: evidence.appendingPathComponent("delay-eagle-state.plist"), delayFirst: false)))
        let b = try XCTUnwrap(print(try make("b", delay: evidence.appendingPathComponent("delay-eagle-state.plist"), delayFirst: true)))
        let c = try XCTUnwrap(print(try make("c", delay: changedURL, delayFirst: false)))
        XCTAssertEqual(a, b, "the catalog order does not matter")
        XCTAssertNotEqual(a, c, "another state of the same size is another fingerprint")
    }
}
