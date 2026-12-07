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

/// Spec 7.3: first match wins. Rule, user override, merchant map, Plaid mapping, (model), uncategorized.
public enum Categorizer {
    /// Hook for custom income detection (for example contractor deposits that Plaid files under TRANSFER_IN).
    /// Consulted before the Plaid mapping; return nil to fall through.
    public typealias IncomeHook = @Sendable (Transaction) -> CategoryID?

    /// Runs the pipeline over `txns`.
    public static func categorize(_ txns: [Transaction], rules: [Rule], merchantMap: [MerchantMapping],
                                  incomeHook: IncomeHook? = nil,
                                  liabilityAccountIDs: Set<String> = []) -> CategorizationResult {
        let ordered = rules.enumerated()
            .sorted { ($0.element.priority, $0.offset) < ($1.element.priority, $1.offset) }
            .map(\.element)
        var map: [String: CategoryID] = [:]
        for m in merchantMap { map[m.normalizedMerchant] = m.categoryID }

        var assignments: [String: (CategoryID, CategorySource)] = [:]
        var needsModel: Set<String> = []
        for t in txns {
            let merchant = MerchantNormalizer.normalize(t)
            if let rule = ordered.first(where: { matches($0, t, merchant: merchant) }) {
                assignments[t.id] = (rule.categoryID, .rule)
            } else if let user = t.userCategoryID {
                assignments[t.id] = (user, .user)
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

    /// Whether one rule matches a transaction.
    public static func matches(_ rule: Rule, _ t: Transaction, merchant: String? = nil) -> Bool {
        switch rule.matchKind {
        case .merchantEquals:
            let want = MerchantNormalizer.normalize(rule.matchValue)
            return !want.isEmpty && (merchant ?? MerchantNormalizer.normalize(t)) == want
        case .merchantContains:
            let want = MerchantNormalizer.normalize(rule.matchValue)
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
