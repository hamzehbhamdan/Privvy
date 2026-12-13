import Foundation
@testable import MoneyCore

/// The skills prototype ("Apple picks, code answers"). Something else picks the skill (the code router, Apple, or
/// both agreeing); here code reads the details from the question, works out every figure with MoneyCore's
/// calculators and writes the answer. No model writes a number.
///
/// Written against the first question set (questions.json) only; heldout.json was frozen before this file existed.
struct SkillAnswer {
    var text: String
    /// The app's tools it called, for the record.
    var tools: [String] = []
    /// Every figure the answer may contain: what the calculators and tools gave, and what code worked out from them.
    var figures: [Cents] = []
    var guesses: [String] = []
    /// Slots Apple filled (when code couldn't), for the record.
    var appleSlots: [String] = []
}

struct Skills {
    let data: AskData
    /// Apple filling a detail code couldn't find (nil: code alone).
    var slots: AppleSlots? = nil
    var ins: Insights { data.insights }
    var today: DayKey { ins.today }
    var s: SpendingSummary { ins.summary }

    // MARK: Words

    func money(_ c: Cents) -> String { MoneyFormat.string(c) }
    func lower(_ q: String) -> String {
        " " + q.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: #"[?,!;:()]"#, with: " ", options: .regularExpression) + " "
    }
    func has(_ q: String, _ words: String...) -> Bool { let l = lower(q); return words.contains { l.contains($0) } }
    func pct(_ part: Cents, of whole: Cents) -> String {
        guard whole != 0 else { return "0%" }
        return String(format: "%.0f%%", Double(part) / Double(whole) * 100)
    }

