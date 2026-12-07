import Foundation

// Investment, retirement and insurance statements: no transaction table, just a period and a few labeled values.
// This reader finds the period and the starting and ending account value so the app can save them as balance
// anchors. Pure and local like the rest of statement import; the user confirms the figure once and the layout
// (the label of the figure, plus a few header phrases) is remembered.

/// A labeled money amount on a statement line.
public struct ValueFigure: Hashable, Sendable, Identifiable {
    /// Index of the line in the source (CSV: row index).
    public var id: Int
    /// The line's words other than the amount, as printed, trimmed.
    public var label: String
    /// Normalized label for matching: lowercase letters and single spaces only (no digits, punctuation, dates).
    public var labelKey: String
    public var cents: Cents
    public var page: Int?
    public var y: Double?
    public init(id: Int, label: String, labelKey: String, cents: Cents, page: Int? = nil, y: Double? = nil) {
        self.id = id; self.label = label; self.labelKey = labelKey; self.cents = cents; self.page = page; self.y = y
    }
}

public struct ValueStatementDraft: Sendable {
    public var periodStart: DayKey?
    /// Statement end or "as of" date; nil if none found.
    public var periodEnd: DayKey?
    public var opening: ValueFigure?
    public var closing: ValueFigure?
    /// Every labeled money figure, document order.
    public var figures: [ValueFigure]
    /// Institution name if detected plus a few distinctive header phrases (lowercased).
    public var markers: [String]
    public var looksLikeInvestment: Bool
    public init(periodStart: DayKey? = nil, periodEnd: DayKey? = nil, opening: ValueFigure? = nil, closing: ValueFigure? = nil,
                figures: [ValueFigure] = [], markers: [String] = [], looksLikeInvestment: Bool = false) {
        self.periodStart = periodStart; self.periodEnd = periodEnd; self.opening = opening; self.closing = closing
        self.figures = figures; self.markers = markers; self.looksLikeInvestment = looksLikeInvestment
    }
}

/// A remembered layout: which labels hold the closing (and opening) value for statements from one institution.
public struct ValueLayout: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var markers: [String]
    public var closingKey: String
    public var openingKey: String?
    public var accountID: String?
    public var createdAt: Date
    public init(id: UUID = UUID(), name: String, markers: [String], closingKey: String, openingKey: String?,
                accountID: String?, createdAt: Date) {
        self.id = id; self.name = name; self.markers = markers; self.closingKey = closingKey
        self.openingKey = openingKey; self.accountID = accountID; self.createdAt = createdAt
    }
}

public enum ValueStatementReader {
    public static func draft(_ source: ImportSource, today: DayKey) -> ValueStatementDraft {
        let lines = ValueText.lines(source)
        let figures = ValueText.figures(lines)
        let period = ValueText.period(lines, today: today)
        let opening = ValueText.pickOpening(figures, periodStart: period.start)
        let closing = ValueText.pickClosing(figures, periodStart: period.start)
        let looks = closing != nil && ValueText.keywordScore(lines) >= 2
        return ValueStatementDraft(periodStart: period.start, periodEnd: period.end, opening: opening, closing: closing,
                                   figures: figures, markers: ValueText.markers(source, lines), looksLikeInvestment: looks)
    }

    /// Re-picks opening/closing using a saved layout's label keys (falls back to the draft's own closing when the
    /// key isn't found). A layout saved without an opening key means "no opening figure", so opening becomes nil;
    /// a saved opening key that isn't found falls back to the draft's own pick. When a key appears on several lines
    /// the last one is the closing and the first is the opening.
    public static func apply(_ layout: ValueLayout, to draft: ValueStatementDraft) -> ValueStatementDraft {
        var out = draft
        if let c = draft.figures.last(where: { $0.labelKey == layout.closingKey }) { out.closing = c }
        if let key = layout.openingKey {
            if let o = draft.figures.first(where: { $0.labelKey == key }) { out.opening = o }
        } else {
            out.opening = nil
        }
        return out
    }

    /// The saved layout whose markers best match and whose closingKey appears among the figures; nil otherwise.
    public static func match(_ source: ImportSource, layouts: [ValueLayout]) -> ValueLayout? {
        let lines = ValueText.lines(source)
        let keys = Set(ValueText.figures(lines).map(\.labelKey))
        let markers = Set(ValueText.markers(source, lines))
        var best: (layout: ValueLayout, overlap: Int)?
        for l in layouts where keys.contains(l.closingKey) {
            let overlap = Set(l.markers).intersection(markers).count
            guard overlap >= 1 else { continue }
            if let b = best {
                if overlap > b.overlap || (overlap == b.overlap && l.createdAt > b.layout.createdAt) { best = (l, overlap) }
            } else { best = (l, overlap) }
        }
        return best?.layout
    }

    public static func learn(name: String, draft: ValueStatementDraft, closing: ValueFigure, opening: ValueFigure?,
                             accountID: String?, now: Date) -> ValueLayout {
        ValueLayout(name: name, markers: draft.markers, closingKey: closing.labelKey, openingKey: opening?.labelKey,
                    accountID: accountID, createdAt: now)
    }
}

