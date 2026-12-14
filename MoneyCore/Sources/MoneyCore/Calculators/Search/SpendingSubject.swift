import Foundation

/// What a spending question is about: everything, one of the app's categories, or anything else in the user's
/// own words ("coffee", "Starbucks", "eating out"). Which merchants a phrase covers is decided separately
/// (`MerchantMatch`, and the app's model-backed matcher), so Ask, its offline answers and Siri all agree.
public enum SpendingSubject: Hashable, Sendable {
    case all
    case category(CategoryID)
    /// The user's words, cleaned: "coffee", "starbucks".
    case phrase(String)

    /// Reads a short phrase ("coffee", "Groceries", "Starbucks"). A category's name or id, or a phrase that
    /// names exactly one category ("grocery"), is that category. Empty or "everything" is all spending.
    /// Anything else is a phrase.
    public static func resolve(_ text: String?, categories: [Category]) -> SpendingSubject {
        let words = MerchantMatch.words(text ?? "")
        let q = words.joined(separator: " ")
        if words.isEmpty || everything.contains(q) { return .all }
        let key = MerchantMatch.key(q)
        let spending = categories.filter { $0.kind == .spending }
        if let c = spending.first(where: { MerchantMatch.key($0.name) == key || $0.id.rawValue.lowercased() == q }) {
            return .category(c.id)
        }
        // "dining" for "Drinks & dining", "grocery" for "Groceries".
        let partial = spending.filter { c in
            key.count >= 4 && (" " + MerchantMatch.key(c.name) + " ").contains(" \(key) ")
        }
        if partial.count == 1 { return .category(partial[0].id) }
        return .phrase(q)
    }

    static let everything: Set<String> = ["all", "everything", "anything", "total", "all spending", "spending", "stuff",
                                          "things", "overall", "in total", "altogether"]

    /// What a whole question asks about: "how much did I spend on coffee last month" is coffee, "what about
    /// Starbucks?" is Starbucks, "how much did I spend this month?" is everything.
    ///
    /// Only words the question shows as what was bought count: after "on", "at", "for", "from" or "about" ("spend on
    /// coffee", "what about Starbucks?"), or before "spending" or "purchases" ("my coffee spending"). A short
    /// follow-up ("coffee last month?") is all subject. Anything else is all spending: the words left over in "how
    /// come I spent so much more in November compared to October" aren't a purchase.
    public static func named(in question: String, today: DayKey, categories: [Category]) -> SpendingSubject {
        var s = " " + question.lowercased().replacingOccurrences(of: "\u{2019}", with: "'") + " "
        while QueryParser.parsePeriod(&s, today: today) != nil {}
        // A word that only qualifies a stretch of time ("the whole year", "an entire month") goes with it.
        var all = MerchantMatch.words(s)
        all = all.enumerated().filter { i, _ in i + 1 >= all.count || !timeUnits.contains(all[i + 1]) }.map(\.element)
        func kept(_ words: some Sequence<String>) -> [String] {
            words.filter { !QueryParser.stopwords.contains($0) && !filler.contains($0) && !notBought.contains($0)
                && !$0.allSatisfy(\.isNumber) }
        }
        var subject: [String] = []
        for (i, w) in all.enumerated() {
            if objectMarkers.contains(w) {
                // The words after the marker, up to the next one that starts something else ("in", "compared").
                let span = all[(i + 1)...].prefix { !breaks.contains($0) && !objectMarkers.contains($0) }
                subject += kept(span)
            } else if nouns.contains(w) {
                // "coffee spending": the words just before, back to "my", "on", "the"...
                let before = all[..<i].reversed().prefix { !QueryParser.stopwords.contains($0) && !breaks.contains($0) }
                subject += kept(before.reversed())
            }
        }
        // A short follow-up that is nothing but its subject: "coffee last month?", "Starbucks?".
        if subject.isEmpty, all.count <= 3 { subject = kept(all) }
        var seen = Set<String>()
        return resolve(subject.filter { seen.insert($0).inserted }.joined(separator: " "), categories: categories)
    }

    /// Words after which a question names what was bought: "on coffee", "at Starbucks", "for gas", "from DashDine",
    /// "what about Target".
    static let objectMarkers: Set<String> = ["on", "at", "for", "from", "about"]

    /// Words that name what spending is, so the words before them are what it was on: "coffee spending".
    static let nouns: Set<String> = ["spending", "purchases", "purchase", "charges", "expenses"]

    /// Words that end the name of a thing bought: a new phrase, a comparison or another clause starts.
    static let breaks: Set<String> = [
        "in", "during", "over", "since", "until", "before", "after", "compared", "compare", "vs", "versus", "than",
        "because", "so", "per", "each", "every", "this", "last", "by", "with", "while", "when", "if", "but", "or",
        "to", "is", "was", "were", "are", "did", "do", "does", "have", "has", "had", "i", "me", "you", "we", "it",
        "that", "which", "what", "how", "why", "where", "who", "should", "could", "would", "will", "can", "be",
    ]

