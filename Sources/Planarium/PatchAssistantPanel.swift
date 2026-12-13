import AppKit
import SwiftUI
import PlanariumPresets
import PlanariumPatchAssistant

/// Settings tab "Patch Assistant" (point 7): the request is copied into any
/// language model by hand, or sent — after a one-time consent per exact
/// recipient — to Anthropic or an OpenAI-compatible server with a key kept in
/// the keychain per address, or through the user's own Claude Code or Codex
/// program signed in with a subscription (`PatchCLIAdapter`). Every answer goes through the kit's check; a
/// checked proposal is loaded only on a click, through the preset library.
///
/// One session = one wish with one sound catalog. Changing the wish or the
/// catalog ends it (requests, repair, proposal); changing the answer voids the
/// checked proposal and any repair. Catalog reading, request building and the
/// kit build run off the main actor on one serial worker: at most one runs at
/// a time, queued work that is already stale is skipped, and a result is used
/// only if no input changed since it was started (`generation`).
@MainActor final class PatchAssistantModel: ObservableObject {
    enum State: Equatable {
        case idle
        case note(String)
        case preparing
        case sending
        case checking
        case consent(host: String)
        case proposal(name: String, plan: String)
        case repair([String])
        case local([String])
        case unreadable(String)
    }
    /// How the request reaches a model: by hand, to Anthropic, to an OpenAI-compatible server,
    /// or through the user's Claude Code / Codex program with a subscription.
    enum Route: String, CaseIterable, Sendable {
        case copy, anthropic, compatible, claudeCode, codex
        var program: PatchCLIAdapter.Kind? { self == .claudeCode ? .claudeCode : self == .codex ? .codex : nil }
    }
    /// What a subscription program reports before anything is sent.
    enum ProgramStatus: Equatable { case checking, ready(String), problem(String) }
    /// Sends through a subscription program; replaced in tests.
    typealias ProgramSender = @Sendable (PatchCLIAdapter.Kind, String, [PatchMessage]) async throws -> String
    typealias ProgramChecker = @Sendable (PatchCLIAdapter.Kind) async -> ProgramStatus
    static let catalogKey = "patchAssistant.catalogPath"
    static let routeKey = "patchAssistant.route"
    static let baseKey = "patchAssistant.compatibleBase"
    static let anthropicModelKey = "patchAssistant.anthropicModel"
    static let compatibleModelKey = "patchAssistant.compatibleModel"
    static let consentKey = "patchAssistant.consentedProfiles"
    static let claudeCodeModelKey = "patchAssistant.claudeCodeModel"
    static let codexModelKey = "patchAssistant.codexModel"

    @Published var catalogPath: String {
        didSet { guard catalogPath != oldValue else { return }; defaults.set(catalogPath, forKey: Self.catalogKey); endSession() }
    }
    @Published var route: Route {
        didSet { guard route != oldValue else { return }; defaults.set(route.rawValue, forKey: Self.routeKey); keyDraft = ""; endSession(); refreshKeyState(); refreshProgramStatus() }
    }
    @Published var compatibleBase: String {
        didSet { guard compatibleBase != oldValue else { return }; defaults.set(compatibleBase, forKey: Self.baseKey); keyDraft = ""; endSession(); refreshKeyState() }
    }
    @Published var anthropicModel: String {
        didSet { guard anthropicModel != oldValue else { return }; defaults.set(anthropicModel, forKey: Self.anthropicModelKey); endSession() }
    }
    @Published var compatibleModel: String {
        didSet { guard compatibleModel != oldValue else { return }; defaults.set(compatibleModel, forKey: Self.compatibleModelKey); endSession() }
    }
    @Published var claudeCodeModel: String {
        didSet { guard claudeCodeModel != oldValue else { return }; defaults.set(claudeCodeModel, forKey: Self.claudeCodeModelKey); endSession() }
    }
    @Published var codexModel: String {
        didSet { guard codexModel != oldValue else { return }; defaults.set(codexModel, forKey: Self.codexModelKey); endSession() }
    }
    /// Status of the chosen subscription program (nil for the other routes).
    @Published private(set) var programStatus: ProgramStatus?
    /// Typed key, never persisted except into the keychain on save.
    @Published var keyDraft = ""
    @Published private(set) var keyStored = false
    /// Set when the keychain could not be asked — not the same as "no key".
    @Published private(set) var keyProblem: String?
    @Published var wish = "" { didSet { guard wish != oldValue else { return }; endSession() } }
    @Published var answer = "" { didSet { guard answer != oldValue, !settingAnswer else { return }; answerChanged() } }
    @Published private(set) var state: State = .idle
    /// Requests of the current wish: copied or sent, first request plus repairs.
    @Published private(set) var requestsUsed = 0
    /// The checked proposal; its bytes, plan and figure come from one build.
    @Published private(set) var proposal: PatchAssistant.Proposal?
    private var repairText: String?
    /// The sent conversation: the frozen first request, then each answer and repair. Grows only after a successful send.
    private var conversation: [PatchMessage] = []
    /// The first request of this session exactly as built once; resending or recopying reuses it.
    private var frozenRequest: String?
    private var settingAnswer = false
    private var generation = 0
    private var tail: Task<Void, Never>?
    private let defaults: UserDefaults
    private let presets: PresetControlModel?
    private let copy: (String) -> Void
    private let guide: @Sendable () throws -> PatchAssistant.Guide
    private let checker: @Sendable (String, SoundCatalog) -> PatchAssistant.Outcome
    private let secrets: PatchSecretStore
    private let session: @Sendable () -> URLSession
    private let programSender: ProgramSender
    private let programChecker: ProgramChecker
    private var statusGeneration = 0

