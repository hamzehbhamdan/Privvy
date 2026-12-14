import Foundation

/// The charts under the answers that read better with one. Every value comes from the same figures the answer is
/// worked out from, so a bar never says something the answer doesn't. `AskChart` has one series, so a chart shows
/// one number per bar.
extension Questions {
    /// The chart for an answer, or nil when its kind has none or there is too little data to draw one.
    func chart(_ kind: QuestionKind, _ r: Reading) -> AskChart? {
        switch kind.id {
        case "spendTotal", "spendOn", "purchaseCount", "monthCompare", "spendAverage": return spendingBars(kind, r)
        case "spendByCategory": return categoryChart(r)
        case "netWorthChange", "netWorthHigh": return netWorthChart(kind, r)
        case "cashFlow": return leftBars(r)
        default: return nil
        }
    }

    // MARK: Bars

    /// Spending in each of the last 6 months up to the period's month, the chosen month or months last. Months
    /// before the person's data starts are left out (as they are from the lists and the averages).
    private func spendingBars(_ kind: QuestionKind, _ r: Reading) -> AskChart? {
        let months: [MonthKey]
        switch kind.id {
        case "spendAverage":
            // Exactly the months the answer averaged.
            months = k.averagedMonths(r.overMonths ?? 6)
        case "monthCompare":
            let pair = r.months.count == 2 ? r.months : [today.monthKey, today.monthKey.previous]
            let later = max(pair[0], pair[1]), earlier = min(pair[0], pair[1])
            // The two chosen months come last. A pair too far apart for one window shows just the two.
            let window = monthsEnding(at: later)
            let first = dataStart?.monthKey
            months = window.contains(earlier) ? window : [earlier, later].filter { m in first.map { m >= $0 } ?? false }
        default:
            months = monthsEnding(at: (r.period ?? thisMonth).range.end.monthKey)
        }
        guard months.count >= 2 else { return nil }
        // spendAverage's answer reads only the first thing named, so its bars do too.
        let things = kind.id == "spendAverage" ? Array(r.things.prefix(1)) : r.things
        // Bars that add up things sharing a purchase would count it twice, in any month shown: no chart then.
        let adds = kind.id != "spendOn" && kind.id != "purchaseCount" && things.count >= 2
        if adds, overlap(things, in: months.map { k.monthRange($0) }) != .none { return nil }
        let amounts: [Cents] = months.map { m in
            let range = k.monthRange(m)
            if kind.id == "spendOn" || kind.id == "purchaseCount" { return things.first.map { spent($0, range).cents } ?? 0 }
            if things.isEmpty { return s.totalSpending(range: range) }
            return things.reduce(Cents(0)) { $0 + spent($1, range).cents }
        }
        guard amounts.contains(where: { $0 != 0 }) else { return nil }
        let what = things.isEmpty ? "" : ": " + things.map(k.name).joined(separator: " · ")
        let title = kind.id == "spendAverage" ? "Spending each month" + what : "Spending" + what
        return monthBars(title: title, months: months, amounts: amounts)
    }

    /// What was left (income less spending) in each month: the period's months, the months asked for, or 6.
    private func leftBars(_ r: Reading) -> AskChart? {
        let months: [MonthKey]
        if let n = r.overMonths {
            months = recentMonths(min(max(n, 1), 12))
        } else if let p = r.period {
            var list: [MonthKey] = []
            var m = p.range.start.monthKey
            while m <= p.range.end.monthKey, list.count < 24 { list.append(m); m = m.next }
            let first = dataStart?.monthKey
            months = list.filter { m in first.map { m >= $0 } ?? false }
        } else {
            months = recentMonths(min(6, max(1, fullMonthsOfData())))
        }
        guard months.count >= 2 else { return nil }
        let amounts = months.map { s.cashFlow(range: k.monthRange($0)).net }
        guard amounts.contains(where: { $0 != 0 }) else { return nil }
        return monthBars(title: "What was left each month", months: months, amounts: amounts)
    }

    /// One bar a month, oldest first. The month in progress runs only to today, and the chart says so.
    private func monthBars(title: String, months: [MonthKey], amounts: [Cents]) -> AskChart {
        let multiYear = months.first?.year != months.last?.year
        let points = zip(months, amounts).map {
            AskChart.Point(label: AskData.monthLabel($0, multiYear: multiYear), day: $0.firstDay, cents: $1)
        }
        let end = months.last.map { k.monthRange($0).end } ?? today
        let partial = months.last == today.monthKey && today < today.monthKey.lastDay
        return AskChart(title: title, subtitle: spanText(months[0].firstDay, end), style: .bars, points: points,
                        note: partial ? "The last bar (\(points.last?.label ?? "")) runs only to today." : nil)
    }

    /// "Jun 1–Nov 30", with the years when the span crosses one ("Dec 10, 2025–Dec 10, 2026").
    private func spanText(_ a: DayKey, _ b: DayKey) -> String {
        a.year == b.year ? "\(a.shortTitle)–\(b.shortTitle)" : "\(a.shortTitle), \(a.year)–\(b.shortTitle), \(b.year)"
    }

    /// Up to 6 months ending at `last`, none before the first month with data.
    private func monthsEnding(at last: MonthKey) -> [MonthKey] {
        guard let first = dataStart?.monthKey else { return [] }
        return (0..<6).reversed().map { last.adding(months: -$0) }.filter { $0 >= first && $0 <= today.monthKey }
    }

    /// The last `n` months, this one included, none before the first month with data (as the cash flow tool does).
    private func recentMonths(_ n: Int) -> [MonthKey] {
        guard let first = dataStart?.monthKey else { return [] }
        return (0..<n).reversed().map { today.monthKey.adding(months: -$0) }.filter { $0 >= first }
    }

    // MARK: Ranked and line

    /// The period's categories, biggest first (the top 7, then the rest as "Other").
    private func categoryChart(_ r: Reading) -> AskChart? {
        let p = r.period ?? Period(range: k.thisYear, words: "this year")
        let cats = s.spendingByCategory(range: p.range).filter { $0.value > 0 }
        let points = data.ranked(cats.map { (ins.category($0.key).name, $0.value) })
        guard !points.isEmpty else { return nil }
        return AskChart(title: "Spending by category", subtitle: spanText(p.range.start, p.range.end),
                        style: .ranked, points: points)
    }

    /// Net worth over the span, a point a day. Two spans named: the longer one, which holds the other.
    private func netWorthChart(_ kind: QuestionKind, _ r: Reading) -> AskChart? {
        let spans = r.spans.isEmpty ? [r.span ?? (kind.id == "netWorthHigh" ? .oneYear : .oneMonth)] : r.spans
        let order = NetWorthRange.allCases
        guard let span = spans.max(by: { order.firstIndex(of: $0)! < order.firstIndex(of: $1)! }) else { return nil }
        let range = DayRange(span.startDay(today: today) ?? ins.netWorthDays.map(\.day).min() ?? today, today)
        var chart = data.valueChart(.netWorth, range: range, monthly: false)
        guard chart.points.count >= 2, let first = chart.points.first?.day, let last = chart.points.last?.day else { return nil }
        chart.subtitle = spanText(first, last)
        return chart
    }
}
