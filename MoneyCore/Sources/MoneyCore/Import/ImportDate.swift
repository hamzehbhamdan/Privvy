import Foundation

/// A date as printed, possibly without a year.
struct PartialDate: Hashable, Sendable {
    var day: Int
    var month: Int
    var year: Int?
}

enum DateOrder: Sendable { case monthFirst, dayFirst }

enum ImportCalendar {
    static func makeDay(_ y: Int, _ m: Int, _ d: Int) -> DayKey? {
        guard (1...12).contains(m), d >= 1, y >= 1900, y <= 2200 else { return nil }
        guard d <= MonthKey(year: y, month: m).daysInMonth else { return nil }
        return DayKey(y, m, d)
    }

    static let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                             "october", "november", "december"]

    static func month(fromWord w: String) -> Int? {
        let l = w.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".,"))
        guard l.count >= 3 else { return nil }
        if l == "sept" { return 9 }
        for (i, n) in monthNames.enumerated() where n == l || (l.count == 3 && n.hasPrefix(l)) { return i + 1 }
        return nil
    }

    /// Drops a trailing clock time: "2026-11-03 14:22:00" -> "2026-11-03".
    static func stripTime(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.contains(":") else { return t }
        if let r = t.range(of: #"[ T]+\d{1,2}:\d{2}.*$"#, options: .regularExpression) { return String(t[..<r.lowerBound]) }
        return t
    }
}

/// A date pattern such as "dd MMM yy" or "MM/dd/yyyy".
struct DateFormatSpec: Sendable {
    enum Part: Sendable, Equatable { case day, month, monthName, year4, year2, literal([Character]) }
    let pattern: String
    let parts: [Part]

    init?(_ pattern: String) {
        let chars = Array(pattern)
        var i = 0
        var parts: [Part] = []
        while i < chars.count {
            let c = chars[i]
            if c == "y" || c == "M" || c == "d" {
                var n = 0
                while i < chars.count, chars[i] == c { n += 1; i += 1 }
                switch c {
                case "y": parts.append(n >= 4 ? .year4 : .year2)
                case "M": parts.append(n >= 3 ? .monthName : .month)
                default: parts.append(.day)
                }
            } else {
                var lit: [Character] = []
                while i < chars.count, !"yMd".contains(chars[i]) { lit.append(chars[i]); i += 1 }
                parts.append(.literal(lit))
            }
        }
        guard parts.contains(.day), parts.contains(.month) || parts.contains(.monthName) else { return nil }
        self.pattern = pattern
        self.parts = parts
    }

    var hasYear: Bool { parts.contains(.year4) || parts.contains(.year2) }

    /// Which of day / month comes first when the month is numeric.
    var order: DateOrder {
        for p in parts {
            if p == .day { return .dayFirst }
            if p == .month || p == .monthName { return .monthFirst }
        }
        return .monthFirst
    }

    /// Parses the whole string. `strict` requires 4-digit years for yyyy and 2-digit years for yy.
    func parse(_ input: String, strict: Bool = false) -> PartialDate? {
        let cs = Array(input.trimmingCharacters(in: .whitespacesAndNewlines))
        let n = cs.count
        var i = 0
        var d: Int?, m: Int?, y: Int?
        func digits(max: Int) -> String {
            var out = ""
            while i < n, out.count < max, let _ = cs[i].wholeNumberValue, cs[i].isASCII { out.append(cs[i]); i += 1 }
            return out
        }
        for part in parts {
            switch part {
            case .day:
                let t = digits(max: 2)
                guard let v = Int(t) else { return nil }
                d = v
            case .month:
                let t = digits(max: 2)
                guard let v = Int(t) else { return nil }
                m = v
            case .monthName:
                var w = ""
                while i < n, cs[i].isLetter { w.append(cs[i]); i += 1 }
                guard let v = ImportCalendar.month(fromWord: w) else { return nil }
                m = v
                if i < n, cs[i] == "." { i += 1 }
            case .year4, .year2:
                let t = digits(max: 5)
                guard let v = Int(t) else { return nil }
                if t.count == 4 {
                    if strict, part == .year2 { return nil }
                    y = v
                } else if t.count == 2 {
                    if strict, part == .year4 { return nil }
                    y = 2000 + v
                } else { return nil }
            case .literal(let lit):
                for ch in lit {
                    if ch.isWhitespace {
                        while i < n, cs[i].isWhitespace { i += 1 }
                    } else if ch == "," {
                        if i < n, cs[i] == "," { i += 1 }
                    } else {
                        guard i < n, cs[i] == ch else { return nil }
                        i += 1
                    }
                }
            }
        }
        guard i == n, let dd = d, let mm = m, (1...12).contains(mm), (1...31).contains(dd) else { return nil }
        if let yy = y {
            guard ImportCalendar.makeDay(yy, mm, dd) != nil else { return nil }
        }
        return PartialDate(day: dd, month: mm, year: y)
    }
}

