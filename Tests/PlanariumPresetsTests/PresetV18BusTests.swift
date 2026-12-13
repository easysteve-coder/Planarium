import XCTest
import PlanariumMusicCore
import PlanariumDomain
@testable import PlanariumPresets

/// Format 18 (BUSSE): sends and aux strips need format 18; legacy prepared send values stay as they were.
final class PresetV18BusTests: XCTestCase {
    private func blank() throws -> InstrumentDocument {
        try PresetV6Codec.decode(XCTUnwrap(FactoryPresetLibrary.standard.data(named: "Factory 00 Blank Channel"))).document
    }
    private func version(_ data: Data) throws -> Int {
        try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["formatVersion"] as? Int)
    }
    private func routed() throws -> InstrumentDocument {
        var document = try blank()
        document.auxChannels = [AuxChannel(bus: 3, levelDecibels: -4, pan: 0.25)]
        document.channels[0].sends = [ChannelSend(bus: 3, levelDecibels: 6, preFader: true)]
        return document
    }

    func testSendsAndAuxRoundTripInFormat18AndOlderContainersRefuse() throws {
        let preset = InstrumentPresetV6(name: "Bus", document: try routed())
        let data = try PresetDocumentWriter.encode(preset)
        XCTAssertEqual(try version(data), 18)
        let back = try PresetV18Codec.decode(data)
        XCTAssertEqual(back.document.auxChannels, preset.document.auxChannels)
        XCTAssertEqual(back.document.channels[0].sends, preset.document.channels[0].sends)
        XCTAssertEqual(try PresetDocumentWriter.encode(back), data, "stable bytes")
        XCTAssertThrowsError(try PresetV17Codec.encode(preset)) { XCTAssertTrue($0 is PresetFormat18Required, "\($0)") }
        var onlyAux = preset; onlyAux.document.channels[0].sends = []
        XCTAssertThrowsError(try PresetV17Codec.encode(onlyAux)) { XCTAssertTrue($0 is PresetFormat18Required, "\($0)") }
        let relabelled = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"formatVersion\":18", with: "\"formatVersion\":17").utf8)
        guard case .failure = PresetDocumentReader.read(relabelled) else { return XCTFail("format 17 read a bus") }
        guard case .success(let reading) = PresetDocumentReader.read(data) else { return XCTFail("format 18 is read") }
        XCTAssertEqual(reading.sourceVersion, 18)
    }

    func testDocumentsWithoutBusesKeepTheirBytesAndLegacySendValuesStayInactive() throws {
        var document = try blank()
        document.channels[0].sendALevelDecibels = -9.5
        let preset = InstrumentPresetV6(name: "Legacy", document: document)
        let data = try PresetDocumentWriter.encode(preset)
        XCTAssertEqual(data, try PresetV6Codec.encode(preset), "no bus: unchanged lowest format")
        let back = try PresetDocumentReader.read(data).get()
        let live = try back.replacing(try blank())
        XCTAssertEqual(live.channels[0].sendALevelDecibels, -9.5)
        XCTAssertEqual(live.channels[0].sends, [], "a legacy value never becomes a sounding send")
        XCTAssertEqual(live.auxChannels, [])
        for name in FactoryPresetLibrary.standard.names {
            let factory = try XCTUnwrap(FactoryPresetLibrary.standard.data(named: name))
            let read = try PresetDocumentReader.read(factory).get()
            XCTAssertLessThan(read.sourceVersion, 18, name)
        }
    }

    func testATemplateKeepsTheLiveAuxStripsAndCarriesNone() throws {
        let live = try routed()
        let template = InstrumentPresetV6(name: "Template", document: try blank(), includesChannel: false)
        let data = try PresetDocumentWriter.encode(template)
        XCTAssertLessThan(try version(data), 18)
        let next = try PresetDocumentReader.read(data).get().replacing(live)
        XCTAssertEqual(next.auxChannels, live.auxChannels)
        XCTAssertEqual(next.channels, live.channels)
    }

    func testAChannelPresetIsTheSoundAndKeepsTheDestinationRouting() throws {
        let source = try routed().channels[0]
        let preset = ChannelPreset(name: "Sound", channel: source)
        XCTAssertEqual(preset.channel.sends, [])
        let data = try ChannelPresetCodec.encode(preset)
        XCTAssertEqual(try ChannelPresetCodec.decode(data), preset, "version 1 unchanged")
        var destination = InstrumentChannel(id: UUID())
        destination.sends = [ChannelSend(bus: 5, levelDecibels: -12)]
        XCTAssertEqual(preset.replacing(destination).sends, destination.sends)
    }

    func testTheCompilerRefusesEveryBrokenBusReference() throws {
        _ = try InstrumentCompiler.compile(try routed())
        let broken: [(String, (inout InstrumentDocument) -> Void)] = [
            ("missing aux", { $0.channels[0].sends[0].bus = 4 }),
            ("two sends to one bus", { $0.channels[0].sends.append(ChannelSend(bus: 3)) }),
            ("send above +6 dB", { $0.channels[0].sends[0].levelDecibels = 6.5 }),
            ("send below −∞", { $0.channels[0].sends[0].levelDecibels = -121 }),
            ("non-finite send", { $0.channels[0].sends[0].levelDecibels = .nan }),
            ("bus out of range", { $0.auxChannels[0].bus = 17; $0.channels[0].sends = [] }),
            ("duplicate bus", { $0.auxChannels.append(AuxChannel(bus: 3)) }),
            ("duplicate aux id", { $0.auxChannels.append(AuxChannel(id: $0.auxChannels[0].id, bus: 4)) }),
            ("aux id of a strip", { $0.auxChannels[0].id = $0.channels[0].id }),
            ("aux pan", { $0.auxChannels[0].pan = 1.5 }),
            ("aux level", { $0.auxChannels[0].levelDecibels = .infinity }),
            ("nine sends", { doc in
                doc.auxChannels = (1...9).map { AuxChannel(bus: $0) }
                doc.channels[0].sends = (1...9).map { ChannelSend(bus: $0) }
            }),
            ("seventeen aux", { $0.auxChannels = (1...17).map { AuxChannel(bus: min($0, 16)) } }),
        ]
        for (name, breakIt) in broken {
            var document = try routed()
            breakIt(&document)
            XCTAssertThrowsError(try InstrumentCompiler.compile(document), name) {
                XCTAssertEqual($0 as? CompiledInstrumentError, .invalidBusRouting, name)
            }
        }
        var eight = try routed()
        eight.auxChannels = (1...16).map { AuxChannel(bus: $0) }
        eight.channels[0].sends = (1...8).map { ChannelSend(bus: $0) }
        XCTAssertNoThrow(try InstrumentCompiler.compile(eight), "8 sends and 16 aux are allowed")
    }
}
