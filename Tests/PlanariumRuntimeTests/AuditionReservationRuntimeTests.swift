import XCTest
import PlanariumMusicCore
import PlanariumControllerCore
import PlanariumDomain
import PlanariumRuntime

/// R4a (Codex variant 1, owner 22.11.2026 "Strip exklusiv"): a strip reserved
/// for the audition keyboard belongs to it alone; the other sources fall silent
/// there only, and a freed strip is not struck anew by a contact still held.
final class AuditionReservationRuntimeTests: RuntimeTestCase {
    private let stripA = InstrumentChannel.legacyID
    private let stripB = UUID(uuidString: "00000000-0000-0000-0000-0000000000B2")!
    private let pad = UUID(uuidString: "C0000000-0000-0000-0000-0000000000A4")!

    private struct Rig { let runtime: PerformanceRuntime; let a: FakeBoundary; let b: FakeBoundary; let compiled: CompiledInstrument }

    private func rig(scannerOnA: Bool = true, onB: SpatialNoteTransition = .retrigger) throws -> Rig {
        let clock = FakeClock(), runtime = PerformanceRuntime(clock: clock, mailbox: .init())
        let a = FakeBoundary(), b = FakeBoundary()
        runtime.attach(RuntimePorts.audioUnit(stripID: stripA, boundary: a))
        runtime.attach(RuntimePorts.audioUnit(stripID: stripB, boundary: b))
        let cell = PolarDeviceLattice(ring: 100, sector: 180)!
        let spatial = try SpatialDocument(latticeVersion: .polarDeviceV2, layers: [
            .init(id: session, name: "Both", color: .blue, isVisible: true, isActive: true, isLocked: false, isSoloed: false,
                  cells: [cell], routings: (scannerOnA ? [
                    SpatialRouting(target: .audioUnitNote(channel: 0, stripID: stripA), program: .chord(notes: [60], velocity: 100, transition: .retrigger))] : []) + [
                    SpatialRouting(target: .audioUnitNote(channel: 0, stripID: stripB), program: .chord(notes: [76], velocity: 100, transition: onB))],
                  cellOverrides: [:])], selectedLayerID: session)
        let document = InstrumentDocument(spatial: spatial, detection: .allStagesOff, revision: .init(session: session, counter: 1),
                                          channels: [.init(), .init(id: stripB)])
        let compiled = try InstrumentCompiler.compile(document)
        runtime.install(compiled); runtime.sessionBegan(session)
        return Rig(runtime: runtime, a: a, b: b, compiled: compiled)
    }
    private var sequence: UInt64 = 0
    private func frame(_ rig: Rig, contact: Bool) {
        sequence += 1
        let geometry = ProfileGeometryIdentity(operatingMode: "fullScan", pointCount: 361, startAngleDegrees: -90, endAngleDegrees: 90)
        rig.runtime.frame(.init(sessionID: session, sequence: sequence, time: 10 + Double(sequence) * 0.04,
            measurements: (0..<361).map { DeviceTickMeasurement(order: $0, ticks: geometry.tickSpan(at: $0)!, rawCentimeters: contact && $0 == 180 ? 100 : 500)! },
            geometry: geometry))
        flush(rig.runtime)
    }

    func testReservingAStripSilencesTheScannerThereOnlyAndFreeingItWaitsForANewContact() throws {
        let rig = try rig()
        frame(rig, contact: true)
        XCTAssertEqual([rig.a.sounding, rig.b.sounding], [[60], [76]])
        rig.runtime.install(rig.compiled.reserving([stripA])); flush(rig.runtime)
        XCTAssertEqual([rig.a.sounding, rig.b.sounding], [[], [76]], "only the reserved strip ends")
        frame(rig, contact: true)
        XCTAssertEqual(rig.a.sounding, [], "a held contact plays nothing on the reserved strip")
        rig.runtime.install(rig.compiled.reserving([])); flush(rig.runtime)
        frame(rig, contact: true); frame(rig, contact: true)
        XCTAssertEqual([rig.a.sounding, rig.b.sounding], [[], [76]], "freed: the still held contact does not strike again")
        frame(rig, contact: false)
        frame(rig, contact: true)
        XCTAssertEqual([rig.a.sounding, rig.b.sounding], [[60], [76]], "a new contact plays the freed strip")
    }

