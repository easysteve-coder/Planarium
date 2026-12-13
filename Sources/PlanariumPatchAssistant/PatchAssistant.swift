import Foundation
import PlanariumPresets

/// The patch assistant core (point 7, first cut A1): a wish in everyday words
/// becomes a request text for a language model; the model's answer is read
/// strictly, checked by the Patch Construction Kit and frozen as a proposal.
/// Nothing here sends anything, stores keys, loads a preset or touches audio:
/// the first cut works by copying the request into any model and pasting the
/// answer back. The kit checks structure, never how a patch sounds.
public enum PatchAssistant {
    /// Bumped whenever the guide, the examples or the answer rules change.
    public static let skillVersion = 1
    /// Requests per send (the first one plus repairs), counted by the caller.
    public static let maximumRequests = 3
    public static let maximumAnswerBytes = 256 * 1024
    public static let maximumWishCharacters = 4000

    /// One sound the model may use: what the local catalog really resolves.
    public struct SoundOffer: Equatable, Sendable {
        public let alias: String
        public let role: String
        public let description: String
        public init(alias: String, role: String, description: String) { self.alias = alias; self.role = role; self.description = description }
    }

    /// The usable sounds of a catalog: aliases whose state checks out. States,
    /// paths and identities stay local; unusable entries are left out.
    public static func offers(from catalog: SoundCatalog) -> [SoundOffer] {
        catalog.inspectAll().compactMap { entry, result in
            guard case .success = result else { return nil }
            return SoundOffer(alias: entry.alias, role: entry.role.rawValue, description: entry.description)
        }.sorted { $0.alias < $1.alias }
    }

