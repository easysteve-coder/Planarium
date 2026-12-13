import AppKit
import SwiftUI
import XCTest
import PlanariumDomain
import PlanariumAudio
@testable import PlanariumApplication
import PlanariumKit
import PlanariumMIDI
@testable import Planarium

/// R4c: the pianokeys button of a strip marks it for the audition keyboard;
/// the mixer head names the target; a performance lock only lets it be given back.
@MainActor final class AuditionMixerTests: XCTestCase {
    private func elements(_ value: Any, depth: Int = 0) -> [NSObject] {
        guard depth < 40, let element = value as? NSObject else { return [] }
        let children = (element as? NSAccessibilityProtocol)?.accessibilityChildren()
            ?? (element.responds(to: NSSelectorFromString("accessibilityChildren")) ? element.value(forKey: "accessibilityChildren") as? [Any] : nil)
            ?? element.accessibilityAttributeValue(.children) as? [Any] ?? []
        return [element] + children.flatMap { elements($0, depth: depth + 1) }
    }
    private func label(_ element: NSObject) -> String? {
        (element as? NSAccessibilityProtocol)?.accessibilityLabel()
            ?? (element.responds(to: NSSelectorFromString("accessibilityLabel")) ? element.value(forKey: "accessibilityLabel") as? String : nil)
    }

    private func text(_ element: NSObject) -> String {
        let value = (element as? NSAccessibilityProtocol)?.accessibilityValue() as? String
            ?? (element.responds(to: NSSelectorFromString("accessibilityValue")) ? element.value(forKey: "accessibilityValue") as? String : nil)
        return [label(element), value].compactMap { $0 }.joined(separator: " ")
    }

    func testThePianoKeysButtonMarksAStripAndTheHeadNamesIt() throws {
        NSApplication.shared.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        let fixture = try MonitorRootFixture(), owner = fixture.root.document
        defer { fixture.root.terminate {} }
        try owner.addChannel()
        var named = owner.document.channels[1]; named.name = "Pad"; owner.updateChannel(named)
        let catalog = AudioCatalogModel(document: owner, source: EmptyCatalog())
        let devices = AudioOutputDeviceControlModel(host: fixture.root.audio)
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".agent_handoff/runs/audition-mixer")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for compact in [false, true] {
            owner.setAuditionStrip(nil)
            let width = 72 * (owner.document.channels.count + 1), height = compact ? 560 : 900
            func mount() -> (NSWindow, NSView) {
                let host = NSHostingView(rootView: MixerView(instrument: owner, audioUnits: catalog, host: fixture.root.audio,
                    midi: fixture.root.midi, devices: devices, compact: compact)
                    .environment(\.colorScheme, .dark).preferredColorScheme(.dark))
                host.frame = .init(x: 0, y: 0, width: width, height: height)
                let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: width, height: height),
                    styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = host; window.orderFrontRegardless()
                settle(host)
                return (window, host)
            }
            func settle(_ host: NSView) { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.15)); host.layoutSubtreeIfNeeded() }
            func snap(_ host: NSView, _ name: String) throws {
                settle(host)
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("\(name)-\(compact ? "compact" : "wide").png"))
            }
            let (window, host) = mount()
            try snap(host, "off")
            func head(_ window: NSWindow) -> Bool { elements(window).contains { text($0).contains("Keyboard → Pad") } }
            XCTAssertFalse(head(window), "no target: no head")
            let buttons = elements(window).filter { label($0) == "Audition this channel" }
            XCTAssertEqual(buttons.count, 2, "one button per strip")
            XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("accessibilityPerformPress"), to: try XCTUnwrap(buttons.last), from: nil))
            settle(host)
            XCTAssertEqual(owner.auditionStrip, owner.document.channels[1].id)
            XCTAssertEqual(elements(window).filter { label($0) == "Audition keyboard on this channel" }.count, 1)
            XCTAssertEqual(head(window), !compact, "the head names the target (not in compact)")
            try snap(host, "on")
            window.close()
            // Locked: the marked strip can be given back, no other can be marked.
            owner.canvas.setPerformanceLocked(true)
            let (locked, lockedHost) = mount()
            defer { locked.close() }
            let enabled: (NSObject) -> Bool = { element in
                (element as? NSAccessibilityProtocol)?.isAccessibilityEnabled()
                    ?? (element.responds(to: NSSelectorFromString("isAccessibilityEnabled")) ? element.value(forKey: "accessibilityEnabled") as? Bool : nil)
                    ?? element.accessibilityAttributeValue(.enabled) as? Bool ?? true
            }
            let others = elements(locked).filter { self.label($0) == "Audition this channel" }
            XCTAssertEqual(others.count, 1)
            XCTAssertFalse(others.contains(where: enabled), "locked: no other strip can be marked")
            let giveBack = try XCTUnwrap(elements(locked).first { label($0) == "Audition keyboard on this channel" })
            XCTAssertTrue(enabled(giveBack))
            XCTAssertTrue(NSApp.sendAction(NSSelectorFromString("accessibilityPerformPress"), to: giveBack, from: nil))
            settle(lockedHost)
            XCTAssertNil(owner.auditionStrip)
            owner.canvas.setPerformanceLocked(false)
        }
    }

    func testTheSettingsSectionShowsTheChosenInputAndItsState() throws {
        let store = UserDefaults(suiteName: "test.audition.settings.\(UUID())")!
        var inputs: [MIDITargetDescription] = [.init(id: 5, name: "Keystation 49")]
        let model = AuditionKeyboardInputModel(defaults: store, factory: { _, _, _ in nil }, candidates: { inputs }, send: { _, _ in })
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".agent_handoff/runs/audition-mixer")
        for (name, width) in [("unbound", 520), ("missing", 320)] {
            if name == "missing" { model.bind(.init(id: 5, name: "Keystation 49")); inputs = [] }
            let host = NSHostingView(rootView: AuditionKeyboardSettings(audition: model).padding(12).frame(width: CGFloat(width))
                .preferredColorScheme(.dark).background(StageTheme.workspace))
            host.appearance = NSAppearance(named: .darkAqua)
            host.frame = .init(x: 0, y: 0, width: width, height: 160)
            host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent("settings-\(name)-\(width).png"))
            XCTAssertEqual(model.status, name == "unbound" ? .unbound : .missing)
        }
    }
}
