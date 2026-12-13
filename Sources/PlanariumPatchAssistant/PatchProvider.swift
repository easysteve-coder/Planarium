import Foundation
import PlanariumPresets

/// Where an assistant request goes (point 7 A2). The recipient is the whole
/// normalised address, not the adapter: keys and the user's consent belong
/// to `profileID`, so another server never inherits them.
public struct PatchEndpoint: Sendable, Hashable {
    public enum Kind: String, Sendable { case anthropic, openAICompatible }
    public let kind: Kind
    /// The exact request URL.
    public let url: URL
    /// Lower-case host without brackets, for display.
    public let host: String
    /// `127.0.0.1`, `::1` or exactly `localhost`: this Mac; never gets a key, needs no consent.
    public let isLoopback: Bool
    /// `kind|scheme://host:port/path` — what a key and a consent are stored under.
    public var profileID: String { "\(kind.rawValue)|\(url.absoluteString)" }

    /// Fixed: HTTPS to Anthropic's Messages endpoint, nothing else.
    public static let anthropic = PatchEndpoint(kind: .anthropic, url: URL(string: "https://api.anthropic.com:443/v1/messages")!,
                                                host: "api.anthropic.com", isLoopback: false)

    /// An OpenAI-compatible server. The base address includes `/v1`
    /// (`http://127.0.0.1:11434/v1`); the adapter appends `/chat/completions`.
    /// Plain HTTP only on this Mac; anything else needs HTTPS. No user, password,
    /// query or fragment, no look-alike loopback spellings.
    public static func openAICompatible(base: String) throws -> PatchEndpoint {
        let text = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: text), let rawScheme = parts.scheme?.lowercased(),
              var host = parts.host?.lowercased(), !host.isEmpty else {
            throw PatchKitError("the server address is not a complete address, e.g. http://127.0.0.1:11434/v1")
        }
        guard parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else {
            throw PatchKitError("the server address must not contain a user, password, query or fragment — enter the key in the key field")
        }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        let loopback = ["127.0.0.1", "::1", "localhost"].contains(host)
        switch rawScheme {
        case "https": break
        case "http": guard loopback else { throw PatchKitError("plain http is allowed only on this Mac (127.0.0.1, ::1, localhost); use https for other servers") }
        default: throw PatchKitError("the server address must start with http:// or https://")
        }
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        guard path.hasSuffix("/v1") else {
            throw PatchKitError("the server address ends with /v1, e.g. http://127.0.0.1:11434/v1")
        }
        let port = parts.port ?? (rawScheme == "https" ? 443 : 80)
        guard (1...65535).contains(port) else { throw PatchKitError("the server port is not valid") }
        let hostInURL = host.contains(":") ? "[\(host)]" : host
        guard let url = URL(string: "\(rawScheme)://\(hostInURL):\(port)\(path)/chat/completions") else {
            throw PatchKitError("the server address is not a complete address")
        }
        return PatchEndpoint(kind: .openAICompatible, url: url, host: host, isLoopback: loopback)
    }
}

/// One turn of the small conversation: the frozen request, the model's answers, the kit's repair notes.
public struct PatchMessage: Sendable, Equatable {
    public enum Role: String, Sendable { case user, assistant }
    public let role: Role
    public let text: String
    public init(_ role: Role, _ text: String) { self.role = role; self.text = text }
}

/// Every way a send can end without an answer. Texts are fixed: no body,
/// header, URL, key or prompt of the exchange ever reaches them.
public enum PatchProviderError: Error, Hashable, Sendable {
    case invalidModel, missingKey, invalidKey, requestTooLarge
    case redirected, unauthorized, rateLimited, rejected(Int), server(Int)
    case responseTooLarge, timedOut, cancelled, transport, malformed
    case truncated, refused, unexpectedContent, empty
    case programMissing, unsupportedSystem, notSignedIn, notSubscription, programFailed

