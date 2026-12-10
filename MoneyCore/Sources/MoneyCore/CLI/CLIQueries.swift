// The finances CLI's read-only answers. Every number comes from the same calculators the app's screens use
// (`Insights`, `SpendingSummary`, `NetWorthParts`, `NetWorthSeries`, `TransactionSearch`, `InvestmentReturns`), so the
// CLI and the app can't disagree. Nothing here adds up money a second way.
import Foundation

/// What a query reads: the app's precomputed numbers plus the few facts that live outside them.
public struct CLIContext: Sendable {
    public var insights: Insights
    public var today: DayKey
    public var demo: Bool
    public var lastSyncWithIPhone: Date?

    public init(insights: Insights, today: DayKey, demo: Bool, lastSyncWithIPhone: Date?) {
        self.insights = insights
        self.today = today
        self.demo = demo
        self.lastSyncWithIPhone = lastSyncWithIPhone
    }
}

public enum CLIQueryError: Error, Equatable, Sendable {
    case badMonth(String)
    case badDate(String)
    case badRange(String)
    case unknownCategory(String)
    case unknownAccount(String)
}

public enum CLIQueries {
    /// The most transactions one answer carries (`tx --all`).
    public static let maxTransactions = 10_000
    static let defaultTransactions = 50

    // MARK: Summary

    public static func summary(_ c: CLIContext) -> CLISummary {
        let ins = c.insights
        let plan = ins.budget(month: ins.currentMonth).summary
        let hasPlan = plan.planTotalCents != 0
        return CLISummary(
            demo: c.demo, asOf: c.today.iso, netWorthCents: ins.netWorthCents,
            monthSpentCents: ins.summary.totalSpending(range: ins.monthToDate),
            budgetPlanCents: hasPlan ? plan.planTotalCents : nil,
            budgetLeftCents: hasPlan ? plan.freeToSpendCents : nil,
            budgetStatus: hasPlan ? plan.status.rawValue : nil,
            upcoming: ins.upcoming(days: 7).map {
                CLIUpcoming(day: $0.day.iso, title: $0.title, amountCents: $0.cents, kind: $0.kind.rawValue)
            },
            lastSyncWithIPhone: iso(c.lastSyncWithIPhone))
    }

    // MARK: Accounts

    public static func accounts(_ c: CLIContext, includeHidden: Bool) -> CLIAccounts {
        let ins = c.insights
        let institutions = Dictionary(ins.ledger.items.map { ($0.id, $0.institutionName) }, uniquingKeysWith: { a, _ in a })
        let parts = NetWorthParts.build(ins)
        let shown = ins.ledger.accounts.filter { includeHidden || !$0.isHidden }.map { a in
            CLIAccount(id: a.id, name: a.name, institution: institutions[a.itemID] ?? "", kind: a.kind.rawValue,
                       subtype: a.subtype, mask: a.mask, balanceCents: a.currentCents, availableCents: a.availableCents,
                       limitCents: a.limitCents, currency: a.currency, includeInNetWorth: a.includeInNetWorth,
                       hidden: a.isHidden, balanceAsOf: iso(a.balanceAsOf))
        }
        return CLIAccounts(demo: c.demo, accounts: shown, assetsCents: parts.assetsCents, debtsCents: parts.debtsCents,
                           netWorthCents: parts.totalCents)
    }

    // MARK: Transactions

