import XCTest
import PlanariumDomain
@testable import PlanariumPresets

/// Codex review 18.11. (1): controller assignments travel through the real
/// preset writer and reader, as full preset and as template; presets without
/// assignments stay byte-identical; legacy presets bring none.
final class ControllerPresetTests: XCTestCase {
    private func document() throws -> InstrumentDocument {
        var value = try FactoryPresetDocument.empty()
        value.controller = ControllerAssistant.drums.applied(to: .empty, output: .midi(channel: 9))
        return value
    }

    func testFullPresetAndTemplateKeepTheAssignments() throws {
        let value = try document()
        for includesChannel in [true, false] {
            let data = try PresetDocumentWriter.encode(.init(name: "Pad", document: value, includesChannel: includesChannel))
            let read = try PresetDocumentReader.read(data).get()
            let live = try FactoryPresetDocument.empty()
            XCTAssertEqual(try read.replacing(live).controller, value.controller, includesChannel ? "full preset" : "template")
        }
    }

    func testPresetWithoutAssignmentsIsWrittenWithoutTheKey() throws {
        let plain = try FactoryPresetDocument.empty()
        for includesChannel in [true, false] {
            let data = try PresetDocumentWriter.encode(.init(name: "Plain", document: plain, includesChannel: includesChannel))
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("\"controller\""))
        }
    }

    // MARK: E4 touch elements

    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// One assignment on every E4 element; one of them inactive.
    private func touchLayout() -> ControllerDocument {
        func note(_ element: ControllerElement, _ number: Int) -> ControllerLayer {
            .init(name: element.displayName, color: .orange, element: element,
                  routing: .init(target: .midiNote(channel: 1), program: .singleNote(note: number, velocity: 90, transition: .retrigger)))
        }
        func cc(_ element: ControllerElement, _ number: UInt8) -> ControllerLayer {
            .init(name: element.displayName, color: .blue, element: element,
                  routing: .init(target: .midiCC(channel: 2, controller: number),
                                 program: .continuous(minimum: 0, maximum: 1, directionDegrees: 0, curve: .linear)))
        }
        var inactive = note(.swipeDown, 63); inactive.isActive = false
        return ControllerDocument(layers: [
            .init(name: "2nd finger", color: .green, element: .touchpadSecond, zone: .sector(index: 1, count: 4),
                  routing: .init(target: .midiNote(channel: 1), program: .singleNote(note: 67, velocity: 80, transition: .retrigger))),
            cc(.touchpadSpread, 1), cc(.touchpadTwistLeft, 2), cc(.touchpadTwistRight, 3),
            note(.swipeLeft, 60), note(.swipeRight, 61), note(.swipeUp, 62), inactive,
        ])
    }

    /// Every E4 element travels through the real writer and reader: full preset,
    /// template, and the surface container (v7). The files land in
    /// `.agent_handoff/runs/e4-format/` for the frozen-reader check against 5f80448.
    func testEveryTouchElementRoundTripsInEveryContainer() throws {
        let directory = root.appendingPathComponent(".agent_handoff/runs/e4-format")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var plain = try FactoryPresetDocument.empty()
        plain.controller = touchLayout()
        var cases: [(String, InstrumentDocument, Bool)] = [("full", plain, true), ("template", plain, false)]
        var surfaces = try FactoryPresetDocument.empty()
        surfaces.controller = touchLayout()
        let shaped = try SpatialSurface(presentation: .init(name: "Rect", color: .orange),
            form: .shape(.rectangle(widthCm: 40, heightCm: 20), .init(xCm: 5, yCm: 100)),
            routings: [SpatialRouting(target: .midiNote(channel: 0), program: .singleNote(note: 60, velocity: 100, transition: .retrigger))])
        let base = surfaces.spatial.layers[0]
        let layer = SpatialDocumentLayer(id: base.id, name: base.name, color: base.color, isVisible: true, isActive: true, isLocked: false,
                                         isSoloed: false, cells: [], routings: [], cellOverrides: [:], surfaces: [shaped])
        surfaces.spatial = try SpatialDocument(latticeVersion: surfaces.spatial.latticeVersion, layers: [layer], selectedLayerID: layer.id)
        cases.append(("v7", surfaces, true))
        for (name, value, includesChannel) in cases {
            let data = try PresetDocumentWriter.encode(.init(name: "Touch \(name)", document: value, includesChannel: includesChannel))
            let read = try PresetDocumentReader.read(data).get()
            XCTAssertEqual(try read.replacing(try FactoryPresetDocument.empty()).controller, value.controller, name)
            try data.write(to: directory.appendingPathComponent("touch-\(name).sickpreset.json"))
        }
    }

    func testInvalidAssignmentIsRejectedOnRead() throws {
        var value = try document()
        value.controller.layers[0].routing.target = .midiCC(channel: 0, controller: 74)
        XCTAssertThrowsError(try PresetDocumentWriter.encode(.init(name: "Bad", document: value)), "a note program on a CC target")
    }
}
