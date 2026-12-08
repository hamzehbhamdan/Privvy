import Charts
import Foundation
import FoundationModels
import MoneyCore
import SwiftUI

/// A chart shown under an Ask answer. The model only picks what to chart (subject, split, period, filters, title);
/// every value here is computed on the device from the same calculators the rest of the app uses.
struct AskChart: Sendable, Equatable, Identifiable {
    enum Style: Sendable, Equatable {
        /// Vertical bars over time (months, weeks, days).
        case bars
        /// A line over time (net worth, investments).
        case line
        /// Horizontal bars, largest first (categories, merchants).
        case ranked
    }

    struct Point: Sendable, Equatable, Identifiable {
        var id: String { label }
        var label: String
        var day: DayKey?
        var cents: Cents
        /// Investment values before the first real reading are estimates; drawn dashed.
        var estimated = false
    }

    var id = UUID()
    var title: String
    var subtitle: String
    var style: Style
    var points: [Point]
    var note: String?
}

// MARK: - Building

extension AskData {
    enum ChartSubject: String { case spending, income, netWorth = "net worth", investments }
    enum ChartSplit: String { case month, week, day, category, merchant }

    static let chartPeriods = ["past week", "this month", "last month", "3 months", "6 months", "12 months", "this year"]

    /// A period the question names outright. It wins over the model's pick, which can drift on small models.
    static func periodHint(_ question: String) -> String? {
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
    func chart(subject rawSubject: String, by rawSplit: String, period: String, category: String?, merchant: String?,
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
        let span = "\(Fmt.short(range.start))–\(Fmt.short(range.end))"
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
            return AskResult(tool: "showChart", source: nil, detail: "No data to chart for \(span). Tell the user there is nothing to show for that period.",
                             sentence: "There's nothing to chart for \(span).")
        }
        var sentence = chartSentence(chart)
        // Places the app matched by itself are a guess: the chart says which, and that it may have missed some.
        if let finding, let phrase, !finding.match.certain, !finding.merchants.isEmpty {
            let names = finding.merchants.map(\.name)
            let list = names.count <= 3 ? names.joined(separator: ", ") : names.prefix(2).joined(separator: ", ") + " and \(names.count - 2) more"
            sentence += " I matched these places to \(phrase) by what kind of place they are, so I can't be sure that's all of them: \(list)."
        }
        return AskResult(tool: "showChart", source: nil, detail: chartDetail(chart, split: split),
                         sentence: sentence, chart: chart, range: range)
    }

