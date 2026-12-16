import Foundation

/// Placeholders for the things a typed question names, read before the type classifier sees it: "how much did I spend
/// at Fieldstone Foods in nov" reads "how much did I spend at xstore in xmonth". The classifier then learns how a
/// question is put rather than which store or account it names, and the person's own names (which it never trained on)
/// can't pull it toward a type. Built from the person's data: bills, stores, accounts; then months, amounts, numbers.
/// tools/kind-classifier trains with the same step (`--delex names`), so the two must stay the same.
public struct KindPlaceholders: @unchecked Sendable {
    private let rules: [(NSRegularExpression, String)]

    public init(insights ins: Insights) {
        var pairs: [(String, String)] = []
        let year = DayRange(ins.today.adding(days: -364), ins.today)
        let bills = ins.bills.filter { $0.isActive && $0.direction == .outflow }.map(\.merchant)
        for b in bills { pairs.append((b, "xbill")) }
        for s in ins.summary.merchantCandidates(in: year).map(\.name) where !bills.contains(s) { pairs.append((s, "xstore")) }
        for a in ins.ledger.accounts {
            let tag = a.kind == .credit ? "xcard" : a.kind == .investment ? "xinvest" : "xaccount"
            pairs.append((a.name, tag))
            // Distinctive first words ("Granite", "Summit"); everyday ones ("Everyday", "Rainy") stay words.
            if let first = a.name.split(separator: " ").first.map(String.init), first.count >= 4,
               a.kind == .credit || a.kind == .investment {
                pairs.append((first + " card", tag))
                pairs.append((first, tag))
            }
        }
        // "may" and "mar" are words more often than months.
        for m in QuestionWords.monthNames where m != "may" { pairs.append((m, "xmonth")) }
        for m in QuestionWords.monthShort + ["sept"] where m != "may" && m != "mar" { pairs.append((m, "xmonth")) }
        var rules: [(NSRegularExpression, String)] = []
        // Longest first, so "Harbor Rewards" wins over "Harbor".
        var seen = Set<String>()
        for (w, tag) in pairs.sorted(by: { $0.0.count > $1.0.count }) where seen.insert(w.lowercased()).inserted {
            let pattern = #"(?<![\w])"# + NSRegularExpression.escapedPattern(for: w) + #"(?![\w])"#
            if let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) { rules.append((re, tag)) }
        }
        // Amounts, then any other number.
        for a in [#"\$\s?\d[\d,]*(\.\d+)?(?:\s?k)?\b"#, #"\b\d[\d,]*(\.\d+)?\s?k?\s?(bucks|dollars?|grand)\b"#] {
            rules.append((try! NSRegularExpression(pattern: a, options: [.caseInsensitive]), "xamount"))
        }
        rules.append((try! NSRegularExpression(pattern: #"(?<![\w])\d[\d,]*(\.\d+)?(?![\w])"#), "xnum"))
        self.rules = rules
    }

    public func apply(_ text: String) -> String {
        var t = text
        for (re, tag) in rules {
            t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: tag)
        }
        return t
    }
}

/// A classifier that reads the question with `KindPlaceholders` first.
public struct PlaceholderClassifier: KindClassifier {
    let inner: any KindClassifier
    let placeholders: KindPlaceholders

    public init(_ inner: any KindClassifier, placeholders: KindPlaceholders) {
        self.inner = inner
        self.placeholders = placeholders
    }

    public func kinds(of question: String) async -> [KindGuess] {
        await inner.kinds(of: placeholders.apply(question))
    }
}

/// Character pieces for the third type classifier: each word of the question (read after `KindPlaceholders`) becomes
/// its 3- and 4-letter pieces, with "9" marking the word's edges, each written as one token: "spent" reads
/// "g9sp gspe gpen gent gnt9 g9spe gspen gpent gent9". Placeholders (xstore, xmonth…) stay whole. A typo or a new word
/// form still shares most of its pieces with words the model trained on, which the word model can't see.
/// tools/kind-classifier trains with the same step (`--chars`), so the two must stay the same.
public enum KindCharGrams {
    static let placeholders: Set<String> = ["xstore", "xbill", "xcard", "xinvest", "xaccount", "xmonth", "xamount", "xnum"]

