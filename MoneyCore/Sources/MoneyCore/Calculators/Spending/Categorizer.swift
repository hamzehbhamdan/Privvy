import Foundation

/// Output of the categorization pipeline.
public struct CategorizationResult: Sendable {
    /// Transaction id → category and where it came from. Every input transaction has an entry.
    public var assignments: [String: (CategoryID, CategorySource)]
    /// Normalized merchants that ended uncategorized or on a catch-all, for the on-device model (step 5).
    public var needsModel: [String]

    public init(assignments: [String: (CategoryID, CategorySource)] = [:], needsModel: [String] = []) {
        self.assignments = assignments
        self.needsModel = needsModel
    }
}

/// First match wins (SPEC 7.3): the category the user set on the row, rule, merchant map, Plaid mapping, (model),
/// uncategorized. This is the only place that decides the order (DECISIONS.md, "One source per money rule").
public enum Categorizer {
    /// Hook for custom income detection (for example contractor deposits that Plaid files under TRANSFER_IN).
    /// Consulted before the Plaid mapping; return nil to fall through.
    public typealias IncomeHook = @Sendable (Transaction) -> CategoryID?

    /// Runs the pipeline over `txns`.
    public static func categorize(_ txns: [Transaction], rules: [Rule], merchantMap: [MerchantMapping],
                                  incomeHook: IncomeHook? = nil,
                                  liabilityAccountIDs: Set<String> = []) -> CategorizationResult {
        let ordered = order(rules).map { PreparedRule(rule: $0, merchant: MerchantNormalizer.normalize($0.matchValue)) }
        var map: [String: CategoryID] = [:]
        for m in merchantMap { map[m.normalizedMerchant] = m.categoryID }

        var assignments: [String: (CategoryID, CategorySource)] = [:]
        var needsModel: Set<String> = []
        for t in txns {
            if let user = t.userCategoryID {
                assignments[t.id] = (user, .user)
                continue
            }
            let merchant = MerchantNormalizer.normalize(t)
            if let rule = ordered.first(where: { matches($0.rule, t, merchant: merchant, want: $0.merchant) }) {
                assignments[t.id] = (rule.rule.categoryID, .rule)
            } else if let mapped = map[merchant] {
                assignments[t.id] = (mapped, .merchantMap)
            } else if t.pfcPrimary == nil, CategoryMap.category(for: t) == nil,
                      let c = TransferKeywords.category(for: t, onLiabilityAccount: liabilityAccountIDs.contains(t.accountID)) {
                // Imported statement rows carry no Plaid category: payment and transfer wording files them
                // under Card payments / Transfers so they stay out of spending and can be matched.
                assignments[t.id] = (c, .rule)
            } else if let hooked = incomeHook?(t) {
                assignments[t.id] = (hooked, .plaid)
            } else if let c = CategoryMap.category(for: t) {
                assignments[t.id] = (c, .plaid)
                if CategoryMap.isCatchAll(detailed: t.pfcDetailed, primary: t.pfcPrimary) { needsModel.insert(merchant) }
            } else {
                assignments[t.id] = (.uncategorized, .none)
                needsModel.insert(merchant)
            }
        }
        return CategorizationResult(assignments: assignments, needsModel: needsModel.sorted())
    }

    /// Builds the "Always for this merchant" rule. Lower priority number wins, so these beat default rules.
    public static func ruleForAlways(merchant: String, category: CategoryID, priority: Int = 50) -> Rule {
        Rule(matchKind: .merchantEquals, matchValue: MerchantNormalizer.normalize(merchant),
             categoryID: category, priority: priority)
    }

    /// "Always for this merchant" for a specific transaction.
    public static func ruleForAlways(_ txn: Transaction, category: CategoryID, priority: Int = 50) -> Rule {
        Rule(matchKind: .merchantEquals, matchValue: MerchantNormalizer.normalize(txn),
             categoryID: category, priority: priority)
    }

    /// The order rules are tried in, first match winning: lower priority number first, and between equal priorities
    /// the one with the lower id, so the order never depends on how the rules were listed or fetched.
    public static func order(_ rules: [Rule]) -> [Rule] {
        rules.sorted { ($0.priority, $0.id.uuidString) < ($1.priority, $1.id.uuidString) }
    }

    /// The rule that categorizes `t` (`order`), if any. The row's hand-set category, when it has one, still wins over it.
    public static func winningRule(_ rules: [Rule], for t: Transaction, merchant: String? = nil) -> Rule? {
        winningRule(inOrder: order(rules), for: t, merchant: merchant)
    }

    /// `winningRule` over rules already in `order`, for asking about many rows without sorting for each.
    public static func winningRule(inOrder rules: [Rule], for t: Transaction, merchant: String? = nil) -> Rule? {
        let merchant = merchant ?? MerchantNormalizer.normalize(t)
        return rules.first { matches($0, t, merchant: merchant) }
    }

    /// A rule with its merchant text normalized once, so it isn't redone for every transaction.
    private struct PreparedRule {
        var rule: Rule
        var merchant: String
    }

    /// Whether one rule matches a transaction.
    public static func matches(_ rule: Rule, _ t: Transaction, merchant: String? = nil) -> Bool {
        matches(rule, t, merchant: merchant, want: nil)
    }

    /// `want` is the rule's normalized merchant text when the caller already has it.
    private static func matches(_ rule: Rule, _ t: Transaction, merchant: String?, want prepared: String?) -> Bool {
        switch rule.matchKind {
        case .merchantEquals:
            let want = prepared ?? MerchantNormalizer.normalize(rule.matchValue)
            return !want.isEmpty && (merchant ?? MerchantNormalizer.normalize(t)) == want
        case .merchantContains:
            let want = prepared ?? MerchantNormalizer.normalize(rule.matchValue)
            return !want.isEmpty && (merchant ?? MerchantNormalizer.normalize(t)).contains(want)
        case .pfcDetailed:
            return t.pfcDetailed?.uppercased() == rule.matchValue.uppercased()
        case .amountRange:
            guard let range = parseAmountRange(rule.matchValue) else { return false }
            return range.contains(t.amountCents)
        case .account:
            return t.accountID == rule.matchValue
        }
    }

    /// Parses "min...max" (cents, inclusive, either order, negatives allowed).
    public static func parseAmountRange(_ text: String) -> ClosedRange<Cents>? {
        let parts = text.components(separatedBy: "...")
        guard parts.count == 2,
              let a = Cents(parts[0].trimmingCharacters(in: .whitespaces)),
              let b = Cents(parts[1].trimmingCharacters(in: .whitespaces)) else { return nil }
        return min(a, b)...max(a, b)
    }
}
