import AppKit
import SwiftUI
import XCTest
import PlanariumDomain
import PlanariumAudio
import PlanariumPresets
@testable import PlanariumApplication
import PlanariumKit
import PlanariumMIDI
@testable import Planarium

/// BUSSE Schnitt 3: sends and aux strips through the document owner (one undo
/// step for a send plus its new aux, aux delete with its sends, mixer moves
/// while performing), the saved preset, and the mixer pictures.
@MainActor final class BusAuthoringTests: XCTestCase {
    func testTheFirstSendToABusAddsItsAuxInOneUndoStep() throws {
        let fixture = try MonitorRootFixture(), owner = fixture.root.document
        defer { fixture.root.terminate {} }
        let strip = owner.document.channels[0].id
        owner.setSendBus(stripID: strip, sendID: nil, bus: 3)
        XCTAssertEqual(owner.document.channels[0].sends.map(\.bus), [3])
        XCTAssertEqual(owner.document.auxChannels.map(\.bus), [3])
        let aux = owner.document.auxChannels[0]
        XCTAssertNotNil(fixture.root.audio.host(for: aux.id), "the aux strip is live")
        // A second slot to the same bus is refused without a change.
        let before = owner.document
        owner.setSendBus(stripID: strip, sendID: nil, bus: 3)
        XCTAssertEqual(owner.document, before)
        XCTAssertEqual(owner.notice, "Send change rejected")
        XCTAssertTrue(owner.undo())
        XCTAssertEqual(owner.document.channels[0].sends, [])
        XCTAssertEqual(owner.document.auxChannels, [], "send and aux leave together")
        XCTAssertNil(fixture.root.audio.host(for: aux.id))
    }

    func testRemovingTheLastSendKeepsTheAuxAndDeletingTheAuxTakesItsSends() throws {
        let fixture = try MonitorRootFixture(), owner = fixture.root.document
        defer { fixture.root.terminate {} }
        try owner.addChannel()
        let first = owner.document.channels[0].id, second = owner.document.channels[1].id
        owner.setSendBus(stripID: first, sendID: nil, bus: 1)
        owner.setSendBus(stripID: second, sendID: nil, bus: 1)
        let aux = try XCTUnwrap(owner.document.auxChannels.first)
        XCTAssertEqual(owner.sendsUsingAux(aux.id), 2)
        owner.setSendBus(stripID: first, sendID: owner.document.channels[0].sends[0].id, bus: nil)
        XCTAssertEqual(owner.document.auxChannels.map(\.id), [aux.id], "an aux with its effects is never deleted silently")
        try owner.deleteAux(aux.id)
        XCTAssertEqual(owner.document.auxChannels, [])
        XCTAssertEqual(owner.document.channels.flatMap(\.sends), [])
        XCTAssertTrue(owner.undo())
        XCTAssertEqual(owner.document.auxChannels.map(\.id), [aux.id])
        XCTAssertEqual(owner.document.channels[1].sends.map(\.bus), [1])
    }

    func testWhilePerformingLevelAndOnOffMoveButTheTapAndBusStay() throws {
        let fixture = try MonitorRootFixture(), owner = fixture.root.document
        defer { fixture.root.terminate {}; owner.canvas.setPerformanceLocked(false) }
        let strip = owner.document.channels[0].id
        owner.setSendBus(stripID: strip, sendID: nil, bus: 2)
        owner.canvas.setPerformanceLocked(true)
        var send = owner.document.channels[0].sends[0]
        send.levelDecibels = -9; send.bypassed = true
        owner.updateSend(stripID: strip, send)
        XCTAssertEqual(owner.document.channels[0].sends[0].levelDecibels, -9)
        XCTAssertTrue(owner.document.channels[0].sends[0].bypassed)
        send.preFader = true
        owner.updateSend(stripID: strip, send)
        XCTAssertFalse(owner.document.channels[0].sends[0].preFader, "the tap is authoring")
        owner.setSendBus(stripID: strip, sendID: send.id, bus: 5)
        XCTAssertEqual(owner.document.channels[0].sends[0].bus, 2, "the bus is authoring")
        var aux = owner.document.auxChannels[0]
        aux.levelDecibels = -3; aux.muted = true
        owner.updateAux(aux)
        XCTAssertEqual(owner.document.auxChannels[0].levelDecibels, -3)
        aux.name = "Hall"
        owner.updateAux(aux)
        XCTAssertEqual(owner.document.auxChannels[0].name, "Aux 2", "renaming is authoring")
    }

