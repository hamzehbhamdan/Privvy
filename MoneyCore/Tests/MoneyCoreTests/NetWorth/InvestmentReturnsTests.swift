import Foundation
import Testing
@testable import MoneyCore

@Suite struct InvestmentReturnsTests {
    let d0 = DayKey(2026, 11, 2)
    var days: [DayKey] { (0..<6).map { d0.adding(days: $0) } }

    func seen(_ cents: [Cents?]) -> [InvestmentReturns.Point?] { cents.map { $0.map { .init(cents: $0, observed: true) } } }

    func growth(_ values: [String: [InvestmentReturns.Point?]], _ flows: [String: [Int: Cents]] = [:],
                without: Set<String> = []) -> [Double?] {
        let n = values.values.first?.count ?? 0
        let ds = Array(days.prefix(n))
        let f = flows.mapValues { byIndex in Dictionary(uniqueKeysWithValues: byIndex.map { (ds[$0.key], $0.value) }) }
        return InvestmentReturns.growth(days: ds, values: values, flows: f, withoutFlowData: without)
    }

    func close(_ a: Double?, _ b: Double, _ tol: Double = 1e-9) -> Bool { a.map { abs($0 - b) < tol } ?? false }

    @Test func depositsDoNotCountAsGains() {
        // $100 → $150 from a $50 deposit, then up 5%. Plain change says +57.5%; the return is +5%.
        let g = growth(["a": seen([10_000, 10_000, 15_000, 15_000, 15_750])], ["a": [2: 5_000]])
        #expect(g.map { $0 ?? -1 } == [1, 1, 1, 1, 1.05])
        #expect(close(InvestmentReturns.returns(g).last ?? nil, 0.05))
    }

    @Test func returnsChainAcrossContributions() {
        let g = growth(["a": seen([10_000, 11_000, 22_000, 23_100])], ["a": [2: 11_000]])
        #expect(close(g[1], 1.10) && close(g[2], 1.10) && close(g[3], 1.155))
    }

    @Test func withdrawalsDoNotCountAsLosses() {
        // Up 5%, then half taken out and the rest up 2%.
        let g = growth(["a": seen([10_000, 10_500, 5_610])], ["a": [2: -5_000]])
        #expect(close(g[2], 1.05 * 1.02))
    }

    @Test func moneyMovedBetweenSyncsLandsOnTheNextReading() {
        // Readings on day 0 and day 3 only; a $10 deposit on day 1 while the value is carried.
        let a: [InvestmentReturns.Point?] = [.init(cents: 10_000, observed: true), .init(cents: 10_000, observed: false),
                                             .init(cents: 10_000, observed: false), .init(cents: 11_550, observed: true)]
        let g = growth(["a": a], ["a": [1: 1_000]])
        #expect(g.map { $0 ?? -1 }.prefix(3) == [1, 1, 1])
        #expect(close(g[3], 1.05))
    }

    @Test func aBalanceThatLagsTheDepositEvensOut() {
        // The deposit is dated day 1 but the balance only shows it on day 2.
        let g = growth(["a": seen([10_000, 10_000, 15_000])], ["a": [1: 5_000]])
        #expect(close(g[2], 1.0))
    }

    @Test func aNewlyLinkedAccountIsNotAGain() {
        let g = growth(["a": seen([10_000, 10_000, 10_100]), "b": seen([nil, nil, 50_000])])
        #expect(close(g[2], 1.01))
    }

    @Test func theFirstDepositIntoAnEmptyAccountIsNotAGain() {
        let g = growth(["a": seen([0, 0, 1_000, 1_050])], ["a": [2: 1_000]])
        #expect(g.map { $0 ?? -1 } == [1, 1, 1, 1.05])
    }

    @Test func accountsWithoutTransactionsTreatBigJumpsAsMoneyMoved() {
        let g = growth(["a": seen([10_000, 10_100, 15_100])], without: ["a"])
        #expect(close(g[1], 1.01) && close(g[2], 1.01))
        // With transactions to go on, the same jump is a real return.
        #expect(close(growth(["a": seen([10_000, 10_100, 15_100])])[2], 1.51))
    }

