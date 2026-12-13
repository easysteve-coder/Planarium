import Foundation
import PlanariumMusicCore
import PlanariumControllerCore

extension InstrumentCompiler {
    /// The product's full compile of a document, answering only which sound
    /// targets its scanner owns. For callers outside the runtime (the patch
    /// kit) that check ownership but must not hold the compiled instrument.
    public static func scannerOutputClaims(_ document: InstrumentDocument) throws -> [OutputClaim] {
        try compile(document).outputClaims()
    }
}

extension CompiledInstrument {
    /// The sum CoreMIDI output of the instrument, if one is chosen.
    public var sumMIDIEndpoint: Int32? { midiTarget?.uniqueID }

    /// The sound targets the scanner instrument plays, per class. A controller
    /// layout is compiled against them: the scanner keeps what it owns. A strip
    /// reserved for the audition keyboard (R4) comes first, owned by it for both
    /// classes, so every pad and MIDI layer there is a conflict; the scanner
    /// claims nothing there.
    public func outputClaims(source: PlayingSourceID = .scanner) -> [OutputClaim] {
        let reserved = reservedStrips.sorted { $0.uuidString < $1.uuidString }.flatMap { strip in
            [OutputClass.notes, .controls].map { OutputClaim(source: .audition, target: .audioUnit(stripID: strip), outputClass: $0) }
        }
        return reserved + layers.flatMap { layer in
            layer.routings.compactMap { routing -> OutputClaim? in
                guard routing.target.stripID.map(reservedStrips.contains) != true,
                      let outputClass = OutputOwnership.outputClass(of: routing.target),
                      let key = OutputOwnership.key(of: routing.target, midiEndpoint: layer.midiTarget?.uniqueID,
                                                    sumEndpoint: midiTarget?.uniqueID) else { return nil }
                return OutputClaim(source: source, target: key, outputClass: outputClass)
            }
        }
    }
}

extension InstrumentDocument {
    /// Rejects a controller layout the engine could not play (feel, zones,
    /// target/program fit, MIDI ranges). Ownership conflicts are not errors.
    public func validateController() throws {
        _ = try CompiledControllerLayout(controller, source: .controller(0), sumEndpoint: midiTarget?.uniqueID,
                                         arpeggiatedStrips: InstrumentChannel.arpeggiated(channels))
    }
}

extension InstrumentDocument {
    /// Rejects MIDI controller sources the engine could not play: limits,
    /// duplicate ids, modes, targets, ranges. Ownership conflicts are not errors.
    public func validateMIDIControllers() throws {
        guard midiControllers.count <= CompiledMIDIControllerLayout.maximumSources else { throw MIDIControllerLayoutError.tooMany }
        var ids = Set<UUID>()
        for layout in midiControllers {
            guard ids.insert(layout.id).inserted else { throw MIDIControllerLayoutError.duplicateSourceID(layout.id) }
            _ = try CompiledMIDIControllerLayout(layout, sumEndpoint: midiTarget?.uniqueID)
        }
    }
}
