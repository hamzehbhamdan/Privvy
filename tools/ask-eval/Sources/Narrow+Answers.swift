import Foundation
@testable import MoneyCore

/// Each narrow type's answer, written by code from the details: what it shows (for Apple's confirmation and the
/// answer's title), and the answer. Nil when the details don't make an answer (no store named, nothing to pay).
extension Narrow {
    func spent(_ t: Skills.Thing, _ r: DayRange) -> SubjectSpending {
        switch t {
        case .category(let id): return s.spending(on: .category(id), in: r)
        case .store(let n):
            let k = MerchantMatch.key(n)
            return s.spending(on: .phrase(k), in: r,
                              merchants: Set(s.merchantCandidates(in: nil).filter { MerchantMatch.key($0.name) == k }.map(\.key)))
        }
    }

    func purchases(_ n: Int) -> String { n == 1 ? "1 purchase" : "\(n) purchases" }
    func monthLabel(_ m: MonthKey) -> String { m == today.monthKey ? "\(skills.monthName(m)) so far" : skills.monthName(m) }
    var thisMonth: (range: DayRange, words: String) { (skills.monthRange(today.monthKey), "this month") }
    func spanWords(_ r: NetWorthRange) -> String {
        switch r {
        case .oneWeek: return "the last week"
        case .oneMonth: return "the last month"
        case .threeMonths: return "the last 3 months"
        case .sixMonths: return "the last 6 months"
        case .oneYear: return "the last year"
        default: return "all your history"
        }
    }

