import Foundation

/// One thing due soon: a recurring bill, a card payment, or expected income.
public struct UpcomingItem: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case bill, cardPayment, income }
    public var id: String
    public var day: DayKey
    public var title: String
    public var cents: Cents
    public var kind: Kind
    public var categoryID: CategoryID?
}

/// Precomputed views of a `Ledger` for the UI. Build once per ledger change (off the main actor), then read freely.
public struct Insights: Sendable {
    public let ledger: Ledger
    public let today: DayKey
    public let summary: SpendingSummary
    public let payroll: PayrollProjector
    /// Active outflow streams: Plaid's when present, otherwise the local detector's.
    public let bills: [RecurringStream]
    /// Recurring deposits other than paychecks and transfers between the user's own accounts.
    public let incomeStreams: [RecurringStream]
    public let netWorthDays: [NetWorthDay]
    /// Today's money in transit between counted accounts (see `TransferTransit`); included in `netWorthCents`.
    public let inTransitCents: Cents
    /// Why net worth before a day is drawn dashed, if any bank or card account limits it.
    public let historyGap: NetWorthHistoryGap?

    public init(ledger: Ledger, netWorthDays: [NetWorthDay], today: DayKey) {
        self.ledger = ledger
        self.today = today
        self.netWorthDays = netWorthDays.sorted { $0.day < $1.day }
        let pairs = Dictionary(ledger.transactions.compactMap { t in t.transferPairID.map { (t.id, $0) } },
                               uniquingKeysWith: { a, _ in a })
        let overrides = Dictionary(ledger.accounts.map { ($0.id, $0.currentIncludesPending) }, uniquingKeysWith: { a, _ in a })
        inTransitCents = TransferTransit.adjustments(accounts: ledger.accounts, transactions: ledger.transactions,
                                                     categories: ledger.categories, pairs: pairs, today: today,
                                                     pendingOverrides: overrides, readings: ledger.snapshots)[today] ?? 0
        historyGap = NetWorthSeries.historyGap(accounts: ledger.accounts, transactions: ledger.transactions, today: today)
        summary = SpendingSummary(ledger: ledger)
        let salary = ledger.transactions.filter { $0.categoryID == .salary && !$0.pending }
        payroll = PayrollProjector(transactions: salary)
        let plaid = ledger.recurring.filter { $0.source == .plaid }
        let source = plaid.isEmpty ? ledger.recurring : plaid
        let resolved = BillResolver.resolve(source.filter(\.isActive), transactions: ledger.transactions,
                                            categories: ledger.categories, today: today,
                                            hasPayroll: payroll.schedule != nil)
        bills = resolved.bills
        incomeStreams = resolved.income
    }

    public var currentMonth: MonthKey { today.monthKey }
    public var monthToDate: DayRange { DayRange(currentMonth.firstDay, today) }

    // MARK: Accounts and net worth

    public var netWorthCents: Cents {
        let accounts = ledger.accounts.filter(\.includeInNetWorth).reduce(Cents(0)) { $0 + $1.netWorthCents }
        let manual = ledger.manualAssets.filter(\.includeInNetWorth).reduce(Cents(0)) { $0 + $1.valueCents }
        return accounts + manual + inTransitCents
    }

    /// Signed totals by account group for counted accounts, plus manual assets as "Cash".
    public func netWorthBreakdown() -> (checking: Cents, savings: Cents, cash: Cents, investments: Cents, owed: Cents) {
        var checking: Cents = 0, savings: Cents = 0, investments: Cents = 0, owed: Cents = 0
        for a in ledger.accounts where a.includeInNetWorth {
            let c = a.currentCents ?? 0
            switch a.kind {
            case .depository: if a.subtype == "savings" || a.subtype == "money market" || a.subtype == "cd" { savings += c } else { checking += c }
            case .credit, .loan: owed += c
            case .investment: investments += c
            case .other: checking += c
            }
        }
        let cash = ledger.manualAssets.filter(\.includeInNetWorth).reduce(Cents(0)) { $0 + $1.valueCents }
        return (checking, savings, cash, investments, owed)
    }

    public func netWorthPoints(range: NetWorthRange) -> [NetWorthDay] {
        NetWorthSeries.downsample(netWorthDays, range: range, today: today)
    }

    // MARK: Recurring and upcoming

    /// The charges behind a bill (or deposits behind income), newest first.
    public func charges(of s: RecurringStream) -> [Transaction] {
        let ids = Set(s.transactionIDs)
        return ledger.transactions.filter { ids.contains($0.id) }.sorted { ($0.day, $0.id) > ($1.day, $1.id) }
    }

    public func billStatus(month: MonthKey) -> [StreamMonthStatus] {
        RecurringSchedule.monthStatus(bills, month: month, transactions: ledger.transactions, today: today)
    }