// MARK: - Internals

struct ValueLine {
    var index: Int
    var page: Int?
    var y: Double?
    var words: [String]
}

enum ValueText {
    static func lines(_ source: ImportSource) -> [ValueLine] {
        switch source {
        case .csv(let rows):
            return rows.enumerated().map { i, cells in
                ValueLine(index: i, page: nil, y: nil, words: cells.flatMap { $0.split(whereSeparator: { $0.isWhitespace }).map(String.init) })
            }
        case .pdf(let lines):
            return lines.enumerated().map { i, l in
                ValueLine(index: i, page: l.page, y: l.y, words: l.words.map(\.text).filter { !$0.isEmpty })
            }
        }
    }

    // MARK: Normalizing

    /// Lowercase letters and single spaces only.
    static func labelKey(_ s: String) -> String {
        let mapped = s.lowercased().map { $0.isLetter ? $0 : " " }
        return String(mapped).split(separator: " ").joined(separator: " ")
    }

    /// Lowercase letters, digits and single spaces; used to look for phrases and keywords.
    static func normalized(_ s: String) -> String {
        let mapped = s.lowercased().map { ($0.isLetter || $0.isNumber) ? $0 : " " }
        return String(mapped).split(separator: " ").joined(separator: " ")
    }

    static func has(_ padded: String, _ phrase: String) -> Bool { padded.contains(" \(phrase) ") }
    static func pad(_ key: String) -> String { " " + key + " " }

    // MARK: Amounts

