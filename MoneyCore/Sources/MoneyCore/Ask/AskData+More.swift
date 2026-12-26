import Foundation

/// More data functions for Ask. Same rules as `AskData.swift`: every figure comes from MoneyCore, the model only
/// ever sees totals (per category, month, merchant or holding, never single transactions), and every cents amount
/// in `detail` or `sentence` is also in the source's `figures`.
extension AskData {
    // MARK: Small helpers

    /// A share as the person reads it: "32%", or "<1%" for a small but real slice.
    private func wholePercent(_ part: Cents, of total: Cents) -> String {
        guard total > 0, part > 0 else { return "0%" }
        let p = Int((Double(part) / Double(total) * 100).rounded())
        return p == 0 ? "<1%" : "\(p)%"
    }

    /// "1 category", "12 categories".
    private func categories(_ n: Int, _ prefix: String = "") -> String { "\(n) \(prefix)\(n == 1 ? "category" : "categories")" }

    /// The days of a month that have happened: never past today.
    private func daysSoFar(_ m: MonthKey) -> DayRange { DayRange(m.firstDay, min(m.lastDay, today)) }

    /// "November 2026", with " (so far)" for the month in progress.
    private func monthLabel(_ m: MonthKey) -> String {
        m == today.monthKey ? "\(m.title) (so far)" : m.title
    }

    // MARK: Categories

    /// Spending by category over a range, biggest first, each with its share of the total. Same classified rows as
    /// the Spending screens (`spendingByCategory`, `totalSpending`).
    func categoryBreakdown(period: String = "", context ctx: AskContext = .init()) -> AskResult {
        let r = dates(period: period, ctx)
        let when = r.phrase(today: today)
        let total = insights.summary.totalSpending(range: r)
        let rows = insights.summary.spendingByCategory(range: r).filter { $0.value > 0 }
            .sorted { ($0.value, $1.key.rawValue) > ($1.value, $0.key.rawValue) }
        guard total > 0, !rows.isEmpty else {
            let sentence = "You didn't spend anything \(when)."
            return AskResult(tool: AskToolName.categoryBreakdown, source: nil,
                             detail: "No spending \(when). Answer: \(sentence)", sentence: sentence, range: r)
        }
        let shown = Array(rows.prefix(8))
        let rest = rows.dropFirst(shown.count)
        let restCents = rest.reduce(Cents(0)) { $0 + $1.value }
        func line(_ name: String, _ cents: Cents) -> String { "\(name) \(money(cents)) (\(wholePercent(cents, of: total)))" }
        var parts = shown.map { line(insights.category($0.key).name, $0.value) }
        if !rest.isEmpty { parts.append(line(categories(rest.count, "smaller "), restCents)) }
        let top = shown[0]
        let topName = insights.category(top.key).name
        let sentence = "You spent \(money(total)) \(when). The biggest category was \(topName) at \(money(top.value)), \(wholePercent(top.value, of: total)) of it."
        let lines = parts.map { "- \($0)" }.joined(separator: "\n")
        return AskResult(
            tool: AskToolName.categoryBreakdown,
            source: AskSource(icon: "chart.pie", title: "Spending by category",
                              detail: "\(r.shortLabel(today: today)) · \(categories(rows.count))",
                              value: money(total),
                              figures: [total, restCents] + shown.map(\.value)),
            detail: "Spending by category \(when) (\(r.start.iso) to \(r.end.iso)): \(parts.joined(separator: "; ")). Total \(money(total)). Answer: \(sentence)",
            sentence: "Where your spending went \(when), \(money(total)) in all:\n" + lines, range: r)
    }

    // MARK: Months