    public struct Guide: Sendable {
        public let text: String
        public let examples: [String]
        public static func bundled() throws -> Guide {
            func resource(_ name: String) throws -> String {
                guard let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Resources") else {
                    throw PatchKitError("the assistant guide \(name) is missing from the app")
                }
                return try String(contentsOf: url, encoding: .utf8)
            }
            return Guide(text: try resource("patchkit-guide.md"),
                         examples: [try resource("scenes-and-sweep.recipe.json"), try resource("controllers.recipe.json")])
        }
    }

    /// The first request: guide, examples, sounds, wish and the answer rules.
    public static func request(wish: String, sounds: [SoundOffer], guide: Guide) throws -> String {
        let wish = wish.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wish.isEmpty, wish.count <= maximumWishCharacters else {
            throw PatchKitError("describe the patch in 1–\(maximumWishCharacters) characters")
        }
        guard !sounds.isEmpty else { throw PatchKitError("the sound catalog has no usable sound — import sounds first") }
        let list = sounds.map { "- `\($0.alias)` (\($0.role))" + ($0.description.isEmpty ? "" : ": \($0.description)") }.joined(separator: "\n")
        return """
        You write one recipe for the Planarium Patch Construction Kit (recipe version 3). Planarium is a spatial
        instrument: a laser scanner measures hands on a plane in front of it; regions on that plane play notes,
        scales, controls or switch scenes. A game controller and MIDI sources may also play.

        Rules for your answer:
        - Answer with exactly one JSON object: the recipe, "version": 3. Either the object alone or the object in
          exactly one ```json code block. No other code blocks, no comments inside the JSON.
        - Use only the sound aliases listed below, exactly as written, as "instrument" and "effects".
        - The kit checks the structure; it does not listen. Do not claim that something sounds a certain way.
        - Effect parameters (address/identifier) cannot be checked offline; use them only if the wish needs them.

        Sounds available on this Mac:
        \(list)

        The wish:
        \(wish)

        ===== Guide (PatchKit/README.md, skill version \(skillVersion)) =====
        \(guide.text)
        ===== Example recipes =====
        \(guide.examples.map { "```json\n\($0.trimmingCharacters(in: .whitespacesAndNewlines))\n```" }.joined(separator: "\n"))
        """
    }

    /// A follow-up after a refused answer: only the kit's recipe problems, never local paths or files.
    public static func repairRequest(problems: [String]) -> String {
        """
        The kit refused your recipe. Fix exactly these problems and answer again with the complete recipe
        (one JSON object, same rules as before):
        \(problems.map { "- " + $0 }.joined(separator: "\n"))
        """
    }

    // MARK: Reading the answer

    public enum AnswerError: Error, Equatable, Sendable {
        case empty, tooLarge, noJSON, severalBlocks, notAnObject
        public var text: String {
            switch self {
            case .empty: return "The answer is empty."
            case .tooLarge: return "The answer is larger than \(PatchAssistant.maximumAnswerBytes / 1024) KiB."
            case .noJSON: return "The answer holds no recipe: expected one JSON object, alone or in one ```json block."
            case .severalBlocks: return "The answer holds more than one code block — it is not clear which one is the recipe."
            case .notAnObject: return "The recipe must be one JSON object."
            }
        }
    }

    /// Exactly one JSON object: the whole answer, or the content of exactly
    /// one fenced block. No searching for braces, no repair.
    public static func recipeData(fromAnswer answer: String) throws -> Data {
        guard answer.utf8.count <= maximumAnswerBytes else { throw AnswerError.tooLarge }
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AnswerError.empty }
        let candidate: String
        if text.hasPrefix("{") {
            candidate = text
        } else {
            let parts = text.components(separatedBy: "```")
            // Fences come in pairs: text ``` block ``` text has 3 parts per block.
            guard parts.count >= 3 else { throw AnswerError.noJSON }
            guard parts.count == 3 else { throw AnswerError.severalBlocks }
            var body = parts[1]
            if let newline = body.firstIndex(of: "\n") {
                let info = body[..<newline].trimmingCharacters(in: .whitespaces)
                guard info.isEmpty || info.lowercased() == "json" else { throw AnswerError.noJSON }
                body = String(body[body.index(after: newline)...])
            }
            candidate = body.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard candidate.hasPrefix("{"), candidate.hasSuffix("}") else { throw AnswerError.notAnObject }
        guard let object = try? JSONSerialization.jsonObject(with: Data(candidate.utf8)), object is [String: Any] else {
            throw AnswerError.notAnObject
        }
        return Data(candidate.utf8)
    }

    // MARK: The proposal

    /// A checked proposal, frozen: the recipe, its plan, its picture and the
    /// exact preset bytes. Loading uses these bytes, never a fresh build.
    public struct Proposal: Sendable {
        public let recipe: Data
        public let plan: String
        public let svg: String
        /// The same cells for a native view, from the same build.
        public let figure: PatchPreview.Figure
        public let presetData: Data
        public let presetName: String
        public let skillVersion: Int
        public let catalogFingerprint: String
    }

    public enum Outcome: Sendable {
        case proposal(Proposal)
        /// The recipe was refused for reasons the model can fix; the text may be sent back.
        case repair(problems: [String], request: String)
        /// Refused for a local reason (catalog, files): shown here, never sent.
        case local(problems: [String])
        /// The answer could not be read as one recipe.
        case unreadable(AnswerError)
    }

    /// Answer → strict decoder → the kit's phase-tagged build. Where a refusal
    /// comes from decides what happens: recipe problems may go back to the
    /// model, problems reading this Mac's sounds stay here. The proposal's
    /// fingerprint names the identity and a digest of each state really built in.
    public static func check(answer: String, catalog: SoundCatalog) -> Outcome {
        let data: Data
        do { data = try recipeData(fromAnswer: answer) } catch let error as AnswerError { return .unreadable(error) }
        catch { return .unreadable(.noJSON) }
        func repair(_ problems: [String]) -> Outcome { .repair(problems: problems, request: repairRequest(problems: problems)) }
        let recipe: PatchKitRecipe
        do { recipe = try PatchKitRecipe.decode(data) }
        catch let error as PatchKitError { return repair(error.problems) }
        catch { return repair(["the recipe could not be read"]) }
        guard case .v3(let v3) = recipe else { return repair(["write recipe version 3 (\"version\": 3)"]) }
        switch PatchCompiler.diagnose(recipe: v3, catalog: catalog) {
        case .failure(let diagnosis):
            switch diagnosis.origin {
            case .recipe: return repair(diagnosis.problems)
            case .localSounds: return .local(problems: diagnosis.problems)
            }
        case .success(let result):
            do {
                return .proposal(Proposal(recipe: data, plan: result.build.plan.render(), svg: try PatchPreview.svg(for: result.build),
                                          figure: try PatchPreview.figure(for: result.build),
                                          presetData: result.build.data, presetName: result.build.preset.name, skillVersion: skillVersion,
                                          catalogFingerprint: result.sounds.map { "\($0.alias):\($0.role.rawValue):\($0.identity):\($0.stateDigest)" }.joined(separator: ";")))
            } catch { return .local(problems: ["the preview could not be drawn"]) }
        }
    }
}
