import Foundation

/// What a blank can be: the lists the person picks from. Every value comes from the person's own data, never invented.
extension Questions {
    /// The choices for one blank of `kind`, always holding the value its sentence shows (a typed one, or what the
    /// answer falls back on, too).
    public func options(for slot: BlankSlot, in kind: QuestionKind, _ r: Reading) -> [BlankValue] {
        var out = listed(slot, in: kind)
        if let current = value(of: slot, kind, r), !out.contains(where: { same($0, current) }) { out.append(current) }
        return out
    }

    /// The list alone, without the current value. A default reading takes its values from here.
    func listed(_ slot: BlankSlot, in kind: QuestionKind) -> [BlankValue] {
        switch slot {
        case .period: return periodChoices(kind)
        case .thing, .thing2: return thingChoices(kind, slot)
        case .account, .account2: return accountChoices(kind)
        case .stream, .stream2: return k.activeOut.sorted { $0.merchant < $1.merchant }.map { .stream($0) }
        case .paying: return payingChoices()
        case .amount: return Self.amounts.map { .amount($0) }
        case .month, .month2: return monthChoices(kind).map { .month($0) }
        case .span, .span2: return spanChoices().map { .span($0) }
        case .window: return windowChoices().map { .window($0) }
        case .overMonths: return averageChoices().map { .overMonths($0) }
        case .card: return [.card(nil)] + k.cards.map { .card($0.name) }
        case .count: return [1, 3, 5, 10].map { .count($0) }
        case .soFar: return [.soFar(false), .soFar(true)]
        }
    }

    static let amounts: [Cents] = [5_000, 10_000, 20_000, 30_000, 50_000, 100_000]

    // MARK: Periods and months

    /// This month, last month, each month back to the data's first, this year, then the last 3, 6 and 12 months
    /// (only where the data covers them). Cash flow counts months, so its spans are `overMonths` values.
    private func periodChoices(_ kind: QuestionKind) -> [BlankValue] {
        if kind.id == "monthRank" { return rankChoices() }
        let start = dataStart
        func reaches(_ range: DayRange) -> Bool { start.map { range.end >= $0 } ?? true }
        var out: [BlankValue] = []
        for words in ["this month", "last month"] { if let p = k.periodNamed(words), reaches(p.range) { out.append(.period(p)) } }
        if let start {
            var m = today.monthKey.adding(months: -2)
            while m >= start.monthKey { out.append(.period(monthPeriod(m))); m = m.previous }
        }
        if let year = k.periodNamed("this year"), reaches(year.range), start.map({ year.range.start >= $0 }) ?? true {
            out.append(.period(year))
        }
        for n in [3, 6, 12] {
            if kind.id == "cashFlow" { if covers(months: n) { out.append(.overMonths(n)) } }
            else if let p = lastMonths(n), start.map({ p.range.start >= $0 }) ?? false { out.append(.period(p)) }
        }
        return out
    }

    /// The months a ranking can cover: this year's full months, last year's, and the last 3, 6 and 12 full months,
    /// where the data has them in full.
    private func rankChoices() -> [BlankValue] {
        var out: [BlankValue] = []
        guard let first = k.firstFullMonth else { return out }
        if let year = k.periodNamed("this year"), today.month > 1, first < today.monthKey { out.append(.period(year)) }
        if let last = k.periodNamed("last year"), first <= MonthKey(year: today.year - 1, month: 12) { out.append(.period(last)) }
        for n in [3, 6, 12] where first <= today.monthKey.adding(months: -n) { out.append(.overMonths(n)) }
        return out
    }

    func monthPeriod(_ m: MonthKey) -> Period {
        let q = QueryPeriod.month(m)
        return Period(range: q.range(today: today) ?? k.monthRange(m), words: q.phrase(today: today))
    }

    /// "over the last 6 months", as the reader says it.
    func lastMonths(_ n: Int) -> Period? { k.periodNamed("over the last \(n) months") }

    /// Whether the data reaches back to the first day of the earliest of the last `n` months (this one included).
    private func covers(months n: Int) -> Bool {
        guard let start = dataStart else { return false }
        return start <= today.monthKey.adding(months: -(n - 1)).firstDay
    }

    /// Each month back to the month the data starts, newest first. A past month's budget is no use for this one.
    private func monthChoices(_ kind: QuestionKind) -> [MonthKey] {
        guard let start = dataStart else { return kind.id == "budgetPastMonth" ? [] : [today.monthKey] }
        var out: [MonthKey] = []
        var m = today.monthKey
        while m >= start.monthKey { out.append(m); m = m.previous }
        return kind.id == "budgetPastMonth" ? out.filter { $0 < today.monthKey } : out
    }

    /// Full months of data before this month (a month the data starts partway through isn't full).
    func fullMonthsOfData() -> Int {
        guard let start = dataStart else { return 0 }
        var n = 0
        var m = today.monthKey.previous
        while m.firstDay >= start, n < 24 { n += 1; m = m.previous }
        return n
    }

    /// Averages over the last 3, 6 and 12 full months and this year's full months, where that many exist.
    private func averageChoices() -> [Int] {
        let have = fullMonthsOfData()
        var out = [3, 6, 12].filter { $0 <= have }
        let thisYear = today.month - 1
        if thisYear >= 2, thisYear <= have, !out.contains(thisYear) { out.append(thisYear); out.sort() }
        // Thin data: the full months there are (up to 6), as the sentence's own fallback says.
        let few = min(6, have)
        if few >= 1, !out.contains(few) { out.append(few); out.sort() }
        return out
    }

