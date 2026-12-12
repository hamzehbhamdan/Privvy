import Foundation
import FoundationModels
import MoneyCore

/// One merchant's model answer (spec 8.2).
@Generable
struct MerchantAnswer {
    @Guide(description: "The merchant string exactly as given in the input")
    var merchant: String
    @Guide(description: "The closest category id", .anyOf(MerchantCategorizer.categoryIDs))
    var categoryID: String
    @Guide(description: "How sure you are", .anyOf(["high", "medium", "low"]))
    var confidence: String
}

@Generable
struct MerchantBatchAnswer {
    @Guide(description: "One answer per input merchant, in the same order")
    var answers: [MerchantAnswer]
}

/// Categorizes unknown merchants with the on-device model, in batches of at most 25.
///
/// Wiring (AppModel): `let r = await MerchantCategorizer.categorize(merchants: needsModelMerchants, ledger: ledger)`,
/// then `await saveMerchantMappings(r.apply, to: session)`; show `r.review` in a review queue (they carry `.low` confidence
/// and are not meant to be saved as-is).
enum MerchantCategorizer {
    static let batchSize = 25
    static let maxBatches = 4

    /// Assignable ids: spending categories except "uncategorized" (seed, spec 7.3).
    static let categoryIDs: [String] = Category.seed
        .filter { $0.kind == .spending && $0.id != .uncategorized }.map { $0.id.rawValue }

    static let definitions: [String: String] = [
        "household": "rent, utilities, internet, phone, home supplies",
        "dining": "restaurants, cafes, bars, coffee, delivery",
        "groceries": "supermarkets and food stores",
        "shopping": "clothes, general retail, online marketplaces",
        "fitness": "gym, salon, barber, personal care",
        "software": "AI tools, apps, software subscriptions",
        "work": "reimbursable work expenses",
        "entertainment": "streaming, games, events, movies",
        "travel": "flights, hotels, trips",
        "transport": "gas, rideshare, transit, parking, car costs",
        "health": "doctor, pharmacy, insurance",
        "tech": "electronics and devices",
        "gifts": "gifts, donations, other people",
        "other": "anything that fits nowhere else",
    ]

    struct Item: Sendable, Equatable {
        var merchant: String
        var pfcDetailed: String
        var typicalCents: Cents
        var accountType: String
    }

    struct RawAnswer: Sendable {
        var merchant: String
        var categoryID: String
        var confidence: String
    }

    /// With `.ollama`, the person's own model sorts every merchant given (no batch limit), and `progress` hears how
    /// many are done after each batch. The caller loads the model first (`OllamaRuntime.prepare`).
    static func categorize(merchants: [String], ledger: Ledger, engine: AIEngine = .apple,
                           progress: @MainActor (Int, Int) -> Void = { _, _ in }) async -> (apply: [MerchantMapping], review: [MerchantMapping]) {
        guard engine.isOllama || AIAvailability.isAvailable else { return ([], []) }
        let unique = Array(Set(merchants)).sorted()
        // Normalizing every transaction takes a while on a big ledger, so it runs off the main actor.
        let items = await Task.detached(priority: .utility) { buildItems(merchants: unique, ledger: ledger) }.value
        let size = engine.isOllama ? OllamaSorting.categorizeBatch : batchSize
        let batches = stride(from: 0, to: items.count, by: size).prefix(engine.isOllama ? .max : maxBatches).map {
            Array(items[$0..<min($0 + size, items.count)])
        }
        var apply: [MerchantMapping] = [], review: [MerchantMapping] = []
        var done = 0
        for batch in batches {
            let answers: [RawAnswer]?
            switch engine {
            case .apple: answers = await run(batch: batch)
            case .ollama(let model): answers = await OllamaSorting.categorize(batch, model: model)
            }
            done += batch.count
            await progress(done, items.count)
            guard let answers else { continue }
            let (a, r) = interpret(answers: answers, batch: batch, now: Date())
            apply += a
            review += r
        }
        return (apply, review)
    }

    /// Pure: turns raw model answers into mappings. Unknown ids and merchants that were not asked are dropped.
    static func interpret(answers: [RawAnswer], batch: [Item], now: Date) -> (apply: [MerchantMapping], review: [MerchantMapping]) {
        let known = Set(categoryIDs), asked = Set(batch.map(\.merchant))
        var apply: [MerchantMapping] = [], review: [MerchantMapping] = []
        var seen = Set<String>()
        for a in answers {
            guard asked.contains(a.merchant), known.contains(a.categoryID), seen.insert(a.merchant).inserted else { continue }
            let conf = Confidence(rawValue: a.confidence) ?? .low
            let m = MerchantMapping(normalizedMerchant: a.merchant, categoryID: CategoryID(a.categoryID),
                                    source: .model, confidence: conf, updatedAt: now)
            if conf == .low { review.append(m) } else { apply.append(m) }
        }
        return (apply, review)
    }

    static func buildItems(merchants: [String], ledger: Ledger) -> [Item] {
        let wanted = Set(merchants)
        let kinds = Dictionary(ledger.accounts.map { ($0.id, $0.kind.rawValue) }, uniquingKeysWith: { a, _ in a })
        var amounts: [String: [Cents]] = [:], pfc: [String: String] = [:], acct: [String: String] = [:]
        for t in ledger.transactions {
            let key = MerchantNormalizer.normalize(t)
            guard wanted.contains(key) else { continue }
            amounts[key, default: []].append(abs(t.amountCents))
            if pfc[key] == nil, let d = t.pfcDetailed { pfc[key] = d }
            if acct[key] == nil { acct[key] = kinds[t.accountID] }
        }
        return merchants.map { m in
            let sorted = (amounts[m] ?? []).sorted()
            return Item(merchant: m, pfcDetailed: pfc[m] ?? "unknown",
                        typicalCents: sorted.isEmpty ? 0 : sorted[sorted.count / 2], accountType: acct[m] ?? "unknown")
        }
    }

    private static var instructions: String {
        let list = categoryIDs.map { "\($0): \(definitions[$0] ?? "")" }.joined(separator: "\n")
        return """
        You assign a spending category to each merchant. Categories:
        \(list)
        Pick the closest category; use other when unsure. Answer once per merchant, copying the merchant string exactly.
        """
    }

    private static func run(batch: [Item]) async -> [RawAnswer]? {
        let session = LanguageModelSession(instructions: instructions)   // new session per batch
        let lines = batch.map {
            "- \($0.merchant) | plaid: \($0.pfcDetailed) | typical: $\($0.typicalCents / 100) | account: \($0.accountType)"
        }.joined(separator: "\n")
        do {
            let r = try await session.respond(to: "Categorize these merchants:\n\(lines)", generating: MerchantBatchAnswer.self,
                                              options: GenerationOptions(temperature: 0))
            return r.content.answers.map { RawAnswer(merchant: $0.merchant, categoryID: $0.categoryID, confidence: $0.confidence) }
        } catch {
            return nil
        }
    }
}
