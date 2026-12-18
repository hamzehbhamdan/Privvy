import Foundation

/// The answers for accounts, net worth, budget, bills and planning, worked out by code from the reading alone.
extension Questions {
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

    /// "over the last year", or "since Nov 5" when the data starts after the span does.
    func spanClause(_ span: NetWorthRange, _ c: NetWorthChange) -> String {
        if let start = span.startDay(today: today), c.startDay > start { return "since \(k.day(c.startDay))" }
        return "over \(spanWords(span))"
    }

    /// One span's change as it can honestly be said. Where investments are tracked only from part-way through the span,
    /// the change is of cash and debts alone, and no start and end are given that would not add up to it.
    /// `short`: a clause to join with another span's.
    func changeClause(_ span: NetWorthRange, _ c: NetWorthChange, short: Bool) -> String {
        let dir = c.deltaCents >= 0 ? "up" : "down", amount = money(abs(c.deltaCents))
        if c.cashOnly, let since = c.investmentsSince {
            if short {
                return "\(k.capitalized(spanClause(span, c))) your cash and debts went \(dir) \(amount) (investments are tracked only from \(k.day(since)))"
            }
            return "Investments are tracked only from \(k.day(since)), so comparing like for like, your cash and debts went \(dir) \(amount) \(spanClause(span, c)). Net worth today is \(money(c.endCents))."
        }
        let head = "\(k.capitalized(spanClause(span, c))) your net worth went \(dir) \(amount), from \(money(c.startCents))"
        return short ? head : head + " to \(money(c.endCents))."
    }

    /// Says investment values that were estimated rather than read, when any are in the spans.
    func estimateNote(_ changes: [NetWorthChange]) -> String {
        guard let until = changes.compactMap(\.investmentsEstimatedUntil).max() else { return "" }
        return " Investment values through \(k.day(until)) are estimates."
    }

