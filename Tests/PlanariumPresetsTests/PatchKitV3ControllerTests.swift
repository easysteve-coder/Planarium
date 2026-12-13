import Foundation
import XCTest
import PlanariumDomain
import PlanariumMusicCore
import PlanariumControllerCore
@testable import PlanariumPresets

/// Patch Construction Kit v3, W3: game controller and MIDI sources from the
/// recipe, played through the production controller engines.
final class PatchKitV3ControllerTests: XCTestCase {
    private var directory: URL!
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private var evidence: URL { repo.appendingPathComponent("Tests/PlanariumPresetsTests/Fixtures/EaglePatch") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("PatchKitV3ControllerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private var cachedCatalog: URL?
    private func makeCatalog() throws -> URL {
        if let cachedCatalog { return cachedCatalog }
        let catalog = directory.appendingPathComponent("catalog/sounds.json")
        _ = try SoundCatalog.importState(catalog: catalog, state: evidence.appendingPathComponent("surge-default-state.plist"),
                                         alias: "surge.init", role: .instrument, description: "demo")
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
    private let keys = ##"{"id":"keys","shape":{"type":"rectangle","widthCm":30,"heightCm":30},"transform":{"xCm":0,"yCm":60},"note":"C4","channel":"ch","color":"#4CAF50"}"##
    private let scenes = #""scenes":[{"id":"a","regions":["keys"]},{"id":"b","regions":[]}],"startScene":"a","#
    private let threeChannels = #"[{"id":"ch","instrument":"surge.init"},{"id":"b","instrument":"surge.init"},{"id":"c","instrument":"surge.init"}]"#
    private func recipe(pad: String? = nil, midi: String? = nil, regions: String? = nil, top: String? = nil, channels: String? = nil) -> String {
        #"{"version":3,"name":"W3",\#(top ?? scenes)"channels":\#(channels ?? threeChannels),"playArea":{"type":"rectangle","xMinCm":-100,"xMaxCm":100,"yMinCm":0,"yMaxCm":200},"regions":[\#(regions ?? keys)]\#(pad.map { #","pad":{"assignments":[\#($0)]}"# } ?? "")\#(midi.map { #","midiSources":[\#($0)]"# } ?? "")}"#
    }
    private func pad(_ id: String, _ element: String, _ rest: String) -> String {
        ##"{"id":"\##(id)","element":"\##(element)","color":"#2196F3",\##(rest)}"##
    }
    private func midi(_ id: String, _ address: String, _ rest: String) -> String {
        ##"{"id":"\##(id)","address":\##(address),"color":"#FF9800",\##(rest)}"##
    }
    private func ons(_ e: [MusicEvent]) -> [UInt8] { e.compactMap { if case let .noteOn(_, _, n) = $0 { return n.number }; return nil }.sorted() }
    private func offs(_ e: [MusicEvent]) -> [UInt8] { e.compactMap { if case let .noteOff(_, _, n) = $0 { return n.number }; return nil }.sorted() }
    private func scalars(_ e: [MusicEvent]) -> [Double] { e.compactMap { if case let .scalar(_, _, v) = $0 { return (v * 1000).rounded() / 1000 }; return nil } }

    private var fullRecipe: String {
        let fcb = [
            midi("kick", #"{"channel":1,"note":36}"#, #""note":"C2","channel":"c""#),
            midi("swell", #"{"channel":1,"cc":7}"#, #""channel":"c","play":{"kind":"control","target":{"pressure":true},"from":0,"to":1}"#),
            midi("back", #"{"channel":16,"program":128}"#, #""play":{"kind":"scene","action":"previous"}"#),
        ].joined(separator: ",")
        return recipe(pad: [
            pad("hit", "cross", #""note":"D4","channel":"b","velocity":90,"play":{"kind":"notes","transition":"hold"}"#),
            pad("run", "rightStick", #""channel":"b","play":{"kind":"scale","scale":"major","from":"C4","to":"B4","startDegrees":0}"#),
            pad("cut", "r2", #""channel":"ch","play":{"kind":"control","target":{"cc":74},"from":0.2,"to":0.9}"#),
            pad("go", "triangle", #""play":{"kind":"scene","action":"next"}"#),
        ].joined(separator: ","), midi: ##"{"id":"fcb","name":"FCB1010","assignments":[\##(fcb)]}"##)
    }

    func testPadAndMIDISourcesBuildAndPlayInTheProductionEngines() throws {
        let build = try compile(fullRecipe)
        XCTAssertEqual(build.plan.formatVersion, 8, "MIDI sources need format 8")
        let doc = build.preset.document
        XCTAssertEqual(doc.controller.layers.map(\.id), ["hit", "run", "cut", "go"].map { PatchIdentity.uuid("padAssignment", $0) })
        let source = try XCTUnwrap(doc.midiControllers.first)
        XCTAssertEqual(source.id, PatchIdentity.uuid("midiSource", "fcb"))
        XCTAssertEqual(source.assignments.map(\.address), [.init(channel: 0, message: .note(36)), .init(channel: 0, message: .controlChange(7)),
                                                         .init(channel: 15, message: .programChange(127))], "1-based in the recipe, converted once")
        XCTAssertEqual(source.assignments.map(\.mode), [.gate, .continuous, .impulse])
        let plan = build.plan.render()
        XCTAssertTrue(plan.contains("clockwise around from 0°"), plan)
        XCTAssertTrue(plan.contains("along the travel, 0.2 after release"), plan)
        XCTAssertTrue(plan.contains("Ch 16 · PC 128 impulse"), plan)
        XCTAssertTrue(plan.contains("key velocity"), plan)

        // Through the reader and the product order: scanner → pad → MIDI.
        let read = try PresetDocumentReader.read(build.data).get().replacing(FactoryPresetDocument.empty())
        let instrument = try InstrumentCompiler.compile(read)
        let padLayout = try CompiledControllerLayout(read.controller, source: .controller(0), sumEndpoint: nil, established: instrument.outputClaims())
        XCTAssertTrue(padLayout.conflicts.isEmpty)
        var engine = ControllerEngine(), session = UUID(), sequence: UInt64 = 1
        _ = engine.install(padLayout, at: 0)
        _ = engine.apply(.connected(session: session, name: "DualSense"))
        _ = engine.apply(.state(session: session, sequence: sequence, time: 0, .neutral))
        func report(_ state: ControllerState, _ time: Double) -> [MusicEvent] {
            sequence += 1; return engine.apply(.state(session: session, sequence: sequence, time: time, state))
        }
        XCTAssertEqual(ons(report(.init(pressed: [.cross]), 0.1)), [62])
        XCTAssertEqual(offs(report(.neutral, 0.2)), [], "hold keeps the note")
        // Stick right (startDegrees 0) = first scale note; down = a quarter around clockwise.
        XCTAssertEqual(ons(report(.init(positions: [.rightStick: .init(x: 1, y: 0)]), 0.3)), [60])
        XCTAssertEqual(ons(report(.init(positions: [.rightStick: .init(x: 0, y: -1)]), 0.4)), [62])
        _ = report(.neutral, 0.5)
        XCTAssertEqual(scalars(report(.init(values: [.r2: 1]), 0.6)), [0.9])
        XCTAssertEqual(scalars(report(.neutral, 0.7)), [0.2], "the trigger returns to from")
        _ = report(.init(pressed: [.triangle]), 0.8)
        XCTAssertEqual(engine.takeSceneRequests(), [.next])

        let sources = try CompiledMIDIControllerLayout.compileInOrder(read.midiControllers, sumEndpoint: nil,
                                                                      established: instrument.outputClaims() + padLayout.establishedClaims)
        XCTAssertTrue(sources[0].conflicts.isEmpty)
        var midi = MIDIControllerEngine(), port = UUID()
        _ = midi.install(sources[0], at: 0)
        _ = midi.connected(session: port)
        let kick = midi.receive(session: port, bytes: [0x90, 36, 77], at: 0)
        XCTAssertEqual(ons(kick), [36])
        XCTAssertTrue(kick.contains { if case let .noteOn(_, _, n) = $0 { return n.velocity == 77 }; return false }, "the key's velocity plays")
        XCTAssertEqual(scalars(midi.receive(session: port, bytes: [0xB0, 7, 127], at: 0.1)), [1])
        _ = midi.receive(session: port, bytes: [0xCF, 127], at: 0.2)
        XCTAssertEqual(midi.takeSceneRequests(), [.previous], "one program change, one switch")
        _ = midi.receive(session: port, bytes: [0xCF, 127], at: 0.3)
        XCTAssertEqual(midi.takeSceneRequests(), [.previous], "and again on the next one")
        XCTAssertEqual(offs(midi.stop()), [36], "stop ends the source's own notes")
    }

    /// The gate counterpart of Codex W3 A: a held CC switch keeps its value until it is let go.
    func testAGateControlHoldsItsValueUntilRelease() throws {
        let build = try compile(recipe(midi: ##"{"id":"m","assignments":[\##(midi("sw", #"{"channel":1,"cc":80}"#, #""mode":"gate","channel":"b","play":{"kind":"control","target":{"cc":74},"from":0.1,"to":0.8}"#))]}"##))
        let read = try PresetDocumentReader.read(build.data).get().replacing(FactoryPresetDocument.empty())
        let instrument = try InstrumentCompiler.compile(read)
        XCTAssertEqual(read.midiControllers[0].assignments[0].mode, .gate)
        var midi = MIDIControllerEngine(), port = UUID()
        _ = midi.install(try CompiledMIDIControllerLayout.compileInOrder(read.midiControllers, sumEndpoint: nil, established: instrument.outputClaims())[0], at: 0)
        _ = midi.connected(session: port)
        XCTAssertEqual(scalars(midi.receive(session: port, bytes: [0xB0, 80, 127], at: 0)), [0.8])
        XCTAssertEqual(scalars(midi.advance(to: 1)), [], "held: no jump back")
        XCTAssertEqual(scalars(midi.receive(session: port, bytes: [0xB0, 80, 0], at: 1.1)), [0.1], "released: back to from")
    }

    func testOwnershipIsPerChannelAndClassWhateverTheSceneAndIsARecipeError() throws {
        // Scanner notes and pad notes on one channel: refused even at another pitch.
        expectFailure(recipe(pad: pad("x", "cross", #""note":"G4","channel":"ch""#)),
                      contains: "pad \"x\" cannot play the notes of channel \"ch\": region \"keys\" already plays them")
        // Even when the region is only in a scene that does not start.
        expectFailure(recipe(pad: pad("x", "cross", #""note":"G4","channel":"ch""#),
                             top: #""scenes":[{"id":"a","regions":[]},{"id":"b","regions":["keys"]}],"startScene":"a","#),
                      contains: "region \"keys\" already plays them")
        // Scanner notes + pad control on one channel: allowed.
        XCTAssertNoThrow(try compile(recipe(pad: pad("x", "r2", #""channel":"ch","play":{"kind":"control","target":{"cc":74}}"#))))
        // Pad control and MIDI control on one channel, other CC numbers: refused.
        expectFailure(recipe(pad: pad("x", "r2", #""channel":"ch","play":{"kind":"control","target":{"cc":74}}"#),
                             midi: ##"{"id":"m","assignments":[\##(midi("y", #"{"channel":1,"cc":1}"#, #""channel":"ch","play":{"kind":"control","target":{"cc":71}}"#))]}"##),
                      contains: "MIDI source \"m\" assignment \"y\" cannot play the controls of channel \"ch\": pad \"x\" already plays them")
    }

    func testMIDISourceIDsAreStableKeysAndAssignmentIDsKeepTheirParts() throws {
        let a = ##"{"id":"a.b","name":"One","assignments":[\##(midi("c", #"{"channel":1,"note":36}"#, #""note":"C2","channel":"b""#))]}"##
        let b = ##"{"id":"a","name":"Two","assignments":[\##(midi("b.c", #"{"channel":1,"note":38}"#, #""note":"D2","channel":"c""#))]}"##
        let first = try compile(recipe(midi: a + "," + b)).preset.document.midiControllers
        let renamed = try compile(recipe(midi: b.replacingOccurrences(of: "\"Two\"", with: "\"Renamed\"") + "," + a)).preset.document.midiControllers
        XCTAssertEqual(Set(first.map(\.id)), Set(renamed.map(\.id)), "reordering and renaming keep the binding key")
        XCTAssertEqual(first[0].id, PatchIdentity.uuid("midiSource", "a.b"))
        XCTAssertNotEqual(first[0].assignments[0].id, first[1].assignments[0].id, "source a.b / c and source a / b.c stay apart")
    }

    func testStrictControllerRefusals() throws {
        func m(_ address: String, _ rest: String) -> String { recipe(midi: ##"{"id":"m","assignments":[\##(midi("x", address, rest))]}"##) }
        let note = #""note":"C2","channel":"b""#
        for channel in [1, 16] { XCTAssertNoThrow(try compile(m(#"{"channel":\#(channel),"note":36}"#, note))) }
        for channel in [0, 17] { expectFailure(m(#"{"channel":\#(channel),"note":36}"#, note), contains: "address channel \(channel) is outside 1–16") }
        let scene = #""play":{"kind":"scene","action":"next"}"#
        for program in [1, 128] {
            let address = try compile(m(#"{"channel":1,"program":\#(program)}"#, scene)).preset.document.midiControllers[0].assignments[0].address
            XCTAssertEqual(address, .init(channel: 0, message: .programChange(UInt8(program - 1))), "program \(program) as on the device")
        }
        for program in [0, 129] { expectFailure(m(#"{"channel":1,"program":\#(program)}"#, scene), contains: "address program \(program) is outside 1–128") }
        expectFailure(m(#"{"channel":1,"program":5}"#, #""mode":"gate","play":{"kind":"scene","action":"next"}"#), contains: "use mode \"impulse\"")
        expectFailure(m(#"{"channel":1,"cc":20}"#, #""mode":"impulse","note":"C2","channel":"b""#), contains: "\"hold\" or \"toggle\"")
        expectFailure(m(#"{"channel":1,"note":36}"#, #""note":"C2","channel":"b","velocity":90"#), contains: "velocity it is struck with")
        expectFailure(m(#"{"channel":1,"note":36}"#, #""channel":"b","play":{"kind":"scale","scale":"major","from":"C4","to":"C5"}"#), contains: "follows the received value")
        expectFailure(m(#"{"channel":1,"cc":1}"#, #""channel":"b","play":{"kind":"control","target":{"cc":74},"axisDegrees":0}"#), contains: "MIDI has no angles")
        expectFailure(m(#"{"channel":1,"cc":1}"#, #""channel":"b","play":{"kind":"scene","action":"next"}"#), contains: "takes no \"channel\"")
        expectFailure(recipe(midi: ##"{"id":"m","assignments":[\##(midi("x", #"{"channel":1,"note":36}"#, note)),\##(midi("y", #"{"channel":1,"note":36}"#, note))]}"##),
                      contains: "Ch 1 · Note 36 is assigned twice")
        expectFailure(recipe(pad: pad("x", "triangle", #""play":{"kind":"scene","action":"next","dwellMs":200}"#)), contains: "switches scenes at once")
        expectFailure(recipe(pad: pad("x", "rightStick", #""channel":"b","play":{"kind":"scale","scale":"major","from":"C4","to":"C5","directionDegrees":0}"#)),
                      contains: "startDegrees")
        expectFailure(recipe(pad: pad("x", "r2", #""channel":"b","play":{"kind":"scale","scale":"major","from":"C4","to":"C5","startDegrees":0}"#)),
                      contains: "startDegrees only works on a stick or the touchpad")
        expectFailure(recipe(pad: pad("x", "cross", #""channel":"b","play":{"kind":"control","target":{"cc":74},"axisDegrees":0}"#)),
                      contains: "a button sends \"to\" while pressed")
        expectFailure(recipe(pad: pad("x", "cross", #""channel":"b","play":{"kind":"scale","scale":"major","from":"C4","to":"C5"}"#)),
                      contains: "a button has no position")
        expectFailure(recipe(pad: pad("x", "cross", #""zone":{"index":0,"count":4},"note":"C4","channel":"b""#)), contains: "only a stick or the touchpad has sectors")
        expectFailure(recipe(pad: pad("x", "triangle", scene), top: ""), contains: "needs scenes to switch between")
        // Codex W3 A: an impulse has no release, a control would jump back at once.
        expectFailure(m(#"{"channel":1,"program":3}"#, #""channel":"b","play":{"kind":"control","target":{"cc":74}}"#), contains: "an impulse has no release — a control")
        expectFailure(m(#"{"channel":1,"cc":80}"#, #""mode":"impulse","channel":"b","play":{"kind":"control","target":{"cc":74}}"#), contains: "an impulse has no release — a control")
        // Codex W3 B: a scale changed to toggle after reading is refused (pad, MIDI and region).
        let catalog = try SoundCatalog.load(from: try makeCatalog())
        let stick = recipe(pad: pad("s", "rightStick", #""channel":"b","play":{"kind":"scale","scale":"major","from":"C4","to":"C5"}"#),
                           midi: ##"{"id":"m","assignments":[\##(midi("w", #"{"channel":1,"cc":1}"#, #""channel":"c","play":{"kind":"scale","scale":"major","from":"C4","to":"C5"}"#))]}"##,
                           regions: keys + "," + ##"{"id":"r","shape":{"type":"rectangle","widthCm":20,"heightCm":20},"transform":{"xCm":60,"yCm":60},"channel":"ch","color":"#4CAF50","play":{"kind":"scale","scale":"major","from":"C4","to":"C5"}}"##)
        // Region r plays on the scanner's channel ch, the MIDI scale on c: no ownership collision in the base.
        guard case .v3(let base) = try PatchKitRecipe.decode(Data(stick.utf8)) else { return XCTFail() }
        XCTAssertNoThrow(try PatchCompiler.compile(recipe: base, catalog: catalog))
        let toggled: [(String, (inout PatchRecipeV3) -> Void)] = [
            ("pad assignment \"s\"", { r in if case let .scale(a, b, c, d, e, f, _) = r.pad!.assignments[0].play { r.pad!.assignments[0].play = .scale(scale: a, root: b, from: c, to: d, startDegrees: e, ascending: f, transition: .toggle) } }),
            ("assignment \"w\"", { r in if case let .scale(a, b, c, d, e, f, _) = r.midiSources[0].assignments[0].play { r.midiSources[0].assignments[0].play = .scale(scale: a, root: b, from: c, to: d, startDegrees: e, ascending: f, transition: .toggle) } }),
            ("regions[1] (r)", { r in if case let .scale(a, b, c, d, e, f, _) = r.regions[1].play { r.regions[1].play = .scale(scale: a, root: b, from: c, to: d, directionDegrees: e, ascending: f, transition: .toggle) } }),
        ]
        for (who, change) in toggled {
            var value = base; change(&value)
            XCTAssertThrowsError(try PatchCompiler.compile(recipe: value, catalog: catalog)) {
                XCTAssertTrue("\($0)".contains("\(who): a scale cannot toggle"), "\($0)")
            }
        }
        // A changed public value is refused, never trapped.
        guard case .v3(var value) = try PatchKitRecipe.decode(Data(recipe(pad: pad("x", "cross", #""note":"C4","channel":"b""#)).utf8)) else { return XCTFail() }
        value.pad!.assignments[0].channel = nil
        XCTAssertThrowsError(try PatchCompiler.compile(recipe: value, catalog: try SoundCatalog.load(from: try makeCatalog()))) {
            XCTAssertTrue("\($0)".contains("needs a \"channel\""), "\($0)")
        }
    }

    /// Codex W3 C: channels played only by the pad or a MIDI source are not reported silent; an idle one is.
    func testSilenceNoticeCountsEveryNotePlayer() throws {
        let data = try Data(contentsOf: repo.appendingPathComponent("PatchKit/examples/controllers.recipe.json"))
        let build = try PatchCompiler.compile(try PatchKitRecipe.decode(data), catalog: try SoundCatalog.load(from: try makeCatalog()))
        XCTAssertFalse(build.plan.notices.contains { $0.contains("stays silent") }, "\(build.plan.notices)")
        let idle = try compile(recipe(pad: pad("cut", "r2", #""channel":"b","play":{"kind":"control","target":{"cc":74}}"#)))
        XCTAssertTrue(idle.plan.notices.contains("channel \"b\": nothing plays its notes (no region, pad or MIDI assignment) — it stays silent"), "a control alone plays no note")
        XCTAssertTrue(idle.plan.notices.contains { $0.hasPrefix("channel \"c\"") })
    }

    func testTheControllerExampleBuilds() throws {
        let data = try Data(contentsOf: repo.appendingPathComponent("PatchKit/examples/controllers.recipe.json"))
        let build = try PatchCompiler.compile(try PatchKitRecipe.decode(data), catalog: try SoundCatalog.load(from: try makeCatalog()))
        XCTAssertEqual(build.plan.formatVersion, 8)
        XCTAssertEqual(build.preset.document.controller.layers.count, 4)
        XCTAssertEqual(build.preset.document.midiControllers.map(\.name), ["Foot controller"])
    }

    // MARK: W2b arpeggiator

    private let arpChannels = #"[{"id":"ch","instrument":"surge.init","arpeggiator":{"direction":"upDown","rate":"1/8","octaves":2,"gate":60}},{"id":"b","instrument":"surge.init"},{"id":"c","instrument":"surge.init"}]"#

    func testAnArpeggiatorChannelAndItsLiveControls() throws {
        let gate = ##"{"id":"g","shape":{"type":"rectangle","widthCm":30,"heightCm":30},"transform":{"xCm":0,"yCm":120},"channel":"ch","color":"#9C27B0","play":{"kind":"control","target":{"arpeggiator":"gate"}}}"##
        // The scanner steers the gate in one preset, the pad the rate in another: both are "controls" of the strip,
        // and one source owns them (together they are refused).
        let scanner = try compile(recipe(regions: keys + "," + gate, top: "", channels: arpChannels))
        let padRate = pad("speed", "r2", #""channel":"ch","play":{"kind":"control","target":{"arpeggiator":"rate"}}"#)
        expectFailure(recipe(pad: padRate, regions: keys + "," + gate, top: "", channels: arpChannels), contains: "region \"g\" already plays them")
        let build = try compile(recipe(pad: padRate, top: "", channels: arpChannels))
        let strip = build.preset.document.channels[0]
        XCTAssertEqual(strip.midiEffects.count, 1)
        let slot = strip.midiEffects[0]
        XCTAssertEqual(slot.id, PatchIdentity.uuid("arpeggiator", "ch"))
        XCTAssertEqual(slot.kind, .arpeggiator)
        var expected = ArpeggiatorEffect(); expected.direction = .upDown; expected.rate = .eighth; expected.octaves = 2; expected.gate = 60
        XCTAssertEqual(slot.arpeggiator, expected)
        XCTAssertTrue(build.preset.document.channels[1].midiEffects.isEmpty)
        let gateTarget = scanner.preset.document.spatial.layers.first { $0.name == "g" }!.routings[0].target
        XCTAssertEqual(gateTarget, .midiEffectParameter(stripID: strip.id, slotID: slot.id, parameter: .gate))
        XCTAssertTrue(gateTarget.isAvailable(in: scanner.preset.document.channels), "the production availability rule finds the slot")
        XCTAssertTrue(build.plan.render().contains("plays its notes through the arpeggiator upDown 1/8 · 2 oct · gate 60 %"), build.plan.render())
        // The pad drives the arpeggiator rate through the production engine.
        let read = try PresetDocumentReader.read(build.data).get().replacing(FactoryPresetDocument.empty())
        let instrument = try InstrumentCompiler.compile(read)
        let layout = try CompiledControllerLayout(read.controller, source: .controller(0), sumEndpoint: nil, established: instrument.outputClaims())
        XCTAssertTrue(layout.conflicts.isEmpty, "scanner notes and the pad's arpeggiator control share a strip")
        var engine = ControllerEngine(), session = UUID()
        _ = engine.install(layout, at: 0)
        _ = engine.apply(.connected(session: session, name: "DualSense"))
        _ = engine.apply(.state(session: session, sequence: 1, time: 0, .neutral))
        let pushed = engine.apply(.state(session: session, sequence: 2, time: 0.1, .init(values: [.r2: 1])))
        XCTAssertTrue(pushed.contains { if case let .scalar(_, target, value) = $0 { return target == .midiEffectParameter(stripID: strip.id, slotID: slot.id, parameter: .rate) && value == 1 }; return false }, "\(pushed)")
        // Same recipe, same bytes.
        XCTAssertEqual(try compile(recipe(pad: padRate, top: "", channels: arpChannels)).data, build.data)
    }

    func testArpeggiatorRefusals() {
        let control = pad("speed", "r2", #""channel":"b","play":{"kind":"control","target":{"arpeggiator":"rate"}}"#)
        expectFailure(recipe(pad: control, top: "", channels: arpChannels), contains: "channel \"b\" has no arpeggiator")
        expectFailure(recipe(pad: pad("s", "r2", #""channel":"ch","play":{"kind":"control","target":{"arpeggiator":"tempo"}}"#), top: "", channels: arpChannels),
                      contains: "arpeggiator parameter \"tempo\" is unknown")
        for (field, value, needle) in [("octaves", "5", "octaves 5 (1–4)"), ("gate", "5", "gate 5.0 (10–100 %)"), ("swing", "80", "swing 80.0 (0–75 %)"),
                                       ("velocity", "128", "velocity 128"), ("rate", #""1/2""#, "rate \"1/2\" is unknown"), ("direction", #""sideways""#, "direction \"sideways\" is unknown")] {
            let channels = #"[{"id":"ch","instrument":"surge.init","arpeggiator":{"\#(field)":\#(value)}},{"id":"b","instrument":"surge.init"},{"id":"c","instrument":"surge.init"}]"#
            expectFailure(recipe(top: "", channels: channels), contains: needle)
        }
        // Codex W2b: a v1/v2 recipe value changed after reading cannot smuggle an arpeggiator past its plan.
        do {
            let catalog = try SoundCatalog.load(from: try makeCatalog())
            let v1 = ##"{"version":1,"name":"T","channels":[{"id":"ch","instrument":"surge.init"}],"bands":[{"id":"a","fromCm":40,"toCm":60,"note":"C4","channel":"ch","color":"#4CAF50"}]}"##
            let v2 = ##"{"version":2,"name":"T","channels":[{"id":"ch","instrument":"surge.init"}],"playArea":{"type":"rectangle","xMinCm":-100,"xMaxCm":100,"yMinCm":0,"yMaxCm":200},"regions":[{"id":"a","shape":{"type":"circle","radiusCm":10},"transform":{"xCm":0,"yCm":60},"note":"C4","channel":"ch","color":"#4CAF50"}]}"##
            for json in [v1, v2] {
                var recipe = try PatchKitRecipe.decode(Data(json.utf8))
                XCTAssertNoThrow(try PatchCompiler.compile(recipe, catalog: catalog))
                switch recipe {
                case .v1(var r): r.channels[0].arpeggiator = .init(); recipe = .v1(r)
                case .v2(var r): r.channels[0].arpeggiator = .init(); recipe = .v2(r)
                case .v3: XCTFail()
                }
                XCTAssertThrowsError(try PatchCompiler.compile(recipe, catalog: catalog)) {
                    XCTAssertTrue("\($0)".contains("an arpeggiator belongs to recipe version 3"), "\($0)")
                }
            }
        } catch { XCTFail("\(error)") }
        // Version 2 knows no arpeggiator.
        expectFailure(#"{"version":2,"name":"T","channels":[{"id":"ch","instrument":"surge.init","arpeggiator":{}}],"playArea":{"type":"rectangle","xMinCm":-100,"xMaxCm":100,"yMinCm":0,"yMaxCm":200},"regions":[]}"#,
                      contains: "arpeggiator")
    }

    /// A controller-only patch: no scanner region, the product's empty layer.
    func testAControllerOnlyPatchKeepsTheProductsEmptyLayer() throws {
        let build = try compile(recipe(pad: pad("x", "cross", #""note":"C4","channel":"b""#), regions: "", top: ""))
        XCTAssertEqual(build.preset.document.spatial.layers, try FactoryPresetDocument.empty().spatial.layers)
        XCTAssertEqual(build.preset.document.controller.layers.count, 1)
        expectFailure(recipe(regions: "", top: ""), contains: "without regions a patch needs a pad or MIDI source")
    }

    /// The new factory recipes (PatchKit/factory) are structurally valid and use only the documented aliases.
    /// They are built only with the real recorded sounds; nothing stands in for them here.
    func testFactoryRecipesAreValidAndUseDocumentedAliases() throws {
        let folder = repo.appendingPathComponent("PatchKit/factory")
        let guide = try String(contentsOf: folder.appendingPathComponent("README.md"), encoding: .utf8)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".recipe.json") }.sorted()
        XCTAssertGreaterThanOrEqual(files.count, 4)
        for file in files {
            guard case .v3(let recipe) = try PatchKitRecipe.decode(Data(contentsOf: folder.appendingPathComponent(file))) else { XCTFail(file); continue }
            XCTAssertEqual(recipe.validate(), [], file)
            for alias in recipe.channels.flatMap({ [$0.instrument] + $0.effects }) {
                XCTAssertTrue(guide.contains("`\(alias)`"), "\(file): alias \(alias) is not in PatchKit/factory/README.md")
            }
        }
    }
}