enum ImportDateFormats {
    /// Detection order. Earlier wins ties.
    static let names = [
        "yyyy-MM-dd", "MM/dd/yyyy", "dd/MM/yyyy", "M/d/yy", "dd/MM/yy", "dd MMM yyyy", "dd MMM yy", "dd-MMM-yy",
        "dd-MMM-yyyy", "MMM d, yyyy", "MMM dd yyyy", "dd.MM.yyyy", "dd.MM.yy", "yyyy/MM/dd", "dd-MM-yyyy", "MM-dd-yyyy",
        "MM/dd", "dd/MM", "dd MMM", "MMM dd",
    ]
    static let all: [DateFormatSpec] = names.compactMap { DateFormatSpec($0) }

    static func spec(_ name: String) -> DateFormatSpec? {
        all.first { $0.pattern == name } ?? DateFormatSpec(name)
    }

    /// True when any known format reads the text as a whole date.
    static func looksLikeDate(_ text: String) -> Bool {
        all.contains { $0.parse(text, strict: true) != nil }
    }
}

/// Turns partial dates into days: fills in missing years from the statement period or today, never after the statement end.
struct DateResolver: Sendable {
    var periodStart: DayKey?
    var periodEnd: DayKey?
    var today: DayKey

    private var anchor: DayKey { periodEnd ?? today }

    private func latestYear(_ m: Int, _ d: Int) -> Int? {
        var y = anchor.year
        for _ in 0..<8 {
            if let k = ImportCalendar.makeDay(y, m, d), k <= anchor { return y }
            y -= 1
        }
        return nil
    }

    func resolveOne(_ p: PartialDate) -> DayKey? {
        if let y = p.year { return ImportCalendar.makeDay(y, p.month, p.day) }
        guard let y = latestYear(p.month, p.day) else { return nil }
        return ImportCalendar.makeDay(y, p.month, p.day)
    }

    func resolve(_ ps: [PartialDate?]) -> [DayKey?] {
        var out = [DayKey?](repeating: nil, count: ps.count)
        var yearless: [Int] = []
        for (i, p) in ps.enumerated() {
            guard let p else { continue }
            if p.year != nil { out[i] = resolveOne(p) } else { yearless.append(i) }
        }
        guard !yearless.isEmpty else { return out }
        let keys = yearless.map { (ps[$0]!.month) * 100 + ps[$0]!.day }
        var years = [Int?](repeating: nil, count: yearless.count)
        var sequenced = false
        if periodEnd == nil, keys.count > 1 {
            var drops: [Int] = [], rises: [Int] = []
            for i in 0..<(keys.count - 1) {
                if keys[i + 1] < keys[i] { drops.append(i) } else if keys[i + 1] > keys[i] { rises.append(i) }
            }
            let ascending = drops.count <= 1 && drops.allSatisfy { keys[$0] - keys[$0 + 1] > 600 }
            let descending = rises.count <= 1 && rises.allSatisfy { keys[$0 + 1] - keys[$0] > 600 }
            if ascending, let last = latestYear(keys[keys.count - 1] / 100, keys[keys.count - 1] % 100) {
                var y = last
                years[keys.count - 1] = y
                for i in stride(from: keys.count - 2, through: 0, by: -1) {
                    if keys[i + 1] < keys[i] { y -= 1 }
                    years[i] = y
                }
                sequenced = true
            } else if descending, let first = latestYear(keys[0] / 100, keys[0] % 100) {
                var y = first
                years[0] = y
                for i in 1..<keys.count {
                    if keys[i] > keys[i - 1] { y -= 1 }
                    years[i] = y
                }
                sequenced = true
            }
        }
        for (k, idx) in yearless.enumerated() {
            let p = ps[idx]!
            let y = sequenced ? years[k] : latestYear(p.month, p.day)
            if let y { out[idx] = ImportCalendar.makeDay(y, p.month, p.day) }
        }
        return out
    }
}