    /// Codex: a new target replaces the old one (no accumulation A→B).
    func testAnotherTargetReplacesTheReservation() throws {
        let rig = try rig()
        frame(rig, contact: true)
        rig.runtime.install(rig.compiled.reserving([stripA])); flush(rig.runtime)
        rig.runtime.install(rig.compiled.reserving([stripB])); flush(rig.runtime)
        XCTAssertEqual(rig.b.sounding, [], "B is reserved now")
        frame(rig, contact: true)
        XCTAssertEqual(rig.a.sounding, [], "A was freed under a held contact: still silent")
        XCTAssertEqual(rig.compiled.reserving([stripA]).reserving([stripB]).reservedStrips, [stripB])
        frame(rig, contact: false); frame(rig, contact: true)
        XCTAssertEqual([rig.a.sounding, rig.b.sounding], [[60], []])
    }

    /// The pad: its layer on the reserved strip is a conflict owned by the
    /// audition keyboard; its held note there ends, a button still held when the
    /// strip is freed does not strike it, a new press does.
    func testThePadFallsSilentOnTheReservedStripAndWaitsForANewPress() throws {
        let rig = try rig(scannerOnA: false)
        let note = ControllerLayer(name: "A", color: .blue, element: .cross,
                                   routing: .init(target: .audioUnitNote(channel: 0, stripID: stripA), program: .singleNote(note: 67, velocity: 90, transition: .retrigger)))
        func plan(_ scanner: CompiledInstrument) throws -> CompiledControllerLayout {
            try CompiledControllerLayout(.init(layers: [note]), source: .controller(0), sumEndpoint: nil, established: scanner.outputClaims())
        }
        func install(_ scanner: CompiledInstrument) throws { rig.runtime.install(scanner, controller: try plan(scanner), midi: []); flush(rig.runtime) }
        var sequence: UInt64 = 0
        func press(_ held: Bool) {
            sequence += 1
            rig.runtime.controller(.state(session: pad, sequence: sequence, time: 0, .init(pressed: held ? [.cross] : [])))
            flush(rig.runtime)
        }
        try install(rig.compiled)
        rig.runtime.controller(.connected(session: pad, name: "DualSense"))
        press(false); press(true)
        XCTAssertEqual(rig.a.sounding, [67])
        let reserved = rig.compiled.reserving([stripA])
        XCTAssertEqual(try plan(reserved).conflicts.values.first?.owner, .audition, "reserved for the keyboard")
        try install(reserved)
        XCTAssertEqual(rig.a.sounding, [], "reserving ends the pad's note there")
        press(true)
        XCTAssertEqual(rig.a.sounding, [], "held: silent")
        try install(rig.compiled)
        press(true)
        XCTAssertEqual(rig.a.sounding, [], "freed while held: no new strike")
        press(false); press(true)
        XCTAssertEqual(rig.a.sounding, [67], "a new press plays")
    }

    func testTheReservedStripIsClaimedByTheKeyboardFirstAndNotByTheScanner() throws {
        let reserved = try rig().compiled.reserving([stripA])
        XCTAssertEqual(reserved.outputClaims().prefix(2).map(\.source), [.audition, .audition])
        XCTAssertFalse(reserved.outputClaims().contains { $0.source == .scanner && $0.target == .audioUnit(stripID: stripA) })
        XCTAssertTrue(reserved.outputClaims().contains { $0.source == .scanner && $0.target == .audioUnit(stripID: stripB) })
    }

    /// Codex: only the reserved strip loses its owners; a toggle on another
    /// strip stays on through reserving and freeing.
    func testAToggleOnAnotherStripSurvivesTheReservation() throws {
        let rig = try rig(onB: .toggle)
        frame(rig, contact: true); frame(rig, contact: false)
        XCTAssertEqual(rig.b.sounding, [76], "toggled on")
        rig.runtime.install(rig.compiled.reserving([stripA])); flush(rig.runtime)
        rig.runtime.install(rig.compiled.reserving([])); flush(rig.runtime)
        XCTAssertEqual(rig.b.sounding, [76], "the toggle on B is untouched")
    }

    // MARK: Codex R4a A–C

