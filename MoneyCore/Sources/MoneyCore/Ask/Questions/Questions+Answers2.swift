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

    func otherAnswer(_ type: QuestionKind, _ d: Reading) -> Draft? {
        let k = self.k
        switch type.id {
        case "balance":
            var t = d.accounts.map { a in a.kind == "card" || a.kind == "cards" ? "\(a.label): you owe \(money(a.cents))" : "\(a.label): \(money(a.cents))" }
                .joined(separator: ". ") + "."
            let owed = { (a: AccountPick) in a.kind == "card" || a.kind == "cards" }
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
                : AccountPick(label: rest.map(\.label).joined(separator: " and ") + " together", cents: rest.reduce(Cents(0)) { $0 + $1.cents }, kind: "account")
            let diff = a.cents - b.cents
            let t = "\(a.label): \(money(a.cents)). \(b.label): \(money(b.cents)). \(diff >= 0 ? a.label : b.label) is \(money(abs(diff))) more."
            return done("\(a.label) and \(b.label) side by side, with the difference", t, [a.cents, b.cents, abs(diff)])

        case "netWorth":
            let p = k.parts
            let now = ins.netWorthCents
            let t = "Your net worth is \(money(now)): checking \(money(p.cents(.cash))), savings \(money(p.cents(.savings))) and investments \(money(p.cents(.investments))), less \(money(p.debtsCents)) owed on cards."
            return done("Your net worth now and what it's made of", t, [now, p.cents(.cash), p.cents(.savings), p.cents(.investments), p.debtsCents, p.cents(.otherAssets)])

        case "netWorthChange":
            let spans = d.spans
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
                        (r.source?.figures ?? []) + AnswerCheck.amounts(in: r.detail))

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
            let due = cardPayments(d)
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
            if banks.count >= 2, d.together {
                from = AccountPick(label: banks.map(\.label).joined(separator: " and "), cents: banks.reduce(Cents(0)) { $0 + $1.cents }, kind: "cash")
            }
            var items: [(String, Cents)] = d.streams.map { ($0.merchant, $0.typicalCents) }
                        if d.cardPaymentsOnly {
                // The card payments coming due, not the whole balances.
                items += cardPayments(d).map { ($0.title, $0.cents) }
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

    /// Credit card payments coming due, only the named cards' when any are named.
    func cardPayments(_ d: Reading) -> [UpcomingItem] {
        let due = ins.upcoming(days: 45).filter { $0.kind == .cardPayment }
        let picked = due.filter { item in d.cards.contains { item.title.hasPrefix($0) } }
        return picked.isEmpty ? due : picked
    }
}
