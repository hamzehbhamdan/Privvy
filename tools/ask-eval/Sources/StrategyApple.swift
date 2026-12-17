import Foundation
import FoundationModels

/// A and V, the strategies round's Apple parts (tools/ask-eval/strategies/PLAN.md). Guided generation at temperature
/// 0, as the app's `AppleQuestionModel`; each call is timed. Apple never writes a figure: it picks from lists the code
/// gives it, or says same / different.
enum StrategyApple {
    struct Verify: Codable {
        var asks: String
        var app: String
        var verdict: String
        var differs: String
        var seconds: Double
        var error: String? = nil
    }

    struct Fields: Codable {
        var periodWords: String
        var period: String
        var placeWords: String
        var place: String
        var accountWords: String
        var account: String
        var seconds: Double
        var error: String? = nil
    }

    struct Pick: Codable {
        var kind: String
        var seconds: Double
        var error: String? = nil
    }

    static let differences = ["nothing", "what is asked", "period", "place or category", "account", "bill", "amount", "other"]

    static let verifyInstructions = """
    A person typed a question about their own money. The app restated it as one of the questions it can answer, \
    which is the only thing it will answer. Decide whether the app's question asks for exactly what the person asked: \
    the same figure or list, for the same period, the same store or category, the same account or bill. Wording, \
    spelling and extra politeness don't matter. Where the person names no period, store or account, the app picking \
    one is fine, and so is the app giving more than was asked (this month and this year, when one was asked). It is different \
    if the person wants something the app's question doesn't give: another figure or calculation, a list instead of \
    a total, a reason why, advice, a judgment, a forecast, or a different period, place, account, bill or amount.
    """

    static let answerCheckInstructions = """
    A person typed a question about their own money, and the app answered it from their data. Judge only whether \
    the answer gives what the person asked for. yes: it gives it (extra details, or a period, store or account the \
    app chose where the person named none, are fine). partly: it gives some of it but leaves out something asked. \
    no: it answers a different question, or what was asked isn't in it (another figure, rate or limit, a reason, \
    a list of items, advice, a forecast, a different period, store, account or amount). Don't judge whether the \
    numbers are correct; you can't see the data.
    """

    static let matchInstructions = """
    A person typed a question about their own money. The app restated it as a question it can answer and answered \
    it from their data. Decide whether the app's answer gives exactly what the person asked: the same figure or list, \
    for the same period, store or category, account or bill. Read periods by today's date: "this month", "last \
    month", "this year" and month names are the same period when they name the same days. Wording doesn't matter. \
    Where the person names no period, store or account, the app picking one is fine, and extra details are fine; so \
    is a total over several accounts or cards that lists each one the person named. It is different if the person \
    wants something the answer doesn't give: another figure or calculation, a rate or limit, a list instead of a \
    total, a reason why, advice, a judgment, a forecast, or a different period, place, account, bill or amount. \
    Don't judge whether the numbers are correct; you can't see the data.
    """

    /// Do the app's restated question and its answer, read by today's date, give exactly what was asked?
    static func matchLive(question: String, restated: String, answer: String, today: String) async -> Verify? {
        let clock = ContinuousClock(), t0 = clock.now
        do {
            let properties = [
                DynamicGenerationSchema.Property(name: "asks", description: "In a few words, exactly what the person asks for",
                                                 schema: DynamicGenerationSchema(type: String.self), isOptional: false),
                DynamicGenerationSchema.Property(name: "gives", description: "In a few words, what the app's answer gives",
                                                 schema: DynamicGenerationSchema(type: String.self), isOptional: false),
                DynamicGenerationSchema.Property(name: "verdict", description: "same or different",
                                                 schema: DynamicGenerationSchema(type: String.self, guides: [.anyOf(["same", "different"])]),
                                                 isOptional: false),
                DynamicGenerationSchema.Property(name: "differs", description: "What differs, or nothing",
                                                 schema: DynamicGenerationSchema(type: String.self, guides: [.anyOf(differences)]),
                                                 isOptional: false),
            ]
            let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Match", properties: properties), dependencies: [])
            let session = LanguageModelSession(instructions: matchInstructions)
            let prompt = "Today is \(today).\n\nThe person asked: \(question)\n\nThe app's question: \(restated)\n\nThe app's answer: \(answer)"
            let r = try await session.respond(to: prompt, schema: schema, options: GenerationOptions(temperature: 0))
            return Verify(asks: try r.content.value(String.self, forProperty: "asks"),
                          app: try r.content.value(String.self, forProperty: "gives"),
                          verdict: try r.content.value(String.self, forProperty: "verdict"),
                          differs: try r.content.value(String.self, forProperty: "differs"),
                          seconds: (clock.now - t0).seconds)
        } catch {
            return Verify(asks: "", app: "", verdict: "failed", differs: "", seconds: (clock.now - t0).seconds, error: "\(error)")
        }
    }