    public var text: String {
        switch self {
        case .invalidModel: return "The model name is not valid (letters, digits, . _ : / -, up to 100 characters)."
        case .missingKey: return "No key is stored for this service."
        case .invalidKey: return "The stored key has characters a key cannot have."
        case .requestTooLarge: return "The request is larger than 1 MiB — shorten the wish or the sound descriptions."
        case .redirected: return "The server tried to send the request elsewhere; it was not followed."
        case .unauthorized: return "The service refused the key (HTTP 401/403)."
        case .rateLimited: return "The service is busy or the account limit is reached (HTTP 429). Try again later."
        case .rejected(let status): return "The service rejected the request (HTTP \(status))."
        case .server(let status): return "The service had an error (HTTP \(status))."
        case .responseTooLarge: return "The response was larger than allowed and was stopped."
        case .timedOut: return "No complete answer in time; stopped."
        case .cancelled: return "Sending was cancelled."
        case .transport: return "The service could not be reached."
        case .malformed: return "The service answered in an unexpected format."
        case .truncated: return "The answer was cut off at the length limit; it is not used."
        case .refused: return "The model declined the request."
        case .unexpectedContent: return "The answer contained something other than text; it is not used."
        case .empty: return "The answer was empty."
        case .programMissing: return "The program was not found or could not be started. Install it yourself; Planarium never installs it."
        case .unsupportedSystem: return "Claude Code needs macOS 13 or later; on this Mac use Codex, the API or copy and paste."
        case .notSignedIn: return "The program is not signed in. Sign in once in Terminal, then send again."
        case .notSubscription: return "The program is signed in with an API key or another provider, not a subscription; nothing was sent."
        case .programFailed: return "The program stopped with an error (for example the subscription limit is reached). Try again later."
        }
    }
}

/// The two adapters: Anthropic Messages and the OpenAI-compatible chat
/// subset. Non-streaming, one attempt, bounded in size and time, no
/// redirects, no stored cookies or credentials. The text returned goes
/// through the same strict reading and kit check as a pasted answer.
public struct PatchProvider: Sendable {
    public static let defaultAnthropicModel = "claude-opus-5-5"
    public static let anthropicVersion = "2026-10-21"
    public static let maximumOutputTokens = 16_000
    public static let maximumRequestBytes = 1024 * 1024
    /// The HTTP body including its JSON envelope; the text inside is also held to `PatchAssistant.maximumAnswerBytes`.
    public static let maximumResponseBytes = 1024 * 1024

    public let endpoint: PatchEndpoint
    public let model: String
    /// One attempt's hard deadline, also when bytes keep trickling in.
    public var deadline: TimeInterval = 120

    public init(endpoint: PatchEndpoint, model: String) { self.endpoint = endpoint; self.model = model }

