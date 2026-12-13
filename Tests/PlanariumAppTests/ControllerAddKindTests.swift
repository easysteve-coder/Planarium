import XCTest
import PlanariumApplication
import PlanariumControllerCore
import PlanariumDomain
@testable import PlanariumPresets
@testable import Planarium

/// Owner 21.11.2026 ("CC nicht wählbar"): the card's symbols add each kind on
/// every part of every factory preset, with the output the card chooses.
@MainActor final class ControllerAddKindTests: XCTestCase {
    func testEveryKindIsAddedOnEveryPartOfEveryFactoryPreset() throws {
        let fixture = try MonitorRootFixture()
        defer { fixture.root.terminate {} }
        let model = fixture.root.document
        let decoders: [(Data) throws -> InstrumentPresetV6] = [PresetV12Codec.decode, PresetV11Codec.decode, PresetV10Codec.decode,
                                                               PresetV9Codec.decode, PresetV8Codec.decode, PresetV7Codec.decode, PresetV6Codec.decode]
        var checked = 0
        for name in FactoryPresetLibrary.standard.names {
            let data = try XCTUnwrap(FactoryPresetLibrary.standard.data(named: name))
            let preset = try XCTUnwrap(decoders.lazy.compactMap { try? $0(data) }.first, name)
            try model.applyPresetDocument(preset.document)
            let strip = model.document.channels.first { $0.instrument != nil }
            let output: ControllerAssistantOutput = strip.map { .audioUnit(stripID: $0.id, channel: 0) } ?? .midi(channel: 0)
            for element in [ControllerElement.square, .l1, .r2, .leftStick, .touchpad, .tilt] {
                for kind in ControllerAssignmentKind.allCases where kind != .variation && (kind != .scale || element.isPositional) && (kind != .tap || !element.isPositional) {
                    let before = model.document.controller.layers.count
                    model.updateControllerAssignment(ControllerAssignmentEditing.make(element, kind: kind, output: output, color: .orange))
                    XCTAssertEqual(model.document.controller.layers.count, before + 1, "\(name) · \(element) · \(kind) · \(model.notice ?? "")")
                    checked += 1
                }
            }
        }
        XCTAssertGreaterThan(checked, 100)
    }
}
