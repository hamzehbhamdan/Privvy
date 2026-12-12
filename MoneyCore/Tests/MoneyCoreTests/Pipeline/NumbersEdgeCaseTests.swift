import Foundation
import Testing
@testable import MoneyCore

/// Edge cases across the numbers: the upcoming window, paid card statements, budget pace for overdue bills, side
/// income, pending paychecks, future search periods, normalizer memo, widget ids.
@Suite struct NumbersEdgeCaseTests {
    func insights(_ ledger: Ledger, today: DayKey) -> Insights {
        Insights(ledger: ledger, netWorthDays: [], today: today)
    }

    func monthlyBill(_ id: String, merchant: String, day: Int, cents: Cents, last: DayKey, next: DayKey,
                     category: CategoryID = .software) -> (RecurringStream, [Transaction]) {
        let charges = [last.monthKey.previous, last.monthKey].map {
            Fx.txn("\(id)-\($0.string)", DayKey($0.year, $0.month, day), cents, name: merchant, merchant: merchant, category: category)
        }
        let stream = RecurringStream(id: id, merchant: merchant, cadence: .monthly, typicalCents: cents, lastDay: last,
                                     nextDay: next, categoryID: category, source: .plaid,
                                     transactionIDs: charges.map(\.id), firstDay: charges[0].day, daysOfMonth: [day])
        return (stream, charges)
    }

    // MARK: Upcoming

    @Test func upcomingWindowCoversAMiddleMonth() {
        // Jan 31 + 30 days reaches Mar 2: February's bill sits in the month between the two ends.
        let today = DayKey(2027, 1, 31)
        let (stream, charges) = monthlyBill("s1", merchant: "Gym", day: 14, cents: 4_000,
                                            last: DayKey(2027, 1, 14), next: DayKey(2027, 2, 14))
        let ledger = Ledger(accounts: [Fx.checking], transactions: charges, recurring: [stream])
        let items = insights(ledger, today: today).upcoming(days: 31)
        #expect(items.contains { $0.kind == .bill && $0.day == DayKey(2027, 2, 14) })
    }

    @Test func paidCardStatementIsNotUpcoming() {
        let today = DayKey(2026, 12, 4)
        let due = DayKey(2026, 12, 20)
        func ledger(lastPayment: DayKey?, paid: Cents?) -> Ledger {
            Ledger(accounts: [Fx.card], liabilities: [
                Liability(accountID: "card", statementCents: 50_000, statementDay: DayKey(2026, 11, 25), dueDay: due,
                          lastPaymentCents: paid, lastPaymentDay: lastPayment),
            ])
        }
        let unpaid = insights(ledger(lastPayment: DayKey(2026, 11, 10), paid: 50_000), today: today).upcoming(days: 30)
        #expect(unpaid.contains { $0.kind == .cardPayment })
        let paid = insights(ledger(lastPayment: DayKey(2026, 12, 1), paid: 50_000), today: today).upcoming(days: 30)
        #expect(!paid.contains { $0.kind == .cardPayment })
        // A payment after the statement that doesn't cover it is not enough.
        let partial = insights(ledger(lastPayment: DayKey(2026, 12, 1), paid: 2_000), today: today).upcoming(days: 30)
        #expect(partial.contains { $0.kind == .cardPayment })
    }

    @Test func statementPaidIsConservative() {
        #expect(!Liability(accountID: "a").statementPaid)
        #expect(!Liability(accountID: "a", statementDay: DayKey(2026, 11, 25)).statementPaid)
        #expect(Liability(accountID: "a", statementDay: DayKey(2026, 11, 25), lastPaymentDay: DayKey(2026, 11, 25)).statementPaid)
        #expect(!Liability(accountID: "a", statementDay: DayKey(2026, 11, 25), lastPaymentDay: DayKey(2026, 11, 24)).statementPaid)
    }

    // MARK: Budget pace

    @Test func overdueUnpaidBillStillCountsAsDue() {
        // Rent-like bill due on the 3rd, nothing posted by the 5th.
        let today = DayKey(2026, 12, 5)
        let (stream, charges) = monthlyBill("s1", merchant: "Cloud Co", day: 3, cents: 2_000,
                                            last: DayKey(2026, 11, 3), next: DayKey(2026, 12, 3))
        let ins = insights(Ledger(accounts: [Fx.checking], transactions: charges, recurring: [stream]), today: today)
        #expect(ins.upcomingRecurringByCategory(month: ins.currentMonth)[.software] == 2_000)
        // Once it posts, it's paid, not upcoming.
        let posted = charges + [Fx.txn("dec", DayKey(2026, 12, 4), 2_000, name: "Cloud Co", merchant: "Cloud Co", category: .software)]
        let after = insights(Ledger(accounts: [Fx.checking], transactions: posted, recurring: [stream]), today: today)
        #expect(after.upcomingRecurringByCategory(month: after.currentMonth)[.software] == nil)
        #expect(after.paidRecurringByCategory(month: after.currentMonth)[.software] == 2_000)
    }