    public static func transactions(_ c: CLIContext, args: CLIArgs) throws(CLIQueryError) -> CLITransactions {
        let ins = c.insights
        let window = try period(args, today: c.today)

        var query = TransactionQuery(minCents: args.minCents, maxCents: args.maxCents, period: window?.period)
        query.text = args.search ?? ""
        if let name = args.category { query.categoryIDs = try categoryIDs(matching: name, in: ins) }
        if let name = args.account { query.accountIDs = try accountIDs(matching: name, in: ins) }

        var rows = ins.countedRows
        if let merchant = args.merchant?.trimmingCharacters(in: .whitespaces), !merchant.isEmpty {
            rows = rows.filter {
                $0.txn.displayMerchant.localizedCaseInsensitiveContains(merchant)
                    || $0.txn.name.localizedCaseInsensitiveContains(merchant)
            }
        }
        let hits = TransactionSearch.run(query, rows: rows, today: c.today, categoryName: { ins.category($0).name })

        let cap = args.all == true ? maxTransactions : min(max(args.limit ?? defaultTransactions, 1), maxTransactions)
        let returned = Array(hits.rows.prefix(cap))
        // The totals are for the rows handed back (the same calculator, over exactly those rows).
        let totals = TransactionSearch.run(TransactionQuery(), rows: returned, today: c.today,
                                           categoryName: { ins.category($0).name })
        let accountNames = Dictionary(ins.ledger.accounts.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let out = returned.map { r in
            CLITransaction(id: r.txn.id, day: r.txn.day.iso, account: accountNames[r.txn.accountID] ?? "Account",
                           accountID: r.txn.accountID, merchant: r.txn.displayMerchant, name: r.txn.name,
                           amountCents: r.txn.amountCents, category: ins.category(r.categoryID).name,
                           categoryID: r.categoryID.rawValue, pending: r.txn.pending, note: r.txn.note)
        }
        let from = window?.range.start ?? hits.rows.last?.txn.day ?? c.today
        return CLITransactions(demo: c.demo, from: from.iso, to: (window?.range.end ?? c.today).iso, count: out.count,
                               truncated: hits.rows.count > returned.count, spendingCents: totals.spendingCents,
                               incomeCents: totals.incomeCents, transactions: out)
    }

    // MARK: Spending

    public static func spending(_ c: CLIContext, args: CLIArgs) throws(CLIQueryError) -> CLISpending {
        let ins = c.insights
        let month = try monthKey(args.month, default: ins.currentMonth)
        let range = DayRange(month.firstDay, month.lastDay)
        let before = DayRange(month.previous.firstDay, month.previous.lastDay)
        let by = args.by ?? "category"
        var rows: [CLISpendingRow] = []
        switch by {
        case "category":
            let now = ins.summary.spendingByCategory(range: range)
            let prev = ins.summary.spendingByCategory(range: before)
            rows = Set(now.keys).union(prev.keys).map { id in
                CLISpendingRow(key: id.rawValue, name: ins.category(id).name, cents: now[id] ?? 0,
                               previousCents: prev[id] ?? 0, changeCents: (now[id] ?? 0) - (prev[id] ?? 0))
            }
        case "merchant":
            let now = ins.summary.topMerchants(range: range, limit: Int.max)
            let prev = ins.summary.topMerchants(range: before, limit: Int.max)
            let nowBy = Dictionary(now.map { ($0.normalized, $0) }, uniquingKeysWith: { a, _ in a })
            let prevBy = Dictionary(prev.map { ($0.normalized, $0) }, uniquingKeysWith: { a, _ in a })
            rows = Set(nowBy.keys).union(prevBy.keys).map { key in
                let cents = nowBy[key]?.cents ?? 0, previous = prevBy[key]?.cents ?? 0
                return CLISpendingRow(key: key, name: (nowBy[key] ?? prevBy[key])?.merchant ?? key, cents: cents,
                                      previousCents: previous, changeCents: cents - previous)
            }
        default:
            throw .badRange(by)
        }
        rows.sort { ($1.cents, $0.name, $0.key) < ($0.cents, $1.name, $1.key) }
        return CLISpending(demo: c.demo, month: month.string, by: by, totalCents: ins.summary.totalSpending(range: range),
                           previousTotalCents: ins.summary.totalSpending(range: before), rows: rows)
    }

    // MARK: Budget

    public static func budget(_ c: CLIContext, args: CLIArgs) throws(CLIQueryError) -> CLIBudget {
        let ins = c.insights
        let month = try monthKey(args.month, default: ins.currentMonth)
        let m = ins.budget(month: month)
        let lines = m.lines.map { l in
            CLIBudgetLine(category: ins.category(l.category).name, targetCents: l.targetCents, spentCents: l.spentCents,
                          leftCents: l.targetCents - l.spentCents, projectedCents: l.projectedCents,
                          status: l.status.rawValue, roomPerDayCents: l.roomPerDayCents)
        }
        let s = m.summary
        return CLIBudget(demo: c.demo, month: month.string, planCents: s.planTotalCents, spentCents: s.spentCents,
                         billsDueCents: s.billsDueCents, freeToSpendCents: s.freeToSpendCents,
                         safePerDayCents: s.safePerDayCents, status: s.status.rawValue, daysLeft: s.daysLeft, lines: lines)
    }

    // MARK: Bills

    public static func bills(_ c: CLIContext) -> CLIBills {
        let ins = c.insights
        let sorted = ins.bills.sorted {
            ($0.nextDay?.raw ?? Int.max, $0.merchant, $0.id) < ($1.nextDay?.raw ?? Int.max, $1.merchant, $1.id)
        }
        return CLIBills(demo: c.demo, bills: sorted.map { s in
            CLIBill(merchant: s.merchant, category: ins.category(s.categoryID ?? .other).name, cadence: s.cadence.rawValue,
                    typicalCents: s.typicalCents, nextDay: s.nextDay?.iso, subscription: s.isSubscription,
                    amountVaries: s.amountVaries)
        })
    }

    // MARK: Net worth

    public static func netWorth(_ c: CLIContext, args: CLIArgs) throws(CLIQueryError) -> CLINetWorth {
        let ins = c.insights
        let name = args.history ?? "1y"
        let range = try netWorthRange(name)
        let parts = ins.netWorthBreakdown()
        var change: CLINetWorthChange?
        // One day of history says nothing about change.
        if let ch = NetWorthSeries.change(ins.netWorthDays, over: range, today: c.today), ch.startDay != ch.endDay {
            change = CLINetWorthChange(range: name, startDay: ch.startDay.iso, startCents: ch.startCents,
                                       endCents: ch.endCents, deltaCents: ch.deltaCents)
        }
        let history = args.history == nil ? nil
            : ins.netWorthPoints(range: range).map { CLIDayValue(day: $0.day.iso, cents: $0.totalCents) }
        return CLINetWorth(demo: c.demo, netWorthCents: ins.netWorthCents, checkingCents: parts.checking,
                           savingsCents: parts.savings, cashCents: parts.cash, investmentsCents: parts.investments,
                           owedCents: parts.owed, change: change, history: history)
    }

    // MARK: Cash flow

    public static func cashFlow(_ c: CLIContext, args: CLIArgs) throws(CLIQueryError) -> CLICashFlow {
        let ins = c.insights
        let back = args.months ?? 6
        guard back >= 1, back <= 240 else { throw .badRange("months") }
        let current = ins.currentMonth
        let months = (0...back).map { current.adding(months: $0 - back) }
        return CLICashFlow(demo: c.demo, months: months.map { m in
            let f = ins.summary.cashFlow(range: DayRange(m.firstDay, m.lastDay))
            return CLIMonthFlow(month: m.string, incomeCents: f.income, spendingCents: f.spending, netCents: f.net)
        })
    }

    // MARK: Investments

    public static func investments(_ c: CLIContext, args: CLIArgs) throws(CLIQueryError) -> CLIInvestments {
        let ins = c.insights
        let ledger = ins.ledger
        let name = args.history ?? "1y"
        let range = try netWorthRange(name)
        let securities = Dictionary(ledger.securities.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        // The Investments screen: holdings of its visible investment accounts, the total of those that count.
        let shown = ledger.accounts.filter { $0.kind == .investment && !$0.isHidden }
        let counted = ledger.accounts.filter { $0.kind == .investment && $0.includeInNetWorth }
        func holdings(_ a: Account) -> [Holding] { ledger.holdings.filter { $0.accountID == a.id } }
        let total = counted.reduce(Cents(0)) { sum, a in
            sum + (a.currentCents ?? holdings(a).reduce(0) { $0 + $1.valueCents })
        }
        var rows: [CLIHolding] = []
        for a in shown {
            for h in holdings(a) {
                let sec = securities[h.securityID]
                rows.append(CLIHolding(account: a.name, ticker: sec?.ticker, name: sec?.name ?? sec?.ticker ?? "Unknown",
                                       quantity: "\(h.quantity)", priceCents: cents(of: h.price), valueCents: h.valueCents,
                                       costBasisCents: h.costBasisCents, gainCents: h.costBasisCents.map { h.valueCents - $0 }))
            }
        }
        rows.sort { ($1.valueCents, $0.name, $0.account) < ($0.valueCents, $1.name, $1.account) }

        // Time-weighted growth over the range, as the Value over time card draws it.
        let start = range.startDay(today: c.today)
        let growth = ins.netWorthDays.filter { d in
            d.investmentsCents != nil && d.day <= c.today && (start.map { d.day >= $0 } ?? true)
        }.map(\.investmentsGrowth)
        var percent: Double?
        if growth.compactMap({ $0 }).count >= 2, let last = InvestmentReturns.returns(growth).last(where: { $0 != nil }) ?? nil {
            percent = last * 100
        }
        return CLIInvestments(demo: c.demo, totalCents: total, holdings: rows, returnPercent: percent,
                              returnRange: percent == nil ? nil : name)
    }

    // MARK: Arguments

    static func monthKey(_ s: String?, default fallback: MonthKey) throws(CLIQueryError) -> MonthKey {
        guard let s else { return fallback }
        // Strictly yyyy-MM: "26-1" must not pass as year 26.
        guard let m = MonthKey(string: s), m.string == s, (1...12).contains(m.month) else { throw .badMonth(s) }
        return m
    }

    static func day(_ s: String) throws(CLIQueryError) -> DayKey {
        guard let d = DayKey(iso: s) else { throw .badDate(s) }
        return d
    }

    /// `--month`, or `--from`/`--to` (either alone is open on the other side). Nil when none was given.
    static func period(_ args: CLIArgs, today: DayKey) throws(CLIQueryError) -> (period: QueryPeriod, range: DayRange)? {
        if let month = args.month {
            guard args.from == nil, args.to == nil else { throw .badRange("month with from/to") }
            let m = try monthKey(month, default: today.monthKey)
            return (.month(m), DayRange(m.firstDay, m.lastDay))
        }
        guard args.from != nil || args.to != nil else { return nil }
        let from = try args.from.map(day) ?? DayKey(1970, 1, 1)
        let to = try args.to.map(day) ?? today
        guard from <= to else { throw .badRange("\(from.iso) to \(to.iso)") }
        let range = DayRange(from, to)
        return (.between(range), range)
    }

    static func netWorthRange(_ s: String) throws(CLIQueryError) -> NetWorthRange {
        switch s {
        case "1m": .oneMonth
        case "3m": .threeMonths
        case "6m": .sixMonths
        case "1y": .oneYear
        case "all": .all
        default: throw .badRange(s)
        }
    }

    static func categoryIDs(matching name: String, in ins: Insights) throws(CLIQueryError) -> [CategoryID] {
        let hits = ins.ledger.categories.filter {
            $0.name.caseInsensitiveCompare(name) == .orderedSame || $0.id.rawValue.caseInsensitiveCompare(name) == .orderedSame
        }
        guard !hits.isEmpty else { throw .unknownCategory(name) }
        return hits.map(\.id)
    }

    static func accountIDs(matching name: String, in ins: Insights) throws(CLIQueryError) -> [String] {
        let hits = ins.ledger.accounts.filter { a in
            [a.name, a.displayName, a.id, a.mask ?? ""].contains { !$0.isEmpty && $0.caseInsensitiveCompare(name) == .orderedSame }
        }
        guard !hits.isEmpty else { throw .unknownAccount(name) }
        return hits.map(\.id)
    }

    // MARK: Formatting

    static func iso(_ date: Date?) -> String? {
        date.map { ISO8601DateFormatter().string(from: $0) }
    }

    /// A per-unit price (dollars, as a Decimal) in whole cents, rounded to the nearest.
    static func cents(of price: Decimal) -> Int64 {
        var x = price * 100, rounded = Decimal()
        NSDecimalRound(&rounded, &x, 0, .plain)
        return NSDecimalNumber(decimal: rounded).int64Value
    }
}
