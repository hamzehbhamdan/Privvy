import Foundation

/// Turns a typed search like "coffee over $5 last month" into a `TransactionQuery` without any model.
/// Used when Apple Intelligence is unavailable, and as the quick path for short queries.
public enum QueryParser {
    public static func parse(_ input: String, today: DayKey, categories: [Category]) -> TransactionQuery {
        read(input, today: today, categories: categories).query
    }

    /// `parse`, and whether its amount was a bare one ("$40", no "over", "under" or range), which it reads as a span
    /// of dollars. Ask reads a bare amount with the model's own comparison instead.
    static func read(_ input: String, today: DayKey, categories: [Category]) -> (query: TransactionQuery, bareAmount: Bool) {
        var bare = false
        var s = " " + input.lowercased().replacingOccurrences(of: "\u{2019}", with: "'") + " "
        var q = TransactionQuery()

        // Amounts.
        let num = #"\$?\s?(\d[\d,]*(?:\.\d{1,2})?)(?:\s*(?:dollars|bucks|usd))?"#
        if let m = take(#"\b(?:between|from)\s+"# + num + #"\s+(?:and|to|-)\s+"# + num, in: &s),
           let a = cents(m[1]), let b = cents(m[2]) {
            q.minCents = min(a, b); q.maxCents = max(a, b)
        } else if let m = take(#"\$(\d[\d,]*(?:\.\d{1,2})?)\s*(?:-|to)\s*\$?(\d[\d,]*(?:\.\d{1,2})?)"#, in: &s),
                  let a = cents(m[1]), let b = cents(m[2]) {
            q.minCents = min(a, b); q.maxCents = max(a, b)
        }
        if let m = take(#"(?:\bat least|>=)\s*"# + num, in: &s), let c = cents(m[1]) { q.minCents = c }
        if let m = take(#"(?:\bover|\bmore than|\babove|\bgreater than|\bbigger than|>)\s*"# + num, in: &s), let c = cents(m[1]) {
            q.minCents = c + 1
        }
        if let m = take(#"(?:\bat most|<=)\s*"# + num, in: &s), let c = cents(m[1]) { q.maxCents = c }
        if let m = take(#"(?:\bunder|\bless than|\bbelow|\bcheaper than|\bsmaller than|<)\s*"# + num, in: &s), let c = cents(m[1]) {
            q.maxCents = max(c - 1, 0)
        }
        if q.minCents == nil, q.maxCents == nil,
           let m = take(#"(?:\$(\d[\d,]*(?:\.\d{1,2})?)|\b(\d[\d,]*(?:\.\d{1,2})?)\s*(?:dollars|bucks|usd)\b)"#, in: &s) {
            let text = m[1].isEmpty ? m[2] : m[1]
            if let c = cents(text) {
                bare = true
                q.minCents = c
                q.maxCents = text.contains(".") ? c : c + 99
            }
        }

        // Periods.
        q.period = parsePeriod(&s, today: today)

        // Direction.
        if take(#"\b(?:refunds?|refunded|returns?|returned)\b"#, in: &s) != nil { q.direction = .refunds }
        else if take(#"\b(?:income|paychecks?|deposits?|got paid|earned)\b"#, in: &s) != nil { q.direction = .income }
        else if take(#"\b(?:spent|spend|spending|purchases?|bought|charges?)\b"#, in: &s) != nil { q.direction = .spending }

        // Categories.
        q.categoryIDs = parseCategories(&s, categories: categories)

        // Whatever is left is merchant or note text.
        let words = s.replacingOccurrences(of: "'", with: "")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { !stopwords.contains($0) }
        q.text = words.joined(separator: " ")
        return (q, bare)
    }

    // MARK: Periods

    static func parsePeriod(_ s: inout String, today: DayKey) -> QueryPeriod? {
        if let since = parseSince(&s, today: today) { return since }
        if let m = take(#"\b(?:last|past|previous)\s+(\d{1,3})\s+(days?|weeks?|months?)\b"#, in: &s), let n = Int(m[1]) {
            let unit = m[2].hasPrefix("day") ? 1 : m[2].hasPrefix("week") ? 7 : 30
            return .lastDays(n * unit)
        }
        let fixed: [(String, QueryPeriod)] = [
            (#"\btoday\b"#, .today), (#"\byesterday\b"#, .yesterday),
            (#"\bthis week\b"#, .thisWeek), (#"\b(?:last|past|previous) week\b"#, .lastWeek),
            (#"\bthis month\b"#, .thisMonth), (#"\b(?:last|previous) month\b"#, .lastMonth),
            (#"\bpast month\b"#, .lastDays(30)),
            (#"\b(?:this year|year to date|ytd)\b"#, .thisYear), (#"\b(?:last|previous) year\b"#, .lastYear),
            (#"\bpast year\b"#, .lastDays(365)),
        ]
        for (pattern, period) in fixed where take(pattern, in: &s) != nil { return period }

        let names = "january|february|march|april|may|june|july|august|september|october|november|december|jan|feb|mar|apr|jun|jul|aug|sept|sep|oct|nov|dec"
        if let m = take(#"\b("# + names + #")\b\.?(?:\s+(20\d{2}))?"#, in: &s), let month = monthNumber(m[1]) {
            if let y = Int(m[2]) { return .month(MonthKey(year: y, month: month)) }
            return .month(QueryPeriod.recentMonth(month, today: today))
        }
        if let m = take(#"\b(20\d{2})\b"#, in: &s), let y = Int(m[1]) { return .year(y) }
        return nil
    }

    /// "since X": from the day X names up to today. A month ("since october", "since early november", "since sept 2026")
    /// starts on its 1st; "since last month" (or week, year) on that one's first day; a year on January 1; a named day
    /// ("since thanksgiving", "since friday", "since the 15th", "since nov 10") on that day, the latest one on or before
    /// today. Read the same as the period it equals when there is one ("since the start of the year" is this year).
    static func parseSince(_ s: inout String, today: DayKey) -> QueryPeriod? {
        guard s.contains("since") else { return nil }
        func from(_ start: DayKey) -> QueryPeriod? {
            guard start <= today else { return nil }
            if start == DayKey(today.year, 1, 1) { return .thisYear }
            if start == today.monthKey.firstDay { return .thisMonth }
            if start == today.adding(days: -today.weekday) { return .thisWeek }
            if start == today { return .today }
            return .between(DayRange(start, today))
        }
        let names = "january|february|march|april|may|june|july|august|september|october|november|december|jan|feb|mar|apr|jun|jul|aug|sept|sep|oct|nov|dec"
        if let m = take(#"\bsince\s+(?:the\s+)?(?:start|beginning)\s+of\s+(?:the\s+|this\s+)?(year|month|week)\b"#, in: &s) {
            return m[1] == "year" ? .thisYear : m[1] == "month" ? .thisMonth : .thisWeek
        }
        if let m = take(#"\bsince\s+(?:last|the\s+last|previous)\s+(year|month|week)\b"#, in: &s) {
            switch m[1] {
            case "year": return from(DayKey(today.year - 1, 1, 1))
            case "month": return from(today.monthKey.previous.firstDay)
            default: return from(today.adding(days: -today.weekday - 7))
            }
        }
        // A named day ("since thanksgiving", "since nov 10", "since the 15th", "since friday"), before a month alone.
        if let m = take(#"\bsince\s+("# + NamedDays.pattern + #")(?=[\s.?!,]|$)"#, in: &s),
           let day = NamedDays.day(m[1], today: today, ahead: false) {
            return from(day)
        }
        if let m = take(#"\bsince\s+(?:the\s+(?:start|beginning)\s+of\s+|early\s+|the\s+first\s+of\s+)?(last\s+)?("# + names + #")\b\.?(?:\s+(20\d{2}))?"#, in: &s),
           let month = monthNumber(m[2]) {
            var key = Int(m[3]).map { MonthKey(year: $0, month: month) } ?? QueryPeriod.recentMonth(month, today: today)
            // "since last december", asked in December: the one a year ago.
            if !m[1].isEmpty, m[3].isEmpty, key == today.monthKey { key = key.adding(months: -12) }
            return from(key.firstDay)
        }
        if let m = take(#"\bsince\s+(20\d{2})\b"#, in: &s), let y = Int(m[1]) { return from(DayKey(y, 1, 1)) }
        if take(#"\bsince\s+yesterday\b"#, in: &s) != nil { return from(today.adding(days: -1)) }
        return nil
    }

    static func monthNumber(_ s: String) -> Int? {
        let prefixes = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        return prefixes.firstIndex { s.hasPrefix($0) }.map { $0 + 1 }
    }

    // MARK: Categories

    /// Everyday words for categories. Merchant-ish words such as "coffee" stay as text on purpose.
    static let aliases: [String: CategoryID] = [
        "restaurant": .dining, "restaurants": .dining, "eating out": .dining, "takeout": .dining, "bars": .dining,
        "grocery": .groceries, "supermarket": .groceries,
        "clothes": .shopping, "clothing": .shopping,
        "gym": .fitness, "haircut": .fitness,
        "subscriptions": .software, "apps": .software,
        "movies": .entertainment, "streaming": .entertainment, "concerts": .entertainment,
        "flights": .travel, "hotels": .travel, "trips": .travel,
        "gas": .transport, "rideshare": .transport, "parking": .transport, "transit": .transport, "car": .transport,
        "doctor": .health, "pharmacy": .health, "medical": .health,
        "electronics": .tech, "gadgets": .tech,
        "gift": .gifts, "donations": .gifts,
        "rent": .household, "utilities": .household, "bills": .household,
        "salary": .salary, "interest": .interest,
    ]
    /// Pieces of category names too common to mean the category on their own.
    static let ignoredPieces: Set<String> = ["other", "people", "personal", "care", "drinks", "auto"]

    static func parseCategories(_ s: inout String, categories: [Category]) -> [CategoryID] {
        let known = Set(categories.map(\.id))
        var phrases: [(String, CategoryID)] = []
        for c in categories where c.id != .uncategorized {
            let name = c.name.lowercased()
            phrases.append((name, c.id))
            phrases.append((c.id.rawValue.lowercased(), c.id))
            for piece in name.components(separatedBy: CharacterSet(charactersIn: "&,")).map({ $0.trimmingCharacters(in: .whitespaces) })
            where piece.count >= 4 && !ignoredPieces.contains(piece) {
                phrases.append((piece, c.id))
            }
        }
        for (word, id) in aliases where known.contains(id) { phrases.append((word, id)) }
        phrases.removeAll { ignoredPieces.contains($0.0) }
        // Longest phrase first so "drinks & dining" wins over "dining".
        phrases.sort { $0.0.count > $1.0.count }
        var found: [CategoryID] = []
        for (phrase, id) in phrases {
            let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: phrase) + #"\b"#
            while take(pattern, in: &s) != nil {
                if !found.contains(id) { found.append(id) }
            }
        }
        return found
    }

    static let stopwords: Set<String> = [
        "show", "me", "my", "all", "the", "a", "an", "at", "from", "on", "in", "for", "of", "to", "with", "and", "or",
        "by", "transactions", "transaction", "payments", "payment", "what", "did", "do", "i", "how", "much", "many",
        "find", "search", "list", "where", "was", "were", "is", "are", "that", "this", "those", "these", "any",
        "times", "get", "got", "paid", "pay", "made", "cost", "costs", "everything", "stuff", "things", "anything",
        "dollars", "bucks", "usd", "since", "during", "every", "each", "have", "has", "had", "money", "category",
    ]

    // MARK: Helpers

    /// Finds the first match of `pattern`, removes it from `s`, and returns its capture groups (index 0 is the whole match).
    static func take(_ pattern: String, in s: inout String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        let groups = (0..<m.numberOfRanges).map { i -> String in
            guard let r = Range(m.range(at: i), in: s) else { return "" }
            return String(s[r])
        }
        if let whole = Range(m.range, in: s) { s.replaceSubrange(whole, with: " ") }
        return groups
    }

    /// A typed amount in a search: `Cents(summedDollars:)`.
    static func cents(_ text: String) -> Cents? { Cents(summedDollars: text) }
}

/// Combines the parser's reading of a search with the on-device model's. The parser is exact about amounts, dates and
/// direction, so it wins where it found something; the model fills gaps and cleans up merchant words. Anything the
/// model adds must be grounded in the typed text, so it can't narrow a search on its own guesswork.
public enum QueryMerge {
    public static func combine(parsed: TransactionQuery, model: TransactionQuery, request: String,
                               accounts: [Account]) -> TransactionQuery {
        let requestWords = Set(TransactionQuery(text: request).words)
        var q = parsed

        // Merchant words: the model's, if every word was typed (it may drop filler like "lately").
        let modelWords = model.words
        if modelWords.allSatisfy({ w in requestWords.contains { $0.hasPrefix(w) || w.hasPrefix($0) } }) {
            if !modelWords.isEmpty || !model.categoryIDs.isEmpty || parsed.text.isEmpty { q.text = model.text }
        }
        // Categories: the parser's when it found any; the model's only when there is no merchant to search for.
        if parsed.categoryIDs.isEmpty, q.words.isEmpty { q.categoryIDs = model.categoryIDs }
        if parsed.minCents == nil, parsed.maxCents == nil { q.minCents = model.minCents; q.maxCents = model.maxCents }
        if parsed.period == nil { q.period = model.period }
        if parsed.direction == .any { q.direction = model.direction }
        // Accounts: only ones whose name or last digits were typed.
        q.accountIDs = model.accountIDs.filter { id in
            guard let a = accounts.first(where: { $0.id == id }) else { return false }
            let nameWords = TransactionQuery(text: a.displayName).words.filter { $0.count >= 3 }
            return nameWords.contains { requestWords.contains($0) } || (a.mask.map { requestWords.contains($0) } ?? false)
        }
        return q
    }
}
