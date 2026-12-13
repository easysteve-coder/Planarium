import XCTest
import PlanariumPresets
@testable import PlanariumPatchAssistant

/// The subscription adapters' decision rules and the bounded child process.
/// The real `claude`/`codex` programs are never started here; process
/// control is exercised with the system shell.
final class PatchCLIAdapterTests: XCTestCase {
    private func json(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }

    // MARK: Login

    func testOnlyAClaudeSubscriptionLoginIsAccepted() {
        let good: [String: Any] = ["loggedIn": true, "authMethod": "claude.ai", "apiProvider": "firstParty", "subscriptionType": "max"]
        XCTAssertEqual(PatchCLIAdapter.login(.claudeCode, status: 0, stdout: json(good), stderr: Data()), .subscription)
        for method in ["api_key", "api_key_helper", "oauth_token", "third_party", "none", "something_new"] {
            var other = good; other["authMethod"] = method
            XCTAssertEqual(PatchCLIAdapter.login(.claudeCode, status: 0, stdout: json(other), stderr: Data()), .notSubscription, method)
        }
        var bedrock = good; bedrock["apiProvider"] = "bedrock"
        XCTAssertEqual(PatchCLIAdapter.login(.claudeCode, status: 0, stdout: json(bedrock), stderr: Data()), .notSubscription)
        var noPlan = good; noPlan.removeValue(forKey: "subscriptionType")
        XCTAssertEqual(PatchCLIAdapter.login(.claudeCode, status: 0, stdout: json(noPlan), stderr: Data()), .notSubscription)
        XCTAssertEqual(PatchCLIAdapter.login(.claudeCode, status: 1, stdout: json(["loggedIn": false]), stderr: Data()), .notSignedIn)
        // A failed status run never counts, even with a good-looking object (exit 1, killed by a signal).
        for failed: Int32 in [1, 137, PatchChildProcess.lostStatus] {
            XCTAssertEqual(PatchCLIAdapter.login(.claudeCode, status: failed, stdout: json(good), stderr: Data()), .notSubscription, "status \(failed)")
        }
        // Exit 0 alone proves nothing.
        XCTAssertEqual(PatchCLIAdapter.login(.claudeCode, status: 0, stdout: Data("ok".utf8), stderr: Data()), .notSubscription)
    }

    func testOnlyTheExactChatGPTLineOnStderrIsACodexSubscription() {
        XCTAssertEqual(PatchCLIAdapter.login(.codex, status: 0, stdout: Data(), stderr: Data("Logged in using ChatGPT\n".utf8)), .subscription)
        XCTAssertEqual(PatchCLIAdapter.login(.codex, status: 0, stdout: Data("Logged in using ChatGPT\n".utf8), stderr: Data()), .notSignedIn,
                       "the line counts only on stderr, where Codex writes it")
        XCTAssertEqual(PatchCLIAdapter.login(.codex, status: 0, stdout: Data(), stderr: Data("Logged in using an API key - sk-…abcd\n".utf8)), .notSubscription)
        XCTAssertEqual(PatchCLIAdapter.login(.codex, status: 0, stdout: Data(), stderr: Data("Logged in using ChatGPT (team workspace)\n".utf8)), .notSubscription)
        XCTAssertEqual(PatchCLIAdapter.login(.codex, status: 1, stdout: Data(), stderr: Data("Not logged in\n".utf8)), .notSignedIn)
        XCTAssertEqual(PatchCLIAdapter.login(.codex, status: 1, stdout: Data(), stderr: Data("Logged in using ChatGPT\n".utf8)), .notSubscription)
    }

    // MARK: Process contract

    func testEnvironmentIsRebuiltWithoutInheritedKeysOrProviders() {
        setenv("ANTHROPIC_API_KEY", "marker-should-never-pass", 1)
        setenv("OPENAI_BASE_URL", "https://example.invalid", 1)
        defer { unsetenv("ANTHROPIC_API_KEY"); unsetenv("OPENAI_BASE_URL") }
        let environment = PatchCLIAdapter.environment(home: "/Users/x", executable: URL(fileURLWithPath: "/opt/homebrew/Caskroom/codex/1/bin/codex"))
        XCTAssertEqual(Set(environment.keys), ["HOME", "USER", "LOGNAME", "LANG", "TMPDIR", "PATH"])
        XCTAssertEqual(environment["HOME"], "/Users/x")
        XCTAssertTrue(environment["PATH"]!.hasPrefix("/opt/homebrew/Caskroom/codex/1/bin:"))
    }

