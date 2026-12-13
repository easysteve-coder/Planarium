import Foundation

/// Sends the assistant's request through the user's own, unmodified Claude
/// Code or Codex program, signed in with the user's subscription. Planarium
/// never reads, copies or brokers a login: it starts the program in an empty
/// temporary folder with a rebuilt minimal environment (no API-key, gateway
/// or provider variables), every tool and customisation switched off, and
/// accepts the run only after the program's own status reports a
/// subscription login. Anything else — API key, other provider, unknown
/// status — is refused before sending; there is no paid fallback.
public struct PatchCLIAdapter: Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case claudeCode, codex
        public var title: String { self == .claudeCode ? "Claude Code" : "Codex" }
        public var provider: String { self == .claudeCode ? "Anthropic" : "OpenAI" }
        var programName: String { self == .claudeCode ? "claude" : "codex" }
        public var signInHint: String { self == .claudeCode ? "run `claude` once in Terminal and sign in with your Claude account" : "run `codex login` once in Terminal and choose “Sign in with ChatGPT”" }
    }

    /// What the program's own status says, decided before anything is sent.
    public enum Login: Equatable, Sendable { case subscription, notSignedIn, notSubscription }

    public static let systemText = "You write recipes for the Planarium patch kit. Follow the instructions in the message exactly and answer with text only. You have no tools and no files."
    static let maximumPromptBytes = 1024 * 1024
    static let maximumAnswerBytes = 256 * 1024
    /// Tool and extension features switched off for `codex exec`; an unknown
    /// name makes Codex stop, so a renamed feature is never silently kept on.
    static let codexDisabledFeatures = ["shell_tool", "unified_exec", "unified_exec_tty", "apps", "browser_use",
                                        "browser_use_external", "in_app_browser", "image_generation", "hooks", "plugins",
                                        "remote_plugin", "view_image", "sleep_tool", "tool_suggest", "skill_search", "shell_snapshot"]

    /// Pinned in both the status check and the run, so the login that is
    /// checked is the login that is used, whatever the user's config chooses.
    static let codexAuthStore = ["-c", "cli_auth_credentials_store=\"auto\""]

    public let kind: Kind
    public let executable: URL
    /// Empty = the program's default model.
    public let model: String
    public var deadline: TimeInterval = 180
    let home: String

    public init(kind: Kind, executable: URL, model: String, home: String = NSHomeDirectory()) {
        self.kind = kind; self.executable = executable; self.model = model; self.home = home
    }

    // MARK: Finding the program

    /// Claude Code needs macOS 13 or later; Codex runs from macOS 12.
    public static func isSupported(_ kind: Kind, on version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Bool {
        kind == .codex || version.majorVersion >= 13
    }

    static func candidates(_ kind: Kind, home: String) -> [String] {
        let name = kind.programName
        var list = ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)", "\(home)/.local/bin/\(name)"]
        if kind == .claudeCode { list.append("\(home)/.claude/local/claude") }
        return list
    }

    /// The first installed program, symlinks resolved, that is an executable
    /// regular file. Nothing is ever installed.
    public static func locate(_ kind: Kind, home: String = NSHomeDirectory()) -> URL? {
        for path in candidates(kind, home: home) {
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            var info = stat()
            guard stat(resolved.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, access(resolved.path, X_OK) == 0 else { continue }
            return resolved
        }
        return nil
    }

    // MARK: Process contract

    /// A rebuilt environment: only what the program needs to find its own
    /// login and its runtime. Nothing is inherited from the app.
    static func environment(home: String, executable: URL) -> [String: String] {
        let user = NSUserName()
        let path = ([executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"])
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ":")
        return ["HOME": home, "USER": user, "LOGNAME": user, "LANG": "en_US.UTF-8", "TMPDIR": NSTemporaryDirectory(), "PATH": path]
    }

    func statusArguments() -> [String] {
        kind == .claudeCode ? ["auth", "status", "--json"] : ["login", "status"] + Self.codexAuthStore
    }

    func sendArguments(directory: String, answerFile: String) -> [String] {
        switch kind {
        case .claudeCode:
            var args = ["-p", "--safe-mode", "--output-format", "json", "--tools", "", "--strict-mcp-config",
                        "--disable-slash-commands", "--no-session-persistence", "--system-prompt", Self.systemText]
            if !model.isEmpty { args += ["--model", model] }
            return args
        case .codex:
            var args = ["exec"] + Self.codexAuthStore
            for feature in Self.codexDisabledFeatures { args += ["--disable", feature] }
            args += ["-c", "web_search=\"disabled\"", "-c", "project_doc_max_bytes=0", "-c", "model_reasoning_effort=\"medium\"",
                     "--ignore-user-config", "--ignore-rules", "--sandbox", "read-only", "--skip-git-repo-check", "--ephemeral",
                     "--color", "never", "-C", directory, "--output-last-message", answerFile]
            if !model.isEmpty { args += ["-m", model] }
            return args
        }
    }

    /// Only an exactly recognised subscription login is accepted. Exit 0 alone
    /// means "signed in somehow", which may be an API key.
    static func login(_ kind: Kind, status: Int32, stdout: Data, stderr: Data) -> Login {
        switch kind {
        case .claudeCode:
            guard let object = try? JSONSerialization.jsonObject(with: stdout) as? [String: Any] else { return status == 0 ? .notSubscription : .notSignedIn }
            guard object["loggedIn"] as? Bool == true else { return .notSignedIn }
            // A failed status run proves nothing, however good its output looks.
            guard status == 0 else { return .notSubscription }
            guard object["authMethod"] as? String == "claude.ai", object["apiProvider"] as? String == "firstParty",
                  let plan = object["subscriptionType"] as? String, !plan.isEmpty else { return .notSubscription }
            return .subscription
        case .codex:
            let lines = (String(data: stderr, encoding: .utf8) ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            if status == 0, lines.contains("Logged in using ChatGPT") { return .subscription }
            return lines.contains { $0.hasPrefix("Logged in") } ? .notSubscription : .notSignedIn
        }
    }

    /// The conversation as one prompt: a single request goes as it is; later
    /// turns quote the earlier ones between fixed markers.
    static func prompt(_ messages: [PatchMessage]) -> String {
        guard messages.count > 1 else { return messages.first?.text ?? "" }
        var text = "This is a continuing conversation, quoted between markers. Answer only the LAST user message now. The earlier messages are context: the first one holds the rules and the guide that still apply, and your earlier answers are what the last message refers to.\n"
        for message in messages {
            text += "\n<<<\(message.role == .user ? "USER" : "ASSISTANT")>>>\n\(message.text)\n<<<END>>>\n"
        }
        return text
    }

    static func claudeAnswer(_ data: Data) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["type"] as? String == "result" else {
            throw PatchProviderError.malformed
        }
        guard object["is_error"] as? Bool == false, object["subtype"] as? String == "success" else { throw PatchProviderError.programFailed }
        if let stop = object["stop_reason"] as? String {
            if stop == "max_tokens" { throw PatchProviderError.truncated }
            if stop == "refusal" { throw PatchProviderError.refused }
        }
        guard let text = object["result"] as? String else { throw PatchProviderError.malformed }
        return try checkedAnswer(text)
    }

    static func checkedAnswer(_ text: String) throws -> String {
        guard text.utf8.count <= maximumAnswerBytes else { throw PatchProviderError.responseTooLarge }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw PatchProviderError.empty }
        return text
    }

    static func codexAnswer(file: URL) throws -> String {
        var info = stat()
        guard lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw PatchProviderError.empty }
        guard info.st_size <= off_t(maximumAnswerBytes) else { throw PatchProviderError.responseTooLarge }
        guard let data = FileManager.default.contents(atPath: file.path), data.count <= maximumAnswerBytes,
              let text = String(data: data, encoding: .utf8) else { throw PatchProviderError.malformed }
        return try checkedAnswer(text)
    }

    // MARK: Running

    private func preflight() throws {
        guard Self.isSupported(kind) else { throw PatchProviderError.unsupportedSystem }
        var info = stat()
        guard stat(executable.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, access(executable.path, X_OK) == 0 else {
            throw PatchProviderError.programMissing
        }
    }

    /// Runs `body` in a fresh private folder that is removed afterwards.
    private func inFreshFolder<T>(_ body: (URL) async throws -> T) async throws -> T {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory.appendingPathComponent("planarium-assistant-\(UUID().uuidString)", isDirectory: true)
        do { try fileManager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
        catch { throw PatchProviderError.programFailed }
        defer { try? fileManager.removeItem(at: directory) }
        return try await Self.mapped { try await body(directory) }
    }

    private static func mapped<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() }
        catch let error as PatchProviderError { throw error }
        catch let failure as PatchChildProcess.Failure {
            switch failure {
            case .launch: throw PatchProviderError.programMissing
            case .timedOut: throw PatchProviderError.timedOut
            case .cancelled: throw PatchProviderError.cancelled
            case .stdoutTooLarge: throw PatchProviderError.responseTooLarge
            }
        } catch { throw PatchProviderError.cancelled }
    }

    private func login(in directory: URL, until end: TimeInterval) async throws -> Login {
        let status = try await PatchChildProcess(executable: executable.path, arguments: statusArguments(),
                                                 environment: Self.environment(home: home, executable: executable),
                                                 directory: directory.path, stdoutLimit: 64 * 1024, stderrLimit: 64 * 1024)
            .run(until: min(end, PatchChildProcess.now() + 20))
        return Self.login(kind, status: status.status, stdout: status.stdout, stderr: status.stderr)
    }

    /// The program's own login status, without sending anything to a model.
    public func checkLogin() async throws -> Login {
        try preflight()
        return try await inFreshFolder { try await login(in: $0, until: PatchChildProcess.now() + 20) }
    }

    /// Checks the login (part of the same deadline), then sends once. Throws
    /// only `PatchProviderError`; the local refusals `programMissing`,
    /// `unsupportedSystem`, `notSignedIn`, `notSubscription`, `invalidModel`
    /// and `requestTooLarge` happen before anything leaves this Mac.
    public func send(_ messages: [PatchMessage]) async throws -> String {
        try preflight()
        guard model.isEmpty || PatchProvider.isValidModel(model) else { throw PatchProviderError.invalidModel }
        let prompt = Data(Self.prompt(messages).utf8)
        guard prompt.count <= Self.maximumPromptBytes else { throw PatchProviderError.requestTooLarge }
        // One monotonic deadline for the login check and the run together.
        let end = PatchChildProcess.now() + deadline
        return try await inFreshFolder { directory in
            switch try await login(in: directory, until: end) {
            case .subscription: break
            case .notSignedIn: throw PatchProviderError.notSignedIn
            case .notSubscription: throw PatchProviderError.notSubscription
            }
            try Task.checkCancellation()
            let answerFile = directory.appendingPathComponent("answer.txt")
            var run = PatchChildProcess(executable: executable.path, arguments: sendArguments(directory: directory.path, answerFile: answerFile.path),
                                        environment: Self.environment(home: home, executable: executable), directory: directory.path)
            run.input = prompt
            let output = try await run.run(until: end)
            guard output.status == 0 else { throw PatchProviderError.programFailed }
            return kind == .claudeCode ? try Self.claudeAnswer(output.stdout) : try Self.codexAnswer(file: answerFile)
        }
    }
}