    private func custom(cells: [PolarDeviceLattice], routings: [SpatialRouting], detection: DetectionConfiguration = .allStagesOff) throws -> Rig {
        let clock = FakeClock(), runtime = PerformanceRuntime(clock: clock, mailbox: .init())
        let a = FakeBoundary(), b = FakeBoundary()
        runtime.attach(RuntimePorts.audioUnit(stripID: stripA, boundary: a))
        runtime.attach(RuntimePorts.audioUnit(stripID: stripB, boundary: b))
        let spatial = try SpatialDocument(latticeVersion: .polarDeviceV2, layers: [
            .init(id: session, name: "L", color: .blue, isVisible: true, isActive: true, isLocked: false, isSoloed: false,
                  cells: Set(cells), routings: routings, cellOverrides: [:])], selectedLayerID: session)
        let document = InstrumentDocument(spatial: spatial, detection: detection, revision: .init(session: session, counter: 1),
                                          channels: [.init(), .init(id: stripB)])
        let compiled = try InstrumentCompiler.compile(document)
        runtime.install(compiled); runtime.sessionBegan(session)
        return Rig(runtime: runtime, a: a, b: b, compiled: compiled)
    }
    private func frame(_ rig: Rig, at orders: Set<Int>, points: Int = 361) {
        sequence += 1
        let geometry = ProfileGeometryIdentity(operatingMode: points == 361 ? "fullScan" : "MMK", pointCount: points, startAngleDegrees: -90, endAngleDegrees: 90)
        rig.runtime.frame(.init(sessionID: session, sequence: sequence, time: 10 + Double(sequence) * 0.04,
            measurements: (0..<points).map { DeviceTickMeasurement(order: $0, ticks: geometry.tickSpan(at: $0)!, rawCentimeters: orders.contains($0) ? 100 : 500)! },
            geometry: geometry))
        flush(rig.runtime)
    }

    /// A: a toggle held through the hand-back does not switch on again, however
    /// long it is held; a real exit and entry toggles it. B's toggle is untouched.
    func testAHeldToggleDoesNotSwitchOnAgainAfterTheHandBack() throws {
        let rig = try custom(cells: [PolarDeviceLattice(ring: 100, sector: 180)!], routings: [
            .init(target: .audioUnitNote(channel: 0, stripID: stripA), program: .chord(notes: [60], velocity: 100, transition: .toggle)),
            .init(target: .audioUnitNote(channel: 0, stripID: stripB), program: .chord(notes: [76], velocity: 100, transition: .toggle))])
        frame(rig, at: [180])
        XCTAssertEqual([rig.a.sounding, rig.b.sounding], [[60], [76]])
        rig.runtime.install(rig.compiled.reserving([stripA])); flush(rig.runtime)
        for _ in 0..<30 { frame(rig, at: [180]) }
        rig.runtime.install(rig.compiled.reserving([])); flush(rig.runtime)
        for _ in 0..<30 { frame(rig, at: [180]) }
        XCTAssertEqual([rig.a.sounding, rig.b.sounding], [[], [76]], "held through the hand-back: no new On on A")
        frame(rig, at: []); for _ in 0..<10 { frame(rig, at: []) }
        frame(rig, at: [180])
        XCTAssertEqual(rig.a.sounding, [60], "a real entry toggles A on")
    }

    /// B: every contact held at the hand-back stays silent, also when the
    /// layer's representative changes to another of them; after all have left,
    /// a new entry plays.
    func testEveryHeldContactStaysSilentWhenTheRepresentativeChanges() throws {
        for detection in [DetectionConfiguration.allStagesOff, .ownerDefaults] { for dropFirst in [true, false] {
            let rig = try custom(cells: [PolarDeviceLattice(ring: 100, sector: 150)!, PolarDeviceLattice(ring: 100, sector: 210)!], routings: [
                .init(target: .audioUnitNote(channel: 0, stripID: stripA), program: .chord(notes: [60], velocity: 100, transition: .retrigger))],
                detection: detection)
            for _ in 0..<10 { frame(rig, at: [150, 210]) }
            XCTAssertEqual(rig.a.sounding, [60])
            rig.runtime.install(rig.compiled.reserving([stripA])); flush(rig.runtime)
            frame(rig, at: [150, 210])
            rig.runtime.install(rig.compiled.reserving([])); flush(rig.runtime)
            frame(rig, at: [150, 210]); frame(rig, at: [150, 210])
            XCTAssertEqual(rig.a.sounding, [], "both held: silent")
            for _ in 0..<10 { frame(rig, at: dropFirst ? [210] : [150]) }
            XCTAssertEqual(rig.a.sounding, [], "the other contact, held all along, is no new entry (drop first: \(dropFirst), \(detection == .allStagesOff))")
            for _ in 0..<10 { frame(rig, at: []) }
            for _ in 0..<10 { frame(rig, at: [150]) }
            XCTAssertEqual(rig.a.sounding, [60], "a new entry plays")
        } }
    }