    static let timeUnits: Set<String> = ["year", "years", "month", "months", "week", "weeks", "day", "days", "time"]

    /// Words a question about money uses that are never a thing bought: comparisons, reasons and other measures.
    static let notBought: Set<String> = [
        "why", "when", "where", "which", "who", "come", "more", "less", "most", "least", "compared", "compare",
        "comparison", "vs", "versus", "than", "change", "changed", "changes", "different", "difference", "differ",
        "expensive", "cheap", "cheaper", "average", "avg", "typical", "typically", "usual", "usually", "normal",
        "normally", "high", "higher", "highest", "low", "lower", "lowest", "big", "bigger", "biggest", "small",
        "smaller", "smallest", "enough", "afford", "percent", "percentage", "income", "earn", "earned", "earnings",
        "save", "saved", "saving", "left", "take", "home", "goes", "going", "increase", "increased", "decrease",
        "decreased", "drop", "dropped", "rise", "rose", "down", "sum", "number", "often", "ever", "still", "yet",
        "already", "way", "lot", "worth", "cost", "costs", "costing", "order", "ordered",
        "pay", "paid", "paying",
    ]

    /// Words a spending question uses that never name what it's about.
    static let filler: Set<String> = [
        "about", "else", "total", "overall", "altogether", "so", "far", "we", "you", "your", "it", "there", "then",
        "same", "again", "just", "only", "really", "spend", "spent", "spending", "on", "money", "much", "how", "what",
        "whats", "s", "tell", "can", "could", "would", "please", "ok", "okay", "and", "but", "also", "too", "up",
        "out", "go", "went", "did", "does", "do", "give", "need", "want", "know", "check", "see", "am", "be", "ask",
        "i", "ive", "im", "purchases", "purchase", "bought", "buy", "buying", "charges", "charged", "past", "last",
        "this", "month", "week", "year", "today", "lately", "recently", "around", "roughly", "hey", "siri",
        // Asking for a chart ("Chart my spending by month") says how to show it, not what it was spent on.
        "chart", "charts", "graph", "plot", "draw", "visualize", "monthly", "weekly", "daily", "per", "each",
        "over", "time", "trend", "months", "weeks", "days",
    ]

    /// Whether a row is in this subject. A phrase needs the merchants it covers (`MerchantMatch`).
    public func matches(_ row: ClassifiedTransaction, merchants: Set<String> = []) -> Bool {
        switch self {
        case .all: return true
        case .category(let id): return row.categoryID == id
        case .phrase: return merchants.contains(MerchantNormalizer.normalize(row.txn))
        }
    }
}

/// Spending on one subject over a range.
public struct SubjectSpending: Sendable, Equatable {
    public var subject: SpendingSubject
    public var range: DayRange
    /// Net of refunds.
    public var cents: Cents
    /// Charges, not counting refunds.
    public var count: Int
    /// The merchants it came from, biggest first, with their spending in the range.
    public var merchants: [MerchantCandidate]
    /// Whole calendar months the range covers, when it covers at least two (for "about $X a month").
    public var fullMonths: Int?

    public var monthlyAverageCents: Cents? { fullMonths.map { cents / Cents($0) } }
}

extension SpendingSummary {
    /// The spending rows in `range` that `subject` covers: the rows `spending(on:in:merchants:)` adds up.
    public func spendingRows(on subject: SpendingSubject, in range: DayRange, merchants: Set<String> = []) -> [ClassifiedTransaction] {
        rows.filter { $0.flow == .spending && range.contains($0.txn.day) && subject.matches($0, merchants: merchants) }
    }

    /// Spending on `subject` in `range`. Category totals are the same figures the Spending screens show; a phrase
    /// counts the rows of the merchants it covers.
    public func spending(on subject: SpendingSubject, in range: DayRange, merchants: Set<String> = []) -> SubjectSpending {
        let hits = spendingRows(on: subject, in: range, merchants: merchants)
        var cents = hits.reduce(Cents(0)) { $0 + $1.txn.amountCents }
        switch subject {
        case .all: cents = totalSpending(range: range)
        case .category(let id): cents = spendingByCategory(range: range)[id] ?? 0
        case .phrase: break
        }
        let hitKeys = Set(hits.map { MerchantNormalizer.normalize($0.txn) })
        let byMerchant = merchantCandidates(in: range).filter { hitKeys.contains($0.key) }
        let firstFull = range.start.day == 1 ? range.start.monthKey : range.start.monthKey.adding(months: 1)
        let lastFull = range.end == range.end.monthKey.lastDay ? range.end.monthKey : range.end.monthKey.previous
        var months = 0
        var m = firstFull
        while m <= lastFull { months += 1; m = m.adding(months: 1) }
        return SubjectSpending(subject: subject, range: range, cents: cents, count: hits.filter { $0.txn.amountCents > 0 }.count,
                               merchants: byMerchant, fullMonths: months >= 2 ? months : nil)
    }
}