    /// Does the app's answer give what was asked? Asked of the answer text rather than the restated question.
    static func answerCheckLive(question: String, answer: String) async -> Verify? {
        let clock = ContinuousClock(), t0 = clock.now
        do {
            let properties = [
                DynamicGenerationSchema.Property(name: "asks", description: "In a few words, exactly what the person asks for",
                                                 schema: DynamicGenerationSchema(type: String.self), isOptional: false),
                DynamicGenerationSchema.Property(name: "gives", description: "In a few words, what the answer gives",
                                                 schema: DynamicGenerationSchema(type: String.self), isOptional: false),
                DynamicGenerationSchema.Property(name: "verdict", description: "yes, partly or no",
                                                 schema: DynamicGenerationSchema(type: String.self, guides: [.anyOf(["yes", "partly", "no"])]),
                                                 isOptional: false),
            ]
            let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "AnswerCheck", properties: properties), dependencies: [])
            let session = LanguageModelSession(instructions: answerCheckInstructions)
            let r = try await session.respond(to: "The person asked: \(question)\n\nThe app's answer: \(answer)",
                                              schema: schema, options: GenerationOptions(temperature: 0))
            return Verify(asks: try r.content.value(String.self, forProperty: "asks"),
                          app: try r.content.value(String.self, forProperty: "gives"),
                          verdict: try r.content.value(String.self, forProperty: "verdict"),
                          differs: "", seconds: (clock.now - t0).seconds)
        } catch {
            return Verify(asks: "", app: "", verdict: "failed", differs: "", seconds: (clock.now - t0).seconds, error: "\(error)")
        }
    }

    /// Is the app's restatement (`QuestionSentence`) the question that was asked?
    static func verifyLive(question: String, restated: String) async -> Verify? {
        let clock = ContinuousClock(), t0 = clock.now
        do {
            let properties = [
                DynamicGenerationSchema.Property(name: "asks", description: "In a few words, exactly what the person asks for",
                                                 schema: DynamicGenerationSchema(type: String.self), isOptional: false),
                DynamicGenerationSchema.Property(name: "app", description: "In a few words, exactly what the app's question gives",
                                                 schema: DynamicGenerationSchema(type: String.self), isOptional: false),
                DynamicGenerationSchema.Property(name: "verdict", description: "same or different",
                                                 schema: DynamicGenerationSchema(type: String.self, guides: [.anyOf(["same", "different"])]),
                                                 isOptional: false),
                DynamicGenerationSchema.Property(name: "differs", description: "What differs, or nothing",
                                                 schema: DynamicGenerationSchema(type: String.self, guides: [.anyOf(differences)]),
                                                 isOptional: false),
            ]
            let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Verify", properties: properties), dependencies: [])
            let session = LanguageModelSession(instructions: verifyInstructions)
            let r = try await session.respond(to: "The person asked: \(question)\n\nThe app's question: \(restated)",
                                              schema: schema, options: GenerationOptions(temperature: 0))
            return Verify(asks: try r.content.value(String.self, forProperty: "asks"),
                          app: try r.content.value(String.self, forProperty: "app"),
                          verdict: try r.content.value(String.self, forProperty: "verdict"),
                          differs: try r.content.value(String.self, forProperty: "differs"),
                          seconds: (clock.now - t0).seconds)
        } catch {
            return Verify(asks: "", app: "", verdict: "failed", differs: "", seconds: (clock.now - t0).seconds, error: "\(error)")
        }
    }

    /// The question's period, place and account, each as the words used and the option from the code's own list that
    /// means the same. `periods` are phrases the code reads exactly; `places` and `accounts` are the person's own.
    static func fieldsLive(question: String, today: String, periods: [String], places: [String], accounts: [String]) async -> Fields? {
        let clock = ContinuousClock(), t0 = clock.now
        do {
            func text(_ name: String, _ about: String) -> DynamicGenerationSchema.Property {
                DynamicGenerationSchema.Property(name: name, description: about, schema: DynamicGenerationSchema(type: String.self),
                                                 isOptional: false)
            }
            func pick(_ name: String, _ about: String, _ options: [String]) -> DynamicGenerationSchema.Property {
                DynamicGenerationSchema.Property(name: name, description: about,
                                                 schema: DynamicGenerationSchema(type: String.self, guides: [.anyOf(options)]),
                                                 isOptional: false)
            }
            let properties = [
                text("periodWords", "The exact words of the question that name a time period or span, copied, or empty if none"),
                pick("period", "The option that means the same period as those words, or none", periods + ["none"]),
                text("placeWords", "The exact words that name a store, a kind of spending or a bill, copied, or empty if none"),
                pick("place", "The person's store, category or bill those words mean, or none", places + ["none"]),
                text("accountWords", "The exact words that name an account or card, copied, or empty if none"),
                pick("account", "The person's account those words mean, or none", accounts + ["none"]),
            ]
            let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Fields", properties: properties), dependencies: [])
            let session = LanguageModelSession(instructions: """
            Read a person's question about their own money and find its details. \(today) Copy words exactly as \
            the person typed them. Pick only an option that means the same thing; when unsure, pick none.
            """)
            let r = try await session.respond(to: question, schema: schema, options: GenerationOptions(temperature: 0))
            func v(_ k: String) throws -> String { try r.content.value(String.self, forProperty: k) }
            return Fields(periodWords: try v("periodWords"), period: try v("period"), placeWords: try v("placeWords"),
                          place: try v("place"), accountWords: try v("accountWords"), account: try v("account"),
                          seconds: (clock.now - t0).seconds)
        } catch {
            return Fields(periodWords: "", period: "none", placeWords: "", place: "none", accountWords: "", account: "none",
                          seconds: (clock.now - t0).seconds, error: "\(error)")
        }
    }

    /// Which of the candidate questions answers what was asked, or none. Each candidate comes with what it gives and
    /// examples: the nearest template questions of that type (R), so the model sees how such questions are worded.
    static func pickLive(question: String, candidates: [(id: String, about: String, examples: [String])]) async -> Pick? {
        let clock = ContinuousClock(), t0 = clock.now
        do {
            let ids = candidates.map(\.id) + ["none"]
            let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Pick", properties: [
                DynamicGenerationSchema.Property(name: "kind", description: "The question kind that gives exactly what is asked, or none",
                                                 schema: DynamicGenerationSchema(type: String.self, guides: [.anyOf(ids)]),
                                                 isOptional: false),
            ]), dependencies: [])
            let list = candidates.map { c in
                "\(c.id): \(c.about)" + (c.examples.isEmpty ? "" : " Asked like: " + c.examples.map { "\"\($0)\"" }.joined(separator: "; "))
            }.joined(separator: "\n")
            let session = LanguageModelSession(instructions: """
            A money app answers only these kinds of question about the person's own money. Pick the one that gives \
            exactly what the person asks for. Pick none if none of them does: if the person wants advice, an opinion, \
            a reason why, a forecast, something done for them, or a figure or list none of these gives.
            \(list)
            """)
            let r = try await session.respond(to: question, schema: schema, options: GenerationOptions(temperature: 0))
            return Pick(kind: try r.content.value(String.self, forProperty: "kind"), seconds: (clock.now - t0).seconds)
        } catch {
            return Pick(kind: "failed", seconds: (clock.now - t0).seconds, error: "\(error)")
        }
    }

    // MARK: Cache
    // At temperature 0 the same call gives the same answer, so answers are kept by call and input (and `version`,
    // or the call's own name when only its instruction changes, as verify2): re-running the round after a label
    // change asks Apple nothing new.
    // A failed call isn't kept.

    static let version = "s1"
    nonisolated(unsafe) static var cacheURL: URL?
    nonisolated(unsafe) private static var cache: [String: Data] = [:]
    nonisolated(unsafe) private static var unsaved = 0
    private static let lock = NSLock()

    static func loadCache(_ url: URL) {
        cacheURL = url
        if let d = try? Data(contentsOf: url), let c = try? JSONDecoder().decode([String: Data].self, from: d) { lock.withLock { cache = c } }
    }

    /// Merged with what's on disk first, so two runs sharing the file keep each other's answers.
    static func saveCache() {
        guard let url = cacheURL else { return }
        var snapshot = lock.withLock { () -> [String: Data] in unsaved = 0; return cache }
        if let d = try? Data(contentsOf: url), let disk = try? JSONDecoder().decode([String: Data].self, from: d) {
            snapshot.merge(disk) { mine, _ in mine }
        }
        try? JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
    }

    private static func cached<T: Codable>(_ key: String, failed: (T) -> Bool, _ live: () async -> T?) async -> T? {
        let k = version + "\u{1}" + key
        if let d = lock.withLock({ cache[k] }), let v = try? JSONDecoder().decode(T.self, from: d) { return v }
        guard let v = await live() else { return nil }
        if !failed(v), let d = try? JSONEncoder().encode(v) {
            let n = lock.withLock { cache[k] = d; unsaved += 1; return unsaved }
            if n >= 25 { saveCache() }
        }
        return v
    }

    static func verify(question: String, restated: String) async -> Verify? {
        await cached("verify2\u{1}\(question)\u{1}\(restated)", failed: { $0.error != nil }) {
            await verifyLive(question: question, restated: restated)
        }
    }

    static func match(question: String, restated: String, answer: String, today: String) async -> Verify? {
        await cached("match1\u{1}\(today)\u{1}\(question)\u{1}\(restated)\u{1}\(answer)", failed: { $0.error != nil }) {
            await matchLive(question: question, restated: restated, answer: answer, today: today)
        }
    }

    static func answerCheck(question: String, answer: String) async -> Verify? {
        await cached("answerCheck1\u{1}\(question)\u{1}\(answer)", failed: { $0.error != nil }) {
            await answerCheckLive(question: question, answer: answer)
        }
    }

    static func fields(question: String, today: String, periods: [String], places: [String], accounts: [String]) async -> Fields? {
        let key = ["fields", question, today, periods.joined(separator: "|"), places.joined(separator: "|"), accounts.joined(separator: "|")]
        return await cached(key.joined(separator: "\u{1}"), failed: { $0.error != nil }) {
            await fieldsLive(question: question, today: today, periods: periods, places: places, accounts: accounts)
        }
    }

    static func pick(question: String, candidates: [(id: String, about: String, examples: [String])]) async -> Pick? {
        let key = "pick\u{1}\(question)\u{1}" + candidates.map { "\($0.id)\u{2}\($0.about)\u{2}\($0.examples.joined(separator: "\u{3}"))" }.joined(separator: "\u{1}")
        return await cached(key, failed: { $0.error != nil }) { await pickLive(question: question, candidates: candidates) }
    }
}