    private static let amountRegex = try! NSRegularExpression(
        pattern: #"^\(?[-−]?\$?[-−]?(\d{1,3}(,\d{3})+|\d+)\.\d{2}\)?[-−]?$"#)

    /// A money amount with exactly two decimals; percentages, dates, years and unit counts don't qualify.
    static func amount(_ word: String) -> Cents? {
        let r = NSRange(location: 0, length: (word as NSString).length)
        guard amountRegex.firstMatch(in: word, range: r) != nil else { return nil }
        guard let t = AmountParser.parse(word, decimalComma: false), t.fractionDigits == 2 else { return nil }
        return t.cents
    }

    static func isFiller(_ word: String) -> Bool {
        word == "$" || word.uppercased() == "USD"
    }

    // MARK: Figures

    static func figures(_ lines: [ValueLine]) -> [ValueFigure] {
        var out: [ValueFigure] = []
        for (n, line) in lines.enumerated() {
            var amountAt: [Int] = []
            for (i, w) in line.words.enumerated() where amount(w) != nil { amountAt.append(i) }
            guard let last = amountAt.last, let cents = amount(line.words[last]) else { continue }
            let rest = line.words.enumerated().filter { !amountAt.contains($0.offset) && !isFiller($0.element) }.map(\.element)
            var label = rest.joined(separator: " ")
            var key = labelKey(label)
            if key.isEmpty {
                guard rest.isEmpty, let above = labelAbove(lines, n) else { continue }
                label = above
                key = labelKey(above)
            }
            label = label.trimmingCharacters(in: CharacterSet(charactersIn: " :.-\u{2013}\u{2014}_*\u{2022}"))
            guard !key.isEmpty else { continue }
            out.append(ValueFigure(id: line.index, label: label, labelKey: key, cents: cents, page: line.page, y: line.y))
        }
        return out
    }

    /// For an amount-only line: the nearest previous label-only line on the same page, within a small gap.
    private static func labelAbove(_ lines: [ValueLine], _ n: Int) -> String? {
        guard let page = lines[n].page, let y = lines[n].y else { return nil }
        var j = n - 1
        while j >= 0 {
            let p = lines[j]
            guard p.page == page, let py = p.y, y - py <= 0.04 else { return nil }
            if p.words.contains(where: { amount($0) != nil }) { return nil }
            let text = p.words.filter { !isFiller($0) }.joined(separator: " ")
            if !labelKey(text).isEmpty { return text }
            j -= 1
        }
        return nil
    }

    // MARK: Picking

    private static let excluded = [
        "death benefit", "face amount", "coverage", "contribution", "contributions", "deposit", "deposits", "withdrawal",
        "withdrawals", "distribution", "distributions", "change", "changes", "gain", "gains", "loss", "losses",
        "earnings", "fee", "fees", "dividend", "dividends", "interest", "loan", "loans", "premium", "premiums", "rate",
        "units", "price", "ytd", "year to date",
    ]
    private static let openingWords = ["beginning", "opening", "starting", "start", "previous", "prior"]
    private static let endingWords = ["ending", "closing", "end"]

    private static func anyHas(_ p: String, _ phrases: [String]) -> Bool { phrases.contains { has(p, $0) } }

    private static func dates(_ f: ValueFigure) -> [DayKey] { StatementPeriod.findDates(in: f.label, order: .monthFirst) }

    /// Lower tier = stronger. nil = not a candidate.
    private static func closingTier(_ f: ValueFigure, periodStart: DayKey?) -> Int? {
        let p = pad(f.labelKey)
        if anyHas(p, excluded) || anyHas(p, openingWords) { return nil }
        if anyHas(p, endingWords) && (has(p, "balance") || has(p, "value")) { return 1 }
        if has(p, "account value") { return 2 }
        if has(p, "vested balance") { return 3 }
        if has(p, "cash value") { return 4 }
        if has(p, "market value") { return 5 }
        if has(p, "total value") { return 6 }
        if has(p, "your balance") || has(p, "account balance") || has(p, "total balance") || has(p, "current balance") { return 7 }
        if has(p, "balance as of") {
            if let s = periodStart, dates(f).contains(s) { return nil }
            return 8
        }
        return nil
    }

    private static func openingTier(_ f: ValueFigure, periodStart: DayKey?) -> Int? {
        let p = pad(f.labelKey)
        if anyHas(p, excluded) || anyHas(p, endingWords) { return nil }
        if anyHas(p, openingWords) && (has(p, "balance") || has(p, "value")) { return 1 }
        if has(p, "balance as of"), let s = periodStart, dates(f).contains(s) { return 2 }
        return nil
    }

    static func pickClosing(_ figures: [ValueFigure], periodStart: DayKey?) -> ValueFigure? {
        let c = figures.compactMap { f in closingTier(f, periodStart: periodStart).map { (f, $0) } }
        guard let best = c.map(\.1).min() else { return nil }
        let top = c.filter { $0.1 == best }.map(\.0)
        if best == 1 { return top.max { $0.id < $1.id } }
        return top.max { $0.cents < $1.cents }
    }

    static func pickOpening(_ figures: [ValueFigure], periodStart: DayKey?) -> ValueFigure? {
        let c = figures.compactMap { f in openingTier(f, periodStart: periodStart).map { (f, $0) } }
        guard let best = c.map(\.1).min() else { return nil }
        return c.filter { $0.1 == best }.map(\.0).max { $0.cents < $1.cents }
    }

    // MARK: Period

    /// Cue phrases and how strongly they point at the statement's own period (higher = better).
    private static let cues: [(String, Int)] = [
        ("statement period", 6), ("period", 5), ("for the quarter", 5), ("quarter ending", 5), ("quarter ended", 5),
        ("period ending", 5), ("statement date", 4), ("valuation date", 4), ("as of", 3), ("through", 2), ("ending", 2),
    ]

    static func period(_ lines: [ValueLine], today: DayKey) -> (start: DayKey?, end: DayKey?) {
        var best: (score: Int, start: DayKey?, end: DayKey?)?
        for line in lines {
            let text = line.words.filter { amount($0) == nil && !isFiller($0) }.joined(separator: " ")
            let found = StatementPeriod.findDates(in: text, order: .monthFirst).filter { $0.year >= 1990 }
            guard !found.isEmpty else { continue }
            let p = pad(normalized(text))
            let cue = cues.filter { has(p, $0.0) }.map(\.1).max() ?? 0
            var score: Int
            var start: DayKey?, end: DayKey
            if found.count >= 2 {
                let s = found.sorted()
                start = s.first; end = s.last!
                score = 10 + cue
                if start == end { start = nil; score = cue }
            } else {
                start = nil; end = found[0]
                guard cue > 0 else { continue }
                score = cue
            }
            guard end <= today else { continue }
            if let b = best, b.score >= score { continue }
            best = (score, start, end)
        }
        return (best?.start, best?.end)
    }

    // MARK: Keywords and markers

    private static let keywords = ["401 k", "403 b", "ira", "retirement", "vested", "contributions", "contribution", "market value",
                                   "account value", "cash value", "policy", "annuity", "fund", "units", "shares", "investment",
                                   "portfolio", "employer match"]

    static func keywordScore(_ lines: [ValueLine]) -> Int {
        let text = pad(lines.map { normalized($0.words.joined(separator: " ")) }.joined(separator: " "))
        var hits = Set<String>()
        for k in keywords where text.contains(" \(k) ") { hits.insert(k == "contribution" ? "contributions" : k) }
        return hits.count
    }

    static func markers(_ source: ImportSource, _ lines: [ValueLine]) -> [String] {
        var out: [String] = []
        if case .pdf(let pdf) = source, let bank = PDFEngine.detectBank(PDFEngine.prepare(pdf)) { out.append(bank) }
        var phrases = 0
        for line in lines.prefix(14) where phrases < 4 {
            if let page = line.page, page != lines.first?.page { break }
            let text = line.words.joined(separator: " ")
            if text.contains(":") || text.lowercased().contains("page") { continue }
            if line.words.contains(where: { amount($0) != nil }) { continue }
            if !StatementPeriod.findDates(in: text, order: .monthFirst).isEmpty { continue }
            let n = normalized(text)
            guard n.count >= 6, n.count <= 60, n.contains(where: { $0.isLetter }) else { continue }
            if n.split(separator: " ").contains(where: { $0.count >= 5 && $0.allSatisfy(\.isNumber) }) { continue }
            if !out.contains(n) { out.append(n); phrases += 1 }
        }
        return out
    }
}
