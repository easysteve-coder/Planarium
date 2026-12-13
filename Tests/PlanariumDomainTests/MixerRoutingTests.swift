import XCTest
import PlanariumMusicCore

/// The solo/mute truth table of the bus mixer (BUSSE), two playing strips A, B and two aux X, Y.
final class MixerRoutingTests: XCTestCase {
    private var a = InstrumentChannel(id: UUID(), name: "A")
    private var b = InstrumentChannel(id: UUID(), name: "B")
    private var x = AuxChannel(bus: 1, name: "X")
    private var y = AuxChannel(bus: 2, name: "Y")
    private let aToX = UUID(), bToX = UUID(), bToY = UUID()

    override func setUp() {
        a.sends = [ChannelSend(id: aToX, bus: 1)]
        b.sends = [ChannelSend(id: bToX, bus: 1), ChannelSend(id: bToY, bus: 2, preFader: true)]
    }
    private func route() -> MixerRouting { .derive(channels: [a, b], aux: [x, y]) }

    func testWithoutSoloOnlyExplicitMutesClosePaths() {
        var r = route()
        XCTAssertEqual(r.strips[a.id], .init(source: true, dry: true, sends: [aToX: true]))
        XCTAssertEqual(r.returns, [x.id: true, y.id: true])
        a.muted = true; y.muted = true
        r = route()
        XCTAssertEqual(r.strips[a.id], .init(source: false, dry: false, sends: [aToX: false]), "mute closes dry and every send")
        XCTAssertEqual(r.strips[b.id]?.sends[bToY], true, "a send into a muted aux still runs; the return is closed")
        XCTAssertEqual(r.returns, [x.id: true, y.id: false])
    }

    func testASoloedStripKeepsItsDryItsSendsAndTheReturnsItReaches() {
        a.soloed = true
        let r = route()
        XCTAssertEqual(r.strips[a.id], .init(source: true, dry: true, sends: [aToX: true]))
        XCTAssertEqual(r.strips[b.id], .init(source: false, dry: false, sends: [bToX: false, bToY: false]),
                       "an unsoloed strip stops feeding the soloed strip's return")
        XCTAssertEqual(r.returns, [x.id: true, y.id: false])
    }

    func testASoloedAuxKeepsItsFeedersUpstreamWithTheirDryClosed() {
        y.soloed = true
        let r = route()
        XCTAssertEqual(r.strips[a.id], .init(source: false, dry: false, sends: [aToX: false]))
        XCTAssertEqual(r.strips[b.id], .init(source: true, dry: false, sends: [bToX: false, bToY: true]))
        XCTAssertEqual(r.returns, [x.id: false, y.id: true])
    }

    func testSeveralSolosOpenTheUnionAndAnExplicitMuteWins() {
        a.soloed = true; y.soloed = true
        var r = route()
        XCTAssertEqual(r.strips[a.id], .init(source: true, dry: true, sends: [aToX: true]))
        XCTAssertEqual(r.strips[b.id], .init(source: true, dry: false, sends: [bToX: false, bToY: true]))
        XCTAssertEqual(r.returns, [x.id: true, y.id: true])
        a.muted = true; y.muted = true
        r = route()
        XCTAssertEqual(r.strips[a.id]?.source, false, "mute before solo")
        XCTAssertEqual(r.returns, [x.id: false, y.id: false],
                       "a muted soloed strip reaches nothing; a muted soloed aux stays silent")
    }

    func testABypassedOrDanglingSendNeverOpens() {
        b.sends[1].bypassed = true
        b.sends.append(ChannelSend(bus: 9))
        y.soloed = true
        let r = route()
        XCTAssertEqual(r.strips[b.id]?.source, false, "the bypassed send does not keep B running")
        XCTAssertEqual(r.strips[b.id]?.sends.values.contains(true), false)
    }
}
