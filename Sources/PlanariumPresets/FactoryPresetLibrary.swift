import Foundation
import PlanariumDomain

/// Factory files take the same v1–v6 reader as owner files.
/// The catalog (`factory-catalog.json`) groups them for the menu; it is not a preset.
public struct FactoryPresetLibrary: Sendable {
    private let files: [String: Data]
    /// Categories and inputs; nil when absent or unreadable (the menu stays flat).
    public let catalog: FactoryPresetCatalog?
    /// Why the catalog is not used, for the notice line; nil when it is complete.
    public let catalogProblem: String?
    /// A library without a catalog is intended (tests, `.empty`); with one, it is
    /// checked exactly like the shipped resources.
    public init(presets: [InstrumentPresetV6], catalog: FactoryPresetCatalog? = nil) throws {
        precondition(Set(presets.map(\.name)).count == presets.count)
        let files = try Dictionary(uniqueKeysWithValues: presets.map { ($0.name, try PresetDocumentWriter.encode($0)) })
        self.init(files: files, catalog: catalog.map { .success($0) })
    }
    /// The one validation seam: nil = no catalog intended; a failure (missing,
    /// unreadable, unknown version) leaves the menu uncategorised with a notice.
    private init(files: [String: Data], catalog: Result<FactoryPresetCatalog, Error>? = nil) {
        self.files = files
        switch catalog {
        case .success(let value)?:
            let problems = value.problems(presetNames: Array(files.keys))
            // A partial catalog still groups what it knows; the rest goes to "Other".
            self.catalog = value
            catalogProblem = problems.isEmpty ? nil : "Preset catalog: " + problems.map(\.description).joined(separator: "; ")
        case .failure(let error)?:
            self.catalog = nil; catalogProblem = "Preset catalog unreadable: \(error)"
        case nil:
            self.catalog = nil; catalogProblem = nil
        }
    }
    public static let catalogFileName = "factory-catalog.json"
    public var names: [String] { files.keys.sorted() }
    public func data(named name: String) -> Data? { files[name] }
    public static let empty = FactoryPresetLibrary(files: [:])
    public static let standard: FactoryPresetLibrary = {
        let directory = Bundle.module.resourceURL!.appendingPathComponent("Resources")
        let urls = try! FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let pairs = urls.compactMap { url -> (String, Data)? in
            guard let name = PresetFileStore.presetName(ofFile: url.lastPathComponent) else { return nil }
            return (name, try! Data(contentsOf: url))
        }
        return FactoryPresetLibrary(files: Dictionary(uniqueKeysWithValues: pairs), catalog: expectedCatalog(in: directory))
    }()

    /// The shipped resources always carry a catalog: a missing or unreadable file
    /// is a failure with a notice, never a silent absence.
    static func expectedCatalog(in directory: URL) -> Result<FactoryPresetCatalog, Error> {
        Result { try Data(contentsOf: directory.appendingPathComponent(catalogFileName)) }.flatMap(FactoryPresetCatalog.read)
    }

    /// Test seam for the resource path with a given catalog result.
    static func checking(_ presets: [InstrumentPresetV6], catalog: Result<FactoryPresetCatalog, Error>) throws -> FactoryPresetLibrary {
        FactoryPresetLibrary(files: try Dictionary(uniqueKeysWithValues: presets.map { ($0.name, try PresetDocumentWriter.encode($0)) }),
                             catalog: catalog)
    }
}

/// Fixed seed for generated factory channels, independent of a workstation.
public enum FactoryPresetDocument {
    public static func empty() throws -> InstrumentDocument {
        let id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let layer = SpatialDocumentLayer(id: id, name: "Layer", color: .blue,
            isVisible: true, isActive: true, isLocked: false, isSoloed: false,
            cells: [], routings: [], cellOverrides: [:])
        return InstrumentDocument(spatial: try .init(latticeVersion: .polarDeviceV2, layers: [layer], selectedLayerID: id),
            channel: .init(instrument: .init(identity: .init(componentType: 0x61756D75,
                componentSubType: 0x646C7320, componentManufacturer: 0x6170706C))),
            revision: .init(session: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!, counter: 0))
    }
}

/// The first game-controller preset: it plays at once on Apple's built-in
/// instrument (always present), so a pad is musical within a minute.
/// Drums on the symbol buttons and R1 (General MIDI channel 10), a melody on the
/// right stick with filter on R2 and sustain on L1 (MIDI channel 2, so it never
/// ends a held chord), and the chords I–V–vi–IV on the d-pad (channel 1). Identifiers are fixed, so the resource is regenerated
/// byte-identically from the blank factory channel.
extension FactoryPresetDocument {
    public static let controllerFirstNotesName = "Factory 02 Controller First Notes"

