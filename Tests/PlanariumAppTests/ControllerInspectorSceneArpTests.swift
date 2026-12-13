import XCTest
import PlanariumControllerCore
import PlanariumDomain
import PlanariumKit
@testable import Planarium

/// P-B editing rules: a scene button and an arpeggiator control are made,
/// named and moved without leaving a layout the compiler refuses.
final class ControllerInspectorSceneArpTests: XCTestCase {
    func testASceneButtonIsAConstantSceneSwitchTheLayoutAccepts() throws {
        let assignment = ControllerAssignmentEditing.make(.r1, kind: .scene, output: .midi(channel: 0), color: .green)
        XCTAssertEqual(ControllerAssignmentEditing.kind(of: assignment), .scene)
        guard case .sceneSwitch(.next, _) = assignment.routing.target, case .constant = assignment.routing.program else {
            return XCTFail("next scene on a constant program")
        }
        XCTAssertNoThrow(try CompiledControllerLayout(.init(layers: [assignment]), source: .controller(0), sumEndpoint: nil))
    }

    func testSceneTitlesNameTheActionAndAMissingScene() {
        let scene = SpatialScene(name: "Chorus", activeLayerIDs: [])
        XCTAssertEqual(ControllerAssignmentEditing.sceneTitle(.next, scenes: [scene]), "Next scene")
        XCTAssertEqual(ControllerAssignmentEditing.sceneTitle(.previous, scenes: []), "Previous scene")
        XCTAssertEqual(ControllerAssignmentEditing.sceneTitle(.scene(scene.id), scenes: [scene]), "Scene: Chorus")
        XCTAssertEqual(ControllerAssignmentEditing.sceneTitle(.scene(UUID()), scenes: [scene]), "Scene: missing")
    }

    func testAnArpeggiatorControlMovedToAStripBecomesItsCC74() throws {
        let strip = UUID()
        let arp = SpatialRoutingTarget.midiEffectParameter(stripID: UUID(), slotID: UUID(), parameter: .rate)
        XCTAssertEqual(ControllerAssignmentEditing.retarget(arp, to: .audioUnit(stripID: strip, channel: 2)),
                       .audioUnitCC(channel: 2, controller: 74, stripID: strip))
        XCTAssertEqual(ControllerAssignmentEditing.retarget(arp, to: .midi(channel: 0)), .midiCC(channel: 0, controller: 74))
        var assignment = ControllerAssignmentEditing.make(.r2, kind: .control, output: .midi(channel: 0), color: .blue)
        assignment.routing.target = arp
        XCTAssertEqual(ControllerAssignmentEditing.kind(of: assignment), .control)
        XCTAssertNoThrow(try CompiledControllerLayout(.init(layers: [assignment]), source: .controller(0), sumEndpoint: nil))
    }

    /// P-A: an insert parameter moved to a strip output becomes its CC 74 too.
    func testAnInsertParameterMovedToAStripBecomesItsCC74() {
        let strip = UUID()
        let parameter = SpatialRoutingTarget.audioUnitParameter(.init(component: .init(componentType: 0x6175_6678, componentSubType: 1, componentManufacturer: 2),
            address: 3, identifier: "cutoff", displayName: "Cutoff", stripID: strip, insertID: UUID()))
        XCTAssertEqual(ControllerAssignmentEditing.retarget(parameter, to: .audioUnit(stripID: strip, channel: 1)),
                       .audioUnitCC(channel: 1, controller: 74, stripID: strip))
    }

    /// P-A review C: copied cells and layers with an insert target travel the
    /// in-app pasteboard coders intact (the plain coders refuse format 8).
    func testTheInAppClipboardCarriesInsertTargets() throws {
        let target = SpatialRoutingTarget.audioUnitParameter(.init(component: .init(componentType: 0x6175_6678, componentSubType: 1, componentManufacturer: 2),
            address: 3, identifier: "cutoff", displayName: "Cutoff", stripID: UUID(), insertID: UUID()))
        let copy = [CanvasCellCopy(layerID: UUID(), cell: PolarMetricGridCell(ring: 3, angularIndex: 8), actions: [.init(target: target, value: .scalar(0.5))])]
        XCTAssertThrowsError(try JSONEncoder().encode(copy), "a plain coder refuses instead of dropping")
        let data = try LayerClipboard.encoder.encode(copy)
        XCTAssertEqual(try LayerClipboard.decoder.decode([CanvasCellCopy].self, from: data), copy)
        XCTAssertThrowsError(try JSONDecoder().decode([CanvasCellCopy].self, from: data))
    }
}
