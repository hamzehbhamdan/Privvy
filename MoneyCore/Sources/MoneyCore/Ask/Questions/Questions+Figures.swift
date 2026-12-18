import Foundation

/// The figures the answers and the reading work from: balances, bills, averages, and the small phrases that
/// say them. All of it is worked out by code from the person's data.
extension QuestionWords {
    var parts: NetWorthParts { NetWorthParts.build(ins) }
    var checking: Cents { parts.cents(.cash) }
    var savings: Cents { parts.cents(.savings) }
    /// Checking plus savings. A manual asset (a house, a car) is not cash, so it is not here.
    var cashAndSavings: Cents { let p = parts; return p.cents(.cash) + p.cents(.savings) }
    /// What net worth counts as owed on credit cards alone (loans are `loansOwed`).
    var cardsOwed: Cents { parts.cents(.cards) }
    var loansOwed: Cents { parts.cents(.loans) }
    /// Manual assets and accounts of no other kind: a house, a car.
    var otherAssets: Cents { parts.cents(.otherAssets) }
    /// The lines net worth counts in these groups: accounts in the ledger's order, then manual assets.
    func lines(_ kinds: [NetWorthParts.Group.Kind]) -> [NetWorthParts.Line] {
        let p = parts
        let all = (p.assets + p.debts).filter { kinds.contains($0.kind) }.flatMap(\.lines)
        let order = ins.ledger.accounts.map(\.id)
        let accounts = all.filter { $0.accountID != nil }.sorted { (order.firstIndex(of: $0.accountID!) ?? 0) < (order.firstIndex(of: $1.accountID!) ?? 0) }
        return accounts + all.filter { $0.accountID == nil }
    }
    var cards: [Account] { ins.ledger.accounts.filter { $0.kind == .credit && !$0.isHidden } }
    var visibleAccounts: [Account] { ins.ledger.accounts.filter { !$0.isHidden } }
    var activeOut: [RecurringStream] { ins.bills.filter { $0.isActive && $0.direction == .outflow } }
    func monthly(_ b: RecurringStream) -> Cents { b.cadence.monthlyCents(b.typicalCents) }
    var subsMonthly: Cents { activeOut.filter(\.isSubscription).reduce(0) { $0 + monthly($1) } }
    var billsMonthly: Cents { activeOut.filter { !$0.isSubscription }.reduce(0) { $0 + monthly($1) } }
    var nextPaycheck: UpcomingItem? { ins.upcoming(days: 45).first { $0.kind == .income } }

    /// The last `n` full months, oldest first.
    func fullMonths(_ n: Int) -> [MonthKey] { (1...n).reversed().map { today.monthKey.adding(months: -$0) } }
    /// The first month the data has in full: the month of the first day of data if that is its 1st, else the next.
    var firstFullMonth: MonthKey? {
        guard let d = ins.ledger.transactions.map(\.day).min() else { return nil }
        return d.day == 1 ? d.monthKey : d.monthKey.next
    }
    /// The last `n` full months, but only those the data covers in full (none when it has no full month yet).
    func averagedMonths(_ n: Int) -> [MonthKey] {
        guard n >= 1, let first = firstFullMonth else { return [] }
        return fullMonths(n).filter { $0 >= first }
    }
    /// The average spending over exactly these months (from `averagedMonths`); nil when there are none, so a month the
    /// data doesn't cover is never counted as $0.
    func averageSpending(over months: [MonthKey]) -> Cents? {
        guard !months.isEmpty else { return nil }
        return months.reduce(Cents(0)) { $0 + s.totalSpending(range: monthRange($1)) } / Cents(months.count)
    }
    /// The average income over exactly these months, as `averageSpending`.
    func averageIncome(over months: [MonthKey]) -> Cents? {
        guard !months.isEmpty else { return nil }
        return months.reduce(Cents(0)) { $0 + s.cashFlow(range: monthRange($1)).income } / Cents(months.count)
    }

