import XCTest
import PlanariumMusicCore
@testable import PlanariumControllerCore

/// VARIATION V1 (pure): the named chord variations from an explicit harmonic
/// context, and the core's neutral reshape of notes a routing already sounds.
final class ChordVariationCoreTests: XCTestCase {
    private let cMajor = ChordKey(tonic: 0, scale: .major)

    // MARK: Transformation

    func testEachKindOnTheFourDuoChordsInC() throws {
        func v(_ kind: ChordVariation, _ notes: [Int], root: Int) throws -> [Int] {
            try kind.applied(to: notes, context: .init(root: root, key: cMajor))
        }
        let c = [48, 52, 55], f = [53, 57, 60], g = [55, 59, 62], am = [57, 60, 64]
        XCTAssertEqual(try v(.sus4, c, root: 0), [48, 53, 55], "Csus4: E → F")
        XCTAssertEqual(try v(.sus4, am, root: 9), [57, 62, 64], "Asus4: minor third C → D")
        XCTAssertEqual(try v(.sus4, f, root: 5), [53, 58, 60], "Fsus4 is the perfect fourth B♭, not the key's B")
        XCTAssertEqual(try v(.diatonicSeventh, c, root: 0), [48, 52, 55, 59], "Cmaj7")
        XCTAssertEqual(try v(.diatonicSeventh, f, root: 5), [53, 57, 60, 64], "Fmaj7")
        XCTAssertEqual(try v(.diatonicSeventh, g, root: 7), [55, 59, 62, 65], "G7")
        XCTAssertEqual(try v(.diatonicSeventh, am, root: 9), [57, 60, 64, 67], "Am7")
        XCTAssertEqual(try v(.inversion1, c, root: 0), [52, 55, 60], "E–G–C")
        XCTAssertEqual(try v(.inversion2, c, root: 0), [55, 60, 64], "G–C–E")
        XCTAssertEqual(try v(.inversion1, am, root: 9), [60, 64, 69])
    }

    /// The context decides, not the notes: the same C–E–G is Cmaj7 in C and C7 in F.
    func testTheKeyDecidesTheSeventhAndIsNeverGuessed() throws {
        XCTAssertEqual(try ChordVariation.diatonicSeventh.applied(to: [48, 52, 55], context: .init(root: 0, key: .init(tonic: 5, scale: .major))),
                       [48, 52, 55, 58], "C7 as V of F")
        XCTAssertThrowsError(try ChordVariation.diatonicSeventh.applied(to: [48, 52, 55], context: .init(root: 0))) {
            XCTAssertEqual($0 as? ChordVariationError, .needsKey, "no silent chromatic fallback")
        }
        XCTAssertThrowsError(try ChordVariation.diatonicSeventh.applied(to: [49, 53, 56], context: .init(root: 1, key: cMajor))) {
            XCTAssertEqual($0 as? ChordVariationError, .rootNotInKey)
        }
        XCTAssertThrowsError(try ChordVariation.diatonicSeventh.applied(to: [48, 52, 55], context: .init(root: 0, key: .init(tonic: 0, scale: .majorPentatonic)))) {
            XCTAssertEqual($0 as? ChordVariationError, .invalidContext, "a seventh needs a seven-step scale")
        }
        // An inverted voicing keeps its stated root: E–G–C with root C.
        XCTAssertEqual(try ChordVariation.sus4.applied(to: [52, 55, 60], context: .init(root: 0)), [53, 55, 60])
    }

    func testInvalidChordsAreRejectedNotBent() {
        func error(_ kind: ChordVariation, _ notes: [Int], root: Int) -> ChordVariationError? {
            do { _ = try kind.applied(to: notes, context: .init(root: root, key: cMajor)); return nil } catch { return error as? ChordVariationError }
        }
        XCTAssertEqual(error(.sus4, [50, 53, 57], root: 0), .rootMissing, "Dm with a stated root C")
        XCTAssertEqual(error(.sus4, [48, 55], root: 0), .thirdMissing, "a power chord has no third to suspend")
        XCTAssertEqual(error(.sus4, [48, 51, 52, 55], root: 0), .thirdMissing, "two thirds are ambiguous")
        XCTAssertEqual(error(.inversion2, [48, 52], root: 0), .fifthMissing)
        XCTAssertEqual(error(.diatonicSeventh, [120, 124, 127], root: 0), .outOfRange)
        XCTAssertEqual(error(.sus4, [], root: 0), .invalidChord)
        XCTAssertEqual(error(.sus4, [48, 52, 55], root: 12), .invalidContext)
    }

