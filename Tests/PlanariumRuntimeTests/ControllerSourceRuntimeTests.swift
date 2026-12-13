import XCTest
import PlanariumDomain
@testable import PlanariumRuntime

/// Scanner and game controller play in one runtime, each with its own
/// exclusively owned targets (Owner 18.11.2026). A loss releases only the
/// lost source; Panic, a user stop and quit release both.
final class ControllerSourceRuntimeTests: RuntimeTestCase {
    private let pad = UUID(uuidString: "00000000-0000-0000-0000-0000000000C1")!

    private func layout(_ assignments: [ControllerLayer], scanner: CompiledInstrument) throws -> CompiledControllerLayout {
        try CompiledControllerLayout(.init(layers: assignments), source: .controller(0),
                                     sumEndpoint: scanner.sumMIDIEndpoint, established: scanner.outputClaims())
    }
    private func sustain(channel: UInt8) -> ControllerLayer {
        .init(name: "Sustain", color: .green, element: .l1,
              routing: .init(target: .midiCC(channel: channel, controller: 64), program: .constant(1)))
    }
    private func padNote(channel: UInt8, note: Int) -> ControllerLayer {
        .init(name: "Pad", color: .purple, element: .cross,
              routing: .init(target: .midiNote(channel: channel), program: .singleNote(note: note, velocity: 90, transition: .retrigger)))
    }
    private func bytes(_ boundary: FakeBoundary) -> [[UInt8]] { boundary.receipts.map(\.bytes) }

    func testScannerLossKeepsTheControllersSustainAndControllerLossKeepsTheScannersNotes() throws {
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled()
        try start(c, instrument: scanner)
        XCTAssertTrue(bytes(midi).contains { $0[0] == 0x90 }, "the scanner plays its note on MIDI channel 1")
        c.runtime.installController(try layout([sustain(channel: 0)], scanner: scanner))
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        c.runtime.controller(.state(session: pad, sequence: 1, time: clock.now, .neutral)) // first report: nothing held
        c.runtime.controller(.state(session: pad, sequence: 1_000, time: clock.now, .init(pressed: [.l1])))
        flush(c.runtime)
        XCTAssertTrue(bytes(midi).contains([0xB0, 64, 127]), "the pad owns the controls of channel 1")

        let before = bytes(midi).count
        c.runtime.sessionEnded(session, reason: .failure)
        flush(c.runtime)
        let afterScannerLoss = Array(bytes(midi)[before...])
        XCTAssertTrue(afterScannerLoss.contains { $0[0] == 0x80 }, "the scanner's own note ends")
        XCTAssertFalse(afterScannerLoss.contains([0xB0, 64, 0]), "the pad's sustain is not reset by the scanner's loss")

        c.runtime.controller(.disconnected(session: pad))
        flush(c.runtime)
        XCTAssertEqual(bytes(midi).last, [0xB0, 64, 0], "the pad's own loss resets its sustain")
    }

    /// Owner 18.11.: the light bar followed only while the app was in front, because
    /// it hung on the display pump. The runtime hands the color over on Q itself,
    /// without anyone reading the display, once per change.
    func testLightBarColorComesFromTheRuntimeWithoutTheDisplay() throws {
        final class Colors: @unchecked Sendable {
            let lock = NSLock(); var values: [SpatialLayerColor?] = []
            func add(_ c: SpatialLayerColor?) { lock.lock(); values.append(c); lock.unlock() }
            var all: [SpatialLayerColor?] { lock.lock(); defer { lock.unlock() }; return values }
        }
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled()
        try start(c, instrument: scanner)
        let colors = Colors()
        c.runtime.onControllerLight = { colors.add($0) }
        c.runtime.installController(try layout([padNote(channel: 2, note: 50)], scanner: scanner))
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        c.runtime.controller(.state(session: pad, sequence: 1, time: clock.now, .neutral))
        c.runtime.controller(.state(session: pad, sequence: 1_000, time: clock.now, .init(pressed: [.cross])))
        c.runtime.controller(.state(session: pad, sequence: 1_001, time: clock.now, .init(pressed: [.cross])))
        c.runtime.controller(.state(session: pad, sequence: 1_002, time: clock.now, .neutral))
        flush(c.runtime)
        XCTAssertEqual(colors.all, [nil, .purple, nil], "white at rest, the pad's color while pressed, once per change")
    }

    /// P-B: a pad button switches the scanner's scene on Q, the queue's current
    /// scene decides next/previous, and Main hears it through the scene callback.
    func testPadSceneButtonSwitchesTheScannersSceneOnTheQueue() throws {
        final class Scenes: @unchecked Sendable {
            let lock = NSLock(); var ids: [UUID?] = []
            func add(_ s: RuntimeSceneSnapshot) { lock.lock(); ids.append(s.currentSceneID); lock.unlock() }
            var all: [UUID?] { lock.lock(); defer { lock.unlock() }; return ids }
        }
        let cells = Set([PolarDeviceLattice(ring: 100, sector: 180)!])
        let layers = (0..<2).map { index in
            SpatialDocumentLayer(id: UUID(), name: "L\(index)", color: .orange, isVisible: true, isActive: true, isLocked: false, isSoloed: false,
                                 cells: cells, routings: [.init(target: .midiNote(channel: UInt8(index)), program: .singleNote(note: 60 + index, velocity: 90, transition: .legato))],
                                 cellOverrides: [:])
        }
        let a = SpatialScene(name: "A", activeLayerIDs: [layers[0].id]), b = SpatialScene(name: "B", activeLayerIDs: [layers[1].id])
        let document = InstrumentDocument(spatial: try SpatialDocument(latticeVersion: .polarDeviceV2, layers: layers, selectedLayerID: layers[0].id),
                                          detection: .allStagesOff, revision: .init(session: session, counter: 1),
                                          scenes: [a, b], currentSceneID: a.id)
        let scanner = try InstrumentCompiler.compile(document)
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scenes = Scenes()
        c.runtime.onSceneChanged = { scenes.add($0) }
        try start(c, instrument: scanner)
        XCTAssertTrue(bytes(midi).contains([0x90, 60, 90]), "scene A: layer 0 plays")
        let button = ControllerLayer(name: "Next", color: .green, element: .r1,
                                          routing: .init(target: .sceneSwitch(action: .next, dwellSeconds: 0), program: .constant(1)))
        c.runtime.installController(try layout([button], scanner: scanner))
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        c.runtime.controller(.state(session: pad, sequence: 1, time: clock.now, .neutral))
        c.runtime.controller(.state(session: pad, sequence: 2, time: clock.now, .init(pressed: [.r1])))
        c.runtime.controller(.state(session: pad, sequence: 3, time: clock.now, .init(pressed: [.r1])))
        flush(c.runtime)
        // A note held into a muting scene sustains until its cell is left (scene contract).
        XCTAssertFalse(bytes(midi).contains([0x90, 61, 90]), "a held cell does not strike the newly active layer")
        c.runtime.controller(.state(session: pad, sequence: 4, time: clock.now, .neutral))
        c.runtime.controller(.state(session: pad, sequence: 5, time: clock.now, .init(pressed: [.r1])))
        flush(c.runtime)
        let deadline = Date().addingTimeInterval(2)
        while scenes.all.compactMap({ $0 }).count < 2 && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertEqual(scenes.all.compactMap { $0 }.suffix(2), [b.id, a.id], "next wraps from B back to A, once per press")
    }

