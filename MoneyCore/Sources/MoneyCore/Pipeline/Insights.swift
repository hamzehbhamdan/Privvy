import Foundation

/// One thing due soon: a recurring bill, a card payment, or expected income.
public struct UpcomingItem: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable {
        case bill, cardPayment, income

        /// The words Home and `finances` tables show.
        public var label: String {
            switch self {
            case .bill: "Bill"
            case .cardPayment: "Card payment"
            case .income: "Expected income"
            }
        }
    }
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
    /// Why net worth before a day is drawn dashed, if any bank or card account limits it.
    public let historyGap: NetWorthHistoryGap?

    public init(ledger: Ledger, netWorthDays: [NetWorthDay], today: DayKey) {
        self.ledger = ledger
        self.today = today
        self.netWorthDays = netWorthDays.sorted { $0.day < $1.day }
        historyGap = NetWorthSeries.historyGap(accounts: ledger.accounts, transactions: ledger.transactions, today: today)
        summary = SpendingSummary(ledger: ledger)
        // Pending paychecks are passed too: the projector counts them as received but doesn't use them to find the cadence.
        let salary = ledger.transactions.filter { $0.categoryID == .salary }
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
        return accounts + manual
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

    /// Bills not yet paid this month, by category. A bill due earlier this month that hasn't posted still counts
    /// as owed, unless it is so late (more than half a billing period) that it looks missed or canceled.
    public func upcomingRecurringByCategory(month: MonthKey) -> [CategoryID: Cents] {
        var out: [CategoryID: Cents] = [:]
        for s in billStatus(month: month) where s.paid == nil && !isMissed(s) {
            out[s.stream.categoryID ?? .other, default: 0] += s.stream.typicalCents
        }
        return out
    }

    /// Bills actually paid in `month`, by category: the matched charge's amount, or the usual amount if none.
    public func paidRecurringByCategory(month: MonthKey) -> [CategoryID: Cents] {
        var out: [CategoryID: Cents] = [:]
        for s in billStatus(month: month) {
            guard let charge = s.paid, month.contains(charge.day) else { continue }
            out[s.stream.categoryID ?? .other, default: 0] += charge.amountCents > 0 ? charge.amountCents : s.stream.typicalCents
        }
        return out
    }

    /// Unpaid and late by more than half its billing period: more likely missed or moved than still coming.
    private func isMissed(_ s: StreamMonthStatus) -> Bool {
        s.state == .overdue && today.days(since: s.expectedDay) > s.stream.cadence.approxDays / 2
    }

    public func recurringMonthlyByCategory() -> [CategoryID: Cents] {
        var out: [CategoryID: Cents] = [:]
        for s in bills { out[s.categoryID ?? .other, default: 0] += s.cadence.monthlyCents(s.typicalCents) }
        return out
    }

    /// Bills, card payments due and expected income over the next `days` days (today included).
    public func upcoming(days: Int) -> [UpcomingItem] {
        let end = today.adding(days: days - 1)
        var items: [UpcomingItem] = []
        var month = currentMonth
        while month <= end.monthKey {
            defer { month = month.next }
            for s in billStatus(month: month) where s.paid == nil && s.expectedDay >= today && s.expectedDay <= end {
                items.append(UpcomingItem(id: "bill:\(s.stream.id):\(s.expectedDay.raw)", day: s.expectedDay,
                                          title: s.stream.merchant, cents: s.stream.typicalCents, kind: .bill,
                                          categoryID: s.stream.categoryID))
            }
            for d in payroll.expected(month: month, today: today) where d.day >= today && d.day <= end {
                items.append(UpcomingItem(id: "pay:\(d.day.raw)", day: d.day, title: "Paycheck", cents: d.cents, kind: .income))
            }
        }
        for l in ledger.liabilities where !l.statementPaid {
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
        let takeHome = payroll.schedule.map { $0.cadence.monthlyCents($0.typicalCents) } ?? 0
        let side = sideIncomeAverage(months: 6)
        return BudgetInputs(month: month, today: today, categories: ledger.categories, baseline: baseline(before: month),
                            spentThisMonth: spent, recurringMonthly: recurringMonthlyByCategory(),
                            upcomingRecurring: month == currentMonth ? upcomingRecurringByCategory(month: month) : [:],
                            takeHomeCents: takeHome, sideIncomeCents: side,
                            paidRecurring: month == currentMonth ? paidRecurringByCategory(month: month) : nil)
    }

    /// Average monthly contractor/side income over the last `months` full months. Months before the first
    /// contractor deposit aren't counted, so a new side gig isn't diluted by empty months.
    public func sideIncomeAverage(months: Int) -> Cents {
        let start = currentMonth.adding(months: -months).firstDay
        let end = currentMonth.previous.lastDay
        guard start <= end else { return 0 }
        let window = DayRange(start, end)
        let rows = summary.rows.filter { $0.flow == .income && $0.categoryID == .contractor && window.contains($0.txn.day) }
        guard let first = rows.map(\.txn.day).min() else { return 0 }
        let total = rows.reduce(Cents(0)) { $0 - $1.txn.amountCents }
        let span = (currentMonth.year * 12 + currentMonth.month) - (first.monthKey.year * 12 + first.monthKey.month)
        return total / Cents(max(1, min(months, span)))
    }

    /// The saved plan for the month, or a default drafted by the builder (trim 15%, saving the gap to take-home).
    public func plan(for month: MonthKey) -> BudgetPlan {
        if let saved = ledger.budgets.first(where: { $0.month == month }) { return saved }
        return plan(for: month, inputs: budgetInputs(month: month))
    }

    /// Same as `plan(for:)` when the caller already has the month's inputs.
    public func plan(for month: MonthKey, inputs: BudgetInputs) -> BudgetPlan {
        if let saved = ledger.budgets.first(where: { $0.month == month }) { return saved }
        let built = BudgetEngine.build(inputs, options: BuilderOptions(incomeCents: inputs.takeHomeCents, trimPercent: 0.15,
                                                                      protected: [.fitness, .software]))
        return BudgetPlan(month: month, lines: built.lines, createdBy: .builder)
    }

    public func budget(month: MonthKey) -> BudgetMonth {
        let inputs = budgetInputs(month: month)
        return BudgetEngine.evaluate(inputs, plan: plan(for: month, inputs: inputs).lines)
    }

    // MARK: Lookups

    private static let fallbackCategory = Category.seed.first { $0.id == .uncategorized } ?? Category.seed[0]

    public func category(_ id: CategoryID?) -> Category {
        ledger.category(id) ?? ledger.category(.uncategorized) ?? Self.fallbackCategory
    }

    public func accountName(_ id: String) -> String { ledger.account(id)?.displayName ?? "Account" }
}
