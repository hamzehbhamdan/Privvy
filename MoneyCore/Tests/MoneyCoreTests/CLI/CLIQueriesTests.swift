// The CLI's answers are the app's own numbers: each query reads the same calculators the screens do.
import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI queries")
struct CLIQueriesTests {
    static let today = NWFixture.today   // 2026-12-06

    static func ctx(_ ins: Insights, demo: Bool = false, sync: Date? = nil) -> CLIContext {
        CLIContext(insights: ins, today: ins.today, demo: demo, lastSyncWithIPhone: sync)
    }

    static func txn(_ id: String, _ day: DayKey, _ cents: Cents, account: String = "chk", name: String? = nil,
                    merchant: String? = nil, category: CategoryID? = nil, note: String? = nil) -> Transaction {
        var t = Fx.txn(id, day, cents, account: account, name: name ?? merchant ?? "Test Merchant",
                       merchant: merchant, category: category)
        t.note = note
        return t
    }

    /// Checking, savings, a card and a brokerage count. A hidden account (still in net worth) and a switched-off one
    /// (out of net worth) stay out of every list and every spending total, as on the screens.
    static let accounts: [Account] = [
        Account(id: "chk", itemID: "i1", name: "Checking", mask: "1234", kind: .depository, currentCents: 500_000),
        Account(id: "sav", itemID: "i1", name: "Savings", mask: "5678", kind: .depository, subtype: "savings",
                currentCents: 1_000_000, availableCents: 990_000),
        Account(id: "card", itemID: "i1", name: "Rewards Card", mask: "9012", kind: .credit, currentCents: 20_000,
                limitCents: 1_000_000),
        Account(id: "inv", itemID: "i2", name: "Brokerage", mask: "3456", kind: .investment, currentCents: 3_000_000),
        Account(id: "hid", itemID: "i1", name: "Old Account", kind: .depository, currentCents: 77_700, isHidden: true),
        Account(id: "off", itemID: "i1", name: "Not Counted", kind: .depository, currentCents: 11_100,
                includeInNetWorth: false),
    ]

    static let items = [Item(id: "i1", institutionName: "Harbor Bank"), Item(id: "i2", institutionName: "Summit Invest")]

    static let transactions: [Transaction] = [
        txn("inc-dec", DayKey(2026, 12, 1), -300_000, name: "Acme Payroll", merchant: "Acme Payroll", category: .salary),
        txn("d1", DayKey(2026, 12, 2), 4_000, merchant: "Whole Foods", category: .groceries),
        txn("d2", DayKey(2026, 12, 3), 2_500, account: "card", merchant: "Blue Bottle", category: .dining),
        txn("d3", DayKey(2026, 12, 5), 1_500, merchant: "Trader Joe's", category: .groceries, note: "for the party"),
        txn("inc-nov", DayKey(2026, 11, 1), -300_000, name: "Acme Payroll", merchant: "Acme Payroll", category: .salary),
        txn("n1", DayKey(2026, 11, 10), 6_000, merchant: "Whole Foods", category: .groceries),
        txn("n2", DayKey(2026, 11, 15), 3_000, account: "card", merchant: "Blue Bottle", category: .dining),
        txn("n3", DayKey(2026, 11, 20), 1_000, merchant: "Landlord", category: .household),
        txn("inc-oct", DayKey(2026, 10, 1), -300_000, name: "Acme Payroll", merchant: "Acme Payroll", category: .salary),
        txn("o1", DayKey(2026, 10, 12), 2_000, merchant: "Whole Foods", category: .groceries),
        txn("s1", DayKey(2026, 9, 15), 9_900, account: "hid", merchant: "Hidden Mart", category: .groceries),
        txn("s2", DayKey(2026, 12, 4), 8_800, account: "off", merchant: "Off Mart", category: .groceries),
    ]

    static let securities = [Security(id: "vti", ticker: "VTI", name: "Total Market Fund", type: "etf"),
                             Security(id: "aapl", ticker: "AAPL", name: "Apple Inc.", type: "equity")]
    static let holdings = [
        Holding(accountID: "inv", securityID: "vti", quantity: Decimal(string: "10.5")!, price: 250, valueCents: 262_500,
                costBasisCents: 200_000),
        Holding(accountID: "inv", securityID: "aapl", quantity: 20, price: Decimal(string: "200.25")!,
                valueCents: 400_500, costBasisCents: 450_000),
    ]

    static let recurring = [
        RecurringStream(id: "r1", accountID: "chk", merchant: "Streamly", cadence: .monthly, typicalCents: 1_599,
                        lastDay: DayKey(2026, 11, 9), nextDay: DayKey(2026, 12, 9), categoryID: .entertainment,
                        isSubscription: true, source: .plaid),
        RecurringStream(id: "r2", accountID: "chk", merchant: "Landlord", cadence: .monthly, typicalCents: 100_000,
                        lastDay: DayKey(2026, 11, 20), nextDay: DayKey(2026, 12, 20), categoryID: .household,
                        source: .plaid),
    ]

    static func netWorthDays() -> [NetWorthDay] {
        func day(_ d: DayKey, _ total: Cents, _ inv: Cents, _ growth: Double) -> NetWorthDay {
            NetWorthDay(day: d, totalCents: total, cashCents: total - inv, investmentsCents: inv,
                        investmentsSource: .reading, investmentsGrowth: growth)
        }
        return [day(DayKey(2025, 12, 6), 4_000_000, 2_500_000, 1.0), day(DayKey(2026, 6, 30), 4_200_000, 2_700_000, 1.02),
                day(DayKey(2026, 11, 20), 4_400_000, 2_950_000, 1.04), day(DayKey(2026, 12, 6), 4_557_700, 3_000_000, 1.05)]
    }