    /// $5,000 or $50 came in, nobody knows. The day counts as neither a gain nor a loss.
    @Test func aDayMoneyMovedByAnUnknownAmountIsNotAReturn() {
        let g = InvestmentReturns.growth(days: Array(days.prefix(4)), values: ["a": seen([10_000, 10_500, 15_000, 15_750])], flows: [:],
                                         unknownFlows: ["a": [days[2]]])
        #expect(close(g[1], 1.05) && close(g[2], 1.05) && close(g[3], 1.05 * 1.05))
        // Moved between syncs, it's in the next reading.
        let carried: [InvestmentReturns.Point?] = [.init(cents: 10_000, observed: true), .init(cents: 10_000, observed: false),
                                                   .init(cents: 15_000, observed: true), .init(cents: 15_750, observed: true)]
        let later = InvestmentReturns.growth(days: Array(days.prefix(4)), values: ["a": carried], flows: [:], unknownFlows: ["a": [days[1]]])
        #expect(close(later[2], 1) && close(later[3], 1.05))
    }

    // MARK: Flows

    @Test func onlyMoneyFromOutsideLeavesADaysReturnUnknown() {
        func unknown(_ t: InvestmentTxn, _ account: Account? = nil, with others: [InvestmentTxn] = []) -> Bool {
            var t = t
            t.incomplete = true
            t.accountID = (account ?? brokerage).id
            return !InvestmentReturns.unknownFlowDays(account: account ?? brokerage, txns: [t] + others, securities: [], from: d0,
                                                      today: d0.adding(days: 5)).isEmpty
        }
        #expect(unknown(txn("d", 1, "cash", "deposit", 0)))
        #expect(unknown(txn("n", 1, "cash", nil, 0)))
        #expect(unknown(txn("t", 1, "transfer", "transfer", 0, security: "vti", qty: 10)))
        #expect(unknown(txn("u", 1, "", nil, 0, security: "vti", qty: 10)))
        // The account's own doing: a payout, a fee, a trade, a corporate action.
        #expect(!unknown(txn("v", 1, "cash", "dividend", 0, security: "vti")))
        #expect(!unknown(txn("f", 1, "fee", "account fee", 0)))
        #expect(!unknown(txn("b", 1, "buy", "buy", 0, security: "vti", qty: 10)))
        #expect(!unknown(txn("s", 1, "transfer", "split", 0, security: "vti")))
        // The amount moved is known, or worked out from the price.
        #expect(!unknown(txn("t", 1, "transfer", "transfer", -5_000, security: "vti")))
        #expect(!unknown(txn("t", 1, "transfer", "transfer", 0, security: "vti", qty: 10, price: 250)))
        // A workplace plan's paycheck money is what its buys cost.
        let plan = Account(id: "k", itemID: "i", name: "401(k)", kind: .investment, subtype: "401k")
        #expect(unknown(txn("b", 1, "buy", "buy", 0, security: "fund", qty: 2), plan))
        #expect(unknown(txn("b", 1, "buy", "buy", 50_000, security: "fund"), plan))
        let paidIn = txn("c", 0, "cash", "contribution", -50_000, account: "k")
        #expect(!unknown(txn("b", 1, "buy", "buy", 0, security: "fund", qty: 2), plan, with: [paidIn]))
    }

    /// The rebuilt days leave these as they are, so the money behind them can't be told from a gain or a loss.
    @Test func sharesOfAnUnnamedFundLeaveADaysReturnUnknown() {
        let plan = Account(id: "k", itemID: "i", name: "401(k)", kind: .investment, subtype: "401k")
        func unknown(_ t: InvestmentTxn, _ account: Account) -> Bool {
            !InvestmentReturns.unknownFlowDays(account: account, txns: [t], securities: [], from: d0, today: d0.adding(days: 5)).isEmpty
        }
        #expect(unknown(txn("b", 1, "buy", "buy", 50_000, account: "k", qty: 2, price: 250), plan))
        #expect(unknown(txn("t", 1, "transfer", "transfer", 0, qty: 2, price: 250), brokerage))
        // A trade is the account's own doing, and this transfer's amount is known.
        #expect(!unknown(txn("b", 1, "buy", "buy", 50_000, qty: 2, price: 250), brokerage))
        #expect(!unknown(txn("t", 1, "transfer", "transfer", -50_000, qty: 2, price: 250), brokerage))
        #expect(!unknown(txn("b", 1, "buy", "buy", 50_000, account: "k", security: "fund", qty: 2, price: 250), plan))
    }

