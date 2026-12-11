import Foundation

/// A chart shown under an Ask answer. The model only picks what to chart (subject, split, period, filters, title);
/// every value here is computed on the device from the same calculators the rest of the app uses.
public struct AskChart: Sendable, Equatable, Identifiable, Codable {
    public enum Style: Sendable, Equatable, Codable {
        /// Vertical bars over time (months, weeks, days).
        case bars
        /// A line over time (net worth, investments).
        case line
        /// Horizontal bars, largest first (categories, merchants).
        case ranked
    }

    public struct Point: Sendable, Equatable, Identifiable, Codable {
        public var id: String { label }
        public var label: String
        public var day: DayKey?
        public var cents: Cents
        /// Investment values before the first real reading are estimates; drawn dashed.
        public var estimated = false

        public init(label: String, day: DayKey? = nil, cents: Cents, estimated: Bool = false) {
            self.label = label; self.day = day; self.cents = cents; self.estimated = estimated
        }
    }

    public var id = UUID()
    public var title: String
    public var subtitle: String
    public var style: Style
    public var points: [Point]
    public var note: String?

    public init(title: String, subtitle: String, style: Style, points: [Point], note: String? = nil) {
        self.title = title; self.subtitle = subtitle; self.style = style; self.points = points; self.note = note
    }
}

// MARK: - Building

extension AskData {
    enum ChartSubject: String { case spending, income, netWorth = "net worth", investments }
    enum ChartSplit: String { case month, week, day, category, merchant }

    public static let chartPeriods = ["past week", "this month", "last month", "3 months", "6 months", "12 months", "this year"]

    /// A period the question names outright. It wins over the model's pick, which can drift on small models.
    public static func periodHint(_ question: String) -> String? {
        let q = question.lowercased()
        func has(_ words: String...) -> Bool { words.contains { q.contains($0) } }
        if has("this year", "year to date", "ytd") { return "this year" }
        if has("12 month", "twelve month", "past year", "last year", "over the year", "a year", "1 year") { return "12 months" }
        if has("6 month", "six month", "half a year", "half year") { return "6 months" }
        if has("3 month", "three month", "quarter") { return "3 months" }
        if has("last month", "previous month") { return "last month" }
        if has("this month") { return "this month" }
        if has("this week", "past week", "last week", "7 days", "seven days") { return "past week" }
        return nil
    }

    func chartRange(_ period: String) -> DayRange {
        let m = today.monthKey
        switch period.lowercased().trimmingCharacters(in: .whitespaces) {
        case "past week": return DayRange(today.adding(days: -6), today)
        case "this month": return DayRange(m.firstDay, today)
        case "last month": let p = m.adding(months: -1); return DayRange(p.firstDay, p.lastDay)
        case "3 months": return DayRange(m.adding(months: -2).firstDay, today)
        case "12 months": return DayRange(m.adding(months: -11).firstDay, today)
        case "this year": return DayRange(DayKey(today.year, 1, 1), today)
        default: return DayRange(m.adding(months: -5).firstDay, today)
        }
    }

