import Foundation

/// The answers for spending and income: what each question kind shows (what Apple checks, and the answer's title)
/// and the answer itself, worked out by code from the reading alone. Nil when the reading doesn't make an answer
/// (no store named, nothing to pay).
extension Questions {
    /// What the answer says, before its lead lines: its description, its text and the figures in it.
    struct Draft {
        var description: String
        var text: String
        var figures: [Cents]
    }

    /// Each kind's answer. The lines to say first (a guess, or what the data can't separate) come from the reading.
    /// A list of places counts the places the AI picked until the person saves the list; then exactly theirs.
    public func answer(_ kind: QuestionKind, _ r: Reading) async -> QuestionAnswer? {
        guard hasWhatItNeeds(kind, r) else { return nil }
        // Each list's places are found first (the figures below are worked out from them, without waiting).
        var me = self
        var lists: [(phrase: String, title: String, reviewed: Bool)] = []
        for case .list(let phrase, let title) in r.things where !lists.contains(where: { $0.phrase == phrase }) {
            let match = await data.merchants(for: phrase, in: nil).match
            me.counted[phrase] = match.counted
            lists.append((phrase, title, match.reviewed))
        }
        guard let draft = Self.spendingAndIncome.contains(kind.id) ? me.spendingAnswer(kind, r) : me.otherAnswer(kind, r) else { return nil }
        var lead = ""
        if !r.loose.isEmpty { lead = k.guessLine(r.loose) + " " }
        for note in r.notes { lead += note + " " }
        var answer = QuestionAnswer(description: draft.description, text: lead + draft.text, figures: draft.figures)
        if !lists.isEmpty { me.addPlaces(to: &answer, lists, kind, r) }
        answer.chart = me.chart(kind, r)
        return answer
    }

    /// Where a list's places are counted: the period the answer is about (the widest one, where it says two).
    func placesRange(_ kind: QuestionKind, _ r: Reading) -> DayRange {
        switch kind.id {
        case "spendAverage":
            let months = k.averagedMonths(r.overMonths ?? 6)
            if let first = months.first, let last = months.last { return DayRange(first.firstDay, k.monthRange(last).end) }
            return thisMonth.range
        case "monthCompare":
            let pair = r.months.count == 2 ? r.months : [today.monthKey, today.monthKey.previous]
            let a = k.monthRange(pair[0]), b = k.monthRange(pair[1])
            return DayRange(min(a.start, b.start), max(a.end, b.end))
        case "spendOn": return r.period?.range ?? k.thisYear
        default: return (r.period ?? thisMonth).range
        }
    }

    /// Says which places each list counted (the top 5, then how many more), and, until the person saves the list,
    /// that the AI picked them. The first list is what the screen opens to change.
    private func addPlaces(to answer: inout QuestionAnswer, _ lists: [(phrase: String, title: String, reviewed: Bool)],
                           _ kind: QuestionKind, _ r: Reading) {
        let range = placesRange(kind, r)
        let asked = sentence(kind, r).map { part -> String in
            switch part { case .words(let w): return w; case .blank(let b): return b.text }
        }.joined()
        for (i, list) in lists.enumerated() {
            let counted = self.counted[list.phrase] ?? []
            let places = s.merchantCandidates(in: range).filter { counted.contains($0.key) && $0.cents > 0 }
                .sorted { ($1.cents, $0.name) < ($0.cents, $1.name) }
            let top = places.prefix(5), more = places.count - top.count
            if top.isEmpty {
                answer.text += " No places on your \(list.phrase) list had spending in that time."
            } else {
                let rows = top.map { "\($0.name) \(money($0.cents))" }
                let tail = more > 0 ? ", and \(more) more \(more == 1 ? "place" : "places")" : ""
                answer.text += " Places counted for \(list.phrase): " + rows.joined(separator: ", ") + tail + "."
                answer.figures += top.map(\.cents)
            }
            if !list.reviewed { answer.text += " These places were picked by AI. Check places to change them." }
            if i == 0 {
                let review = AskReview(phrase: list.phrase, title: list.title, name: list.phrase, range: range,
                                       question: asked, reviewed: list.reviewed)
                answer.places = PlacesUsed(title: list.title, places: places, checked: list.reviewed, review: review)
            }
        }
    }