    func answer(_ type: NarrowType, _ d: Details, _ q: String) async -> (String, SkillAnswer)? {
        let k = skills
        var guesses: [String] = []
        var lead = ""
        if !d.loose.isEmpty { lead = k.guessLine(d.loose) + " "; guesses = ["category"] }
        // Kinds of income or spending the data doesn't separate: say so, then show what it has.
        if ["incomeIn", "incomeAverage", "cashFlow"].contains(type.id) {
            let kinds = ins.ledger.categories.filter { $0.kind == .income }.map { $0.name.lowercased() }
            if let w = ["freelance", "side", "gig", "bonus", "tips", "commission", "dividend", "refund", "rental", "contract"]
                .first(where: { w in k.lower(q).range(of: #"\b"# + w + #"s?\b"#, options: .regularExpression) != nil && !kinds.contains { $0.contains(w) } }) {
                lead += "I can't tell which of it is \(w) income; here's everything that came in. "
            }
        }
        if ["spendTotal", "spendByCategory"].contains(type.id),
           let w = ["essentials", "essential", "needs", "wants", "necessities", "discretionary", "fixed costs", "fun money"].first(where: { k.has(q, $0) }) {
            lead += "I can't tell which spending counts as \(w); here it is by category. "
        }
        func done(_ what: String, _ text: String, _ figs: [Cents], tools: [String] = []) -> (String, SkillAnswer) {
            (what, SkillAnswer(text: lead + text, tools: tools, figures: figs, guesses: guesses))
        }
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
            let p = d.period ?? (k.has(q, "a month", "per month", "monthly", "each month") ? thisMonth : (k.thisYear, "this year"))
            let total = s.totalSpending(range: p.range)
            let cats = s.spendingByCategory(range: p.range).filter { $0.value > 0 }.sorted { $0.value > $1.value }
            let t = "You spent \(money(total)) \(p.words). By category: "
                + cats.map { "\(ins.category($0.key).name) \(money($0.value)) (\(k.pct($0.value, of: total)))" }.joined(separator: ", ") + "."
            return done("Spending by category \(p.words)", t, [total] + cats.map(\.value))

        case "topStores":
            let p = d.period ?? (k.thisYear, "this year")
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
            let months = k.fullMonths(averageMonths(q))
            let t0 = d.things.first
            let per = months.map { m in (m, t0.map { spent($0, k.monthRange(m)).cents } ?? s.totalSpending(range: k.monthRange(m))) }
            let avg = per.reduce(Cents(0)) { $0 + $1.1 } / Cents(per.count)
            let lo = per.min { $0.1 < $1.1 }!, hi = per.max { $0.1 < $1.1 }!
            let on = t0.map { " " + k.onThing($0) } ?? ""
            let t = "You spend about \(money(avg)) a month\(on), averaged over the last \(months.count) full months (\(k.monthName(months[0])) to \(k.monthName(months.last!)))."
                + " The lowest was \(k.monthName(lo.0)) at \(money(lo.1)) and the highest \(k.monthName(hi.0)) at \(money(hi.1))."
            return done("Average monthly spending\(on) over the last \(months.count) full months", t, [avg] + per.map(\.1))

        case "monthCompare":
            let (a, b) = d.months ?? (today.monthKey, today.monthKey.previous)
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
                        (r.source?.figures ?? []) + AnswerCheck.amounts(in: r.detail) + AnswerCheck.amounts(in: r.sentence) + [amt], tools: [r.tool])

        case "incomeIn":
            let p = d.period ?? (k.monthRange(today.monthKey.previous), "last month")
            let f = s.cashFlow(range: p.range)
            let types = s.income(range: p.range).filter { $0.cents > 0 }
            var t = "\(money(f.income)) came in \(p.words)"
            if types.count > 1 { t += ": " + types.map { "\(ins.category($0.categoryID).name) \(money($0.cents))" }.joined(separator: ", ") }
            return done("Income \(p.words)", t + ".", [f.income] + types.map(\.cents))

        case "incomeAverage":
            let months = k.fullMonths(averageMonths(q))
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
            if let n = k.monthsSpan(q) {
                let a = k.cashFlow(months: n)
                return done("Income against spending over the last \(n) months, with the monthly average", a.text, a.figures, tools: a.tools)
            }
            if let p = d.period {
                let f = s.cashFlow(range: p.range)
                let t = "\(p.words.prefix(1).uppercased() + p.words.dropFirst()) \(money(f.income)) came in and you spent \(money(f.spending)), "
                    + (f.net >= 0 ? "leaving \(money(f.net))." : "\(money(-f.net)) more than came in.")
                return done("Income against spending \(p.words)", t, [f.income, f.spending, abs(f.net)])
            }
            let a = k.cashFlow(months: 6)
            return done("Income against spending over the last 6 months, with the monthly average left over", a.text, a.figures, tools: a.tools)

        case "balance":
            var t = d.accounts.map { a in a.kind == "card" || a.kind == "cards" ? "\(a.label): you owe \(money(a.cents))" : "\(a.label): \(money(a.cents))" }
                .joined(separator: ". ") + "."
            let owed = { (a: Acct) in a.kind == "card" || a.kind == "cards" }
            var figs = d.accounts.map(\.cents)
            if d.accounts.count >= 2, !d.accounts.contains(where: owed) {
                let sum = d.accounts.reduce(Cents(0)) { $0 + $1.cents }
                t += " Together \(money(sum))."
                figs.append(sum)
            }
            // One investment account: its share of all investments.
            let invested = k.parts.cents(.investments)
            if d.accounts.count == 1, d.accounts[0].kind == "investment", invested > 0 {
                t += " That's \(k.pct(d.accounts[0].cents, of: invested)) of your \(money(invested)) in investments."
                figs.append(invested)
            }
            return done("The balance of " + d.accounts.map(\.label).joined(separator: " and "), t, figs)

        case "allBalances":
            let p = k.parts
            let t = "Your accounts: " + k.visibleAccounts.map { "\($0.name) \(money($0.currentCents ?? 0))" }.joined(separator: ", ")
                + ". In all: \(money(k.cashAndSavings)) in checking and savings, \(money(p.cents(.investments))) in investments and"
                + " \(money(p.debtsCents)) owed on cards. Net worth: \(money(ins.netWorthCents))."
            return done("Every account's balance, with totals", t,
                        k.visibleAccounts.compactMap(\.currentCents) + [k.cashAndSavings, p.cents(.investments), p.debtsCents, ins.netWorthCents])

        case "cardDebt":
            let owed = k.parts.debtsCents
            let t = "You owe \(money(owed)) across your cards: " + k.cards.map { "\($0.name) \(money($0.currentCents ?? 0))" }.joined(separator: ", ") + "."
            return done("What you owe on your cards", t, [owed] + k.cards.compactMap(\.currentCents))

        case "balanceCompare":
            let a = d.accounts[0]
            // "Is my 401k bigger than my checking and savings combined": the first against the rest together.
            let rest = Array(d.accounts.dropFirst())
            let b = rest.count == 1 ? rest[0]
                : Acct(label: rest.map(\.label).joined(separator: " and ") + " together", cents: rest.reduce(Cents(0)) { $0 + $1.cents }, kind: "account")
            let diff = a.cents - b.cents
            let t = "\(a.label): \(money(a.cents)). \(b.label): \(money(b.cents)). \(diff >= 0 ? a.label : b.label) is \(money(abs(diff))) more."
            return done("\(a.label) and \(b.label) side by side, with the difference", t, [a.cents, b.cents, abs(diff)])

        case "netWorth":
            let p = k.parts
            let now = ins.netWorthCents
            let t = "Your net worth is \(money(now)): checking \(money(p.cents(.cash))), savings \(money(p.cents(.savings))) and investments \(money(p.cents(.investments))), less \(money(p.debtsCents)) owed on cards."
            return done("Your net worth now and what it's made of", t, [now, p.cents(.cash), p.cents(.savings), p.cents(.investments), p.debtsCents, p.cents(.otherAssets)])

        case "netWorthChange":
            let spans = netWorthSpans(q)
            if spans.count >= 2 {
                let cs = spans.prefix(2).compactMap { r in NetWorthSeries.change(ins.netWorthDays, over: r, today: today).map { (r, $0) } }
                guard cs.count == 2 else { return nil }
                let t = cs.map { "Over \(spanWords($0.0)) your net worth went \($0.1.deltaCents >= 0 ? "up" : "down") \(money(abs($0.1.deltaCents))), from \(money($0.1.startCents))" }
                    .joined(separator: ". ") + ". It's \(money(ins.netWorthCents)) now."
                return done("How net worth changed over \(spanWords(cs[0].0)) and over \(spanWords(cs[1].0))", t,
                            cs.flatMap { [abs($0.1.deltaCents), $0.1.startCents] } + [ins.netWorthCents])
            }
            let span = d.span ?? .oneMonth
            guard let c = NetWorthSeries.change(ins.netWorthDays, over: span, today: today) else { return nil }
            let t = "Over \(spanWords(span)) your net worth went \(c.deltaCents >= 0 ? "up" : "down") \(money(abs(c.deltaCents))), from \(money(c.startCents)) to \(money(c.endCents))."
            return done("How net worth changed over \(spanWords(span))", t, [abs(c.deltaCents), c.startCents, c.endCents])

        case "netWorthHigh":
            let span = d.span ?? .oneYear
            guard let c = NetWorthSeries.change(ins.netWorthDays, over: span, today: today) else { return nil }
            let t = "Over \(spanWords(span)) your net worth was highest at \(money(c.maxCents)) and lowest at \(money(c.minCents)). It started at \(money(c.startCents)) and is \(money(ins.netWorthCents)) now, \(c.deltaCents >= 0 ? "up" : "down") \(money(abs(c.deltaCents)))."
            return done("The highest and lowest net worth over \(spanWords(span))", t, [c.maxCents, c.minCents, c.startCents, ins.netWorthCents, abs(c.deltaCents)])

        case "investments":
            let r = k.data.investments()
            return done("What your investments are worth, the last month's change and the biggest holdings", r.sentence,
                        (r.source?.figures ?? []) + AnswerCheck.amounts(in: r.detail), tools: [r.tool])

        case "budgetLeft":
            let sm = ins.budget(month: today.monthKey).summary
            let t = "This month's plan is \(money(sm.planTotalCents)). You've spent \(money(sm.spentCents)), and \(money(sm.freeToSpendCents)) is left to spend after \(money(sm.billsDueCents)) of bills still due."
            return done("This month's budget: plan, spent so far and left to spend", t, [sm.planTotalCents, sm.spentCents, sm.freeToSpendCents, sm.billsDueCents])

        case "budgetCategory":
            guard case .category(let id) = d.things.first else { return nil }
            let m = d.month ?? today.monthKey
            guard let line = ins.budget(month: m).lines.first(where: { $0.category == id }) else { return nil }
            let past = m < today.monthKey
            let name = ins.category(id).name, when = past ? "in \(k.monthName(m))" : "this month"
            let over = line.spentCents - line.targetCents
            var t = "Your \(name) budget \(when) is \(money(line.targetCents)); you've spent \(money(line.spentCents))"
            if past || over > 0 { t += over > 0 ? ", \(money(over)) over." : ", \(money(-over)) under." }
            else { t += " so far, \(money(-over)) under, and you're on pace for about \(money(line.projectedCents))." }
            return done("Your \(name) budget \(when)", t, [line.targetCents, line.spentCents, abs(over), line.projectedCents])

        case "budgetOver":
            let m = d.month ?? today.monthKey
            let past = m < today.monthKey
            let b = ins.budget(month: m)
            let when = past ? "in \(k.monthName(m))" : "this month"
            let over = b.lines.filter { past ? $0.spentCents > $0.targetCents : $0.status == .overPace || $0.spentCents > $0.targetCents }
            let sm = b.summary
            let lead = past ? "In \(k.monthName(m)) you spent \(money(sm.spentCents)) against a \(money(sm.planTotalCents)) plan. " : ""
            let t = lead + (over.isEmpty ? "No category is over budget \(when)."
                : (past ? "Over budget \(when): " : "Over budget or over pace this month: ")
                    + over.map { "\(ins.category($0.category).name) (\(money($0.spentCents)) spent of \(money($0.targetCents)))" }.joined(separator: ", ") + ".")
            return done("Categories over budget \(when)", t, over.flatMap { [$0.spentCents, $0.targetCents] } + (past ? [sm.spentCents, sm.planTotalCents] : []))

        case "budgetProjection":
            let sm = ins.budget(month: today.monthKey).summary
            let d0 = sm.projectedTotalCents - sm.planTotalCents
            let t = "At this pace you'd spend about \(money(sm.projectedTotalCents)) this month, against a \(money(sm.planTotalCents)) plan: about \(money(abs(d0))) \(d0 > 0 ? "over" : "under"). That's a projection; you've spent \(money(sm.spentCents)) so far."
            return done("This month's projected spending against the plan", t, [sm.projectedTotalCents, sm.planTotalCents, abs(d0), sm.spentCents])

        case "budgetPastMonth":
            guard let m = d.month, m < today.monthKey else { return nil }
            let sm = ins.budget(month: m).summary
            let d0 = sm.spentCents - sm.planTotalCents
            let t = "In \(k.monthName(m)) you spent \(money(sm.spentCents)) against a \(money(sm.planTotalCents)) plan: \(money(abs(d0))) \(d0 > 0 ? "over" : "under")."
            return done("\(k.monthName(m))'s spending against its budget", t, [sm.spentCents, sm.planTotalCents, abs(d0)])

        case "subscriptions":
            let subs = k.activeOut.filter(\.isSubscription)
            let list = subs.map { b in "\(b.merchant) \(money(b.typicalCents))" + (b.nextDay.map { " (next \(k.day($0)))" } ?? "") }.joined(separator: ", ")
            let t = "You have \(subs.count) subscriptions, \(money(k.subsMonthly)) a month (\(money(k.subsMonthly * 12)) a year): " + list + "."
            return done("Your subscriptions and what they cost", t, [k.subsMonthly, k.subsMonthly * 12] + subs.map(\.typicalCents))

        case "recurringOne":
            let b = d.streams[0]
            let m = k.monthly(b)
            var t = "\(b.merchant) is \(money(b.typicalCents))" + (m != b.typicalCents ? ", about \(money(m)) a month" : " a month") + ", \(money(m * 12)) a year"
            if let next = b.nextDay { t += "; the next one is due \(k.day(next))" }
            return done("What \(b.merchant) costs a month and a year, and when it's next due", t + ".", [b.typicalCents, m, m * 12])

        case "recurringCompare":
            let two = Array(d.streams.prefix(2))
            let t = two.map { b in "\(b.merchant) is \(money(b.typicalCents))" + (b.nextDay.map { ", next due \(k.day($0))" } ?? "") }.joined(separator: "; ") + "."
                + k.biggest(two.map { ($0.merchant, $0.typicalCents) })
            return done("\(two[0].merchant) and \(two[1].merchant) side by side", t, two.map(\.typicalCents) + [abs(two[0].typicalCents - two[1].typicalCents)])

        case "billsTotal":
            let bills = k.activeOut.filter { !$0.isSubscription }
            let t = "Your bills come to \(money(k.billsMonthly)) a month (\(k.subscriptionList(bills))), and subscriptions \(money(k.subsMonthly)): \(money(k.billsMonthly + k.subsMonthly)) a month in all."
            return done("What your recurring bills and subscriptions cost a month", t,
                        [k.billsMonthly, k.subsMonthly, k.billsMonthly + k.subsMonthly] + bills.map(\.typicalCents))

        case "upcoming":
            let days = d.days ?? 30
            let due = ins.upcoming(days: days).filter { $0.kind != .income }
            let total = due.reduce(Cents(0)) { $0 + $1.cents }
            let window = days == 1 ? "tomorrow" : "in the next \(days) days (through \(k.day(today.adding(days: days))))"
            let t = due.isEmpty ? "Nothing is due \(window)."
                : "\(money(total)) is due \(window): " + due.map { "\($0.title) \(money($0.cents)) on \(k.day($0.day))" }.joined(separator: ", ") + "."
            return done("Bills and card payments due \(window)", t, [total] + due.map(\.cents))

        case "cardPayment":
            let due = cardPayments(q)
            guard !due.isEmpty else { return nil }
            let t = due.map { "\($0.title): \(money($0.cents)) due \(k.day($0.day))" }.joined(separator: "; ") + ". Together \(money(due.reduce(0) { $0 + $1.cents }))."
            return done(due.count == 1 ? "Your upcoming \(due[0].title)" : "Your upcoming credit card payments", t, due.map(\.cents) + [due.reduce(0) { $0 + $1.cents }])

        case "afford":
            guard let amt = d.amount else { return nil }
            let free = ins.budget(month: today.monthKey).summary.freeToSpendCents
            var t = "This month you have \(money(free)) left to spend in your budget. "
            t += amt <= free ? "A \(money(amt)) purchase would leave \(money(free - amt))." : "A \(money(amt)) purchase is \(money(amt - free)) more than that."
            t += " Checking has \(money(k.checking)); it would leave \(money(k.checking - amt)) there."
            return done("Whether a \(money(amt)) purchase fits in what's left of this month's budget, and what it would leave", t, [free, amt, abs(free - amt), k.checking, k.checking - amt])

        case "runway":
            let avg = k.averageSpending()
            func months(_ c: Cents) -> String { String(format: "about %.1f months", Double(c) / Double(max(avg, 1))) }
            let t = "Your savings, \(money(k.savings)), would last \(months(k.savings)) at your average spending of \(money(avg)) a month (the last 6 full months); with checking too, \(money(k.cashAndSavings)), \(months(k.cashAndSavings)). That's an estimate."
            return done("How long savings would last at average spending", t, [k.savings, avg, k.cashAndSavings])

        case "payFrom":
            let banks = d.accounts.filter { ["checking", "savings", "cash", "account"].contains($0.kind) }
            guard var from = banks.first else { return nil }
            // "Checking and savings together": the two as one.
            if banks.count >= 2, k.has(q, "together", "combined", "both", "total") {
                from = Acct(label: banks.map(\.label).joined(separator: " and "), cents: banks.reduce(Cents(0)) { $0 + $1.cents }, kind: "cash")
            }
            var items: [(String, Cents)] = d.streams.map { ($0.merchant, $0.typicalCents) }
            let cardsNamed = d.accounts.contains { $0.kind == "card" || $0.kind == "cards" }
            if cardsNamed, k.has(q, "payment", "card bill") {
                // The card payments coming due, not the whole balances.
                items += cardPayments(q).map { ($0.title, $0.cents) }
            } else {
                items += d.accounts.filter { $0.kind == "card" || $0.kind == "cards" }.map { ($0.label, $0.cents) }
            }
            if items.isEmpty, let amt = d.amount { items = [(money(amt), amt)] }
            guard !items.isEmpty else { return nil }
            let sum = items.reduce(Cents(0)) { $0 + $1.1 }
            let list = items.map { $0.0 == money($0.1) ? $0.0 : "\($0.0) (\(money($0.1)))" }.joined(separator: " and ")
            let has = from.label.contains(" and ") ? "together have" : "has"
            let together = items.count >= 2 ? ", \(money(sum)) together," : ""
            let t = "\(from.label) \(has) \(money(from.cents)). Paying \(list)\(together) from it would leave \(money(from.cents - sum))."
            return done("\(from.label) after paying \(items.map(\.0).joined(separator: " and "))", t, items.map(\.1) + [sum, from.cents, from.cents - sum])

        default:
            return nil
        }
    }