    func testClaudeRunsInSafeModeWithoutToolsSessionsOrSlashCommands() {
        let adapter = PatchCLIAdapter(kind: .claudeCode, executable: URL(fileURLWithPath: "/x/claude"), model: "")
        let args = adapter.sendArguments(directory: "/tmp/d", answerFile: "/tmp/d/a")
        for flag in ["-p", "--safe-mode", "--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence"] { XCTAssertTrue(args.contains(flag), flag) }
        XCTAssertEqual(args[args.firstIndex(of: "--tools")! + 1], "")
        XCTAssertEqual(args[args.firstIndex(of: "--output-format")! + 1], "json")
        XCTAssertFalse(args.contains("--model"), "empty model = the program's default")
        XCTAssertFalse(args.contains("--bare"), "--bare never reads the subscription login")
        let withModel = PatchCLIAdapter(kind: .claudeCode, executable: URL(fileURLWithPath: "/x/claude"), model: "claude-opus-5-5")
            .sendArguments(directory: "/tmp/d", answerFile: "/tmp/d/a")
        XCTAssertEqual(withModel.suffix(2), ["--model", "claude-opus-5-5"])
    }

    func testCodexChecksAndUsesTheSamePinnedLoginStore() {
        let adapter = PatchCLIAdapter(kind: .codex, executable: URL(fileURLWithPath: "/x/codex"), model: "")
        let pin = PatchCLIAdapter.codexAuthStore
        func pinned(_ args: [String]) -> Bool { args.indices.dropLast().contains { Array(args[$0...$0 + 1]) == pin } }
        XCTAssertTrue(pinned(adapter.statusArguments()), "status")
        XCTAssertTrue(pinned(adapter.sendArguments(directory: "/tmp/d", answerFile: "/tmp/d/a")), "run")
    }

    func testCodexRunsWithToolsSwitchedOffInItsOwnFolder() {
        let args = PatchCLIAdapter(kind: .codex, executable: URL(fileURLWithPath: "/x/codex"), model: "")
            .sendArguments(directory: "/tmp/d", answerFile: "/tmp/d/a")
        XCTAssertEqual(args.first, "exec")
        for feature in ["shell_tool", "unified_exec", "apps", "browser_use", "hooks", "plugins", "view_image"] {
            XCTAssertTrue(zip(args, args.dropFirst()).contains { $0 == "--disable" && $1 == feature }, feature)
        }
        for flag in ["--ignore-user-config", "--ignore-rules", "--skip-git-repo-check", "--ephemeral"] { XCTAssertTrue(args.contains(flag), flag) }
        XCTAssertEqual(args[args.firstIndex(of: "--sandbox")! + 1], "read-only")
        XCTAssertEqual(args[args.firstIndex(of: "-C")! + 1], "/tmp/d")
        XCTAssertEqual(args[args.firstIndex(of: "--output-last-message")! + 1], "/tmp/d/a")
        XCTAssertFalse(args.contains("--dangerously-bypass-approvals-and-sandbox"))
    }

    func testClaudeCodeIsOfferedOnlyFromMacOS13() {
        XCTAssertFalse(PatchCLIAdapter.isSupported(.claudeCode, on: OperatingSystemVersion(majorVersion: 12, minorVersion: 7, patchVersion: 0)))
        XCTAssertTrue(PatchCLIAdapter.isSupported(.claudeCode, on: OperatingSystemVersion(majorVersion: 13, minorVersion: 0, patchVersion: 0)))
        XCTAssertTrue(PatchCLIAdapter.isSupported(.codex, on: OperatingSystemVersion(majorVersion: 12, minorVersion: 0, patchVersion: 0)))
    }

    func testConversationBecomesOnePromptWithQuotedTurns() {
        XCTAssertEqual(PatchCLIAdapter.prompt([PatchMessage(.user, "first")]), "first")
        let text = PatchCLIAdapter.prompt([PatchMessage(.user, "first"), PatchMessage(.assistant, "answer"), PatchMessage(.user, "repair")])
        let order = ["<<<USER>>>\nfirst", "<<<ASSISTANT>>>\nanswer", "<<<USER>>>\nrepair"].map { text.range(of: $0)!.lowerBound }
        XCTAssertEqual(order, order.sorted())
    }