    func testTheSavedPresetCarriesSendsAndAuxInFormat18() throws {
        let fixture = try MonitorRootFixture(), owner = fixture.root.document
        defer { fixture.root.terminate {} }
        owner.setSendBus(stripID: owner.document.channels[0].id, sendID: nil, bus: 4)
        let snapshot = try owner.snapshotPresetDocument()
        XCTAssertEqual(snapshot.auxChannels.map(\.bus), [4])
        let data = try PresetDocumentWriter.encode(.init(name: "Bus", document: snapshot))
        let reading = try PresetDocumentReader.read(data).get()
        XCTAssertEqual(reading.sourceVersion, 18)
        let back = try reading.replacing(owner.document)
        XCTAssertEqual(back.auxChannels, snapshot.auxChannels)
        XCTAssertEqual(back.channels[0].sends, snapshot.channels[0].sends)
    }

    /// One picture per visibly different state, wide and compact: strip with
    /// sends (one pre, one off), the aux return, and the locked mixer.
    func testTheMixerShowsSendsAndAuxStripsWideAndCompact() throws {
        let fixture = try MonitorRootFixture(), owner = fixture.root.document
        defer { fixture.root.terminate {}; owner.canvas.setPerformanceLocked(false) }
        let strip = owner.document.channels[0].id
        owner.setSendBus(stripID: strip, sendID: nil, bus: 1)
        owner.setSendBus(stripID: strip, sendID: nil, bus: 2)
        var sends = owner.document.channels[0].sends
        sends[0].preFader = true; sends[0].levelDecibels = -6
        sends[1].bypassed = true
        for send in sends { owner.updateSend(stripID: strip, send) }
        var hall = owner.document.auxChannels[0]; hall.name = "Hall"; owner.updateAux(hall)
        let catalog = AudioCatalogModel(document: owner, source: EmptyCatalog())
        let devices = AudioOutputDeviceControlModel(host: fixture.root.audio)
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".agent_handoff/runs/busse")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for locked in [false, true] {
            owner.canvas.setPerformanceLocked(locked)
            for compact in [false, true] {
                let width = 72 * (owner.document.channels.count + owner.document.auxChannels.count + 1), height = compact ? 560 : 900
                let host = NSHostingView(rootView: MixerView(instrument: owner, audioUnits: catalog, host: fixture.root.audio,
                    midi: fixture.root.midi, devices: devices, compact: compact)
                    .environment(\.colorScheme, .dark).preferredColorScheme(.dark))
                host.frame = .init(x: 0, y: 0, width: width, height: height)
                let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: width, height: height),
                    styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = host; window.orderFrontRegardless()
                host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.15)); host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: directory.appendingPathComponent("mixer-\(locked ? "locked" : "edit")-\(compact ? "compact" : "wide").png"))
                window.close()
            }
        }
    }

    func testSendDisplayFollowsTheFaderLaw() {
        XCTAssertEqual(SendDisplay.position(forDecibels: -120), 0)
        XCTAssertEqual(SendDisplay.decibels(forPosition: 0), -120)
        XCTAssertEqual(SendDisplay.decibels(forPosition: 1), InstrumentChannel.maximumLevelDecibels, accuracy: 1e-9)
        for decibels in [-40.0, -12, -6, 0, 6] {
            XCTAssertEqual(SendDisplay.decibels(forPosition: SendDisplay.position(forDecibels: decibels)), decibels, accuracy: 0.01)
        }
        XCTAssertGreaterThan(SendDisplay.dragged(startDecibels: -6, translationY: -12), -6, "upwards is louder")
        XCTAssertEqual(SendDisplay.label(-120), "−∞")
        let aux = [AuxChannel(bus: 2, name: "Hall")]
        XCTAssertEqual(SendDisplay.busTitle(2, aux: aux), "Bus 2 · Hall")
        XCTAssertEqual(SendDisplay.busTitle(3, aux: aux), "Bus 3")
    }

    /// Codex Schnitt-3 P2 A: a late control callback of a removed aux is
    /// dropped and never rewrites the first playing strip.
    func testALateCallbackOfARemovedAuxNeverTouchesAPlayingStrip() throws {
        let fixture = try MonitorRootFixture(), owner = fixture.root.document
        defer { fixture.root.terminate {} }
        let strip = owner.document.channels[0].id
        XCTAssertEqual(strip, InstrumentChannel.legacyID, "the first strip has the fallback identity")
        owner.setSendBus(stripID: strip, sendID: nil, bus: 1)
        var first = owner.document.channels[0]; first.name = "Lead"; first.pan = 0.25; owner.updateChannel(first)
        let aux = try XCTUnwrap(owner.document.auxChannels.first)
        let catalog = AudioCatalogModel(document: owner, source: EmptyCatalog())
        let view = ChannelStripView(spatialInstrument: owner, audioUnits: catalog,
            host: try XCTUnwrap(fixture.root.audio.host(for: aux.id)), midiOutput: fixture.root.midi,
            audioDevices: AudioOutputDeviceControlModel(host: fixture.root.audio), stripID: aux.id, auxID: aux.id)
        view.edit { $0.pan = -0.5 }
        XCTAssertEqual(owner.document.auxChannels[0].pan, -0.5, "a live aux edit reaches the aux")
        try owner.deleteAux(aux.id)
        let before = owner.document.channels
        view.edit { $0.pan = 1 }            // e.g. a drag cancel delivered after the removal
        view.edit { $0.levelDecibels = -40 }
        XCTAssertEqual(owner.document.channels, before, "every playing strip stays as it was")
        XCTAssertEqual(owner.document.channels[0].name, "Lead")
    }

    /// Codex Schnitt-3 P3: scrolling down at −∞ keeps the send closed.
    func testScrollingAtMinusInfinityOpensOnlyUpwards() {
        for fine in [false, true] {
            XCTAssertEqual(SendDisplay.scrolled(-120, up: false, fine: fine), -120)
            XCTAssertEqual(SendDisplay.scrolled(-120, up: true, fine: fine), -60)
        }
        XCTAssertEqual(SendDisplay.scrolled(-6, up: false, fine: false), -7)
        XCTAssertEqual(SendDisplay.scrolled(-6, up: true, fine: true), -5.9, accuracy: 1e-9)
        XCTAssertEqual(SendDisplay.scrolled(6, up: true, fine: false), InstrumentChannel.maximumLevelDecibels)
        XCTAssertEqual(SendDisplay.scrolled(-119.5, up: false, fine: false), -120)
    }

    /// Owner 26.11. ("es erscheint kein Bus"): in a mounted empty strip the
    /// Sends slot lies fully inside the slot viewport; in a fully loaded strip
    /// it stays reachable through the same scroll path.
    func testTheSendsSlotIsVisibleInAnEmptyStripAndReachableInAFullOne() throws {
        _ = NSApplication.shared
        InspectorLayoutProbe.enabled = true
        defer { InspectorLayoutProbe.enabled = false }
        for full in [false, true] {
            let fixture = try MonitorRootFixture(), owner = fixture.root.document
            defer { fixture.root.terminate {} }
            if full {
                try owner.edit { document in
                    document.channels[0].midiEffects = (0..<4).map { _ in InstrumentMIDIEffect() }
                    document.channels[0].inserts = (0..<6).map { index in
                        InstrumentInsert(id: UUID(), plugin: .init(identity: .init(componentType: 0x61756678, componentSubType: UInt32(900 + index), componentManufacturer: 999)))
                    }
                }
            }
            let catalog = AudioCatalogModel(document: owner, source: EmptyCatalog())
            let host = NSHostingView(rootView: MixerView(instrument: owner, audioUnits: catalog, host: fixture.root.audio,
                midi: fixture.root.midi, devices: AudioOutputDeviceControlModel(host: fixture.root.audio), compact: false)
                .environment(\.colorScheme, .dark))
            let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: 300, height: 900),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host; window.orderFrontRegardless()
            host.frame = .init(x: 0, y: 0, width: 300, height: 900)
            host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.15)); host.layoutSubtreeIfNeeded()
            var probes: [NSView] = []
            func visit(_ view: NSView) {
                if view.identifier?.rawValue == "inspector.frame.mixer.send.add" { probes.append(view) }
                view.subviews.forEach(visit)
            }
            visit(host)
            let add = try XCTUnwrap(probes.first, "the strip offers the Sends slot (full: \(full))")
            let scroll = try XCTUnwrap(add.enclosingScrollView, "the slot area scrolls")
            func shown() -> Bool {
                let slot = add.convert(add.bounds, to: nil), clip = scroll.contentView.convert(scroll.contentView.bounds, to: nil)
                return slot.height > 0 && clip.insetBy(dx: -0.5, dy: -0.5).contains(slot)
            }
            if full {
                XCTAssertFalse(shown(), "a full strip pushes Sends below the fold (otherwise this case proves nothing)")
                add.scrollToVisible(add.bounds); host.layoutSubtreeIfNeeded()
            }
            XCTAssertTrue(shown(), "the Sends slot is fully visible (full: \(full))")
            window.close()
        }
    }

    /// Owner 26.11. ("es erscheint kein Bus"): the mixer column of the
    /// workspace made room for the playing strips only, so the new aux sat in
    /// the hidden part of the horizontal scroll. After the first send the aux
    /// strip lies fully inside the column the workspace gives the mixer.
    func testTheNewAuxStripIsInsideTheWorkspaceMixerColumn() throws {
        _ = NSApplication.shared
        InspectorLayoutProbe.enabled = true
        defer { InspectorLayoutProbe.enabled = false }
        let fixture = try MonitorRootFixture(), owner = fixture.root.document
        defer { fixture.root.terminate {} }
        owner.setSendBus(stripID: owner.document.channels[0].id, sendID: nil, bus: 1)
        XCTAssertEqual(ContentView.mixerStripCount(owner.document), 2)
        for windowWidth in [1280.0, 2000] {
            let column = WorkspaceLayout.forAvailableWidth(windowWidth, channelCount: ContentView.mixerStripCount(owner.document))[.channelStrip].width
            let catalog = AudioCatalogModel(document: owner, source: EmptyCatalog())
            let host = NSHostingView(rootView: MixerView(instrument: owner, audioUnits: catalog, host: fixture.root.audio,
                midi: fixture.root.midi, devices: AudioOutputDeviceControlModel(host: fixture.root.audio), compact: false)
                .environment(\.colorScheme, .dark))
            let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: column, height: 900),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host; window.orderFrontRegardless()
            host.frame = .init(x: 0, y: 0, width: column, height: 900)
            host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.15)); host.layoutSubtreeIfNeeded()
            var aux: NSView?
            func visit(_ view: NSView) {
                if view.identifier?.rawValue == "inspector.frame.mixer.aux.1" { aux = view }
                view.subviews.forEach(visit)
            }
            visit(host)
            let strip = try XCTUnwrap(aux, "the aux strip exists")
            let scroll = try XCTUnwrap(strip.enclosingScrollView)
            let rect = strip.convert(strip.bounds, to: nil), clip = scroll.contentView.convert(scroll.contentView.bounds, to: nil)
            XCTAssertGreaterThan(rect.width, 0)
            XCTAssertTrue(clip.insetBy(dx: -0.5, dy: -0.5).contains(rect),
                          "\(windowWidth): the aux strip is fully visible without scrolling (strip \(rect), clip \(clip))")
            window.close()
        }
    }

    /// FoF B6: the aux input slot names its bus, counts the sending strips
    /// and lists them in mixer order, a switched-off send marked.
    func testTheAuxInputSlotCountsAndNamesTheSendingStrips() {
        var lead = InstrumentChannel(), pad = InstrumentChannel(), dry = InstrumentChannel()
        lead.name = "Lead"; pad.name = ""
        lead.sends = [ChannelSend(bus: 1)]
        pad.sends = [ChannelSend(bus: 2), ChannelSend(bus: 1)]
        pad.sends[1].bypassed = true
        dry.name = "Dry"
        let channels = [lead, pad, dry]
        XCTAssertEqual(AuxInputDisplay.senders(bus: 1, channels: channels), ["Lead", "Channel 2 (off)"])
        XCTAssertEqual(AuxInputDisplay.senders(bus: 2, channels: channels), ["Channel 2"])
        XCTAssertEqual(AuxInputDisplay.senders(bus: 3, channels: channels), [])
        XCTAssertEqual(AuxInputDisplay.title(bus: 1, senders: 2), "Bus 1 · 2")
        XCTAssertEqual(AuxInputDisplay.title(bus: 3, senders: 0), "Bus 3")
        XCTAssertEqual(AuxInputDisplay.help(bus: 1, senders: 1), "Input: bus 1 · 1 send · click to see which channels send here")
        XCTAssertEqual(AuxInputDisplay.help(bus: 1, senders: 2), "Input: bus 1 · 2 sends · click to see which channels send here")
    }

    /// FoF B4: only a single new aux is followed; a preset that brings several,
    /// a delete or no change leaves the scroll position alone.
    func testOnlyASingleNewAuxIsBroughtIntoView() {
        let a = UUID(), b = UUID(), c = UUID()
        XCTAssertEqual(MixerView.newAux(before: [a], after: [a, b]), b)
        XCTAssertNil(MixerView.newAux(before: [a], after: [a, b, c]))
        XCTAssertNil(MixerView.newAux(before: [a, b], after: [a]))
        XCTAssertNil(MixerView.newAux(before: [a], after: [a]))
    }

    /// FoF B4: in a mixer narrower than its strips, a send that adds an aux
    /// while the mixer is shown scrolls that aux fully into view, and the
    /// horizontal bar is visible.
    func testANewAuxInANarrowMixerScrollsIntoView() throws {
        _ = NSApplication.shared
        InspectorLayoutProbe.enabled = true
        defer { InspectorLayoutProbe.enabled = false }
        let fixture = try MonitorRootFixture(), owner = fixture.root.document
        defer { fixture.root.terminate {} }
        for _ in 0..<3 { try owner.addChannel() }
        let catalog = AudioCatalogModel(document: owner, source: EmptyCatalog())
        let host = NSHostingView(rootView: MixerView(instrument: owner, audioUnits: catalog, host: fixture.root.audio,
            midi: fixture.root.midi, devices: AudioOutputDeviceControlModel(host: fixture.root.audio), compact: false)
            .environment(\.colorScheme, .dark))
        let width = 72.0 * 3
        let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: width, height: 900),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; window.orderFrontRegardless()
        host.frame = .init(x: 0, y: 0, width: width, height: 900)
        func settle() { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.6)); host.layoutSubtreeIfNeeded() }
        settle()
        owner.setSendBus(stripID: owner.document.channels[0].id, sendID: nil, bus: 1)
        settle()
        var aux: NSView?, input: NSView?
        func visit(_ view: NSView) {
            if view.identifier?.rawValue == "inspector.frame.mixer.aux.1" { aux = view }
            if view.identifier?.rawValue == "inspector.frame.mixer.aux.input" { input = view }
            view.subviews.forEach(visit)
        }
        visit(host)
        let strip = try XCTUnwrap(aux, "the aux strip exists")
        XCTAssertNotNil(input, "the aux shows its input slot")
        var scroll = try XCTUnwrap(strip.enclosingScrollView)
        while !scroll.hasHorizontalScroller, let outer = scroll.superview?.enclosingScrollView { scroll = outer }
        XCTAssertTrue(scroll.hasHorizontalScroller, "the mixer shows its horizontal bar")
        let rect = strip.convert(strip.bounds, to: nil), clip = scroll.contentView.convert(scroll.contentView.bounds, to: nil)
        XCTAssertLessThan(clip.width, 72 * 5, "the mixer is narrower than its strips (otherwise this case proves nothing)")
        XCTAssertTrue(clip.insetBy(dx: -0.5, dy: -0.5).contains(rect), "the new aux is fully in view (strip \(rect), clip \(clip))")
        window.close()
    }
}