    /// Credit card payments coming due, only the named card's when one is named.
    func cardPayments(_ q: String) -> [UpcomingItem] {
        let due = ins.upcoming(days: 45).filter { $0.kind == .cardPayment }
        let named = skills.accountsNamed(q).filter { $0.kind == .credit }.map(\.name)
        let picked = due.filter { item in named.contains { item.title.hasPrefix($0) } }
        return picked.isEmpty ? due : picked
    }

    /// Months to average over: the span the question names ("last 3 months", "the past year"), else 6.
    func averageMonths(_ q: String) -> Int {
        if let n = skills.monthsSpan(q) { return n }
        if skills.has(q, "past year", "last year", "over a year", "over the year", "12 months", "twelve months", "past 12", "last 12") { return 12 }
        if skills.has(q, "this year", "ytd") { return max(today.month - 1, 1) }
        return 6
    }

    /// Every net worth span the question names, in the order named ("the last month or the last three months").
    func netWorthSpans(_ q: String) -> [NetWorthRange] {
        var l = " " + skills.lower(q) + " "
        let patterns: [(String, NetWorthRange)] = [
            (#"\b(6|six) ?months?\b|half (a )?year"#, .sixMonths),
            (#"\b(3|three) ?months?\b|\bquarter\b"#, .threeMonths),
            (#"\b12 ?months?\b|\byears?\b|\bytd\b|\byr\b"#, .oneYear),
            (#"\bweeks?\b|\bwk\b"#, .oneWeek),
            (#"all time|\bever\b|since i started"#, .all),
            (#"\bmonths?\b|\bmnth\b"#, .oneMonth),
        ]
        var found: [(Int, NetWorthRange)] = []
        for (p, r) in patterns {
            while let at = l.range(of: p, options: .regularExpression) {
                found.append((l.distance(from: l.startIndex, to: at.lowerBound), r))
                l.replaceSubrange(at, with: String(repeating: "_", count: l.distance(from: at.lowerBound, to: at.upperBound)))
            }
        }
        var out: [NetWorthRange] = []
        for (_, r) in found.sorted(by: { $0.0 < $1.0 }) where !out.contains(r) { out.append(r) }
        return out
    }
}