    /// Bills not yet paid this month, by category.
    public func upcomingRecurringByCategory(month: MonthKey) -> [CategoryID: Cents] {
        var out: [CategoryID: Cents] = [:]
        for s in billStatus(month: month) where s.paid == nil && s.expectedDay >= today {
            out[s.stream.categoryID ?? .other, default: 0] += s.stream.typicalCents
        }
        return out
    }

    public func recurringMonthlyByCategory() -> [CategoryID: Cents] {
        var out: [CategoryID: Cents] = [:]
        for s in bills {
            let monthly: Cents
            switch s.cadence {
            case .weekly: monthly = s.typicalCents * 52 / 12
            case .biweekly: monthly = s.typicalCents * 26 / 12
            case .semimonthly: monthly = s.typicalCents * 2
            case .quarterly: monthly = s.typicalCents / 3
            case .yearly: monthly = s.typicalCents / 12
            case .monthly, .unknown: monthly = s.typicalCents
            }
            out[s.categoryID ?? .other, default: 0] += monthly
        }
        return out
    }

    /// Bills, card payments due and expected income over the next `days` days (today included).
    public func upcoming(days: Int) -> [UpcomingItem] {
        let end = today.adding(days: days - 1)
        var items: [UpcomingItem] = []
        for month in Set([currentMonth, end.monthKey]) {
            for s in billStatus(month: month) where s.paid == nil && s.expectedDay >= today && s.expectedDay <= end {
                items.append(UpcomingItem(id: "bill:\(s.stream.id):\(s.expectedDay.raw)", day: s.expectedDay,
                                          title: s.stream.merchant, cents: s.stream.typicalCents, kind: .bill,
                                          categoryID: s.stream.categoryID))
            }
            for d in payroll.expected(month: month, today: today) where d.day >= today && d.day <= end {
                items.append(UpcomingItem(id: "pay:\(d.day.raw)", day: d.day, title: "Paycheck", cents: d.cents, kind: .income))
            }
        }
        for l in ledger.liabilities {
            guard let due = l.dueDay, due >= today, due <= end, let amt = l.statementCents, amt > 0 else { continue }
            let name = ledger.account(l.accountID)?.name ?? "Card"
            items.append(UpcomingItem(id: "card:\(l.accountID)", day: due, title: "\(name) payment", cents: amt, kind: .cardPayment))
        }
        return items.sorted { ($0.day, $0.title) < ($1.day, $1.title) }
    }

    // MARK: Budget

    /// Twelve full months before `month`, spending only, counted in budget.
    public func baseline(before month: MonthKey) -> [CategoryID: Cents] {
        summary.baselineAverage(before: month, months: 12, budgetOnly: true)
    }

    public func budgetInputs(month: MonthKey) -> BudgetInputs {
        let range = DayRange(month.firstDay, min(month.lastDay, max(today, month.firstDay)))
        let spent = month > currentMonth ? [:] : summary.spendingByCategory(range: range, budgetOnly: true)
        let takeHome = payroll.schedule.map { s -> Cents in
            switch s.cadence {
            case .semimonthly: s.typicalCents * 2
            case .biweekly: s.typicalCents * 26 / 12
            case .weekly: s.typicalCents * 52 / 12
            default: s.typicalCents
            }
        } ?? 0
        let side = sideIncomeAverage(months: 6)
        return BudgetInputs(month: month, today: today, categories: ledger.categories, baseline: baseline(before: month),
                            spentThisMonth: spent, recurringMonthly: recurringMonthlyByCategory(),
                            upcomingRecurring: month == currentMonth ? upcomingRecurringByCategory(month: month) : [:],
                            takeHomeCents: takeHome, sideIncomeCents: side)
    }

    /// Average monthly contractor/side income over the last `months` full months.
    public func sideIncomeAverage(months: Int) -> Cents {
        let start = currentMonth.adding(months: -months).firstDay
        let end = currentMonth.previous.lastDay
        let total = summary.income(range: DayRange(start, end))
            .filter { $0.categoryID == .contractor }
            .reduce(Cents(0)) { $0 + $1.cents }
        return total / Cents(max(months, 1))
    }

    /// The saved plan for the month, or a default drafted by the builder (trim 15%, saving the gap to take-home).
    public func plan(for month: MonthKey) -> BudgetPlan {
        if let saved = ledger.budgets.first(where: { $0.month == month }) { return saved }
        let inputs = budgetInputs(month: month)
        let built = BudgetEngine.build(inputs, options: BuilderOptions(incomeCents: inputs.takeHomeCents, trimPercent: 0.15,
                                                                      protected: [.fitness, .software]))
        return BudgetPlan(month: month, lines: built.lines, createdBy: .builder)
    }

    public func budget(month: MonthKey) -> BudgetMonth {
        BudgetEngine.evaluate(budgetInputs(month: month), plan: plan(for: month).lines)
    }

    // MARK: Lookups

    public func category(_ id: CategoryID?) -> Category {
        ledger.category(id) ?? ledger.category(.uncategorized) ?? Category.seed[14]
    }

    public func accountName(_ id: String) -> String { ledger.account(id)?.displayName ?? "Account" }
}