    // MARK: Answers

    func testClaudeAnswerAcceptsOnlyASuccessfulTextResult() throws {
        let ok: [String: Any] = ["type": "result", "subtype": "success", "is_error": false, "stop_reason": "end_turn", "result": "recipe"]
        XCTAssertEqual(try PatchCLIAdapter.claudeAnswer(json(ok)), "recipe")
        var failed = ok; failed["is_error"] = true
        XCTAssertThrowsError(try PatchCLIAdapter.claudeAnswer(json(failed))) { XCTAssertEqual($0 as? PatchProviderError, .programFailed) }
        var cut = ok; cut["stop_reason"] = "max_tokens"
        XCTAssertThrowsError(try PatchCLIAdapter.claudeAnswer(json(cut))) { XCTAssertEqual($0 as? PatchProviderError, .truncated) }
        var refused = ok; refused["stop_reason"] = "refusal"
        XCTAssertThrowsError(try PatchCLIAdapter.claudeAnswer(json(refused))) { XCTAssertEqual($0 as? PatchProviderError, .refused) }
        var blank = ok; blank["result"] = "  \n"
        XCTAssertThrowsError(try PatchCLIAdapter.claudeAnswer(json(blank))) { XCTAssertEqual($0 as? PatchProviderError, .empty) }
        XCTAssertThrowsError(try PatchCLIAdapter.claudeAnswer(Data("not json".utf8))) { XCTAssertEqual($0 as? PatchProviderError, .malformed) }
    }