    init(defaults: UserDefaults = .standard, presets: PresetControlModel?,
         copy: @escaping (String) -> Void = { text in NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) },
         guide: @escaping @Sendable () throws -> PatchAssistant.Guide = { try PatchAssistant.Guide.bundled() },
         checker: @escaping @Sendable (String, SoundCatalog) -> PatchAssistant.Outcome = { PatchAssistant.check(answer: $0, catalog: $1) },
         secrets: PatchSecretStore = KeychainSecretStore(),
         session: @escaping @Sendable () -> URLSession = { PatchProvider.makeSession() },
         programSender: @escaping ProgramSender = { try await PatchAssistantModel.sendThroughProgram($0, model: $1, messages: $2) },
         programChecker: @escaping ProgramChecker = { await PatchAssistantModel.checkProgram($0) }) {
        self.defaults = defaults; self.presets = presets; self.copy = copy; self.guide = guide; self.checker = checker
        self.secrets = secrets; self.session = session; self.programSender = programSender; self.programChecker = programChecker
        catalogPath = defaults.string(forKey: Self.catalogKey) ?? ""
        route = Route(rawValue: defaults.string(forKey: Self.routeKey) ?? "") ?? .copy
        compatibleBase = defaults.string(forKey: Self.baseKey) ?? "http://127.0.0.1:11434/v1"
        anthropicModel = defaults.string(forKey: Self.anthropicModelKey) ?? PatchProvider.defaultAnthropicModel
        compatibleModel = defaults.string(forKey: Self.compatibleModelKey) ?? ""
        claudeCodeModel = defaults.string(forKey: Self.claudeCodeModelKey) ?? ""
        codexModel = defaults.string(forKey: Self.codexModelKey) ?? ""
        refreshKeyState()
        refreshProgramStatus()
    }

    // MARK: Subscription programs

    nonisolated static func sendThroughProgram(_ kind: PatchCLIAdapter.Kind, model: String, messages: [PatchMessage]) async throws -> String {
        guard let executable = PatchCLIAdapter.locate(kind) else { throw PatchProviderError.programMissing }
        return try await PatchCLIAdapter(kind: kind, executable: executable, model: model).send(messages)
    }

    nonisolated static func checkProgram(_ kind: PatchCLIAdapter.Kind) async -> ProgramStatus {
        guard PatchCLIAdapter.isSupported(kind) else { return .problem(PatchProviderError.unsupportedSystem.text) }
        guard let executable = PatchCLIAdapter.locate(kind) else {
            return .problem("\(kind.title) is not installed on this Mac. Install it yourself, then \(kind.signInHint).")
        }
        do {
            switch try await PatchCLIAdapter(kind: kind, executable: executable, model: "").checkLogin() {
            case .subscription: return .ready("\(kind.title) is signed in with your subscription (\(executable.path)).")
            case .notSignedIn: return .problem("\(kind.title) is not signed in: \(kind.signInHint).")
            case .notSubscription: return .problem(PatchProviderError.notSubscription.text)
            }
        } catch let error as PatchProviderError { return .problem(error.text) }
        catch { return .problem(PatchProviderError.programFailed.text) }
    }

    /// Asks the chosen program for its login state; a later route change voids the answer.
    func refreshProgramStatus() {
        statusGeneration += 1
        guard let kind = route.program else { programStatus = nil; return }
        programStatus = .checking
        let mine = statusGeneration, checker = programChecker
        Task { [weak self] in
            let status = await checker(kind)
            guard let self, self.statusGeneration == mine else { return }
            self.programStatus = status
        }
    }

    var isBusy: Bool { [.preparing, .sending, .checking].contains(state) }
    var canAdopt: Bool { proposal != nil && presets != nil && !isBusy }
    var canRepair: Bool { repairText != nil && requestsUsed < PatchAssistant.maximumRequests && !isBusy }

    // MARK: Endpoint, key, consent

    /// The current recipient, or nil when copying by hand. Throws for an unusable address.
    func endpoint() throws -> PatchEndpoint? {
        switch route {
        case .copy, .claudeCode, .codex: return nil
        case .anthropic: return .anthropic
        case .compatible: return try PatchEndpoint.openAICompatible(base: compatibleBase)
        }
    }
    private var currentModel: String {
        switch route {
        case .anthropic: return anthropicModel
        case .claudeCode: return claudeCodeModel
        case .codex: return codexModel
        case .copy, .compatible: return compatibleModel
        }
    }

    /// Who receives a sent request: the consent profile, the name shown in the consent box, and whether consent is needed.
    private struct Recipient { let profileID: String; let name: String; let needsConsent: Bool; let endpoint: PatchEndpoint?; let program: PatchCLIAdapter.Kind? }

    private func recipient() throws -> Recipient? {
        if let kind = route.program {
            return Recipient(profileID: "program|\(kind.rawValue)", name: "\(kind.provider) through \(kind.title) (your subscription)",
                             needsConsent: true, endpoint: nil, program: kind)
        }
        guard let endpoint = try endpoint() else { return nil }
        return Recipient(profileID: endpoint.profileID, name: endpoint.host, needsConsent: !endpoint.isLoopback, endpoint: endpoint, program: nil)
    }
    /// Whether this route can carry a key (not copying, not this Mac).
    var takesKey: Bool { ((try? endpoint()) ?? nil).map { !$0.isLoopback } ?? false }

    private func refreshKeyState() {
        keyProblem = nil
        guard let endpoint = (try? endpoint()) ?? nil, !endpoint.isLoopback else { keyStored = false; return }
        do { keyStored = try secrets.exists(account: endpoint.profileID) }
        catch let error as PatchSecretError { keyStored = false; keyProblem = error.text }
        catch { keyStored = false; keyProblem = "The keychain could not be asked." }
    }

    func saveKey() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        keyDraft = ""
        guard !key.isEmpty, let endpoint = (try? endpoint()) ?? nil, !endpoint.isLoopback else { return }
        do { try secrets.write(key, account: endpoint.profileID); endSession(); refreshKeyState(); state = .note("Key saved in the keychain for \(endpoint.host).") }
        catch let error as PatchSecretError { state = .local([error.text]) }
        catch { state = .local(["the keychain refused the key"]) }
    }

    func deleteKey() {
        guard let endpoint = (try? endpoint()) ?? nil else { return }
        do { try secrets.delete(account: endpoint.profileID); endSession(); refreshKeyState(); state = .note("Key removed for \(endpoint.host).") }
        catch let error as PatchSecretError { state = .local([error.text]) }
        catch { state = .local(["the keychain refused to remove the key"]) }
    }

    private var consents: Set<String> {
        get { Set(defaults.stringArray(forKey: Self.consentKey) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Self.consentKey) }
    }

    /// The user agreed that this exact recipient may receive the request.
    func agree() {
        guard case .consent = state, let recipient = (try? recipient()) ?? nil else { return }
        consents.insert(recipient.profileID)
        state = .idle
        send()
    }

    // MARK: Worker

    private enum Completion: Sendable {
        case request(Result<String, Problems>)
        case prepared(Result<String, Problems>)
        case sent([PatchMessage], Result<String, SendFailure>)
        case check(PatchAssistant.Outcome)
    }
    private struct Problems: Error, Sendable { let lines: [String] }
    private struct SendFailure: Error, Sendable { let text: String; let dispatched: Bool }

    private nonisolated static func loadCatalog(_ path: String) throws -> SoundCatalog {
        guard !path.isEmpty else { throw Problems(lines: ["choose the sound catalog (sounds.json) first"]) }
        do { return try SoundCatalog.load(from: URL(fileURLWithPath: path)) }
        catch let error as PatchKitError { throw Problems(lines: error.problems) }
        catch { throw Problems(lines: ["the sound catalog could not be read"]) }
    }

    private nonisolated static func buildRequest(wish: String, path: String, guide: @Sendable () throws -> PatchAssistant.Guide) -> Result<String, Problems> {
        do { return .success(try PatchAssistant.request(wish: wish, sounds: PatchAssistant.offers(from: try loadCatalog(path)), guide: try guide())) }
        catch let problems as Problems { return .failure(problems) }
        catch let error as PatchKitError { return .failure(Problems(lines: error.problems)) }
        catch { return .failure(Problems(lines: ["the request could not be built"])) }
    }

    /// Starts `work` on the serial worker; its result counts only while `generation` is unchanged.
    private func run(_ busy: State, _ work: @escaping @Sendable () async -> Completion) {
        generation += 1
        let mine = generation, previous = tail
        state = busy
        tail = Task.detached(priority: .userInitiated) { [weak self] in
            await previous?.value
            guard let self, await self.generation == mine else { return }
            let result = await work()
            await self.complete(result, generation: mine)
        }
    }

    private func complete(_ result: Completion, generation mine: Int) {
        guard mine == generation else { return }
        switch result {
        case .request(.success(let text)):
            frozenRequest = text
            copy(text)
            requestsUsed = 1
            state = .note("Request copied (1 of \(PatchAssistant.maximumRequests)). Paste it into your AI, then paste its answer below.")
        case .request(.failure(let problems)), .prepared(.failure(let problems)):
            requestsUsed = 0
            state = .local(problems.lines)
        case .prepared(.success(let text)):
            frozenRequest = text
            dispatch([PatchMessage(.user, text)])
        case let .sent(messages, .success(text)):
            conversation = messages + [PatchMessage(.assistant, text)]
            settingAnswer = true; answer = text; settingAnswer = false
            startCheck(text)
        case let .sent(_, .failure(failure)):
            if !failure.dispatched { requestsUsed -= 1 }
            state = .local([failure.text])
        case .check(.proposal(let value)):
            proposal = value
            state = .proposal(name: value.presetName, plan: value.plan)
        case let .check(.repair(problems, request)):
            repairText = request
            state = .repair(problems)
        case .check(.local(let problems)):
            state = .local(problems)
        case .check(.unreadable(let error)):
            state = .unreadable(error.text)
        }
    }

    private var expandedPath: String { (catalogPath as NSString).expandingTildeInPath }

    // MARK: Copy and paste

    /// Builds the first request of a new wish (off the main actor) and copies it.
    func makeRequest() {
        guard !isBusy else { return }
        if let frozenRequest {
            // Same session: copying the same text again is no new request.
            copy(frozenRequest)
            state = .note("Request copied again (\(requestsUsed) of \(PatchAssistant.maximumRequests) used). Change the wish to start over.")
            return
        }
        proposal = nil; repairText = nil; requestsUsed = 0; conversation = []
        let wish = self.wish, path = expandedPath, guide = self.guide
        run(.preparing) { .request(Self.buildRequest(wish: wish, path: path, guide: guide)) }
    }

    /// Reads the catalog and checks the pasted answer off the main actor.
    func check() {
        guard !isBusy else { return }
        guard requestsUsed > 0 else { state = .note("Create the request first."); return }
        if !conversation.isEmpty {
            // A hand-edited answer replaces the model's last answer in the conversation.
            if conversation.last?.role == .assistant { conversation.removeLast() }
            conversation.append(PatchMessage(.assistant, answer))
        }
        startCheck(answer)
    }

    private func startCheck(_ text: String) {
        proposal = nil; repairText = nil
        let path = expandedPath, checker = self.checker
        run(.checking) {
            do { return .check(checker(text, try Self.loadCatalog(path))) }
            catch let problems as Problems { return .check(.local(problems: problems.lines)) }
            catch { return .check(.local(problems: ["the sound catalog could not be read"])) }
        }
    }

    /// Copies the repair request; it counts as one of the three requests.
    func copyRepair() {
        guard let repairText else { return }
        guard requestsUsed < PatchAssistant.maximumRequests else {
            state = .note("\(PatchAssistant.maximumRequests) requests used. Change the wish and create a new request.")
            return
        }
        requestsUsed += 1
        copy(repairText)
        state = .note("Repair request copied (\(requestsUsed) of \(PatchAssistant.maximumRequests)). Paste the new answer below.")
    }

    // MARK: Sending

    /// The first request of a new wish, sent to the chosen service.
    func send() {
        guard !isBusy else { return }
        let recipient: Recipient
        do {
            guard let chosen = try self.recipient() else { return }
            recipient = chosen
        } catch let error as PatchKitError { state = .local(error.problems); return }
        catch { state = .local(["the server address is not usable"]); return }
        guard !recipient.needsConsent || consents.contains(recipient.profileID) else { state = .consent(host: recipient.name); return }
        if let frozenRequest {
            // Same session (same wish, sounds and service): sending again is another counted request, never a reset.
            proposal = nil; repairText = nil
            dispatch([PatchMessage(.user, frozenRequest)])
            return
        }
        proposal = nil; repairText = nil; requestsUsed = 0; conversation = []
        let wish = self.wish, path = expandedPath, guide = self.guide
        run(.preparing) { .prepared(Self.buildRequest(wish: wish, path: path, guide: guide)) }
    }

    /// Sends the kit's repair notes after the conversation so far; counts as one request.
    func sendRepair() {
        guard canRepair, let repairText, route != .copy, conversation.last?.role == .assistant else { return }
        dispatch(conversation + [PatchMessage(.user, repairText)])
    }

    /// Reserves one request, then sends `messages`. Local refusals before the
    /// HTTP start give the reservation back; anything dispatched counts.
    private func dispatch(_ messages: [PatchMessage]) {
        guard requestsUsed < PatchAssistant.maximumRequests else {
            state = .note("\(PatchAssistant.maximumRequests) requests used. Change the wish to start a new request.")
            return
        }
        let recipient: Recipient
        do {
            guard let chosen = try self.recipient() else { return }
            recipient = chosen
        } catch { state = .local(["the server address is not usable"]); return }
        guard !recipient.needsConsent || consents.contains(recipient.profileID) else { state = .consent(host: recipient.name); return }
        requestsUsed += 1
        let local: Set<PatchProviderError> = [.invalidModel, .missingKey, .invalidKey, .requestTooLarge,
                                              .programMissing, .unsupportedSystem, .notSignedIn, .notSubscription]
        if let kind = recipient.program {
            let sender = programSender, model = currentModel
            run(.sending) {
                do {
                    return .sent(messages, .success(try await sender(kind, model, messages)))
                } catch let error as PatchProviderError {
                    return .sent(messages, .failure(SendFailure(text: error.text, dispatched: !local.contains(error))))
                } catch {
                    return .sent(messages, .failure(SendFailure(text: PatchProviderError.programFailed.text, dispatched: true)))
                }
            }
            return
        }
        guard let endpoint = recipient.endpoint else { return }
        let provider = PatchProvider(endpoint: endpoint, model: currentModel), secrets = self.secrets, makeSession = self.session
        let account = endpoint.profileID, needsKey = !endpoint.isLoopback
        run(.sending) {
            let key: String?
            do { key = needsKey ? try secrets.read(account: account) : nil }
            catch let error as PatchSecretError { return .sent(messages, .failure(SendFailure(text: error.text, dispatched: false))) }
            catch { return .sent(messages, .failure(SendFailure(text: "the keychain could not be read", dispatched: false))) }
            do {
                return .sent(messages, .success(try await provider.send(messages, key: key, session: makeSession())))
            } catch let error as PatchProviderError {
                return .sent(messages, .failure(SendFailure(text: error.text, dispatched: !local.contains(error))))
            } catch {
                return .sent(messages, .failure(SendFailure(text: PatchProviderError.transport.text, dispatched: true)))
            }
        }
    }

    /// Stops a running send; a dispatched request still counts.
    func cancelSending() {
        guard state == .sending || state == .preparing else { return }
        let wasSending = state == .sending
        generation += 1
        tail?.cancel()
        state = .note(wasSending ? "Sending cancelled. It counts as one of the \(PatchAssistant.maximumRequests) requests." : "Cancelled.")
    }

    // MARK: Adopt, discard, session

    /// Saves the frozen proposal as a new preset and loads it on the ordinary path.
    func adopt() {
        guard canAdopt, let proposal, let presets else { return }
        if let name = presets.adoptProposal(proposal.presetData) {
            state = .note(presets.notice ?? "Saved as \(name).")
            self.proposal = nil
        } else {
            state = .local([presets.notice ?? "the proposal could not be saved"])
        }
    }

    func discard() {
        if state == .sending { tail?.cancel() }
        answer = ""
        generation += 1; proposal = nil; repairText = nil
        state = .idle
    }

    /// Wish, sounds, route, address, model or key changed: everything of the old session is void.
    private func endSession() {
        let hadSession = requestsUsed > 0 || proposal != nil || repairText != nil || isBusy || !conversation.isEmpty
        if state == .sending { tail?.cancel() }
        generation += 1; proposal = nil; repairText = nil; requestsUsed = 0; conversation = []; frozenRequest = nil
        if hadSession { state = .note("The wish, the sounds or the service changed – start a new request.") }
        else if case .consent = state { state = .idle }
    }

    /// The answer changed: the checked proposal, a pending repair, a running
    /// check and a running send are void; a dispatched send still counts.
    private func answerChanged() {
        if state == .sending || state == .preparing {
            generation += 1; tail?.cancel(); proposal = nil; repairText = nil
            state = .note("Answer edited – sending stopped. A request already sent still counts.")
            return
        }
        guard proposal != nil || repairText != nil || state == .checking else { return }
        generation += 1; proposal = nil; repairText = nil
        state = .idle
    }
}