    /// Builds the chart and the short text the model gets back. Never throws: bad input becomes an error result.
    public func chart(subject rawSubject: String, by rawSplit: String, period: String, category: String?, merchant: String?,
                      title rawTitle: String) async -> AskResult {
        guard let subject = ChartSubject(rawValue: rawSubject.lowercased().trimmingCharacters(in: .whitespaces)) else {
            return badChart("unknown subject \(rawSubject)")
        }
        var split = ChartSplit(rawValue: rawSplit.lowercased().trimmingCharacters(in: .whitespaces)) ?? .month
        var range = chartRange(period)
        // A week is a handful of days: bars per day, not one bar for the week or month.
        if period.lowercased().trimmingCharacters(in: .whitespaces) == "past week", split == .month || split == .week { split = .day }
        // A month-by-month chart of one month is a single bar: show the last 6 months instead.
        if split == .month, range.start.monthKey == range.end.monthKey,
           [ChartSubject.spending, .income].contains(ChartSubject(rawValue: rawSubject.lowercased().trimmingCharacters(in: .whitespaces))) {
            range = chartRange("6 months")
        }
        var cat = category.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        var mer = merchant.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        // Words that aren't a category ("coffee", "Starbucks") cover the merchants the matcher picks.
        var phrase: String?
        if let c = cat, case .phrase(let p) = SpendingSubject.resolve(c, categories: insights.ledger.categories) {
            phrase = p; cat = nil
        }
        if let m = mer {
            switch SpendingSubject.resolve(m, categories: insights.ledger.categories) {
            case .category(let id) where cat == nil: cat = id.rawValue
            case .phrase(let p): phrase = p
            default: break
            }
            mer = nil
        }
        let finding = phrase == nil ? nil : await merchants(for: phrase!, in: nil)
        let covered = finding?.merchants
        let coveredKeys = covered.map { Set($0.map(\.key)) }
        var catID: CategoryID?
        if let cat {
            guard let id = resolveCategory(cat) else { return badChart("unknown category \(cat)") }
            catID = id
        }
        let span = "\(range.start.shortTitle)–\(range.end.shortTitle)"
        var chart: AskChart

        switch subject {
        case .netWorth, .investments:
            // Same windows as the net worth card (1 year back from today), so the chart and NetWorth tool agree.
            switch period.lowercased().trimmingCharacters(in: .whitespaces) {
            case "past week": range = DayRange(today.adding(days: -7), today)
            case "3 months": range = DayRange(today.addingMonths(-3), today)
            case "6 months": range = DayRange(today.addingMonths(-6), today)
            case "12 months": range = DayRange(today.addingMonths(-12), today)
            default: break
            }
            chart = valueChart(subject, range: range, monthly: split == .month && range.days.count > 120)
            split = .day
        case .spending, .income:
            let flow: FlowClass = subject == .spending ? .spending : .income
            let sign: Cents = flow == .spending ? 1 : -1
            let rows = insights.summary.rows.filter { $0.flow == flow && range.contains($0.txn.day) }
                .filter { catID == nil || $0.categoryID == catID }
                .filter { coveredKeys?.contains(MerchantNormalizer.normalize($0.txn)) ?? true }
            if split == .day, range.days.count > 62 { split = .week }
            if split == .category, catID != nil { split = .merchant }
            if split == .merchant, let covered, covered.count <= 1 { split = .month }
            let points: [AskChart.Point]
            switch split {
            case .category:
                var sums: [CategoryID: Cents] = [:]
                for r in rows { sums[r.categoryID, default: 0] += sign * r.txn.amountCents }
                points = ranked(sums.map { (insights.category($0.key).name, $0.value) })
            case .merchant:
                var sums: [String: (Cents, [String: Int])] = [:]
                for r in rows {
                    let key = MerchantNormalizer.normalize(r.txn)
                    var g = sums[key] ?? (0, [:])
                    g.0 += sign * r.txn.amountCents
                    g.1[r.txn.displayMerchant, default: 0] += 1
                    sums[key] = g
                }
                points = ranked(sums.map { key, g in
                    (g.1.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? key, g.0)
                })
            case .month, .week, .day:
                points = buckets(rows.map { ($0.txn.day, sign * $0.txn.amountCents) }, range: range, split: split)
            }
            let what = [phrase.map { $0.prefix(1).uppercased() + $0.dropFirst() }, catID.map { insights.category($0).name }]
                .compactMap { $0 }.joined(separator: " · ")
            let fallback = (subject == .spending ? "Spending" : "Income") + (what.isEmpty ? "" : ": \(what)")
            let byText = [ChartSplit.category, .merchant].contains(split) ? " by \(split.rawValue)" : ""
            chart = AskChart(title: fallback + byText, subtitle: span,
                             style: [ChartSplit.category, .merchant].contains(split) ? .ranked : .bars, points: points)
        }

        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty, title.count <= 48 { chart.title = title.prefix(1).uppercased() + title.dropFirst() }
        guard chart.points.contains(where: { $0.cents != 0 }) else {
            return AskResult(tool: AskToolName.showChart, source: nil, detail: "No data to chart for \(span). Tell the user there is nothing to show for that period.",
                             sentence: "There's nothing to chart for \(span).")
        }
        var sentence = chartSentence(chart)
        // Places the app matched by itself are a guess: the chart says which, and that it may have missed some.
        if let finding, let phrase, !finding.match.certain, !finding.merchants.isEmpty {
            let names = finding.merchants.map(\.name)
            let list = names.count <= 3 ? names.joined(separator: ", ") : names.prefix(2).joined(separator: ", ") + " and \(names.count - 2) more"
            sentence += " I matched these places to \(phrase) by what kind of place they are, so I can't be sure that's all of them: \(list)."
        }
        return AskResult(tool: AskToolName.showChart, source: nil, detail: chartDetail(chart, split: split),
                         sentence: sentence, chart: chart, range: range)
    }

    private func badChart(_ why: String) -> AskResult {
        AskResult(tool: AskToolName.showChart, source: nil, detail: "Error: \(why)", sentence: "I couldn't draw that chart (\(why)).")
    }

    /// Top 7 plus "Other", largest first; zero and negative totals dropped.
    private func ranked(_ pairs: [(String, Cents)]) -> [AskChart.Point] {
        let sorted = pairs.filter { $0.1 > 0 }.sorted { ($0.1, $1.0) > ($1.1, $0.0) }
        var out = sorted.prefix(7).map { AskChart.Point(label: $0.0, cents: $0.1) }
        let rest = sorted.dropFirst(7).reduce(Cents(0)) { $0 + $1.1 }
        if rest > 0 { out.append(.init(label: "Other", cents: rest)) }
        return out
    }

