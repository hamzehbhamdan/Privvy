import Foundation

/// Default priorities. Lower wins (spec 7.3). More specific rules get lower numbers so they beat broad ones:
/// "uber eats" (contains) outranks "uber" (contains), and any exact merchant outranks both.
public enum RulePriority {
    public static func suggested(kind: RuleMatchKind, value: String) -> Int {
        switch kind {
        case .merchantEquals: 50
        case .merchantContains: max(51, 70 - MerchantNormalizer.normalize(value).count)
        case .amountRange: 80
        case .pfcDetailed: 85
        case .account: 90
        }
    }
}

/// What a rule would do to the current transactions.
public struct RuleImpact: Hashable, Sendable {
    /// Rows the rule's condition matches.
    public var matched: Int
    /// Matched rows whose category would change: not set by hand, not won by a stronger rule, and not already in
    /// the rule's category.
    public var changed: Int
    /// Matched rows that a stronger existing rule keeps.
    public var shadowed: Int
    /// Matched rows the person categorized by hand, which keep that category.
    public var handSet: Int
    /// Up to five matched rows, newest first.
    public var samples: [Transaction]
}

public enum RulePreview {
    /// `existing` are the saved rules; a rule with the same id as `rule` is ignored (editing). Which rule wins a row is
    /// `Categorizer`'s answer over the rules as they'd be saved, so the preview counts what saving does.
    public static func impact(of rule: Rule, rows: [ClassifiedTransaction], existing: [Rule]) -> RuleImpact {
        let saved = Categorizer.order(existing.filter { $0.id != rule.id } + [rule])
        var matched = 0, changed = 0, shadowed = 0, handSet = 0
        var samples: [ClassifiedTransaction] = []
        for r in rows {
            let merchant = MerchantNormalizer.normalize(r.txn)
            guard Categorizer.matches(rule, r.txn, merchant: merchant) else { continue }
            matched += 1
            samples.append(r)
            if r.txn.userCategoryID != nil {
                handSet += 1
            } else if Categorizer.winningRule(inOrder: saved, for: r.txn, merchant: merchant)?.id != rule.id {
                shadowed += 1
            } else if r.categoryID != rule.categoryID {
                changed += 1
            }
        }
        let newest = samples.sorted { ($0.txn.day, $0.txn.id) > ($1.txn.day, $1.txn.id) }.prefix(5).map(\.txn)
        return RuleImpact(matched: matched, changed: changed, shadowed: shadowed, handSet: handSet, samples: Array(newest))
    }
}

/// Plain-language text for a rule's condition.
public enum RuleDescriber {
    public static func condition(_ rule: Rule, accountName: (String) -> String) -> String {
        switch rule.matchKind {
        case .merchantEquals: "Merchant is \u{201C}\(rule.matchValue)\u{201D}"
        case .merchantContains: "Merchant contains \u{201C}\(rule.matchValue)\u{201D}"
        case .pfcDetailed: "Bank category is \(pfcLabel(rule.matchValue))"
        case .amountRange:
            if let r = Categorizer.parseAmountRange(rule.matchValue) {
                amountLabel(r)
            } else {
                "Amount (unreadable range)"
            }
        case .account: "Account is \(accountName(rule.matchValue))"
        }
    }

    /// Open-ended ranges read as "over" / "under"; the validator stores a missing top as $1,000,000.
    static func amountLabel(_ r: ClosedRange<Cents>) -> String {
        let openTop = r.upperBound >= 100_000_000
        switch (r.lowerBound, openTop) {
        case (0, true): return "Any amount"
        case (let lo, true) where lo % 100 == 1: return "Amount over \(MoneyFormat.string(lo - 1))"
        case (let lo, true): return "Amount \(MoneyFormat.string(lo)) or more"
        case (0, false) where r.upperBound % 100 == 99: return "Amount under \(MoneyFormat.string(r.upperBound + 1))"
        case (0, false): return "Amount up to \(MoneyFormat.string(r.upperBound))"
        default: return "Amount from \(MoneyFormat.string(r.lowerBound)) to \(MoneyFormat.string(r.upperBound))"
        }
    }

    /// "FOOD_AND_DRINK_COFFEE" → "Food and drink coffee".
    public static func pfcLabel(_ raw: String) -> String {
        let words = raw.lowercased().split(separator: "_").joined(separator: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }
}

/// "You moved Trader Joe's to Groceries 3 times. Always?"
public struct RuleSuggestion: Identifiable, Hashable, Sendable {
    public var id: String { rule.matchValue }
    public var rule: Rule
    /// Display name of the merchant.
    public var merchantName: String
    /// How many rows you changed by hand.
    public var count: Int
}

public enum RuleSuggester {
    /// Merchants you recategorized by hand at least `minCount` times, always to the same category,
    /// that no rule covers yet.
    public static func suggest(transactions: [Transaction], rules: [Rule], minCount: Int = 2) -> [RuleSuggestion] {
        var byMerchant: [String: (cats: [CategoryID: Int], name: String, sample: Transaction)] = [:]
        for t in transactions {
            guard let user = t.userCategoryID else { continue }
            let key = MerchantNormalizer.normalize(t)
            guard !key.isEmpty else { continue }
            var e = byMerchant[key] ?? ([:], t.displayMerchant, t)
            e.cats[user, default: 0] += 1
            byMerchant[key] = e
        }
        var out: [RuleSuggestion] = []
        for (key, e) in byMerchant {
            guard e.cats.count == 1, let (cat, n) = e.cats.first, n >= minCount else { continue }
            if rules.contains(where: { Categorizer.matches($0, e.sample, merchant: key) }) { continue }
            let rule = Rule(matchKind: .merchantEquals, matchValue: key, categoryID: cat,
                            priority: RulePriority.suggested(kind: .merchantEquals, value: key))
            out.append(RuleSuggestion(rule: rule, merchantName: e.name, count: n))
        }
        return out.sorted { ($0.count, $1.merchantName) > ($1.count, $0.merchantName) }
    }
}

/// Checks a rule proposed by the on-device model (or typed by hand) before it can be saved.
public enum RuleValidator {
    /// Kinds the model may propose, mapped to stored kinds.
    public static let modelKinds: [String: RuleMatchKind] = [
        "merchantIs": .merchantEquals, "merchantContains": .merchantContains, "amountBetween": .amountRange,
    ]

