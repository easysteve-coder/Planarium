import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerCore

/// VARIATION V3b: the inspector's draft is never a document. It offers only
/// playable, unlocked chords, asks for a suggested root to be confirmed, names
/// what is missing, and applies as one valid edit.
final class ChordVariationDraftTests: XCTestCase {
    private let strip = UUID(uuidString: "7B000000-0000-0000-0000-0000000000C1")!
    private func chord(_ name: String, _ element: ControllerElement, _ notes: [Int], _ transition: SpatialNoteTransition = .holdUntilNext,
                       context: ChordContext? = nil, locked: Bool = false) -> ControllerLayer {
        .init(name: name, color: .blue, element: element,
              routing: .init(target: .audioUnitNote(channel: 0, stripID: strip), program: .chord(notes: notes, velocity: 90, transition: transition)),
              isLocked: locked, chordContext: context)
    }
    private func compiles(_ document: ControllerDocument, arpeggiated: Set<UUID> = []) -> Bool {
        (try? CompiledControllerLayout(document, source: .controller(0), sumEndpoint: nil, arpeggiatedStrips: arpeggiated)) != nil
    }

    func testOnlyPlayableUnlockedChordsAreOfferedAndAnInvertedRootMustBeConfirmed() {
        let c = chord("C", .dpadUp, [48, 52, 55])
        let inverted = chord("C/E", .dpadLeft, [52, 55, 60])
        let toggled = chord("T", .dpadRight, [48, 52, 55], .toggle)
        let locked = chord("L", .dpadDown, [48, 52, 55], locked: true)
        let document = ControllerDocument(layers: [c, inverted, toggled, locked])
        XCTAssertEqual(ChordVariationDraft.candidates(in: document).map(\.name), ["C", "C/E"])
        var draft = ChordVariationDraft.adding(on: .l1, in: document)
        XCTAssertEqual(draft.roots[inverted.id], 4, "suggested from the lowest note: E, which is the third")
        XCTAssertEqual(draft.unconfirmed, [c.id, inverted.id])
        XCTAssertEqual(draft.problem(in: document, arpeggiatedStrips: []), "Choose at least one chord to vary")
        draft.targets = [inverted.id]
        XCTAssertEqual(draft.problem(in: document, arpeggiatedStrips: []), "Confirm the root of C/E (suggested from its lowest note)")
        draft.confirmRoot(of: inverted.id)
        XCTAssertNil(draft.problem(in: document, arpeggiatedStrips: []),
                     "E as root is defined (G is a minor third above it) but not what the chord means: hence the confirmation")
        draft.setRoot(0, of: inverted.id)
        XCTAssertNil(draft.problem(in: document, arpeggiatedStrips: []), "the true root C")
        XCTAssertEqual(draft.problem(in: document, arpeggiatedStrips: [strip]),
                       "C/E plays on a strip with an arpeggiator · a variation cannot play under it")
    }

    /// The draft applies as ONE valid edit: the new gesture on top, every
    /// chosen chord's context set, locked or unchosen chords untouched.
    func testApplyingIsOneValidEditThatSetsOnlyTheChosenContexts() throws {
        let c = chord("C", .dpadUp, [48, 52, 55]), f = chord("F", .dpadLeft, [53, 57, 60])
        let locked = chord("G", .dpadRight, [55, 59, 62], context: .init(root: 7, key: .init(tonic: 0, scale: .major)), locked: true)
        let document = ControllerDocument(layers: [c, f, locked])
        var draft = ChordVariationDraft.adding(on: .l1, in: document)
        draft.kind = .diatonicSeventh
        draft.targets = [c.id, f.id]
        draft.confirmRoot(of: c.id); draft.confirmRoot(of: f.id)
        XCTAssertNil(draft.problem(in: document, arpeggiatedStrips: []))
        let edit = draft.edit(in: document, name: "Seventh", color: .orange)
        XCTAssertTrue(compiles(edit.controller))
        let gesture = try XCTUnwrap(edit.controller.layers.first)
        XCTAssertEqual(gesture.routing.target, .chordVariation(kind: .diatonicSeventh, targetLayers: [c.id, f.id]))
        XCTAssertEqual(gesture.element, .l1)
        XCTAssertEqual(edit.controller.layers.first { $0.id == f.id }?.chordContext, .init(root: 5, key: .init(tonic: 0, scale: .major)))
        XCTAssertEqual(edit.controller.layers.first { $0.id == locked.id }, locked, "a locked chord is never changed")
        XCTAssertEqual(edit.controller.layers.count, 4)
    }