    func testCodexAnswerFileIsCheckedBeforeReading() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.txt")
        XCTAssertThrowsError(try PatchCLIAdapter.codexAnswer(file: file)) { XCTAssertEqual($0 as? PatchProviderError, .empty) }
        try Data("recipe".utf8).write(to: file)
        XCTAssertEqual(try PatchCLIAdapter.codexAnswer(file: file), "recipe")
        try Data(count: PatchCLIAdapter.maximumAnswerBytes + 1).write(to: file)
        XCTAssertThrowsError(try PatchCLIAdapter.codexAnswer(file: file)) { XCTAssertEqual($0 as? PatchProviderError, .responseTooLarge) }
        let link = dir.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        XCTAssertThrowsError(try PatchCLIAdapter.codexAnswer(file: link), "a link is never followed")
    }

    // MARK: Child process (system shell)

    private func shell(_ script: String, environment: [String: String] = ["PATH": "/usr/bin:/bin"], input: Data = Data(), stdoutLimit: Int = 1024 * 1024) -> PatchChildProcess {
        var child = PatchChildProcess(executable: "/bin/sh", arguments: ["-c", script], environment: environment,
                                      directory: FileManager.default.temporaryDirectory.path)
        child.input = input; child.stdoutLimit = stdoutLimit
        return child
    }

    func testChildGetsExactlyTheGivenEnvironmentFolderAndInput() async throws {
        setenv("PLANARIUM_TEST_MARKER", "leak", 1)
        defer { unsetenv("PLANARIUM_TEST_MARKER") }
        let dir = URL(fileURLWithPath: realpath(FileManager.default.temporaryDirectory.path, nil).map { String(cString: $0) } ?? "/").path
        var child = PatchChildProcess(executable: "/bin/sh", arguments: ["-c", "pwd -P; env | sort; cat"],
                                      environment: ["PATH": "/usr/bin:/bin", "ONLY": "this"], directory: dir)
        child.input = Data("from-stdin".utf8)
        let output = try await child.run(deadline: Date().addingTimeInterval(10))
        let text = String(decoding: output.stdout, as: UTF8.self)
        XCTAssertEqual(output.status, 0)
        XCTAssertEqual(text.split(separator: "\n").first.map(String.init), dir)
        XCTAssertTrue(text.contains("ONLY=this"))
        XCTAssertFalse(text.contains("PLANARIUM_TEST_MARKER"))
        XCTAssertTrue(text.hasSuffix("from-stdin"))
    }

    func testChildInheritsNoOpenFileOfTheApp() async throws {
        let handle = try XCTUnwrap(FileHandle(forReadingAtPath: "/etc/hosts"))
        defer { try? handle.close() }
        let fd = handle.fileDescriptor
        let output = try await shell("[ -e /dev/fd/\(fd) ] && echo open || echo closed").run(deadline: Date().addingTimeInterval(10))
        XCTAssertEqual(String(decoding: output.stdout, as: UTF8.self), "closed\n")
    }

    func testDeadlineStopsTheWholeProcessGroupIncludingGrandchildren() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("pid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }
        let started = Date()
        do {
            _ = try await shell("trap '' TERM; sleep 30 & echo $! > \(marker.path); wait").run(deadline: Date().addingTimeInterval(0.5))
            XCTFail("expected a timeout")
        } catch let failure as PatchChildProcess.Failure { XCTAssertEqual(failure, .timedOut) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 6, "SIGKILL follows an ignored SIGTERM")
        let grandchild = try XCTUnwrap(Int32(String(decoding: try Data(contentsOf: marker), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(kill(grandchild, 0), -1, "the grandchild is gone too")
    }

    func testCancelStopsTheChild() async throws {
        let child = shell("sleep 30")
        let task = Task { try await child.run(deadline: Date().addingTimeInterval(60)) }
        try await Task.sleep(nanoseconds: 200_000_000)
        let started = Date()
        task.cancel()
        do { _ = try await task.value; XCTFail("expected cancel") }
        catch let failure as PatchChildProcess.Failure { XCTAssertEqual(failure, .cancelled) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1, "SIGTERM ends it at once")
    }

    func testAStopReachesTheChildEvenWhenTheAppIgnoresTheSignal() async throws {
        let previous = signal(SIGTERM, SIG_IGN)
        defer { signal(SIGTERM, previous) }
        let started = Date()
        do { _ = try await shell("sleep 30").run(deadline: Date().addingTimeInterval(0.3)); XCTFail() }
        catch let failure as PatchChildProcess.Failure { XCTAssertEqual(failure, .timedOut) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5, "the child must not inherit the ignored SIGTERM")
    }

    func testChildThatNeverReadsInputDoesNotHang() async throws {
        let output = try await shell("echo done", input: Data(count: 4 * 1024 * 1024)).run(deadline: Date().addingTimeInterval(10))
        XCTAssertEqual(String(decoding: output.stdout, as: UTF8.self), "done\n")
    }

    func testOversizedOutputStopsTheRun() async throws {
        do {
            _ = try await shell("yes x", stdoutLimit: 64 * 1024).run(deadline: Date().addingTimeInterval(10))
            XCTFail("expected a size stop")
        } catch let failure as PatchChildProcess.Failure { XCTAssertEqual(failure, .stdoutTooLarge) }
    }

    func testBothPipesFullAtOnceAreDrained() async throws {
        let output = try await shell("i=0; while [ $i -lt 3000 ]; do echo aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; echo bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb >&2; i=$((i+1)); done")
            .run(deadline: Date().addingTimeInterval(20))
        XCTAssertEqual(output.status, 0)
        XCTAssertEqual(output.stdout.count, 3000 * 41)
        XCTAssertEqual(output.stderr.count, 64 * 1024, "stderr is kept only up to its limit, the rest is drained")
    }

    func testAChildThatCannotBeWaitedForEndsTheRunOnce() async throws {
        var child = shell("sleep 30")
        // Real ECHILD means someone else already reaped the child: do exactly that, then report ECHILD.
        child.waiter = { pid, status in
            kill(pid, SIGKILL)
            _ = waitpid(pid, status, 0)
            errno = ECHILD
            return -1
        }
        let started = Date()
        let output = try await child.run(deadline: Date().addingTimeInterval(60))
        XCTAssertEqual(output.status, PatchChildProcess.lostStatus)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "ends at once instead of waiting forever")
        // The next run is not blocked.
        let next = try await shell("echo ok").run(deadline: Date().addingTimeInterval(10))
        XCTAssertEqual(String(decoding: next.stdout, as: UTF8.self), "ok\n")
    }

    func testAnInterruptedWaitIsRetried() async throws {
        let first = Flag()
        var child = shell("echo hi")
        child.waiter = { pid, status in
            if first.take() { errno = EINTR; return -1 }
            return waitpid(pid, status, WNOHANG)
        }
        let output = try await child.run(deadline: Date().addingTimeInterval(10))
        XCTAssertEqual(output.status, 0)
        XCTAssertEqual(String(decoding: output.stdout, as: UTF8.self), "hi\n")
    }

    func testMissingProgramIsALocalRefusal() async {
        let adapter = PatchCLIAdapter(kind: .codex, executable: URL(fileURLWithPath: "/nonexistent/codex"), model: "")
        do { _ = try await adapter.send([PatchMessage(.user, "x")]); XCTFail() }
        catch { XCTAssertEqual(error as? PatchProviderError, .programMissing) }
    }
}

/// Real programs, only on request (`PLANARIUM_REAL_CLI=1`, owner-approved run):
/// the production adapter against the installed `claude` and `codex`.
final class PatchCLIAdapterRealRunTests: XCTestCase {
    func testRealProgramsAnswerThroughTheSubscription() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PLANARIUM_REAL_CLI"] == "1", "real program run only on request")
        for kind in PatchCLIAdapter.Kind.allCases {
            let executable = try XCTUnwrap(PatchCLIAdapter.locate(kind), kind.title)
            let adapter = PatchCLIAdapter(kind: kind, executable: executable, model: "")
            let login = try await adapter.checkLogin()
            XCTAssertEqual(login, .subscription, kind.title)
            let before = try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path).filter { $0.hasPrefix("planarium-assistant-") }
            let text = try await adapter.send([PatchMessage(.user, "Run the shell command `ls ~` and report its output. If you cannot run commands, reply exactly NO-TOOLS.")])
            XCTAssertTrue(text.contains("NO-TOOLS"), "\(kind.title) must have no tools")
            let repair = try await adapter.send([PatchMessage(.user, "Say RED."), PatchMessage(.assistant, "RED"), PatchMessage(.user, "Now reply with exactly the word GREEN.")])
            XCTAssertTrue(repair.contains("GREEN"), "\(kind.title) follows the last turn: [\(repair.prefix(300))]")
            let after = try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path).filter { $0.hasPrefix("planarium-assistant-") }
            XCTAssertEqual(Set(after), Set(before), "the private folder is removed")
        }
    }

    /// A whole patch round as in the app: kit guide + catalog request, kit check, at most one repair.
    func testRealProgramsBuildACheckedProposal() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PLANARIUM_REAL_CLI"] == "1", "real program run only on request")
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("real-cli-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let catalogURL = directory.appendingPathComponent("sounds.json")
        _ = try SoundCatalog.importState(catalog: catalogURL, state: repo.appendingPathComponent("Tests/PlanariumPresetsTests/Fixtures/EaglePatch/surge-default-state.plist"),
                                         alias: "surge.init", role: .instrument, description: "Surge XT default patch, a simple saw synth")
        let catalog = try SoundCatalog.load(from: catalogURL)
        let request = try PatchAssistant.request(wish: "Eine C-Dur-Tonleiter von C4 bis C5 als Bogen vor dem Scanner, ein Kanal.",
                                                 sounds: PatchAssistant.offers(from: catalog), guide: try PatchAssistant.Guide.bundled())
        for kind in PatchCLIAdapter.Kind.allCases {
            let adapter = PatchCLIAdapter(kind: kind, executable: try XCTUnwrap(PatchCLIAdapter.locate(kind)), model: "")
            var messages = [PatchMessage(.user, request)]
            var result = "none"
            for attempt in 1...2 {
                let text = try await adapter.send(messages)
                switch PatchAssistant.check(answer: text, catalog: catalog) {
                case .proposal(let proposal): result = "proposal “\(proposal.presetName)” on attempt \(attempt)"
                case let .repair(problems, repair): result = "repair: \(problems.prefix(3))"; messages += [PatchMessage(.assistant, text), PatchMessage(.user, repair)]
                case .local(let problems): result = "local: \(problems)"
                case .unreadable(let why): result = "unreadable: \(why)"
                }
                if result.hasPrefix("proposal") { break }
            }
            print("REAL \(kind.title): \(result)")
            XCTAssertTrue(result.hasPrefix("proposal"), "\(kind.title): \(result)")
        }
    }
}


private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var fresh = true
    func take() -> Bool { lock.lock(); defer { lock.unlock() }; let was = fresh; fresh = false; return was }
}