    /// C: what the scanner moved on the reserved strip returns to rest there
    /// only (CC64, CC1, pressure 0, bend centre); B sends no reset, A no note bytes.
    func testTheScannersControlsReturnToRestOnTheReservedStripOnly() throws {
        func continuous(_ target: SpatialRoutingTarget) -> SpatialRouting {
            .init(target: target, program: .continuous(minimum: 0.6, maximum: 1, directionDegrees: 0, curve: .linear))
        }
        let controls: (UUID) -> [SpatialRouting] = { strip in [
            continuous(.audioUnitCC(channel: 0, controller: 1, stripID: strip)), continuous(.audioUnitCC(channel: 0, controller: 64, stripID: strip)),
            continuous(.audioUnitChannelPressure(channel: 0, stripID: strip)), continuous(.audioUnitPitchBend(channel: 0, stripID: strip))] }
        let rig = try custom(cells: [PolarDeviceLattice(ring: 100, sector: 180)!], routings: controls(stripA) + controls(stripB))
        frame(rig, at: [180])
        let before = (rig.a.receipts.count, rig.b.receipts.count)
        XCTAssertGreaterThanOrEqual(before.0, 4); XCTAssertGreaterThanOrEqual(before.1, 4)
        rig.runtime.install(rig.compiled.reserving([stripA])); flush(rig.runtime)
        let resets = rig.a.receipts.dropFirst(before.0).map(\.bytes)
        XCTAssertEqual(Set(resets.map { $0.map(String.init).joined(separator: " ") }),
                       ["176 64 0", "224 0 64", "176 1 0", "208 0"], "A: rest bytes only")
        XCTAssertEqual(rig.b.receipts.count, before.1, "B: no reset")
    }

    /// Codex R4a B rest: at 90 points a contact may hold a cell only through a
    /// side tick of its MMK span; held at the hand-back, it stays silent when it
    /// becomes the layer's representative, in both directions; strip B plays on.
    func testAContactHoldingOnlyBySideTickOfItsSpanStaysSilent() throws {
        let geometry = ProfileGeometryIdentity(operatingMode: "MMK", pointCount: 90, startAngleDegrees: -90, endAngleDegrees: 90)
        let near = 30, far = 60
        let spanFar = geometry.tickSpan(at: far)!
        XCTAssertLessThan(spanFar.lower, spanFar.upper, "an MMK segment of several ticks")
        for dropNear in [true, false] {
            let rig = try custom(cells: [PolarDeviceLattice(ring: 100, sector: geometry.tickSpan(at: near)!.lower)!,
                                         PolarDeviceLattice(ring: 100, sector: spanFar.lower)!], routings: [
                .init(target: .audioUnitNote(channel: 0, stripID: stripA), program: .chord(notes: [60], velocity: 100, transition: .retrigger)),
                .init(target: .audioUnitNote(channel: 0, stripID: stripB), program: .chord(notes: [76], velocity: 100, transition: .retrigger))],
                detection: .ownerDefaults)
            for _ in 0..<10 { frame(rig, at: [near, far], points: 90) }
            XCTAssertEqual([rig.a.sounding, rig.b.sounding], [[60], [76]])
            rig.runtime.install(rig.compiled.reserving([stripA])); flush(rig.runtime)
            frame(rig, at: [near, far], points: 90)
            rig.runtime.install(rig.compiled.reserving([])); flush(rig.runtime)
            for _ in 0..<5 { frame(rig, at: [near, far], points: 90) }
            for _ in 0..<10 { frame(rig, at: dropNear ? [far] : [near], points: 90) }
            XCTAssertEqual([rig.a.sounding, rig.b.sounding], [[], [76]], "held all along (drop near: \(dropNear))")
            for _ in 0..<10 { frame(rig, at: [], points: 90) }
            for _ in 0..<10 { frame(rig, at: [far], points: 90) }
            XCTAssertEqual(rig.a.sounding, [60], "a new entry plays")
        }
    }
}
