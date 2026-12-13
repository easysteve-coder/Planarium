import AppKit
import Foundation
import SwiftUI
import XCTest
import PlanariumPresets
import PlanariumPatchAssistant
@testable import Planarium

/// Point 7 A4: the assistant panel's model — copy instead of send, a background check whose late
/// result is void after discard, the three-request budget, and loading through the preset library.
@MainActor final class PatchAssistantPanelTests: XCTestCase {
    private var directory: URL!
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private var copied: [String] = []
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("PatchAssistantPanelTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let catalog = directory.appendingPathComponent("sounds/sounds.json")
        _ = try SoundCatalog.importState(catalog: catalog, state: repo.appendingPathComponent("Tests/PlanariumPresetsTests/Fixtures/EaglePatch/surge-default-state.plist"),
                                         alias: "surge.init", role: .instrument, description: "Surge default")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: directory); FakeAssistantServer.reset() }

    private func model(presets: PresetControlModel? = nil,
                       guide: @escaping @Sendable () throws -> PatchAssistant.Guide = { try PatchAssistant.Guide.bundled() },
                       checker: @escaping @Sendable (String, SoundCatalog) -> PatchAssistant.Outcome = { PatchAssistant.check(answer: $0, catalog: $1) },
                       secrets: PatchSecretStore = FakeSecrets(),
                       programSender: @escaping PatchAssistantModel.ProgramSender = { _, _, _ in throw PatchProviderError.programMissing },
                       programChecker: @escaping PatchAssistantModel.ProgramChecker = { _ in .problem("not used") }) -> PatchAssistantModel {
        let defaults = UserDefaults(suiteName: "PatchAssistantPanelTests-\(UUID().uuidString)")!
        return PatchAssistantModel(defaults: defaults, presets: presets, copy: { [unowned self] in self.copied.append($0) }, guide: guide, checker: checker,
                                   secrets: secrets, session: { PatchProvider.makeSession(protocolClasses: [FakeAssistantServer.self]) },
                                   programSender: programSender, programChecker: programChecker)
    }

    private var catalogPath: String { directory.appendingPathComponent("sounds/sounds.json").path }
    /// A model with a copied first request, ready to check answers.
    private func ready(_ m: PatchAssistantModel) async {
        m.catalogPath = catalogPath; m.wish = "x"; m.makeRequest(); await settle(m)
        XCTAssertEqual(m.requestsUsed, 1)
    }
    private let answer = ##"```json{"version":3,"name":"Asked","channels":[{"id":"a","instrument":"surge.init"}],"playArea":{"type":"rectangle","xMinCm":-100,"xMaxCm":100,"yMinCm":0,"yMaxCm":200},"regions":[{"id":"r","shape":{"type":"circle","radiusCm":20},"transform":{"xCm":0,"yCm":80},"note":"C4","channel":"a","color":"#4CAF50"}]}```"##
        .replacingOccurrences(of: "```json", with: "```json\n").replacingOccurrences(of: "}]}```", with: "}]}\n```")
    private func settle(_ model: PatchAssistantModel) async {
        for _ in 0..<600 where model.isBusy { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    func testCopyCheckAndBudget() async throws {
        let m = model()
        m.makeRequest(); await settle(m)
        XCTAssertEqual(m.state, .local(["choose the sound catalog (sounds.json) first"]))
        XCTAssertTrue(copied.isEmpty, "nothing copied without a catalog")
        m.catalogPath = directory.appendingPathComponent("sounds/sounds.json").path
        m.wish = "Ein Ton in der Mitte"
        m.makeRequest(); await settle(m)
        XCTAssertEqual(m.requestsUsed, 1)
        XCTAssertTrue(copied.last?.contains("Ein Ton in der Mitte") == true)
        XCTAssertFalse(copied.last?.contains(directory.path) == true, "no local path in the request")

        m.answer = answer.replacingOccurrences(of: "surge.init", with: "piano")
        m.check(); await settle(m)
        guard case .repair(let problems) = m.state else { return XCTFail("\(m.state)") }
        XCTAssertEqual(problems, ["channel \"a\": sound \"piano\" is not available on this Mac"])
        m.copyRepair(); XCTAssertEqual(m.requestsUsed, 2)
        XCTAssertTrue(copied.last?.contains("Fix exactly these problems") == true)
        m.check(); await settle(m)
        m.copyRepair(); XCTAssertEqual(m.requestsUsed, 3)
        m.check(); await settle(m)
        XCTAssertFalse(m.canRepair, "three requests per wish")
        m.copyRepair(); XCTAssertEqual(m.requestsUsed, 3)
        XCTAssertEqual(copied.count, 3)

        m.answer = answer
        m.check(); await settle(m)
        guard case .proposal(let name, let plan) = m.state else { return XCTFail("\(m.state)") }
        XCTAssertEqual(name, "Asked"); XCTAssertTrue(plan.contains("recipe version 3"))
        // Codex A4 C: the picture is the real circle r 20 cm around (0, 80) — from the build that made the bytes.
        let figure = try XCTUnwrap(m.proposal?.figure)
        let points = figure.regions.flatMap(\.polygons).flatMap { $0 }
        XCTAssertFalse(points.isEmpty)
        XCTAssertEqual(points.map(\.y).min()!, 60, accuracy: 1.5); XCTAssertEqual(points.map(\.y).max()!, 100, accuracy: 1.5)
        XCTAssertEqual(points.map(\.x).min()!, -20, accuracy: 1.5); XCTAssertEqual(points.map(\.x).max()!, 20, accuracy: 1.5)
        XCTAssertFalse(m.canAdopt, "no preset library in this test")
    }

    func testDiscardVoidsALateResult() async throws {
        let m = model()
        m.catalogPath = directory.appendingPathComponent("sounds/sounds.json").path
        m.wish = "x"; m.makeRequest(); await settle(m)
        m.answer = answer
        m.check()
        m.discard()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(m.state, .idle, "the check that was running when discarded leaves no proposal behind")
        XCTAssertFalse(m.canAdopt)
    }

    func testAdoptLoadsThroughThePresetLibrary() async throws {
        let fixture = try MonitorRootFixture()
        let store = PresetFileStore(directory: directory.appendingPathComponent("library"))
        let presets = PresetControlModel(store: store, documentOwner: fixture.root.document)
        let m = model(presets: presets)
        await ready(m)
        m.answer = answer
        m.check(); await settle(m)
        XCTAssertTrue(m.canAdopt)
        m.adopt()
        XCTAssertEqual(presets.lastLoadedName, "Asked")
        XCTAssertEqual(try store.list(), ["Asked"])
        XCTAssertFalse(m.canAdopt, "a proposal is taken once")
    }

    /// One picture per visibly different state, wide and narrow (`.agent_handoff/runs/patch-assistant/`).
    func testPicturesOfEveryState() async throws {
        let out = repo.appendingPathComponent(".agent_handoff/runs/patch-assistant")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let m = model()
        func shoot(_ name: String) throws {
            for (width, height) in [(560, 900), (360, 1000)] {
                let host = NSHostingView(rootView: PatchAssistantSettingsView(model: m).preferredColorScheme(.dark).background(StageTheme.workspace))
                host.appearance = NSAppearance(named: .darkAqua); host.wantsLayer = true
                host.frame = .init(x: 0, y: 0, width: width, height: height)
                host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.15)); host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("\(name)-\(width).png"))
            }
        }
        try shoot("empty")
        m.catalogPath = directory.appendingPathComponent("sounds/sounds.json").path
        m.wish = "Ein warmer Akkord in der Mitte, gehalten"
        m.makeRequest(); await settle(m); try shoot("request-copied")
        m.answer = answer.replacingOccurrences(of: "surge.init", with: "piano")
        m.check(); await settle(m); try shoot("repair")
        m.answer = answer
        m.check(); await settle(m); try shoot("proposal")
        m.catalogPath = directory.appendingPathComponent("missing/sounds.json").path
        m.check(); try shoot("local")
        m.catalogPath = catalogPath
        m.route = .anthropic; try shoot("route-anthropic")
        m.route = .compatible; m.compatibleBase = "http://127.0.0.1:11434/v1"; m.compatibleModel = "qwen2.5:14b"; try shoot("route-local")
        m.compatibleBase = "https://models.example.org/v1"; m.send(); try shoot("consent")
    }

    // MARK: Codex A4 A — inputs end what was checked for them

    func testChangedInputsVoidTheProposal() async throws {
        let m = model()
        await ready(m)
        m.answer = answer; m.check(); await settle(m)
        XCTAssertNotNil(m.proposal)
        m.answer += " "
        XCTAssertNil(m.proposal, "another answer is not the checked one"); XCTAssertEqual(m.state, .idle)
        m.check(); await settle(m); XCTAssertNotNil(m.proposal)
        m.wish = "something else"
        XCTAssertNil(m.proposal); XCTAssertEqual(m.requestsUsed, 0, "a new wish is a new session")
        m.check(); XCTAssertEqual(m.state, .note("Create the request first."))
        m.makeRequest(); await settle(m); m.check(); await settle(m); XCTAssertNotNil(m.proposal)
        m.catalogPath = directory.appendingPathComponent("other/sounds.json").path
        XCTAssertNil(m.proposal); XCTAssertEqual(m.requestsUsed, 0, "other sounds are a new session")
    }

    func testARunningCheckIsVoidAfterAnInputChange() async throws {
        let m = model(checker: { text, catalog in Thread.sleep(forTimeInterval: 0.3); return PatchAssistant.check(answer: text, catalog: catalog) })
        await ready(m)
        m.answer = answer; m.check()
        XCTAssertEqual(m.state, .checking)
        m.answer = answer + "\n"
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertNil(m.proposal); XCTAssertEqual(m.state, .idle)
    }

    func testAnOlderCheckCannotOverwriteANewerLocalProblem() async throws {
        let m = model(checker: { text, catalog in Thread.sleep(forTimeInterval: 0.3); return PatchAssistant.check(answer: text, catalog: catalog) })
        await ready(m)
        m.answer = answer; m.check()
        try FileManager.default.removeItem(at: URL(fileURLWithPath: catalogPath))
        m.check(); await settle(m)
        guard case .local = m.state else { return XCTFail("\(m.state)") }
        try await Task.sleep(nanoseconds: 400_000_000)
        guard case .local = m.state else { return XCTFail("the older check overwrote the newer result: \(m.state)") }
        XCTAssertNil(m.proposal)
    }

    // MARK: Codex A4 D — work off the main actor, one at a time

    func testRequestWorkLeavesTheMainActorFree() async throws {
        let m = model(guide: { Thread.sleep(forTimeInterval: 0.3); return try PatchAssistant.Guide.bundled() })
        m.catalogPath = catalogPath; m.wish = "x"
        let start = Date()
        m.makeRequest()
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.1, "reading the sounds and the guide does not block the interface")
        XCTAssertEqual(m.state, .preparing)
        m.wish = "y"
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertTrue(copied.isEmpty, "a request for the old wish is never copied")
        XCTAssertEqual(m.requestsUsed, 0)
    }

    func testRepeatedChecksNeverBuildInParallel() async throws {
        let meter = Concurrency()
        let m = model(checker: { text, catalog in meter.enter(); defer { meter.leave() }; Thread.sleep(forTimeInterval: 0.1); return PatchAssistant.check(answer: text, catalog: catalog) })
        await ready(m)
        m.answer = answer
        // A check that is really running when the next one starts …
        m.check(); try await Task.sleep(nanoseconds: 30_000_000)
        m.answer = answer + " "; m.check()
        // … and a burst that is stale before it ever starts.
        for _ in 0..<5 { m.discard(); m.answer = answer; m.check() }
        await settle(m)
        XCTAssertNotNil(m.proposal)
        XCTAssertEqual(meter.maximum, 1, "one kit build at a time")
        XCTAssertLessThan(meter.calls, 7, "stale queued checks are skipped, not built")
    }

    // MARK: A2/A3 — sending (fake server only, no network)

    // MARK: Subscription programs (A5) — the program itself is replaced by a closure

    func testSubscriptionProgramAsksConsentOnceThenSendsWithoutAKey() async throws {
        let calls = ProgramCalls(), recipe = answer
        let secrets = FakeSecrets()
        let m = model(secrets: secrets, programSender: { kind, model, messages in calls.add(kind, model, messages.count); return recipe },
                      programChecker: { _ in .ready("ready") })
        m.catalogPath = catalogPath; m.wish = "Ein Ton"
        m.route = .claudeCode
        for _ in 0..<100 where m.programStatus == .checking { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(m.programStatus, .ready("ready"))
        m.send()
        XCTAssertEqual(m.state, .consent(host: "Anthropic through Claude Code (your subscription)"))
        XCTAssertTrue(calls.all.isEmpty, "nothing is sent before the consent")
        m.agree(); await settle(m)
        XCTAssertEqual(calls.all.map(\.kind), [.claudeCode])
        XCTAssertEqual(calls.all.first?.model, "", "empty model = the program's default")
        XCTAssertEqual(m.requestsUsed, 1)
        XCTAssertNotNil(m.proposal)
        XCTAssertEqual(secrets.reads, 0, "a subscription route never reads a key")
        // The consent holds for this program only.
        m.route = .codex
        m.send()
        XCTAssertEqual(m.state, .consent(host: "OpenAI through Codex (your subscription)"))
        m.route = .claudeCode
        m.send(); await settle(m)
        XCTAssertEqual(calls.all.count, 2, "Claude Code is not asked again")
    }

    func testLocalProgramRefusalsGiveTheRequestBackButAFailedRunCounts() async throws {
        let failures = ProgramCalls()
        let m = model(programSender: { _, _, _ in
            let error: PatchProviderError = failures.all.isEmpty ? .notSubscription : .programFailed
            failures.add(.codex, "", 1)
            throw error
        })
        m.catalogPath = catalogPath; m.wish = "Ein Ton"
        m.route = .codex
        m.send(); m.agree(); await settle(m)
        XCTAssertEqual(m.state, .local([PatchProviderError.notSubscription.text]))
        XCTAssertEqual(m.requestsUsed, 0, "refused before anything left this Mac")
        m.send(); await settle(m)
        XCTAssertEqual(m.state, .local([PatchProviderError.programFailed.text]))
        XCTAssertEqual(m.requestsUsed, 1, "a run that reached the program counts")
    }

    func testAStatusFromAnEarlierRouteIsIgnored() async throws {
        let m = model(programChecker: { kind in
            if kind == .claudeCode { try? await Task.sleep(nanoseconds: 300_000_000) }
            return .ready(kind.rawValue)
        })
        m.route = .claudeCode
        m.route = .codex
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(m.programStatus, .ready("codex"))
        m.route = .copy
        XCTAssertNil(m.programStatus)
    }

    private var recipeJSON: String { answer.components(separatedBy: "```")[1].replacingOccurrences(of: "json\n", with: "") }
    private func reply(_ content: String) -> Data {
        try! JSONSerialization.data(withJSONObject: ["choices": [["finish_reason": "stop", "message": ["content": content]]]])
    }
    private func networked(_ base: String, secrets: FakeSecrets = FakeSecrets()) -> PatchAssistantModel {
        let m = model(secrets: secrets)
        m.catalogPath = catalogPath; m.wish = "Ein Ton"
        m.route = .compatible; m.compatibleBase = base; m.compatibleModel = "test-model"
        return m
    }

    func testARemoteServerAsksOnceAndGetsNothingBefore() async throws {
        FakeAssistantServer.script = { _ in .reply(200, [self.reply(self.recipeJSON)]) }
        let m = networked("https://models.example.org/v1")
        m.send()
        XCTAssertEqual(m.state, .consent(host: "models.example.org"))
        XCTAssertTrue(FakeAssistantServer.requests.isEmpty, "nothing leaves before the consent")
        XCTAssertEqual(m.requestsUsed, 0)
        m.agree(); await settle(m)
        XCTAssertNotNil(m.proposal, "\(m.state)")
        XCTAssertEqual(m.requestsUsed, 1)
        XCTAssertEqual(FakeAssistantServer.requests.count, 1)
        // Same address again: no question. Another address: asked again.
        m.wish = "Zwei Töne"; m.send(); await settle(m)
        XCTAssertNotNil(m.proposal)
        m.compatibleBase = "https://other.example.org/v1"
        m.send()
        XCTAssertEqual(m.state, .consent(host: "other.example.org"))
    }

    func testAKeyBelongsToExactlyOneAddress() async throws {
        FakeAssistantServer.script = { _ in .reply(200, [self.reply(self.recipeJSON)]) }
        let secrets = FakeSecrets()
        let m = networked("https://a.example.org/v1", secrets: secrets)
        m.keyDraft = "sk-A-MARKER"; m.saveKey()
        XCTAssertTrue(m.keyStored); XCTAssertEqual(m.keyDraft, "", "the typed key does not stay in the field")
        m.compatibleBase = "https://b.example.org/v1"
        XCTAssertFalse(m.keyStored, "address B has no key")
        m.send(); m.agree(); await settle(m)
        XCTAssertNil(FakeAssistantServer.requests.last?.value(forHTTPHeaderField: "authorization"), "A's key never goes to B")
        m.compatibleBase = "https://a.example.org/v1"; m.wish = "x"
        m.send(); m.agree(); await settle(m)
        XCTAssertEqual(FakeAssistantServer.requests.last?.value(forHTTPHeaderField: "authorization"), "Bearer sk-A-MARKER")
        m.compatibleBase = "http://127.0.0.1:11434/v1"
        XCTAssertFalse(m.takesKey)
    }

    func testThreeDispatchesAtMostAndRepairsFollowTheConversation() async throws {
        let refused = recipeJSON.replacingOccurrences(of: "surge.init", with: "piano")
        FakeAssistantServer.script = { _ in .reply(200, [self.reply(refused)]) }
        let m = networked("http://127.0.0.1:11434/v1")
        m.send(); m.send(); await settle(m)
        XCTAssertEqual(m.requestsUsed, 1, "a second click while busy sends nothing")
        guard case .repair = m.state else { return XCTFail("\(m.state)") }
        m.sendRepair(); m.sendRepair(); await settle(m)
        XCTAssertEqual(m.requestsUsed, 2)
        m.sendRepair(); await settle(m)
        XCTAssertEqual(m.requestsUsed, 3)
        m.sendRepair(); await settle(m)
        XCTAssertEqual(FakeAssistantServer.requests.count, 3, "never more than three requests per wish")
        XCTAssertFalse(m.canRepair)
        // The third request carries the frozen request, both answers and both repair notes.
        let body = try XCTUnwrap(FakeAssistantServer.bodies.last)
        let messages = try XCTUnwrap((JSONSerialization.jsonObject(with: body) as? [String: Any])?["messages"] as? [[String: String]])
        XCTAssertEqual(messages.map { $0["role"]! }, ["user", "assistant", "user", "assistant", "user"])
        XCTAssertTrue(messages[2]["content"]!.contains("piano"))
    }

    func testFailuresCountOnlyWhenDispatched() async throws {
        FakeAssistantServer.script = { _ in .reply(500, [Data("{\"error\":\"sk-MARKER\"}".utf8)]) }
        let m = networked("http://127.0.0.1:11434/v1")
        m.send(); await settle(m)
        XCTAssertEqual(m.requestsUsed, 1, "a dispatched request counts even when it fails")
        guard case .local(let lines) = m.state else { return XCTFail("\(m.state)") }
        XCTAssertFalse(lines.joined().contains("MARKER"), "no server body is shown")
        // Anthropic without a stored key: refused before any HTTP start, nothing counted.
        FakeAssistantServer.reset()
        m.route = .anthropic; m.wish = "y"
        m.send(); m.agree(); await settle(m)
        XCTAssertEqual(m.requestsUsed, 0)
        XCTAssertTrue(FakeAssistantServer.requests.isEmpty)
        // A local catalog problem sends nothing either.
        m.route = .compatible; m.catalogPath = directory.appendingPathComponent("missing/sounds.json").path
        m.send(); await settle(m)
        XCTAssertTrue(FakeAssistantServer.requests.isEmpty)
    }

    func testCancelAndServiceChangeVoidARunningSend() async throws {
        FakeAssistantServer.script = { _ in .reply(200, [self.reply(self.recipeJSON)], delay: 0.4) }
        let m = networked("http://127.0.0.1:11434/v1")
        m.send()
        for _ in 0..<100 where m.state != .sending { try await Task.sleep(nanoseconds: 5_000_000) }
        m.cancelSending()
        XCTAssertEqual(m.requestsUsed, 1, "a dispatched request counts")
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertNil(m.proposal); guard case .note = m.state else { return XCTFail("\(m.state)") }
        m.wish = "z"; m.send()
        for _ in 0..<100 where m.state != .sending { try await Task.sleep(nanoseconds: 5_000_000) }
        m.compatibleBase = "http://[::1]:11434/v1"
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertNil(m.proposal, "an answer from the old address is void")
        XCTAssertEqual(m.requestsUsed, 0)
    }

    // MARK: Codex A2/A3 review

    /// A: the main send never resets the budget within a session.
    func testTheMainSendKeepsCountingWithinASession() async throws {
        FakeAssistantServer.script = { _ in .reply(500, [Data()]) }
        let m = networked("http://127.0.0.1:11434/v1")
        for _ in 0..<4 { m.send(); await settle(m) }
        XCTAssertEqual(m.requestsUsed, 3)
        XCTAssertEqual(FakeAssistantServer.requests.count, 3, "no fourth request via the main button")
        m.cancelSending()
        m.send(); await settle(m)
        XCTAssertEqual(FakeAssistantServer.requests.count, 3)
        // A new wish is a new session and may send again.
        m.wish = "neu"; m.send(); await settle(m)
        XCTAssertEqual(FakeAssistantServer.requests.count, 4); XCTAssertEqual(m.requestsUsed, 1)
        // Copy mode: copying the same request again is no new request and no reset.
        let c = model(); c.catalogPath = catalogPath; c.wish = "x"
        c.makeRequest(); await settle(c); c.makeRequest(); await settle(c)
        XCTAssertEqual(c.requestsUsed, 1); XCTAssertEqual(copied.count, 2); XCTAssertEqual(copied[0], copied[1])
    }

    /// B: a typed but unsaved key never moves to another recipient.
    func testAnUnsavedKeyStaysWithItsAddress() async throws {
        FakeAssistantServer.script = { _ in .reply(200, [self.reply(self.recipeJSON)]) }
        let secrets = FakeSecrets()
        let m = networked("https://a.example.org/v1", secrets: secrets)
        m.keyDraft = "sk-A-DRAFTMARKER"
        m.compatibleBase = "https://b.example.org/v1"
        XCTAssertEqual(m.keyDraft, "", "the field is cleared when the recipient changes")
        m.saveKey()
        XCTAssertFalse(m.keyStored)
        m.send(); m.agree(); await settle(m)
        XCTAssertNil(FakeAssistantServer.requests.last?.value(forHTTPHeaderField: "authorization"))
        m.keyDraft = "sk-B-DRAFT"; m.route = .copy; m.route = .compatible
        XCTAssertEqual(m.keyDraft, "")
    }

    /// D: an answer edited while sending is never overwritten by the late result.
    func testEditingTheAnswerWhileSendingStopsIt() async throws {
        FakeAssistantServer.script = { _ in .reply(200, [self.reply(self.recipeJSON)], delay: 0.4) }
        let m = networked("http://127.0.0.1:11434/v1")
        m.send()
        for _ in 0..<100 where m.state != .sending { try await Task.sleep(nanoseconds: 5_000_000) }
        m.answer = "my own answer"
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(m.answer, "my own answer")
        XCTAssertNil(m.proposal)
        XCTAssertEqual(m.requestsUsed, 1, "the dispatched request still counts")
    }

    /// The keychain being unreachable is shown as such, not as "no key".
    func testAnUnreachableKeychainIsNamed() {
        let m = model(secrets: BrokenSecrets())
        m.route = .anthropic
        XCTAssertFalse(m.keyStored)
        XCTAssertEqual(m.keyProblem, PatchSecretError(status: -25308).text)
    }
}

