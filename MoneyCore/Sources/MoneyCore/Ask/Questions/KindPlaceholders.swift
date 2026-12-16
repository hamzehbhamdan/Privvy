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

/// Several classifiers' confidences averaged per type (weighted), best first. A type a classifier doesn't list counts
/// as 0 from it, so each should list every type it knows.
public struct AveragedClassifier: KindClassifier {
    let parts: [(classifier: any KindClassifier, weight: Double)]

    public init(_ parts: [(any KindClassifier, Double)]) {
        self.parts = parts.map { (classifier: $0.0, weight: $0.1) }
    }

    public func kinds(of question: String) async -> [KindGuess] {
        var sum: [String: Double] = [:]
        let total = parts.map(\.weight).reduce(0, +)
        guard total > 0 else { return [] }
        for p in parts {
            for g in await p.classifier.kinds(of: question) { sum[g.id, default: 0] += p.weight * g.confidence }
        }
        return sum.map { KindGuess(id: $0.key, confidence: $0.value / total) }
            .sorted { $0.confidence != $1.confidence ? $0.confidence > $1.confidence : $0.id < $1.id }
    }
}
