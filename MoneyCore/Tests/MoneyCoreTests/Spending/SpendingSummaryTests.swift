import Testing
import Foundation
@testable import MoneyCore

@Suite struct SpendingSummaryTests {
    let jan = DayRange(DayKey(2026, 1, 1), DayKey(2026, 1, 31))

    func summary(_ txns: [Transaction], accounts: [Account] = Fx.accounts) -> SpendingSummary {
        SpendingSummary(transactions: txns, accounts: accounts, categories: Category.seed)
    }

    @Test func refundsReduceTheirCategory() {
        let s = summary([
            Fx.txn("a", DayKey(2026, 1, 5), 5_000, category: .shopping),
            Fx.txn("b", DayKey(2026, 1, 9), -2_000, category: .shopping),
            Fx.txn("c", DayKey(2026, 1, 9), 1_000, category: .dining),
        ])
        let by = s.spendingByCategory(range: jan)
        #expect(by[.shopping] == 3_000)
        #expect(by[.dining] == 1_000)
        #expect(s.totalSpending(range: jan) == 4_000)
    }

    @Test func refundCanMakeCategoryNegative() {
        let s = summary([
            Fx.txn("a", DayKey(2026, 1, 5), 1_000, category: .shopping),
            Fx.txn("b", DayKey(2026, 1, 20), -4_000, category: .shopping),
        ])
        #expect(s.spendingByCategory(range: jan)[.shopping] == -3_000)
        #expect(s.totalSpending(range: jan) == -3_000)
    }

    @Test func pendingRowsCountAndAreFlagged() {
        let s = summary([
            Fx.txn("a", DayKey(2026, 1, 5), 2_000, category: .dining),
            Fx.txn("b", DayKey(2026, 1, 6), 700, category: .dining, pending: true),
        ])
        #expect(s.totalSpending(range: jan) == 2_700)
        let flow = s.cashFlow(range: jan)
        #expect(flow.pendingSpending == 700)
        #expect(s.rows.filter(\.isPending).count == 1)
    }

    @Test func transfersAndCardPaymentsAreNeitherIncomeNorSpending() {
        let s = summary([
            Fx.txn("o", DayKey(2026, 1, 3), 100_000, account: "chk", category: .transfer, pair: "p1"),
            Fx.txn("i", DayKey(2026, 1, 3), -100_000, account: "sav", category: .transfer, pair: "p1"),
            Fx.txn("cp", DayKey(2026, 1, 4), 30_000, account: "chk", category: .cardPayment),
            Fx.txn("cpi", DayKey(2026, 1, 4), -30_000, account: "card", category: .cardPayment),
            Fx.txn("x", DayKey(2026, 1, 5), 1_500, account: "card", category: .dining),
        ])
        let f = s.cashFlow(range: jan)
        #expect(f.spending == 1_500)
        #expect(f.income == 0 && f.movedOut == 0 && f.movedIn == 0)
        #expect(s.rows.first { $0.txn.id == "o" }?.flow == .internalTransfer)
        #expect(s.rows.first { $0.txn.id == "cp" }?.flow == .cardPayment)
    }

    @Test func unpairedTransfersShowAsMovedOutAndIn() {
        let s = summary([
            Fx.txn("o", DayKey(2026, 1, 3), 40_000, category: .transfer),
            Fx.txn("i", DayKey(2026, 1, 8), -25_000, category: .transfer),
        ])
        let f = s.cashFlow(range: jan)
        #expect(f.movedOut == 40_000)
        #expect(f.movedIn == 25_000)
        #expect(f.net == 0)
    }