    /// Always from the base form: the same report twice gives the same result;
    /// a varied form is no valid input (the engine keeps the base for this).
    func testTheBaseFormIsTheOnlyInputSoNothingDrifts() throws {
        let base = [48, 52, 55], context = ChordContext(root: 0)
        let once = try ChordVariation.inversion1.applied(to: base, context: context)
        XCTAssertEqual(try ChordVariation.inversion1.applied(to: base, context: context), once)
        let sus = try ChordVariation.sus4.applied(to: base, context: context)
        XCTAssertThrowsError(try ChordVariation.sus4.applied(to: sus, context: context), "a varied form is no base: it has no third left")
    }

    // MARK: Core reshape

    struct Cell: LedgerCell { let n: Int; func continuesContact(from previous: Cell) -> Bool { false } }
    private let strip = UUID(uuidString: "7A000000-0000-0000-0000-0000000000A1")!

    private func chord(_ notes: [Int], _ transition: SpatialNoteTransition, channel: UInt8 = 0, velocity: UInt8 = 90) -> SpatialRouting {
        .init(target: .audioUnitNote(channel: channel, stripID: strip), program: .chord(notes: notes, velocity: velocity, transition: transition))
    }
    private func item(_ routing: SpatialRouting, open: Bool, _ notes: [Int]? = nil, cell: Int = 0) -> SourcePlayItem<Cell> {
        guard case let .chord(base, velocity, transition) = routing.program else { fatalError() }
        let value: SpatialEvaluatedValue = open
            ? .notes(Set((notes ?? base).map { SpatialPlayedNote(number: UInt8($0), velocity: velocity) }), transition: transition)
            : SourcePlayCore<Cell>.inactive(routing.program)
        return .init(routing: routing, open: open, value: value, cell: .init(n: cell), rest: 0)
    }
    private func text(_ events: [MusicEvent]) -> [String] {
        events.compactMap {
            switch $0 {
            case let .noteOn(_, channel, note): return "on\(channel) \(note.number)"
            case let .noteOff(_, channel, note): return "off\(channel) \(note.number)"
            default: return nil
            }
        }
    }
    private func core(_ routings: [SpatialRouting]) -> SourcePlayCore<Cell> {
        var core = SourcePlayCore<Cell>()
        _ = core.install(destinations: Dictionary(uniqueKeysWithValues: routings.map { ($0.id, .audioUnit(stripID: strip)) }), kept: [])
        return core
    }

    /// A physically held chord: only the difference sounds, common tones stay,
    /// and the varied value evaluated afterwards is no new strike.
    func testAHeldChordVariesAndReturnsWithOnlyTheDifference() {
        let c = chord([48, 52, 55], .legato)
        var core = core([c])
        XCTAssertEqual(text(core.evaluate([item(c, open: true)], at: 0)), ["on0 48", "on0 52", "on0 55"])
        XCTAssertEqual(text(core.reshape(routingID: c.id, to: [48, 53, 55])), ["off0 52", "on0 53"])
        XCTAssertEqual(text(core.evaluate([item(c, open: true, [48, 53, 55])], at: 0.1)), [], "the varied value is no new entry")
        XCTAssertEqual(text(core.reshape(routingID: c.id, to: [48, 52, 55])), ["off0 53", "on0 52"], "back to the base form")
        XCTAssertEqual(text(core.reshape(routingID: c.id, to: [48, 52, 55])), [], "the same shape twice: nothing")
        XCTAssertEqual(core.soundingNoteCount, 3)
    }