    /// Spending per month for the last `months` months (the current one marked "so far"), on everything, a category,
    /// or a phrase like "coffee". Phrases keep `spending()`'s honesty: a guessed list says so and can be reviewed.
    func monthlyTotals(what: String, months: Int, figure: String = "", context ctx: AskContext = .init()) async -> AskResult {
        let n = min(max(months, 1), 24)
        let current = today.monthKey
        guard let firstData = insights.summary.rows.map(\.txn.day).min()?.monthKey else {
            let sentence = "There's no spending recorded yet."
            return AskResult(tool: AskToolName.monthlyTotals, source: nil, detail: "No transactions yet. Answer: \(sentence)", sentence: sentence)
        }
        // Months before the first transaction aren't months of $0, they're months with no data.
        let keys = (0..<n).reversed().map { current.adding(months: -$0) }.filter { $0 >= firstData }
        guard let firstKey = keys.first else {
            let sentence = "There's no spending recorded in that stretch."
            return AskResult(tool: AskToolName.monthlyTotals, source: nil, detail: "No data. Answer: \(sentence)", sentence: sentence)
        }
        let whole = DayRange(firstKey.firstDay, today)
        let subject = resolveSubject(what: what, question: ctx.question)

        var perMonth: (MonthKey) -> Cents
        var on = "", title = "All spending"
        var found: PhraseFinding?
        var phrase: String?
        var store = false, certain = true, name = ""
        switch subject {
        case .all:
            perMonth = { insights.summary.totalSpending(range: daysSoFar($0)) }
        case .category(let id):
            on = " on \(inSentence(id))"
            title = insights.category(id).name
            perMonth = { insights.summary.spendingByCategory(range: daysSoFar($0))[id] ?? 0 }
        case .phrase(let p):
            let shown = written(p, what: what, question: ctx.question)
            let f = await merchants(for: p, written: shown, in: whole)
            found = f
            phrase = p
            store = f.match.byName && !f.match.reviewed
            certain = f.match.certain
            name = store && shown == p ? (f.merchants.first?.name ?? shown) : shown
            title = name.prefix(1).uppercased() + name.dropFirst()
            on = store ? " at \(name)" : " on \(name)"
            let counted = f.match.counted
            perMonth = { insights.summary.spending(on: .phrase(p), in: daysSoFar($0), merchants: counted).cents }
        }

        let values = keys.map { (month: $0, cents: perMonth($0), partial: $0 == current) }
        let complete = values.filter { !$0.partial }
        let total = values.reduce(Cents(0)) { $0 + $1.cents }
        let places = found?.merchants ?? []
        let span = n == 1 ? "this month so far" : "over the last \(n) months"
        let source = { (value: Cents?, figures: [Cents]) in
            AskSource(icon: "calendar", title: title,
                      detail: "\(whole.shortLabel(today: today)) · \(self.count(values.count, "month"))",
                      value: value.map { self.money($0) },
                      note: phrase != nil && !certain ? self.places(places) : nil,
                      figures: figures + values.map(\.cents) + places.map(\.cents),
                      review: phrase.map { AskReview(phrase: $0, title: title, name: name, range: whole, question: ctx.question,
                                                     reviewed: found?.match.reviewed ?? false) })
        }

        // Average, highest and lowest are of the full months; "latest" is the current month so far.
        let headline: AskHeadline? = switch figureChoice(figure, from: AskTool.monthlyFigures) {
        case "average": complete.isEmpty ? nil : .money(complete.reduce(Cents(0)) { $0 + $1.cents } / Cents(complete.count), "a month on average")
        case "latest": values.last.flatMap { $0.partial ? .money($0.cents, "spent this month so far") : nil }
        case "highest": complete.map(\.cents).max().map { .money($0, "in the highest month") }
        case "lowest": complete.map(\.cents).min().map { .money($0, "in the lowest month") }
        default: nil
        }

        // Nothing at all: a plain sentence, never "$0" read as a measured fact when the places are only a guess.
        if values.allSatisfy({ $0.cents == 0 }) {
            let sentence: String
            if phrase != nil, !certain {
                sentence = "I didn't find any \(name) purchases \(span). I match purchases by what kind of place each merchant is, so I can miss some. " + AskResult.reviewToAddPlaces
            } else {
                sentence = "You didn't spend anything\(on) \(span)."
            }
            return AskResult(tool: AskToolName.monthlyTotals, source: source(nil, []),
                             detail: "No spending\(on) \(span). Answer: \(sentence)", sentence: sentence, range: whole,
                             verbatim: phrase != nil, guess: phrase != nil && !certain ? name : nil)
                .leading(with: phrase != nil && !certain ? nil : headline, figure: figure)
        }

        let lines = values.map { "- \(monthLabel($0.month)): \(money($0.cents))" }
        var facts = ""
        var figures: [Cents] = []
        var answer: String
        if complete.isEmpty {
            answer = "So far this month you've spent \(money(total))\(on)."
            figures = [total]
        } else {
            let avg = complete.reduce(Cents(0)) { $0 + $1.cents } / Cents(complete.count)
            let hi = complete.reduce(complete[0]) { $1.cents > $0.cents ? $1 : $0 }
            let lo = complete.reduce(complete[0]) { $1.cents < $0.cents ? $1 : $0 }
            figures = [avg, hi.cents, lo.cents]
            let k = complete.count
            facts = "Average of the \(k == 1 ? "complete month" : "\(k) complete months"): \(money(avg)). Highest: \(hi.month.title) \(money(hi.cents)). Lowest: \(lo.month.title) \(money(lo.cents))."
            answer = k == 1
                ? "Spending\(on) came to \(money(avg)) in the one complete month, \(hi.month.title)."
                : "Spending\(on) averaged \(money(avg)) a month over the \(k) complete months, highest in \(hi.month.title) (\(money(hi.cents))) and lowest in \(lo.month.title) (\(money(lo.cents)))."
        }
        var sentence: String
        var detailPlaces = ""
        if phrase != nil, !certain {
            let lead = "I can't be sure I found every \(name) purchase. Here's what you spent each month at the places I matched to \(name):"
            sentence = lead + "\n" + lines.joined(separator: "\n") + (facts.isEmpty ? "" : "\n" + facts) + "\n" + AskResult.reviewToMakeExact
            answer = "I can't be sure I found every \(name) purchase, but at the places I matched: " + answer
            let list = places.prefix(6).map { "\($0.name) \(money($0.cents))" }
            if !list.isEmpty { detailPlaces = " Places: \(list.joined(separator: "; "))." }
        } else {
            sentence = "Your spending\(on) by month, \(span):\n" + lines.joined(separator: "\n") + (facts.isEmpty ? "" : "\n" + facts)
            if complete.isEmpty { sentence = answer }
        }
        let monthly = values.map { "\(monthLabel($0.month)) \(money($0.cents))" }.joined(separator: "; ")
        let value = complete.isEmpty ? total : figures[0]
        return AskResult(tool: AskToolName.monthlyTotals, source: source(value, figures + [total]),
                         detail: "Spending\(on) by month, \(span) (\(whole.start.iso) to \(whole.end.iso)): \(monthly). \(facts)\(detailPlaces) Answer: \(answer)",
                         sentence: sentence, range: whole, verbatim: phrase != nil, guess: phrase != nil && !certain ? name : nil)
            .leading(with: headline, figure: figure)
    }