    @Test func transferTouchingExcludedAccountIsMoved() {
        var sav = Fx.savings
        sav.includeInNetWorth = false
        let s = summary([
            Fx.txn("o", DayKey(2026, 1, 3), 40_000, account: "chk", category: .transfer, pair: "p"),
            Fx.txn("i", DayKey(2026, 1, 3), -40_000, account: "sav", category: .transfer, pair: "p"),
        ], accounts: [Fx.checking, sav, Fx.card])
        let f = s.cashFlow(range: jan)
        #expect(f.movedOut == 40_000)       // the checking leg
        #expect(f.movedIn == 0)             // the excluded account's own leg is ignored
        #expect(s.rows.first { $0.txn.id == "i" }?.flow == .excluded)
        #expect(s.rows.first { $0.txn.id == "o" }?.flow == .movedOut)
    }

    @Test func spendingOnExcludedOrHiddenAccountsIsIgnored() {
        var hidden = Fx.card
        hidden.isHidden = true
        let s = summary([Fx.txn("a", DayKey(2026, 1, 3), 9_000, account: "card", category: .dining)],
                        accounts: [Fx.checking, hidden])
        #expect(s.totalSpending(range: jan) == 0)
        #expect(s.rows[0].flow == .excluded)
    }

    @Test func incomeLinesBySource() {
        let s = summary([
            Fx.txn("a", DayKey(2026, 1, 15), -300_000, category: .salary),
            Fx.txn("b", DayKey(2026, 1, 31), -300_000, category: .salary),
            Fx.txn("c", DayKey(2026, 1, 20), -50_000, category: .contractor),
            Fx.txn("d", DayKey(2026, 1, 31), -120, category: .interest),
            Fx.txn("e", DayKey(2026, 2, 1), -999, category: .interest),
        ])
        let lines = s.income(range: jan)
        #expect(lines.map(\.categoryID) == [.salary, .contractor, .interest])
        #expect(lines[0].cents == 600_000 && lines[0].count == 2)
        #expect(s.cashFlow(range: jan).income == 650_120)
    }

    @Test func monthBoundariesAreInclusive() {
        let s = summary([
            Fx.txn("a", DayKey(2025, 12, 31), 100, category: .dining),
            Fx.txn("b", DayKey(2026, 1, 1), 200, category: .dining),
            Fx.txn("c", DayKey(2026, 1, 31), 400, category: .dining),
            Fx.txn("d", DayKey(2026, 2, 1), 800, category: .dining),
        ])
        #expect(s.totalSpending(range: jan) == 600)
        let totals = s.monthlyTotals(months: [MonthKey(year: 2025, month: 12), MonthKey(year: 2026, month: 1), MonthKey(year: 2026, month: 2)])
        #expect(totals[MonthKey(year: 2025, month: 12)]?.spending == 100)
        #expect(totals[MonthKey(year: 2026, month: 2)]?.spending == 800)
    }

    @Test func dailyAndCumulative() {
        let s = summary([
            Fx.txn("a", DayKey(2026, 1, 2), 500, category: .dining),
            Fx.txn("b", DayKey(2026, 1, 2), 250, category: .dining),
            Fx.txn("c", DayKey(2026, 1, 4), 1_000, category: .shopping),
        ])
        let daily = s.dailySpending(range: DayRange(DayKey(2026, 1, 1), DayKey(2026, 1, 5)))
        #expect(daily.count == 5)
        #expect(daily[DayKey(2026, 1, 2)] == 750)
        #expect(daily[DayKey(2026, 1, 3)] == 0)
        #expect(s.cumulativeSpending(month: MonthKey(year: 2026, month: 1), throughDay: 5) == [0, 750, 750, 1_750, 1_750])
        #expect(s.cumulativeSpending(month: MonthKey(year: 2026, month: 1), throughDay: 0).isEmpty)
    }

    @Test func cumulativeClampsToLeapMonthLength() {
        let s = summary([Fx.txn("a", DayKey(2024, 2, 29), 100, category: .dining)])
        let leap = s.cumulativeSpending(month: MonthKey(year: 2024, month: 2), throughDay: 31)
        #expect(leap.count == 29 && leap.last == 100)
        let normal = s.cumulativeSpending(month: MonthKey(year: 2026, month: 2), throughDay: 31)
        #expect(normal.count == 28)
    }