    /// A reading too short for its kind (no bill, one account where two are compared, ...) has no answer.
    func hasWhatItNeeds(_ kind: QuestionKind, _ r: Reading) -> Bool {
        switch kind.id {
        case "spendOn", "purchaseCount": return r.things.count >= 1
        case "spendCompare": return r.things.count >= 2
        case "balance": return r.accounts.count >= 1
        case "balanceCompare": return r.accounts.count >= 2
        case "recurringOne": return r.streams.count >= 1
        case "recurringCompare": return r.streams.count >= 2
        default: return true
        }
    }

    static let spendingAndIncome: Set<String> = [
        "spendTotal", "spendOn", "spendCompare", "spendByCategory", "topStores", "purchaseCount", "spendAverage",
        "monthCompare", "monthRank", "bigPurchases", "incomeIn", "incomeAverage", "nextPaycheck", "cashFlow",
    ]

    func done(_ what: String, _ text: String, _ figs: [Cents]) -> Draft { Draft(description: what, text: text, figures: figs) }

    func spent(_ t: Thing, _ r: DayRange) -> SubjectSpending {
        switch t {
        case .category(let id): return s.spending(on: .category(id), in: r)
        case .store(let n): return spentAtStore(n, r)
        // The merchants a list counts were found before the answer (see `answer`).
        case .list(let phrase, _): return s.spending(on: .phrase(phrase), in: r, merchants: counted[phrase] ?? [])
        }
    }

    private func spentAtStore(_ n: String, _ r: DayRange) -> SubjectSpending {
        let key = MerchantMatch.key(n)
        return s.spending(on: .phrase(key), in: r,
                          merchants: Set(s.merchantCandidates(in: nil).filter { MerchantMatch.key($0.name) == key }.map(\.key)))
    }

    func purchases(_ n: Int) -> String { n == 1 ? "1 purchase" : "\(n) purchases" }
    func monthLabel(_ m: MonthKey) -> String { m == today.monthKey ? "\(k.monthName(m)) so far" : k.monthName(m) }
    var thisMonth: Period { Period(range: k.monthRange(today.monthKey), words: "this month") }