    /// A released Hold chord keeps its Hold through the variation; the next
    /// chord ends exactly what sounds, the varied voicing.
    func testAReleasedHoldChordVariesWithoutANewEntry() {
        let c = chord([48, 52, 55], .holdUntilNext), f = chord([53, 57, 60], .holdUntilNext)
        var core = core([c, f])
        _ = core.evaluate([item(c, open: true), item(f, open: false)], at: 0)
        XCTAssertEqual(text(core.evaluate([item(c, open: false), item(f, open: false)], at: 0.1)), [], "held after release")
        XCTAssertEqual(text(core.reshape(routingID: c.id, to: [48, 52, 55, 59])), ["on0 59"], "Cmaj7: one added note")
        XCTAssertEqual(text(core.evaluate([item(c, open: false), item(f, open: false)], at: 0.2)), [], "still held, still varied")
        XCTAssertEqual(core.soundingNoteCount, 4)
        let next = text(core.evaluate([item(c, open: false), item(f, open: true, cell: 1)], at: 0.3))
        XCTAssertEqual(next.filter { $0.hasPrefix("off") }.sorted(), ["off0 48", "off0 52", "off0 55", "off0 59"])
        XCTAssertEqual(next.filter { $0.hasPrefix("on") }, ["on0 53", "on0 57", "on0 60"])
    }

    func testASilentRoutingNeverGetsANote() {
        let c = chord([48, 52, 55], .legato)
        var core = core([c])
        XCTAssertEqual(core.reshape(routingID: c.id, to: [48, 53, 55]), [])
        _ = core.evaluate([item(c, open: true)], at: 0)
        _ = core.evaluate([item(c, open: false)], at: 0.1)
        XCTAssertEqual(core.reshape(routingID: c.id, to: [48, 53, 55]), [], "after release: nothing to vary")
        XCTAssertEqual(core.soundingNoteCount, 0)
    }

    /// Another owner of a shared pitch keeps it; a foreign Hold is never released.
    func testOtherOwnersAndForeignHoldsStayUntouched() {
        let c = chord([48, 52, 55], .legato), e = chord([52], .legato), hold = chord([36], .holdUntilNext, channel: 1)
        var core = core([c, e, hold])
        _ = core.evaluate([item(hold, open: true), item(c, open: false), item(e, open: false)], at: 0)
        _ = core.evaluate([item(hold, open: false), item(c, open: true, cell: 1), item(e, open: true, cell: 2)], at: 0.1)
        XCTAssertEqual(core.soundingNoteCount, 4, "C–E–G with E shared, plus the foreign hold")
        XCTAssertEqual(text(core.reshape(routingID: c.id, to: [48, 53, 55])), ["on0 53"], "E stays: the other owner holds it")
        XCTAssertEqual(core.soundingNoteCount, 5)
        XCTAssertEqual(text(core.evaluate([item(hold, open: false), item(c, open: true, [48, 53, 55], cell: 1), item(e, open: false)], at: 0.2)),
                       ["off0 52"], "E ends with its last owner")
        XCTAssertTrue(text(core.reshape(routingID: c.id, to: [48, 52, 55])).allSatisfy { !$0.contains("36") }, "the foreign hold is untouched")
        XCTAssertEqual(core.soundingNoteCount, 4)
    }

    /// A pitch the variation adds that another owner already sounds is not struck
    /// twice, and it keeps sounding when the variation leaves it again.
    func testAnAddedPitchAnotherOwnerSoundsIsNotStruckTwice() {
        let c = chord([48, 52, 55], .legato), f = chord([53], .legato)
        var core = core([c, f])
        _ = core.evaluate([item(c, open: true), item(f, open: true, cell: 1)], at: 0)
        XCTAssertEqual(text(core.reshape(routingID: c.id, to: [48, 53, 55])), ["off0 52"], "F already sounds: no second On")
        XCTAssertEqual(text(core.reshape(routingID: c.id, to: [48, 52, 55])), ["on0 52"], "F stays with its own owner")
        XCTAssertEqual(core.soundingNoteCount, 4)
    }

