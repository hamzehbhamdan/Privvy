import Foundation
import MoneyCore
import Synchronization

/// The sorting jobs Apple Intelligence does (which merchants count as "coffee", what kind of place a merchant is,
/// which category it belongs in), done with the person's own Ollama model. Same inputs: merchant names, the bank's
/// category and typical amounts, never single transactions. Answers come back as JSON in a fixed shape.
enum OllamaSorting {
    /// Merchants per call. A bigger model reads a longer list just as well, and fewer calls are faster.
    static let judgeBatch = 40
    static let describeBatch = 30
    static let categorizeBatch = 30

    /// Model name -> whether it can reason before answering, looked up once.
    private static let thinkers = Mutex<[String: Bool]>([:])

    /// Sorting never asks a reasoning model to think first: it would take minutes for a long list. `think` goes
    /// only to models that can think (Ollama refuses it for the rest).
    private static func noThinking(_ model: String) async -> Bool? {
        if let known = thinkers.withLock({ $0[model] }) { return known ? false : nil }
        guard let caps = try? await OllamaClient().capabilities(of: model) else { return nil }
        thinkers.withLock { $0[model] = caps.contains("thinking") }
        return caps.contains("thinking") ? false : nil
    }

    private static func ask(_ model: String, system: String, prompt: String, format: JSONValue) async -> JSONValue? {
        let options = OllamaClient.ChatOptions(temperature: 0, contextTokens: OllamaClient.ChatOptions.sharedContextTokens, think: await noThinking(model), timeout: 240)
        let reply = try? await OllamaClient().chat(
            model: model, messages: [.init(role: .system, content: system), .init(role: .user, content: prompt)],
            format: format, options: options)
        return reply.flatMap { JSONValue.parse(OllamaClient.withoutThinking($0.content)) }
    }

    // MARK: Which merchants a phrase covers

    static let judgeInstructions = """
    You help sort a person's card purchases. You get a numbered list of merchants as they appear on a bank statement, \
    sometimes with the bank's category after a dash and a short guess at what kind of place it is in parentheses (that \
    guess came from a smaller model and can be wrong; trust what you know about the brand). Decide which merchants \
    are places where the person spends money on the thing they ask about. A merchant counts when a typical purchase \
    there is that thing. A word in the name is not enough on its own: a grocery store named "Coffee Bean Market" is \
    not coffee, and "Shellfish Shack" is not gas. Think about each merchant before you answer.
    """

    /// Merchant key -> whether `phrase` covers it, for every merchant in the batch; nil when the call failed.
    static func judge(_ phrase: String, _ batch: [MerchantCandidate], kinds: [String: String], model: String) async -> [String: Bool]? {
        let format: JSONValue = [
            "type": "object",
            "properties": ["matching": ["type": "array", "items": ["type": "integer"]]],
            "required": ["matching"],
        ]
        let prompt = """
        Which of these merchants are places where the person spends on "\(phrase)"? Answer with the numbers of the ones \
        that are, as {"matching": [numbers]}; an empty list when none are.
        \(MerchantMatch.numberedList(batch, kinds: kinds))
        """
        guard case .array(let picked)? = await ask(model, system: judgeInstructions, prompt: prompt, format: format)?["matching"]
        else { return nil }
        let yes = Set(picked.compactMap(\.int))
        var out: [String: Bool] = [:]
        for (i, c) in batch.enumerated() { out[c.key] = yes.contains(i + 1) }
        return out
    }

    // MARK: What kind of place a merchant is

    static let describeInstructions = """
    You describe merchants from a person's bank statement, sometimes with the bank's category after a dash. For each \
    merchant, say what kind of place it is in 2 to 4 words, from what you know about the brand, for example coffee \
    shop, gas station, grocery store, streaming service. When you don't know it, go by the bank's category or the \
    words in the name.
    """

    /// Merchant key -> what kind of place it is; nil when the call failed.
    static func describe(_ batch: [MerchantCandidate], model: String) async -> [String: String]? {
        let format: JSONValue = [
            "type": "object",
            "properties": ["merchants": ["type": "array", "items": [
                "type": "object",
                "properties": ["number": ["type": "integer"], "kind": ["type": "string"]],
                "required": ["number", "kind"],
            ]]],
            "required": ["merchants"],
        ]
        let prompt = "What kind of place is each merchant? Answer as {\"merchants\": [{\"number\": 1, \"kind\": \"coffee shop\"}, ...]}, one entry per merchant.\n"
            + MerchantMatch.numberedList(batch)
        guard case .array(let list)? = await ask(model, system: describeInstructions, prompt: prompt, format: format)?["merchants"]
        else { return nil }
        var out: [String: String] = [:]
        for entry in list {
            guard let n = entry["number"]?.int, let c = MerchantMatch.pick(number: n, in: batch),
                  let kind = entry["kind"]?.string else { continue }
            out[c.key] = kind
        }
        return out
    }

    // MARK: Categories

    /// Raw answers for a batch of merchants, by the merchant's own string; nil when the call failed.
    static func categorize(_ batch: [MerchantCategorizer.Item], model: String) async -> [MerchantCategorizer.RawAnswer]? {
        let ids = MerchantCategorizer.categoryIDs
        let format: JSONValue = [
            "type": "object",
            "properties": ["answers": ["type": "array", "items": [
                "type": "object",
                "properties": [
                    "number": ["type": "integer"],
                    "category": ["type": "string", "enum": .array(ids.map { .string($0) })],
                    "confidence": ["type": "string", "enum": ["high", "medium", "low"]],
                ],
                "required": ["number", "category", "confidence"],
            ]]],
            "required": ["answers"],
        ]
        let categories = ids.map { "\($0): \(MerchantCategorizer.definitions[$0] ?? "")" }.joined(separator: "\n")
        let system = """
        You assign a spending category to each merchant from a person's bank statement. Categories:
        \(categories)
        Use what you know about the brand first, then the bank's category, the typical amount and the account type. \
        Pick the closest category; use other when nothing fits. Confidence is high when you know the brand or the \
        name makes it plain, medium when it's a reasonable guess, low when you're unsure.
        """
        let lines = batch.enumerated().map { i, m in
            "\(i + 1). \(m.merchant) | bank: \(m.pfcDetailed) | typical: $\(m.typicalCents / 100) | account: \(m.accountType)"
        }.joined(separator: "\n")
        let prompt = "Categorize each merchant. Answer as {\"answers\": [{\"number\": 1, \"category\": \"dining\", \"confidence\": \"high\"}, ...]}, one entry per merchant.\n\(lines)"
        guard case .array(let list)? = await ask(model, system: system, prompt: prompt, format: format)?["answers"]
        else { return nil }
        return list.compactMap { entry in
            guard let n = entry["number"]?.int, let m = MerchantMatch.pick(number: n, in: batch),
                  let category = entry["category"]?.string else { return nil }
            return MerchantCategorizer.RawAnswer(merchant: m.merchant, categoryID: category,
                                                 confidence: entry["confidence"]?.string ?? "low")
        }
    }
}
