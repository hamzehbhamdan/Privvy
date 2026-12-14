import Foundation

/// A merchant someone spent at, as a candidate for a question like "how much did I spend on coffee?".
public struct MerchantCandidate: Sendable, Hashable {
    /// `MerchantNormalizer` key, the same for every row of this merchant.
    public var key: String
    /// The name as the transaction list shows it ("Starbucks").
    public var name: String
    /// Plaid's detailed category, when the bank sent one (FOOD_AND_DRINK_COFFEE).
    public var plaidCategory: String?
    public var count: Int
    public var cents: Cents

    public init(key: String, name: String, plaidCategory: String? = nil, count: Int = 1, cents: Cents = 0) {
        self.key = key; self.name = name; self.plaidCategory = plaidCategory; self.count = count; self.cents = cents
    }

    /// Plaid's category in words: FOOD_AND_DRINK_COFFEE is "food and drink: coffee".
    public var categoryWords: String? {
        guard let p = plaidCategory?.uppercased(), !p.isEmpty else { return nil }
        for primary in MerchantMatch.plaidPrimaries where p.hasPrefix(primary + "_") {
            let rest = p.dropFirst(primary.count + 1).replacingOccurrences(of: "_", with: " ").lowercased()
            return primary.replacingOccurrences(of: "_", with: " ").lowercased() + ": " + rest
        }
        return p.replacingOccurrences(of: "_", with: " ").lowercased()
    }
}

/// Which merchants a phrase like "coffee", "gas" or "Starbucks" covers. The on-device model decides (see the app's
/// `MerchantMatcher`); this holds what works without it: the cache of its answers and a plain reading for when
/// there's no model.
public enum MerchantMatch {
    static let plaidPrimaries = [
        "FOOD_AND_DRINK", "GENERAL_MERCHANDISE", "TRANSPORTATION", "ENTERTAINMENT", "MEDICAL", "PERSONAL_CARE",
        "RENT_AND_UTILITIES", "HOME_IMPROVEMENT", "TRAVEL", "TRANSFER_OUT", "TRANSFER_IN", "GENERAL_SERVICES",
        "GOVERNMENT_AND_NON_PROFIT", "LOAN_PAYMENTS", "BANK_FEES", "INCOME",
    ]