    func spendingAnswer(_ type: QuestionKind, _ d: Reading) -> Draft? {
        let k = self.k
        switch type.id {
        case "spendTotal":
            let p = d.period ?? thisMonth
            let total = s.totalSpending(range: p.range), n = s.spending(on: .all, in: p.range).count
            let top = s.spendingByCategory(range: p.range).filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(3)
            var t = "You spent \(money(total)) \(p.words), across \(purchases(n))."
            if !top.isEmpty { t += " Most went to " + top.map { "\(ins.category($0.key).name) (\(money($0.value)))" }.joined(separator: ", ") + "." }
            return done("Total spending \(p.words)", t, [total] + top.map(\.value))

        case "spendOn":
            let t0 = d.things[0]
            if let p = d.period {
                let x = spent(t0, p.range)
                return done("Spending \(k.onThing(t0)) \(p.words)", "You spent \(money(x.cents)) \(k.onThing(t0)) \(p.words), across \(purchases(x.count)).", [x.cents])
            }
            let m = spent(t0, thisMonth.range), y = spent(t0, k.thisYear)
            return done("Spending \(k.onThing(t0)) this month and this year",
                        "You spent \(money(m.cents)) \(k.onThing(t0)) this month and \(money(y.cents)) this year (\(purchases(y.count))).", [m.cents, y.cents])

        case "spendCompare":
            let p = d.period ?? thisMonth
            let rows = d.things.map { ($0, spent($0, p.range).cents) }
            let sum = rows.reduce(Cents(0)) { $0 + $1.1 }
            var t = "You spent " + rows.map { "\(money($0.1)) \(k.onThing($0.0))" }.joined(separator: " and ") + " \(p.words), \(money(sum)) together."
            t += k.biggest(rows.map { (k.name($0.0), $0.1) }, "is where you spent more")
            let sorted = rows.map(\.1).sorted(by: >)
            return done("Spending " + rows.map { k.onThing($0.0) }.joined(separator: " and ") + " \(p.words), side by side", t,
                        rows.map(\.1) + [sum, sorted[0] - sorted[1]])

        case "spendByCategory":
            // No period: where the money goes, so this year rather than ten days of this month; "a month" is this month.
            let p = d.period ?? Period(range: k.thisYear, words: "this year")
            let total = s.totalSpending(range: p.range)
            let cats = s.spendingByCategory(range: p.range).filter { $0.value > 0 }.sorted { $0.value > $1.value }
            let t = "You spent \(money(total)) \(p.words). By category: "
                + cats.map { "\(ins.category($0.key).name) \(money($0.value)) (\(k.pct($0.value, of: total)))" }.joined(separator: ", ") + "."
            return done("Spending by category \(p.words)", t, [total] + cats.map(\.value))

        case "topStores":
            let p = d.period ?? Period(range: k.thisYear, words: "this year")
            let top = s.merchantCandidates(in: p.range).filter { $0.cents > 0 }.sorted { $0.cents > $1.cents }.prefix(5)
            guard !top.isEmpty else { return done("The places you spent the most \(p.words)", "You didn't spend anything \(p.words).", []) }
            let t = "Where you spent the most \(p.words): " + top.map { "\($0.name) \(money($0.cents)) (\(purchases($0.count)))" }.joined(separator: ", ") + "."
            return done("The places you spent the most \(p.words)", t, top.map(\.cents))

        case "purchaseCount":
            let p = d.period ?? thisMonth
            let x = spent(d.things[0], p.range)
            return done("How many purchases \(k.onThing(d.things[0])) \(p.words)",
                        "You made \(purchases(x.count)) \(k.onThing(d.things[0])) \(p.words), \(money(x.cents)) in all.", [x.cents])

        case "spendAverage":
            // Only the months the data covers in full: a month before the data started is not a month of zero spending.
            let months = k.averagedMonths(d.overMonths ?? 6)
            guard !months.isEmpty else { return nil }
            let t0 = d.things.first
            let per = months.map { m in (m, t0.map { spent($0, k.monthRange(m)).cents } ?? s.totalSpending(range: k.monthRange(m))) }
            let avg = per.reduce(Cents(0)) { $0 + $1.1 } / Cents(per.count)
            let lo = per.min { $0.1 < $1.1 }!, hi = per.max { $0.1 < $1.1 }!
            let on = t0.map { " " + k.onThing($0) } ?? ""
            let t = "You spend about \(money(avg)) a month\(on), averaged over the last \(months.count) full months (\(k.monthName(months[0])) to \(k.monthName(months.last!)))."
                + " The lowest was \(k.monthName(lo.0)) at \(money(lo.1)) and the highest \(k.monthName(hi.0)) at \(money(hi.1))."
            return done("Average monthly spending\(on) over the last \(months.count) full months", t, [avg] + per.map(\.1))

        case "monthCompare":
            let (a, b) = d.months.count == 2 ? (d.months[0], d.months[1]) : (today.monthKey, today.monthKey.previous)
            let ra = k.monthRange(a), rb = k.monthRange(b)
            let things = d.things
            func tot(_ r: DayRange) -> Cents { things.isEmpty ? s.totalSpending(range: r) : things.reduce(Cents(0)) { $0 + spent($1, r).cents } }
            let ta = tot(ra), tb = tot(rb), diff = ta - tb
            let on = things.isEmpty ? "" : " " + (things.count == 1 ? k.onThing(things[0]) : "on " + things.map(k.name).joined(separator: " and "))
            var t = "You spent \(money(ta))\(on) in \(monthLabel(a)) and \(money(tb)) in \(monthLabel(b)): \(money(abs(diff))) \(diff >= 0 ? "more" : "less")."
            var figs = [ta, tb, abs(diff)]
            if things.count >= 2 {
                t += " " + things.map { x in "\(k.name(x)) \(money(spent(x, ra).cents)) against \(money(spent(x, rb).cents))" }.joined(separator: "; ") + "."
                figs += things.flatMap { [spent($0, ra).cents, spent($0, rb).cents] }
            } else if things.isEmpty {
                let ca = s.spendingByCategory(range: ra), cb = s.spendingByCategory(range: rb)
                let changes = Set(ca.keys).union(cb.keys).map { ($0, (ca[$0] ?? 0) - (cb[$0] ?? 0)) }.sorted { abs($0.1) > abs($1.1) }.prefix(3)
                if !changes.isEmpty {
                    t += " The biggest changes: " + changes.map { id, _ in "\(ins.category(id).name) \(money(ca[id] ?? 0)) against \(money(cb[id] ?? 0))" }.joined(separator: "; ") + "."
                    figs += changes.flatMap { [ca[$0.0] ?? 0, cb[$0.0] ?? 0, abs($0.1)] }
                }
            }
            return done("Spending\(on) in \(monthLabel(a)) against \(monthLabel(b))", t, figs)

        case "monthRank":
            let months = (1..<today.month).map { MonthKey(year: today.year, month: $0) }
            guard !months.isEmpty else { return nil }
            let per = months.map { ($0, s.totalSpending(range: k.monthRange($0))) }
            let lo = per.min { $0.1 < $1.1 }!, hi = per.max { $0.1 < $1.1 }!
            let now = s.totalSpending(range: thisMonth.range)
            let t = "Of this year's full months, you spent the most in \(k.monthName(hi.0)) (\(money(hi.1))) and the least in \(k.monthName(lo.0)) (\(money(lo.1)))."
                + " \(k.monthName(today.monthKey)) so far: \(money(now))."
            return done("This year's months ranked by spending, highest and lowest", t, per.map(\.1) + [now])

        case "bigPurchases":
            guard let amt = d.amount else { return nil }
            let p = d.period ?? thisMonth
            var tq = TransactionQuery()
            tq.minCents = amt
            tq.period = .between(p.range)
            let r = k.data.findTransactions(query: tq, merchants: nil)
            return done("Single purchases over \(money(amt)) \(p.words)", r.sentence,
                        (r.source?.figures ?? []) + AnswerCheck.amounts(in: r.detail) + AnswerCheck.amounts(in: r.sentence) + [amt])

        case "incomeIn":
            let p = d.period ?? Period(range: k.monthRange(today.monthKey.previous), words: "last month")
            let f = s.cashFlow(range: p.range)
            let types = s.income(range: p.range).filter { $0.cents > 0 }
            var t = "\(money(f.income)) came in \(p.words)"
            if types.count > 1 { t += ": " + types.map { "\(ins.category($0.categoryID).name) \(money($0.cents))" }.joined(separator: ", ") }
            return done("Income \(p.words)", t + ".", [f.income] + types.map(\.cents))

        case "incomeAverage":
            let months = k.averagedMonths(d.overMonths ?? 6)
            guard !months.isEmpty else { return nil }
            let per = months.map { ($0, s.cashFlow(range: k.monthRange($0)).income) }
            let avg = k.averageIncome(months: months.count)
            let lo = per.min { $0.1 < $1.1 }!, hi = per.max { $0.1 < $1.1 }!
            let t = "Your income averaged \(money(avg)) a month over the last \(months.count) full months (\(k.monthName(months[0])) to \(k.monthName(months.last!))),"
                + " from \(money(lo.1)) in \(k.monthName(lo.0)) to \(money(hi.1)) in \(k.monthName(hi.0))."
            return done("Average monthly income over the last \(months.count) full months", t, [avg] + per.map(\.1))

        case "nextPaycheck":
            let pays = ins.upcoming(days: 45).filter { $0.kind == .income }
            guard let pay = pays.first else { return nil }
            var t = "Your next paycheck, about \(money(pay.cents)), is expected \(k.day(pay.day))."
            if pays.count > 1 { t += " The one after, about \(money(pays[1].cents)), \(k.day(pays[1].day))." }
            return done("Your next expected paycheck", t, pays.map(\.cents))

        case "cashFlow":
            if let n = d.overMonths {
                let a = k.cashFlow(months: n)
                return done("Income against spending over the last \(n) months, with the monthly average", a.text, a.figures)
            }
            if let p = d.period {
                let f = s.cashFlow(range: p.range)
                let t = "\(p.words.prefix(1).uppercased() + p.words.dropFirst()) \(money(f.income)) came in and you spent \(money(f.spending)), "
                    + (f.net >= 0 ? "leaving \(money(f.net))." : "\(money(-f.net)) more than came in.")
                return done("Income against spending \(p.words)", t, [f.income, f.spending, abs(f.net)])
            }
            let n = min(6, max(1, fullMonthsOfData()))
            let a = k.cashFlow(months: n)
            return done("Income against spending over the last \(n) months, with the monthly average left over", a.text, a.figures)

        default:
            return nil
        }
    }
}
