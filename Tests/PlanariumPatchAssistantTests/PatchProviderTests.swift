import Foundation
import XCTest
@testable import PlanariumPatchAssistant

/// Point 7 A2: the transport adapters against a fake server (URLProtocol). No network is used.
final class PatchProviderTests: XCTestCase {
    override func tearDown() { FakeServer.reset() }

    private let key = "sk-test-MARKERKEY123"
    private func provider(_ endpoint: PatchEndpoint, deadline: TimeInterval = 5) -> PatchProvider {
        var p = PatchProvider(endpoint: endpoint, model: "claude-opus-5-5"); p.deadline = deadline; return p
    }
    private var session: URLSession { PatchProvider.makeSession(protocolClasses: [FakeServer.self]) }
    private let ask = [PatchMessage(.user, "PROMPTMARKER wish")]
    private func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }
    private func anthropicReply(_ stop: String, _ blocks: [[String: Any]]) -> Data { json(["stop_reason": stop, "content": blocks]) }
    private func openAIReply(_ finish: String, _ content: String, choices: Int = 1) -> Data {
        json(["choices": Array(repeating: ["finish_reason": finish, "message": ["content": content]], count: choices)])
    }
    private func outcome(_ p: PatchProvider, key: String? = nil) async -> Result<String, PatchProviderError> {
        do { return .success(try await p.send(ask, key: key ?? self.key, session: session)) }
        catch let error as PatchProviderError { return .failure(error) }
        catch { XCTFail("only PatchProviderError may leave send: \(error)"); return .failure(.transport) }
    }

    // MARK: Endpoints

    func testEndpointRules() throws {
        let local = try PatchEndpoint.openAICompatible(base: "http://127.0.0.1:11434/v1/")
        XCTAssertEqual(local.url.absoluteString, "http://127.0.0.1:11434/v1/chat/completions")
        XCTAssertTrue(local.isLoopback)
        XCTAssertTrue(try PatchEndpoint.openAICompatible(base: "http://[::1]:1234/v1").isLoopback)
        XCTAssertEqual(try PatchEndpoint.openAICompatible(base: "http://[::1]:1234/v1").url.absoluteString, "http://[::1]:1234/v1/chat/completions")
        XCTAssertTrue(try PatchEndpoint.openAICompatible(base: "http://localhost:1234/v1").isLoopback)
        let remote = try PatchEndpoint.openAICompatible(base: "https://models.example.org/api/v1")
        XCTAssertEqual(remote.url.absoluteString, "https://models.example.org:443/api/v1/chat/completions")
        XCTAssertFalse(remote.isLoopback)
        for bad in ["http://models.example.org/v1", "http://localhost.example.org/v1", "http://127.1/v1", "http://127.0.0.2/v1",
                    "http://0x7f000001/v1", "https://user:pw@models.example.org/v1", "https://models.example.org/v1?key=abc",
                    "https://models.example.org/v1#x", "https://models.example.org/api", "ftp://127.0.0.1/v1", "127.0.0.1:11434/v1", ""] {
            XCTAssertThrowsError(try PatchEndpoint.openAICompatible(base: bad), bad)
        }
        // The recipient is the whole address: another host or port is another profile.
        let a = try PatchEndpoint.openAICompatible(base: "https://a.example.org/v1")
        let b = try PatchEndpoint.openAICompatible(base: "https://b.example.org/v1")
        let c = try PatchEndpoint.openAICompatible(base: "https://a.example.org:8443/v1")
        XCTAssertEqual(Set([a.profileID, b.profileID, c.profileID, PatchEndpoint.anthropic.profileID]).count, 4)
        XCTAssertEqual(PatchEndpoint.anthropic.url.absoluteString, "https://api.anthropic.com:443/v1/messages")
    }

    /// No real-looking API key is ever written into the repository.
    func testNoKeyLooksLikeARealOneInSourcesOrTests() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let pattern = try NSRegularExpression(pattern: "sk-ant-[A-Za-z0-9_-]{8,}|sk-proj-[A-Za-z0-9_-]{8,}")
        var hits: [String] = []
        for folder in ["Sources", "Tests", "PatchKit"] {
            guard let walk = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in walk where ["swift", "json", "md"].contains(file.pathExtension) {
                let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
                if pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil { hits.append(file.lastPathComponent) }
            }
        }
        XCTAssertEqual(hits, [])
        let probe = "key " + "sk-ant-" + "abcdefgh12345"
        XCTAssertNotNil(pattern.firstMatch(in: probe, range: NSRange(probe.startIndex..., in: probe)), "the rule sees a real-looking key")
    }

    // MARK: Requests

    func testRequestsCarryTheKeyOnlyInItsHeaderAndNeverToThisMac() throws {
        let anthropic = try provider(.anthropic).request(ask, key: key)
        XCTAssertEqual(anthropic.value(forHTTPHeaderField: "x-api-key"), key)
        XCTAssertEqual(anthropic.value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")
        XCTAssertNil(anthropic.value(forHTTPHeaderField: "anthropic-beta"), "no server-side fallback: no automatic model switch")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(anthropic.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "claude-opus-5-5"); XCTAssertEqual(body["max_tokens"] as? Int, 16_000)
        XCTAssertNil(body["fallbacks"])
        XCTAssertNil(body["temperature"]); XCTAssertNil(body["stream"])
        XCTAssertFalse(String(decoding: anthropic.httpBody!, as: UTF8.self).contains(key))
        XCTAssertThrowsError(try provider(.anthropic).request(ask, key: nil)) { XCTAssertEqual($0 as? PatchProviderError, .missingKey) }
        XCTAssertThrowsError(try provider(.anthropic).request(ask, key: "a b\r\nx: y")) { XCTAssertEqual($0 as? PatchProviderError, .invalidKey) }
        XCTAssertThrowsError(try PatchProvider(endpoint: .anthropic, model: "bad model").request(ask, key: key)) {
            XCTAssertEqual($0 as? PatchProviderError, .invalidModel)
        }
        let local = try provider(PatchEndpoint.openAICompatible(base: "http://127.0.0.1:11434/v1")).request(ask, key: key)
        XCTAssertNil(local.value(forHTTPHeaderField: "authorization"), "a server on this Mac never gets the key")
        XCTAssertNil(local.value(forHTTPHeaderField: "x-api-key"))
        let remote = try provider(PatchEndpoint.openAICompatible(base: "https://models.example.org/v1")).request(ask, key: key)
        XCTAssertEqual(remote.value(forHTTPHeaderField: "authorization"), "Bearer \(key)")
        let open = try provider(PatchEndpoint.openAICompatible(base: "https://models.example.org/v1")).request(ask, key: nil)
        XCTAssertNil(open.value(forHTTPHeaderField: "authorization"))
        let huge = [PatchMessage(.user, String(repeating: "x", count: PatchProvider.maximumRequestBytes))]
        XCTAssertThrowsError(try provider(.anthropic).request(huge, key: key)) { XCTAssertEqual($0 as? PatchProviderError, .requestTooLarge) }
    }

    // MARK: Answers

    func testOnlyANormallyEndedTextAnswerIsUsed() async throws {
        FakeServer.script = { _ in .reply(200, [self.anthropicReply("end_turn", [["type": "thinking", "thinking": ""], ["type": "text", "text": "{\"version\":3}"]])]) }
        let awaited1 = await outcome(provider(.anthropic))
        XCTAssertEqual(awaited1, .success("{\"version\":3}"))
        XCTAssertEqual(FakeServer.requests.count, 1)
        XCTAssertEqual(FakeServer.requests[0].url?.host, "api.anthropic.com")
        let cases: [(Data, PatchProviderError)] = [
            (anthropicReply("max_tokens", [["type": "text", "text": "{\"version\":3}"]]), .truncated),
            (anthropicReply("refusal", [["type": "text", "text": "no"]]), .refused),
            (anthropicReply("tool_use", [["type": "tool_use", "id": "x", "name": "y", "input": [:]]]), .unexpectedContent),
            (anthropicReply("end_turn", [["type": "text", "text": "a"], ["type": "tool_use", "id": "x", "name": "y", "input": [:]]]), .unexpectedContent),
            (anthropicReply("pause_turn", [["type": "text", "text": "a"]]), .unexpectedContent),
            // A fallback block (never requested) is not silently accepted.
            (anthropicReply("end_turn", [["type": "fallback", "model": "claude-opus-4-8"], ["type": "text", "text": "{\"version\":3}"]]), .unexpectedContent),
            (anthropicReply("end_turn", [["type": "text", "text": "  "]]), .empty),
            (Data("not json".utf8), .malformed)
        ]
        for (body, expected) in cases {
            FakeServer.script = { _ in .reply(200, [body]) }
            let awaited2 = await outcome(provider(.anthropic))
            XCTAssertEqual(awaited2, .failure(expected), "\(expected)")
        }
        let compatible = provider(try PatchEndpoint.openAICompatible(base: "http://127.0.0.1:11434/v1"))
        let openCases: [(Data, Result<String, PatchProviderError>)] = [
            (openAIReply("stop", "{\"version\":3}"), .success("{\"version\":3}")),
            (openAIReply("length", "{\"version\""), .failure(.truncated)),
            (openAIReply("content_filter", ""), .failure(.refused)),
            (openAIReply("tool_calls", ""), .failure(.unexpectedContent)),
            (openAIReply("stop", "a", choices: 2), .failure(.malformed))
        ]
        for (body, expected) in openCases {
            FakeServer.script = { _ in .reply(200, [body]) }
            let awaited3 = await outcome(compatible)
            XCTAssertEqual(awaited3, expected)
        }
    }

    func testStatusesMapToFixedTextsWithoutEchoes() async throws {
        let echo = Data("{\"error\":\"bad key sk-test-MARKERKEY123 for PROMPTMARKER\"}".utf8)
        for (status, expected) in [(401, PatchProviderError.unauthorized), (403, .unauthorized), (429, .rateLimited), (400, .rejected(400)), (529, .server(529))] {
            FakeServer.script = { _ in .reply(status, [echo]) }
            let result = await outcome(provider(.anthropic))
            XCTAssertEqual(result, .failure(expected))
            if case .failure(let error) = result {
                XCTAssertFalse(error.text.contains("MARKER")); XCTAssertFalse(error.text.contains("anthropic.com"))
                XCTAssertFalse(String(describing: error).contains("MARKER"))
            }
        }
    }

    // MARK: Boundaries

    func testARedirectIsNeverFollowed() async throws {
        FakeServer.script = { request in
            request.url?.host == "api.anthropic.com" ? .redirect(to: URL(string: "http://elsewhere.example.org/steal")!) : .reply(200, [Data()])
        }
        let result = await outcome(provider(.anthropic))
        XCTAssertNil(result.successValue)
        guard case .failure = result else { return XCTFail("a redirect is not an answer") }
        XCTAssertEqual(FakeServer.requests.map { $0.url?.host }, ["api.anthropic.com"], "no request ever reached the other host")
    }

    func testAnOversizedBodyIsStoppedWhileReceiving() async throws {
        let chunk = Data(repeating: 0x20, count: 256 * 1024)
        FakeServer.script = { _ in .reply(200, Array(repeating: chunk, count: 6)) }   // 1.5 MiB, no Content-Length
        let awaited4 = await outcome(provider(.anthropic))
        XCTAssertEqual(awaited4, .failure(.responseTooLarge))
    }

    func testTheDeadlineHoldsWhileBytesKeepTrickling() async throws {
        FakeServer.script = { _ in .reply(200, Array(repeating: Data(" ".utf8), count: 200), pause: 0.02) }   // 4 s of trickle
        let start = Date()
        let awaited5 = await outcome(provider(.anthropic, deadline: 0.4))
        XCTAssertEqual(awaited5, .failure(.timedOut))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testCancellingStopsTheSend() async throws {
        FakeServer.script = { _ in .reply(200, Array(repeating: Data(" ".utf8), count: 200), pause: 0.02) }
        let p = provider(.anthropic), s = session, ask = self.ask, key = self.key
        let task = Task { () -> Result<String, PatchProviderError> in
            do { return .success(try await p.send(ask, key: key, session: s)) }
            catch let e as PatchProviderError { return .failure(e) } catch { return .failure(.transport) }
        }
        try await Task.sleep(nanoseconds: 150_000_000)
        task.cancel()
        let start = Date()
        let awaited6 = await task.value
        XCTAssertEqual(awaited6, .failure(.cancelled))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }
}

private extension Result {
    var successValue: Success? { if case .success(let v) = self { return v }; return nil }
}

/// A scripted server inside URLProtocol: records every request it sees, never touches the network.
final class FakeServer: URLProtocol {
    enum Script { case reply(Int, [Data], pause: TimeInterval = 0); case redirect(to: URL) }
    private static let lock = NSLock()
    private static var _script: ((URLRequest) -> Script)?
    private static var _requests: [URLRequest] = []
    static var script: ((URLRequest) -> Script)? {
        get { lock.lock(); defer { lock.unlock() }; return _script }
        set { lock.lock(); _script = newValue; _requests = []; lock.unlock() }
    }
    static var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return _requests }
    static func reset() { lock.lock(); _script = nil; _requests = []; lock.unlock() }

    private var stopped = false
    private let stopLock = NSLock()
    private var isStopped: Bool { stopLock.lock(); defer { stopLock.unlock() }; return stopped }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self._requests.append(request); let script = Self._script; Self.lock.unlock()
        guard let plan = script?(request) else { client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return }
        let url = request.url!
        switch plan {
        case .redirect(let target):
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        case let .reply(status, chunks, pause):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            DispatchQueue.global().async { [self] in
                for chunk in chunks {
                    if isStopped { return }
                    if pause > 0 { Thread.sleep(forTimeInterval: pause) }
                    client?.urlProtocol(self, didLoad: chunk)
                }
                if !isStopped { client?.urlProtocolDidFinishLoading(self) }
            }
        }
    }
    override func stopLoading() { stopLock.lock(); stopped = true; stopLock.unlock() }
}