struct PatchAssistantSettingsView: View {
    @ObservedObject var model: PatchAssistantModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Patch Assistant").font(.headline)
                Text("Describe a patch in your own words. An AI writes a recipe; the Patch Construction Kit checks it and shows it as a proposal. Nothing is loaded without your click.")
                    .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text("Sounds").frame(width: 60, alignment: .leading)
                    Text(model.catalogPath.isEmpty ? "No sound catalog chosen" : model.catalogPath)
                        .font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        .foregroundColor(model.catalogPath.isEmpty ? .orange : .primary)
                    Spacer()
                    Button { chooseCatalog() } label: { Image(systemName: "folder") }
                        .help("Choose the sound catalog (sounds.json) whose sounds the AI may use")
                }
                routeRow
                routeSettings
                Text("Wish").font(.subheadline)
                TextEditor(text: $model.wish).font(.body).frame(height: 70).border(Color.secondary.opacity(0.4))
                HStack {
                    if model.route == .copy {
                        Button { model.makeRequest() } label: { Image(systemName: "doc.on.clipboard") }
                            .help("Create the request and copy it").disabled(model.isBusy)
                    } else {
                        Button { model.send() } label: { Image(systemName: "paperplane") }
                            .help("Send the request to the chosen service").disabled(model.isBusy)
                        Button { model.cancelSending() } label: { Image(systemName: "xmark.circle") }
                            .help("Stop sending").disabled(!(model.state == .sending || model.state == .preparing))
                    }
                    Text(model.requestsUsed == 0 ? "No request yet" : "Requests: \(model.requestsUsed) of \(PatchAssistant.maximumRequests)")
                        .font(.caption).foregroundColor(.secondary)
                }
                Text("The request holds your wish, the kit guide and the names and descriptions of your sounds — no sound data, folders, presets or keys.")
                    .font(.caption2).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Answer").font(.subheadline)
                TextEditor(text: $model.answer).font(.system(size: 11, design: .monospaced)).frame(height: 110).border(Color.secondary.opacity(0.4))
                HStack {
                    Button { model.check() } label: { Image(systemName: "checkmark.seal") }
                        .help("Check the answer in the field").disabled(model.isBusy)
                    Button { model.discard() } label: { Image(systemName: "trash") }
                        .help("Discard the answer and the proposal")
                }
                result
            }.padding(20)
        }.frame(minWidth: 360, idealWidth: 560, maxWidth: .infinity, minHeight: 420, alignment: .topLeading)
    }

    private var routeRow: some View {
        HStack(spacing: 6) {
            Text("Service").frame(width: 60, alignment: .leading)
            routeButton(.copy, "doc.on.clipboard", "Copy and paste by hand — nothing is sent from the app")
            routeButton(.anthropic, "cloud", "Send to Claude (Anthropic) with your own key")
            routeButton(.compatible, "server.rack", "Send to an OpenAI-compatible server — e.g. a local model (Ollama, LM Studio)")
            routeButton(.claudeCode, "person.crop.circle.badge.checkmark", "Send through your Claude Code program with your Claude subscription")
            routeButton(.codex, "terminal", "Send through your Codex program with your ChatGPT subscription")
            Spacer()
        }
    }

    private func routeButton(_ route: PatchAssistantModel.Route, _ symbol: String, _ help: String) -> some View {
        Button { model.route = route } label: {
            Image(systemName: symbol).frame(width: 30, height: 22)
                .background(RoundedRectangle(cornerRadius: 5).fill(model.route == route ? StageTheme.amber : Color.clear))
                .foregroundColor(model.route == route ? .black : .primary)
        }.buttonStyle(.plain).help(help).disabled(model.isBusy)
            .accessibilityLabel(help).accessibilityValue(model.route == route ? "selected" : "not selected")
    }

    @ViewBuilder private var routeSettings: some View {
        switch model.route {
        case .copy:
            EmptyView()
        case .anthropic:
            VStack(alignment: .leading, spacing: 6) {
                labeled("Model") { TextField(PatchProvider.defaultAnthropicModel, text: $model.anthropicModel).textFieldStyle(.roundedBorder) }
                keyRow
                Text("Requests go to api.anthropic.com, answered by exactly this model.")
                    .font(.caption2).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        case .compatible:
            VStack(alignment: .leading, spacing: 6) {
                labeled("Address") { TextField("http://127.0.0.1:11434/v1", text: $model.compatibleBase).textFieldStyle(.roundedBorder) }
                labeled("Model") { TextField("qwen2.5:14b", text: $model.compatibleModel).textFieldStyle(.roundedBorder) }
                if model.takesKey { keyRow } else {
                    Text("A server on this Mac gets no key and needs no consent.").font(.caption2).foregroundColor(.secondary)
                }
            }
        case .claudeCode, .codex:
            VStack(alignment: .leading, spacing: 6) {
                labeled("Model") {
                    TextField("program default", text: model.route == .claudeCode ? $model.claudeCodeModel : $model.codexModel).textFieldStyle(.roundedBorder)
                }
                HStack(alignment: .top, spacing: 6) {
                    programStatusText
                    Button { model.refreshProgramStatus() } label: { Image(systemName: "arrow.clockwise") }
                        .help("Check the program and its sign-in again").disabled(model.isBusy)
                }
                Text("Planarium starts your own program in an empty folder with all its tools and add-ons switched off and never sees your login. Only a subscription sign-in is accepted; with an API key nothing is sent. The provider may keep requests under its own rules.")
                    .font(.caption2).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var programStatusText: some View {
        switch model.programStatus {
        case .checking?: Text("Checking the program …").font(.caption).foregroundColor(.secondary)
        case .ready(let text)?: Text(text).font(.caption).foregroundColor(.green).fixedSize(horizontal: false, vertical: true)
        case .problem(let text)?: Text(text).font(.caption).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
        case nil: EmptyView()
        }
    }

    private var keyRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            keyField
            if let problem = model.keyProblem { Text(problem).font(.caption2).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private var keyField: some View {
        labeled("Key") {
            HStack(spacing: 6) {
                SecureField(model.keyStored ? "Key stored in the keychain" : "Paste the key", text: $model.keyDraft).textFieldStyle(.roundedBorder)
                Button { model.saveKey() } label: { Image(systemName: "key") }
                    .help("Store the key in the keychain for exactly this service").disabled(model.keyDraft.isEmpty || model.isBusy)
                Button { model.deleteKey() } label: { Image(systemName: "minus.circle") }
                    .help("Remove the stored key for this service").disabled(!model.keyStored || model.isBusy)
            }
        }
    }

    private func labeled<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) { Text(title).frame(width: 60, alignment: .leading); content() }
    }

    @ViewBuilder private var result: some View {
        switch model.state {
        case .idle: EmptyView()
        case .note(let text): Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        case .preparing: Text("Reading the sounds …").font(.callout).foregroundColor(.secondary)
        case .sending: Text("Waiting for the answer (at most \(model.route.program == nil ? 120 : 180) s) …").font(.callout).foregroundColor(.secondary)
        case .checking: Text("Checking …").font(.callout).foregroundColor(.secondary)
        case .consent(let host):
            VStack(alignment: .leading, spacing: 6) {
                Text("Send to \(host)?").font(.callout.bold())
                Text("This service receives your wish, the kit guide and the names and descriptions of your sounds. It may keep them under its own rules. Asked once for this exact recipient.")
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button { model.agree() } label: { Image(systemName: "checkmark.circle") }.help("Agree and send")
                    Button { model.discard() } label: { Image(systemName: "xmark.circle") }.help("Do not send")
                }
            }.padding(8).overlay(RoundedRectangle(cornerRadius: 6).stroke(StageTheme.amber))
        case let .proposal(name, plan):
            VStack(alignment: .leading, spacing: 6) {
                Text("Proposal “\(name)” — structure checked, not listened to").font(.callout.bold())
                if let figure = model.proposal?.figure {
                    if figure.regions.allSatisfy({ $0.polygons.isEmpty }) {
                        Text("No scanner cells: this patch plays from the game controller or MIDI sources only.")
                            .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        PatchProposalFigureView(figure: figure).frame(height: 240)
                            .help("The cells of exactly this proposal · scanner at the white dot, forward is up · dashed line = play area")
                    }
                }
                ScrollView { Text(plan).font(.system(size: 10, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(height: 220).border(Color.secondary.opacity(0.4))
                Button { model.adopt() } label: { Image(systemName: "square.and.arrow.down.on.square") }
                    .help("Save as a new preset and load it (asks first if there are unsaved changes)").disabled(!model.canAdopt)
            }
        case .repair(let problems):
            VStack(alignment: .leading, spacing: 4) {
                Text("The kit refused the recipe:").font(.callout.bold())
                ForEach(problems, id: \.self) { Text("• " + $0).font(.caption).foregroundColor(.red).fixedSize(horizontal: false, vertical: true) }
                if model.route == .copy {
                    Button { model.copyRepair() } label: { Image(systemName: "arrow.uturn.backward.circle") }
                        .help("Copy a repair request for the AI (counts as one request)").disabled(!model.canRepair)
                } else {
                    Button { model.sendRepair() } label: { Image(systemName: "arrow.uturn.backward.circle") }
                        .help("Send the problems back for a repair (counts as one request)").disabled(!model.canRepair)
                }
            }
        case .local(let problems):
            VStack(alignment: .leading, spacing: 4) {
                Text("To fix on this Mac (not sent to the AI):").font(.callout.bold())
                ForEach(problems, id: \.self) { Text("• " + $0).font(.caption).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true) }
            }
        case .unreadable(let text): Text(text).font(.callout).foregroundColor(.red)
        }
    }

    private func chooseCatalog() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        panel.message = "Choose the sound catalog (sounds.json)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.catalogPath = url.path
    }
}

/// The proposal's cells as the kit built them (centimetres, scanner at the
/// origin, forward up), fitted into the view. Region colours are the recipe's
/// checked `#RRGGBB` values.
struct PatchProposalFigureView: View {
    let figure: PatchPreview.Figure

    var body: some View {
        Canvas { context, size in
            let bounds = figure.bounds, margin = 10.0
            let spanX = max(bounds.maxX - bounds.minX, 1), spanY = max(bounds.maxY - bounds.minY, 1)
            let scale = max(0.01, min((size.width - 2 * margin) / spanX, (size.height - 2 * margin) / spanY))
            let left = (size.width - spanX * scale) / 2, top = (size.height - spanY * scale) / 2
            func point(_ p: PatchPoint) -> CGPoint { CGPoint(x: left + (p.x - bounds.minX) * scale, y: top + (bounds.maxY - p.y) * scale) }
            func path(_ points: [PatchPoint]) -> Path {
                var path = Path(); path.addLines(points.map(point)); path.closeSubpath(); return path
            }
            for region in figure.regions {
                let color = Self.color(region.color)
                for polygon in region.polygons {
                    let shape = path(polygon)
                    context.fill(shape, with: .color(color.opacity(0.65)))
                    context.stroke(shape, with: .color(color), lineWidth: 0.5)
                }
            }
            context.stroke(path(figure.playArea), with: .color(.white.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [5, 3]))
            let scanner = point(PatchPoint(x: 0, y: 0))
            context.fill(Path(ellipseIn: CGRect(x: scanner.x - 4, y: scanner.y - 4, width: 8, height: 8)), with: .color(.white))
        }
        .background(Color.black.opacity(0.3)).border(Color.secondary.opacity(0.4))
        .accessibilityLabel("Cell preview of the proposal")
    }

    static func color(_ hex: String) -> Color {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return .gray }
        return Color(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}