    /// Codex V1 A: the Hold key stays pressed through the variation. The reports
    /// with the varied (and later the base) value continue the entry: only the
    /// two differences sound; a real new press still strikes.
    func testAHoldKeptPressedVariesWithoutRetriggering() {
        let c = chord([48, 52, 55], .holdUntilNext)
        var core = core([c])
        XCTAssertEqual(text(core.evaluate([item(c, open: true)], at: 0)), ["on0 48", "on0 52", "on0 55"])
        XCTAssertEqual(text(core.reshape(routingID: c.id, to: [48, 53, 55])), ["off0 52", "on0 53"])
        XCTAssertEqual(text(core.evaluate([item(c, open: true, [48, 53, 55])], at: 0.1)), [], "still pressed, varied: no new entry")
        XCTAssertEqual(text(core.evaluate([item(c, open: true, [48, 53, 55])], at: 0.2)), [], "an identical report: nothing")
        XCTAssertEqual(text(core.reshape(routingID: c.id, to: [48, 52, 55])), ["off0 53", "on0 52"])
        XCTAssertEqual(text(core.evaluate([item(c, open: true)], at: 0.3)), [], "back in the base form, still pressed: nothing")
        XCTAssertEqual(text(core.evaluate([item(c, open: false)], at: 0.4)), [], "released: the Hold keeps sounding")
        XCTAssertEqual(core.soundingNoteCount, 3)
        let again = text(core.evaluate([item(c, open: true, cell: 1)], at: 0.5))
        XCTAssertEqual(again.filter { $0.hasPrefix("on") }.count, 3, "a real new press strikes the chord again: \(again)")
    }

    /// Codex V1 B: a shared physical pitch with another velocity is one note.
    /// No second On, no Off while another owner still holds it, in either order.
    func testASharedPitchWithAnotherVelocityIsOnePhysicalNote() {
        func setup(channel: UInt8 = 0) -> (SourcePlayCore<Cell>, SpatialRouting, SpatialRouting) {
            let c = chord([48, 52, 55], .legato), f = chord([53], .legato, channel: channel, velocity: 100)
            var played = self.core([c, f])
            _ = played.evaluate([item(c, open: true), item(f, open: true, cell: 1)], at: 0)
            return (played, c, f)
        }
        // A returns first: F stays with B; B's release ends it exactly once.
        var (core, c, f) = setup()
        XCTAssertEqual(text(core.reshape(routingID: c.id, to: [48, 53, 55])), ["off0 52"], "F/100 sounds: F/90 is not struck again")
        XCTAssertEqual(text(core.reshape(routingID: c.id, to: [48, 52, 55])), ["on0 52"], "no Off for B's F")
        XCTAssertEqual(text(core.evaluate([item(c, open: true), item(f, open: false, cell: 1)], at: 0.1)), ["off0 53"])
        // B releases first: A still holds F, so no Off; A's return ends it once.
        (core, c, f) = setup()
        _ = core.reshape(routingID: c.id, to: [48, 53, 55])
        XCTAssertEqual(text(core.evaluate([item(c, open: true, [48, 53, 55]), item(f, open: false, cell: 1)], at: 0.1)), [],
                       "A still holds F physically")
        XCTAssertEqual(text(core.reshape(routingID: c.id, to: [48, 52, 55])), ["off0 53", "on0 52"])
        // Another channel is another pitch: struck on its own.
        (core, c, f) = setup(channel: 1)
        XCTAssertEqual(text(core.reshape(routingID: c.id, to: [48, 53, 55])), ["off0 52", "on0 53"])
    }

