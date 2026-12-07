import Foundation
import FoundationModels
import MoneyCore

@Generable
struct RuleProposal {
    @Guide(description: "merchantIs: the merchant name is exactly the value. merchantContains: the merchant name contains the value. amountBetween: the amount is in a dollar range.",
           .anyOf(["merchantIs", "merchantContains", "amountBetween"]))
    var kind: String
    @Guide(description: "The merchant text, lowercase. Empty for amountBetween.")
    var value: String
    @Guide(description: "Smallest amount in dollars for amountBetween, otherwise null")
    var minDollars: Double?
    @Guide(description: "Largest amount in dollars for amountBetween, otherwise null")
    var maxDollars: Double?
    @Guide(description: "Category id", .anyOf(RuleDrafter.categoryIDs))
    var categoryID: String
}

@Generable
struct RuleProposals {
    @Guide(description: "One rule per merchant or amount the request mentions, at most 6")
    var rules: [RuleProposal]
}

/// Drafts categorization rules from a sentence such as "Uber Eats is dining, other Uber rides are transport".
/// Drafts are only proposals: the user sees what each would change and saves the ones they want.
enum RuleDrafter {
    static let categoryIDs: [String] = Category.seed.filter { $0.id != .uncategorized }.map(\.id.rawValue)

    enum Failure: Error { case unavailable(String), noRules, failed }

    static func draft(_ request: String, insights: Insights) async -> Result<[Rule], Failure> {
        if let reason = AIAvailability.unavailableReason { return .failure(.unavailable(reason)) }
        let ledger = insights.ledger
        let cats = ledger.categories.filter { $0.id != .uncategorized }
            .map { "\($0.id.rawValue): \($0.name)" }.joined(separator: "; ")
        let nearby = knownMerchants(near: request, insights: insights)
        var instructions = """
        You write categorization rules for a personal finance app. Categories (id: name): \(cats).
        Make one rule per merchant or amount the user mentions. Prefer merchantContains with the shortest text that \
        identifies the merchant. Use merchantIs only for an exact merchant from the known list. Do not invent merchants.
        """
        if !nearby.isEmpty { instructions += "\nKnown merchants that may be relevant: \(nearby.joined(separator: "; "))." }
        // Amount clauses come from the parser, which reads amounts exactly; the model handles merchants.
        let parsed = RuleClauseParser.amountRules(in: request, today: insights.today, categories: ledger.categories,
                                                  existing: ledger.rules)
        let session = LanguageModelSession(instructions: instructions)
        do {
            let r = try await session.respond(to: request, generating: RuleProposals.self,
                                              options: GenerationOptions(temperature: 0))
            var out = parsed
            for p in r.content.rules.prefix(6) where out.count < 6 {
                guard let kind = RuleValidator.modelKinds[p.kind], !(kind == .amountRange && !parsed.isEmpty),
                      let rule = RuleValidator.make(kind: kind, value: p.value, minDollars: p.minDollars, maxDollars: p.maxDollars,
                                                    categoryID: CategoryID(p.categoryID), categories: ledger.categories,
                                                    existing: ledger.rules + out) else { continue }
                out.append(rule)
            }
            return out.isEmpty ? .failure(.noRules) : .success(out)
        } catch {
            return parsed.isEmpty ? .failure(.failed) : .success(parsed)
        }
    }

    /// Up to 30 of the user's merchant names that share a word with the request. Short strings only (spec 8.1).
    static func knownMerchants(near request: String, insights: Insights) -> [String] {
        let words = Set(TransactionQuery(text: request).words.filter { $0.count >= 3 })
        guard !words.isEmpty else { return [] }
        var seen = Set<String>(), out: [String] = []
        for r in insights.summary.rows {
            let key = MerchantNormalizer.normalize(r.txn)
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            if key.split(separator: " ").contains(where: { w in words.contains { w.hasPrefix($0) } }) { out.append(key) }
            if out.count == 30 { break }
        }
        return out
    }
}