    public static func controllerFirstNotes(from blank: InstrumentDocument) throws -> InstrumentDocument {
        guard let strip = blank.channels.first?.id else { throw ChannelPresetCodec.Failure.invalid }
        let instrument = ControllerAssistantOutput.audioUnit(stripID: strip, channel: 0)
        var layout = ControllerAssistant.drums.applied(to: .init(), output: .audioUnit(stripID: strip, channel: 9))
        // The melody (with its filter and sustain) plays on its own MIDI channel:
        // a held chord is replaced by the next held sound of its channel, so a
        // melody note on the chord channel would end the chord (fixed 21.11.2026).
        let melody = ControllerAssistantOutput.audioUnit(stripID: strip, channel: 1)
        layout = ControllerAssistant.melody.applied(to: layout, output: melody, rootMIDINote: 60)
        let dpad: [ControllerElement: ControllerElement] = [.cross: .dpadDown, .circle: .dpadRight, .square: .dpadLeft, .triangle: .dpadUp]
        let chords = ControllerAssistant.chords.assignments(output: instrument, rootMIDINote: 48).map { chord -> ControllerLayer in
            var moved = chord; moved.element = dpad[chord.element] ?? chord.element; return moved
        }
        layout.layers += chords
        for index in layout.layers.indices {
            layout.layers[index].id = fixedID(0xC000 + index)
            layout.layers[index].routing.id = fixedID(0xC100 + index)
        }
        var document = blank
        document.controller = layout
        return document
    }

    private static func fixedID(_ value: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012X", value))!
    }
}

/// „Diatonic Duo“ (Gamma-Mini-Synth-Vorbild): left hand harmony, right hand
/// melody, one key. The d-pad holds the diatonic triads I–IV–V–vi of C until
/// the next chord — a held chord on one strip is replaced by the next press,
/// even on a d-pad diagonal, so no exchange group (format 10) is needed; the right stick plays C major from C4
/// around the stick. L2 darkens the chords (brightness, rest = the instrument's
/// centre), R2 softens the melody (expression, rest = full). Chords and melody
/// sit on their own strips, both Apple's built-in instrument, so a held chord
/// is never replaced by a melody note. Chord pitches are stacked thirds of the
/// scale, not typed numbers. Identifiers are fixed for a byte-identical build.
extension FactoryPresetDocument {
    public static let diatonicDuoName = "Factory 03 Diatonic Duo"
    /// The short card: one line per control, shown with the preset.
    public static let diatonicDuoSummary = """
    Harmony on the left, melody on the right, both in C major.
    D-pad: chords C (up), F (left), G (right), Am (down); a chord rings on until the next chord or Panic.
    Right stick: C major melody from C4, one note per direction around the stick.
    L2: darkens the chords while pressed. R2: softens the melody while pressed.
    Chords and Melody are two strips with Apple's built-in instrument; choose your own sounds there.
    """
    /// Scale, chord root octave and melody root of the duo.
    static let duoScale = SpatialScale.major
    static let duoChordRoot = 48, duoMelodyRoot = 60

    /// The triad on a scale degree (0 = I) in root position above `root`.
    static func diatonicTriad(degree: Int, scale: SpatialScale, root: Int) -> [Int] {
        let steps = scale.semitoneOffsets
        return [0, 2, 4].map { third in
            let index = degree + third
            return root + steps[index % steps.count] + 12 * (index / steps.count)
        }
    }

    public static func diatonicDuo(from blank: InstrumentDocument) throws -> InstrumentDocument {
        guard var chords = blank.channels.first else { throw ChannelPresetCodec.Failure.invalid }
        chords.name = "Chords"; chords.color = .blue; chords.levelDecibels = -6
        let palette = SpatialLayerColor.palette
        var melody = chords
        melody.id = fixedID(0xD200); melody.name = "Melody"; melody.color = palette[6]; melody.levelDecibels = 0
        let degrees: [(ControllerElement, String, Int, SpatialLayerColor)] = [
            (.dpadUp, "C", 0, .green), (.dpadLeft, "F", 3, .blue), (.dpadRight, "G", 4, .orange), (.dpadDown, "Am", 5, .purple),
        ]
        var layers = degrees.map { element, name, degree, color in
            ControllerLayer(name: name, color: color, element: element,
                routing: .init(target: .audioUnitNote(channel: 0, stripID: chords.id), program: .chord(notes: diatonicTriad(degree: degree, scale: duoScale, root: duoChordRoot),
                                                                       velocity: 90, transition: .holdUntilNext)))
        }
        layers.append(.init(name: "Melody", color: palette[6], element: .rightStick,
            routing: .init(target: .audioUnitNote(channel: 0, stripID: melody.id), program: .scale(rootMIDINote: duoMelodyRoot, lowestMIDINote: duoMelodyRoot,
                highestMIDINote: duoMelodyRoot + 12, scale: duoScale, directionDegrees: 90, ascending: true, transition: .legato))))
        layers.append(.init(name: "Chords darker", color: palette[3], element: .l2,
            routing: .init(target: .audioUnitCC(channel: 0, controller: 74, stripID: chords.id), program: .continuous(minimum: 0.5, maximum: 0.15, directionDegrees: 0, curve: .linear))))
        layers.append(.init(name: "Melody softer", color: palette[1], element: .r2,
            routing: .init(target: .audioUnitCC(channel: 0, controller: 11, stripID: melody.id), program: .continuous(minimum: 1, maximum: 0.4, directionDegrees: 0, curve: .linear))))
        for index in layers.indices {
            layers[index].id = fixedID(0xD000 + index)
            layers[index].routing.id = fixedID(0xD100 + index)
        }
        var document = blank
        document.channels = [chords, melody]
        document.controller = ControllerDocument(layers: layers)
        return document
    }
}