    /// Returns a ready-to-save rule, or nil when the proposal is unusable.
    /// - merchant kinds: the value is normalized and must have at least 2 characters.
    /// - amount: at least one bound, neither negative (no upper bound is $1,000,000); stored in cents as "min...max"
    ///   (Plaid sign, money out).
    /// - category must be a known, assignable category.
    public static func make(kind: RuleMatchKind, value: String, minCents: Cents? = nil, maxCents: Cents? = nil,
                            categoryID: CategoryID, categories: [Category], existing: [Rule] = []) -> Rule? {
        guard categoryID != .uncategorized, categories.contains(where: { $0.id == categoryID }) else { return nil }
        let matchValue: String
        switch kind {
        case .merchantEquals, .merchantContains:
            let v = MerchantNormalizer.normalize(value)
            guard v.count >= 2 else { return nil }
            matchValue = v
        case .amountRange:
            guard minCents != nil || maxCents != nil else { return nil }
            let lo = minCents ?? 0, hi = maxCents ?? 100_000_000
            guard lo >= 0, hi >= 0 else { return nil }
            matchValue = "\(min(lo, hi))...\(max(lo, hi))"
        case .pfcDetailed:
            let v = value.uppercased().trimmingCharacters(in: .whitespaces)
            guard CategoryMap.category(detailed: v) != nil else { return nil }
            matchValue = v
        case .account:
            let v = value.trimmingCharacters(in: .whitespaces)
            guard !v.isEmpty else { return nil }
            matchValue = v
        }
        if existing.contains(where: { $0.matchKind == kind && $0.matchValue == matchValue && $0.categoryID == categoryID }) {
            return nil
        }
        return Rule(matchKind: kind, matchValue: matchValue, categoryID: categoryID,
                    priority: RulePriority.suggested(kind: kind, value: matchValue))
    }

    /// A rule a model proposed, its amount bounds dollars written as numbers (`Cents(dollars:)`). A bound nothing can
    /// count makes no rule.
    public static func make(kind: RuleMatchKind, value: String, minDollars: Double?, maxDollars: Double?,
                            categoryID: CategoryID, categories: [Category], existing: [Rule] = []) -> Rule? {
        let lo = minDollars.map { Cents(dollars: $0) }, hi = maxDollars.map { Cents(dollars: $0) }
        guard lo != .some(nil), hi != .some(nil) else { return nil }
        return make(kind: kind, value: value, minCents: lo ?? nil, maxCents: hi ?? nil, categoryID: categoryID,
                    categories: categories, existing: existing)
    }

    /// A rule typed in the rule editor, its amount bounds as typed (`Cents(dollars:)`). An empty field is no bound; a
    /// field that isn't an amount makes no rule, so a typo never saves as "no limit".
    public static func make(kind: RuleMatchKind, value: String, minText: String, maxText: String,
                            categoryID: CategoryID, categories: [Category], existing: [Rule] = []) -> Rule? {
        let lo = minText.trimmingCharacters(in: .whitespaces), hi = maxText.trimmingCharacters(in: .whitespaces)
        let a = Cents(dollars: lo), b = Cents(dollars: hi)
        guard kind != .amountRange || ((lo.isEmpty || a != nil) && (hi.isEmpty || b != nil)) else { return nil }
        return make(kind: kind, value: value, minCents: a, maxCents: b, categoryID: categoryID, categories: categories,
                    existing: existing)
    }
}

/// Reads amount rules ("anything over $2,000 is household") straight from a request, without the model.
/// Amounts are where a small model slips, and the search parser already reads them exactly.
/// Clauses are split on commas, semicolons and new lines; a clause becomes a rule only when it has an amount,
/// exactly one category and no merchant words.
public enum RuleClauseParser {
    public static func amountRules(in request: String, today: DayKey, categories: [Category],
                                   existing: [Rule] = []) -> [Rule] {
        var out: [Rule] = []
        for clause in request.split(whereSeparator: { ",;\n".contains($0) }) {
            let q = QueryParser.parse(String(clause), today: today, categories: categories)
            guard q.minCents != nil || q.maxCents != nil, q.text.isEmpty, q.categoryIDs.count == 1,
                  let rule = RuleValidator.make(kind: .amountRange, value: "", minCents: q.minCents, maxCents: q.maxCents,
                                                categoryID: q.categoryIDs[0], categories: categories,
                                                existing: existing + out) else { continue }
            out.append(rule)
        }
        return out
    }
}