    @Test func yearlyBillNotDueThisMonthIsNotCountedAsPaid() {
        let month = MonthKey(year: 2026, month: 12)
        let base = BudgetInputs(month: month, today: DayKey(2026, 12, 4),
                                baseline: [.software: 20_000], spentThisMonth: [.software: 1_000],
                                recurringMonthly: [.software: 10_000])
        var old = base
        old.paidRecurring = nil
        var fixed = base
        fixed.paidRecurring = [:]   // nothing recurring was paid this month
        let oldLine = BudgetEngine.evaluate(old, plan: [.software: 50_000]).lines.first { $0.category == .software }
        let newLine = BudgetEngine.evaluate(fixed, plan: [.software: 50_000]).lines.first { $0.category == .software }
        // The old formula treated the whole $100 monthly share as paid, hiding the $10 of ordinary spending.
        #expect((newLine?.projectedCents ?? 0) > (oldLine?.projectedCents ?? 0))
    }

    // MARK: Income

    @Test func sideIncomeAverageSkipsMonthsBeforeTheFirstDeposit() {
        let today = DayKey(2026, 12, 7)
        let deposits = [DayKey(2026, 10, 10), DayKey(2026, 11, 10)].map {
            Fx.txn("c\($0.raw)", $0, -100_000, name: "Client Co", category: .contractor)
        }
        let ins = insights(Ledger(accounts: [Fx.checking], transactions: deposits), today: today)
        // Two months of $1,000, not a sixth of $2,000.
        #expect(ins.sideIncomeAverage(months: 6) == 100_000)
        #expect(insights(Ledger(accounts: [Fx.checking]), today: today).sideIncomeAverage(months: 6) == 0)
    }

    @Test func pendingPaycheckIsNotAlsoExpected() {
        func pay(_ day: DayKey, pending: Bool = false) -> Transaction {
            Fx.txn("p\(day.raw)", day, -250_000, name: "ACME PAYROLL", category: .salary, pending: pending)
        }
        let history = [DayKey(2026, 7, 15), DayKey(2026, 7, 31), DayKey(2026, 8, 14), DayKey(2026, 8, 31),
                       DayKey(2026, 9, 15), DayKey(2026, 9, 30)].map { pay($0) }
        let today = DayKey(2026, 10, 15)
        let without = insights(Ledger(accounts: [Fx.checking], transactions: history), today: today).upcoming(days: 3)
        #expect(without.contains { $0.kind == .income && $0.day == today })
        let withPending = insights(Ledger(accounts: [Fx.checking], transactions: history + [pay(today, pending: true)]),
                                   today: today).upcoming(days: 3)
        #expect(!withPending.contains { $0.kind == .income && $0.day == today })
    }

    /// A row whose stored category disagrees with its hand-set one (until the recompute after Undo first sync) counts
    /// under the hand-set one in totals and pay projections, as the list shows it.
    @Test func aHandSetCategoryCountsBeforeTheRecompute() {
        let today = DayKey(2026, 10, 15)
        var t = Fx.txn("t1", DayKey(2026, 10, 2), 1_200, name: "Corner Store", category: .dining)
        t.userCategoryID = .groceries
        #expect(t.effectiveCategoryID == .groceries && SpendingClassifier.effectiveCategory(t) == .groceries)
        let ins = insights(Ledger(accounts: [Fx.checking], transactions: [t]), today: today)
        #expect(ins.summary.rows.map(\.categoryID) == [.groceries])

        let pay = [DayKey(2026, 7, 15), DayKey(2026, 7, 31), DayKey(2026, 8, 14), DayKey(2026, 8, 31),
                   DayKey(2026, 9, 15), DayKey(2026, 9, 30)].map { day -> Transaction in
            var p = Fx.txn("p\(day.raw)", day, -250_000, name: "ACME PAYROLL", category: .otherIncome)
            p.userCategoryID = .salary
            return p
        }
        let paid = insights(Ledger(accounts: [Fx.checking], transactions: pay), today: today).upcoming(days: 3)
        #expect(paid.contains { $0.kind == .income && $0.day == today })
    }

    // MARK: Small helpers

    @Test func cadenceMonthlyCents() {
        #expect(Cadence.weekly.monthlyCents(1_200) == 5_200)
        #expect(Cadence.biweekly.monthlyCents(1_200) == 2_600)
        #expect(Cadence.semimonthly.monthlyCents(1_200) == 2_400)
        #expect(Cadence.quarterly.monthlyCents(1_200) == 400)
        #expect(Cadence.yearly.monthlyCents(1_200) == 100)
        #expect(Cadence.monthly.monthlyCents(1_200) == 1_200)
    }