    /// The spans the net worth history reaches back through, then all of it. When it reaches back through none of them,
    /// the shortest is kept.
    private func spanChoices() -> [NetWorthRange] {
        guard let first = ins.netWorthDays.map(\.day).min() else { return NetWorthRange.allCases }
        var out = NetWorthRange.allCases.filter { $0 != .all && ($0.startDay(today: today).map { $0 >= first } ?? false) }
        if out.isEmpty { out = [.oneWeek] }
        return out + [.all]
    }

    // MARK: Things, accounts, bills

    /// Categories with spending in the last 365 days, then the 20 stores with the most, then the person's lists and
    /// "New list…" (for the kinds that take stores). A budget line's category for
    /// a budget question. Typing a store or category outside this list still works; it is added as the current value.
    private func thingChoices(_ kind: QuestionKind, _ slot: BlankSlot) -> [BlankValue] {
        if kind.id == "budgetCategory" {
            return ins.budget(month: today.monthKey).lines.map { .thing(.category($0.category)) }
        }
        let year = DayRange(today.adding(days: -364), today)
        let categories = s.spendingByCategory(range: year).filter { $0.value > 0 }
            .sorted { ($1.value, $0.key.rawValue) < ($0.value, $1.key.rawValue) }.map { BlankValue.thing(.category($0.key)) }
        let stores = s.merchantCandidates(in: year).filter { $0.cents > 0 }
            .sorted { ($1.cents, $0.name) < ($0.cents, $1.name) }.prefix(20).map { BlankValue.thing(.store($0.name)) }
        let all = ["spendAverage", "monthCompare", "topStores"].contains(kind.id) && slot == .thing ? [BlankValue.thing(nil)] : []
        // The top places are ranked across every place, or within a category; a store has no places to rank.
        if kind.id == "topStores" { return all + categories }
        // Lists of places take the same kinds that take stores; a budget line is a category.
        let lists: [BlankValue] = Self.listKinds.contains(kind.id)
            ? savedLists.sorted { ($0.title, $0.phrase) < ($1.title, $1.phrase) }.map { .thing(.list(phrase: $0.phrase, title: $0.title)) } + [.newList]
            : []
        return all + categories + stores + lists
    }

    /// The kinds whose thing blank takes a list of places.
    static let listKinds: Set<String> = ["spendOn", "purchaseCount", "spendCompare", "spendAverage", "monthCompare"]

    /// Every visible account by name, then checking, savings, cards, investments, and checking and savings.
    /// Paying from an account takes only a bank account.
    private func accountChoices(_ kind: QuestionKind) -> [BlankValue] {
        let p = k.parts
        var out: [AccountPick] = []
        let payingFrom = kind.id == "payFrom"
        for a in k.visibleAccounts where !payingFrom || a.kind == .depository {
            out.append(AccountPick(label: a.name, cents: a.currentCents ?? 0, kind: a.kind == .credit ? "card" : a.kind == .investment ? "investment" : "account"))
        }
        let hasChecking = p.assets.contains { $0.kind == .cash }, hasSavings = p.assets.contains { $0.kind == .savings }
        if hasChecking { out.append(AccountPick(label: "Checking", cents: k.checking, kind: "checking")) }
        if hasSavings { out.append(AccountPick(label: "Savings", cents: k.savings, kind: "savings")) }
        if !payingFrom, !k.cards.isEmpty { out.append(AccountPick(label: "Owed on your cards", cents: p.cents(.cards), kind: "cards")) }
        if !payingFrom, k.visibleAccounts.contains(where: { $0.kind == .investment }) {
            out.append(AccountPick(label: "Investments", cents: p.cents(.investments), kind: "investments"))
        }
        if hasChecking, hasSavings { out.append(AccountPick(label: "Checking and savings", cents: k.cashAndSavings, kind: "cash")) }
        return out.map { .account($0) }
    }

    /// Each active bill, "my card payments", "my credit cards", or an amount.
    private func payingChoices() -> [BlankValue] {
        var out: [BlankValue] = k.activeOut.sorted { $0.merchant < $1.merchant }.map { .paying([$0.merchant], cardPaymentsOnly: false) }
        if !k.cards.isEmpty {
            out.append(.paying([Self.allCards], cardPaymentsOnly: true))
            out.append(.paying([Self.allCards], cardPaymentsOnly: false))
        }
        return out + Self.amounts.map { .amount($0) }
    }

    static let allCards = "my credit cards"

    // MARK: Windows

    /// Today through the month's last day: the days `upcoming(days:)` looks at, as it counts today the first.
    func restOfMonth() -> Int { today.monthKey.lastDay.days(since: today) + 1 }

    /// A week, two weeks, 30 days, and the rest of the month.
    private func windowChoices() -> [Int] {
        var out = [7, 14, 30]
        let rest = restOfMonth()
        if rest >= 1, !out.contains(rest) { out.append(rest) }
        return out
    }
}

/// The "Other amount" box: only whole or cent amounts from $1 to $1,000,000.
public enum BlankOptions {
    /// Cents for what was typed ("120", "$1,250.50"), or nil when it isn't a real amount. The view keeps the
    /// previous amount on nil.
    public static func amount(from typed: String) -> Cents? {
        var t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("$") { t.removeFirst() }
        t = t.replacingOccurrences(of: ",", with: "")
        guard t.range(of: #"^\d{1,7}(\.\d{1,2})?$"#, options: .regularExpression) != nil,
              let dollars = Decimal(string: t, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        let cents = NSDecimalNumber(decimal: dollars * 100).int64Value
        return (100...100_000_000).contains(cents) ? cents : nil
    }
}