    /// Lowercase words, apostrophes dropped: "Peet's Coffee #12" is "peets coffee 12".
    public static func words(_ s: String) -> [String] {
        s.lowercased().replacingOccurrences(of: "\u{2019}", with: "").replacingOccurrences(of: "'", with: "")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// The cache key for a phrase: "Coffee shops" and "coffee shop" are the same question.
    public static func key(_ phrase: String) -> String { words(phrase).map(singular).joined(separator: " ") }

    static func singular(_ w: String) -> String {
        if w.count > 4, w.hasSuffix("ies") { return String(w.dropLast(3)) + "y" }
        if w.count > 3, w.hasSuffix("s"), !w.hasSuffix("ss") { return String(w.dropLast()) }
        return w
    }

    /// Without the model: a merchant matches when its name contains the phrase as whole words ("coffee" in
    /// "Corner Bean Coffee"), or Plaid filed it under a category with that name ("coffee" for
    /// FOOD_AND_DRINK_COFFEE, "gas" for TRANSPORTATION_GAS). Brands that don't say what they sell are missed.
    public static func plain(_ phrase: String, in candidates: [MerchantCandidate]) -> Set<String> {
        let p = key(phrase)
        guard !p.isEmpty else { return [] }
        return Set(candidates.filter { c in
            if (" " + key(c.name) + " ").contains(" \(p) ") { return true }
            guard let detail = c.categoryWords?.split(separator: ":").last else { return false }
            return key(String(detail)) == p
        }.map(\.key))
    }

    /// The list a model is asked about, one merchant per line, with what kind of place it is when that's known
    /// and Plaid's category when the bank sent one: "1. Starbucks (coffee shop) - food and drink: coffee".
    public static func numberedList(_ batch: [MerchantCandidate], kinds: [String: String] = [:]) -> String {
        batch.enumerated().map { i, c in
            "\(i + 1). \(c.name)" + (kinds[c.key].map { " (\($0))" } ?? "") + (c.categoryWords.map { " - \($0)" } ?? "")
        }.joined(separator: "\n")
    }

    /// The batch entry a model's number refers to, counting from 1 as `numberedList` does. Nil for any other number,
    /// `Int.min` included.
    public static func pick<T>(number n: Int, in batch: [T]) -> T? {
        n >= 1 && n <= batch.count ? batch[n - 1] : nil
    }

    /// The batch entry a model's copy of a name refers to: "Starbucks", "3. Starbucks", "starbucks",
    /// "Starbucks - food and drink: coffee", "Starbucks (coffee shop)". Nil when it names none of them.
    public static func pick(named raw: String, in batch: [MerchantCandidate]) -> MerchantCandidate? {
        var name = raw.trimmingCharacters(in: .whitespaces)
        if let r = name.range(of: #"^\d+[.)]\s*"#, options: .regularExpression) { name.removeSubrange(r) }
        if let r = name.range(of: " - ") { name = String(name[..<r.lowerBound]) }
        if let r = name.range(of: " (") { name = String(name[..<r.lowerBound]) }
        let k = key(name)
        guard !k.isEmpty else { return nil }
        return batch.first { key($0.name) == k }
    }

    /// True when the merchant's name has the phrase as whole words: "peets" in "PEETS #10432", "uber" in
    /// "UBER *TRIP". Uses the name as shown and the normalized key (card-processor prefixes and store numbers gone).
    public static func inName(_ phrase: String, _ c: MerchantCandidate) -> Bool {
        let p = key(phrase)
        guard !p.isEmpty else { return false }
        return [c.name, c.key].contains { (" " + key($0) + " ").contains(" \(p) ") }
    }

    /// Whether a phrase names one business ("Starbucks", "Peet's", "Uber") rather than a kind of purchase ("coffee",
    /// "gas", "eating out"). Decided from the person's own merchants, without asking the model (which mixes the two
    /// up, see DECISIONS.md):
    /// - a kind of purchase is what some merchant *is*: the phrase is in what kind of place it is ("coffee shop") or
    ///   in Plaid's category ("food and drink: coffee");
    /// - a business is in merchant names and nowhere in those descriptions. Only when every merchant with it in its
    ///   name has a description or category, so "coffee" in "Corner Bean Coffee" is never mistaken for a name;
    /// - a business they've never bought from counts only when written as a name (`capitalized`, "Starbucks").
    /// `kinds` is merchant key -> what kind of place it is (`MerchantMatchCache.kinds`).
    public static func namesBusiness(_ phrase: String, capitalized: Bool, merchants: [MerchantCandidate],
                                     kinds: [String: String]) -> Bool {
        let p = key(phrase)
        guard !p.isEmpty else { return false }
        func has(_ text: String?) -> Bool { text.map { (" " + key($0) + " ").contains(" \(p) ") } ?? false }
        if merchants.contains(where: { has($0.categoryWords) || has(kinds[$0.key]) }) { return false }
        let named = merchants.filter { inName(phrase, $0) }
        if !named.isEmpty { return named.allSatisfy { kinds[$0.key] != nil || $0.categoryWords != nil } }
        return capitalized
    }

    /// True when the phrase names the store itself ("Starbucks"), so a sentence says "at Starbucks", not "on".
    public static func namesStore(_ phrase: String, _ matched: [MerchantCandidate]) -> Bool {
        let p = key(phrase)
        guard !p.isEmpty, !matched.isEmpty else { return false }
        return matched.allSatisfy { (key($0.name) + " ").hasPrefix(p + " ") }
    }
}

/// Which merchants a phrase covers for one question, and how sure the app can be about it.
public struct PhraseMatch: Sendable, Equatable {
    /// Merchants counted: the person's own list when they reviewed this phrase, otherwise the model's picks
    /// (or, without the model, merchants whose name or Plaid category says it).
    public var counted: Set<String>
    /// After a review: places that look like a match but aren't on the person's list yet (new merchants, usually).
    /// They're mentioned, never added to the total.
    public var suggested: Set<String>
    /// True when the person reviewed this phrase, so `counted` is exactly their list.
    public var reviewed: Bool
    /// True when the phrase names a business and `counted` is the merchants with that name
    /// (`MerchantMatch.namesBusiness`): a rule, not the model's guess.
    public var byName: Bool
    /// True when a model said yes or no for at least one of the merchants considered. False when the places were
    /// picked by words alone (no model, or none had judged them yet).
    public var byModel: Bool

    /// Whether an answer can state the total plainly: the person's own list, or a business by its name.
    /// Otherwise the merchants are the model's guess and the answer says so.
    public var certain: Bool { reviewed || byName }

    public init(counted: Set<String> = [], suggested: Set<String> = [], reviewed: Bool = false, byName: Bool = false,
                byModel: Bool = false) {
        self.counted = counted; self.suggested = suggested; self.reviewed = reviewed; self.byName = byName
        self.byModel = byModel
    }
}

/// What the app knows about which merchants a phrase covers:
/// - the person's own lists, per phrase ("coffee": these places count, these don't). These always win;
/// - the model's answers: what kind of place each merchant is ("coffee shop"), asked once with no question in mind,
///   and for each phrase which merchants it said match and which it said don't. A merchant is described once and
///   asked about once per phrase.
public struct MerchantMatchCache: Codable, Sendable, Equatable {
    /// merchant key -> what kind of place it is.
    public private(set) var kinds: [String: String] = [:]
    /// phrase key -> merchant key -> matches (the model's verdicts).
    public private(set) var verdicts: [String: [String: Bool]] = [:]
    /// phrase key -> merchant key -> counts (the person's own list).
    public private(set) var lists: [String: [String: Bool]] = [:]
    /// phrase key -> the phrase as the person wrote it ("Coffee"), for showing their lists.
    public private(set) var titles: [String: String] = [:]
    /// phrase key -> which model judged it, and merchant key -> which model described it ("apple",
    /// "ollama:gemma4:26b"). Missing means Apple Intelligence, which was the only model before these were kept.
    public private(set) var judges: [String: String] = [:]
    public private(set) var describers: [String: String] = [:]
    /// phrase key -> merchant key -> the day the model was asked about it and gave no verdict (the call failed, or
    /// the answer left it out). Not asked again for `retryAfterDays`; plain matching decides meanwhile.
    public private(set) var unanswered: [String: [String: DayKey]] = [:]

    /// Days before a merchant the model couldn't judge for a phrase is asked about again.
    public static let retryAfterDays = 7

    /// The model id for answers recorded before models were told apart.
    public static let appleModel = "apple"

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kinds = try c.decodeIfPresent([String: String].self, forKey: .kinds) ?? [:]
        verdicts = try c.decodeIfPresent([String: [String: Bool]].self, forKey: .verdicts) ?? [:]
        lists = try c.decodeIfPresent([String: [String: Bool]].self, forKey: .lists) ?? [:]
        titles = try c.decodeIfPresent([String: String].self, forKey: .titles) ?? [:]
        judges = try c.decodeIfPresent([String: String].self, forKey: .judges) ?? [:]
        describers = try c.decodeIfPresent([String: String].self, forKey: .describers) ?? [:]
        unanswered = try c.decodeIfPresent([String: [String: DayKey]].self, forKey: .unanswered) ?? [:]
    }

    // MARK: The model's answers

    /// Forgets the model's verdicts for a phrase so they can be asked again (by a stronger model, say). The
    /// person's own list for it stays.
    public mutating func clearVerdicts(_ phrase: String) {
        let p = MerchantMatch.key(phrase)
        verdicts[p] = nil
        judges[p] = nil
        unanswered[p] = nil
    }

    /// Forgets what kind of place these merchants are, so they're described again.
    public mutating func clearKinds(_ keys: [String]) {
        for k in keys { kinds[k] = nil; describers[k] = nil }
    }

    /// Which model judged a phrase's merchants.
    public func judge(of phrase: String) -> String { judges[MerchantMatch.key(phrase)] ?? Self.appleModel }

    /// Which model described a merchant.
    public func describer(of key: String) -> String { describers[key] ?? Self.appleModel }

    /// True when the model has given verdicts for this phrase.
    public func hasVerdicts(_ phrase: String) -> Bool { !(verdicts[MerchantMatch.key(phrase)] ?? [:]).isEmpty }

    /// Phrases the model has judged merchants for.
    public var judgedPhrases: [String] { Array(verdicts.keys) }

    /// Candidates with no description yet.
    public func undescribed(_ candidates: [MerchantCandidate]) -> [MerchantCandidate] {
        candidates.filter { kinds[$0.key] == nil }
    }

    /// Records what kind of place a merchant is: a few words, trimmed. Empty answers are ignored.
    public mutating func describe(_ key: String, as kind: String, by model: String = appleModel) {
        let k = kind.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !key.isEmpty, !k.isEmpty else { return }
        kinds[key] = String(k.prefix(40)).lowercased()
        if model == Self.appleModel { describers[key] = nil } else { describers[key] = model }
    }

    /// Candidates the model hasn't judged for this phrase yet. A reviewed phrase needs no verdict for merchants on
    /// the person's list. With `today`, the ones to ask about now: a merchant the model gave no verdict for in the
    /// last `retryAfterDays` is left out, so a phrase it can't judge costs one wait, not one per question.
    public func unjudged(_ phrase: String, _ candidates: [MerchantCandidate], today: DayKey? = nil) -> [MerchantCandidate] {
        let p = MerchantMatch.key(phrase)
        let known = verdicts[p] ?? [:], mine = lists[p] ?? [:]
        let waiting = today.map { t in (unanswered[p] ?? [:]).filter { $0.value.adding(days: Self.retryAfterDays) > t } } ?? [:]
        return candidates.filter { known[$0.key] == nil && mine[$0.key] == nil && waiting[$0.key] == nil }
    }

    /// Notes that the model was asked about these merchants for a phrase on `day` and gave no verdict.
    public mutating func noVerdict(_ phrase: String, _ keys: [String], on day: DayKey) {
        let p = MerchantMatch.key(phrase)
        guard !p.isEmpty else { return }
        for k in keys where verdicts[p]?[k] == nil { unanswered[p, default: [:]][k] = day }
    }

    /// Records the model's verdicts for one phrase: merchant key -> matches. Merchants it gave no verdict for
    /// stay unjudged.
    public mutating func record(_ phrase: String, _ answers: [String: Bool], by model: String = appleModel) {
        let p = MerchantMatch.key(phrase)
        guard !p.isEmpty, !answers.isEmpty else { return }
        verdicts[p, default: [:]].merge(answers) { _, new in new }
        for k in answers.keys { unanswered[p]?[k] = nil }
        if unanswered[p]?.isEmpty == true { unanswered[p] = nil }
        // The phrase keeps the name of the person's own model once it has judged it: Apple Intelligence (Siri, or a
        // question asked with Ollama off) only fills in merchants that are new since. Switching models judges again.
        if model != Self.appleModel { judges[p] = model }
    }

    // MARK: The person's lists

    /// Saves the person's decisions for a phrase: merchant key -> counts. Decisions about merchants not in
    /// `decisions` are kept.
    public mutating func review(_ phrase: String, title: String, _ decisions: [String: Bool]) {
        let p = MerchantMatch.key(phrase)
        guard !p.isEmpty else { return }
        lists[p, default: [:]].merge(decisions) { _, new in new }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        titles[p] = t.isEmpty ? p : t
    }

    /// Forgets the person's list for a phrase; answers go back to the model's picks.
    public mutating func removeList(_ phrase: String) {
        let p = MerchantMatch.key(phrase)
        lists[p] = nil
        titles[p] = nil
    }

    /// The person's list for a phrase (merchant key -> counts), nil when they haven't reviewed it.
    public func list(_ phrase: String) -> [String: Bool]? { lists[MerchantMatch.key(phrase)] }

    /// Phrases the person has a list for, with their titles, by title.
    public var reviewedPhrases: [(key: String, title: String)] {
        lists.keys.map { ($0, titles[$0] ?? $0) }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    // MARK: Answers

    /// Which candidates `phrase` covers. `fallback` is what counts for merchants the model hasn't judged
    /// (`MerchantMatch.plain`, plus a merchant named exactly the phrase).
    public func match(_ phrase: String, _ candidates: [MerchantCandidate], fallback: Set<String> = []) -> PhraseMatch {
        let p = MerchantMatch.key(phrase)
        let model = verdicts[p] ?? [:]
        func looksLike(_ key: String) -> Bool { model[key] ?? fallback.contains(key) }
        let judged = candidates.contains { model[$0.key] != nil }
        guard let mine = lists[p] else {
            return PhraseMatch(counted: Set(candidates.map(\.key).filter(looksLike)), byModel: judged)
        }
        let keys = candidates.map(\.key)
        return PhraseMatch(counted: Set(keys.filter { mine[$0] == true }),
                           suggested: Set(keys.filter { mine[$0] == nil && looksLike($0) }),
                           reviewed: true)
    }

    /// The candidates the model said match (ignoring the person's lists).
    public func matches(_ phrase: String, _ candidates: [MerchantCandidate]) -> Set<String> {
        let known = verdicts[MerchantMatch.key(phrase)] ?? [:]
        return Set(candidates.filter { known[$0.key] == true }.map(\.key))
    }

    public mutating func removeAll() { kinds = [:]; verdicts = [:]; lists = [:]; titles = [:]; unanswered = [:] }
}

extension SpendingSummary {
    /// Every merchant with spending in the range (all history when nil), biggest first.
    public func merchantCandidates(in range: DayRange? = nil) -> [MerchantCandidate] {
        struct Acc { var names: [String: Int] = [:]; var plaid: [String: Int] = [:]; var count = 0; var cents: Cents = 0 }
        var byKey: [String: Acc] = [:]
        for r in rows where r.flow == .spending && (range?.contains(r.txn.day) ?? true) {
            let key = MerchantNormalizer.normalize(r.txn)
            guard !key.isEmpty else { continue }
            var a = byKey[key] ?? Acc()
            a.names[r.txn.displayMerchant, default: 0] += 1
            if let p = r.txn.pfcDetailed, !p.isEmpty { a.plaid[p, default: 0] += 1 }
            if r.txn.amountCents > 0 { a.count += 1 }
            a.cents += r.txn.amountCents
            byKey[key] = a
        }
        func top(_ d: [String: Int]) -> String? { d.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key }
        return byKey.map { key, a in
            MerchantCandidate(key: key, name: top(a.names) ?? key, plaidCategory: top(a.plaid), count: a.count, cents: a.cents)
        }.sorted { ($0.cents, $1.key) > ($1.cents, $0.key) }
    }
}