    // MARK: One merchant

    /// What the person has spent at one merchant, found by name the way the Merchants list finds it (names are
    /// normalized by `MerchantNormalizer`, then `MerchantDirectory.search`). The biggest spender wins a tie.
    func merchantProfile(name: String, figure: String = "") -> AskResult {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return bad(AskToolName.merchantProfile, "name is empty") }
        let rows = insights.countedRows
        let all = MerchantDirectory.build(rows: rows)
        let key = MerchantNormalizer.normalize(typed)
        // Exact key, exact name, name starting with the words, then anything that contains them; biggest first within each.
        func rank(_ m: MerchantSummary) -> Int {
            if m.id == key { return 0 }
            if m.name.lowercased() == typed.lowercased() { return 1 }
            if m.id.hasPrefix(key) || m.name.lowercased().hasPrefix(typed.lowercased()) { return 2 }
            return 3
        }
        var matches = MerchantDirectory.search(all, text: typed)
        if let exact = all.first(where: { $0.id == key }), !matches.contains(where: { $0.id == key }) { matches.insert(exact, at: 0) }
        let ranked = matches.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
        guard let m = ranked.first else {
            let sentence = "I couldn't find a merchant called \(typed)."
            return AskResult(tool: AskToolName.merchantProfile, source: nil, detail: "No merchant matches \"\(typed)\". Answer: \(sentence)", sentence: sentence)
        }
        let others = ranked.dropFirst().prefix(3).map(\.name)
        let alsoMatched = others.isEmpty ? "" : " Other merchants also matched: \(others.joined(separator: ", "))."

