import Foundation
import XCTest
@testable import PlanariumDomain
import PlanariumMusicCore
@testable import PlanariumPresets

/// Patch Construction Kit v3 (point 4, W2): play kinds, controls incl. an
/// insert parameter, scenes with a start scene, the central writer.
final class PatchKitV3Tests: XCTestCase {
    private var directory: URL!
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private var evidence: URL { repo.appendingPathComponent("Tests/PlanariumPresetsTests/Fixtures/EaglePatch") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("PatchKitV3Tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private var cachedCatalog: URL?
    private func makeCatalog() throws -> URL {
        if let cachedCatalog { return cachedCatalog }
        let catalog = directory.appendingPathComponent("catalog/sounds.json")
        _ = try SoundCatalog.importState(catalog: catalog, state: evidence.appendingPathComponent("surge-default-state.plist"),
                                         alias: "surge.init", role: .instrument, description: "demo")
        _ = try SoundCatalog.importState(catalog: catalog, state: evidence.appendingPathComponent("delay-eagle-state.plist"),
                                         alias: "apple.delay.eagle", role: .effect, description: "measured")
        cachedCatalog = catalog
        return catalog
    }
    private func compile(_ json: String) throws -> PatchBuild {
        try PatchCompiler.compile(try PatchKitRecipe.decode(Data(json.utf8)), catalog: try SoundCatalog.load(from: try makeCatalog()))
    }
    private func expectFailure(_ json: String, contains needles: String..., file: StaticString = #filePath, line: UInt = #line) {
        do { _ = try compile(json); XCTFail("expected a refusal containing \(needles)", file: file, line: line) }
        catch let error as PatchKitError {
            for needle in needles { XCTAssertTrue(error.description.contains(needle), "“\(needle)” not in: \(error.description)", file: file, line: line) }
        } catch { XCTFail("unexpected error \(error)", file: file, line: line) }
    }
    private let area = #"{"type":"rectangle","xMinCm":-100,"xMaxCm":100,"yMinCm":0,"yMaxCm":200}"#
    private func rect(_ x: Int, _ y: Int, _ w: Int = 30, _ h: Int = 30) -> String {
        #""shape":{"type":"rectangle","widthCm":\#(w),"heightCm":\#(h)},"transform":{"xCm":\#(x),"yCm":\#(y)}"#
    }
    private func recipe(_ regions: [String], effects: String = "[]", top: String = "") -> String {
        #"{"version":3,"name":"T3",\#(top)"channels":[{"id":"ch","instrument":"surge.init","effects":\#(effects)},{"id":"b","instrument":"surge.init"}],"playArea":\#(area),"regions":[\#(regions.joined(separator: ","))]}"#
    }
    private func layer(_ build: PatchBuild, _ id: String) -> SpatialDocumentLayer {
        build.preset.document.spatial.layers.first { $0.id == PatchIdentity.uuid("layer", id) }!
    }

    func testPlayKindsScenesAndStartActivityWithoutFormat8() throws {
        let build = try compile(recipe([
            ##"{"id":"pad",\##(rect(-50, 60)),"notes":["C4","E4","G4"],"channel":"ch","color":"#4CAF50","play":{"kind":"notes","transition":"hold"}}"##,
            ##"{"id":"tog",\##(rect(0, 60)),"note":"D4","channel":"ch","color":"#2196F3","velocity":90,"play":{"kind":"notes","transition":"toggle"}}"##,
            ##"{"id":"lead",\##(rect(50, 60)),"channel":"b","color":"#FF9800","play":{"kind":"scale","scale":"major","from":"C4","to":"C5"}}"##,
            ##"{"id":"cut",\##(rect(-50, 60)),"channel":"ch","color":"#9C27B0","play":{"kind":"control","target":{"cc":74},"from":0.2,"to":0.9}}"##,
            ##"{"id":"go",\##(rect(0, 150, 20, 20)),"color":"#F44336","play":{"kind":"scene","action":"next","dwellMs":250}}"##,
        ], top: #""scenes":[{"id":"verse","name":"Verse","regions":["pad","cut"]},{"id":"chorus","regions":["tog","lead"]},{"id":"rest","regions":[]}],"startScene":"verse","#))
        XCTAssertEqual(build.plan.formatVersion, 6, "nothing format-8: the central writer keeps v6")
        let doc = build.preset.document
        XCTAssertEqual(layer(build, "pad").routings[0].program, .chord(notes: [60, 64, 67], velocity: UInt8(PatchKitLimits.defaultVelocity), transition: .holdUntilNext))
        XCTAssertEqual(layer(build, "tog").routings[0].program, .chord(notes: [62], velocity: 90, transition: .toggle))
        XCTAssertEqual(layer(build, "lead").routings[0].program,
                       .scale(rootMIDINote: 60, lowestMIDINote: 60, highestMIDINote: 72, scale: .major, directionDegrees: 90, ascending: true, transition: .legato))
        guard case .audioUnitCC(0, 74, let strip) = layer(build, "cut").routings[0].target else { return XCTFail() }
        XCTAssertEqual(strip, doc.channels[0].id)
        XCTAssertEqual(layer(build, "go").routings[0].target, .sceneSwitch(action: .next, dwellSeconds: 0.25))
        // Start activity: the start scene's regions plus the switch, nothing else.
        XCTAssertEqual(Set(doc.spatial.layers.filter(\.isActive).map(\.name)), ["pad", "cut", "go"])
        XCTAssertEqual(doc.scenes.map(\.name), ["Verse", "chorus", "rest"])
        XCTAssertEqual(doc.currentSceneID, PatchIdentity.uuid("scene", "verse"))
        XCTAssertEqual(doc.scenes[2].activeLayerIDs, [], "an empty scene is a pause; the switch stays reachable")
        // Note and filter on the same strip may overlap; it is reported, not refused.
        XCTAssertTrue(build.plan.notices.contains { $0.contains("\"pad\" and \"cut\"") })
        XCTAssertTrue(build.plan.render().contains("▶ verse"))
        // Same recipe, same bytes.
        XCTAssertEqual(try compile(recipe([
            ##"{"id":"pad",\##(rect(-50, 60)),"notes":["C4","E4","G4"],"channel":"ch","color":"#4CAF50","play":{"kind":"notes","transition":"hold"}}"##,
            ##"{"id":"tog",\##(rect(0, 60)),"note":"D4","channel":"ch","color":"#2196F3","velocity":90,"play":{"kind":"notes","transition":"toggle"}}"##,
            ##"{"id":"lead",\##(rect(50, 60)),"channel":"b","color":"#FF9800","play":{"kind":"scale","scale":"major","from":"C4","to":"C5"}}"##,
            ##"{"id":"cut",\##(rect(-50, 60)),"channel":"ch","color":"#9C27B0","play":{"kind":"control","target":{"cc":74},"from":0.2,"to":0.9}}"##,
            ##"{"id":"go",\##(rect(0, 150, 20, 20)),"color":"#F44336","play":{"kind":"scene","action":"next","dwellMs":250}}"##,
        ], top: #""scenes":[{"id":"verse","name":"Verse","regions":["pad","cut"]},{"id":"chorus","regions":["tog","lead"]},{"id":"rest","regions":[]}],"startScene":"verse","#)).data, build.data)
    }

    func testAnEffectParameterTargetsTheBuiltInsertAndNeedsFormat8() throws {
        let build = try compile(recipe([
            ##"{"id":"keys",\##(rect(0, 60)),"note":"C4","channel":"ch","color":"#4CAF50"}"##,
            ##"{"id":"sweep",\##(rect(0, 120)),"channel":"ch","color":"#9C27B0","play":{"kind":"control","target":{"effect":{"slot":2,"address":7,"identifier":"feedback","name":"Feedback"}}}}"##,
        ], effects: #"["apple.delay.eagle","apple.delay.eagle"]"#))
        XCTAssertEqual(build.plan.formatVersion, 8)
        let strip = build.preset.document.channels[0]
        guard case .audioUnitParameter(let target) = layer(build, "sweep").routings[0].target else { return XCTFail() }
        XCTAssertEqual(target.insertID, strip.inserts[1].id, "slot 2 is the second of two equal effects")
        XCTAssertNotEqual(target.insertID, strip.inserts[0].id)
        XCTAssertEqual(target.component, strip.inserts[1].plugin.identity)
        XCTAssertEqual(target.address, 7); XCTAssertEqual(target.identifier, "feedback"); XCTAssertEqual(target.stripID, strip.id)
        XCTAssertTrue(build.plan.effectChecks[0].contains("not checked against the plug-in offline"))
        let reading = try PresetDocumentReader.read(build.data).get()
        XCTAssertEqual(reading.sourceVersion, 8)
        XCTAssertEqual(try PresetDocumentWriter.encode(try PresetV8Codec.decode(build.data)), build.data, "read and written again byte for byte")
    }

    /// The control value runs along the documented direction: 90° forward.
    func testAControlRunsAlongItsDirectionFromNearToFar() throws {
        let build = try compile(recipe([
            ##"{"id":"cut",\##(rect(0, 100, 20, 60)),"channel":"ch","color":"#9C27B0","play":{"kind":"control","target":{"cc":74},"from":0.2,"to":0.9}}"##,
        ]))
        let l = layer(build, "cut"), cells = l.cells.sorted { ($0.ring, $0.sector) < ($1.ring, $1.sector) }
        let plan = CompiledValuePlan(program: l.routings[0].program, cells: cells)
        func value(_ cell: PolarDeviceLattice) -> Double? {
            if case .scalar(let v) = plan.value(activeCell: cell, candidateDistanceCentimeters: Double(cell.ring)) { return v }; return nil
        }
        let near = cells.min { $0.ring < $1.ring }!, far = cells.max { $0.ring < $1.ring }!
        XCTAssertEqual(try XCTUnwrap(value(near)), 0.2, accuracy: 0.03)
        XCTAssertEqual(try XCTUnwrap(value(far)), 0.9, accuracy: 0.03)
    }

    func testStrictRefusals() {
        let ok = ##"{"id":"a",\##(rect(0, 60)),"note":"C4","channel":"ch","color":"#4CAF50"}"##
        expectFailure(recipe([##"{"id":"s",\##(rect(0, 60)),"channel":"b","color":"#4CAF50","play":{"kind":"scale","scale":"major","from":"C4","to":"C5","transition":"toggle"}}"##]),
                      contains: "a scale cannot toggle")
        expectFailure(recipe([##"{"id":"s",\##(rect(0, 60)),"channel":"b","color":"#4CAF50","play":{"kind":"scale","scale":"major","from":"C5","to":"C4"}}"##]),
                      contains: "\"from\" below \"to\"")
        expectFailure(recipe([##"{"id":"s",\##(rect(0, 60)),"note":"C4","channel":"b","color":"#4CAF50","play":{"kind":"scale","scale":"major","from":"C4","to":"C5"}}"##]),
                      contains: "belong to play kind \"notes\" only")
        expectFailure(recipe([##"{"id":"s",\##(rect(0, 60)),"channel":"b","color":"#4CAF50","velocity":80,"play":{"kind":"control","target":{"cc":1}}}"##]),
                      contains: "\"velocity\" belongs to play kind \"notes\" only")
        for cc in [0, 32, 120] {
            expectFailure(recipe([##"{"id":"c",\##(rect(0, 60)),"channel":"b","color":"#4CAF50","play":{"kind":"control","target":{"cc":\##(cc)}}}"##]),
                          contains: "cc \(cc) cannot be a control")
        }
        expectFailure(recipe([##"{"id":"c",\##(rect(0, 60)),"channel":"b","color":"#4CAF50","play":{"kind":"control","target":{"cc":1,"pitchBend":true}}}"##]),
                      contains: "exactly one of")
        expectFailure(recipe([##"{"id":"c",\##(rect(0, 60)),"channel":"b","color":"#4CAF50","play":{"kind":"control","target":{"effect":{"slot":1,"address":1,"identifier":"x"}}}}"##]),
                      contains: "effect slot 1 does not exist")
        expectFailure(recipe([ok], top: #""scenes":[{"id":"x","regions":["a"]}],"#), contains: "scenes need a \"startScene\"")
        expectFailure(recipe([ok], top: #""scenes":[{"id":"x","regions":["a"]}],"startScene":"y","#), contains: "startScene \"y\" is not defined")
        expectFailure(recipe([ok, ##"{"id":"g",\##(rect(0, 150, 20, 20)),"channel":"ch","color":"#F44336","play":{"kind":"scene","action":"next"}}"##],
                             top: #""scenes":[{"id":"x","regions":["a"]}],"startScene":"x","#), contains: "takes no \"channel\"")
        expectFailure(recipe([ok, ##"{"id":"g",\##(rect(0, 150, 20, 20)),"color":"#F44336","play":{"kind":"scene","action":"next"}}"##],
                             top: #""scenes":[{"id":"x","regions":["a","g"]}],"startScene":"x","#), contains: "always reachable")
        // Two controls of one receiver at the same time are refused, in different scenes allowed.
        let c1 = ##"{"id":"c1",\##(rect(-50, 60)),"channel":"ch","color":"#9C27B0","play":{"kind":"control","target":{"cc":74}}}"##
        let c2 = ##"{"id":"c2",\##(rect(50, 60)),"channel":"ch","color":"#9C27B0","play":{"kind":"control","target":{"cc":74}}}"##
        expectFailure(recipe([c1, c2]), contains: "control the same CC 74")
        XCTAssertNoThrow(try compile(recipe([c1, c2], top: #""scenes":[{"id":"x","regions":["c1"]},{"id":"y","regions":["c2"]}],"startScene":"x","#)))
        // Same geometry, same channel: refused together, allowed in different scenes.
        let n1 = ##"{"id":"n1",\##(rect(0, 60)),"note":"C4","channel":"ch","color":"#4CAF50"}"##
        let n2 = ##"{"id":"n2",\##(rect(0, 60)),"note":"E4","channel":"ch","color":"#2196F3"}"##
        expectFailure(recipe([n1, n2]), contains: "sound together")
        XCTAssertNoThrow(try compile(recipe([n1, n2], top: #""scenes":[{"id":"x","regions":["n1"]},{"id":"y","regions":["n2"]}],"startScene":"x","#)))
    }

    /// The guide's example builds with the demo catalog.
    func testTheGuideExampleBuilds() throws {
        let data = try Data(contentsOf: repo.appendingPathComponent("PatchKit/examples/scenes-and-sweep.recipe.json"))
        let build = try PatchCompiler.compile(try PatchKitRecipe.decode(data), catalog: try SoundCatalog.load(from: try makeCatalog()))
        XCTAssertEqual(build.plan.formatVersion, 6)
        XCTAssertEqual(build.preset.document.scenes.map(\.name), ["Pad and sweep", "Lead"])
        XCTAssertTrue(build.plan.render().contains("plays scene switch next after 300 ms"))
    }

    /// Codex W2: the generated preset in the production play engine — the
    /// first touch plays only the start scene, hold keeps, the switch changes
    /// the scene and ends the old notes, toggle turns on and off.
    func testTheGeneratedPresetPlaysInTheProductionEngine() throws {
        let build = try compile(recipe([
            ##"{"id":"pad",\##(rect(-50, 60)),"notes":["C4","E4"],"channel":"ch","color":"#4CAF50","play":{"kind":"notes","transition":"hold"}}"##,
            ##"{"id":"tog",\##(rect(50, 60)),"note":"D5","channel":"ch","color":"#2196F3","play":{"kind":"notes","transition":"toggle"}}"##,
            ##"{"id":"go",\##(rect(0, 150, 20, 20)),"color":"#F44336","play":{"kind":"scene","action":"next"}}"##,
        ], top: #""scenes":[{"id":"verse","regions":["pad"]},{"id":"chorus","regions":["tog"]}],"startScene":"verse","#))
        var document = try PresetDocumentReader.read(build.data).get().replacing(FactoryPresetDocument.empty())
        document.detection = .allStagesOff
        let instrument = try InstrumentCompiler.compile(document)
        let session = UUID()
        let geometry = ProfileGeometryIdentity(operatingMode: "fullScan", pointCount: 361, startAngleDegrees: -90, endAngleDegrees: 90)
        func cell(_ id: String) -> PolarDeviceLattice {
            let cells = layer(build, id).cells.sorted { ($0.ring, $0.sector) < ($1.ring, $1.sector) }
            return cells[cells.count / 2]
        }
        var sequence: UInt64 = 0
        var state = PlayEngine.step(PlayState(), .install(instrument)).0
        state = PlayEngine.step(state, .sessionBegan(session)).0
        func touch(_ id: String?) throws -> [MusicEvent] {
            sequence += 1
            let at = id.map(cell)
            let points = try (0..<361).map { order in
                try XCTUnwrap(DeviceTickMeasurement(order: order, ticks: try XCTUnwrap(geometry.tickSpan(at: order)),
                    rawCentimeters: order == at?.sector ? UInt16(at!.ring) : 8000))
            }
            let result = PlayEngine.step(state, .frame(.init(sessionID: session, sequence: sequence, time: Double(sequence) * 0.04, measurements: points, geometry: geometry)))
            state = result.0
            return result.1
        }
        func ons(_ e: [MusicEvent]) -> [UInt8] { e.compactMap { if case let .noteOn(_, _, n) = $0 { return n.number }; return nil }.sorted() }
        func offs(_ e: [MusicEvent]) -> [UInt8] { e.compactMap { if case let .noteOff(_, _, n) = $0 { return n.number }; return nil }.sorted() }
        func scene(_ e: [MusicEvent]) -> Bool { e.contains { if case .sceneChanged = $0 { return true }; return false } }
        // A steady hand: several frames at one place (the toggle guard confirms presence and absence).
        func stay(_ id: String?) throws -> [MusicEvent] { try (0..<8).flatMap { _ in try touch(id) } }

        XCTAssertEqual(ons(try stay("tog")), [], "the chorus is not the start scene: nothing plays")
        _ = try stay(nil)
        XCTAssertEqual(ons(try stay("pad")), [60, 64], "the start scene plays")
        XCTAssertEqual(offs(try stay(nil)), [], "hold keeps the chord after the hand left")
        let switched = try stay("go")
        XCTAssertTrue(scene(switched), "the switch changes the scene")
        XCTAssertEqual(offs(switched + (try stay(nil))), [60, 64], "the old scene's held chord ends when the hand leaves (product scene policy)")
        XCTAssertEqual(ons(try stay("tog")), [74], "now the chorus plays")
        XCTAssertEqual(offs(try stay(nil)), [], "toggle stays on")
        XCTAssertEqual(offs(try stay("tog")), [74], "and turns off on the next touch")
    }

    /// Codex W2 A: a range without any scale note is refused (the product would play note 0); one note is enough.
    func testAScaleRangeNeedsAtLeastOneScaleNote() throws {
        func lead(_ from: Int, _ to: Int) -> String {
            recipe([##"{"id":"s",\##(rect(0, 60)),"channel":"b","color":"#FF9800","play":{"kind":"scale","scale":"majorPentatonic","root":60,"from":\##(from),"to":\##(to)}}"##])
        }
        expectFailure(lead(65, 66), contains: "no note of majorPentatonic")
        let build = try compile(lead(64, 65))
        XCTAssertEqual(layer(build, "s").routings[0].program,
                       .scale(rootMIDINote: 60, lowestMIDINote: 64, highestMIDINote: 65, scale: .majorPentatonic, directionDegrees: 90, ascending: true, transition: .legato))
    }

    /// Codex W2 B: a public recipe value changed after reading returns a refusal, never a trap.
    func testAChangedRecipeValueIsRefusedNotTrapped() throws {
        guard case .v3(var value) = try PatchKitRecipe.decode(Data(recipe([##"{"id":"a",\##(rect(0, 60)),"note":"C4","channel":"ch","color":"#4CAF50"}"##]).utf8)) else { return XCTFail() }
        let catalog = try SoundCatalog.load(from: try makeCatalog())
        value.regions[0].channel = nil
        XCTAssertThrowsError(try PatchCompiler.compile(recipe: value, catalog: catalog)) { XCTAssertTrue("\($0)".contains("needs a \"channel\""), "\($0)") }
        value.regions[0].channel = "ch"
        value.regions[0].play = .scene(action: .next, dwellMs: 0)
        XCTAssertThrowsError(try PatchCompiler.compile(recipe: value, catalog: catalog)) { XCTAssertTrue("\($0)".contains("takes no \"channel\""), "\($0)") }
    }

    /// Codex W2 axis: the direction is a world angle; rotating the region does not turn it.
    func testRotatingARegionDoesNotTurnItsDirection() throws {
        let build = try compile(recipe([
            ##"{"id":"cut","shape":{"type":"rectangle","widthCm":60,"heightCm":20},"transform":{"xCm":0,"yCm":100,"rotationDegrees":90},"channel":"ch","color":"#9C27B0","play":{"kind":"control","target":{"cc":74},"from":0.2,"to":0.9}}"##,
        ]))
        let l = layer(build, "cut"), cells = Array(l.cells)
        let plan = CompiledValuePlan(program: l.routings[0].program, cells: cells)
        func value(_ cell: PolarDeviceLattice) -> Double {
            if case .scalar(let v) = plan.value(activeCell: cell, candidateDistanceCentimeters: Double(cell.ring)) { return v }; return .nan
        }
        // Turned by 90°, the long side runs forward: values still rise with y (forward), as in world terms.
        XCTAssertEqual(value(cells.min { $0.ring < $1.ring }!), 0.2, accuracy: 0.03)
        XCTAssertEqual(value(cells.max { $0.ring < $1.ring }!), 0.9, accuracy: 0.03)
    }
}