    /// E1b: a scene switch on Q takes the pad along in the same step. Held
    /// leaving layers end, held arriving ones wait for a fresh press, a scene
    /// without a pad part changes nothing, an empty pad part mutes the pad.
    func testScannerSceneSwitchTakesThePadAlongOnQ() throws {
        let cells = Set([PolarDeviceLattice(ring: 100, sector: 180)!])
        let scannerLayer = SpatialDocumentLayer(id: UUID(), name: "L", color: .orange, isVisible: true, isActive: true, isLocked: false, isSoloed: false,
                                                cells: cells, routings: [.init(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 90, transition: .legato))],
                                                cellOverrides: [:])
        let padA = ControllerLayer(name: "A", color: .orange, element: .cross,
                                   routing: .init(target: .midiNote(channel: 4), program: .singleNote(note: 70, velocity: 90, transition: .retrigger)))
        var padB = ControllerLayer(name: "B", color: .blue, element: .circle,
                                   routing: .init(target: .midiNote(channel: 4), program: .singleNote(note: 72, velocity: 90, transition: .retrigger)))
        padB.isActive = false  // authored muted; scene B wakes it
        let a = SpatialScene(name: "A", activeLayerIDs: [scannerLayer.id], activeControllerLayerIDs: [padA.id])
        let b = SpatialScene(name: "B", activeLayerIDs: [scannerLayer.id], activeControllerLayerIDs: [padB.id])
        let legacy = SpatialScene(name: "Legacy", activeLayerIDs: [scannerLayer.id])
        let silent = SpatialScene(name: "Silent", activeLayerIDs: [scannerLayer.id], activeControllerLayerIDs: [])
        let document = InstrumentDocument(spatial: try SpatialDocument(latticeVersion: .polarDeviceV2, layers: [scannerLayer], selectedLayerID: scannerLayer.id),
                                          detection: .allStagesOff, revision: .init(session: session, counter: 1),
                                          scenes: [a, b, legacy, silent], currentSceneID: a.id)
        let scanner = try InstrumentCompiler.compile(document)
        let compiledPad = try CompiledControllerLayout(.init(layers: [padA, padB]), source: .controller(0), sumEndpoint: scanner.sumMIDIEndpoint,
                                                       established: scanner.outputClaims(), scenes: scanner.scenes.map(\.activeControllerLayerIDs))
        XCTAssertTrue(compiledPad.conflicts.isEmpty)
        XCTAssertEqual(compiledPad.playable.map(\.id), [padA.id], "before any scene: the document's mute state")
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        try start(c, instrument: scanner)
        c.runtime.installController(compiledPad)
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        c.runtime.controller(.state(session: pad, sequence: 1, time: clock.now, .neutral))
        c.runtime.controller(.state(session: pad, sequence: 2, time: clock.now, .init(pressed: [.cross, .circle])))
        flush(c.runtime)
        XCTAssertTrue(bytes(midi).contains([0x94, 70, 90])); XCTAssertFalse(bytes(midi).contains([0x94, 72, 90]))

        var mark = bytes(midi).count
        c.runtime.selectScene(b.id)
        flush(c.runtime)
        var since = Array(bytes(midi)[mark...])
        XCTAssertTrue(since.contains { $0[0] == 0x84 && $0[1] == 70 }, "the leaving pad layer ends in the switch")
        XCTAssertFalse(since.contains([0x94, 72, 90]), "the held arriving layer does not strike")
        c.runtime.controller(.state(session: pad, sequence: 3, time: clock.now, .neutral))
        c.runtime.controller(.state(session: pad, sequence: 4, time: clock.now, .init(pressed: [.circle])))
        flush(c.runtime)
        XCTAssertTrue(bytes(midi).contains([0x94, 72, 90]), "a fresh press plays the scene's layer")

        mark = bytes(midi).count
        c.runtime.selectScene(legacy.id)
        flush(c.runtime)
        XCTAssertFalse(Array(bytes(midi)[mark...]).contains { $0[0] == 0x84 && $0[1] == 72 }, "a scene without a pad part leaves the pad as it is")

        mark = bytes(midi).count
        c.runtime.selectScene(silent.id)
        flush(c.runtime)
        since = Array(bytes(midi)[mark...])
        XCTAssertTrue(since.contains { $0[0] == 0x84 && $0[1] == 72 }, "an empty pad part mutes the pad")
        c.runtime.controller(.state(session: pad, sequence: 5, time: clock.now, .neutral))
        c.runtime.controller(.state(session: pad, sequence: 6, time: clock.now, .init(pressed: [.cross, .circle])))
        flush(c.runtime)
        since = Array(bytes(midi)[mark...])
        XCTAssertFalse(since.contains { $0[0] == 0x94 }, "nothing of the pad plays in the silent scene")