    @Test func plaidTransferCheckIgnoresCase() {
        #expect(TransferMatcher.isPlaidTransfer(Fx.txn("a", DayKey(2026, 12, 1), 100, primary: "transfer_out")))
        #expect(TransferMatcher.isPlaidTransfer(Fx.txn("b", DayKey(2026, 12, 1), 100, primary: "TRANSFER_OUT")))
        #expect(!TransferMatcher.isPlaidTransfer(Fx.txn("c", DayKey(2026, 12, 1), 100, primary: "FOOD_AND_DRINK")))
    }

    @Test func monthlyTotalsMatchCashFlowPerMonth() {
        let rows = [Fx.txn("a", DayKey(2026, 11, 3), 5_000, category: .dining),
                    Fx.txn("b", DayKey(2026, 12, 2), 2_500, category: .dining),
                    Fx.txn("c", DayKey(2026, 12, 9), -300_000, category: .salary),
                    Fx.txn("d", DayKey(2026, 10, 9), 900, category: .dining)]
        let s = SpendingSummary(transactions: rows, accounts: [Fx.checking], categories: Category.seed)
        let months = [MonthKey(year: 2026, month: 11), MonthKey(year: 2026, month: 12)]
        let totals = s.monthlyTotals(months: months)
        for m in months {
            let flow = s.cashFlow(range: DayRange(m.firstDay, m.lastDay))
            #expect(totals[m] == MonthTotals(income: flow.income, spending: flow.spending))
        }
        #expect(totals[months[1]]?.income == 300_000)
        #expect(totals[MonthKey(year: 2026, month: 10)] == nil)
    }

    // MARK: Normalizer memo

    @Test func normalizeIsStableAcrossMemoHitsAndTheLimit() {
        let cases: [(String, String)] = [
            ("SQ *Blue Bottle #123 Chicago IL", "blue bottle"),
            ("AMZN Mktp US*1A2B3C", "amazon"),
            ("Made in", "made in"),
            ("", ""),
        ]
        for _ in 0..<3 {
            for (raw, expected) in cases { #expect(MerchantNormalizer.normalize(raw) == expected, "\(raw)") }
        }
        for i in 0..<20_500 { _ = MerchantNormalizer.normalize("Shop \(i) Chicago IL") }
        for (raw, expected) in cases { #expect(MerchantNormalizer.normalize(raw) == expected, "\(raw)") }
    }

    // MARK: Search periods

    @Test func futureMonthOrYearMatchesNothing() {
        let today = DayKey(2026, 12, 7)
        #expect(QueryPeriod.month(MonthKey(year: 2027, month: 1)).range(today: today) == nil)
        #expect(QueryPeriod.year(2027).range(today: today) == nil)
        #expect(QueryPeriod.year(2026).range(today: today) == DayRange(DayKey(2026, 1, 1), today))
        let t = Fx.txn("a", today, 1_000, category: .dining)
        let row = ClassifiedTransaction(txn: t, flow: .spending, categoryID: .dining)
        for period in [QueryPeriod.month(MonthKey(year: 2027, month: 1)), .year(2027)] {
            #expect(!TransactionQuery(period: period).matches(row, today: today, categoryName: { _ in "" }))
        }
        #expect(TransactionQuery(period: .thisMonth).matches(row, today: today, categoryName: { _ in "" }))
    }

    // MARK: Widget ids

    @Test func widgetSnapshotCarriesNoStreamOrAccountIds() throws {
        let today = DayKey(2026, 12, 4)
        let (stream, charges) = monthlyBill("plaid-stream-XYZ", merchant: "Gym", day: 8, cents: 4_000,
                                            last: DayKey(2026, 11, 8), next: DayKey(2026, 12, 8))
        let ledger = Ledger(items: [Item(id: "item1", institutionName: "Bank")], accounts: [Fx.checking, Fx.card],
                            transactions: charges, recurring: [stream],
                            liabilities: [Liability(accountID: "card", statementCents: 50_000,
                                                    statementDay: DayKey(2026, 11, 25), dueDay: DayKey(2026, 12, 9))])
        let snapshot = WidgetSnapshot.make(insights: insights(ledger, today: today), isDemo: false, now: Date())
        #expect(snapshot.upcoming.count >= 2)
        for (offset, item) in snapshot.upcoming.enumerated() {
            #expect(item.id == "\(item.kind)-\(item.day)-\(offset)")
            #expect(!item.id.contains("plaid-stream-XYZ") && !item.id.contains("card:"))
        }
    }
}