final class BrokenSecrets: PatchSecretStore, @unchecked Sendable {
    func exists(account: String) throws -> Bool { throw PatchSecretError(status: -25308) }
    func read(account: String) throws -> String? { throw PatchSecretError(status: -25308) }
    func write(_ secret: String, account: String) throws { throw PatchSecretError(status: -25308) }
    func delete(account: String) throws { throw PatchSecretError(status: -25308) }
}

final class FakeSecrets: PatchSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: String] = [:]
    private var readCount = 0
    var reads: Int { lock.lock(); defer { lock.unlock() }; return readCount }
    func exists(account: String) throws -> Bool { lock.lock(); defer { lock.unlock() }; return items[account] != nil }
    func read(account: String) throws -> String? { lock.lock(); defer { lock.unlock() }; readCount += 1; return items[account] }
    func write(_ secret: String, account: String) throws { lock.lock(); items[account] = secret; lock.unlock() }
    func delete(account: String) throws { lock.lock(); items[account] = nil; lock.unlock() }
}

/// A scripted server inside URLProtocol: records requests and bodies, never touches the network.
final class FakeAssistantServer: URLProtocol {
    enum Script { case reply(Int, [Data], delay: TimeInterval = 0) }
    private static let lock = NSLock()
    private static var _script: ((URLRequest) -> Script)?
    private static var _requests: [URLRequest] = []
    private static var _bodies: [Data] = []
    static var script: ((URLRequest) -> Script)? {
        get { lock.lock(); defer { lock.unlock() }; return _script }
        set { lock.lock(); _script = newValue; lock.unlock() }
    }
    static var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return _requests }
    static var bodies: [Data] { lock.lock(); defer { lock.unlock() }; return _bodies }
    static func reset() { lock.lock(); _requests = []; _bodies = []; lock.unlock() }
    private var stopped = false
    private let stopLock = NSLock()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open(); var buffer = [UInt8](repeating: 0, count: 65536)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; body.append(buffer, count: n) }
            stream.close()
        } else if let data = request.httpBody { body = data }
        Self.lock.lock(); Self._requests.append(request); Self._bodies.append(body); let script = Self._script; Self.lock.unlock()
        guard case let .reply(status, chunks, delay)? = script?(request) else { client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return }
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
            stopLock.lock(); let isStopped = stopped; stopLock.unlock()
            guard !isStopped else { return }
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks { client?.urlProtocol(self, didLoad: chunk) }
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() { stopLock.lock(); stopped = true; stopLock.unlock() }
}

private final class Concurrency: @unchecked Sendable {
    private let lock = NSLock()
    private var running = 0
    private(set) var maximum = 0, calls = 0
    func enter() { lock.lock(); running += 1; calls += 1; maximum = max(maximum, running); lock.unlock() }
    func leave() { lock.lock(); running -= 1; lock.unlock() }
}

private final class ProgramCalls: @unchecked Sendable {
    struct Call { let kind: PatchCLIAdapter.Kind; let model: String; let messages: Int }
    private let lock = NSLock()
    private var calls: [Call] = []
    var all: [Call] { lock.lock(); defer { lock.unlock() }; return calls }
    func add(_ kind: PatchCLIAdapter.Kind, _ model: String, _ messages: Int) { lock.lock(); calls.append(Call(kind: kind, model: model, messages: messages)); lock.unlock() }
}