    func otherAnswer(_ type: QuestionKind, _ d: Reading) -> Draft? {
        let k = self.k
        switch type.id {
        case "balance":
            var t = d.accounts.map { a in a.kind == "card" || a.kind == "cards" ? "\(a.label): you owe \(money(a.cents))" : "\(a.label): \(money(a.cents))" }
                .joined(separator: ". ") + "."
            let owed = { (a: AccountPick) in a.kind == "card" || a.kind == "cards" }
            var figs = d.accounts.map(\.cents)
            var together = ""
            if d.accounts.count >= 2, !d.accounts.contains(where: owed) {
                let sum = d.accounts.reduce(Cents(0)) { $0 + $1.cents }
                together = "Together \(money(sum))."
                t += " " + together
                figs.append(sum)
            }
            // One investment account: its share of all investments.
            let invested = k.parts.cents(.investments)
            if d.accounts.count == 1, d.accounts[0].kind == "investment", invested > 0 {
                t += " That's \(k.pct(d.accounts[0].cents, of: invested)) of your \(money(invested)) in investments."
                figs.append(invested)
            }
            let rows = d.accounts.map { AnswerRow(label: k.capitalized($0.label), cents: $0.cents, detail: owed($0) ? "You owe this" : "") }
            return done("The balance of " + d.accounts.map(\.label).joined(separator: " and "), t, figs,
                        list: listed("Your balances:", rows, after: together))

        case "allBalances":
            // The accounts listed are the ones the totals add up (those net worth counts), with manual assets.
            let all = k.lines(NetWorthParts.Group.Kind.allCases)
            var inAll = ["\(money(k.cashAndSavings)) in checking and savings", "\(money(k.parts.cents(.investments))) in investments"]
            var figs = all.map(\.cents) + [k.cashAndSavings, k.parts.cents(.investments)]
            if k.otherAssets != 0 { inAll.append("\(money(k.otherAssets)) in other assets"); figs.append(k.otherAssets) }
            inAll.append("\(money(k.cardsOwed)) owed on cards")
            figs.append(k.cardsOwed)
            if k.loansOwed != 0 { inAll.append("\(money(k.loansOwed)) owed on loans"); figs.append(k.loansOwed) }
            let t = "Your accounts: " + all.map { "\($0.name) \(money($0.cents))" }.joined(separator: ", ")
                + ". In all: \(k.andList(inAll)). Net worth: \(money(ins.netWorthCents))."
            // What's owed (cards and loans) is shown with a minus: the rows add up to net worth.
            // Assets first, then what's owed.
            let debts = Set(k.lines([.cards, .loans]).map(\.id))
            let rows = all.filter { !debts.contains($0.id) }.map { AnswerRow(label: k.capitalized($0.name), cents: $0.cents) }
                + all.filter { debts.contains($0.id) }.map { owedRow(k.capitalized($0.name), $0.cents) }
            return done("Every account's balance, with totals", t, figs + [ins.netWorthCents],
                        list: listed("Your accounts:", rows, after: "In all: \(k.andList(inAll)). Net worth: \(money(ins.netWorthCents))."))

        case "cardDebt":
            // The cards net worth counts: the list is exactly what the total adds up. Loans are not cards.
            let cards = k.lines([.cards])
            guard !cards.isEmpty else { return nil }
            let owed = k.cardsOwed
            let t = "You owe \(money(owed)) across your cards: " + cards.map { "\($0.name) \(money($0.cents))" }.joined(separator: ", ") + "."
            return done("What you owe on your cards", t, [owed] + cards.map(\.cents),
                        list: listed("You owe \(money(owed)) across your cards:", cards.map { AnswerRow(label: k.capitalized($0.name), cents: $0.cents) }))

        case "balanceCompare":
            let a = d.accounts[0]
            // "Is my 401k bigger than my checking and savings combined": the first against the rest together.
            let rest = Array(d.accounts.dropFirst())
            let b = rest.count == 1 ? rest[0]
                : AccountPick(label: rest.map(\.label).joined(separator: " and ") + " together", cents: rest.reduce(Cents(0)) { $0 + $1.cents }, kind: "account")
            let diff = a.cents - b.cents
            let t = "\(a.label): \(money(a.cents)). \(b.label): \(money(b.cents)). \(diff >= 0 ? a.label : b.label) is \(money(abs(diff))) more."
            return done("\(a.label) and \(b.label) side by side, with the difference", t, [a.cents, b.cents, abs(diff)])

        case "netWorth":
            let p = k.parts
            let now = ins.netWorthCents
            // The parts add up to the total: checking, savings and investments, other assets when there are any, less
            // what's owed on cards and, when there are loans, on loans.
            var assets = ["checking \(money(p.cents(.cash)))", "savings \(money(p.cents(.savings)))", "investments \(money(p.cents(.investments)))"]
            var figs = [now, p.cents(.cash), p.cents(.savings), p.cents(.investments), k.cardsOwed, k.otherAssets]
            if k.otherAssets != 0 { assets.append("other assets \(money(k.otherAssets))") }
            var owed = "\(money(k.cardsOwed)) owed on cards"
            if k.loansOwed != 0 { owed += " and \(money(k.loansOwed)) owed on loans"; figs.append(k.loansOwed) }
            let t = "Your net worth is \(money(now)): \(k.andList(assets)), less \(owed)."
            // The same parts as the sentence: what's owed is shown with a minus.
            var rows = [AnswerRow(label: "Checking", cents: p.cents(.cash)), AnswerRow(label: "Savings", cents: p.cents(.savings)),
                        AnswerRow(label: "Investments", cents: p.cents(.investments))]
            if k.otherAssets != 0 { rows.append(AnswerRow(label: "Other assets", cents: k.otherAssets)) }
            rows.append(owedRow("Owed on cards", k.cardsOwed))
            if k.loansOwed != 0 { rows.append(owedRow("Owed on loans", k.loansOwed)) }
            return done("Your net worth now and what it's made of", t, figs, list: listed("Your net worth is \(money(now)):", rows))

        case "netWorthChange":
            let spans = d.spans
            if spans.count >= 2 {
                let cs = spans.prefix(2).compactMap { r in NetWorthSeries.change(ins.netWorthDays, over: r, today: today).map { (r, $0) } }
                guard cs.count == 2 else { return nil }
                // Each span as it can honestly be said (see `changeClause`), then where net worth stands.
                let t = cs.map { changeClause($0.0, $0.1, short: true) }.joined(separator: ". ") + ". It's \(money(ins.netWorthCents)) now."
                    + estimateNote(cs.map(\.1))
                return done("How net worth changed over \(spanWords(cs[0].0)) and over \(spanWords(cs[1].0))", t,
                            cs.flatMap { $0.1.cashOnly ? [abs($0.1.deltaCents)] : [abs($0.1.deltaCents), $0.1.startCents] } + [ins.netWorthCents])
            }
            let span = d.span ?? .oneMonth
            guard let c = NetWorthSeries.change(ins.netWorthDays, over: span, today: today) else { return nil }
            let t = changeClause(span, c, short: false) + estimateNote([c])
            return done("How net worth changed over \(spanWords(span))", t, c.cashOnly ? [abs(c.deltaCents), c.endCents] : [abs(c.deltaCents), c.startCents, c.endCents])

        case "netWorthHigh":
            let span = d.span ?? .oneYear
            guard let c = NetWorthSeries.change(ins.netWorthDays, over: span, today: today) else { return nil }
            let dir = c.deltaCents >= 0 ? "up" : "down"
            if c.cashOnly, let since = c.investmentsSince {
                // Before investments are tracked, net worth leaves them out, so its highs and lows only compare from then on.
                let totals = ins.netWorthDays.filter { $0.day >= since && $0.day <= today }.map(\.totalCents)
                let hi = totals.max() ?? c.endCents, lo = totals.min() ?? c.endCents
                let t = "Investments are tracked only from \(k.day(since)). Since then your net worth was highest at \(money(hi)) and lowest at \(money(lo)), and is \(money(ins.netWorthCents)) now."
                    + " \(k.capitalized(spanClause(span, c))) your cash and debts went \(dir) \(money(abs(c.deltaCents)))." + estimateNote([c])
                return done("The highest and lowest net worth over \(spanWords(span))", t, [hi, lo, ins.netWorthCents, abs(c.deltaCents)])
            }
            let t = "\(k.capitalized(spanClause(span, c))) your net worth was highest at \(money(c.maxCents)) and lowest at \(money(c.minCents)). It started at \(money(c.startCents)) and is \(money(ins.netWorthCents)) now, \(dir) \(money(abs(c.deltaCents)))."
                + estimateNote([c])
            return done("The highest and lowest net worth over \(spanWords(span))", t, [c.maxCents, c.minCents, c.startCents, ins.netWorthCents, abs(c.deltaCents)])

        case "investments":
            let r = k.data.investments()
            return done("What your investments are worth, the last month's change and the biggest holdings", r.sentence,
                        (r.source?.figures ?? []) + AnswerCheck.amounts(in: r.detail))

        case "budgetLeft":
            let sm = ins.budget(month: today.monthKey).summary
            var t = "This month's plan is \(money(sm.planTotalCents)). You've spent \(money(sm.spentCents)), and \(money(sm.freeToSpendCents)) is left to spend after \(money(sm.billsDueCents)) of bills still due."
            var figs = [sm.planTotalCents, sm.spentCents, sm.freeToSpendCents, sm.billsDueCents]
            // A purchase to take off what's left ("if I spend $85 on a basket").
            if let amt = d.amount {
                let after = sm.freeToSpendCents - amt
                t += after >= 0 ? " Spending \(money(amt)) would leave \(money(after))." : " Spending \(money(amt)) would be \(money(-after)) more than that."
                figs += [amt, abs(after)]
                return done("This month's budget left to spend, after spending \(money(amt))", t, figs)
            }
            return done("This month's budget: plan, spent so far and left to spend", t, figs)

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
            let intro = past ? "In \(k.monthName(m)) you spent \(money(sm.spentCents)) against a \(money(sm.planTotalCents)) plan. " : ""
            let overLead = past ? "Over budget \(when):" : "Over budget or over pace this month:"
            let t = intro + (over.isEmpty ? "No category is over budget \(when)."
                : overLead + " "
                    + over.map { "\(ins.category($0.category).name) (\(money($0.spentCents)) \(spentOf($0)))" }.joined(separator: ", ") + ".")
            return done("Categories over budget \(when)", t, over.flatMap { [$0.spentCents, $0.targetCents] } + (past ? [sm.spentCents, sm.planTotalCents] : []),
                        list: listed(intro + overLead, over.map(spentOfBudget)))

        case "budgetProjection":
            let sm = ins.budget(month: today.monthKey).summary
            let d0 = sm.projectedTotalCents - sm.planTotalCents
            let t = "At this pace you'd spend about \(money(sm.projectedTotalCents)) this month, against a \(money(sm.planTotalCents)) plan: about \(money(abs(d0))) \(d0 > 0 ? "over" : "under"). That's a projection; you've spent \(money(sm.spentCents)) so far."
            return done("This month's projected spending against the plan", t, [sm.projectedTotalCents, sm.planTotalCents, abs(d0), sm.spentCents])

        case "budgetPastMonth":
            guard let m = d.month, m < today.monthKey else { return nil }
            let b = ins.budget(month: m)
            let sm = b.summary
            let d0 = sm.spentCents - sm.planTotalCents
            let head = "In \(k.monthName(m)) you spent \(money(sm.spentCents)) against a \(money(sm.planTotalCents)) plan: \(money(abs(d0))) \(d0 > 0 ? "over" : "under")."
            var t = head
            // Every category that went over, with what it spent and its budget.
            let over = b.lines.filter { $0.spentCents > $0.targetCents }
            t += over.isEmpty ? " No category went over its budget."
                : " Over budget: " + over.map { "\(ins.category($0.category).name) (\(money($0.spentCents)) \(spentOf($0)))" }.joined(separator: ", ") + "."
            return done("\(k.monthName(m))'s spending against its budget", t, [sm.spentCents, sm.planTotalCents, abs(d0)] + over.flatMap { [$0.spentCents, $0.targetCents] },
                        list: listed(head + " Over budget:", over.map(spentOfBudget)))

        case "subscriptions":
            let subs = k.activeOut.filter(\.isSubscription)
            // Monthly ones at their monthly amount, so the list adds up to the monthly total. One billed yearly (or each
            // quarter) is said at its own price, apart: it isn't paid each month.
            let often = subs.filter { !k.longCycle($0) }, rare = subs.filter(k.longCycle)
            func next(_ b: RecurringStream) -> String { b.nextDay.map { " (next \(k.day($0)))" } ?? "" }
            // How a monthly one is billed and when it's next due: said in the sentence and under its row.
            func notes(_ b: RecurringStream) -> String { [k.billed(b), b.nextDay.map { "next \(k.day($0))" }].compactMap { $0 }.joined(separator: ", ") }
            let list = often.map { b in "\(b.merchant) \(money(k.monthly(b)))" + (notes(b).isEmpty ? "" : " (\(notes(b)))") }.joined(separator: ", ")
            // Each monthly one is a row.
            func rowFor(_ b: RecurringStream) -> AnswerRow { AnswerRow(label: b.merchant, cents: k.monthly(b), detail: notes(b)) }
            guard !rare.isEmpty else {
                let said = "You have \(subs.count) subscriptions, \(money(k.subsMonthly)) a month (\(money(k.subsMonthly * 12)) a year):"
                let save = d.asksSaving ? "Cancelling all of them would save \(money(k.subsMonthly * 12)) a year. " : ""
                let t = save + said + " " + list + "."
                return done("Your subscriptions and what they cost", t, [k.subsMonthly, k.subsMonthly * 12] + subs.map(k.monthly),
                            list: listed(save + said, often.map(rowFor)))
            }
            let monthly = often.reduce(Cents(0)) { $0 + k.monthly($1) }
            let yearly = monthly * 12 + rare.reduce(Cents(0)) { $0 + k.yearly($1) }
            let save = d.asksSaving ? "Cancelling all of them would save \(money(yearly)) a year. " : ""
            var said = "You have \(subs.count) subscriptions."
            if !often.isEmpty { said += " Paid monthly, \(money(monthly)) a month:" }
            // The ones paid less often, and the year's total, follow the rows as text.
            let rest = "Paid less often: " + rare.map { "\($0.merchant) \(money($0.typicalCents)) \(k.perCycle($0))" + next($0) }.joined(separator: ", ") + "."
                + " In all \(money(yearly)) a year."
            let t = save + said + (often.isEmpty ? "" : " " + list + ".") + " " + rest
            return done("Your subscriptions and what they cost", t,
                        [monthly, yearly] + often.map(k.monthly) + rare.map(\.typicalCents),
                        list: listed(save + said, often.map(rowFor), after: rest))

        case "recurringOne":
            // Two or more bills named ("if I cancel TuneBox and Streamflix"): each one, and what they come to together.
            var seen = Set<String>()
            let named = d.streams.filter { seen.insert($0.merchant).inserted }
            if named.count >= 2 {
                let each = named.map(k.monthly), all = each.reduce(Cents(0), +)
                let names = k.andList(named.map(\.merchant))
                let save = d.asksSaving ? "Dropping \(names) would save about \(money(all * 12)) a year. " : ""
                let t = save
                    + zip(named, each).map { b, m in "\(b.merchant) is about \(money(m)) a month" }.joined(separator: ", ")
                    + ": together \(money(all)) a month, \(money(all * 12)) a year."
                return done("What \(names) cost a month and a year, together", t, [all, all * 12] + each,
                            list: listed(save + "What each costs a month:", zip(named, each).map { AnswerRow(label: $0.merchant, cents: $1) },
                                         after: "Together \(money(all)) a month, \(money(all * 12)) a year."))
            }
            let b = d.streams[0]
            let m = k.monthly(b)
            // Already says its year (the figures are the same whether or not the year is asked for).
            var t = (d.asksSaving ? "Dropping \(b.merchant) would save about \(money(m * 12)) a year. " : "")
                + "\(b.merchant) is \(money(b.typicalCents))" + (m != b.typicalCents ? ", about \(money(m)) a month" : " a month") + ", \(money(m * 12)) a year"
            if let next = b.nextDay { t += "; the next one is due \(k.day(next))" }
            return done("What \(b.merchant) costs a month and a year, and when it's next due", t + ".", [b.typicalCents, m, m * 12])

        case "recurringCompare":
            let two = Array(d.streams.prefix(2))
            // Like with like: a yearly bill says so, with its monthly amount, and the bigger one is the bigger a month.
            let mixed = two.contains { k.monthly($0) != $0.typicalCents }
            let t = two.map { b in
                "\(b.merchant) is \(money(b.typicalCents))" + (k.monthly(b) != b.typicalCents ? " (\(k.billed(b) ?? "billed \(b.cadence.label.lowercased())"), about \(money(k.monthly(b))) a month)" : "")
                    + (b.nextDay.map { ", next due \(k.day($0))" } ?? "")
            }.joined(separator: "; ") + "."
                + k.biggest(two.map { ($0.merchant, k.monthly($0)) }, mixed ? "is the bigger one a month" : "is the bigger one")
            var figs = two.map(\.typicalCents) + (mixed ? two.map(k.monthly) : []) + [abs(k.monthly(two[0]) - k.monthly(two[1]))]
            // Each bill is a row: its price, how it's billed, and when it's next due. The bigger one follows the rows.
            let rows = two.map { b -> AnswerRow in
                let differs = k.monthly(b) != b.typicalCents
                let notes = [differs ? (k.billed(b) ?? "billed \(b.cadence.label.lowercased())") : nil,
                             differs ? "about \(money(k.monthly(b))) a month" : nil,
                             b.nextDay.map { "next due \(k.day($0))" }].compactMap { $0 }
                return AnswerRow(label: b.merchant, cents: b.typicalCents, detail: notes.joined(separator: ", "))
            }
            let bigger = k.biggest(two.map { ($0.merchant, k.monthly($0)) }, mixed ? "is the bigger one a month" : "is the bigger one")
                .trimmingCharacters(in: .whitespaces)
            // Asked for the year, not together: each one's year.
            if d.yearly, !d.together {
                let years = two.map { $0.merchant + " " + money(k.monthly($0) * 12) }.joined(separator: ", ")
                let sentence = "A year: \(years)."
                return done("\(two[0].merchant) and \(two[1].merchant) side by side, by the year", t + " " + sentence, figs + two.map { k.monthly($0) * 12 },
                            list: listed("Side by side:", rows, after: [bigger, sentence].filter { !$0.isEmpty }.joined(separator: " ")))
            }
            // Asked what they come to together, or what dropping them saves: the two a month and a year.
            if d.together {
                let both = k.monthly(two[0]) + k.monthly(two[1])
                figs += [both, both * 12]
                let lead = d.asksSaving ? "Dropping both would save about \(money(both * 12)) a year. " : ""
                let sum = "Together \(money(both)) a month, \(money(both * 12)) a year."
                return done("\(two[0].merchant) and \(two[1].merchant) together", lead + t + " " + sum, figs,
                            list: listed(lead + "Side by side:", rows, after: [bigger, sum].filter { !$0.isEmpty }.joined(separator: " ")))
            }
            return done("\(two[0].merchant) and \(two[1].merchant) side by side", t, figs, list: listed("Side by side:", rows, after: bigger))

        case "billsTotal":
            // Bills and subscriptions paid each month, each listed. One paid yearly (or each quarter) is said apart at
            // its own price, not folded into the monthly total.
            let rare = k.activeOut.filter(k.longCycle)
            let bills = k.activeOut.filter { !$0.isSubscription && !k.longCycle($0) }
            let subs = k.activeOut.filter { $0.isSubscription && !k.longCycle($0) }
            let billsMonthly = bills.reduce(Cents(0)) { $0 + k.monthly($1) }, subsMonthly = subs.reduce(Cents(0)) { $0 + k.monthly($1) }
            var t = "Your bills come to \(money(billsMonthly)) a month (\(k.subscriptionList(bills)))"
            t += subs.isEmpty ? ": \(money(billsMonthly)) a month in all."
                : ", and subscriptions \(money(subsMonthly)) (\(k.subscriptionList(subs))): \(money(billsMonthly + subsMonthly)) a month in all."
            // Said once, for the sentence and for what follows the rows.
            let lessOften = rare.isEmpty ? "" : "Not in that total, paid less often: "
                + rare.map { b in "\(b.merchant) \(money(b.typicalCents)) \(k.perCycle(b))" + (b.nextDay.map { " (next \(k.day($0)))" } ?? "") }
                    .joined(separator: ", ") + "."
            if !rare.isEmpty { t += " " + lessOften }
            // Asked for the year: each total times twelve, and with what's paid less often.
            var yearSaid = ""
            var yearFigs: [Cents] = []
            if d.yearly {
                let all = billsMonthly + subsMonthly
                yearSaid = "Over a year, bills come to \(money(billsMonthly * 12))" + (subs.isEmpty ? "" : " and subscriptions \(money(subsMonthly * 12))")
                    + ": \(money(all * 12)) a year in all."
                yearFigs = [billsMonthly * 12, subsMonthly * 12, all * 12]
                if !rare.isEmpty {
                    let full = all * 12 + rare.reduce(Cents(0)) { $0 + k.yearly($1) }
                    yearSaid += " With what's paid less often, \(money(full)) a year."
                    yearFigs.append(full)
                }
                t += " " + yearSaid
            }
            // The bills, then the subscriptions, each at its monthly amount; the ones paid less often follow as text.
            func rowFor(_ b: RecurringStream) -> AnswerRow {
                let kind = subs.isEmpty ? nil : (b.isSubscription ? "Subscription" : "Bill")
                return AnswerRow(label: b.merchant, cents: k.monthly(b), detail: [kind, k.billed(b)].compactMap { $0 }.joined(separator: ", "))
            }
            let byMonthly = { (a: RecurringStream, b: RecurringStream) in k.monthly(a) > k.monthly(b) }
            let lead = subs.isEmpty ? "Your bills come to \(money(billsMonthly)) a month:"
                : "Your bills come to \(money(billsMonthly)) a month, and subscriptions \(money(subsMonthly)):"
            var after = "\(money(billsMonthly + subsMonthly)) a month in all."
            if !rare.isEmpty { after += " " + lessOften }
            if !yearSaid.isEmpty { after += " " + yearSaid }
            return done("What your recurring bills and subscriptions cost a month" + (d.yearly ? " and a year" : ""), t,
                        [billsMonthly, subsMonthly, billsMonthly + subsMonthly] + bills.map(k.monthly) + subs.map(k.monthly) + rare.map(\.typicalCents) + yearFigs,
                        list: listed(lead, (bills.sorted(by: byMonthly) + subs.sorted(by: byMonthly)).map(rowFor), after: after))

        case "upcoming":
            let days = d.days ?? 30
            var due = ins.upcoming(days: days).filter { $0.kind != .income }
            var window = dueWindow(days)
            if let m = monthAhead(d) {
                due = due.filter { $0.day >= m.firstDay }
                window = "in \(k.monthName(m))"  // the next one: no year needed
            }
            let total = due.reduce(Cents(0)) { $0 + $1.cents }
            let t = due.isEmpty ? "Nothing is due \(window)."
                : "\(money(total)) is due \(window): " + due.map { "\($0.title) \(money($0.cents)) on \(k.day($0.day))" }.joined(separator: ", ") + "."
            return done("Bills and card payments due \(window)", t, [total] + due.map(\.cents),
                        list: listed("\(money(total)) is due \(window):", due.map { AnswerRow(label: $0.title, cents: $0.cents, detail: "Due \(k.day($0.day))") }))

        case "cardPayment":
            let due = cardPayments(d)
            // A card named with nothing due on it: say so, rather than another card's payment.
            if due.isEmpty, !d.cards.isEmpty {
                return done("Your upcoming \(d.cards[0]) payment", "Nothing is due on \(k.andList(d.cards)) in the next 45 days.", [])
            }
            guard !due.isEmpty else { return nil }
            let t = due.map { "\($0.title): \(money($0.cents)) due \(k.day($0.day))" }.joined(separator: "; ") + ". Together \(money(due.reduce(0) { $0 + $1.cents }))."
            let sum = due.reduce(Cents(0)) { $0 + $1.cents }
            return done(due.count == 1 ? "Your upcoming \(due[0].title)" : "Your upcoming credit card payments", t, due.map(\.cents) + [sum],
                        list: listed("Your upcoming credit card payments:", due.map { AnswerRow(label: $0.title, cents: $0.cents, detail: "Due \(k.day($0.day))") },
                                     after: "Together \(money(sum))."))

        case "afford":
            guard let amt = d.amount else { return nil }
            let free = ins.budget(month: today.monthKey).summary.freeToSpendCents
            var t = "This month you have \(money(free)) left to spend in your budget. "
            t += amt <= free ? "A \(money(amt)) purchase would leave \(money(free - amt))." : "A \(money(amt)) purchase is \(money(amt - free)) more than that."
            t += " Checking has \(money(k.checking)); it would leave \(money(k.checking - amt)) there."
            return done("Whether a \(money(amt)) purchase fits in what's left of this month's budget, and what it would leave", t, [free, amt, abs(free - amt), k.checking, k.checking - amt])

        case "runway":
            // Average over the full months the data has (the last 6 at most); none yet, no answer.
            let months = k.averagedMonths(6)
            guard let avg = k.averageSpending(over: months), avg > 0 else { return nil }
            func howLong(_ c: Cents) -> String { String(format: "about %.1f months", Double(c) / Double(avg)) }
            let basis = months.count == 1 ? "the last full month" : "the last \(months.count) full months"
            let t = "Your savings, \(money(k.savings)), would last \(howLong(k.savings)) at your average spending of \(money(avg)) a month (\(basis)); with checking too, \(money(k.cashAndSavings)), \(howLong(k.cashAndSavings)). That's an estimate."
            return done("How long savings would last at average spending", t, [k.savings, avg, k.cashAndSavings])

        case "payFrom":
            let banks = d.accounts.filter { ["checking", "savings", "cash", "account"].contains($0.kind) }
            guard var from = banks.first else { return nil }
            // "Checking and savings together": the two as one.
            if banks.count >= 2, d.together {
                from = AccountPick(label: banks.map(\.label).joined(separator: " and "), cents: banks.reduce(Cents(0)) { $0 + $1.cents }, kind: "cash")
            }
            var items: [(String, Cents)] = d.streams.map { ($0.merchant, $0.typicalCents) }
            var said = ""
            let cards = d.accounts.filter { $0.kind == "card" || $0.kind == "cards" }
            if d.cardPaymentsOnly {
                // What's due on the cards (their statements), not their whole balances. A card with nothing due is paid
                // by its balance, and the answer says so.
                let due = ins.upcoming(days: 45).filter { $0.kind == .cardPayment }
                for a in cards {
                    let mine = a.kind == "cards" ? due : due.filter { $0.title.hasPrefix(a.label) }
                    if mine.isEmpty {
                        items.append((a.label, a.cents))
                        said += " Nothing is due on \(a.kind == "cards" ? "your cards" : a.label) in the next 45 days, so that's \(a.kind == "cards" ? "what you owe on them" : "its balance")."
                    } else {
                        for item in mine where !items.contains(where: { $0.0 == item.title }) { items.append((item.title, item.cents)) }
                    }
                }
            } else {
                items += cards.map { ($0.label, $0.cents) }
            }
            if items.isEmpty, let amt = d.amount { items = [(money(amt), amt)] }
            guard !items.isEmpty else { return nil }
            let sum = items.reduce(Cents(0)) { $0 + $1.1 }
            let list = items.map { $0.0 == money($0.1) ? $0.0 : "\($0.0) (\(money($0.1)))" }.joined(separator: " and ")
            let has = from.label.contains(" and ") ? "together have" : "has"
            let together = items.count >= 2 ? ", \(money(sum)) together," : ""
            let t = "\(from.label) \(has) \(money(from.cents)). Paying \(list)\(together) from it would leave \(money(from.cents - sum))." + said
            return done("\(from.label) after paying \(items.map(\.0).joined(separator: " and "))", t, items.map(\.1) + [sum, from.cents, from.cents - sum])

        default:
            return nil
        }
    }

