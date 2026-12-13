import XCTest
import PlanariumDomain
import PlanariumRuntime
@testable import PlanariumApplication

/// Codex G3b A: a pad part that only pulses still reaches the runtime.
@MainActor
final class ControllerBeatPulsePlanTests: XCTestCase {
    func testAPulseWithoutLayersIsAPlan() throws {
        let layer = SpatialDocumentLayer(id: UUID(), name: "L", color: .orange, isVisible: true, isActive: true, isLocked: false, isSoloed: false,
                                         cells: [], routings: [], cellOverrides: [:])
        let scanner = try InstrumentCompiler.compile(.init(spatial: try SpatialDocument(latticeVersion: .polarDeviceV2, layers: [layer], selectedLayerID: layer.id),
                                                           detection: .allStagesOff, revision: .init(session: UUID(), counter: 1)))
        let composition = PerformanceRuntimeFactory.make()
        let stage = ControllerStageModel(runtime: composition.runtime)
        XCTAssertNil(try stage.prepare(ControllerDocument(), scanner: scanner), "nothing to play, nothing to pulse")
        let plan = try XCTUnwrap(try stage.prepare(ControllerDocument(beatPulse: .init()), scanner: scanner))
        XCTAssertEqual(plan.layout.beatPulse, ControllerBeatPulse())
    }
}
