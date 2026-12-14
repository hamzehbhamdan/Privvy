import Foundation

/// The figures the answers and the reading work from: balances, bills, averages, and the small phrases that
/// say them. All of it is worked out by code from the person's data.
extension QuestionWords {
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
    func averageSpending(months n: Int = 6) -> Cents {
        fullMonths(n).reduce(Cents(0)) { $0 + s.totalSpending(range: monthRange($1)) } / Cents(n)
    }
    func averageIncome(months n: Int = 6) -> Cents {
        fullMonths(n).reduce(Cents(0)) { $0 + s.cashFlow(range: monthRange($1)).income } / Cents(n)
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

    func subscriptionList(_ list: [RecurringStream]) -> String {
        list.sorted { monthly($0) > monthly($1) }.map { "\($0.merchant) \(money($0.typicalCents))" }.joined(separator: ", ")
    }

    /// The app's cash-flow tool over the last `months` months, this one included.
    func cashFlow(months: Int) -> (text: String, figures: [Cents]) {
        let c = data.cashFlow(months: months)
        return (c.sentence, (c.source?.figures ?? []) + AnswerCheck.amounts(in: c.sentence))
    }
}