    static func insights(transactions: [Transaction] = transactions, accounts: [Account] = accounts,
                         budgets: [BudgetPlan]? = nil) -> Insights {
        let plan = BudgetPlan(month: MonthKey(year: 2026, month: 12), lines: [.groceries: 50_000, .dining: 20_000],
                              createdBy: .user)
        let ledger = Ledger(items: items, accounts: accounts, transactions: transactions, recurring: recurring,
                            securities: securities, holdings: holdings, budgets: budgets ?? [plan])
        return Insights(ledger: ledger, netWorthDays: netWorthDays(), today: today)
    }

    // MARK: summary

    @Test func summaryMatchesInsights() throws {
        let ins = Self.insights()
        let sync = Date(timeIntervalSince1970: 1_796_000_000)
        let s = CLIQueries.summary(Self.ctx(ins, demo: true, sync: sync))
        #expect(s.netWorthCents == ins.netWorthCents)
        #expect(s.netWorthCents == 4_557_700)   // 500,000 + 77,700 + 1,000,000 - 20,000 + 3,000,000
        #expect(s.monthSpentCents == ins.summary.totalSpending(range: ins.monthToDate))
        #expect(s.monthSpentCents == 8_000)     // 4,000 + 2,500 + 1,500; the switched-off account's 8,800 is ignored
        #expect(s.asOf == "2026-12-06")
        let b = ins.budget(month: ins.currentMonth).summary
        #expect(s.budgetPlanCents == 70_000)
        #expect(s.budgetPlanCents == b.planTotalCents)
        #expect(s.freeToSpendCents == b.freeToSpendCents)
        #expect(s.budgetStatus == b.status.rawValue)
        #expect(s.upcoming == ins.upcoming(days: 7).map {
            CLIUpcoming(day: $0.day.iso, title: $0.title, amountCents: $0.cents, kind: $0.kind.rawValue)
        })
        #expect(s.upcoming.contains { $0.title == "Streamly" && $0.day == "2026-12-09" && $0.amountCents == 1_599 })
        #expect(!s.upcoming.contains { $0.title == "Landlord" })   // due on the 20th, past the 7 days
        #expect(s.demo)
        #expect(s.lastSyncWithIPhone == ISO8601DateFormatter().string(from: sync))
    }

    @Test func summaryWithoutPlanLeavesBudgetEmpty() {
        let ins = Self.insights(budgets: [])
        let plan = ins.budget(month: ins.currentMonth).summary.planTotalCents
        let s = CLIQueries.summary(Self.ctx(ins))
        if plan == 0 {
            #expect(s.budgetPlanCents == nil && s.freeToSpendCents == nil && s.budgetStatus == nil)
        } else {
            #expect(s.budgetPlanCents == plan)   // the builder drafted one from history
        }
        #expect(s.lastSyncWithIPhone == nil)
        #expect(!s.demo)
    }

    // MARK: accounts

    @Test func accountsMaskedAndTotalsMatchNetWorthParts() {
        let ins = Self.insights()
        let a = CLIQueries.accounts(Self.ctx(ins), includeHidden: false)
        let parts = NetWorthParts.build(ins)
        #expect(a.assetsCents == parts.assetsCents)
        #expect(a.debtsCents == parts.debtsCents)
        #expect(a.netWorthCents == parts.totalCents)
        #expect(a.netWorthCents == ins.netWorthCents)
        #expect(a.debtsCents == 20_000)
        let chk = a.accounts.first { $0.id == "chk" }
        #expect(chk?.mask == "1234")
        #expect(chk?.institution == "Harbor Bank")
        #expect(chk?.kind == "depository")
        #expect(chk?.balanceCents == 500_000)
        #expect(chk?.includeInNetWorth == true && chk?.hidden == false)
        let sav = a.accounts.first { $0.id == "sav" }
        #expect(sav?.subtype == "savings" && sav?.availableCents == 990_000)
        let card = a.accounts.first { $0.id == "card" }
        #expect(card?.limitCents == 1_000_000 && card?.kind == "credit")
        #expect(a.accounts.first { $0.id == "inv" }?.institution == "Summit Invest")
        #expect(a.accounts.first { $0.id == "off" }?.includeInNetWorth == false)
        // The mask is the last 4 digits and nothing longer.
        for acc in a.accounts { #expect((acc.mask ?? "").count <= 4) }
    }

    @Test func hiddenAccountsExcludedUnlessAsked() {
        let ins = Self.insights()
        let without = CLIQueries.accounts(Self.ctx(ins), includeHidden: false)
        let with = CLIQueries.accounts(Self.ctx(ins), includeHidden: true)
        #expect(!without.accounts.contains { $0.id == "hid" })
        #expect(with.accounts.contains { $0.id == "hid" && $0.hidden })
        #expect(with.accounts.count == without.accounts.count + 1)
        #expect(with.netWorthCents == without.netWorthCents)   // the totals are net worth's, hidden or not
    }

    // MARK: transactions

    @Test func txDefaultsTo50NewestFirst() throws {
        var rows: [Transaction] = []
        for i in 0..<60 { rows.append(Self.txn(String(format: "t%02d", i), DayKey(2026, 11, 1).adding(days: i % 30), 100 + Int64(i))) }
        let ins = Self.insights(transactions: rows)
        let t = try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs())
        #expect(t.count == 50 && t.transactions.count == 50)
        #expect(t.truncated)
        let order = t.transactions.map { "\($0.day) \($0.id)" }
        #expect(order == order.sorted(by: >))
        #expect(t.transactions.first?.day == "2026-11-30")
        #expect(t.to == "2026-12-06")
        let limited = try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs(limit: 5))
        #expect(limited.count == 5 && limited.truncated)
        #expect(limited.transactions.map(\.id) == Array(t.transactions.prefix(5)).map(\.id))
    }

    @Test func txTotalsCoverAllMatchesNotJustThePage() throws {
        var rows: [Transaction] = []
        for i in 0..<120 {
            rows.append(Self.txn(String(format: "m%03d", i), DayKey(2026, 11, 1).adding(days: i % 30), 100 + Int64(i),
                                 merchant: "Corner Cafe", category: .dining))
        }
        rows.append(Self.txn("other", DayKey(2026, 11, 5), 7_777, merchant: "Elsewhere", category: .groceries))
        let ins = Self.insights(transactions: rows)
        let t = try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs(merchant: "corner"))
        let direct = TransactionSearch.run(TransactionQuery(), rows: ins.countedRows.filter { $0.txn.name == "Corner Cafe" },
                                           today: Self.today, categoryName: { ins.category($0).name })
        #expect(t.count == 50 && t.truncated)
        #expect(t.spendingCents == direct.spendingCents)
        #expect(t.spendingCents == (0..<120).reduce(Int64(0)) { $0 + 100 + Int64($1) })   // 18,840: all 120, not the 50 shown
        #expect(t.incomeCents == 0)
    }

    @Test func txRowsAreCountedRowsOnly() throws {
        let ins = Self.insights()
        let t = try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs())
        #expect(!t.truncated)
        #expect(t.count == ins.countedRows.count)
        #expect(Set(t.transactions.map(\.id)) == Set(ins.countedRows.map(\.txn.id)))
        #expect(!t.transactions.contains { $0.accountID == "hid" || $0.accountID == "off" })
        let d3 = t.transactions.first { $0.id == "d3" }
        #expect(d3 == CLITransaction(id: "d3", day: "2026-12-05", account: "Checking", accountID: "chk",
                                     merchant: "Trader Joe's", name: "Trader Joe's", amountCents: -1_500,
                                     category: "Groceries", categoryID: "groceries", pending: false,
                                     note: "for the party"))
        #expect(t.spendingCents == 20_000 && t.incomeCents == 900_000)
    }

    /// `count` is the rows returned, `matched` every match, and the totals are the matched rows', whatever the page.
    @Test func txCountMatchedAndTotalsAgree() throws {
        var rows: [Transaction] = []
        for i in 0..<60 {
            rows.append(Self.txn(String(format: "t%02d", i), DayKey(2026, 11, 1).adding(days: i % 30), 100 + Int64(i)))
        }
        let ins = Self.insights(transactions: rows)
        let allSpending = (0..<60).reduce(Int64(0)) { $0 + 100 + Int64($1) }

        let page = try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs(limit: 10))
        #expect(page.count == 10 && page.transactions.count == 10)
        #expect(page.matched == 60)
        #expect(page.truncated)
        #expect(page.spendingCents == allSpending && page.incomeCents == 0)
        #expect(page.from == "2026-11-01" && page.to == "2026-12-06")   // the oldest match to today

        let defaults = try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs())
        #expect(defaults.count == 50 && defaults.matched == 60 && defaults.truncated)
        #expect(defaults.spendingCents == allSpending)

        let all = try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs(all: true))
        #expect(all.count == 60 && all.matched == 60 && !all.truncated)
        #expect(all.spendingCents == allSpending)

        let none = try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs(search: "nothing like this"))
        #expect(none.count == 0 && none.matched == 0 && !none.truncated)
        #expect(none.spendingCents == 0 && none.incomeCents == 0)
    }

    /// What a person reads is what the query found: rows shown, rows matched, and whose totals they are.
    @Test func txTableSaysHowManyMatchedAndHowManyAreShown() throws {
        let ins = Self.insights()
        let t = try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs(limit: 2))
        #expect(t.count == 2 && t.matched == 10)
        let out = CLIFormat.render(.transactions(t), as: .table, locale: CLIFormatTests.en, now: CLIFormatTests.now,
                                   timeZone: CLIFormatTests.tz)
        #expect(out.contains("10 matched from Oct 1 to Dec 6: spending $200.00, income $9,000.00."))
        #expect(out.contains("Showing the newest 2 of 10."))
        let all = try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs(all: true))
        let whole = CLIFormat.render(.transactions(all), as: .table, locale: CLIFormatTests.en, now: CLIFormatTests.now,
                                     timeZone: CLIFormatTests.tz)
        #expect(whole.contains("10 matched from Oct 1 to Dec 6"))
        #expect(!whole.contains("Showing"))
    }

    /// As in the app's export: money out is negative and money in positive. `--min` and `--max` compare sizes.
    @Test func txAmountIsNegativeForMoneyOutAndPositiveForMoneyIn() throws {
        let ins = Self.insights()
        let t = try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs(all: true))
        let purchase = try #require(t.transactions.first { $0.id == "d1" })     // Whole Foods, $40.00 out
        let paycheck = try #require(t.transactions.first { $0.id == "inc-dec" })   // Acme Payroll, $3,000.00 in
        #expect(purchase.amountCents == -4_000)
        #expect(paycheck.amountCents == 300_000)

        let export = try #require(DataExport(insights: ins).tables(ExportRequest()).first)
        func exported(_ day: DayKey, _ name: String) -> Cents? {
            for row in export.rows {
                guard case .day(let d) = row[0], d == day, case .text(let n) = row[2], n == name,
                      case .money(let cents) = row[5] else { continue }
                return cents
            }
            return nil
        }
        #expect(exported(DayKey(2026, 12, 2), "Whole Foods") == purchase.amountCents)
        #expect(exported(DayKey(2026, 12, 1), "Acme Payroll") == paycheck.amountCents)

        let mid = try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs(minCents: 3_000, maxCents: 6_000))
        #expect(Set(mid.transactions.map(\.id)) == ["d1", "n1", "n2"])
        #expect(mid.transactions.allSatisfy { $0.amountCents < 0 })
        let pay = try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs(minCents: 299_999))
        #expect(Set(pay.transactions.map(\.id)) == ["inc-dec", "inc-nov", "inc-oct"])
        #expect(pay.transactions.allSatisfy { $0.amountCents == 300_000 })
        #expect(try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs(maxCents: 1_000)).transactions.map(\.id) == ["n3"])
    }

    /// `--to` alone reports from the oldest match, as with no period at all, never from 1970.
    @Test func txToAloneStartsAtTheOldestMatch() throws {
        let ins = Self.insights()
        let upTo = try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs(to: "2026-11-15"))
        #expect(upTo.from == "2026-10-01" && upTo.to == "2026-11-15")
        #expect(Set(upTo.transactions.map(\.id)) == ["inc-oct", "o1", "inc-nov", "n1", "n2"])
        let before = try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs(to: "2026-01-31"))
        #expect(before.matched == 0)
        #expect(before.from == "2026-01-31" && before.to == "2026-01-31")
        let from = try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs(from: "2026-11-15"))
        #expect(from.from == "2026-11-15" && from.to == "2026-12-06")
    }

    /// Just after midnight on Dec 1, before the app recomputes, the numbers are still Nov 30's. `--month` is the month
    /// on the clock, and it covers the rows already synced into it.
    @Test func txEndsPeriodsOnTheDayItWasAskedOn() throws {
        let nov30 = Insights(ledger: Self.insights().ledger, netWorthDays: [], today: DayKey(2026, 11, 30))
        let ctx = CLIContext(insights: nov30, today: DayKey(2026, 12, 1), demo: false, lastSyncWithIPhone: nil)
        let dec = try CLIQueries.transactions(ctx, args: CLIArgs(month: "2026-12"))
        #expect(dec.transactions.map(\.id) == ["inc-dec"])
        #expect(dec.from == "2026-12-01")
    }

    @Test func txFiltersByCategoryMerchantAccountAmountSearch() throws {
        let ins = Self.insights()
        func run(_ a: CLIArgs) throws -> CLITransactions { try CLIQueries.transactions(Self.ctx(ins), args: a) }

        let groceries = try run(CLIArgs(category: "GROCERIES"))
        #expect(Set(groceries.transactions.map(\.id)) == ["d1", "d3", "n1", "o1"])
        #expect(groceries.spendingCents == 4_000 + 1_500 + 6_000 + 2_000)
        #expect(groceries.incomeCents == 0)
        let byName = try run(CLIArgs(category: "drinks & dining"))
        #expect(Set(byName.transactions.map(\.id)) == ["d2", "n2"])

        let whole = try run(CLIArgs(merchant: "whole"))
        #expect(Set(whole.transactions.map(\.id)) == ["d1", "n1", "o1"])

        #expect(Set(try run(CLIArgs(account: "1234")).transactions.map(\.accountID)) == ["chk"])
        #expect(Set(try run(CLIArgs(account: "rewards card")).transactions.map(\.id)) == ["d2", "n2"])
        #expect(Set(try run(CLIArgs(account: "Rewards Card ••9012")).transactions.map(\.id)) == ["d2", "n2"])
        #expect(Set(try run(CLIArgs(account: "card")).transactions.map(\.id)) == ["d2", "n2"])

        let big = try run(CLIArgs(minCents: 3_000, maxCents: 6_000))
        #expect(Set(big.transactions.map(\.id)) == ["d1", "n1", "n2"])

        #expect(Set(try run(CLIArgs(search: "PARTY")).transactions.map(\.id)) == ["d3"])
        let income = try run(CLIArgs(search: "payroll"))
        #expect(income.count == 3 && income.incomeCents == 900_000 && income.spendingCents == 0)

        let nov = try run(CLIArgs(month: "2026-11"))
        #expect(Set(nov.transactions.map(\.id)) == ["inc-nov", "n1", "n2", "n3"])
        #expect(nov.from == "2026-11-01" && nov.to == "2026-11-30")
        let span = try run(CLIArgs(from: "2026-11-15", to: "2026-12-02"))
        #expect(Set(span.transactions.map(\.id)) == ["n2", "n3", "d1", "inc-dec"])
        #expect(span.from == "2026-11-15" && span.to == "2026-12-02")
        let combined = try run(CLIArgs(from: "2026-11-01", category: "groceries", merchant: "whole"))
        #expect(Set(combined.transactions.map(\.id)) == ["d1", "n1"])
    }

    @Test func txAllTruncatesAt10000() throws {
        var rows: [Transaction] = []
        rows.reserveCapacity(50_000)
        for i in 0..<50_000 {
            rows.append(Transaction(id: String(format: "b%05d", i), accountID: "chk", day: DayKey(2026, 1, 1).adding(days: i % 300),
                                    amountCents: 1_000 + Int64(i % 7), name: "Bulk Merchant Number \(i % 97)"))
        }
        let ins = Self.insights(transactions: rows)
        let t = try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs(all: true))
        #expect(CLIQueries.maxTransactions == 10_000)
        #expect(t.count == 10_000 && t.transactions.count == 10_000)
        #expect(t.truncated)
        let frame = try CLICodec.frame(CLIResponse(v: CLICodec.version, op: .transactions, data: .transactions(t), error: nil))
        #expect(frame.count < CLICodec.maxResponseBytes)
        // Not everything: a limit above the cap is still capped.
        let capped = try CLIQueries.transactions(Self.ctx(ins), args: CLIArgs(limit: 20_000, all: true))
        #expect(capped.count == 10_000 && capped.truncated)
        let few = try CLIQueries.transactions(Self.ctx(Self.insights()), args: CLIArgs(all: true))
        #expect(!few.truncated)
    }

    // MARK: spending

    @Test func spendingComparesWithPreviousMonth() throws {
        let ins = Self.insights()
        let s = try CLIQueries.spending(Self.ctx(ins), args: CLIArgs(month: "2026-12"))
        #expect(s.month == "2026-12" && s.by == "category")
        #expect(s.totalCents == 8_000 && s.previousTotalCents == 10_000)
        #expect(s.totalCents == ins.summary.totalSpending(range: DayRange(DayKey(2026, 12, 1), DayKey(2026, 12, 31))))
        #expect(s.rows == [
            CLISpendingRow(key: "groceries", name: "Groceries", cents: 5_500, previousCents: 6_000, changeCents: -500),
            CLISpendingRow(key: "dining", name: "Drinks & dining", cents: 2_500, previousCents: 3_000, changeCents: -500),
            CLISpendingRow(key: "household", name: "Household", cents: 0, previousCents: 1_000, changeCents: -1_000),
        ])
        // Default is the current month.
        let current = try CLIQueries.spending(Self.ctx(ins), args: CLIArgs())
        #expect(current == s)
        let nov = try CLIQueries.spending(Self.ctx(ins), args: CLIArgs(month: "2026-11"))
        #expect(nov.totalCents == 10_000 && nov.previousTotalCents == 2_000)
    }

    @Test func spendingByMerchant() throws {
        let ins = Self.insights()
        let s = try CLIQueries.spending(Self.ctx(ins), args: CLIArgs(month: "2026-12", by: "merchant"))
        #expect(s.by == "merchant")
        let names = s.rows.map(\.name)
        #expect(names == ["Whole Foods", "Blue Bottle", "Trader Joe's", "Landlord"])
        #expect(s.rows.map(\.cents) == [4_000, 2_500, 1_500, 0])
        #expect(s.rows.map(\.previousCents) == [6_000, 3_000, 0, 1_000])
        #expect(s.rows.map(\.changeCents) == [-2_000, -500, 1_500, -1_000])
        #expect(s.totalCents == 8_000)
        #expect(throws: CLIQueryError.badRange("color")) { try CLIQueries.spending(Self.ctx(ins), args: CLIArgs(by: "color")) }
    }

    // MARK: budget

    @Test func budgetMatchesInsightsBudget() throws {
        let ins = Self.insights()
        let b = try CLIQueries.budget(Self.ctx(ins), args: CLIArgs())
        let m = ins.budget(month: ins.currentMonth)
        #expect(b.month == "2026-12")
        #expect(b.planCents == m.summary.planTotalCents && b.planCents == 70_000)
        #expect(b.spentCents == m.summary.spentCents)
        #expect(b.billsDueCents == m.summary.billsDueCents)
        #expect(b.freeToSpendCents == m.summary.freeToSpendCents)
        #expect(b.safePerDayCents == m.summary.safePerDayCents)
        #expect(b.status == m.summary.status.rawValue)
        #expect(b.daysLeft == m.summary.daysLeft)
        #expect(b.lines.count == m.lines.count)
        #expect(b.lines.contains { $0.category == "Drinks & dining" && $0.targetCents == 20_000 })
        for (line, src) in zip(b.lines, m.lines) {
            #expect(line == CLIBudgetLine(category: ins.category(src.category).name, targetCents: src.targetCents,
                                          spentCents: src.spentCents, leftCents: src.targetCents - src.spentCents,
                                          projectedCents: src.projectedCents, status: src.status.rawValue,
                                          roomPerDayCents: src.roomPerDayCents))
        }
        #expect(b.lines.first { $0.category == "Groceries" }?.targetCents == 50_000)
        let nov = try CLIQueries.budget(Self.ctx(ins), args: CLIArgs(month: "2026-11"))
        #expect(nov.month == "2026-11")
        #expect(nov.planCents == ins.budget(month: MonthKey(year: 2026, month: 11)).summary.planTotalCents)
    }

    /// Days left as the Budget screen shows them: today counts in the current month (Dec 6 of 31 → 26), so
    /// "Safe per day × days left ≈ Free to spend" holds; a past month has none left.
    @Test func budgetDaysLeftCountsTodayLikeTheBudgetScreen() throws {
        let ins = Self.insights()
        let dec = try CLIQueries.budget(Self.ctx(ins), args: CLIArgs())
        #expect(dec.daysLeft == 26)
        let free = ins.budget(month: ins.currentMonth).summary.freeToSpendCents
        if free > 0 { #expect(abs(free - dec.safePerDayCents * Int64(dec.daysLeft)) < Int64(dec.daysLeft)) }
        let nov = try CLIQueries.budget(Self.ctx(ins), args: CLIArgs(month: "2026-11"))
        #expect(nov.daysLeft == 0)
    }

    // MARK: bills

    @Test func billsListActiveWithNextDay() {
        let ins = Self.insights()
        let b = CLIQueries.bills(Self.ctx(ins))
        #expect(b.bills.count == ins.bills.count && b.bills.count == 2)
        #expect(b.bills.map(\.merchant) == ["Streamly", "Landlord"])   // soonest first
        #expect(b.bills[0] == CLIBill(merchant: "Streamly", category: "Entertainment", cadence: "monthly",
                                      typicalCents: 1_599, nextDay: "2026-12-09", subscription: true, amountVaries: false))
        #expect(b.bills[1].nextDay == "2026-12-20" && b.bills[1].subscription == false)
    }

    // MARK: net worth

    @Test func netWorthBreakdownAndChange() throws {
        let ins = Self.insights()
        let n = try CLIQueries.netWorth(Self.ctx(ins), args: CLIArgs())
        let parts = NetWorthParts.build(ins)
        #expect(n.netWorthCents == ins.netWorthCents)
        #expect(n.checkingCents == parts.cents(.cash) && n.checkingCents == 577_700)
        #expect(n.savingsCents == 1_000_000 && n.cashCents == 0 && n.investmentsCents == 3_000_000)
        #expect(n.owedCents == 20_000)
        #expect(n.change == CLINetWorthChange(range: "1y", startDay: "2025-12-06", startCents: 4_000_000,
                                              endCents: 4_557_700, deltaCents: 557_700))
        #expect(n.history == nil)
        let six = try CLIQueries.netWorth(Self.ctx(ins), args: CLIArgs(history: "6m"))
        #expect(six.change == CLINetWorthChange(range: "6m", startDay: "2026-06-30", startCents: 4_200_000,
                                                endCents: 4_557_700, deltaCents: 357_700))
        #expect(six.history == ins.netWorthPoints(range: .sixMonths).map { CLIDayValue(day: $0.day.iso, cents: $0.totalCents) })
        #expect(six.history?.map(\.day) == ["2026-06-30", "2026-12-06"])   // month-ends plus the latest day
        let all = try CLIQueries.netWorth(Self.ctx(ins), args: CLIArgs(history: "all"))
        #expect(all.change?.startDay == "2025-12-06")
        for bad in ["2y", "week", ""] {
            #expect(throws: CLIQueryError.badRange(bad)) { try CLIQueries.netWorth(Self.ctx(ins), args: CLIArgs(history: bad)) }
        }
    }

    /// The groups are Home's: a manual asset and an account of kind other are both other assets, and `cashCents`
    /// carries them.
    @Test func netWorthGroupsAreHomes() throws {
        let other = Account(id: "hsa", itemID: "i1", name: "Health Savings", kind: .other, currentCents: 45_000)
        let loan = Account(id: "loan", itemID: "i1", name: "Car Loan", kind: .loan, currentCents: 600_000)
        var ledger = Self.insights(accounts: Self.accounts + [other, loan]).ledger
        ledger.manualAssets = [ManualAsset(name: "Car", valueCents: 1_800_000, updatedAt: Date(timeIntervalSince1970: 0))]
        let ins = Insights(ledger: ledger, netWorthDays: Self.netWorthDays(), today: Self.today)
        let n = try CLIQueries.netWorth(Self.ctx(ins), args: CLIArgs())
        let parts = NetWorthParts.build(ins)
        #expect(n.checkingCents == parts.cents(.cash) && n.checkingCents == 577_700)
        #expect(n.savingsCents == parts.cents(.savings))
        #expect(n.investmentsCents == parts.cents(.investments))
        #expect(n.cashCents == parts.cents(.otherAssets) && n.cashCents == 1_845_000)
        #expect(n.owedCents == parts.debtsCents && n.owedCents == 620_000)
        #expect(n.checkingCents + n.savingsCents + n.investmentsCents + n.cashCents - n.owedCents == n.netWorthCents)
        let a = CLIQueries.accounts(Self.ctx(ins), includeHidden: false)
        #expect(a.netWorthCents == n.netWorthCents && a.debtsCents == n.owedCents)
    }

    @Test func netWorthChangeNilWithoutHistory() throws {
        let ledger = Ledger(accounts: Self.accounts)
        let ins = Insights(ledger: ledger, netWorthDays: [], today: Self.today)
        let n = try CLIQueries.netWorth(Self.ctx(ins), args: CLIArgs(history: "1m"))
        #expect(n.change == nil)
        #expect(n.history == [])
    }

    // MARK: cash flow

    @Test func cashFlowSixMonthsPlusCurrent() throws {
        let ins = Self.insights()
        let c = try CLIQueries.cashFlow(Self.ctx(ins), args: CLIArgs())
        #expect(c.months.count == 7)
        #expect(c.months.first?.month == "2026-06" && c.months.last?.month == "2026-12")
        let byMonth = Dictionary(uniqueKeysWithValues: c.months.map { ($0.month, $0) })
        #expect(byMonth["2026-12"] == CLIMonthFlow(month: "2026-12", incomeCents: 300_000, spendingCents: 8_000, netCents: 292_000))
        #expect(byMonth["2026-11"] == CLIMonthFlow(month: "2026-11", incomeCents: 300_000, spendingCents: 10_000, netCents: 290_000))
        #expect(byMonth["2026-10"] == CLIMonthFlow(month: "2026-10", incomeCents: 300_000, spendingCents: 2_000, netCents: 298_000))
        for m in c.months {
            let key = MonthKey(string: m.month)!
            let flow = ins.summary.cashFlow(range: DayRange(key.firstDay, key.lastDay))
            #expect(m.incomeCents == flow.income && m.spendingCents == flow.spending && m.netCents == flow.net)
        }
        let two = try CLIQueries.cashFlow(Self.ctx(ins), args: CLIArgs(months: 2))
        #expect(two.months.map(\.month) == ["2026-10", "2026-11", "2026-12"])
        #expect(throws: CLIQueryError.badRange("months")) { try CLIQueries.cashFlow(Self.ctx(ins), args: CLIArgs(months: 0)) }
    }

    // MARK: investments

    @Test func investmentsSortedByValueWithGain() throws {
        let ins = Self.insights()
        let i = try CLIQueries.investments(Self.ctx(ins), args: CLIArgs())
        #expect(i.totalCents == 3_000_000)
        #expect(i.holdings == [
            CLIHolding(account: "Brokerage", ticker: "AAPL", name: "Apple Inc.", quantity: "20", priceCents: 20_025,
                       valueCents: 400_500, costBasisCents: 450_000, gainCents: -49_500),
            CLIHolding(account: "Brokerage", ticker: "VTI", name: "Total Market Fund", quantity: "10.5", priceCents: 25_000,
                       valueCents: 262_500, costBasisCents: 200_000, gainCents: 62_500),
        ])
        #expect(i.returnRange == "1y")
        let ret = try #require(i.returnPercent)
        #expect(abs(ret - 5.0) < 1e-9)
        let six = try CLIQueries.investments(Self.ctx(ins), args: CLIArgs(history: "6m"))
        #expect(six.returnRange == "6m")
        let sixReturn = try #require(six.returnPercent)
        let expected: Double = (1.05 / 1.02 - 1.0) * 100.0
        #expect(abs(sixReturn - expected) < 1e-9)
    }

    @Test func aHoldingTheBankLeavesPartsOutOfShowsNoZeros() throws {
        let part = Holding(accountID: "inv", securityID: "vti", quantity: 0, price: 0, valueCents: 0, costBasisCents: 5_000, incomplete: true)
        let ledger = Ledger(items: Self.items, accounts: Self.accounts, securities: Self.securities, holdings: [part])
        let i = try CLIQueries.investments(Self.ctx(Insights(ledger: ledger, netWorthDays: [], today: Self.today)), args: CLIArgs())
        #expect(i.holdings == [CLIHolding(account: "Brokerage", ticker: "VTI", name: "Total Market Fund", quantity: nil, priceCents: nil,
                                          valueCents: nil, costBasisCents: 5_000, gainCents: nil)])
    }

    @Test func investmentsTotalMatchesScreenMath() throws {
        let ins = Self.insights()
        let i = try CLIQueries.investments(Self.ctx(ins), args: CLIArgs())
        #expect(i.totalCents == InvestmentSummary.totalCents(ins.ledger))
        // The screen's headline: counted investment accounts, reported balance or else the sum of holdings.
        var accounts = Self.accounts
        accounts.append(Account(id: "inv2", itemID: "i2", name: "Retirement", kind: .investment, currentCents: nil))
        let more = Ledger(items: Self.items, accounts: accounts, securities: Self.securities,
                          holdings: Self.holdings + [Holding(accountID: "inv2", securityID: "vti", quantity: 2, price: 250,
                                                             valueCents: 50_000)])
        let two = try CLIQueries.investments(Self.ctx(Insights(ledger: more, netWorthDays: [], today: Self.today)), args: CLIArgs())
        #expect(two.totalCents == 3_000_000 + 50_000)
    }

    /// The holdings listed are the Investments screen's own accounts, from the one place both read them: visible
    /// investment accounts (a hidden one is left out, even if it still counts in the total), by name.
    @Test func investmentsListTheScreensAccounts() throws {
        var accounts = Self.accounts
        accounts.append(Account(id: "inv-b", itemID: "i2", name: "Another Brokerage", kind: .investment, currentCents: 10_000))
        accounts.append(Account(id: "inv-h", itemID: "i2", name: "Hidden IRA", kind: .investment, currentCents: 70_000,
                                isHidden: true))
        let ledger = Ledger(items: Self.items, accounts: accounts, securities: Self.securities, holdings: Self.holdings + [
            Holding(accountID: "inv-b", securityID: "vti", quantity: 1, price: 100, valueCents: 10_000),
            Holding(accountID: "inv-h", securityID: "aapl", quantity: 1, price: 700, valueCents: 70_000),
        ])
        #expect(InvestmentSummary.shownAccounts(ledger).map(\.id) == ["inv-b", "inv"])
        let i = try CLIQueries.investments(Self.ctx(Insights(ledger: ledger, netWorthDays: [], today: Self.today)),
                                           args: CLIArgs())
        #expect(Set(i.holdings.map(\.account)) == ["Brokerage", "Another Brokerage"])
        #expect(!i.holdings.contains { $0.account == "Hidden IRA" })
    }

    @Test func investmentsReturnStopsWhereValuesWereOnlyCarriedForward() throws {
        func day(_ d: DayKey, _ source: InvestmentsSource, _ growth: Double) -> NetWorthDay {
            NetWorthDay(day: d, totalCents: 1_000_000, cashCents: 100_000, investmentsCents: 900_000,
                        investmentsSource: source, investmentsGrowth: growth)
        }
        // Real readings through 11-10 (+3%); then 26 days carried at +9% that must not count.
        let days = [day(DayKey(2026, 11, 1), .reading, 1.0), day(DayKey(2026, 11, 10), .reading, 1.03),
                    day(DayKey(2026, 12, 6), .carried, 1.09)]
        #expect(InvestmentSummary.latestValueDay(days) == DayKey(2026, 11, 10))
        let ledger = Ledger(items: Self.items, accounts: Self.accounts, securities: Self.securities, holdings: Self.holdings)
        let ins = Insights(ledger: ledger, netWorthDays: days, today: Self.today)
        let i = try CLIQueries.investments(Self.ctx(ins), args: CLIArgs())
        #expect(abs(try #require(i.returnPercent) - 3.0) < 1e-9)
        // Current values (carried for under a week) keep the cut-off off.
        let fresh = [day(DayKey(2026, 12, 1), .reading, 1.0), day(DayKey(2026, 12, 6), .carried, 1.02)]
        #expect(InvestmentSummary.latestValueDay(fresh) == nil)
        #expect(abs(try #require(InvestmentSummary.returnOverRange(fresh, range: .oneYear, today: Self.today)) - 0.02) < 1e-9)
    }

    @Test func investmentsWithoutGrowthDataHaveNoReturn() throws {
        let ledger = Ledger(items: Self.items, accounts: Self.accounts, securities: Self.securities, holdings: Self.holdings)
        let ins = Insights(ledger: ledger, netWorthDays: [], today: Self.today)
        let i = try CLIQueries.investments(Self.ctx(ins), args: CLIArgs())
        #expect(i.returnPercent == nil)
        #expect(i.holdings.count == 2)
    }

    // MARK: errors and flags

    @Test func badMonthThrows() {
        let ins = Self.insights()
        let c = Self.ctx(ins)
        #expect(throws: CLIQueryError.badMonth("2026-13")) { try CLIQueries.spending(c, args: CLIArgs(month: "2026-13")) }
        #expect(throws: CLIQueryError.badMonth("december")) { try CLIQueries.budget(c, args: CLIArgs(month: "december")) }
        #expect(throws: CLIQueryError.badMonth("26-1")) { try CLIQueries.transactions(c, args: CLIArgs(month: "26-1")) }
        #expect(throws: CLIQueryError.badDate("2026-02-30")) { try CLIQueries.transactions(c, args: CLIArgs(from: "2026-02-30")) }
        #expect(throws: CLIQueryError.badDate("tomorrow")) { try CLIQueries.transactions(c, args: CLIArgs(to: "tomorrow")) }
        #expect(throws: CLIQueryError.badRange("2026-12-05 to 2026-12-01")) {
            try CLIQueries.transactions(c, args: CLIArgs(from: "2026-12-05", to: "2026-12-01"))
        }
    }

    @Test func unknownCategoryThrows() {
        let c = Self.ctx(Self.insights())
        #expect(throws: CLIQueryError.unknownCategory("Pets")) { try CLIQueries.transactions(c, args: CLIArgs(category: "Pets")) }
        #expect(throws: CLIQueryError.unknownAccount("Vault")) { try CLIQueries.transactions(c, args: CLIArgs(account: "Vault")) }
    }

    @Test func demoFlagCarried() throws {
        let ins = Self.insights()
        let c = Self.ctx(ins, demo: true)
        #expect(CLIQueries.summary(c).demo)
        #expect(CLIQueries.accounts(c, includeHidden: false).demo)
        #expect(try CLIQueries.transactions(c, args: CLIArgs()).demo)
        #expect(try CLIQueries.spending(c, args: CLIArgs()).demo)
        #expect(try CLIQueries.budget(c, args: CLIArgs()).demo)
        #expect(CLIQueries.bills(c).demo)
        #expect(try CLIQueries.netWorth(c, args: CLIArgs()).demo)
        #expect(try CLIQueries.cashFlow(c, args: CLIArgs()).demo)
        #expect(try CLIQueries.investments(c, args: CLIArgs()).demo)
        #expect(!CLIQueries.summary(Self.ctx(ins)).demo)
    }

    @Test func demoLedgerAnswersEveryQuery() async throws {
        let ins = try await InsightsTests.demoInsights()
        let c = CLIContext(insights: ins, today: ins.today, demo: true, lastSyncWithIPhone: nil)
        let s = CLIQueries.summary(c)
        #expect(s.netWorthCents == ins.netWorthCents)
        #expect(try CLIQueries.transactions(c, args: CLIArgs()).count == 50)
        #expect(try CLIQueries.spending(c, args: CLIArgs()).totalCents == ins.summary.totalSpending(range: ins.monthToDate))
        #expect(!(try CLIQueries.cashFlow(c, args: CLIArgs()).months.isEmpty))
        #expect(!CLIQueries.accounts(c, includeHidden: false).accounts.isEmpty)
        _ = CLIQueries.bills(c)
        _ = try CLIQueries.investments(c, args: CLIArgs())
        _ = try CLIQueries.netWorth(c, args: CLIArgs(history: "all"))
        _ = try CLIQueries.budget(c, args: CLIArgs())
    }
}