    static let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                             "october", "november", "december"]
    static let monthShort = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    func monthName(_ m: MonthKey) -> String { Self.monthNames[m.month - 1].capitalized }
    func monthRange(_ m: MonthKey) -> DayRange { DayRange(m.firstDay, min(m.lastDay, today)) }
    /// A month name is its latest one up to this month.
    func latest(_ month: Int) -> MonthKey {
        let k = MonthKey(year: today.year, month: month)
        return k > today.monthKey ? MonthKey(year: today.year - 1, month: month) : k
    }

    /// The months the question names, in the order it names them: month names, "this month", "last month".
    func monthsNamed(_ q: String) -> [MonthKey] {
        let l = lower(q)
        var found: [(Int, MonthKey)] = []
        func add(_ word: String, _ k: MonthKey) {
            var from = l.startIndex
            while let r = l.range(of: word, range: from..<l.endIndex) {
                found.append((l.distance(from: l.startIndex, to: r.lowerBound), k))
                from = r.upperBound
            }
        }
        for (i, name) in Self.monthNames.enumerated() where name != "may" {
            add(" \(name)", latest(i + 1))
            let short = Self.monthShort[i]
            if short != name { add(" \(short) ", latest(i + 1)); add(" \(short).", latest(i + 1)) }
        }
        add("this month", today.monthKey)
        add("last month", today.monthKey.previous)
        var seen = Set<MonthKey>()
        return found.sorted { $0.0 < $1.0 }.map(\.1).filter { seen.insert($0).inserted }
    }

    /// The question's own period, as the tools read it.
    func period(_ q: String) -> DayRange? { QueryParser.period(in: q, today: today)?.range(today: today) }
    func context(_ q: String) -> AskContext { AskContext(question: q, range: period(q)) }

    /// "$600", "$1,200", or a bare "for 120".
    func amount(_ q: String) -> Cents? {
        if let a = AnswerCheck.amounts(in: q).first { return a }
        let l = lower(q)
        guard let re = try? NSRegularExpression(pattern: #"(?:for|on|of|spend|costs?|is)\s+(\d{2,6}(?:\.\d{1,2})?)\b(?!\s*(?:%|percent|months?|weeks?|days?|years?))"#),
              let m = re.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)),
              let r = Range(m.range(at: 1), in: l), let d = Double(l[r]) else { return nil }
        return Cents((d * 100).rounded())
    }

    // MARK: Figures

    var parts: NetWorthParts { NetWorthParts.build(ins) }
    var checking: Cents { parts.cents(.cash) }
    var savings: Cents { parts.cents(.savings) }
    var cashAndSavings: Cents { let p = parts; return p.cents(.cash) + p.cents(.savings) + p.cents(.otherAssets) }
    var cards: [Account] { ins.ledger.accounts.filter { $0.kind == .credit && !$0.isHidden } }
    var visibleAccounts: [Account] { ins.ledger.accounts.filter { !$0.isHidden } }
    var activeOut: [RecurringStream] { ins.bills.filter { $0.isActive && $0.direction == .outflow } }
    func monthly(_ b: RecurringStream) -> Cents { b.cadence.monthlyCents(b.typicalCents) }
    var subsMonthly: Cents { activeOut.filter(\.isSubscription).reduce(0) { $0 + monthly($1) } }
    var billsMonthly: Cents { activeOut.filter { !$0.isSubscription }.reduce(0) { $0 + monthly($1) } }
    /// The last `n` full months, oldest first.
    func fullMonths(_ n: Int) -> [MonthKey] { (1...n).reversed().map { today.monthKey.adding(months: -$0) } }
    func averageSpending(months n: Int = 6) -> Cents {
        fullMonths(n).reduce(Cents(0)) { $0 + s.totalSpending(range: monthRange($1)) } / Cents(n)
    }
    func averageIncome(months n: Int = 6) -> Cents {
        fullMonths(n).reduce(Cents(0)) { $0 + s.cashFlow(range: monthRange($1)).income } / Cents(n)
    }
    var nextPaycheck: UpcomingItem? { ins.upcoming(days: 45).first { $0.kind == .income } }
    func day(_ d: DayKey) -> String { "\(Self.monthNames[d.month - 1].capitalized.prefix(3)) \(d.day)" }

    /// Accounts the question names by name ("Granite", "harbor rewards", "401k", "IRA").
    func accountsNamed(_ q: String) -> [Account] {
        let key = " " + MerchantMatch.key(q) + " "
        return visibleAccounts.filter { a in
            let words = MerchantMatch.key(a.name).split(separator: " ").map(String.init)
                .filter { $0.count >= 3 && !["card", "account", "the", "rewards", "checking", "savings"].contains($0) }
            if words.contains(where: { key.contains(" \($0) ") }) { return true }
            let n = a.name.lowercased()
            if n.contains("401") && (key.contains(" 401k ") || key.contains(" 401 k ") || key.contains(" 401 ")) { return true }
            if n.contains("ira") && key.contains(" ira ") { return true }
            return false
        }
    }

    /// Recurring payments the question names: by the merchant's name, or by what kind of bill it is.
    func streamsNamed(_ q: String) -> [RecurringStream] {
        let key = " " + MerchantMatch.key(q) + " "
        func at(_ w: String) -> Int? { key.range(of: w).map { key.distance(from: key.startIndex, to: $0.lowerBound) } }
        var found: [(Int, RecurringStream)] = []
        for b in activeOut {
            let words = MerchantMatch.key(b.merchant).split(separator: " ").map(String.init)
                .filter { $0.count >= 4 && !["apartments", "court", "plus", "the"].contains($0) }
            if let p = words.compactMap({ at(" \($0) ") }).min() { found.append((p, b)) }
        }
        // Kinds of bill, read from the stream's category and its bank wording.
        let kinds: [(words: [String], match: [String])] = [
            ([" rent ", " landlord ", " apartment "], ["rent", "apartment"]),
            ([" phone ", " cell ", " mobile ", " wireless "], ["mobile", "phone", "wireless", "telecom"]),
            ([" internet ", " wifi ", " wi fi ", " broadband "], ["fiber", "internet", "broadband", "cable"]),
            ([" electric ", " electricity ", " power "], ["electric", "power", "energy"]),
            ([" gym ", " fitness "], ["gym", "fitness"]),
            ([" water "], ["water"]),
            ([" insurance "], ["insurance"]),
        ]
        for k in kinds {
            guard let p = k.words.compactMap(at).min() else { continue }
            let hits = activeOut.filter { b in
                // Plaid files utilities under "rent and utilities": that's not rent.
                let text = " " + (b.merchant + " " + (b.categoryID.map { ins.category($0).name } ?? "") + " " + (b.pfcDetailed ?? "")
                                  + " " + (b.detail ?? "")).lowercased().replacingOccurrences(of: "_", with: " ")
                    .replacingOccurrences(of: "rent and utilities", with: " ") + " "
                return k.match.contains { text.contains($0) }
            }
            for h in hits where !found.contains(where: { $0.1.merchant == h.merchant }) { found.append((p, h)) }
        }
        return found.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// The spending category the question names: as the app's question reader sees it, else by the app's aliases
    /// ("eating out", "grocery") and category names.
    func category(_ q: String) -> CategoryID? {
        if case .category(let id) = SpendingSubject.named(in: q, today: today, categories: ins.ledger.categories) { return id }
        return AskFallback.detectCategory(in: q.lowercased(), data: data).map { CategoryID(rawValue: $0) }
    }

    /// What the question's spending is on: a category, else a phrase that matches places the person spent at, else all.
    func subject(_ q: String) -> SpendingSubject {
        if let id = category(q) { return .category(id) }
        if case .phrase(let p) = SpendingSubject.named(in: q, today: today, categories: ins.ledger.categories),
           !MerchantMatch.plain(p, in: s.merchantCandidates(in: nil)).isEmpty { return .phrase(p) }
        return .all
    }

    /// The recurring payment the question names: code first; when code finds none and the question asks about one
    /// payment ("my music streaming", "the gym charge"), Apple picks from the person's own list.
    func streams(_ q: String, slotsUsed: inout [String]) async -> [RecurringStream] {
        let found = streamsNamed(q)
        guard found.isEmpty, let slots,
              has(q, " bill ", "charge", "membership", "pay for", "paying for", "subscription ", " plan ", "service"),
              !has(q, "bills", "subscriptions", " subs ", " all ", "list", "total", "everything", "upcoming", "coming") else { return found }
        let names = activeOut.map(\.merchant)
        let pick = await slots.pick(q, about: "Which of the person's recurring payments the question is about, or none if it isn't one of them.",
                                    from: names + ["none"])
        slotsUsed.append("payment=\(pick ?? "failed")")
        return activeOut.filter { $0.merchant == pick }
    }

    /// The question's spending subject: code first; when the question names something code can't place, Apple picks
    /// a category from the person's own list.
    func subject(_ q: String, slotsUsed: inout [String]) async -> SpendingSubject {
        let found = subject(q)
        guard case .all = found, let slots,
              case .phrase = SpendingSubject.named(in: q, today: today, categories: ins.ledger.categories) else { return found }
        let cats = ins.ledger.categories.filter { $0.kind == .spending }
        let pick = await slots.pick(q, about: "Which spending category the question is about, or All spending if it isn't about one.",
                                    from: cats.map(\.name) + ["All spending"])
        slotsUsed.append("category=\(pick ?? "failed")")
        return cats.first { $0.name == pick }.map { .category($0.id) } ?? .all
    }

    func cant(_ why: String, _ more: SkillAnswer? = nil) -> SkillAnswer {
        var a = more ?? SkillAnswer(text: "")
        a.text = why + (a.text.isEmpty ? "" : " " + a.text)
        return a
    }

    // MARK: Skills

    /// The skill's answer, with a sentence saying what Finances can't tell when the question asks for that and the
    /// answer doesn't say so already.
    func answer(_ skill: String, _ q: String) async -> SkillAnswer {
        var a = await skillAnswer(skill, q)
        if skill != "other", let why = unknowable(q, skill: skill), !hedged(a.text) { a.text = why + " " + a.text }
        return a
    }

    func skillAnswer(_ skill: String, _ q: String) async -> SkillAnswer {
        switch skill {
        case "afford": return afford(q)
        case "subscriptions": return await subscriptions(q)
        case "cardPayoff": return cardPayoff(q)
        case "emergencyFund": return emergencyFund(q)
        case "monthDiff": return await monthDiff(q)
        case "paycheckSplit": return paycheckSplit(q)
        case "irregularIncome": return irregularIncome(q)
        case "investments": return investments(q)
        case "spending": return await spending(q)
        case "budget": return budget(q)
        case "bills": return await bills(q)
        case "netWorth": return netWorth(q)
        case "accounts": return accounts(q)
        case "transactions": return await transactions(q)
        default: return other(q)
        }
    }

    func other(_ q: String) -> SkillAnswer {
        if let t = SmallTalk.classify(q) { return SkillAnswer(text: t.reply) }
        if let o = OutOfScope.classify(q) { return SkillAnswer(text: o.reply) }
        return SkillAnswer(text: OutOfScope.notMoney.reply)
    }

    func afford(_ q: String) -> SkillAnswer {
        let b = ins.budget(month: today.monthKey)
        let free = b.summary.freeToSpendCents
        var figs = [free, checking]
        if has(q, "lowest balance", "balance going to be", "balance be ", "balance will be") {
            let payDay = nextPaycheck?.day
            let due = ins.upcoming(days: 30).filter { item in item.kind != .income && (payDay.map { item.day < $0 } ?? true) }
            let total = due.reduce(Cents(0)) { $0 + $1.cents }
            var t = "I can't forecast your balance day by day. You have \(money(checking)) in checking"
            if let p = nextPaycheck {
                t += ", and \(money(total)) is due before your next paycheck on \(day(p.day))."
                figs += [total, p.cents]
            } else { t += "." }
            return SkillAnswer(text: t, figures: figs)
        }
        let amt = amount(q)
        if let amt { figs.append(amt) }
        var t = "You have \(money(free)) left to spend in this month's budget, and \(money(checking)) in checking."
        if let id = category(q), let line = b.lines.first(where: { $0.category == id }) {
            t += " Your \(ins.category(id).name) budget is \(money(line.targetCents)), and you've spent \(money(line.spentCents)) of it."
            figs += [line.targetCents, line.spentCents]
        }
        if has(q, "saving") {
            t += " Your savings hold \(money(savings))."
            figs.append(savings)
            if let amt, amt <= savings { t += " \(money(amt)) from savings would leave \(money(savings - amt)) there."; figs.append(savings - amt) }
        }
        if let amt, !has(q, "saving") {
            if has(q, " a day", " per day", " each day", " daily") {
                let days = Cents(b.summary.daysLeft)
                t += " \(money(amt)) a day for the \(days) days left is \(money(amt * days))."
                figs.append(amt * days)
            } else if amt <= free {
                t += " After \(money(amt)), \(money(free - amt)) would be left to spend this month."
                figs.append(free - amt)
            } else {
                t += " \(money(amt)) is \(money(amt - free)) more than you have left to spend this month."
                figs.append(amt - free)
            }
        }
        if amt == nil, !has(q, "how much", "free to spend", "the most", "left") {
            return cant("I'm not sure what you'd like to buy; tell me the amount and I'll show what it leaves.",
                        SkillAnswer(text: t, figures: figs))
        }
        let later = monthsNamed(q).contains { $0 > today.monthKey } || has(q, "next month", " january", "broke", "before payday", "before my paycheck", "paycheck on")
        if later {
            if let p = nextPaycheck { t += " Your next paycheck, about \(money(p.cents)), is due \(day(p.day))."; figs.append(p.cents) }
            t += " Anything past today is an estimate: Finances can't see future spending."
        }
        return SkillAnswer(text: t, figures: figs)
    }

    func subscriptionList(_ list: [RecurringStream]) -> String {
        list.sorted { monthly($0) > monthly($1) }.map { "\($0.merchant) \(money($0.typicalCents))" }.joined(separator: ", ")
    }

    func subscriptions(_ q: String) async -> SkillAnswer {
        var used: [String] = []
        var a = await subscriptions(q, named: await streams(q, slotsUsed: &used))
        a.appleSlots = used
        return a
    }

    func subscriptions(_ q: String, named: [RecurringStream]) -> SkillAnswer {
        let subs = activeOut.filter(\.isSubscription)
        let figs = [subsMonthly, billsMonthly, subsMonthly + billsMonthly] + activeOut.map(\.typicalCents) + activeOut.map(monthly)
        let all = SkillAnswer(text: "You have \(subs.count) subscriptions, \(money(subsMonthly)) a month: \(subscriptionList(subs)).", figures: figs)
        if has(q, "go up", "went up", "gone up", "price", "increase", "raise", "more expensive") {
            return cant("I can't see price changes on your subscriptions.", all)
        }
        if has(q, "don't use", "dont use", "not using", "never use", "don't need", "dont need", "forgot") {
            return cant("I can't tell which ones you use.", all)
        }
        if has(q, "cancel my", "cancel the", "unsubscribe", "stop my"), !has(q, "save", "would", "if i"), let one = named.first {
            return SkillAnswer(text: "I can't cancel anything; Finances only reads your accounts. \(one.merchant) charges \(money(one.typicalCents)).",
                               figures: figs)
        }
        if named.count >= 2, has(q, "save", "cancel", "without", "drop") {
            let sum = named.reduce(Cents(0)) { $0 + monthly($1) }
            let each = named.map { "\($0.merchant) \(money(monthly($0)))" }.joined(separator: " and ")
            return SkillAnswer(text: "Cancelling \(each) would save \(money(sum)) a month.", figures: figs + [sum])
        }
        if let a = streamsAnswer(q, named: named, figures: figs) { return a }
        if let one = named.first {
            if has(q, "year", "annual") {
                let y = monthly(one) * 12
                return SkillAnswer(text: "\(one.merchant) is \(money(monthly(one))) a month, so a year without it would save \(money(y)).",
                                   figures: figs + [y])
            }
            var t = "\(one.merchant) charges \(money(one.typicalCents))"
            if let next = one.nextDay { t += "; the next one is due \(day(next))" }
            return SkillAnswer(text: t + ".", figures: figs)
        }
        if has(q, "year", "annual") {
            return SkillAnswer(text: "Your subscriptions cost \(money(subsMonthly)) a month, which is \(money(subsMonthly * 12)) a year: \(subscriptionList(subs)).",
                               figures: figs + [subsMonthly * 12])
        }
        if has(q, "bill", "recurring"), !has(q, "subscription", " subs ") || has(q, "bills and", "and bills", "all my") {
            let bills = activeOut.filter { !$0.isSubscription }
            return SkillAnswer(text: "Your recurring bills come to \(money(billsMonthly)) a month (\(subscriptionList(bills))), and subscriptions \(money(subsMonthly)): \(money(subsMonthly + billsMonthly)) a month in all.",
                               figures: figs)
        }
        return all
    }

    /// Recurring payments the question names, when it's more than one or a what-if: paid from an account, compared,
    /// added up.
    func streamsAnswer(_ q: String, named: [RecurringStream], figures figs: [Cents]) -> SkillAnswer? {
        guard !named.isEmpty else { return nil }
        let sum = named.reduce(Cents(0)) { $0 + $1.typicalCents }
        let list = named.map { "\($0.merchant) (\(money($0.typicalCents)))" }.joined(separator: " and ")
        if let from = sourceAccount(q), asksWhatsLeft(q) {
            return SkillAnswer(text: "You have \(money(from.cents)) in \(from.name). Paying \(list) from it would leave \(money(from.cents - sum)).",
                               figures: figs + named.map(\.typicalCents) + [sum, from.cents, from.cents - sum])
        }
        guard named.count >= 2 else { return nil }
        var t = named.map { b in "\(b.merchant) is \(money(b.typicalCents))" + (b.nextDay.map { ", next due \(day($0))" } ?? "") }.joined(separator: "; ") + "."
        if compares(q) { t += biggest(named.map { ($0.merchant, $0.typicalCents) }) }
        if has(q, "together", "both", "combined", "total", "in all", " and ") { t += " Together that's \(money(sum))." }
        return SkillAnswer(text: t, figures: figs + named.map(\.typicalCents) + [sum] + [abs(named[0].typicalCents - named[1].typicalCents)])
    }

    func cardPayoff(_ q: String) -> SkillAnswer {
        let owed = parts.debtsCents
        let named = accountsNamed(q).filter { $0.kind == .credit }
        let figs = [owed] + cards.compactMap(\.currentCents)
        let balances: SkillAnswer = named.isEmpty
            ? SkillAnswer(text: "You owe \(money(owed)) across your cards: " + cards.map { "\($0.name) \(money($0.currentCents ?? 0))" }.joined(separator: ", ") + ".", figures: figs)
            : SkillAnswer(text: named.map { "\($0.name): \(money($0.currentCents ?? 0))" }.joined(separator: "; ") + ".", figures: figs)
        let debt = named.isEmpty ? owed : named.reduce(Cents(0)) { $0 + ($1.currentCents ?? 0) }
        // Paying cards off from an account: what's left there.
        if let from = sourceAccount(q), asksWhatsLeft(q) || has(q, "clear", "pay off", "paid off", "pay them off", "wipe") {
            let what = named.isEmpty ? "all your cards" : named.map(\.name).joined(separator: " and ")
            return SkillAnswer(text: "You owe \(money(debt)) on \(what), and have \(money(from.cents)) in \(from.name). Paying it off from there would leave \(money(from.cents - debt)).",
                               figures: figs + [debt, from.cents, from.cents - debt])
        }
        let payments = ins.upcoming(days: 45).filter { item in item.kind == .cardPayment && (named.isEmpty || named.contains { item.title.hasPrefix($0.name) }) }
        let ordinalDay = lower(q).range(of: #"\b\d{1,2}(st|nd|rd|th)\b"#, options: .regularExpression) != nil
        let cantAsk = has(q, "apr", "interest", "minimum", "how long", "until", "paid off", "pay off", "payoff", "avalanche", "snowball",
                          "which card", "first", "utilization", "transfer", "debt free", "debt-free", "get out of", "carrying", "plan",
                          "by summer", "by next", "how fast", "limit")
        if !payments.isEmpty, !has(q, "apr", "interest", "minimum", "limit", "utilization"),
           has(q, "payment", "due") || ordinalDay || (has(q, "when") && !cantAsk) {
            var t = payments.map { "\($0.title): \(money($0.cents)) due \(day($0.day))" }.joined(separator: "; ") + "."
            t += " That's the statement balance; you owe \(money(debt)) now."
            return SkillAnswer(text: t, figures: figs + payments.map(\.cents) + [debt])
        }
        if cantAsk {
            return cant("I can't see your cards' interest rates, minimum payments or limits, so I can't work that out.", balances)
        }
        // Nothing asked for that a figure answers ("my cards are killing me"): what's owed, and what can't be planned.
        if !has(q, "how much", "owe", "balance", "total", "what", "which", "show", "list", "debt", "on my", "spent", "charged") {
            return cant("I can't build a payoff plan without your cards' interest rates and minimum payments.", balances)
        }
        return balances
    }

    func emergencyFund(_ q: String) -> SkillAnswer {
        let avg = averageSpending()
        var figs = [savings, checking, cashAndSavings, avg, parts.cents(.otherAssets)]
        let balances = SkillAnswer(text: "You have \(money(savings)) in savings and \(money(checking)) in checking.", figures: figs)
        if has(q, "essential", "necessit") {
            return cant("Finances doesn't know which of your spending counts as essentials, so I can't total it.",
                        SkillAnswer(text: "Your spending averaged \(money(avg)) a month over the last 6 full months.", figures: figs))
        }
        if let (months, label, cost) = monthsOfPayment(q) {
            let need = cost * Cents(months)
            let d = savings - need
            figs += [cost, need, abs(d)]
            return SkillAnswer(text: "\(label) for \(months == 12 ? "a year" : "\(months) months") is \(money(need)) (\(money(cost)) a month). Your savings hold \(money(savings)): \(money(abs(d))) \(d >= 0 ? "more" : "less") than that.",
                               figures: figs)
        }
        if let amt = amount(q), has(q, "cover", "pay", "afford", "handle") {
            figs += [checking - amt, savings - amt]
            return SkillAnswer(text: balances.text + " A \(money(amt)) bill would leave \(money(savings - amt)) in savings if paid from there.", figures: figs)
        }
        let n = (try? NSRegularExpression(pattern: #"(\d+)\s*months? of (?:expenses|spending)"#)).flatMap { re -> Int? in
            let l = lower(q)
            guard let m = re.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)), let r = Range(m.range(at: 1), in: l) else { return nil }
            return Int(l[r])
        }
        if let n {
            figs.append(avg * Cents(n))
            return SkillAnswer(text: "About \(money(avg * Cents(n))): \(n) times your average month of spending (\(money(avg)), the last 6 full months). That's an estimate.",
                               figures: figs)
        }
        if has(q, "how long", "how many months", "how many weeks", " last", "live off", "lost my job", "lose my job", "pays late",
               " vs ", "versus", "compared", "cover me", "get by", "for a while", "survive", "sideways", "went wrong", "hit the fan") {
            func span(_ base: Cents) -> String {
                let months = Double(base) / Double(max(avg, 1))
                return has(q, "week") ? String(format: "about %.0f weeks", months * 52 / 12) : String(format: "about %.1f months", months)
            }
            let t = "Your savings of \(money(savings)) would last \(span(savings)) at your average spending of \(money(avg)) a month (the last 6 full months); with checking too, \(money(cashAndSavings)), \(span(cashAndSavings)). That's an estimate: it assumes spending stays at that average."
            return SkillAnswer(text: t, figures: figs)
        }
        if has(q, "enough", "enuf", "status", "prepared", "target", "should", "how big", "safety net", "cushion", "ready") {
            return cant("Finances doesn't have an emergency fund target, so I can't say whether it's enough.", balances)
        }
        if has(q, "cash", "on hand") {
            return SkillAnswer(text: "You have \(money(checking)) in checking and \(money(savings)) in savings: \(money(cashAndSavings)) in all.", figures: figs)
        }
        return SkillAnswer(text: "You have \(money(savings)) in savings and \(money(checking)) in checking: \(money(cashAndSavings)) in all.", figures: figs)
    }

    /// "a year of rent", "6 months of bills": how many months, of what, and what it costs a month.
    func monthsOfPayment(_ q: String) -> (Int, String, Cents)? {
        let l = lower(q)
        guard let re = try? NSRegularExpression(pattern: #"\b(a|an|one|\d{1,2}|two|three|four|five|six|twelve)\s+(years?|months?)\s+(?:of|worth of)\s+(?:my\s+|the\s+)?([a-z]+(?:\s+[a-z]+)?)"#),
              let m = re.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)),
              let rn = Range(m.range(at: 1), in: l), let ru = Range(m.range(at: 2), in: l), let rw = Range(m.range(at: 3), in: l) else { return nil }
        let words = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "twelve": 12]
        guard let n = Int(l[rn]) ?? words[String(l[rn])] else { return nil }
        let months = l[ru].hasPrefix("year") ? n * 12 : n
        let what = String(l[rw])
        if what.hasPrefix("expense") || what.hasPrefix("spending") || what.hasPrefix("living") { return nil }
        if what.hasPrefix("bills") || what.hasPrefix("recurring") { return (months, "Your bills and subscriptions", subsMonthly + billsMonthly) }
        if what.hasPrefix("subscription") { return (months, "Your subscriptions", subsMonthly) }
        guard let b = streamsNamed(what).first else { return nil }
        return (months, "\(what.split(separator: " ").first.map { $0.capitalized } ?? what) (\(b.merchant))", monthly(b))
    }

    func monthDiff(_ q: String) async -> SkillAnswer {
        if has(q, "new places", "new merchant", "new store", "new shops", "new places") {
            return cant("I can't tell which places are new to you; Finances doesn't flag new merchants for Ask.")
        }
        if has(q, "one-off", "one off", "unusual", "unexpected") {
            return cant("I can't tell which purchases were one-offs; Finances doesn't flag them for Ask.")
        }
        let months = monthsNamed(q)
        let a: MonthKey, b: MonthKey
        if months.count >= 2 { (a, b) = (months[0], months[1]) }
        else if let one = months.first { (a, b) = (one, one.previous) }
        else { (a, b) = (today.monthKey, today.monthKey.previous) }
        func label(_ m: MonthKey) -> String { m == today.monthKey ? "\(monthName(m)) so far" : monthName(m) }
        let named = thingsNamed(q)
        if !named.things.isEmpty {
            let ra = monthRange(a), rb = monthRange(b)
            let rows = named.things.map { ($0, total($0, ra), total($0, rb)) }
            let ta = rows.reduce(Cents(0)) { $0 + $1.1 }, tb = rows.reduce(Cents(0)) { $0 + $1.2 }, diff = ta - tb
            let on = rows.count == 1 ? onThing(rows[0].0) : "on " + rows.map { name($0.0) }.joined(separator: " and ")
            var t = "You spent \(money(ta)) \(on) in \(label(a)) and \(money(tb)) in \(label(b)): \(money(abs(diff))) \(diff >= 0 ? "more" : "less")."
            if rows.count >= 2 { t += " " + rows.map { "\(name($0.0)) \(money($0.1)) against \(money($0.2))" }.joined(separator: "; ") + "." }
            if !named.loose.isEmpty { t = guessLine(named.loose) + " " + t }
            return SkillAnswer(text: t, figures: [ta, tb, abs(diff)] + rows.flatMap { [$0.1, $0.2, abs($0.1 - $0.2)] },
                               guesses: named.loose.isEmpty ? [] : ["category"])
        }
        var used: [String] = []
        let subject = await subject(q, slotsUsed: &used)
        let ra = monthRange(a), rb = monthRange(b)
        func subjectTotal(_ r: DayRange) -> Cents {
            switch subject {
            case .all: return s.totalSpending(range: r)
            case .category(let id): return s.spendingByCategory(range: r)[id] ?? 0
            case .phrase: return s.spending(on: subject, in: r).cents
            }
        }
        let ta = subjectTotal(ra), tb = subjectTotal(rb), diff = ta - tb
        var on = ""
        if case .category(let id) = subject { on = " on \(ins.category(id).name)" }
        var t = "You spent \(money(ta))\(on) in \(label(a)) and \(money(tb)) in \(label(b)): \(money(abs(diff))) \(diff >= 0 ? "more" : "less")."
        var figs = [ta, tb, abs(diff)]
        if case .all = subject {
            let ca = s.spendingByCategory(range: ra), cb = s.spendingByCategory(range: rb)
            let changes = Set(ca.keys).union(cb.keys).map { ($0, (ca[$0] ?? 0) - (cb[$0] ?? 0)) }
                .filter { diff >= 0 ? $0.1 > 0 : $0.1 < 0 }.sorted { abs($0.1) > abs($1.1) }.prefix(3)
            if !changes.isEmpty {
                t += " The biggest changes: " + changes.map { id, d in
                    figs += [ca[id] ?? 0, cb[id] ?? 0, abs(d)]
                    return "\(ins.category(id).name) \(money(ca[id] ?? 0)) against \(money(cb[id] ?? 0))"
                }.joined(separator: "; ") + "."
            }
        }
        return SkillAnswer(text: t, figures: figs, appleSlots: used)
    }

    func paycheckSplit(_ q: String) -> SkillAnswer {
        if let cut = payCut(q) { return cut }
        let year = has(q, "this year", "ytd", "year so far")
        let month = monthsNamed(q).first
        let r = year ? thisYear : month.map(monthRange) ?? monthRange(today.monthKey.previous)
        let when = year ? "this year" : month.map { $0 == today.monthKey ? "this month" : $0 == today.monthKey.previous ? "last month" : "in \(monthName($0))" } ?? "last month"
        let When = when.prefix(1).uppercased() + when.dropFirst()
        let f = s.cashFlow(range: r)
        let avgIn = averageIncome(), avgLeft = Cents((Double(fullMonths(6).reduce(Cents(0)) { $0 + s.cashFlow(range: monthRange($1)).net }) / 6).rounded())
        var figs = [f.income, f.spending, f.net, avgIn, avgLeft, billsMonthly]
        let basics = SkillAnswer(text: "\(when.capitalized(with: nil).prefix(1))\(when.dropFirst()) \(money(f.income)) came in and you spent \(money(f.spending)), leaving \(money(f.net)).",
                                 figures: figs)
        let rent = streamsNamed("rent").first
        if has(q, "50/30/20", "50 30 20", "50-30-20", "needs", "wants", "essential", "fixed cost", " fun", "should", "split my", "split of",
               "too high", "too much") {
            var more = basics
            if has(q, "rent"), let rent { more.text += " Rent is \(money(rent.typicalCents)) a month."; more.figures.append(rent.typicalCents) }
            return cant("Finances doesn't know which of your spending counts as needs, wants or fixed costs, so I can't work out that split.", more)
        }
        if let n = monthsSpan(q) { return cashFlow(months: n) }
        if has(q, "rent"), let rent {
            figs.append(rent.typicalCents)
            return SkillAnswer(text: "Rent is \(money(rent.typicalCents)) a month. \(When) \(money(f.income)) came in, so rent was \(pct(rent.typicalCents, of: f.income)) of it.",
                               figures: figs)
        }
        if has(q, "food", "eating", "groceries") {
            let byCat = s.spendingByCategory(range: r)
            let g = byCat[CategoryID(rawValue: "groceries")] ?? 0, d = byCat[CategoryID(rawValue: "dining")] ?? 0
            figs += [g, d, g + d]
            return SkillAnswer(text: "\(when.prefix(1).uppercased())\(when.dropFirst()) you spent \(money(g)) on groceries and \(money(d)) on dining: \(money(g + d)), \(pct(g + d, of: f.income)) of the \(money(f.income)) that came in.",
                               figures: figs)
        }
        if has(q, "save", "saving", "savings rate", "% of", "percent") {
            return SkillAnswer(text: "\(when.prefix(1).uppercased())\(when.dropFirst()) \(money(f.income)) came in and you spent \(money(f.spending)), so you kept \(money(f.net)): \(pct(f.net, of: f.income)) of your income.",
                               figures: figs)
        }
        if has(q, "take home", "take-home", "bring home") {
            return SkillAnswer(text: "\(When) \(money(f.income)) came in. Over the last 6 full months it averaged \(money(avgIn)) a month.", figures: figs)
        }
        if has(q, "left", "after") {
            return SkillAnswer(text: "\(When) you had \(money(f.net)) left after all spending, bills included. Over the last 6 full months it averaged \(money(avgLeft)) a month.",
                               figures: figs)
        }
        if has(q, "where does", "where did", "go ") {
            let top = s.spendingByCategory(range: r).filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(5)
            figs += top.map(\.value)
            return SkillAnswer(text: basics.text + " The most went to " + top.map { "\(ins.category($0.key).name) \(money($0.value))" }.joined(separator: ", ") + ".",
                               figures: figs)
        }
        return basics
    }

    func irregularIncome(_ q: String) -> SkillAnswer {
        let avg = averageIncome()
        let thisYear = (1...today.month).map { MonthKey(year: today.year, month: $0) }.filter { $0 < today.monthKey }
        let byMonth = thisYear.map { ($0, s.cashFlow(range: monthRange($0)).income) }
        let low = byMonth.min { $0.1 < $1.1 }, high = byMonth.max { $0.1 < $1.1 }
        var figs = [avg] + byMonth.map(\.1)
        let history = SkillAnswer(text: "Over the last 6 full months your income averaged \(money(avg)) a month"
                                  + (low.map { "; your lowest full month this year was \(monthName($0.0)) at \(money($0.1))" } ?? "") + ".",
                                  figures: figs)
        if has(q, "tax") { return SkillAnswer(text: OutOfScope.taxes.reply) }
        if let cut = payCut(q) { return cut }
        if has(q, "side income", "side hustle", "freelance", "gig", "1099") {
            let f = s.cashFlow(range: period(q) ?? monthRange(today.monthKey))
            return cant("Finances doesn't label income as side or freelance work, so I can't separate it.",
                        SkillAnswer(text: "In all, \(money(f.income)) came in \(period(q) == nil ? "this month" : "then").", figures: figs + [f.income]))
        }
        if has(q, "pays late", "paid late", "late payment", "could i cover", "months could") {
            let months = Double(savings) / Double(max(averageSpending(), 1))
            return SkillAnswer(text: String(format: "Your savings of %@ would cover about %.1f months at your average spending of %@ a month. That's an estimate.",
                                            money(savings), months, money(averageSpending())),
                               figures: figs + [savings, averageSpending(), cashAndSavings])
        }
        if has(q, "should", "safely", "baseline", "drops", "afford to pay") {
            return cant("I can't work out a safe amount to pay yourself; that's your call.", history)
        }
        if has(q, "lowest", "worst", "slowest", "least", "best", "highest", "most", "steady", "consistent", "varies", "vary") {
            var t = ""
            if let low, let high { t = "This year your lowest full month for income was \(monthName(low.0)) (\(money(low.1))) and your highest was \(monthName(high.0)) (\(money(high.1)))." }
            if has(q, "steady", "consistent", "varies", "vary") {
                t += " By month: " + byMonth.map { "\(monthName($0.0).prefix(3)) \(money($0.1))" }.joined(separator: ", ") + "."
            }
            return SkillAnswer(text: t.trimmingCharacters(in: .whitespaces), figures: figs)
        }
        if has(q, "interest", "dividend") {
            let r = period(q) ?? (QueryPeriod.thisYear.range(today: today) ?? monthRange(today.monthKey))
            let types = s.income(range: r)
            let interest = types.first { $0.categoryID.rawValue == "interest" }?.cents ?? 0
            figs.append(interest)
            return SkillAnswer(text: "You earned \(money(interest)) in interest \(QueryParser.period(in: q, today: today)?.phrase(today: today) ?? "this year").",
                               figures: figs)
        }
        if has(q, "average", "avg", "typical", "usual") {
            return SkillAnswer(text: "Your income averaged \(money(avg)) a month over the last 6 full months.", figures: figs)
        }
        if has(q, "paycheck amounts", "paychecks", "paycheck") {
            let last = s.cashFlow(range: monthRange(today.monthKey.previous)).income
            figs.append(last)
            var t = "Last month \(money(last)) came in."
            if let p = nextPaycheck { t += " Your next paycheck, \(money(p.cents)), is due \(day(p.day))."; figs.append(p.cents) }
            return SkillAnswer(text: t, figures: figs)
        }
        if QueryParser.period(in: q, today: today) == nil, let n = monthsSpan(q) { return cashFlow(months: n) }
        guard let p = periodNamed(q) else {
            // No period named: the last full month, and the average, not this month's few days.
            let last = s.cashFlow(range: monthRange(today.monthKey.previous)).income
            figs.append(last)
            return SkillAnswer(text: "Last month \(money(last)) came in. Over the last 6 full months your income averaged \(money(avg)) a month.", figures: figs)
        }
        let f = s.cashFlow(range: p.range)
        figs += [f.income, f.spending, f.net]
        return SkillAnswer(text: "\(money(f.income)) came in \(p.words)" + (f.income > 0 ? "; you spent \(money(f.spending)) in the same time." : "."), figures: figs)
    }

    /// The app's cash-flow tool over the last `months` months, this one included.
    func cashFlow(months: Int) -> SkillAnswer {
        let c = data.cashFlow(months: months)
        return SkillAnswer(text: c.sentence, tools: [c.tool], figures: (c.source?.figures ?? []) + AnswerCheck.amounts(in: c.sentence))
    }

    func investments(_ q: String) -> SkillAnswer {
        let r = data.investments()
        let invested = parts.cents(.investments)
        let figs = (r.source?.figures ?? []) + AnswerCheck.amounts(in: r.detail) + [invested]
        let total = r.source?.figures.first ?? invested
        let base = SkillAnswer(text: "Your investments are worth \(money(total)).", tools: [r.tool], figures: figs)
        if has(q, " sell", " buy", "should", "fee", "return", "gain", "diversif", "risk", "put into", "contribut", "deposit", "rebalanc") {
            return cant("I can't advise on trades, and Finances can't see fees, returns, contributions or cost basis.", base)
        }
        if has(q, "percent", "%", "share of", "portion", "how much of", "what part", "fraction", "proportion"),
           has(q, "net worth", "everything", "all my money", "total", "everything i have") {
            let nw = ins.netWorthCents
            return SkillAnswer(text: "Your investments, \(money(invested)), are \(pct(invested, of: nw)) of your \(money(nw)) net worth.",
                               tools: [r.tool], figures: figs + [nw])
        }
        let named = accountsNamed(q).filter { $0.kind == .investment }
        if !named.isEmpty, has(q, "inside", "what's in", "what is in", "holding", "made of", "invested in", "hold in", "made up", "consist") {
            return cant("I can only see your holdings across all your investment accounts, not account by account.",
                        SkillAnswer(text: named.map { "\($0.name) holds \(money($0.currentCents ?? 0))." }.joined(separator: " ") + " " + r.sentence,
                                    tools: [r.tool], figures: figs + named.compactMap(\.currentCents)))
        }
        if !named.isEmpty {
            return SkillAnswer(text: named.map { "\($0.name): \(money($0.currentCents ?? 0))" }.joined(separator: "; ") + ".",
                               tools: [r.tool], figures: figs + named.compactMap(\.currentCents))
        }
        if has(q, "biggest", "largest", "top", "holding", "allocation", "stocks", "bonds", " mix", "worth in", " in my accounts") || q.range(of: #"\b[A-Z]{3,5}\b"#, options: .regularExpression) != nil {
            return SkillAnswer(text: r.sentence, tools: [r.tool], figures: figs)
        }
        if has(q, "go up", "went up", "go down", "change", "doing", "gain", "grow", "this month", "up or down", "market", "lately",
               "performing", "performance") {
            let rc = data.investments(figure: "change")
            return SkillAnswer(text: rc.sentence, tools: [rc.tool], figures: figs)
        }
        return base
    }

    func spending(_ q: String) async -> SkillAnswer {
        let figure = has(q, "how many", "how often", "number of") ? "count" : ""
        let named = thingsNamed(q)
        let p = periodNamed(q)
        // Two or more things, one with no period named, or a loose word: worked out here.
        if figure.isEmpty, named.things.count >= 2 || (named.things.count == 1 && p == nil) || !named.loose.isEmpty {
            let r = p?.range ?? monthRange(today.monthKey)
            let words = p?.words ?? "this month"
            let rows = named.things.map { ($0, total($0, r)) }
            var figs = rows.map(\.1)
            var t: String
            if rows.count == 1 {
                t = "You spent \(money(rows[0].1)) \(onThing(rows[0].0)) \(words)"
                if p == nil { let y = total(rows[0].0, thisYear); t += " and \(money(y)) this year"; figs.append(y) }
                t += "."
            } else {
                let sum = rows.reduce(Cents(0)) { $0 + $1.1 }
                t = "You spent " + rows.map { "\(money($0.1)) \(onThing($0.0))" }.joined(separator: " and ") + " \(words)."
                if compares(q) { t += biggest(rows.map { (name($0.0), $0.1) }, "is where you spent more") }
                t += " Together that's \(money(sum))."
                figs += [sum, abs(rows[0].1 - rows[1].1)]
            }
            if !named.loose.isEmpty { t = guessLine(named.loose) + " " + t }
            return SkillAnswer(text: t, figures: figs, guesses: named.loose.isEmpty ? [] : ["category"])
        }
        var what = category(q).map { ins.category($0).name } ?? ""
        if named.things.count == 1 { what = name(named.things[0]) }
        var used: [String] = [], guesses: [String] = [], lead = ""
        // Nothing code can place: Apple picks a category or place from the person's own lists, said as a guess.
        if named.things.isEmpty, let slots,
           case .phrase(let ph) = SpendingSubject.named(in: q, today: today, categories: ins.ledger.categories),
           MerchantMatch.plain(ph, in: s.merchantCandidates(in: nil)).isEmpty {
            let cats = ins.ledger.categories.filter { $0.kind == .spending }.map(\.name)
            let pick = await slots.pick(q, about: "Which spending category or place the question is about, or All spending if it isn't about one.",
                                        from: cats + s.merchantCandidates(in: nil).map(\.name) + ["All spending"])
            used.append("subject=\(pick ?? "failed")")
            if let pick, pick != "All spending" { what = pick; guesses.append(pick); lead = "My best guess is that you mean \(pick). " }
        }
        let r = await data.spending(what: what, figure: figure, context: context(q))
        return SkillAnswer(text: lead + r.sentence, tools: [r.tool], figures: (r.source?.figures ?? []) + AnswerCheck.amounts(in: r.detail) + AnswerCheck.amounts(in: r.sentence),
                           guesses: (r.guess.map { [$0] } ?? []) + guesses, appleSlots: used)
    }

    func budget(_ q: String) -> SkillAnswer {
        let m = monthsNamed(q).first ?? today.monthKey
        let b = ins.budget(month: m)
        let sm = b.summary
        let past = m < today.monthKey
        let name = past ? monthName(m) : "this month"
        var figs = [sm.planTotalCents, sm.spentCents, sm.freeToSpendCents, sm.projectedTotalCents, sm.billsDueCents]
            + b.lines.flatMap { [$0.targetCents, $0.spentCents, $0.projectedCents] }
        let lines = categoriesNamed(q).compactMap { c in b.lines.first { $0.category == c.id } }
        if lines.count >= 2 {
            var t = lines.map { line -> String in
                let over = line.spentCents - line.targetCents
                figs.append(abs(over))
                let state = over > 0 ? "\(money(over)) over" : past ? "\(money(-over)) under" : line.status == .overPace ? "over pace" : "on track"
                return "\(ins.category(line.category).name): \(money(line.spentCents)) spent of \(money(line.targetCents)), \(state)"
            }.joined(separator: "; ") + "."
            if compares(q), let worst = lines.max(by: { $0.spentCents - $0.targetCents < $1.spentCents - $1.targetCents }),
               worst.spentCents > worst.targetCents {
                t += " \(ins.category(worst.category).name) is further over."
            }
            return SkillAnswer(text: t, figures: figs)
        }
        if let id = category(q), let line = b.lines.first(where: { $0.category == id }) {
            let cat = ins.category(id).name
            var t = "Your \(cat) budget for \(past ? monthName(m) : "this month") is \(money(line.targetCents)); you spent \(money(line.spentCents))"
            let over = line.spentCents - line.targetCents
            if past || over > 0 {
                t += over > 0 ? ", \(money(over)) over." : ", \(money(-over)) under."
                figs.append(abs(over))
            } else {
                t += " so far, and you're on pace for \(money(line.projectedCents))."
            }
            return SkillAnswer(text: t, figures: figs)
        }
        if has(q, "make me", "create", "build me", "set up", "plan for me", "make a budget") {
            return SkillAnswer(text: "Finances builds your budget from your spending. This month's plan is \(money(sm.planTotalCents)): "
                               + b.lines.filter { $0.targetCents > 0 }.sorted { $0.targetCents > $1.targetCents }.prefix(6)
                                .map { "\(ins.category($0.category).name) \(money($0.targetCents))" }.joined(separator: ", ") + ".",
                               figures: figs)
        }
        if has(q, "which categor", "what categor", "over budget in", "categories", "where am i over") {
            let over = b.lines.filter { past ? $0.spentCents > $0.targetCents : $0.status == .overPace }
            if over.isEmpty { return SkillAnswer(text: "No category is over pace \(name).", figures: figs) }
            return SkillAnswer(text: (past ? "Over budget in \(name): " : "Over pace this month: ")
                               + over.map { "\(ins.category($0.category).name) (\(money($0.spentCents)) spent of \(money($0.targetCents)))" }.joined(separator: ", ") + ".",
                               figures: figs)
        }
        if past {
            let d = sm.spentCents - sm.planTotalCents
            figs.append(abs(d))
            return SkillAnswer(text: "In \(name) you spent \(money(sm.spentCents)) against a \(money(sm.planTotalCents)) plan: \(money(abs(d))) \(d > 0 ? "over" : "under").",
                               figures: figs)
        }
        if has(q, "left", "remaining", "free") {
            return SkillAnswer(text: "You have \(money(sm.freeToSpendCents)) left to spend this month, after \(money(sm.billsDueCents)) of bills still due.",
                               figures: figs)
        }
        var t = "You've spent \(money(sm.spentCents)) of this month's \(money(sm.planTotalCents)) plan, and \(money(sm.freeToSpendCents)) is left to spend."
        if has(q, "blow", "gonna", "going to", "will i", "projected", "pace", "on track", "end up", "keep spending", "like this",
               " will ", "end of the month", "by the end", "end the month", "finish the month", "on course") {
            t += " At this pace you'd end the month at about \(money(sm.projectedTotalCents))."
        }
        return SkillAnswer(text: t, figures: figs)
    }

    func bills(_ q: String) async -> SkillAnswer {
        var used: [String] = []
        var a = bills(q, named: await streams(q, slotsUsed: &used))
        a.appleSlots = used
        return a
    }

    func bills(_ q: String, named: [RecurringStream]) -> SkillAnswer {
        let pay = nextPaycheck
        var figs = pay.map { [$0.cents] } ?? []
        if has(q, "paycheck", "payday", "get paid", "paid next"), !has(q, "before") {
            guard let pay else { return cant("I don't see a paycheck coming in the next 45 days.") }
            return SkillAnswer(text: "Your next paycheck, \(money(pay.cents)), is due \(day(pay.day)).", figures: figs)
        }
        if let a = streamsAnswer(q, named: named, figures: figs) { return a }
        if let one = named.first {
            var t = "\(one.merchant) is \(money(one.typicalCents))"
            if let next = one.nextDay { t += ", next due \(day(next))" }
            return SkillAnswer(text: t + ".", figures: figs + [one.typicalCents])
        }
        var days = 30
        if has(q, "tomorrow", "tmrw", "tmr ") { days = 1 }
        else if has(q, "before payday", "before my paycheck", "before i get paid"), let pay { days = max(1, pay.day.days(since: today)) }
        else if has(q, "2 weeks", "two weeks", "14 days", "fortnight") { days = 14 }
        else if has(q, "week", "7 days", "seven days") { days = 7 }
        else if has(q, "60 days", "2 months", "two months") { days = 60 }
        else if has(q, "end of the year", "end of year", "rest of the year", "new year", "year end", "year-end") {
            days = DayKey(today.year, 12, 31).days(since: today)
        } else if has(q, "end of the month", "end of month", "rest of the month", "this month") {
            days = today.monthKey.lastDay.days(since: today)
        }
        let due = ins.upcoming(days: days).filter { $0.kind != .income }
        let total = due.reduce(Cents(0)) { $0 + $1.cents }
        figs += [total] + due.map(\.cents)
        let window = days == 1 ? "tomorrow" : "in the next \(days) days (through \(day(today.adding(days: days))))"
        if has(q, "checking"), has(q, "cover", "enough") {
            let due30 = ins.upcoming(days: 30).filter { $0.kind != .income }.reduce(Cents(0)) { $0 + $1.cents }
            figs += [checking, due30, checking - due30]
            return SkillAnswer(text: "You have \(money(checking)) in checking, and \(money(due30)) is due in the next 30 days; that would leave \(money(checking - due30)).",
                               figures: figs)
        }
        if due.isEmpty { return SkillAnswer(text: "Nothing is due \(window).", figures: figs) }
        return SkillAnswer(text: "\(money(total)) is due \(window): " + due.map { "\($0.title) \(money($0.cents)) on \(day($0.day))" }.joined(separator: ", ") + ".",
                           figures: figs)
    }

    func netWorth(_ q: String) -> SkillAnswer {
        let now = ins.netWorthCents
        let range: NetWorthRange = has(q, "week", " wk ", " wks ") ? .oneWeek : has(q, "6 month", "six month", "half a year", "half year") ? .sixMonths
            : has(q, "3 month", "three month", "quarter") ? .threeMonths : has(q, "year", "12 month", "ytd", " yr ") ? .oneYear
            : has(q, "all time", "ever", "since i started") ? .all : has(q, "overall", "in general", "big picture") ? .oneYear : .oneMonth
        let c = NetWorthSeries.change(ins.netWorthDays, over: range, today: today)
        var figs = [now] + (c.map { [$0.startCents, $0.endCents, abs($0.deltaCents), $0.maxCents, $0.minCents] } ?? [])
        let span: String = switch range {
        case .oneWeek: "the last week"
        case .oneMonth: "the last month"
        case .threeMonths: "the last 3 months"
        case .sixMonths: "the last 6 months"
        case .oneYear: "the last year"
        default: "all your history"
        }
        let named = accountsNamed(q)
        if has(q, "without", "excluding", "minus", "not counting", "except"), let a = named.first {
            let rest = now - (a.currentCents ?? 0)
            figs += [a.currentCents ?? 0, rest]
            return SkillAnswer(text: "Your net worth is \(money(now)); without \(a.name) (\(money(a.currentCents ?? 0))) it's \(money(rest)).", figures: figs)
        }
        guard let c else { return SkillAnswer(text: "Your net worth is \(money(now)).", figures: figs) }
        if has(q, "ago", "used to be", "start of"), !has(q, "richer", "poorer", "change", "grow", "more than", "less than") {
            return SkillAnswer(text: "Your net worth was \(money(c.startCents)) on \(day(c.startDay)), \(c.startDay.year); it's \(money(now)) now.", figures: figs)
        }
        if has(q, "highest", "peak", "most it", "max") {
            return SkillAnswer(text: "Over \(span) your net worth peaked at \(money(c.maxCents)); it's \(money(now)) now.", figures: figs)
        }
        if has(q, "change", "grow", "grew", "richer", "poorer", "go down", "went down", "go up", "went up", "drop", "trend", "over the",
               "since", "doing", " vs ", "versus", "compared", " back ", " up ", " down ", " dwn ", "overall", "progress") {
            let up = c.deltaCents >= 0
            return SkillAnswer(text: "Over \(span) your net worth went \(up ? "up" : "down") \(money(abs(c.deltaCents))), from \(money(c.startCents)) to \(money(c.endCents)).",
                               figures: figs)
        }
        return SkillAnswer(text: "Your net worth is \(money(now)).", figures: figs)
    }

    func accounts(_ q: String) -> SkillAnswer {
        let p = parts
        var figs = [checking, savings, cashAndSavings, p.debtsCents, ins.netWorthCents, p.cents(.investments)] + visibleAccounts.compactMap(\.currentCents)
        let list = visibleAccounts.map { "\($0.name) \(money($0.currentCents ?? 0))" }.joined(separator: ", ")
        if has(q, "checking"), has(q, "saving") {
            figs.append(checking + savings)
            return SkillAnswer(text: "You have \(money(checking)) in checking and \(money(savings)) in savings: \(money(checking + savings)) together.", figures: figs)
        }
        let named = accountsNamed(q)
        // Several things asked at once: each of them.
        var asked: [String] = named.map { "\($0.name): \(money($0.currentCents ?? 0))" }
        if has(q, "checking", "chequing"), !named.contains(where: { $0.kind == .depository }) { asked.append("Checking: \(money(checking))") }
        if has(q, "saving"), !named.contains(where: { $0.kind == .depository }) { asked.append("Savings: \(money(savings))") }
        if has(q, "card", " owe", "debt"), !named.contains(where: { $0.kind == .credit }) { asked.append("Owed on your cards: \(money(p.debtsCents))") }
        if has(q, "invest", "retirement", "401", " ira "), !named.contains(where: { $0.kind == .investment }) {
            asked.append("Invested: \(money(p.cents(.investments)))")
        }
        if asked.count >= 2 { return SkillAnswer(text: asked.joined(separator: ". ") + ".", figures: figs) }
        if !named.isEmpty {
            return SkillAnswer(text: named.map { "\($0.name): \(money($0.currentCents ?? 0))" }.joined(separator: "; ") + ".", figures: figs)
        }
        if has(q, "overdrawn", "negative") {
            return SkillAnswer(text: "Your checking balance is \(money(checking))" + (checking >= 0 ? ", so it isn't overdrawn." : "."), figures: figs)
        }
        if has(q, "checking", "chekcing", "chequing") { return SkillAnswer(text: "You have \(money(checking)) in checking.", figures: figs) }
        if has(q, "saving") { return SkillAnswer(text: "You have \(money(savings)) in savings.", figures: figs) }
        if has(q, "card", "owe", "debt") {
            return SkillAnswer(text: "You owe \(money(p.debtsCents)) across your cards: " + cards.map { "\($0.name) \(money($0.currentCents ?? 0))" }.joined(separator: ", ") + ".",
                               figures: figs)
        }
        if has(q, "most money", "biggest", "largest", "most in"), let top = visibleAccounts.filter({ $0.kind != .credit && $0.kind != .loan }).max(by: { ($0.currentCents ?? 0) < ($1.currentCents ?? 0) }) {
            return SkillAnswer(text: "\(top.name) holds the most: \(money(top.currentCents ?? 0)).", figures: figs)
        }
        if has(q, "how much money", "how much do i have", "what do i have") {
            return SkillAnswer(text: "You have \(money(checking)) in checking and \(money(savings)) in savings, and your net worth is \(money(ins.netWorthCents)).",
                               figures: figs)
        }
        return SkillAnswer(text: "Your accounts: \(list). Net worth: \(money(ins.netWorthCents)).", figures: figs)
    }

    func transactions(_ q: String) async -> SkillAnswer {
        if has(q, "refund", "returned", "money back") { return cant("I can't pick out refunds; Finances doesn't flag them for Ask.") }
        if has(q, "biggest purchase", "largest purchase", "most expensive purchase", "biggest charge", "largest charge") {
            return cant("I can't sort single purchases by size yet; I can find purchases over an amount.")
        }
        if has(q, "twice", "double", "duplicate") { return cant("I can't spot duplicate charges; Finances doesn't flag them for Ask.") }
        if has(q, "how many", "how often", "number of") { return await spending(q) }
        // Two places or categories compared: their totals.
        if thingsNamed(q).things.count >= 2, compares(q) || has(q, "spend", "spent") { return await spending(q) }
        // A day with no month ("that charge on the 3rd"): the latest such day, said as a guess at the month.
        let l = lower(q)
        if monthsNamed(q).isEmpty, QueryParser.period(in: q, today: today) == nil,
           let m = l.range(of: #"\b(\d{1,2})(st|nd|rd|th)\b"#, options: .regularExpression),
           let n = Int(l[m].prefix { $0.isNumber }), (1...31).contains(n) {
            var month = n <= today.day ? today.monthKey : today.monthKey.previous
            if n > month.lastDay.day { month = month.previous }
            let d = DayKey(month.year, month.month, n)
            var query = TransactionQuery()
            query.period = .between(DayRange(d, d))
            let r = await data.findTransactions(query: query)
            return cant("I'm not sure which month you mean, so here's \(day(d)):",
                        SkillAnswer(text: r.sentence, tools: [r.tool], figures: (r.source?.figures ?? []) + AnswerCheck.amounts(in: r.detail) + AnswerCheck.amounts(in: r.sentence)))
        }
        // Words that only say "one purchase" aren't a place's name.
        let cleaned = q.replacingOccurrences(of: #"(?i)\b(single|individual|particular)\b"#, with: " ", options: .regularExpression)
        var query = QueryParser.parse(cleaned, today: today, categories: ins.ledger.categories)
        if query.period == nil, let r = period(q) { query.period = .between(r) }
        let r = await data.findTransactions(query: query)
        return SkillAnswer(text: r.sentence, tools: [r.tool], figures: (r.source?.figures ?? []) + AnswerCheck.amounts(in: r.detail) + AnswerCheck.amounts(in: r.sentence),
                           guesses: r.guess.map { [$0] } ?? [])
    }
}
