import Foundation

/// One income source line.
public struct IncomeLine: Sendable, Hashable {
    public var categoryID: CategoryID
    public var cents: Cents
    public var count: Int
}

/// Cash-flow totals for a range. All values are positive cents.
public struct CashFlow: Sendable, Hashable {
    public var income: Cents
    public var spending: Cents
    public var movedOut: Cents
    public var movedIn: Cents
    /// Of `spending`, the part still pending.
    public var pendingSpending: Cents
    /// `income - spending`. Moved in/out are shown separately and never netted in.
    public var net: Cents { income - spending }
}

/// A merchant's spending in a range.
public struct MerchantTotal: Sendable, Hashable {
    public var merchant: String          // display name
    public var normalized: String
    public var cents: Cents
    public var count: Int
}

/// Income and spending for one month.
public struct MonthTotals: Sendable, Hashable {
    public var income: Cents
    public var spending: Cents
}

/// Spending views over a set of transactions (spec 7.2). Pure and value-typed.
public struct SpendingSummary: Sendable {
    public let rows: [ClassifiedTransaction]
    private let categories: [CategoryID: Category]

    /// Builds a summary from plain arrays.
    public init(transactions: [Transaction], accounts: [Account], categories: [Category]) {
        let classifier = SpendingClassifier(transactions: transactions, accounts: accounts, categories: categories)
        self.rows = transactions.map(classifier.classified)
        self.categories = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Builds a summary from a loaded ledger.
    public init(ledger: Ledger) {
        self.init(transactions: ledger.transactions, accounts: ledger.accounts, categories: ledger.categories)
    }

    private func rows(_ flow: FlowClass, in range: DayRange) -> [ClassifiedTransaction] {
        rows.filter { $0.flow == flow && range.contains($0.txn.day) }
    }

    private func counts(_ id: CategoryID, budgetOnly: Bool) -> Bool {
        !budgetOnly || (categories[id]?.countsInBudget ?? true)
    }

    /// Spending per category, net of refunds. Categories can go negative when refunds exceed purchases.
    public func spendingByCategory(range: DayRange, budgetOnly: Bool = false) -> [CategoryID: Cents] {
        var out: [CategoryID: Cents] = [:]
        for r in rows(.spending, in: range) where counts(r.categoryID, budgetOnly: budgetOnly) {
            out[r.categoryID, default: 0] += r.txn.amountCents
        }
        return out
    }

    /// Total spending in the range.
    public func totalSpending(range: DayRange, budgetOnly: Bool = false) -> Cents {
        spendingByCategory(range: range, budgetOnly: budgetOnly).values.reduce(0, +)
    }

    /// The rows behind a category's total. Their amounts sum to `spendingByCategory[category]`.
    public func spendingRows(category: CategoryID, range: DayRange) -> [Transaction] {
        rows(.spending, in: range).filter { $0.categoryID == category }.map(\.txn)
            .sorted { ($0.day, $0.id) > ($1.day, $1.id) }
    }

    /// Income by category, largest first.
    public func income(range: DayRange) -> [IncomeLine] {
        var sums: [CategoryID: (Cents, Int)] = [:]
        for r in rows(.income, in: range) {
            let cur = sums[r.categoryID] ?? (0, 0)
            sums[r.categoryID] = (cur.0 - r.txn.amountCents, cur.1 + 1)
        }
        return sums.map { IncomeLine(categoryID: $0.key, cents: $0.value.0, count: $0.value.1) }
            .sorted { ($1.cents, $0.categoryID) < ($0.cents, $1.categoryID) }
    }

    /// Income, spending, moved out and moved in for the range.
    public func cashFlow(range: DayRange) -> CashFlow {
        var f = CashFlow(income: 0, spending: 0, movedOut: 0, movedIn: 0, pendingSpending: 0)
        for r in rows where range.contains(r.txn.day) {
            let a = r.txn.amountCents
            switch r.flow {
            case .spending:
                f.spending += a
                if r.isPending { f.pendingSpending += a }
            case .income: f.income -= a
            case .movedOut: f.movedOut += a
            case .movedIn: f.movedIn -= a
            case .internalTransfer, .cardPayment, .excluded: break
            }
        }
        return f
    }

    /// Spending per day, zero-filled across the range.
    public func dailySpending(range: DayRange) -> [DayKey: Cents] {
        var out = Dictionary(uniqueKeysWithValues: range.days.map { ($0, Cents(0)) })
        for r in rows(.spending, in: range) { out[r.txn.day, default: 0] += r.txn.amountCents }
        return out
    }

    /// Running spending total for days 1...`throughDay` of the month (index 0 = day 1).
    public func cumulativeSpending(month: MonthKey, throughDay: Int) -> [Cents] {
        let last = max(0, min(throughDay, month.daysInMonth))
        guard last > 0 else { return [] }
        let daily = dailySpending(range: DayRange(month.firstDay, DayKey(month.year, month.month, last)))
        var total: Cents = 0
        return (1...last).map { d in
            total += daily[DayKey(month.year, month.month, d)] ?? 0
            return total
        }
    }

    /// Top merchants by net spending (merchants with zero or negative net are dropped).
    public func topMerchants(range: DayRange, limit: Int) -> [MerchantTotal] {
        struct Group {
            var cents: Cents = 0
            var count = 0
            var names: [String: Int] = [:]

            mutating func add(_ t: Transaction) {
                cents += t.amountCents
                count += 1
                names[t.displayMerchant, default: 0] += 1
            }
        }
        var groups: [String: Group] = [:]
        for r in rows(.spending, in: range) {
            let key = MerchantNormalizer.normalize(r.txn)
            groups[key, default: Group()].add(r.txn)
        }
        return groups.compactMap { key, g -> MerchantTotal? in
            guard g.cents > 0 else { return nil }
            let name = g.names.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.first?.key ?? key
            return MerchantTotal(merchant: name, normalized: key, cents: g.cents, count: g.count)
        }
        .sorted { ($1.cents, $0.normalized) < ($0.cents, $1.normalized) }
        .prefix(max(0, limit)).map { $0 }
    }

    /// Income and spending per month.
    public func monthlyTotals(months: [MonthKey]) -> [MonthKey: MonthTotals] {
        // One pass over the rows, adding each to its month.
        var out: [MonthKey: MonthTotals] = [:]
        for m in months { out[m] = MonthTotals(income: 0, spending: 0) }
        for r in rows where r.flow == .spending || r.flow == .income {
            let m = r.txn.day.monthKey
            guard out[m] != nil else { continue }
            if r.flow == .spending { out[m]?.spending += r.txn.amountCents } else { out[m]?.income -= r.txn.amountCents }
        }
        return out
    }

    /// Average monthly spending per category over up to `months` full months before `month`.
    /// Only months from the first month with data are averaged, so a new user is not diluted by empty months.
    public func baselineAverage(before month: MonthKey, months: Int = 12, budgetOnly: Bool = false) -> [CategoryID: Cents] {
        guard months > 0 else { return [:] }
        let windowStart = month.adding(months: -months)
        let window = DayRange(windowStart.firstDay, month.previous.lastDay)
        let inWindow = rows(.spending, in: window)
        guard let first = inWindow.map(\.txn.day).min() else { return [:] }
        let firstMonth = first.monthKey
        let span = (month.year * 12 + month.month) - (firstMonth.year * 12 + firstMonth.month)
        let divisor = Int64(max(1, min(months, span)))
        var sums: [CategoryID: Cents] = [:]
        for r in inWindow where counts(r.categoryID, budgetOnly: budgetOnly) {
            sums[r.categoryID, default: 0] += r.txn.amountCents
        }
        return sums.mapValues { total in
            let q = total / divisor, rem = total % divisor
            return q + (abs(rem) * 2 >= divisor ? (total < 0 ? -1 : 1) : 0)   // round half away from zero
        }
    }
}