    @Test func topMerchantsGroupByNormalizedName() {
        let s = summary([
            Fx.txn("a", DayKey(2026, 1, 2), 500, name: "STARBUCKS #1 CHICAGO IL", category: .dining),
            Fx.txn("b", DayKey(2026, 1, 3), 700, name: "Starbucks #22", merchant: "Starbucks", category: .dining),
            Fx.txn("c", DayKey(2026, 1, 4), 1_000, name: "Corner Deli", category: .dining),
            Fx.txn("d", DayKey(2026, 1, 5), 900, name: "Refunded Shop", category: .shopping),
            Fx.txn("e", DayKey(2026, 1, 6), -900, name: "Refunded Shop", category: .shopping),
        ])
        let top = s.topMerchants(range: jan, limit: 5)
        #expect(top.map(\.normalized) == ["starbucks", "corner deli"])
        #expect(top[0].cents == 1_200 && top[0].count == 2)
        #expect(s.topMerchants(range: jan, limit: 1).count == 1)
        #expect(s.topMerchants(range: jan, limit: 0).isEmpty)
    }

    @Test func baselineAverageOverFullMonths() {
        let s = summary([
            Fx.txn("a", DayKey(2025, 10, 10), 30_000, category: .groceries),
            Fx.txn("b", DayKey(2025, 11, 10), 60_000, category: .groceries),
            Fx.txn("c", DayKey(2025, 12, 10), 30_000, category: .groceries),
            Fx.txn("d", DayKey(2026, 1, 10), 999_999, category: .groceries),   // the month itself is excluded
        ])
        let m = MonthKey(year: 2026, month: 1)
        #expect(s.baselineAverage(before: m, months: 12)[.groceries] == 40_000)   // 3 months of history
        #expect(s.baselineAverage(before: m, months: 2)[.groceries] == 45_000)    // Nov + Dec
        #expect(s.baselineAverage(before: MonthKey(year: 2025, month: 10), months: 12).isEmpty)
    }

    @Test func budgetOnlyFiltersWork() {
        let s = summary([
            Fx.txn("a", DayKey(2026, 1, 2), 500, category: .dining),
            Fx.txn("b", DayKey(2026, 1, 2), 9_000, category: .work),
        ])
        #expect(s.totalSpending(range: jan) == 9_500)
        #expect(s.totalSpending(range: jan, budgetOnly: true) == 500)
    }

    @Test func categoryTotalEqualsSumOfRowsShown() {
        var txns: [Transaction] = []
        for i in 1...28 {
            txns.append(Fx.txn("g\(i)", DayKey(2026, 1, i), Cents(i * 137), category: i % 3 == 0 ? .dining : .groceries,
                               pending: i % 7 == 0))
            if i % 5 == 0 { txns.append(Fx.txn("r\(i)", DayKey(2026, 1, i), -Cents(i * 11), category: .groceries)) }
        }
        let s = summary(txns)
        let by = s.spendingByCategory(range: jan)
        for (cat, total) in by {
            #expect(s.spendingRows(category: cat, range: jan).reduce(0) { $0 + $1.amountCents } == total)
        }
        #expect(by.values.reduce(0, +) == s.totalSpending(range: jan))
        #expect(s.dailySpending(range: jan).values.reduce(0, +) == s.totalSpending(range: jan))
    }

    @Test func ledgerConvenienceInit() {
        let ledger = Ledger(accounts: Fx.accounts, transactions: [Fx.txn("a", DayKey(2026, 1, 2), 500, category: .dining)])
        #expect(SpendingSummary(ledger: ledger).totalSpending(range: jan) == 500)
    }

    @Test func uncategorizedAndUnknownCategoriesCountAsSpending() {
        let s = summary([
            Fx.txn("a", DayKey(2026, 1, 2), 500),
            Fx.txn("b", DayKey(2026, 1, 2), 300, category: CategoryID("custom")),
        ])
        let by = s.spendingByCategory(range: jan)
        #expect(by[.uncategorized] == 500 && by[CategoryID("custom")] == 300)
    }
}