enum DateDetection {
    /// The format that reads every (or nearly every) string; ambiguous ones are settled by period, order and span.
    static func detect(_ strings: [String], period: (start: DayKey?, end: DayKey?), today: DayKey) -> DateFormatSpec? {
        let cleaned = strings.map { ImportCalendar.stripTime($0) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return nil }
        var results: [(spec: DateFormatSpec, partials: [PartialDate], index: Int)] = []
        for (idx, spec) in ImportDateFormats.all.enumerated() {
            let ps = cleaned.compactMap { spec.parse($0, strict: true) }
            results.append((spec, ps, idx))
        }
        let best = results.map(\.partials.count).max() ?? 0
        guard best >= 1, Double(best) >= 0.8 * Double(cleaned.count) else { return nil }
        let tied = results.filter { $0.partials.count == best }
        if tied.count == 1 { return tied[0].spec }
        let resolver = DateResolver(periodStart: period.start, periodEnd: period.end, today: today)
        var scored: [(score: [Int], spec: DateFormatSpec)] = []
        for t in tied {
            let days = resolver.resolve(t.partials.map { Optional($0) })
            guard !days.contains(where: { $0 == nil }) else { continue }
            let ds = days.compactMap { $0 }
            var outside = 0
            if let s = period.start, let e = period.end { outside = ds.filter { $0 < s || $0 > e }.count }
            let future = ds.filter { $0 > (period.end ?? today) }.count
            var fwd = 0, back = 0
            for i in 0..<max(0, ds.count - 1) {
                if ds[i + 1] > ds[i] { fwd += 1 } else if ds[i + 1] < ds[i] { back += 1 }
            }
            let span = (ds.max()?.days(since: ds.min() ?? ds[0])) ?? 0
            scored.append(([outside, future, min(fwd, back), span, t.index], t.spec))
        }
        return scored.min(by: { $0.score.lexicographicallyPrecedes($1.score) })?.spec
    }
}

enum StatementPeriod {
    private static let keywords = ["statement period", "statement date", "closing date", "billing period", "billing cycle",
                                   "period:", "for the period", "statement from", "statement for", "period ending",
                                   "period covered", "statement closing", "period "]

    /// Reads "Statement period 01 Nov 2026 to 30 Nov 2026" or "Statement date: 30 November 2026" from any of the texts.
    static func find(in texts: [String], order: DateOrder = .monthFirst) -> (start: DayKey?, end: DayKey?) {
        var end: DayKey?
        for text in texts {
            let lower = text.lowercased()
            var gated = keywords.contains { lower.contains($0) }
            if !gated, lower.contains("from "), lower.contains(" to ") { gated = true }
            guard gated, !hasAmount(text) else { continue }
            let dates = findDates(in: text, order: order)
            if dates.count >= 2 {
                let sorted = dates.sorted()
                return (sorted.first, sorted.last)
            }
            if dates.count == 1, end == nil { end = dates[0] }
        }
        return (nil, end)
    }

    private static func hasAmount(_ text: String) -> Bool {
        text.split(separator: " ").contains { AmountParser.looksLikeAmount(String($0)) }
    }

    static func findDates(in text: String, order: DateOrder) -> [DayKey] {
        var found: [(loc: Int, day: DayKey)] = []
        let ns = text as NSString
        func each(_ pattern: String, _ body: (NSTextCheckingResult) -> DayKey?) {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return }
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                if let d = body(m) { found.append((m.range.location, d)) }
            }
        }
        func g(_ m: NSTextCheckingResult, _ i: Int) -> String { ns.substring(with: m.range(at: i)) }
        func year(_ s: String) -> Int? { guard let v = Int(s) else { return nil }; return s.count == 2 ? 2000 + v : v }
        each(#"\b(\d{4})-(\d{2})-(\d{2})\b"#) { m in
            guard let y = Int(g(m, 1)), let mo = Int(g(m, 2)), let d = Int(g(m, 3)) else { return nil }
            return ImportCalendar.makeDay(y, mo, d)
        }
        each(#"\b(\d{1,2})(?:st|nd|rd|th)?[ \-]([A-Za-z]{3,9})\.?,?[ \-](\d{4}|\d{2})\b"#) { m in
            guard let d = Int(g(m, 1)), let mo = ImportCalendar.month(fromWord: g(m, 2)), let y = year(g(m, 3)) else { return nil }
            return ImportCalendar.makeDay(y, mo, d)
        }
        each(#"\b([A-Za-z]{3,9})\.? (\d{1,2})(?:st|nd|rd|th)?,? (\d{4})\b"#) { m in
            guard let mo = ImportCalendar.month(fromWord: g(m, 1)), let d = Int(g(m, 2)), let y = year(g(m, 3)) else { return nil }
            return ImportCalendar.makeDay(y, mo, d)
        }
        each(#"\b(\d{1,2})[/.](\d{1,2})[/.](\d{4}|\d{2})\b"#) { m in
            guard let a = Int(g(m, 1)), let b = Int(g(m, 2)), let y = year(g(m, 3)) else { return nil }
            let dayFirst: Bool
            if a > 12 { dayFirst = true } else if b > 12 { dayFirst = false } else { dayFirst = order == .dayFirst }
            return dayFirst ? ImportCalendar.makeDay(y, b, a) : ImportCalendar.makeDay(y, a, b)
        }
        return found.sorted { $0.loc < $1.loc }.map(\.day)
    }
}