    private func badChart(_ why: String) -> AskResult {
        AskResult(tool: "showChart", source: nil, detail: "Error: \(why)", sentence: "I couldn't draw that chart (\(why)).")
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
            return months.map { AskChart.Point(label: Fmt.month(m: $0, multiYear: months.first?.year != months.last?.year), day: $0.firstDay, cents: sums[$0] ?? 0) }
        case .week:
            var starts: [DayKey] = []
            var d = range.start
            while d <= range.end { starts.append(d); d = d.adding(days: 7) }
            var sums: [DayKey: Cents] = [:]
            for (day, c) in amounts {
                let i = day.days(since: range.start) / 7
                if i >= 0, i < starts.count { sums[starts[i], default: 0] += c }
            }
            return starts.map { AskChart.Point(label: Fmt.short($0), day: $0, cents: sums[$0] ?? 0) }
        default:
            var sums: [DayKey: Cents] = [:]
            for (day, c) in amounts { sums[day, default: 0] += c }
            return range.days.map { AskChart.Point(label: Fmt.short($0), day: $0, cents: sums[$0] ?? 0) }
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
        let note = firstEstimated.map { "Investment values through \(Fmt.short($0)) are estimated." }
        return AskChart(title: title, subtitle: "\(Fmt.short(range.start))–\(Fmt.short(range.end))", style: .line,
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

    private func money(_ c: Cents, signed: Bool = false) -> String { MoneyFormat.string(c, signed: signed) }
}

private extension Fmt {
    static func month(m: MonthKey, multiYear: Bool) -> String {
        let names = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return multiYear ? "\(names[m.month - 1]) \(m.year % 100)" : names[m.month - 1]
    }
}

// MARK: - Tool

struct ShowChartTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "showChart"
    let description = "Shows the user a chart of spending, income, net worth or investments. Use when they ask to see, chart, compare or track something."

    @Generable
    struct Arguments {
        @Guide(description: "What to chart", .anyOf(["spending", "income", "net worth", "investments"]))
        var subject: String
        @Guide(description: "Split by", .anyOf(["month", "week", "day", "category", "merchant"]))
        var by: String
        @Guide(description: "Period", .anyOf(AskData.chartPeriods))
        var period: String
        @Guide(description: "Category id or name; empty for all")
        var category: String
        @Guide(description: "Merchant name; empty for all")
        var merchant: String
        @Guide(description: "Short title, under 6 words")
        var title: String
    }

    func call(arguments a: Arguments) async throws -> String {
        let period = AskData.periodHint(log.question) ?? a.period
        let r = await data.chart(subject: a.subject, by: a.by, period: period, category: a.category, merchant: a.merchant,
                                 title: a.title)
        log.record(r)
        return r.detail
    }
}

// MARK: - View

/// The chart card under an answer. Touch and drag (bars, line) to read a value.
struct AskChartView: View {
    let chart: AskChart
    @State private var selectedLabel: String?
    @State private var selectedDate: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(chart.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                Text(chart.subtitle).font(Typography.tiny).foregroundStyle(Theme.muted)
            }
            switch chart.style {
            case .bars: bars
            case .line: line
            case .ranked: ranked
            }
            if let note = chart.note {
                Text(note).font(Typography.tiny).foregroundStyle(Theme.muted)
            }
        }
        .padding(12)
        .background(Theme.page, in: .rect(cornerRadius: 12))
    }

    private var bars: some View {
        let selected = selectedLabel.flatMap { l in chart.points.first { $0.label == l } }
        let every = max(1, Int((Double(chart.points.count) / 7).rounded(.up)))
        let shown = Set(chart.points.enumerated().filter { $0.offset % every == 0 }.map(\.element.label))
        return Chart {
            ForEach(chart.points) { p in
                BarMark(x: .value("When", p.label), y: .value("Amount", Fmt.dollars(p.cents)),
                        width: chart.points.count <= 3 ? .fixed(44) : .ratio(0.7))
                    .foregroundStyle(selected == nil || selected?.label == p.label ? Theme.accent : Theme.accent.opacity(0.35))
                    .clipShape(.rect(cornerRadius: 3))
            }
            if let selected {
                RuleMark(x: .value("When", selected.label))
                    .foregroundStyle(.clear)
                    .annotation(position: .top, spacing: 2, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        ChartReadout(title: selected.label, rows: [.init(label: "", value: Fmt.dollars(selected.cents), color: Theme.accent)])
                    }
            }
        }
        .chartXSelection(value: $selectedLabel)
        .chartXAxis {
            AxisMarks { v in
                if let s = v.as(String.self), shown.contains(s) {
                    AxisValueLabel(centered: true) { Text(s) }
                }
            }
        }
        .chartYAxis { AxisMarks(position: .leading) { v in
            AxisGridLine().foregroundStyle(Theme.line)
            AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.compact(Cents(d * 100))) } }
        } }
        .frame(height: 170)
    }

    private var line: some View {
        // Estimated and real stretches are separate series under one label, so the readout shows one value.
        var series: [TrendChart.Series] = []
        var run: [AskChart.Point] = []
        func flush(_ last: AskChart.Point?) {
            guard let first = run.first else { return }
            var pts = run
            if let last { pts.append(last) }      // join the stretches so the line has no gap
            series.append(.init(id: "s\(series.count)", points: pts.compactMap { p in p.day.map { ChartPoint(date: $0.utcDate, value: Fmt.dollars(p.cents)) } },
                                color: Theme.accent, dashed: first.estimated, label: chart.title))
            run = []
        }
        for p in chart.points {
            if let head = run.first, head.estimated != p.estimated { flush(p) }
            run.append(p)
        }
        flush(nil)
        return TrendChart(series: series, height: 170, fitToData: true, readoutFormat: Self.utcDay)
    }

    private static let utcDay: Date.FormatStyle = {
        var f = Date.FormatStyle.dateTime.month(.abbreviated).day().year()
        f.timeZone = .gmt
        return f
    }()

    /// Name, bar and amount per row. Plain views rather than a chart so long names never collide with bars.
    private var ranked: some View {
        let top = max(chart.points.map(\.cents).max() ?? 1, 1)
        return VStack(alignment: .leading, spacing: 9) {
            ForEach(chart.points) { p in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(p.label).foregroundStyle(Theme.ink).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(Fmt.money(p.cents, cents: false)).foregroundStyle(Theme.muted).monospacedDigit()
                    }
                    .font(.system(size: 12.5))
                    GeometryReader { g in
                        Capsule().fill(Theme.accent)
                            .frame(width: max(4, g.size.width * CGFloat(Double(max(p.cents, 0)) / Double(top))))
                    }
                    .frame(height: 6)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