    /// Editing keeps the layer, changes kind and targets; sus4 does not need
    /// the key, but a key a chord already has is never dropped.
    func testEditingAnExistingVariationKeepsItsLayerAndExistingKeys() throws {
        let key = ChordKey(tonic: 0, scale: .major)
        let c = chord("C", .dpadUp, [48, 52, 55], context: .init(root: 0, key: key))
        let a = chord("Am", .dpadDown, [57, 60, 64], context: .init(root: 9, key: key))
        let gesture = ControllerLayer(name: "Seventh", color: .orange, element: .l1,
                                      routing: .init(target: .chordVariation(kind: .diatonicSeventh, targetLayers: [c.id]), program: .constant(1)))
        let document = ControllerDocument(layers: [gesture, c, a])
        var draft = try XCTUnwrap(ChordVariationDraft.editing(gesture, in: document))
        XCTAssertEqual(draft.targets, [c.id]); XCTAssertEqual(draft.key, key); XCTAssertTrue(draft.unconfirmed.isEmpty)
        draft.kind = .sus4; draft.targets.insert(a.id)
        let edit = draft.edit(in: document, name: "ignored", color: .purple)
        XCTAssertTrue(compiles(edit.controller))
        XCTAssertEqual(edit.controller.layers.map(\.id), document.layers.map(\.id), "same layers, same order")
        XCTAssertEqual(edit.controller.layers[0].routing.id, gesture.routing.id)
        XCTAssertEqual(edit.controller.layers[0].routing.target, .chordVariation(kind: .sus4, targetLayers: [c.id, a.id]))
        XCTAssertEqual(edit.controller.layers[2].chordContext?.key, key, "kept although sus4 needs no key")
        XCTAssertNil(ChordVariationDraft.editing(c, in: document), "a chord is no variation")
    }

    /// Codex V3b A: chords in different keys keep theirs; only a chord without one takes the draft's key.
    func testEachChordKeepsItsOwnKey() throws {
        let cMajor = ChordKey(tonic: 0, scale: .major), aMinor = ChordKey(tonic: 9, scale: .naturalMinor)
        let c = chord("C", .dpadUp, [48, 52, 55], context: .init(root: 0, key: cMajor))
        let e = chord("Em", .dpadLeft, [52, 55, 59], context: .init(root: 4, key: aMinor))
        let g = chord("G", .dpadRight, [55, 59, 62])
        let document = ControllerDocument(layers: [c, e, g])
        var draft = ChordVariationDraft.adding(on: .l1, in: document)
        draft.kind = .diatonicSeventh; draft.targets = [c.id, e.id]
        XCTAssertFalse(draft.needsDraftKey(in: document), "both have their own key")
        draft.targets.insert(g.id); draft.confirmRoot(of: g.id); draft.key = .init(tonic: 7, scale: .major)
        XCTAssertTrue(draft.needsDraftKey(in: document))
        let next = draft.edit(in: document, name: "7", color: .orange).controller
        XCTAssertEqual(next.layers.first { $0.id == c.id }?.chordContext?.key, cMajor)
        XCTAssertEqual(next.layers.first { $0.id == e.id }?.chordContext?.key, aMinor, "never unified")
        XCTAssertEqual(next.layers.first { $0.id == g.id }?.chordContext?.key, .init(tonic: 7, scale: .major))
        XCTAssertTrue(compiles(next))
    }

    func testEveryProblemIsNamed() {
        let fifth = chord("Power", .dpadUp, [48, 55])
        let document = ControllerDocument(layers: [fifth])
        var draft = ChordVariationDraft.adding(on: .l1, in: document)
        draft.targets = [fifth.id]; draft.confirmRoot(of: fifth.id)
        XCTAssertEqual(draft.problem(in: document, arpeggiatedStrips: []), "Power: it has no single third to suspend")
        draft.kind = .inversion2
        XCTAssertNil(draft.problem(in: document, arpeggiatedStrips: []))
        draft.kind = .diatonicSeventh; draft.key = .init(tonic: 2, scale: .major)
        XCTAssertEqual(draft.problem(in: document, arpeggiatedStrips: []), "Power: its root is not in the chosen key")
    }
}