    /// A category over its budget: what it spent, against what it was set to.
    func spentOfBudget(_ line: BudgetLine) -> AnswerRow {
        AnswerRow(label: ins.category(line.category).name, cents: line.spentCents, detail: spentOf(line))
    }

    /// "spent of $475.00": said after the amount spent, in the sentence and under the row.
    func spentOf(_ line: BudgetLine) -> String { "spent of \(money(line.targetCents))" }

    /// A row for what's owed: shown with a minus when it takes away; a card in credit is a plain row.
    func owedRow(_ label: String, _ owed: Cents) -> AnswerRow {
        AnswerRow(label: label, cents: abs(owed), minus: owed > 0)
    }

    /// Credit card payments coming due: the named cards' when any are named (none, when nothing is due on them).
    func cardPayments(_ d: Reading) -> [UpcomingItem] {
        let due = ins.upcoming(days: 45).filter { $0.kind == .cardPayment }
        return d.cards.isEmpty ? due : due.filter { item in d.cards.contains { item.title.hasPrefix($0) } }
    }

    /// The days `upcoming(days:)` covers, in words: "in the next 30 days (through Jan 8)", "before Christmas
    /// (through Dec 24)". Today is the first of the days.
    /// The month ahead a reading's bills are kept to: its `month`, while the window still runs to that month's end.
    func monthAhead(_ d: Reading) -> MonthKey? {
        guard let m = d.month, m > today.monthKey, d.days == m.lastDay.days(since: today) + 1 else { return nil }
        return m
    }

    func dueWindow(_ days: Int) -> String {
        if days == 1 { return "tomorrow" }
        let last = "through \(k.day(today.adding(days: days - 1)))"
        if days == restOfMonth() { return "for the rest of the month (\(last))" }
        return namedEnd(days).map { "\($0) (\(last))" } ?? "in the next \(days) days (\(last))"
    }

    /// A window that ends at a holiday, named by it: "before Christmas" when it ends the day before, "by Thanksgiving"
    /// when it takes the day in. The usual windows (a week, two, 30 days, the rest of the month) keep their names.
    func namedEnd(_ days: Int) -> String? {
        guard days >= 2, ![7, 14, 21, 30, restOfMonth()].contains(days) else { return nil }
        if let h = NamedDays.holiday(on: today.adding(days: days)) { return "before \(h)" }
        if let h = NamedDays.holiday(on: today.adding(days: days - 1)) { return "by \(h)" }
        return nil
    }
}
