import Combine
import Foundation
import PlanariumApplication
import PlanariumAudio
import PlanariumDomain
import PlanariumPresets

/// Catalog metadata and explicit strip parameter lookup. Owns no AU or editor.
@MainActor final class AudioCatalogModel: ObservableObject {
    let document: SpatialInstrumentRuntimeModel
    let host: AudioHost
    private let catalog: AudioUnitEffectCatalog
    private var observations: [AnyCancellable] = []
    init(document: SpatialInstrumentRuntimeModel, source: any AudioUnitComponentSource) {
        self.document = document; host = document.audio; catalog = AudioUnitEffectCatalog(source: source)
        observations = [document.$document.map(\.channels).removeDuplicates().sink { [weak self] _ in self?.objectWillChange.send() },
                        host.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }]
    }
    var availableEffects: [AudioUnitEffectCandidate] { catalog.availableEffects() }
    var availableInstruments: [AudioUnitInstrumentCandidate] { catalog.availableInstruments() }
    func parameters(for id: UUID) -> [AudioUnitParameterDescriptor] {
        return host.host(for: id)?.instrument?.parameters ?? []
    }
    /// The loaded insert effects of a strip with their writable parameters (P-A),
    /// in signal order; addressed by slot id, never by position.
    func insertParameterSources(for id: UUID) -> [InsertParameterSource] {
        guard let strip = host.host(for: id) else { return [] }
        return strip.channel.inserts.compactMap { insert in
            guard let instance = strip.inserts[insert.id], instance.identity == insert.plugin.identity else { return nil }
            let identity = try? AudioUnitIdentity.build(componentType: insert.plugin.identity.componentType,
                componentSubType: insert.plugin.identity.componentSubType, componentManufacturer: insert.plugin.identity.componentManufacturer)
            let name = availableEffects.first { $0.identity == identity }?.name ?? "Insert"
            let parameters = instance.parameters
            return parameters.isEmpty ? nil : InsertParameterSource(id: insert.id, name: name, parameters: parameters)
        }
    }
}

struct InsertParameterSource: Equatable, Hashable {
    let id: UUID
    let name: String
    let parameters: [AudioUnitParameterDescriptor]
}

extension SpatialRoutingTarget {
    /// A parameter of the strip's instrument (insert nil) or of one insert slot.
    static func parameter(_ descriptor: AudioUnitParameterDescriptor, stripID: UUID, insertID: UUID? = nil) -> SpatialRoutingTarget {
        .audioUnitParameter(.init(
            component: .init(componentType: descriptor.componentType, componentSubType: descriptor.componentSubType,
                             componentManufacturer: descriptor.componentManufacturer),
            address: descriptor.address, identifier: descriptor.identifier, displayName: descriptor.displayName,
            stripID: stripID, insertID: insertID))
    }
}

enum AudioUnitInstrumentPreparationState: Equatable {
    case empty, selected(AudioUnitInstrumentIdentity), preparing(AudioUnitInstrumentIdentity), prepared(AudioUnitInstrumentIdentity), failed(AudioUnitInstrumentIdentity)
}
