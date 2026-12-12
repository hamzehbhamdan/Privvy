import Foundation
import FoundationModels
import MoneyCore

/// Decides which merchants a phrase like "coffee", "gas" or "Starbucks" covers, by asking the on-device model about
/// the merchants in the person's own history. Nothing is looked up online: the model knows brands from their names
/// ("Blue Bottle" sells coffee, "Arco" sells gas) and gets Plaid's category when the bank sent one.
///
/// Two steps, both remembered:
/// 1. Each merchant is described once, with no question in mind ("PEETS #10432" is a coffee shop). This is the slow
///    part, so it runs in the background after a reload (`prepare`) and only for merchants it hasn't seen.
/// 2. For a phrase, the model gives a yes or no per merchant from a list that carries those descriptions. Each
///    merchant is asked about once per phrase, so the same question always gives the same total.
///
/// Without the model, or for merchants it couldn't be asked about, `MerchantMatch.plain` decides.
///
/// All of this is a guess until the person reviews a phrase's list (`review`): answers say so and list the places
/// they counted. A reviewed list always wins, and places that look like a match but aren't on it are only mentioned.
/// (Measured on 132 synthetic merchants and 8 subjects with tools/eval_merchant_match.swift; see DECISIONS.md.)
actor MerchantMatcher: MerchantMatching {
    /// The answers and the person's lists, and the file they're kept in between launches (none for demo data, which
    /// never touches disk). A file that can't be decoded is damaged: until sync lets go of the lists it held, they're
    /// unknown to sync, so it neither sends "no lists" nor takes the other device's (`MerchantMatchFile`).
    private var store: MerchantMatchFile
    /// Told when the person saves or forgets a list (sync sends it).
    private var onListsChanged: (@Sendable () -> Void)?
    /// Merchants the model was asked to describe this launch, so one it can't describe isn't asked about again.
    private var describeTried = Set<String>()
    private var preparing = false

    /// Merchants per model call, and the most merchants one question waits for (the biggest go first; the rest are
    /// judged right after the answer).
    static let batchSize = 20
    static let maxPerQuestion = 120
    /// With the person's Ollama model nothing is left for later (the model is unloaded when the chat closes), so a
    /// question waits for more of them.
    static let maxPerOllamaQuestion = 240

    init(persistent: Bool) {
        store = MerchantMatchFile(url: persistent ? Self.defaultFile : nil)
    }

    static var defaultFile: URL? {
        AppProfile.supportFile(MerchantMatchFile.name)
    }

    /// Which candidates (merchants with spending in the question's dates) `phrase` covers.
    /// - The person's own list for the phrase, when they've reviewed it, always wins.
    /// - A business by name ("Starbucks"): the merchants with that name, never places like it
    ///   (`MerchantMatch.namesBusiness`; `history` is every merchant they've bought from, `capitalized` whether they
    ///   wrote it as a name).
    /// - Anything else ("coffee"): the model's yes or no per merchant, asked about merchants it hasn't judged for this
    ///   phrase (biggest first, at most `maxPerQuestion` while the question waits; the rest right after).
    /// - With the person's Ollama model (`engine`), a phrase another model judged is judged again by it, once.
    func merchants(for phrase: String, capitalized: Bool = false, among candidates: [MerchantCandidate],
                   history: [MerchantCandidate] = [], engine: AIEngine = .apple) async -> PhraseMatch {
        store.loadIfNeeded()
        guard !MerchantMatch.key(phrase).isEmpty else { return PhraseMatch() }
        let ai = AIAvailability.isAvailable
        if store.cache.list(phrase) == nil {
            // Describe the merchants with the phrase in their name first, so the check can see what kind of place
            // each is ("Coffee" in "Corner Bean Coffee" is a coffee shop's kind, not a name).
            let named = (history + candidates).filter { MerchantMatch.inName(phrase, $0) }
            if !named.isEmpty, ai || engine.isOllama {
                await describe(Array(named.prefix(Self.batchSize * 2)), engine: engine.isOllama ? engine : .apple)
            }
            if MerchantMatch.namesBusiness(phrase, capitalized: capitalized, merchants: history + candidates, kinds: store.cache.kinds) {
                return PhraseMatch(counted: Set(candidates.filter { MerchantMatch.inName(phrase, $0) }.map(\.key)), byName: true)
            }
        }
        guard !candidates.isEmpty else { return current(for: phrase, among: candidates) }
        if engine.isOllama {
            if store.cache.hasVerdicts(phrase), store.cache.judge(of: phrase) != engine.id {
                store.cache.clearVerdicts(phrase)
                store.save()
            }
            // A bigger model knows brands by name, so it judges from what's already known about each merchant
            // without waiting to describe them first.
            let todo = store.cache.unjudged(phrase, candidates, today: .today())
            if !todo.isEmpty { await judge(phrase, Array(todo.prefix(Self.maxPerOllamaQuestion)), engine: engine) }
            return current(for: phrase, among: candidates)
        }
        let todo = store.cache.unjudged(phrase, candidates, today: .today())
        if !todo.isEmpty, ai {
            let now = Array(todo.prefix(Self.maxPerQuestion))
            await describe(now)
            await judge(phrase, now)
            let later = Array(todo.dropFirst(now.count))
            if !later.isEmpty {
                Task { await self.describe(later); await self.judge(phrase, later) }
            }
        }
        return current(for: phrase, among: candidates)
    }

    /// What the app knows now, without asking the model: for the review list.
    func current(for phrase: String, among candidates: [MerchantCandidate]) -> PhraseMatch {
        store.loadIfNeeded()
        let p = MerchantMatch.key(phrase)
        let unjudged = store.cache.unjudged(phrase, candidates)
        // A merchant named exactly what was asked is always in ("starbucks" for Starbucks), unless the person
        // took it off their list.
        let exact = Set(candidates.filter { MerchantMatch.key($0.name) == p }.map(\.key))
        var m = store.cache.match(phrase, candidates, fallback: MerchantMatch.plain(phrase, in: unjudged).union(exact))
        if !m.reviewed { m.counted.formUnion(exact) }
        return m
    }

    /// Saves the person's decisions for a phrase (merchant key -> counts). From then on answers use exactly their list.
    /// `notify: false` is for sync's own writes.
    func review(_ phrase: String, title: String, _ decisions: [String: Bool], notify: Bool = true) {
        store.review(phrase, title: title, decisions)
        if notify { onListsChanged?() }
    }

    /// Forgets the person's list for a phrase.
    func removeList(_ phrase: String, notify: Bool = true) {
        store.removeList(phrase)
        if notify { onListsChanged?() }
    }

    func setOnListsChanged(_ handler: @escaping @Sendable () -> Void) {
        onListsChanged = handler
    }

    /// The person's list for a phrase (merchant key -> counts), nil when they haven't reviewed it.
    func list(_ phrase: String) -> [String: Bool]? {
        store.loadIfNeeded()
        return store.cache.list(phrase)
    }

    /// What kind of place each merchant is, where the model has said ("coffee shop").
    func kinds(for keys: [String]) -> [String: String] {
        store.loadIfNeeded()
        var out: [String: String] = [:]
        for k in keys { out[k] = store.cache.kinds[k] }
        return out
    }

    /// Phrases the person has a list for.
    func reviewedPhrases() -> [(key: String, title: String)] {
        store.loadIfNeeded()
        return store.cache.reviewedPhrases
    }

    /// Describes merchants in the background so questions only wait for the quick step. Biggest first.
    func prepare(_ candidates: [MerchantCandidate]) async {
        store.loadIfNeeded()
        guard !preparing, AIAvailability.isAvailable else { return }
        preparing = true
        defer { preparing = false }
        await describe(candidates)
    }

    /// Asks the person's own model again about a phrase: every merchant is judged afresh, and the ones it counts
    /// (and those on the person's list) are described afresh. The person's list itself is left alone.
    func recheck(_ phrase: String, among candidates: [MerchantCandidate], engine: AIEngine) async -> PhraseMatch {
        store.loadIfNeeded()
        store.cache.clearVerdicts(phrase)
        store.save()
        await judge(phrase, candidates, engine: engine)
        let m = current(for: phrase, among: candidates)
        let shown = candidates.filter { m.counted.contains($0.key) || m.suggested.contains($0.key) }
        store.cache.clearKinds(shown.map(\.key))
        describeTried.subtract(shown.map(\.key))
        await describe(shown, engine: engine)
        return current(for: phrase, among: candidates)
    }

    /// Forgets every answer (Delete all data).
    func removeAll() {
        store.removeAll()
        describeTried.removeAll()
    }

    // MARK: Steps

    /// Asks what kind of place each merchant without a description is, a batch at a time, saving after each.
    /// Batches are taken from what is still undescribed at that moment, so work done meanwhile (by a question
    /// or the background pass) isn't repeated.
    private func describe(_ list: [MerchantCandidate], engine: AIEngine = .apple) async {
        let size = engine.isOllama ? OllamaSorting.describeBatch : Self.batchSize
        while true {
            let batch = Array(store.cache.undescribed(list).filter { !describeTried.contains($0.key) }.prefix(size))
            guard !batch.isEmpty else { return }
            describeTried.formUnion(batch.map(\.key))
            let kinds: [String: String]?
            switch engine {
            case .apple: kinds = await Self.describeBatch(batch)
            case .ollama(let model): kinds = await OllamaSorting.describe(batch, model: model)
            }
            guard let kinds else { continue }
            for (key, kind) in kinds { store.cache.describe(key, as: kind, by: engine.id) }
            store.save()
        }
    }

    /// Asks for a yes or no per merchant for `phrase`, a batch at a time, saving after each. A merchant it gets no
    /// verdict for (the call failed, or the answer left it out) is noted, so the next question doesn't wait for it
    /// again (`MerchantMatchCache.noVerdict`): plain matching decides for it until it's asked again in a week.
    private func judge(_ phrase: String, _ list: [MerchantCandidate], engine: AIEngine = .apple) async {
        let size = engine.isOllama ? OllamaSorting.judgeBatch : Self.batchSize
        var tried = Set<String>()
        while true {
            let batch = Array(store.cache.unjudged(phrase, list).filter { !tried.contains($0.key) }.prefix(size))
            guard !batch.isEmpty else { return }
            tried.formUnion(batch.map(\.key))
            let answers: [String: Bool]?
            switch engine {
            case .apple: answers = await Self.judgeBatch(phrase, batch, kinds: store.cache.kinds)
            case .ollama(let model):
                answers = await OllamaSorting.judge(phrase, batch, kinds: store.cache.kinds, model: model)
            }
            if let answers { store.cache.record(phrase, answers, by: engine.id) }
            store.cache.noVerdict(phrase, batch.map(\.key).filter { answers?[$0] == nil }, on: .today())
            store.save()
        }
    }

    /// Whether sync can read and replace the place lists.
    typealias SyncReadiness = MerchantMatchFile.SyncReadiness

    func syncReadiness() -> SyncReadiness { store.syncReadiness() }

    /// Sync let go of the lists a damaged file held (`SyncExtras.mayLetGo`): the lists read again. False
    /// when there was no damage to end.
    func endDamage() -> Bool { store.endDamage() }

    // MARK: Model

    @Generable
    struct Described {
        @Guide(description: "The merchant, copied from the list")
        var merchant: String
        @Guide(description: "What kind of place it is, in 2 to 4 words, for example coffee shop, gas station, grocery store")
        var kind: String
    }

    // Capped at a batch's size. Without a cap a batch of one merchant ran on: Apple's model wrote verdicts numbered up
    // to 612 until its context was full, about 190 s, and the batch failed (Ask eval, judge probe). Capped, it ends
    // in 4 to 8 s. The 20 is `batchSize`.
    @Generable
    struct DescribedList {
        @Guide(description: "One entry per merchant, in order", .maximumCount(20))
        var merchants: [Described]
    }

    @Generable
    struct Verdict {
        var number: Int
        @Guide(description: "True when a typical purchase at this merchant is the thing asked about")
        var matches: Bool
    }

    @Generable
    struct Verdicts {
        @Guide(description: "One verdict per merchant, in order", .maximumCount(20))
        var verdicts: [Verdict]
    }

    static let describeInstructions = """
    You describe merchants from a person's bank statement, sometimes with the bank's category after a dash. For each \
    merchant, say what kind of place it is in 2 to 4 words, from what you know about the brand. When you don't know \
    it, go by the bank's category or the words in the name.
    """

    /// As measured (DECISIONS.md). The concrete examples matter: without them precision fell from 0.84 to 0.69.
    static let judgeInstructions = """
    You help sort a person's card purchases. You get a numbered list of merchants as they appear on a bank statement, \
    sometimes with the bank's category after a dash. Decide which merchants are places where the person spends money on \
    the thing they ask about. A merchant counts when a typical purchase there is that thing. A word in the name is not \
    enough on its own: a grocery store named "Coffee Bean Market" is not coffee, and "Shellfish Shack" is not gas.
    """

    /// Merchant key -> what kind of place it is, or nil when the call failed.
    static func describeBatch(_ batch: [MerchantCandidate]) async -> [String: String]? {
        let session = LanguageModelSession(instructions: describeInstructions)
        do {
            let r = try await session.respond(
                to: "What kind of place is each merchant?\n\(MerchantMatch.numberedList(batch))",
                generating: DescribedList.self, options: GenerationOptions(temperature: 0))
            var out: [String: String] = [:]
            for d in r.content.merchants {
                if let c = MerchantMatch.pick(named: d.merchant, in: batch) { out[c.key] = d.kind }
            }
            return out
        } catch {
            return nil
        }
    }

    /// Merchant key -> whether `phrase` covers it, for the merchants the model gave a verdict for; nil when the call
    /// failed.
    static func judgeBatch(_ phrase: String, _ batch: [MerchantCandidate], kinds: [String: String]) async -> [String: Bool]? {
        let session = LanguageModelSession(instructions: judgeInstructions)
        do {
            let r = try await session.respond(
                to: "Which of these merchants are places where the person spends on \"\(phrase)\"? Give a verdict for every merchant.\n"
                    + MerchantMatch.numberedList(batch, kinds: kinds),
                generating: Verdicts.self, options: GenerationOptions(temperature: 0))
            var out: [String: Bool] = [:]
            for v in r.content.verdicts {
                if let c = MerchantMatch.pick(number: v.number, in: batch) { out[c.key] = v.matches }
            }
            return out
        } catch {
            return nil
        }
    }
}