        let mine = MerchantDirectory.rows(for: m.id, in: rows).filter { $0.flow == .spending }
        let charges = mine.filter { $0.txn.amountCents > 0 }
        guard !charges.isEmpty else {
            let sentence = m.incomeCents > 0
                ? "I found \(m.name), but you haven't made any purchases there. It's a source of income, \(money(m.incomeCents)) in all.\(alsoMatched)"
                : "I found \(m.name), but there are no purchases there.\(alsoMatched)"
            return AskResult(tool: AskToolName.merchantProfile,
                             source: AskSource(icon: "storefront", title: m.name, detail: "All time", value: nil, figures: [m.incomeCents]),
                             detail: "\(m.name): no purchases. Answer: \(sentence)", sentence: sentence)
        }
        let gross = charges.reduce(Cents(0)) { $0 + $1.txn.amountCents }
        let average = gross / Cents(charges.count)
        let firstMonth = charges.map(\.txn.day).min()!.monthKey
        let lastMonth = charges.map(\.txn.day).max()!.monthKey
        // Last month, then this one (so far).
        let recent = MerchantDirectory.monthly(for: m.id, in: mine, today: today, months: 2)
        let last = recent[0], now = recent[1]
        let category = insights.category(m.categoryID).name
        let purchases = count(charges.count, "purchase")
        let span = firstMonth == lastMonth ? "all in \(firstMonth.title)"
            : "first in \(firstMonth.title), most recent in \(lastMonth.title)"
        let sentence = "You've spent \(money(m.spendingCents)) at \(m.name) in all, across \(purchases), \(money(average)) on average. "
            + "This month so far it's \(money(now.spendingCents)), and last month \(money(last.spendingCents)). "
            + "Your purchases there are \(span). It's filed under \(category).\(alsoMatched)"
        let detail = "\(m.name) (category \(category)), all time: \(money(m.spendingCents)) spent across \(purchases); average purchase \(money(average)); first purchase \(firstMonth.title); most recent purchase \(lastMonth.title); this month so far \(money(now.spendingCents)) (\(count(now.count, "purchase"))); last month \(money(last.spendingCents)) (\(count(last.count, "purchase"))).\(alsoMatched) Answer: You've spent \(money(m.spendingCents)) at \(m.name) in all, across \(purchases), \(money(average)) on average; \(money(now.spendingCents)) this month so far and \(money(last.spendingCents)) last month."
        let headline: AskHeadline? = switch figureChoice(figure, from: AskTool.merchantFigures) {
        case "total": .money(m.spendingCents, "spent in all")
        case "thisMonth": .money(now.spendingCents, "spent this month so far")
        case "lastMonth": .money(last.spendingCents, "spent last month")
        case "average": .money(average, "average purchase")
        default: nil
        }
        return AskResult(tool: AskToolName.merchantProfile,
                         source: AskSource(icon: "storefront", title: m.name, detail: "All time · \(purchases)",
                                           value: money(m.spendingCents),
                                           figures: [m.spendingCents, average, now.spendingCents, last.spendingCents]),
                         detail: detail, sentence: sentence).leading(with: headline, figure: figure)
    }

    // MARK: Subscriptions and bills

    /// The recurring charges the app tracks (`Insights.bills`): subscriptions first, then other bills, each with its
    /// usual amount and how often. The monthly figure is `Cadence.monthlyCents`, the same conversion budgets use.
    /// `name`: a service or several, else the tracked streams whose names the question contains as whole words. A
    /// service found decides the headline, whatever `figure` says: its charge, or with several their monthly amounts
    /// added up. A `name` that matches no tracked stream gets no headline.
    func subscriptions(name: String = "", figure: String = "", context ctx: AskContext = .init()) -> AskResult {
        let active = insights.bills.filter { $0.isActive && $0.direction == .outflow }
        guard !active.isEmpty else {
            let sentence = "I haven't found any subscriptions or recurring bills yet."
            return AskResult(tool: AskToolName.subscriptions, source: nil, detail: "No recurring charges found. Answer: \(sentence)", sentence: sentence)
        }
        func monthly(_ s: RecurringStream) -> Cents { s.cadence.monthlyCents(s.typicalCents) }
        func row(_ s: RecurringStream) -> String {
            let often = s.cadence.label.lowercased()
            let usual = "\(s.amountVaries ? "usually " : "")\(money(s.typicalCents))"
            switch s.cadence {
            case .monthly, .unknown: return "\(s.merchant) \(usual) \(s.cadence == .monthly ? "monthly" : "(how often is unclear)")"
            default: return "\(s.merchant) \(usual) \(often), about \(money(monthly(s))) a month"
            }
        }
        let sorted = { (list: [RecurringStream]) in list.sorted { (monthly($0), $1.merchant) > (monthly($1), $0.merchant) } }
        let subs = sorted(active.filter(\.isSubscription))
        let bills = sorted(active.filter { !$0.isSubscription })
        let subsTotal = subs.reduce(Cents(0)) { $0 + monthly($1) }
        let billsTotal = bills.reduce(Cents(0)) { $0 + monthly($1) }
        let all = subsTotal + billsTotal

        var detail = "Recurring charges, per month: subscriptions \(money(subsTotal)) (\(count(subs.count, "subscription"))), other bills \(money(billsTotal)) (\(count(bills.count, "bill"))), together \(money(all))."
        if !subs.isEmpty { detail += " Subscriptions: \(subs.prefix(15).map(row).joined(separator: "; "))." }
        if !bills.isEmpty { detail += " Bills: \(bills.prefix(15).map(row).joined(separator: "; "))." }
        let answer = subs.isEmpty
            ? "You have no subscriptions I can see; your \(count(bills.count, "recurring bill")) come to about \(money(billsTotal)) a month."
            : "Your \(count(subs.count, "subscription")) come to about \(money(subsTotal)) a month, and your \(count(bills.count, "other bill")) about \(money(billsTotal)), \(money(all)) in all."
        detail += " Answer: \(answer)"

        var sentence = subs.isEmpty ? "" : "Your subscriptions come to about \(money(subsTotal)) a month:\n"
            + subs.prefix(8).map { "- \(row($0))" }.joined(separator: "\n")
        if !bills.isEmpty {
            sentence += (sentence.isEmpty ? "" : "\n") + "Other recurring bills come to about \(money(billsTotal)) a month:\n"
                + bills.prefix(8).map { "- \(row($0))" }.joined(separator: "\n")
        }
        sentence += "\nIn all that's about \(money(all)) a month."
        // A year is twelve of the months the app already added up.
        let found = namedStreams(name, question: ctx.question, among: active)
        let foundMonthly = found.reduce(Cents(0)) { $0 + monthly($1) }
        let headline: AskHeadline? = if found.count == 1, let one = found.first {
            .money(one.typicalCents, "\(often(one.cadence)) for \(one.merchant)")
        } else if found.count > 1 {
            .money(foundMonthly, "a month for \(list(found.map(\.merchant)))")
        } else if !name.trimmingCharacters(in: .whitespaces).isEmpty {
            nil
        } else {
            switch figureChoice(figure, from: AskTool.subscriptionsFigures) {
            case "perMonth": .money(subsTotal, "a month in subscriptions")
            case "perYear": .money(subsTotal * 12, "a year in subscriptions")
            case "billsPerMonth": .money(billsTotal, "a month in other bills")
            case "allPerMonth": .money(all, "a month in subscriptions and bills")
            default: nil
            }
        }
        return AskResult(tool: AskToolName.subscriptions,
                         source: AskSource(icon: "repeat", title: "Subscriptions and bills",
                                           detail: "\(count(subs.count, "subscription")) · \(count(bills.count, "bill"))",
                                           value: money(all),
                                           figures: [subsTotal, billsTotal, all]
                                               + (subs + bills).prefix(30).flatMap { [$0.typicalCents, monthly($0)] }
                                               + (found.count > 1 ? found.map(monthly) + [foundMonthly] : [])),
                         detail: detail, sentence: sentence).leading(with: headline, figure: figure)
    }

    /// How often a charge comes, as it follows an amount: "a month", "every 2 weeks".
    private func often(_ c: Cadence) -> String {
        switch c {
        case .weekly: "a week"
        case .biweekly: "every 2 weeks"
        case .semimonthly: "twice a month"
        case .monthly: "a month"
        case .quarterly: "a quarter"
        case .yearly: "a year"
        case .unknown: "each time"
        }
    }

    /// The tracked streams a name, else the question, mentions: each merchant name as whole words, any case, in the
    /// order written. A longer name hides a shorter one inside it. The name also finds a merchant when all its words
    /// are words of the merchant's name ("spotify" finds "Spotify USA"); the question never does.
    func namedStreams(_ name: String, question: String, among streams: [RecurringStream]) -> [RecurringStream] {
        func mentioned(in words: String) -> [RecurringStream] {
            let text = words.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return [] }
            var picked: [(stream: RecurringStream, range: Range<String.Index>)] = []
            for s in streams.sorted(by: { $0.merchant.count > $1.merchant.count }) {
                let m = s.merchant.trimmingCharacters(in: .whitespaces)
                guard m.count >= 2,
                      let r = text.range(of: "(?<![\\p{L}\\p{N}])\(NSRegularExpression.escapedPattern(for: m))(?![\\p{L}\\p{N}])",
                                         options: [.regularExpression, .caseInsensitive]),
                      !picked.contains(where: { $0.range.overlaps(r) }) else { continue }
                picked.append((s, r))
            }
            return picked.sorted { $0.range.lowerBound < $1.range.lowerBound }.map(\.stream)
        }
        func containing(allOf words: String) -> [RecurringStream] {
            func tokens(_ text: String) -> Set<String> {
                Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
            }
            let wanted = tokens(words)
            guard !wanted.isEmpty else { return [] }
            var seen = Set<String>()
            return streams.filter { wanted.isSubset(of: tokens($0.merchant)) && seen.insert($0.merchant.lowercased()).inserted }
        }
        let byName = mentioned(in: name)
        if !byName.isEmpty { return byName }
        let byWords = containing(allOf: name)
        return byWords.isEmpty ? mentioned(in: question) : byWords
    }

    // MARK: Cash flow

    /// Income, spending and what was left for each of the last `months` months (the current one so far). Same
    /// `cashFlow(range:)` that `income()` reads, so the two always agree.
    func cashFlow(months: Int, figure: String = "") -> AskResult {
        let n = min(max(months, 1), 12)
        let current = today.monthKey
        return cashFlow(keys: (0..<n).reversed().map { current.adding(months: -$0) }, span: nil, figure: figure)
    }

    /// The cash-flow tool over these months, oldest first (months before the data are left out). `span` says them
    /// ("from August to October"); nil: "over the last N months", the months up to this one.
    func cashFlow(keys all: [MonthKey], span named: String?, figure: String = "") -> AskResult {
        let firstData = insights.summary.rows.map(\.txn.day).min()?.monthKey
        let keys = all.filter { m in firstData.map { m >= $0 } ?? false }
        guard let firstKey = keys.first else {
            let sentence = "There's no income or spending recorded yet."
            return AskResult(tool: AskToolName.cashFlow, source: nil, detail: "No transactions yet. Answer: \(sentence)", sentence: sentence)
        }
        let whole = DayRange(firstKey.firstDay, min(keys[keys.count - 1].lastDay, today))
        let flows = keys.map { (month: $0, flow: insights.summary.cashFlow(range: daysSoFar($0))) }
        let income = flows.reduce(Cents(0)) { $0 + $1.flow.income }
        let spending = flows.reduce(Cents(0)) { $0 + $1.flow.spending }
        let net = income - spending
        func left(_ f: CashFlow) -> String {
            f.net >= 0 ? "\(money(f.net)) left" : "\(money(-f.net)) over"
        }
        let span = named ?? (keys.count == 1 ? "this month so far" : "over the last \(keys.count) months")
        func line(_ x: (month: MonthKey, flow: CashFlow)) -> String {
            "\(monthLabel(x.month)): in \(money(x.flow.income)), spent \(money(x.flow.spending)), \(left(x.flow))"
        }
        // Worked out here, so "on average per month" never depends on the model dividing (or not) by itself.
        let average = Cents((Double(net) / Double(keys.count)).rounded())
        let perMonth = keys.count > 1
            ? (average >= 0 ? " That's \(money(average)) a month left over on average." : " That's \(money(-average)) a month more than came in, on average.")
            : ""
        let answer = (net >= 0
            ? "\(span.prefix(1).uppercased() + span.dropFirst()) you took in \(money(income)) and spent \(money(spending)), leaving \(money(net))."
            : "\(span.prefix(1).uppercased() + span.dropFirst()) you took in \(money(income)) and spent \(money(spending)), \(money(-net)) more than came in.")
            + perMonth
        let monthCount = Cents(keys.count)
        let headline: AskHeadline? = switch figureChoice(figure, from: AskTool.cashFlowFigures) {
        case "leftAverage": .money(average, "a month left over on average", negative: "a month more went out than came in on average")
        case "inAverage": .money(income / monthCount, "a month came in on average")
        case "spentAverage": .money(spending / monthCount, "a month spent on average")
        default: nil
        }
        let sentence = "Money in and out \(span):\n" + flows.map { "- \(line($0))" }.joined(separator: "\n") + "\n" + answer
        return AskResult(tool: AskToolName.cashFlow,
                         source: AskSource(icon: "arrow.left.arrow.right", title: "Cash flow",
                                           detail: "\(whole.shortLabel(today: today)) · \(count(keys.count, "month"))",
                                           value: money(net, signed: true),
                                           figures: [income, spending, net, abs(average)] + flows.flatMap { [$0.flow.income, $0.flow.spending, abs($0.flow.net)] }),
                         detail: "Cash flow \(span) (\(whole.start.iso) to \(whole.end.iso)): \(flows.map(line).joined(separator: "; ")). Total in \(money(income)), spent \(money(spending)), \(net >= 0 ? "left over" : "over by") \(money(abs(net)))\(keys.count > 1 ? "; per month on average \(average >= 0 ? "left over" : "over by") \(money(abs(average)))" : ""). Answer: \(answer)",
                         sentence: sentence, range: whole).leading(with: headline, figure: figure)
    }

    // MARK: Investments

    /// The Investments screen's numbers: total in the investment accounts that count toward net worth, the change
    /// since the earliest reading in the last 30 days (which includes money added or withdrawn), allocation by the
    /// security types brokers report, and the biggest holdings.
    func investments(figure: String = "") -> AskResult {
        let ledger = insights.ledger
        let counted = ledger.accounts.filter { $0.kind == .investment && $0.includeInNetWorth }
        guard !counted.isEmpty else {
            let sentence = "You don't have any investment accounts linked yet."
            return AskResult(tool: AskToolName.investments, source: nil, detail: "No investment accounts. Answer: \(sentence)", sentence: sentence)
        }
        let ids = Set(counted.map(\.id))
        let held = ledger.holdings.filter { ids.contains($0.accountID) }
        // The screen's total: the reported balance, else the holdings.
        let total = counted.reduce(Cents(0)) { sum, a in
            sum + (a.currentCents ?? held.filter { $0.accountID == a.id }.reduce(Cents(0)) { $0 + $1.valueCents })
        }
        let accountsText = count(counted.count, "account")

        // Change: the screen's own rule (earliest reading in the last 30 days), unless the newest values are stale.
        var changeText = ""
        var changeSentence = ""
        var figures: [Cents] = [total]
        var change: Cents?
        let days = insights.netWorthDays
        if let asOf = InvestmentSummary.latestValueDay(days) {
            changeText = " The latest value on file is from \(asOf.shortTitle), so there's no recent change to report."
            changeSentence = changeText
        } else if let latest = days.last(where: { $0.investmentsCents != nil }), let nowValue = latest.investmentsCents {
            let cutoff = latest.day.adding(days: -30)
            if let base = days.first(where: { $0.day >= cutoff && $0.day < latest.day && $0.investmentsCents != nil }),
               let was = base.investmentsCents {
                let delta = nowValue - was
                figures.append(delta)
                change = delta
                let dir = delta >= 0 ? "up" : "down"
                changeText = " Since \(base.day.shortTitle) the value is \(dir) \(money(abs(delta))); that includes money you added or withdrew, not only market moves."
                changeSentence = " It's \(dir) \(money(abs(delta))) since \(base.day.shortTitle), which includes any money you added or withdrew."
            }
        }

        let headline: AskHeadline? = switch figureChoice(figure, from: AskTool.investmentFigures) {
        case "total": .money(total, "invested in all")
        case "change": change.map { .money($0, "change in the last 30 days", negative: "down in the last 30 days") }
        default: nil
        }
        guard !held.isEmpty else {
            let sentence = "Your \(accountsText) hold \(money(total)). No individual holdings are reported.\(changeSentence)"
            return AskResult(tool: AskToolName.investments,
                             source: AskSource(icon: "chart.line.uptrend.xyaxis", title: "Investments", detail: accountsText,
                                               value: money(total), figures: figures),
                             detail: "Investments: \(money(total)) across \(accountsText); no holdings reported.\(changeText) Answer: \(sentence)",
                             sentence: sentence).leading(with: headline, figure: figure)
        }

        // Allocation by type, the screen's grouping.
        let securities = Dictionary(ledger.securities.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var byClass: [String: Cents] = [:]
        var bySecurity: [String: Cents] = [:]
        for h in held {
            byClass[AssetClass.name(securities[h.securityID]?.type), default: 0] += h.valueCents
            bySecurity[h.securityID, default: 0] += h.valueCents
        }
        let heldTotal = held.reduce(Cents(0)) { $0 + $1.valueCents }
        let classes = byClass.filter { $0.value > 0 }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
        let top = bySecurity.filter { $0.value > 0 }
            .sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(5).map { id, cents -> (String, Cents) in
                let s = securities[id]
                let label = s.map { sec in sec.ticker.map { $0.isEmpty ? sec.name : "\(sec.name) (\($0))" } ?? sec.name } ?? "Unknown holding"
                return (label, cents)
            }
        let allocation = classes.map { "\($0.key) \(wholePercent($0.value, of: heldTotal))" }.joined(separator: ", ")
        let topText = top.map { "\($0.0) \(money($0.1)) (\(wholePercent($0.1, of: heldTotal)))" }
        figures += top.map(\.1)
        // One without a value may be the biggest.
        let unvalued = held.filter { $0.reportedValueCents == nil }.count
        let which = unvalued < held.count ? "\(unvalued) of the \(held.count) holdings" : held.count == 1 ? "the holding" : "the \(held.count) holdings"
        let left = "Your bank left out what \(which) \(unvalued == 1 ? "is" : "are") worth."
        let biggest = unvalued > 0 ? left : "Your biggest holding is \(top.first?.0 ?? "unknown") at \(money(top.first?.1 ?? 0))."
        let answer = "Your \(accountsText) hold \(money(total)).\(changeSentence) \(biggest)"
        var sentence = "Your \(accountsText) hold \(money(total)).\(changeSentence)"
        if unvalued == 0 || !top.isEmpty {
            sentence += "\nBy type: \(allocation)."
            sentence += "\nBiggest holdings:\n" + top.map { "- \($0.0) \(money($0.1))" }.joined(separator: "\n")
        }
        if unvalued > 0 { sentence += "\n\(left)" }
        return AskResult(tool: AskToolName.investments,
                         source: AskSource(icon: "chart.line.uptrend.xyaxis", title: "Investments",
                                           detail: "\(accountsText) · \(count(held.count, "holding"))", value: money(total), figures: figures),
                         detail: "Investments: \(money(total)) across \(accountsText), \(count(held.count, "holding")).\(changeText) Allocation of the holdings by type: \(allocation). Top holdings: \(topText.joined(separator: "; ")). Answer: \(answer)",
                         sentence: sentence).leading(with: headline, figure: figure)
    }
}