        // Codex E1b rest: a layer no one claims, on the scanner's own target.
        // Q refuses to wake it; activating it in the document meets the
        // scanner's ownership and stays refused — never a silent takeover.
        var foreign = ControllerLayer(name: "F", color: .orange, element: .square,
                                      routing: .init(target: .midiNote(channel: 0), program: .singleNote(note: 50, velocity: 90, transition: .retrigger)))
        foreign.isActive = false
        c.runtime.installController(try CompiledControllerLayout(.init(layers: [padA, padB, foreign]), source: .controller(0), sumEndpoint: scanner.sumMIDIEndpoint,
                                                                 established: scanner.outputClaims(), scenes: scanner.scenes.map(\.activeControllerLayerIDs)))
        c.runtime.setPadSceneActivity(foreign.id, active: true)
        mark = bytes(midi).count
        c.runtime.controller(.state(session: pad, sequence: 7, time: clock.now, .neutral))
        c.runtime.controller(.state(session: pad, sequence: 8, time: clock.now, .init(pressed: [.square])))
        flush(c.runtime)
        XCTAssertFalse(Array(bytes(midi)[mark...]).contains([0x90, 50, 90]), "Q does not wake an unclaimed layer")
        foreign.isActive = true
        let activated = try CompiledControllerLayout(.init(layers: [padA, padB, foreign]), source: .controller(0), sumEndpoint: scanner.sumMIDIEndpoint,
                                                     established: scanner.outputClaims(), scenes: scanner.scenes.map(\.activeControllerLayerIDs))
        XCTAssertNotNil(activated.conflicts[foreign.id], "the scanner owns the target")
        c.runtime.installController(activated)
        mark = bytes(midi).count
        c.runtime.controller(.state(session: pad, sequence: 9, time: clock.now, .neutral))
        c.runtime.controller(.state(session: pad, sequence: 10, time: clock.now, .init(pressed: [.square])))
        flush(c.runtime)
        XCTAssertFalse(Array(bytes(midi)[mark...]).contains([0x90, 50, 90]), "no takeover of the scanner's target")
    }

    /// E1b review A/B: a preset replacement (same session, reused ids, same
    /// mute bits) starts the pad from its document again; an install that only
    /// advances the scene generation is no scene recall and keeps a mute made
    /// inside the running scene.
    func testPresetReplacementResetsThePadAndAnInstallIsNoSceneRecall() throws {
        final class Snapshots: @unchecked Sendable {
            let lock = NSLock(); var last: RuntimeSceneSnapshot?
            func set(_ s: RuntimeSceneSnapshot) { lock.lock(); last = s; lock.unlock() }
            var value: RuntimeSceneSnapshot? { lock.lock(); defer { lock.unlock() }; return last }
        }
        let cells = Set([PolarDeviceLattice(ring: 100, sector: 180)!])
        let layers = (0..<2).map { index in
            SpatialDocumentLayer(id: UUID(), name: "L\(index)", color: .orange, isVisible: true, isActive: true, isLocked: false, isSoloed: false,
                                 cells: cells, routings: [.init(target: .midiNote(channel: UInt8(index)), program: .singleNote(note: 60 + index, velocity: 90, transition: .legato))],
                                 cellOverrides: [:])
        }
        let padA = ControllerLayer(name: "A", color: .orange, element: .cross,
                                   routing: .init(target: .midiNote(channel: 4), program: .singleNote(note: 70, velocity: 90, transition: .retrigger)))
        let padB = ControllerLayer(name: "B", color: .blue, element: .circle,
                                   routing: .init(target: .midiNote(channel: 4), program: .singleNote(note: 72, velocity: 90, transition: .retrigger)))
        let sceneID = UUID()
        func scanner(_ counter: UInt64, scannerLayers: [SpatialDocumentLayer]) throws -> CompiledInstrument {
            let scene = SpatialScene(id: sceneID, name: "B", activeLayerIDs: Set(scannerLayers.map(\.id)), activeControllerLayerIDs: [padB.id])
            let document = InstrumentDocument(spatial: try SpatialDocument(latticeVersion: .polarDeviceV2, layers: scannerLayers, selectedLayerID: scannerLayers[0].id),
                                              detection: .allStagesOff, revision: .init(session: session, counter: counter),
                                              scenes: [scene], currentSceneID: sceneID)
            return try InstrumentCompiler.compile(document)
        }
        func padPlan(for instrument: CompiledInstrument) throws -> CompiledControllerLayout {
            try CompiledControllerLayout(.init(layers: [padA, padB]), source: .controller(0), sumEndpoint: instrument.sumMIDIEndpoint,
                                         established: instrument.outputClaims(), scenes: instrument.scenes.map(\.activeControllerLayerIDs))
        }
        let first = try scanner(1, scannerLayers: layers)
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let snapshots = Snapshots()
        c.runtime.onSceneChanged = { snapshots.set($0) }
        try start(c, instrument: first)
        c.runtime.installController(try padPlan(for: first))
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        c.runtime.controller(.state(session: pad, sequence: 1, time: clock.now, .neutral))
        c.runtime.selectScene(sceneID)
        c.runtime.setPadSceneActivity(padB.id, active: false)  // muted inside the running scene
        flush(c.runtime)
        let deadline = Date().addingTimeInterval(2)
        while snapshots.value?.currentSceneID != sceneID && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        let generation = try XCTUnwrap(snapshots.value?.generation)

        // A structural scanner install inside the same scene (one scene layer gone).
        let shrunk = try scanner(2, scannerLayers: [layers[0]])
        c.runtime.install(shrunk.stampingScene(generation: generation), controller: try padPlan(for: shrunk))
        var sequence: UInt64 = 2
        func press(_ elements: Set<ControllerElement>) -> [[UInt8]] {
            let mark = bytes(midi).count
            sequence += 1; c.runtime.controller(.state(session: pad, sequence: sequence, time: clock.now, .neutral))
            sequence += 1; c.runtime.controller(.state(session: pad, sequence: sequence, time: clock.now, .init(pressed: elements)))
            flush(c.runtime)
            return Array(bytes(midi)[mark...])
        }
        var played = press([.cross, .circle])
        XCTAssertFalse(played.contains([0x94, 72, 90]), "the install is no recall: B stays muted in the scene")
        XCTAssertFalse(played.contains([0x94, 70, 90]), "and A stays out of the scene")

        // Loading the preset again: same session, same ids, same bits → document state.
        c.runtime.install(try scanner(3, scannerLayers: layers).stampingScene(generation: generation, replacing: true),
                          controller: try padPlan(for: first), resetsPadScene: true)
        played = press([.cross, .circle])
        XCTAssertTrue(played.contains([0x94, 70, 90]) && played.contains([0x94, 72, 90]), "the replaced preset starts from its own mute state")
    }

    func testControllerLossLeavesScannerNotesSounding() throws {
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled()
        try start(c, instrument: scanner)
        let scannerNotes = midi.sounding
        XCTAssertFalse(scannerNotes.isEmpty)
        c.runtime.installController(try layout([padNote(channel: 2, note: 50)], scanner: scanner))
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        c.runtime.controller(.state(session: pad, sequence: 1, time: clock.now, .neutral)) // first report: nothing held
        c.runtime.controller(.state(session: pad, sequence: 1_000, time: clock.now, .init(pressed: [.cross])))
        flush(c.runtime)
        XCTAssertEqual(midi.sounding, scannerNotes.union([2 * 128 + 50]))
        // A later scanner frame reconciles the port against both sources' notes.
        c.runtime.frame(profile(2, time: 10.04))
        flush(c.runtime)
        XCTAssertTrue(midi.sounding.contains(2 * 128 + 50), "a scanner frame does not turn the pad's note off")
        c.runtime.controller(.disconnected(session: pad))
        flush(c.runtime)
        XCTAssertEqual(midi.sounding, scannerNotes, "only the pad's note ended")
        XCTAssertEqual(midi.duplicateOns, 0)
    }

    func testPanicReleasesBothSourcesAndHeldPadStaysSilent() throws {
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled()
        try start(c, instrument: scanner)
        c.runtime.installController(try layout([padNote(channel: 2, note: 50)], scanner: scanner))
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        c.runtime.controller(.state(session: pad, sequence: 1, time: clock.now, .neutral)) // first report: nothing held
        c.runtime.controller(.state(session: pad, sequence: 1_000, time: clock.now, .init(pressed: [.cross])))
        c.runtime.panic()
        c.runtime.controller(.state(session: pad, sequence: 1_002, time: clock.now, .init(pressed: [.cross])))
        flush(c.runtime)
        XCTAssertFalse(midi.sounding.contains(2 * 128 + 50), "the still held pad button stays silent after Panic")
        c.runtime.controller(.state(session: pad, sequence: 1_003, time: clock.now, .neutral))
        c.runtime.controller(.state(session: pad, sequence: 1_004, time: clock.now, .init(pressed: [.cross])))
        flush(c.runtime)
        XCTAssertTrue(midi.sounding.contains(2 * 128 + 50), "a fresh press plays again")
    }

    /// Codex review 18.11. (6): an Audio Unit release reaches the pad's ledger;
    /// its MIDI note stays, and the held pad does not replay the AU note.
    func testAudioChannelReleaseEndsThePadsAudioUnitNoteOnly() throws {
        let midi = FakeBoundary(), au = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi, au: au)
        let scanner = try compiled(notes: false)
        try start(c, instrument: scanner)
        let auNote = ControllerLayer(name: "AU", color: .blue, element: .cross,
            routing: .init(target: .audioUnitNote(channel: 0, stripID: InstrumentChannel.legacyID), program: .singleNote(note: 40, velocity: 90, transition: .retrigger)))
        c.runtime.installController(try layout([auNote, padNote(channel: 2, note: 50)], scanner: scanner))
        c.runtime.simulateController(.init(pressed: [.cross]))
        flush(c.runtime)
        XCTAssertEqual(au.sounding, [40]); XCTAssertEqual(midi.sounding, [2 * 128 + 50])
        c.runtime.releaseAudioChannel(InstrumentChannel.legacyID)
        c.runtime.frame(profile(2, time: 10.04))
        flush(c.runtime)
        XCTAssertEqual(au.sounding, [], "the pad's AU note ended with the strip")
        XCTAssertEqual(midi.sounding, [2 * 128 + 50], "its MIDI note stays")
        XCTAssertEqual(au.duplicateOns, 0)
    }

    /// Codex follow-up A: queued reports are never thinned. With Q held, every
    /// accepted press/release edge sounds in order; beyond the limit one
    /// source-local release follows and the held element stays silent.
    func testControllerBacklogKeepsEveryAcceptedEdgeThenReleasesOnce() throws {
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled(notes: false)
        try start(c, instrument: scanner)
        c.runtime.installController(try layout([padNote(channel: 2, note: 50)], scanner: scanner))
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        c.runtime.controller(.state(session: pad, sequence: 1, time: clock.now, .neutral))
        flush(c.runtime)
        let gate = DispatchSemaphore(value: 0), held = DispatchSemaphore(value: 0)
        let once = NSLock(); var blocked = false
        midi.setHook { _ in
            once.lock(); let first = !blocked; blocked = true; once.unlock()
            if first { held.signal(); gate.wait() }
        }
        // The first press blocks Q inside its send; everything after queues.
        c.runtime.controller(.state(session: pad, sequence: 2, time: clock.now, .init(pressed: [.cross])))
        held.wait()
        let limit = PerformanceRuntime.controllerBacklogLimit
        for index in 0..<(limit + 40) {
            let pressed: Set<ControllerElement> = index % 2 == 0 ? [] : [.cross]
            c.runtime.controller(.state(session: pad, sequence: UInt64(3 + index), time: clock.now, .init(pressed: pressed)))
        }
        gate.signal()
        flush(c.runtime)
        midi.setHook(nil)
        let ons = bytes(midi).filter { $0 == [0x92, 50, 90] }.count
        // Accepted: the blocking press + `limit` queued reports (alternating up, down …).
        XCTAssertEqual(ons, 1 + limit / 2, "every accepted press sounds; nothing is thinned")
        XCTAssertEqual(midi.duplicateOns, 0)
        XCTAssertTrue(midi.sounding.isEmpty, "the overload release leaves nothing sounding")
        XCTAssertEqual(c.runtime.diagnostics.controllerAggregate.refused, 40, "refused reports are counted, not hidden")
        c.runtime.controller(.state(session: pad, sequence: 10_000, time: clock.now, .init(pressed: [.cross])))
        flush(c.runtime)
        XCTAssertTrue(midi.sounding.isEmpty, "held through the overload: silent until released")
        c.runtime.controller(.state(session: pad, sequence: 10_001, time: clock.now, .neutral))
        c.runtime.controller(.state(session: pad, sequence: 10_002, time: clock.now, .init(pressed: [.cross])))
        flush(c.runtime)
        XCTAssertEqual(midi.sounding, [2 * 128 + 50])
    }

    /// Codex follow-up C: when the scanner newly claims a target the pad holds,
    /// scanner plan and pad plan change in ONE command: the pad's note ends
    /// before anything of the new scanner plan, and the pad never plays it again.
    func testOwnershipChangeIsOneCommandPadOffBeforeScannerOn() throws {
        let au = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, au: au)
        let old = try compiled(notes: false)
        try start(c, instrument: old)
        let auPad = ControllerLayer(name: "AU", color: .blue, element: .cross,
            routing: .init(target: .audioUnitNote(channel: 0, stripID: InstrumentChannel.legacyID), program: .singleNote(note: 40, velocity: 90, transition: .retrigger)))
        c.runtime.installController(try layout([auPad], scanner: old))
        c.runtime.simulateController(.init(pressed: [.cross]))
        flush(c.runtime)
        XCTAssertEqual(au.sounding, [40])
        let new = try compiled(2, notes: true)
        let before = au.receipts.count
        c.runtime.install(new, controller: try layout([auPad], scanner: new))
        c.runtime.frame(profile(2, time: 10.04))
        c.runtime.simulateController(.init(pressed: [.cross, .circle]))
        flush(c.runtime)
        let after = Array(au.receipts[before...].map(\.bytes))
        let padOff = try XCTUnwrap(after.firstIndex(of: [0x80, 40, 0]), "the pad's note ends")
        let scannerOn = try XCTUnwrap(after.firstIndex { $0[0] == 0x90 }, "the scanner plays its new target")
        XCTAssertLessThan(padOff, scannerOn, "old owner off before the new owner's first on")
        XCTAssertFalse(after.contains([0x90, 40, 90]), "the refused pad never plays the target again")
        XCTAssertFalse(au.sounding.contains(40))
        XCTAssertEqual(au.duplicateOns, 0)
    }

    /// Device reports are timed from their callback time to the router's
    /// return on Q; the on-screen simulation is no device report and not timed.
    func testDeviceReportsAreTimedFromCallbackToRouterReturn() throws {
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled(notes: false)
        try start(c, instrument: scanner)
        c.runtime.installController(try layout([padNote(channel: 2, note: 50)], scanner: scanner))
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        c.runtime.controller(.state(session: pad, sequence: 1, time: clock.now - 0.004, .neutral))
        c.runtime.controller(.state(session: pad, sequence: 2, time: clock.now - 0.002, .init(pressed: [.cross])))
        c.runtime.simulateController(.init(pressed: [.circle]))
        flush(c.runtime)
        let timings = c.runtime.diagnostics.controllerTimings
        XCTAssertEqual(c.runtime.diagnostics.controllerTimingCount, 2, "two device reports, no simulation")
        XCTAssertEqual(timings.map(\.ordinal), [1, 2])
        XCTAssertEqual(timings[0].totalMilliseconds, 4, accuracy: 1e-6)
        XCTAssertEqual(timings[1].queueMilliseconds, 2, accuracy: 1e-6)
        XCTAssertEqual(midi.sounding, [2 * 128 + 50], "measuring does not change what plays")
    }

    /// Codex A/B: a 60 s window with 3,600 reports overflows the 2,048 sample
    /// ring; the aggregate still counts every report, keeps the slow start in
    /// p95 and the early gap as the maximum interval.
    func testWindowAggregateCoversEveryReportBeyondTheSampleRing() throws {
        let clock = FakeClock()
        let c = composition(clock: clock, midi: FakeBoundary())
        try start(c, instrument: try compiled(notes: false))
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        flush(c.runtime)
        let begin = c.runtime.diagnostics.controllerAggregate
        var received = clock.now
        for index in 0..<3_600 {
            // First 300 reports arrive 20 ms before Q handles them; an early 500 ms gap.
            let late = index < 300 ? 0.020 : 0
            received += index == 10 ? 0.5 : 1.0 / 60
            clock.advance(received + late)
            c.runtime.controller(.state(session: pad, sequence: UInt64(index + 1), time: received, .neutral))
            flush(c.runtime)
        }
        flush(c.runtime)
        let window = c.runtime.diagnostics.controllerAggregate.since(begin)
        XCTAssertEqual(window.processed, 3_600, "every report, not only the ring's 2,048")
        XCTAssertEqual(c.runtime.diagnostics.controllerTimings.count, 2_048)
        XCTAssertEqual(window.refused, 0)
        let latency = try XCTUnwrap(ControllerReportAggregate.quantiles(window.latency, width: ControllerReportAggregate.latencyBinMilliseconds))
        XCTAssertGreaterThanOrEqual(latency.p95, 20, "300 of 3,600 slow reports (8 %) stay in p95")
        XCTAssertEqual(latency.count, 3_600)
        let interval = try XCTUnwrap(ControllerReportAggregate.quantiles(window.interval, width: ControllerReportAggregate.intervalBinMilliseconds))
        XCTAssertGreaterThanOrEqual(interval.max, 500, "the early gap is the maximum")
        XCTAssertEqual(interval.p50, 17, "16.7 ms lies in the 16–17 ms bin")
        XCTAssertFalse(interval.openEnded)
    }

    func testScannerOwnedNotesAreRefusedToThePad() throws {
        let scanner = try compiled()
        let compiled = try layout([padNote(channel: 0, note: 50), sustain(channel: 0)], scanner: scanner)
        XCTAssertEqual(compiled.playable.map(\.name), ["Sustain"], "the scanner plays channel 1's notes; the pad may only add controls")
        XCTAssertEqual(compiled.conflicts.values.first?.owner, .scanner)
    }

    func testSimulationPlaysWithoutADeviceAndDisplaysThePlayingAssignment() throws {
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled()
        try start(c, instrument: scanner)
        let note = padNote(channel: 3, note: 45)
        c.runtime.installController(try layout([note], scanner: scanner))
        c.runtime.simulateController(.init(pressed: [.cross]))
        flush(c.runtime)
        XCTAssertTrue(midi.sounding.contains(3 * 128 + 45))
        XCTAssertEqual(c.mailbox.read()?.controller.playingAssignmentIDs, [note.id])
        c.runtime.simulateController(.neutral)
        flush(c.runtime)
        XCTAssertFalse(midi.sounding.contains(3 * 128 + 45))
    }

    // MARK: Tilt (BEWEGUNG G1)

    private func tiltCC(channel: UInt8, active: Bool = true) -> ControllerLayer {
        var layer = ControllerLayer(name: "Tilt", color: .blue, element: .tilt,
                                    routing: .init(target: .midiCC(channel: channel, controller: 74),
                                                   program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)))
        layer.isActive = active
        return layer
    }

    /// The sensors run only while the effective plan plays the tilt; Q says so once per change.
    /// TAP: a tap button reaches Main once per press with the runtime clock's
    /// time of its report; it sends nothing and claims no output.
    func testAPadTapButtonCallsTheTapOncePerPressWithItsTime() throws {
        final class Taps: @unchecked Sendable {
            let lock = NSLock(); var values: [TempoTapRequest] = []
            func add(_ v: TempoTapRequest) { lock.lock(); values.append(v); lock.unlock() }
            var all: [TempoTapRequest] { lock.lock(); defer { lock.unlock() }; return values }
        }
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled()
        try start(c, instrument: scanner)
        let taps = Taps()
        c.runtime.onTempoTap = { taps.add($0) }
        let button = ControllerLayer(name: "Tap", color: .green, element: .r1, routing: .init(target: .tempoTap, program: .constant(1)))
        let compiled = try layout([button], scanner: scanner)
        XCTAssertTrue(compiled.layout.claims(source: .controller(0), sumEndpoint: nil).isEmpty, "a tap claims no output")
        c.runtime.installController(compiled)
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        c.runtime.controller(.state(session: pad, sequence: 1, time: clock.now, .neutral))
        flush(c.runtime)
        let before = midi.receipts.count
        var times: [Double] = []
        for (index, step) in [0.5, 0.5, 0.5].enumerated() {
            clock.advance(step)
            times.append(clock.now)
            c.runtime.controller(.state(session: pad, sequence: UInt64(2 + index * 3), time: clock.now, .init(pressed: [.r1])))
            c.runtime.controller(.state(session: pad, sequence: UInt64(3 + index * 3), time: clock.now, .init(pressed: [.r1])))
            c.runtime.controller(.state(session: pad, sequence: UInt64(4 + index * 3), time: clock.now, .neutral))
            flush(c.runtime)
        }
        XCTAssertEqual(taps.all.map(\.time), times, "one tap per press, at the report's time")
        XCTAssertEqual(Set(taps.all.map(\.session)), [scanner.revision.session])
        XCTAssertTrue(taps.all.allSatisfy { c.runtime.isCurrent($0) })
        XCTAssertEqual(midi.receipts.count, before, "a tap sends no MIDI")
        // Codex TAP B: Panic voids every tap accepted before it.
        c.runtime.panic(); flush(c.runtime)
        XCTAssertFalse(taps.all.contains { c.runtime.isCurrent($0) }, "a tap from before Panic is void")
    }

    /// Codex TAP B: a stop, Panic or new session voids a tap the moment it is
    /// requested, while Q is still blocked behind the tap (deterministic: the tap
    /// callback itself holds Q until the test lets it go).
    func testABoundaryRequestedWhileQIsBlockedVoidsTheTapAtOnce() throws {
        final class Gate: @unchecked Sendable {
            let lock = NSLock(); var taps: [TempoTapRequest] = []
            let arrived = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
            func hold(_ tap: TempoTapRequest) { lock.lock(); taps.append(tap); lock.unlock(); arrived.signal(); release.wait() }
            var all: [TempoTapRequest] { lock.lock(); defer { lock.unlock() }; return taps }
        }
        let scanner = try compiled()
        for boundary in ["panic", "stop", "session"] {
            let midi = FakeBoundary(), clock = FakeClock()
            let c = composition(clock: clock, midi: midi)
            try start(c, instrument: scanner)
            let gate = Gate()
            c.runtime.onTempoTap = { gate.hold($0) }
            c.runtime.installController(try layout([ControllerLayer(name: "Tap", color: .green, element: .r1,
                                                                    routing: .init(target: .tempoTap, program: .constant(1)))], scanner: scanner))
            c.runtime.controller(.connected(session: pad, name: "DualSense"))
            c.runtime.controller(.state(session: pad, sequence: 1, time: 1, .neutral))
            c.runtime.controller(.state(session: pad, sequence: 2, time: 2, .init(pressed: [.r1])))
            XCTAssertEqual(gate.arrived.wait(timeout: .now() + 2), .success, boundary)
            let tap = try XCTUnwrap(gate.all.first)
            XCTAssertTrue(c.runtime.isCurrent(tap), "\(boundary): current before the boundary")
            // Codex TAP B rest: a second press is queued BEFORE the boundary is requested.
            c.runtime.controller(.state(session: pad, sequence: 3, time: 3, .neutral))
            c.runtime.controller(.state(session: pad, sequence: 4, time: 4, .init(pressed: [.r1])))
            switch boundary {
            case "panic": c.runtime.panic()
            case "stop": c.runtime.stop()
            default:
                let cells = Set([PolarDeviceLattice(ring: 100, sector: 180)!])
                let layer = SpatialDocumentLayer(id: UUID(), name: "B", color: .orange, isVisible: true, isActive: true, isLocked: false, isSoloed: false,
                                                 cells: cells, routings: [.init(target: .midiNote(channel: 5), program: .singleNote(note: 70, velocity: 90, transition: .legato))],
                                                 cellOverrides: [:])
                let document = InstrumentDocument(spatial: try SpatialDocument(latticeVersion: .polarDeviceV2, layers: [layer], selectedLayerID: layer.id),
                                                  detection: .allStagesOff, revision: .init(session: other, counter: 1))
                c.runtime.install(try InstrumentCompiler.compile(document))
            }
            XCTAssertFalse(c.runtime.isCurrent(tap), "\(boundary): void at the request, Q still blocked")
            // Q reads the second press after the request, before the boundary applies.
            gate.release.signal()
            XCTAssertEqual(gate.arrived.wait(timeout: .now() + 2), .success, "\(boundary): second press")
            let second = try XCTUnwrap(gate.all.last)
            XCTAssertFalse(c.runtime.isCurrent(second), "\(boundary): a press read between request and application is void")
            gate.release.signal()
            flush(c.runtime)
            XCTAssertFalse(c.runtime.isCurrent(second), "\(boundary): and stays void")
            XCTAssertFalse(c.runtime.isCurrent(tap), "\(boundary): still void after Q applied it")
            c.runtime.onTempoTap = nil
        }
    }

    /// Codex TAP A: a busy Q never bends the intervals; each press keeps the
    /// input time of its report, whenever Q reads it.
    func testTapsQueuedBehindABusyQueueKeepTheirInputTimes() throws {
        final class Taps: @unchecked Sendable {
            let lock = NSLock(); var values: [Double] = []
            func add(_ v: Double) { lock.lock(); values.append(v); lock.unlock() }
            var all: [Double] { lock.lock(); defer { lock.unlock() }; return values }
        }
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled()
        try start(c, instrument: scanner)
        let taps = Taps()
        c.runtime.onTempoTap = { taps.add($0.time) }
        c.runtime.installController(try layout([ControllerLayer(name: "Tap", color: .green, element: .r1,
                                                                routing: .init(target: .tempoTap, program: .constant(1)))], scanner: scanner))
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        c.runtime.controller(.state(session: pad, sequence: 1, time: 9, .neutral))
        // The runtime clock stands still while four presses half a second apart queue up.
        for (index, time) in [10.0, 10.5, 11.0, 11.5].enumerated() {
            c.runtime.controller(.state(session: pad, sequence: UInt64(2 + index * 2), time: time, .init(pressed: [.r1])))
            c.runtime.controller(.state(session: pad, sequence: UInt64(3 + index * 2), time: time + 0.1, .neutral))
        }
        flush(c.runtime)
        XCTAssertEqual(taps.all, [10, 10.5, 11, 11.5])
    }

    /// BEWEGUNG G3: Q hands the motor its strength only on change: the trigger's
    /// travel while it plays, 0 on release, on Panic while held and on sleep.
    func testTheVibrationStrengthFollowsTheTriggerAndIsStillOnEveryRelease() throws {
        final class Levels: @unchecked Sendable {
            let lock = NSLock(); var values: [Double] = []
            func add(_ v: Double) { lock.lock(); values.append(v); lock.unlock() }
            var all: [Double] { lock.lock(); defer { lock.unlock() }; return values }
        }
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled()
        try start(c, instrument: scanner)
        let levels = Levels()
        c.runtime.onControllerHaptic = { request in
            levels.add(request.strength)
            if request.strength > 0 { XCTAssertEqual(request.session, self.pad, "meant for the connected pad") } else { XCTAssertNil(request.session) }
        }
        let rumble = ControllerLayer(name: "Rumble", color: .green, element: .r2,
                                     routing: .init(target: .controllerHaptic, program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)))
        c.runtime.installController(try layout([rumble], scanner: scanner))
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        c.runtime.controller(.state(session: pad, sequence: 1, time: 1, .neutral))
        flush(c.runtime)
        let before = midi.receipts.count
        c.runtime.controller(.state(session: pad, sequence: 2, time: 2, .init(values: [.r2: 0.6])))
        c.runtime.controller(.state(session: pad, sequence: 3, time: 3, .init(values: [.r2: 0.6])))
        c.runtime.controller(.state(session: pad, sequence: 4, time: 4, .neutral))
        flush(c.runtime)
        c.runtime.controller(.state(session: pad, sequence: 5, time: 5, .init(values: [.r2: 1])))
        flush(c.runtime)
        XCTAssertEqual(midi.receipts.count, before, "vibration sends no MIDI")
        c.runtime.panic(); flush(c.runtime)
        c.runtime.controller(.state(session: pad, sequence: 6, time: 6, .neutral))
        c.runtime.controller(.state(session: pad, sequence: 7, time: 7, .init(values: [.r2: 1])))
        flush(c.runtime)
        c.runtime.sleep(); flush(c.runtime)
        let all = levels.all
        XCTAssertEqual(all.first, 0, "still at the start")
        XCTAssertTrue(all.contains { $0 > 0.3 && $0 < 0.9 }, "the trigger's travel: \(all)")
        XCTAssertEqual(zip(all, all.dropFirst()).filter { $0.0 == $0.1 }.count, 0, "only on change: \(all)")
        XCTAssertEqual(all.last, 0, "asleep: still")
        XCTAssertGreaterThanOrEqual(all.filter { $0 == 0 }.count, 4, "start, release, Panic, sleep: \(all)")
    }

    func testTheMotionDemandFollowsTheEffectivePlanOncePerChange() throws {
        final class Flags: @unchecked Sendable {
            let lock = NSLock(); var values: [Bool] = []
            func add(_ v: ControllerMotionDemand) { lock.lock(); values.append(v.tilt); lock.unlock() }
            var all: [Bool] { lock.lock(); defer { lock.unlock() }; return values }
        }
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled()
        try start(c, instrument: scanner)
        let flags = Flags()
        c.runtime.onControllerMotionDemand = { flags.add($0) }
        c.runtime.installController(try layout([padNote(channel: 2, note: 50)], scanner: scanner))
        flush(c.runtime)
        c.runtime.installController(try layout([padNote(channel: 2, note: 50), tiltCC(channel: 3)], scanner: scanner))
        flush(c.runtime)
        c.runtime.installController(try layout([padNote(channel: 2, note: 50), tiltCC(channel: 3)], scanner: scanner))
        flush(c.runtime)
        c.runtime.installController(try layout([tiltCC(channel: 3, active: false)], scanner: scanner))
        flush(c.runtime)
        XCTAssertEqual(flags.all, [false, true, false], "off without a tilt layer, on with one, off when it is muted")
    }

    /// The measured tilt plays like a stick: its position moves the control, a
    /// report without tilt (sensors off, rest set, device lost) returns it to rest.
    func testTheTiltPlaysLikeAStickAndAReportWithoutItReturnsToRest() throws {
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled()
        try start(c, instrument: scanner)
        c.runtime.installController(try layout([tiltCC(channel: 3)], scanner: scanner))
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        c.runtime.controller(.state(session: pad, sequence: 1, time: clock.now, .neutral))
        c.runtime.controller(.state(session: pad, sequence: 2, time: clock.now, .init(positions: [.tilt: .init(x: 1, y: 0)])))
        flush(c.runtime)
        XCTAssertTrue(bytes(midi).contains([0xB3, 74, 127]), "full right tilt sends the top of the range")
        c.runtime.controller(.state(session: pad, sequence: 3, time: clock.now, .init(pressed: [.cross], positions: [.tilt: .init(x: 1, y: 0)])))
        flush(c.runtime)
        let held = bytes(midi).count
        c.runtime.controller(.state(session: pad, sequence: 4, time: clock.now, .init(pressed: [.cross])))
        flush(c.runtime)
        XCTAssertTrue(Array(bytes(midi)[held...]).contains { $0[0] == 0xB3 && $0[1] == 74 && (63...64).contains($0[2]) },
                      "without a tilt the control returns to its centre rest value")
    }

    /// Codex G1 A: sleep ends the sensor demand, a wake asks again (the source
    /// then starts from the pad as held), quit ends it for good.
    func testSleepWakeAndQuitEndAndRenewTheMotionDemand() throws {
        final class Flags: @unchecked Sendable {
            let lock = NSLock(); var values: [Bool] = []
            func add(_ v: ControllerMotionDemand) { lock.lock(); values.append(v.tilt); lock.unlock() }
            var all: [Bool] { lock.lock(); defer { lock.unlock() }; return values }
        }
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled()
        try start(c, instrument: scanner)
        let flags = Flags()
        c.runtime.onControllerMotionDemand = { flags.add($0) }
        c.runtime.installController(try layout([tiltCC(channel: 3)], scanner: scanner))
        flush(c.runtime)
        c.runtime.sleep(); flush(c.runtime)
        c.runtime.wake(); flush(c.runtime)
        c.runtime.terminate(ack: {}); flush(c.runtime)
        c.runtime.installController(try layout([tiltCC(channel: 3)], scanner: scanner)); flush(c.runtime)
        XCTAssertEqual(flags.all, [true, false, true, false], "on, off in sleep, on after wake, off for good at quit")
    }

    /// Format 17: a jolt toggles its note (press on, next press off) while the
    /// other held buttons play on; the demand names the jolt, not the tilt.
    func testAJoltTogglesItsNoteAndTheDemandNamesTheJolt() throws {
        final class Demands: @unchecked Sendable {
            let lock = NSLock(); var values: [ControllerMotionDemand] = []
            func add(_ v: ControllerMotionDemand) { lock.lock(); values.append(v); lock.unlock() }
            var all: [ControllerMotionDemand] { lock.lock(); defer { lock.unlock() }; return values }
        }
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled()
        try start(c, instrument: scanner)
        let demands = Demands()
        c.runtime.onControllerMotionDemand = { demands.add($0) }
        let jolt = ControllerLayer(name: "Jolt", color: .orange, element: .shake,
                                   routing: .init(target: .midiNote(channel: 4), program: .singleNote(note: 40, velocity: 100, transition: .toggle)))
        c.runtime.installController(try layout([padNote(channel: 2, note: 50), jolt], scanner: scanner))
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        c.runtime.controller(.state(session: pad, sequence: 1, time: clock.now, .neutral))
        c.runtime.controller(.state(session: pad, sequence: 2, time: clock.now, .init(pressed: [.cross])))
        c.runtime.controller(.state(session: pad, sequence: 3, time: clock.now, .init(pressed: [.cross, .shake])))
        c.runtime.controller(.state(session: pad, sequence: 4, time: clock.now, .init(pressed: [.cross])))
        flush(c.runtime)
        XCTAssertTrue(bytes(midi).contains([0x94, 40, 100]), "the jolt switches its note on")
        XCTAssertTrue(bytes(midi).contains([0x92, 50, 90]), "the held button sounds")
        XCTAssertFalse(bytes(midi).contains { $0[0] == 0x84 || ($0[0] == 0x94 && $0[1] == 40 && $0[2] == 0) }, "its release keeps the note")
        XCTAssertFalse(bytes(midi).contains { ($0[0] == 0x82 || $0[0] == 0x92) && $0[1] == 50 && ($0[0] == 0x82 || $0[2] == 0) }, "the held button plays on")
        // Past the toggle guard: the report's own time counts, no timer.
        c.runtime.controller(.state(session: pad, sequence: 5, time: clock.now + 3, .init(pressed: [.cross, .shake])))
        c.runtime.controller(.state(session: pad, sequence: 6, time: clock.now + 3.1, .init(pressed: [.cross])))
        flush(c.runtime)
        XCTAssertTrue(bytes(midi).contains { ($0[0] == 0x84 || $0[0] == 0x94) && $0[1] == 40 && ($0[0] == 0x84 || $0[2] == 0) }, "the next jolt ends it")
        XCTAssertEqual(demands.all.last, ControllerMotionDemand(tilt: false, shake: true))
    }

    /// Codex R1 P2: a jolt on a fixed controller fires exactly once and
    /// returns at once, however many reports still hold it; a held button plays
    /// on; the next real jolt fires again.
    func testAJoltOnAFixedControllerFiresOnceAndReturnsAtOnce() throws {
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled()
        try start(c, instrument: scanner)
        let jolt = ControllerLayer(name: "Jolt", color: .orange, element: .shake,
                                   routing: .init(target: .midiCC(channel: 5, controller: 80), program: .constant(1)))
        c.runtime.installController(try layout([padNote(channel: 2, note: 50), jolt], scanner: scanner))
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        var sequence: UInt64 = 0
        func report(_ pressed: Set<ControllerElement>, l2: Double = 0) {
            sequence += 1
            c.runtime.controller(.state(session: pad, sequence: sequence, time: clock.now, .init(pressed: pressed, values: [.l2: l2])))
        }
        report([])
        report([.cross])
        report([.cross, .shake]); report([.cross, .shake], l2: 0.3); report([.cross, .shake], l2: 0.5)
        report([.cross])
        flush(c.runtime)
        let cc = bytes(midi).filter { $0[0] == 0xB5 && $0[1] == 80 }
        XCTAssertEqual(cc, [[0xB5, 80, 127], [0xB5, 80, 0]], "one trigger value, one return")
        XCTAssertTrue(bytes(midi).contains([0x92, 50, 90]))
        XCTAssertFalse(bytes(midi).contains { ($0[0] == 0x82 || $0[0] == 0x92) && $0[1] == 50 && ($0[0] == 0x82 || $0[2] == 0) }, "the held button plays on")
        report([.cross, .shake]); report([.cross])
        flush(c.runtime)
        XCTAssertEqual(bytes(midi).filter { $0[0] == 0xB5 && $0[1] == 80 }.count, 4, "the next jolt fires again")
    }

    /// R2: the trigger feel follows the plan for the pad's session; Panic and a
    /// user stop keep each trigger off until a later report shows it released;
    /// sleep, quit and a lost pad switch both off.
    func testTheTriggerFeelFollowsThePlanAndPanicHoldsItOffUntilReleased() throws {
        final class Requests: @unchecked Sendable {
            let lock = NSLock(); var values: [ControllerTriggerRequest] = []
            func add(_ v: ControllerTriggerRequest) { lock.lock(); values.append(v); lock.unlock() }
            var last: ControllerTriggerRequest? { lock.lock(); defer { lock.unlock() }; return values.last }
            var all: [ControllerTriggerRequest] { lock.lock(); defer { lock.unlock() }; return values }
        }
        let midi = FakeBoundary(), clock = FakeClock()
        let c = composition(clock: clock, midi: midi)
        let scanner = try compiled()
        try start(c, instrument: scanner)
        let requests = Requests()
        c.runtime.onControllerTriggers = { requests.add($0) }
        let sweep = ControllerLayer(name: "Sweep", color: .blue, element: .l2,
                                    routing: .init(target: .midiCC(channel: 3, controller: 74), program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)))
        c.runtime.installController(try layout([sweep], scanner: scanner))
        flush(c.runtime)
        XCTAssertEqual(requests.last, .off, "no pad, no feel")
        c.runtime.controller(.connected(session: pad, name: "DualSense"))
        var sequence: UInt64 = 0
        func report(l2: Double) {
            sequence += 1
            c.runtime.controller(.state(session: pad, sequence: sequence, time: clock.now, .init(values: [.l2: l2])))
            flush(c.runtime)
        }
        report(l2: 0)
        let resist = ControllerTriggerRequest(session: pad, l2: .resistance(start: ControllerDocument().triggerThreshold, strength: ControllerTriggerFeel.resistanceStrength), r2: .off)
        XCTAssertEqual(requests.last, resist)
        report(l2: 0.6)
        c.runtime.panic(); flush(c.runtime)
        XCTAssertEqual(requests.last, .off, "Panic: off")
        report(l2: 0.5)
        XCTAssertEqual(requests.last, .off, "still held: stays off, no immediate return")
        // Codex R2 A: an old or foreign report the engine refuses frees nothing.
        c.runtime.controller(.state(session: pad, sequence: 1, time: clock.now, .init(values: [.l2: 0])))
        c.runtime.controller(.state(session: UUID(), sequence: 999, time: clock.now, .init(values: [.l2: 0])))
        flush(c.runtime)
        XCTAssertEqual(requests.last, .off, "a refused report never frees the trigger")
        report(l2: 0)
        XCTAssertEqual(requests.last, resist, "released: the feel returns")
        report(l2: 0.4)
        c.runtime.stop(); flush(c.runtime)
        XCTAssertEqual(requests.last, .off, "a user stop locks the same way")
        report(l2: 0)
        XCTAssertEqual(requests.last, resist)
        c.runtime.sleep(); flush(c.runtime)
        XCTAssertEqual(requests.last, .off, "asleep: off")
        c.runtime.wake(); flush(c.runtime)
        XCTAssertEqual(requests.last, resist)
        c.runtime.controller(.disconnected(session: pad)); flush(c.runtime)
        XCTAssertEqual(requests.last, .off, "no pad: off")
        let all = requests.all
        XCTAssertEqual(zip(all, all.dropFirst()).filter { $0.0 == $0.1 }.count, 0, "only on change")
    }
}