    /// Zero-filled totals per month, per 7-day week starting at the range start, or per day.
    private func buckets(_ amounts: [(DayKey, Cents)], range: DayRange, split: ChartSplit) -> [AskChart.Point] {
        switch split {
        case .month:
            var months: [MonthKey] = []
            var m = range.start.monthKey
            while m <= range.end.monthKey { months.append(m); m = m.adding(months: 1) }
            var sums: [MonthKey: Cents] = [:]
            for (d, c) in amounts { sums[d.monthKey, default: 0] += c }
            return months.map { AskChart.Point(label: Self.monthLabel($0, multiYear: months.first?.year != months.last?.year), day: $0.firstDay, cents: sums[$0] ?? 0) }
        case .week:
            var starts: [DayKey] = []
            var d = range.start
            while d <= range.end { starts.append(d); d = d.adding(days: 7) }
            var sums: [DayKey: Cents] = [:]
            for (day, c) in amounts {
                let i = day.days(since: range.start) / 7
                if i >= 0, i < starts.count { sums[starts[i], default: 0] += c }
            }
            return starts.map { AskChart.Point(label: $0.shortTitle, day: $0, cents: sums[$0] ?? 0) }
        default:
            var sums: [DayKey: Cents] = [:]
            for (day, c) in amounts { sums[day, default: 0] += c }
            return range.days.map { AskChart.Point(label: $0.shortTitle, day: $0, cents: sums[$0] ?? 0) }
        }
    }

    private func valueChart(_ subject: ChartSubject, range: DayRange, monthly: Bool) -> AskChart {
        let days = insights.netWorthDays.filter { range.contains($0.day) }.sorted { $0.day < $1.day }
        var points: [AskChart.Point] = days.compactMap { d in
            let cents = subject == .netWorth ? d.totalCents : d.investmentsCents
            guard let cents else { return nil }
            let estimated = d.investmentsSource == .estimated && (subject == .investments || d.investmentsCents != nil)
            return AskChart.Point(label: d.day.iso, day: d.day, cents: cents, estimated: estimated)
        }
        if monthly, let last = points.last {
            points = points.filter { $0.day == $0.day?.monthKey.lastDay || $0.day == last.day }
        } else if points.count > 120, let last = points.last?.day {
            points = points.filter { p in p.day.map { last.days(since: $0) % 7 == 0 } ?? false }
        }
        let title = subject == .netWorth ? "Net worth" : "Investments"
        let firstEstimated = points.last { $0.estimated }?.day
        let note = firstEstimated.map { "Investment values through \($0.shortTitle) are estimated." }
        return AskChart(title: title, subtitle: "\(range.start.shortTitle)–\(range.end.shortTitle)", style: .line,
                        points: points, note: note)
    }

    /// What the model gets back: enough to write one sentence, not the series itself.
    private func chartDetail(_ c: AskChart, split: ChartSplit) -> String {
        var s = "Chart shown to the user: \(c.title), \(c.subtitle)."
        switch c.style {
        case .line:
            if let f = c.points.first, let l = c.points.last {
                s += " Start \(money(f.cents)), end \(money(l.cents)), change \(money(l.cents - f.cents, signed: true))."
            }
        case .bars, .ranked:
            let total = c.points.reduce(Cents(0)) { $0 + $1.cents }
            s += " Total \(money(total))."
            // The last bar of a time chart is usually only part of a period: leave it out of "largest/smallest".
            let complete = c.style == .bars && c.points.count > 2 && c.points.last?.day.map { $0 <= today } == true
                ? Array(c.points.dropLast()) : c.points
            if let top = complete.max(by: { $0.cents < $1.cents }), let low = complete.min(by: { $0.cents < $1.cents }) {
                if c.style == .bars, top.cents > 0, Double(top.cents - low.cents) / Double(top.cents) < 0.05 {
                    s += " Every full period is nearly the same, about \(money(top.cents)); there is no clear peak."
                } else {
                    s += " Largest: \(top.label) \(money(top.cents))."
                    if c.style == .bars { s += " Smallest: \(low.label) \(money(low.cents))." }
                }
            }
            if c.style == .bars, let last = c.points.last { s += " The last bar (\(last.label)) runs only to today." }
        }
        if let note = c.note { s += " \(note)" }
        s += " Reply with one short sentence giving the main takeaway (for example the largest or the trend). Don't say that a chart is shown and don't list its values."
        return s
    }

    private func chartSentence(_ c: AskChart) -> String {
        switch c.style {
        case .line:
            guard let f = c.points.first, let l = c.points.last else { return "Here's the chart." }
            let dir = l.cents >= f.cents ? "up" : "down"
            return "\(c.title) went from \(money(f.cents)) to \(money(l.cents)), \(dir) \(money(abs(l.cents - f.cents)))."
        case .bars, .ranked:
            let total = c.points.reduce(Cents(0)) { $0 + $1.cents }
            guard let top = c.points.max(by: { $0.cents < $1.cents }) else { return "Here's the chart." }
            return "\(money(total)) in total. The largest was \(top.label) at \(money(top.cents))."
        }
    }

    /// "Dec", or "Dec 25" when the chart spans more than one year.
    static func monthLabel(_ m: MonthKey, multiYear: Bool) -> String {
        let name = DayKey.monthNames[m.month - 1]
        return multiYear ? "\(name) \(m.year % 100)" : name
    }
}