    /// Shares moved in kind count for what they were priced at, so without a price nobody knows how much came in.
    @Test func sharesMovedInWithoutAPriceAreAnUnknownAmount() {
        let moved = [txn("k", 2, "transfer", "transfer", 0, security: "vti", qty: 10), txn("k2", 3, "transfer", "transfer", 0, security: "vti", qty: 10, price: 250)]
        #expect(InvestmentReturns.unknownFlowDays(account: brokerage, txns: moved, securities: [], from: d0, today: d0.adding(days: 5)) == [d0.adding(days: 2)])
    }

    let brokerage = Account(id: "brk", itemID: "i", name: "Brokerage", kind: .investment, subtype: "brokerage")

    func txn(_ id: String, _ day: Int, _ type: String, _ subtype: String?, _ cents: Cents, account: String = "brk",
             security: String? = nil, qty: Decimal = 0, price: Decimal = 0) -> InvestmentTxn {
        InvestmentTxn(id: id, accountID: account, securityID: security, day: d0.adding(days: day), type: type,
                      subtype: subtype, quantity: qty, price: price, amountCents: cents)
    }

    @Test func flowsAreMoneyInAndOutNotTradesOrIncome() {
        let txns = [
            txn("c", 0, "cash", "contribution", -50_000),
            txn("w", 1, "cash", "withdrawal", 20_000),
            txn("t", 2, "transfer", "transfer", -10_000),
            txn("k", 3, "transfer", "transfer", 0, security: "vti", qty: 10, price: 250),   // shares moved in
            txn("b", 3, "buy", "buy", 30_000, security: "vti", qty: 1, price: 300),
            txn("dv", 4, "cash", "dividend", -1_200),
            txn("s", 4, "transfer", "split", 0, security: "vti", qty: 10, price: 0),
            txn("f", 5, "fee", "account fee", 500),
        ]
        let f = InvestmentReturns.flows(account: brokerage, txns: txns, securities: [], from: d0, today: d0.adding(days: 5))
        #expect(f == [d0: 50_000, d0.adding(days: 1): -20_000, d0.adding(days: 2): 10_000, d0.adding(days: 3): 250_000])
    }

    @Test func workplacePlanBuysArePaycheckMoney() {
        let plan = Account(id: "k", itemID: "i", name: "401(k)", kind: .investment, subtype: "401k")
        let txns = [
            txn("b1", 0, "buy", "buy", 50_000, account: "k", security: "fund", qty: 2, price: 250),
            txn("dv", 1, "cash", "dividend", -1_000, account: "k"),
            txn("b2", 2, "buy", "buy", 3_000, account: "k", security: "fund", qty: 0.1, price: 300),
        ]
        let f = InvestmentReturns.flows(account: plan, txns: txns, securities: [], from: d0, today: d0.adding(days: 3))
        // The dividend paid $10 of the second buy; the paycheck the rest.
        #expect(f == [d0: 50_000, d0.adding(days: 2): 2_000])
    }

    @Test func netWorthDaysCarryTheGrowth() {
        let snaps = [BalanceSnapshot(accountID: "brk", day: d0, balanceCents: 10_000, source: .live),
                     BalanceSnapshot(accountID: "brk", day: d0.adding(days: 2), balanceCents: 15_000, source: .live),
                     BalanceSnapshot(accountID: "brk", day: d0.adding(days: 3), balanceCents: 15_750, source: .live)]
        let cash = Dictionary(uniqueKeysWithValues: days.prefix(4).map { ($0, Cents(0)) })
        let built = NetWorthSeries.build(cash: cash, accounts: [brokerage], investmentSnapshots: snaps,
                                         investmentFlows: ["brk": [d0.adding(days: 1): 5_000]], today: d0.adding(days: 3))
        #expect(built.map(\.investmentsCents) == [10_000, 10_000, 15_000, 15_750])
        #expect(built.map { $0.investmentsGrowth ?? -1 } == [1, 1, 1, 1.05])
    }
}