    /// Codex V1 B rest: every group release respects the physical pitch too —
    /// install without the varied routing, a targeted release, and overlap tails.
    func testInstallAndTargetedReleaseKeepAPitchAnotherVelocityStillHolds() {
        let c = chord([48, 52, 55], .legato), f = chord([53], .legato, velocity: 100)
        let destination = SpatialOutputDestination.audioUnit(stripID: strip)
        var core = core([c, f])
        _ = core.evaluate([item(c, open: true), item(f, open: true, cell: 1)], at: 0)
        _ = core.reshape(routingID: c.id, to: [48, 53, 55])
        let removed = text(core.install(destinations: [f.id: destination], kept: [f.id]))
        XCTAssertEqual(removed.sorted(), ["off0 48", "off0 55"], "the varied routing leaves; B keeps F: no F Off")
        XCTAssertEqual(text(core.install(destinations: [:], kept: [])), ["off0 53"], "B leaves: exactly one F Off")

        var second = self.core([c, f])
        _ = second.evaluate([item(c, open: true), item(f, open: true, cell: 1)], at: 0)
        _ = second.reshape(routingID: c.id, to: [48, 53, 55])
        XCTAssertEqual(text(second.release(routingIDs: [f.id], blocking: [])), [], "B's targeted release: A still holds F")
        XCTAssertEqual(text(second.release(routingIDs: [c.id], blocking: [])).sorted(), ["off0 48", "off0 53", "off0 55"], "one Off per pitch")
    }

    func testAnOverlapTailNeverEndsAPitchAnotherVelocityHolds() {
        let c = chord([48, 52, 55], .legato), f = chord([53], .overlap(milliseconds: 200), velocity: 100)
        // B moves away while A already holds F at another velocity: no tail is scheduled.
        var core = core([c, f])
        _ = core.evaluate([item(c, open: true), item(f, open: true, cell: 1)], at: 0)
        _ = core.reshape(routingID: c.id, to: [48, 53, 55])
        _ = core.evaluate([item(c, open: true, [48, 53, 55]), item(f, open: true, [57], cell: 1)], at: 0.1)
        XCTAssertFalse(text(core.advance(to: 1)).contains("off0 53"), "no F Off at the deadline")
        XCTAssertEqual(text(core.reshape(routingID: c.id, to: [48, 52, 55])), ["off0 53", "on0 52"], "A's return ends F once")
        // B moves away first (a tail F/100 runs), then A takes F: the expiring tail stays silent.
        var other = self.core([c, f])
        _ = other.evaluate([item(c, open: true), item(f, open: true, cell: 1)], at: 0)
        _ = other.evaluate([item(c, open: true), item(f, open: true, [57], cell: 1)], at: 0.1)
        XCTAssertEqual(text(other.reshape(routingID: c.id, to: [48, 53, 55])), ["off0 52"], "the tail still sounds F: no second On")
        XCTAssertFalse(text(other.advance(to: 1)).contains("off0 53"), "the tail ends without stopping A's F")
        XCTAssertEqual(text(other.reshape(routingID: c.id, to: [48, 52, 55])), ["off0 53", "on0 52"], "no F tail booking is left over")
        // A returns BEFORE B's tail deadline: F lives on through the tail and ends with it, once.
        var early = self.core([c, f])
        _ = early.evaluate([item(c, open: true), item(f, open: true, cell: 1)], at: 0)
        _ = early.evaluate([item(c, open: true), item(f, open: true, [57], cell: 1)], at: 0.1)
        XCTAssertEqual(text(early.reshape(routingID: c.id, to: [48, 53, 55])), ["off0 52"])
        XCTAssertEqual(text(early.reshape(routingID: c.id, to: [48, 52, 55])), ["on0 52"], "the running tail still sounds F: no Off yet")
        XCTAssertEqual(text(early.advance(to: 1)).filter { $0.contains("53") }, ["off0 53"], "the tail's deadline ends F exactly once")
        XCTAssertEqual(early.soundingNoteCount, 4, "C–E–G of A and B's new note")
    }

    /// Panic after a variation ends exactly what sounds and strikes nothing.
    func testReleaseAllAfterAVariationEndsWhatSoundsWithoutNewNotes() {
        let c = chord([48, 52, 55], .holdUntilNext)
        var core = core([c])
        _ = core.evaluate([item(c, open: true)], at: 0)
        _ = core.reshape(routingID: c.id, to: [52, 55, 60])
        let released = text(core.releaseAll(resetControls: false))
        XCTAssertEqual(released.sorted(), ["off0 52", "off0 55", "off0 60"])
        XCTAssertEqual(core.soundingNoteCount, 0)
    }
}
