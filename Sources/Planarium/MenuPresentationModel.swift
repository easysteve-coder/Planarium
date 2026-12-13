import Combine
import Foundation
import PlanariumKit
import PlanariumApplication
import PlanariumDomain
import PlanariumPresets

/// Only menu-visible state crosses into Commands. A profile/status/clock tick
/// can trigger a comparison, but cannot invalidate the scene or menu graph.
@MainActor final class MenuPresentationModel: ObservableObject {
    struct Value: Equatable {
        var undoTitle: String
        var redoTitle: String
        var canUndo: Bool
        var canRedo: Bool
        var locked: Bool
        var receivingClock: Bool
        var mode: WorkspaceLayout.Mode
        var visibility: WorkspaceLayout.Visibility
        var buttonLabels: Bool
        /// The Preset menu (owner 22.11.2026: loading from the menu bar).
        var presetSections: [PresetMenuSection] = []
        var presetFilter: PresetSourceFilter = .all
        var loadedPreset: String?
        var canDeletePreset = false
    }
    @Published private(set) var value: Value
    private var subscriptions: [AnyCancellable] = []
    init(instrument: SpatialInstrumentRuntimeModel, workspace: WorkspaceControlModel, presets: PresetControlModel? = nil) {
        func snapshot() -> Value {
            var value = Value(undoTitle: instrument.undoMenuTitle, redoTitle: instrument.redoMenuTitle,
                  canUndo: instrument.canUndo, canRedo: instrument.canRedo,
                  locked: instrument.canvas.isPerformanceLocked, receivingClock: instrument.isReceivingClock,
                  mode: workspace.mode, visibility: workspace.preferences.visibility, buttonLabels: workspace.preferences.buttonLabels)
            if let presets {
                value.presetSections = presets.menuSections
                value.presetFilter = presets.sourceFilter
                value.loadedPreset = presets.lastLoadedName
                value.canDeletePreset = presets.lastLoadedName.map { !presets.isFactoryPreset($0) } ?? false
            }
            return value
        }
        value = snapshot()
        // Published fires in willSet; compare after the entire synchronous edit,
        // including history, mode and canvas lock, has reached its final state.
        var changes: [AnyPublisher<Void, Never>] = [instrument.objectWillChange.map { _ in }.eraseToAnyPublisher(),
                                                     instrument.canvas.objectWillChange.map { _ in }.eraseToAnyPublisher(),
                                                     workspace.objectWillChange.map { _ in }.eraseToAnyPublisher()]
        if let presets { changes.append(presets.objectWillChange.map { _ in }.eraseToAnyPublisher()) }
        Publishers.MergeMany(changes)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let next = snapshot()
                if self.value != next { self.value = next }
            }.store(in: &subscriptions)
    }
}