    public static func apply(_ text: String) -> String {
        var tokens: [String] = []
        var word: [Character] = []
        func flush() {
            defer { word.removeAll() }
            guard !word.isEmpty else { return }
            let w = String(word)
            if placeholders.contains(w) { tokens.append(w); return }
            let b: [Character] = ["9"] + word + ["9"]
            for n in [3, 4] where b.count >= n {
                for i in 0...(b.count - n) { tokens.append("g" + String(b[i..<(i + n)])) }
            }
        }
        // Words are runs of a-z and 0-9 after lowercasing; anything else splits them.
        for ch in text.lowercased() {
            if ch.isASCII, ch.isLetter || ch.isNumber { word.append(ch) } else { flush() }
        }
        flush()
        return tokens.joined(separator: " ")
    }
}

/// A classifier that reads the question as `KindCharGrams` pieces.
public struct CharGramClassifier: KindClassifier {
    let inner: any KindClassifier

    public init(_ inner: any KindClassifier) { self.inner = inner }

    public func kinds(of question: String) async -> [KindGuess] {
        await inner.kinds(of: KindCharGrams.apply(question))
    }
}

/// Several classifiers' confidences combined per type (weighted), best first.
///
/// - Arithmetic (the default): the weighted mean. A type a classifier doesn't list counts as 0 from it, so each
///   should list every type it knows.
/// - Geometric: the weighted mean of the logs, turned back into confidences that add up to 1 (a product of experts).
///   One part that's sure a type is wrong pulls it down more than in the mean, and the parts' agreement shows in the
///   confidence. A type a classifier doesn't list counts as 1e-9 from it; a classifier that returns nothing (its
///   model or assets missing) is left out.
public struct AveragedClassifier: KindClassifier {
    let parts: [(classifier: any KindClassifier, weight: Double)]
    let geometric: Bool

    public init(_ parts: [(any KindClassifier, Double)], geometric: Bool = false) {
        self.parts = parts.map { (classifier: $0.0, weight: $0.1) }
        self.geometric = geometric
    }

    public func kinds(of question: String) async -> [KindGuess] {
        Self.combine(await guesses(question), geometric: geometric)
    }

    /// Each part's guesses for the question, with its weight.
    func guesses(_ question: String) async -> [([KindGuess], Double)] {
        var lists: [([KindGuess], Double)] = []
        for p in parts { lists.append((await p.classifier.kinds(of: question), p.weight)) }
        return lists
    }

    /// The parts' guesses put together, surest first.
    static func combine(_ lists: [([KindGuess], Double)], geometric: Bool) -> [KindGuess] {
        let combined = geometric ? Self.geometric(lists) : Self.arithmetic(lists)
        return combined.map { KindGuess(id: $0.key, confidence: $0.value) }
            .sorted { $0.confidence != $1.confidence ? $0.confidence > $1.confidence : $0.id < $1.id }
    }

    static func arithmetic(_ lists: [([KindGuess], Double)]) -> [String: Double] {
        let total = lists.map(\.1).reduce(0, +)
        guard total > 0 else { return [:] }
        var sum: [String: Double] = [:]
        for (guesses, w) in lists {
            for g in guesses { sum[g.id, default: 0] += w * g.confidence }
        }
        return sum.mapValues { $0 / total }
    }

    static func geometric(_ lists: [([KindGuess], Double)]) -> [String: Double] {
        let present = lists.filter { !$0.0.isEmpty && $0.1 > 0 }
        let total = present.map(\.1).reduce(0, +)
        guard total > 0 else { return [:] }
        let floor = 1e-9
        let ids = Set(present.flatMap { $0.0.map(\.id) })
        var logs = Dictionary(uniqueKeysWithValues: ids.map { ($0, 0.0) })
        for (guesses, w) in present {
            // Each part's confidences as a distribution over the types it lists.
            var p: [String: Double] = [:]
            for g in guesses { p[g.id] = max(g.confidence, floor) }
            let z = p.values.reduce(0, +)
            for id in ids { logs[id]! += w * Foundation.log((p[id] ?? floor) / z) / total }
        }
        let top = logs.values.max() ?? 0
        let e = logs.mapValues { Foundation.exp($0 - top) }
        let s = e.values.reduce(0, +)
        return e.mapValues { $0 / s }
    }
}