    public static func isValidModel(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 100 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:/-")
        return name.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// The session every send uses: ephemeral, no cache, cookies or credential
    /// store, no waiting for a network, redirects refused.
    public static func makeSession(protocolClasses: [AnyClass]? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 120
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        return URLSession(configuration: configuration, delegate: Guard(), delegateQueue: nil)
    }

    private final class Guard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            // Certificate checks stay the system's; no stored or system credentials answer anything else.
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
                completionHandler(.performDefaultHandling, nil)
            } else {
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        }
    }

    /// The request this adapter would send. The key goes only into its header,
    /// and never to a server on this Mac.
    public func request(_ messages: [PatchMessage], key: String?) throws -> URLRequest {
        guard Self.isValidModel(model) else { throw PatchProviderError.invalidModel }
        let usableKey: String?
        switch endpoint.kind {
        case .anthropic:
            guard let key, !key.isEmpty else { throw PatchProviderError.missingKey }
            usableKey = key
        case .openAICompatible:
            usableKey = endpoint.isLoopback ? nil : (key?.isEmpty == false ? key : nil)
        }
        if let usableKey {
            guard usableKey.count <= 512, usableKey.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }) else {
                throw PatchProviderError.invalidKey
            }
        }
        var body: [String: Any] = [
            "model": model,
            "max_tokens": Self.maximumOutputTokens,
            "messages": messages.map { ["role": $0.role.rawValue, "content": $0.text] }
        ]
        var request = URLRequest(url: endpoint.url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: deadline)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpShouldHandleCookies = false
        switch endpoint.kind {
        case .anthropic:
            request.setValue(usableKey, forHTTPHeaderField: "x-api-key")
            // No server-side fallback: the chosen model answers or a refusal is shown — no automatic model switch.
            request.setValue(Self.anthropicVersion, forHTTPHeaderField: "anthropic-version")
        case .openAICompatible:
            body["stream"] = false
            if let usableKey { request.setValue("Bearer \(usableKey)", forHTTPHeaderField: "authorization") }
        }
        let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        guard data.count <= Self.maximumRequestBytes else { throw PatchProviderError.requestTooLarge }
        request.httpBody = data
        return request
    }

    /// One attempt. Throws only `PatchProviderError`.
    public func send(_ messages: [PatchMessage], key: String?, session: URLSession) async throws -> String {
        let request = try self.request(messages, key: key)
        let limit = UInt64(max(0, deadline) * 1_000_000_000)
        do {
            return try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask { try await self.exchange(request, session: session) }
                group.addTask { try await Task.sleep(nanoseconds: limit); throw PatchProviderError.timedOut }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw PatchProviderError.transport }
                return first
            }
        } catch let error as PatchProviderError {
            if Task.isCancelled { throw PatchProviderError.cancelled }
            throw error
        } catch is CancellationError {
            throw PatchProviderError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw PatchProviderError.cancelled
        } catch {
            throw Task.isCancelled ? PatchProviderError.cancelled : PatchProviderError.transport
        }
    }

    private func exchange(_ request: URLRequest, session: URLSession) async throws -> String {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw PatchProviderError.malformed }
        switch http.statusCode {
        case 200: break
        case 300...399: throw PatchProviderError.redirected
        case 401, 403: throw PatchProviderError.unauthorized
        case 429: throw PatchProviderError.rateLimited
        case 400...499: throw PatchProviderError.rejected(http.statusCode)
        case 500...599: throw PatchProviderError.server(http.statusCode)
        default: throw PatchProviderError.malformed
        }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > Self.maximumResponseBytes { throw PatchProviderError.responseTooLarge }
        }
        let text = try Self.answerText(data, kind: endpoint.kind)
        guard text.utf8.count <= PatchAssistant.maximumAnswerBytes else { throw PatchProviderError.responseTooLarge }
        return text
    }

    /// The answer text, only from a response that ended normally with text alone.
    static func answerText(_ data: Data, kind: PatchEndpoint.Kind) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw PatchProviderError.malformed }
        var parts: [String] = []
        switch kind {
        case .anthropic:
            guard let stop = object["stop_reason"] as? String, let content = object["content"] as? [[String: Any]] else {
                throw PatchProviderError.malformed
            }
            switch stop {
            case "end_turn": break
            case "max_tokens": throw PatchProviderError.truncated
            case "refusal": throw PatchProviderError.refused
            default: throw PatchProviderError.unexpectedContent
            }
            for block in content {
                switch block["type"] as? String {
                case "text":
                    guard let text = block["text"] as? String else { throw PatchProviderError.malformed }
                    parts.append(text)
                case "thinking", "redacted_thinking": continue
                default: throw PatchProviderError.unexpectedContent
                }
            }
        case .openAICompatible:
            guard let choices = object["choices"] as? [[String: Any]], choices.count == 1,
                  let message = choices[0]["message"] as? [String: Any] else { throw PatchProviderError.malformed }
            switch choices[0]["finish_reason"] as? String {
            case "stop": break
            case "length": throw PatchProviderError.truncated
            case "content_filter": throw PatchProviderError.refused
            default: throw PatchProviderError.unexpectedContent
            }
            if let calls = message["tool_calls"] as? [Any], !calls.isEmpty { throw PatchProviderError.unexpectedContent }
            guard let text = message["content"] as? String else { throw PatchProviderError.malformed }
            parts.append(text)
        }
        let text = parts.joined(separator: "\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw PatchProviderError.empty }
        return text
    }
}

/// Where keys live (the app supplies the Keychain). Accounts are endpoint profile IDs.
public protocol PatchSecretStore: Sendable {
    func exists(account: String) throws -> Bool
    func read(account: String) throws -> String?
    func write(_ secret: String, account: String) throws
    func delete(account: String) throws
}

/// A key store refusal; the status is the only detail kept.
public struct PatchSecretError: Error, Equatable, Sendable {
    public let status: Int32
    public init(status: Int32) { self.status = status }
    public var text: String { "The keychain refused the operation (status \(status)). Nothing was stored elsewhere." }
}