    func monthName(_ m: MonthKey) -> String { Self.monthNames[m.month - 1].capitalized }
    func monthRange(_ m: MonthKey) -> DayRange { DayRange(m.firstDay, min(m.lastDay, today)) }
    var thisYear: DayRange { QueryPeriod.thisYear.range(today: today) ?? monthRange(today.monthKey) }
    func day(_ d: DayKey) -> String { "\(Self.monthNames[d.month - 1].capitalized.prefix(3)) \(d.day)" }

    func pct(_ part: Cents, of whole: Cents) -> String {
        guard whole != 0 else { return "0%" }
        return String(format: "%.0f%%", Double(part) / Double(whole) * 100)
    }

    /// "at Juniper Kitchen", "on Groceries".
    func onThing(_ t: Thing) -> String {
        switch t {
        case .store(let n): return "at \(n)"
        case .category(let id): return "on \(ins.category(id).name)"
        case .list(let phrase, _): return "on \(phrase)"
        }
    }

    func guessLine(_ loose: [CategoryID]) -> String {
        "My best guess is that you mean \(loose.map { ins.category($0).name }.joined(separator: " and ")) spending."
    }

    /// Which of the items is bigger, and by how much.
    func biggest(_ items: [(String, Cents)], _ phrase: String = "is the bigger one") -> String {
        guard items.count >= 2, let top = items.max(by: { $0.1 < $1.1 }) else { return "" }
        if items.allSatisfy({ $0.1 == top.1 }) { return " They're the same." }
        return " \(top.0) \(phrase), by \(money(top.1 - (items.filter { $0.0 != top.0 }.map(\.1).max() ?? 0)))."
    }

    /// "billed yearly" for a bill that isn't charged monthly, so its monthly amount reads as the share it is.
    func billed(_ b: RecurringStream) -> String? {
        switch b.cadence {
        case .monthly, .unknown: nil
        default: "billed \(b.cadence.label.lowercased())"
        }
    }

    /// Billed yearly or each quarter: said at its own price, apart from what's paid each month.
    func longCycle(_ b: RecurringStream) -> Bool { b.cadence == .yearly || b.cadence == .quarterly }
    /// "a year", "a quarter": how often a bill that isn't monthly is paid.
    func perCycle(_ b: RecurringStream) -> String { b.cadence == .quarterly ? "a quarter" : b.cadence == .yearly ? "a year" : "each time" }
    /// What a bill costs over a year.
    func yearly(_ b: RecurringStream) -> Cents {
        switch b.cadence {
        case .yearly: b.typicalCents
        case .quarterly: b.typicalCents * 4
        default: monthly(b) * 12
        }
    }

    /// Each bill at its monthly amount, so the list adds up to the monthly total.
    func subscriptionList(_ list: [RecurringStream]) -> String {
        list.sorted { monthly($0) > monthly($1) }.map { b in
            "\(b.merchant) \(money(monthly(b)))" + (billed(b).map { " (\($0))" } ?? "")
        }.joined(separator: ", ")
    }

    /// "a, b and c".
    func andList(_ parts: [String]) -> String {
        parts.count < 2 ? (parts.first ?? "") : parts.dropLast().joined(separator: ", ") + " and " + parts.last!
    }
    func capitalized(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    /// The app's cash-flow tool over the last `months` months, this one included.
    func cashFlow(months: Int) -> (text: String, figures: [Cents]) {
        let c = data.cashFlow(months: months)
        return (c.sentence, (c.source?.figures ?? []) + AnswerCheck.amounts(in: c.sentence))
    }
    /// The cash-flow tool over these months, oldest first; `span` says them ("from August to October").
    func cashFlow(keys: [MonthKey], span: String) -> (text: String, figures: [Cents]) {
        let c = data.cashFlow(keys: keys, span: span)
        return (c.sentence, (c.source?.figures ?? []) + AnswerCheck.amounts(in: c.sentence))
    }
    /// The months a range covers whole: it starts on a 1st and ends on a month's last day, or today. Nil otherwise.
    func wholeMonths(_ r: DayRange) -> [MonthKey]? {
        guard r.start.day == 1, r.end == r.end.monthKey.lastDay || r.end == today else { return nil }
        var out: [MonthKey] = [], m = r.start.monthKey
        while m <= r.end.monthKey, out.count < 25 { out.append(m); m = m.next }
        return out
    }
}
