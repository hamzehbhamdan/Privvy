import Foundation
import Testing
@testable import MoneyCore

@Suite struct InvestmentBackfillTests {
    let today = DayKey(2026, 12, 6)
    let acct = NWFixture.account("inv", .investment, current: 0)
    let aaa = Security(id: "aaa", ticker: "AAA", name: "Triple A Fund", type: "etf")
    let usd = Security(id: "usd", ticker: "CUR:USD", name: "US Dollar", type: "cash")

    func d(_ back: Int) -> DayKey { today.adding(days: -back) }

    func closes(_ pairs: [(Int, Double)]) -> [IndexClose] {
        pairs.map { IndexClose(day: d($0.0), close: $0.1) }
    }

    func holding(_ sid: String, qty: Decimal, price: Decimal, value: Cents) -> Holding {
        Holding(accountID: "inv", securityID: sid, quantity: qty, price: price, valueCents: value)
    }

    func txn(_ id: String, _ back: Int, _ type: String, sub: String? = nil, sec: String? = nil,
             qty: Decimal = 0, price: Decimal = 0, amount: Cents) -> InvestmentTxn {
        InvestmentTxn(id: id, accountID: "inv", securityID: sec, day: d(back), type: type, subtype: sub,
                      quantity: qty, price: price, amountCents: amount)
    }

    func live(_ back: Int, _ cents: Cents) -> BalanceSnapshot { NWFixture.snap("inv", d(back), cents, .live) }

    func run(holdings: [Holding], txns: [InvestmentTxn] = [], anchors: [BalanceSnapshot] = [],
             prices: MarketPrices = MarketPrices(), securities: [Security]? = nil, startBack: Int = 6) -> InvestmentBackfillResult {
        InvestmentBackfill.rebuild(account: acct, holdings: holdings, securities: securities ?? [aaa, usd], txns: txns,
                                   anchors: anchors, prices: prices, from: d(startBack), today: today)
    }

    // MARK: Holdings walk

    @Test func walkWithBuyAndSellReproducesPastValues() {
        let holdings = [holding("aaa", qty: 10, price: 100, value: 100_000), holding("usd", qty: 500, price: 1, value: 50_000)]
        let txns = [txn("b", 3, "buy", sec: "aaa", qty: 4, price: 90, amount: 36_000),
                    txn("s", 1, "sell", sec: "aaa", qty: -2, price: 100, amount: -20_000)]
        let prices = MarketPrices(bySecurity: ["aaa": closes([(6, 80), (5, 85), (4, 88), (3, 90), (2, 95), (1, 100), (0, 100)])])
        let r = run(holdings: holdings, txns: txns, anchors: [live(0, 150_000)], prices: prices)
        #expect(r.method == .holdings)
        #expect(r.values[d(0)] == 150_000)
        #expect(r.values[d(1)] == 150_000)
        #expect(r.values[d(2)] == 144_000)
        #expect(r.values[d(3)] == 138_000)
        #expect(r.values[d(4)] == 136_400)
        #expect(r.values[d(5)] == 134_000)
        #expect(r.values[d(6)] == 130_000)
        #expect(r.sources.values.allSatisfy { $0 == .rebuilt })
        #expect(r.maxAnchorErrorFraction == 0)
        #expect(r.values.count == 7)
    }

    @Test func contributionPlusMoneyMarketBuyMakesNoPhantomCash() {
        let mmf = Security(id: "mmf", ticker: "VMFXX", name: "Money Market", type: "cash")
        let holdings = [holding("mmf", qty: 1000, price: 1, value: 100_000)]
        let txns = [txn("c", 2, "cash", sub: "contribution", amount: -100_000),
                    txn("b", 2, "buy", sec: "mmf", qty: 1000, price: 1, amount: 100_000)]
        let r = run(holdings: holdings, txns: txns, securities: [mmf])
        #expect(r.values[d(0)] == 100_000)
        #expect(r.values[d(2)] == 100_000)
        #expect(r.values[d(3)] == 0)
        #expect(r.values[d(6)] == 0)
    }

    @Test func contributionPlusNonCashFundBuyWalksBack() {
        let fund = Security(id: "f", ticker: "FUND", name: "Fund", type: "mutual fund")
        let holdings = [holding("f", qty: 1000, price: 1, value: 100_000)]
        let txns = [txn("c", 2, "cash", sub: "contribution", amount: -100_000),
                    txn("b", 2, "buy", sec: "f", qty: 1000, price: 1, amount: 100_000)]
        let prices = MarketPrices(bySecurity: ["f": closes((0...6).map { ($0, 1.0) })])
        let r = run(holdings: holdings, txns: txns, prices: prices, securities: [fund])
        #expect(r.values[d(2)] == 100_000)
        #expect(r.values[d(3)] == 0)
    }

    // MARK: Workplace plans with unreported payroll contributions

    func plan(_ subtype: String = "401k") -> Account {
        var a = acct
        a.subtype = subtype
        return a
    }

    func runPlan(_ account: Account, holdings: [Holding], txns: [InvestmentTxn]) -> InvestmentBackfillResult {
        let bbb = Security(id: "bbb", ticker: "BBB", name: "Bond Fund", type: "etf")
        let prices = MarketPrices(bySecurity: ["aaa": closes((0...6).map { ($0, 100.0) }),
                                               "bbb": closes((0...6).map { ($0, 50.0) })])
        return InvestmentBackfill.rebuild(account: account, holdings: holdings, securities: [aaa, bbb, usd], txns: txns,
                                          anchors: [], prices: prices, from: d(6), today: today)
    }

    @Test func payrollBuysWithoutContributionsMakeNoPhantomCash() {
        // Two paycheck buys of $400; the plan holds no cash. Before them it held 2 fewer shares, not $800 of cash.
        let holdings = [holding("aaa", qty: 10, price: 100, value: 100_000)]
        let txns = [txn("b1", 4, "buy", sec: "aaa", qty: 4, price: 100, amount: 40_000),
                    txn("b2", 1, "buy", sec: "aaa", qty: 4, price: 100, amount: 40_000)]
        let r = runPlan(plan(), holdings: holdings, txns: txns)
        #expect(r.values[d(0)] == 100_000)
        #expect(r.values[d(1)] == 100_000)
        #expect(r.values[d(2)] == 60_000)
        #expect(r.values[d(5)] == 20_000)
        // A brokerage account with the same rows reads them as cash that was invested.
        let brokerage = runPlan(plan("brokerage"), holdings: holdings, txns: txns)
        #expect(brokerage.values[d(5)] == 100_000)
    }

    @Test func payrollPlanSaleStillPaysForASameDayBuy() {
        // Rebalance: sell $300 of AAA, buy $300 of BBB the same day. Nothing comes from a paycheck.
        let holdings = [holding("aaa", qty: 7, price: 100, value: 70_000), holding("bbb", qty: 6, price: 50, value: 30_000)]
        let txns = [txn("b", 2, "buy", sec: "bbb", qty: 6, price: 50, amount: 30_000),
                    txn("s", 2, "sell", sec: "aaa", qty: -3, price: 100, amount: -30_000)]
        let r = runPlan(plan(), holdings: holdings, txns: txns)
        #expect(r.values[d(2)] == 100_000)
        #expect(r.values[d(3)] == 100_000)
    }

    @Test func payrollPlanKeepsCashItCannotExplain() {
        // $50 of cash today that no row explains was there all along.
        let holdings = [holding("aaa", qty: 10, price: 100, value: 100_000), holding("usd", qty: 50, price: 1, value: 5_000)]
        let txns = [txn("b1", 2, "buy", sec: "aaa", qty: 4, price: 100, amount: 40_000)]
        let r = runPlan(plan(), holdings: holdings, txns: txns)
        #expect(r.values[d(2)] == 105_000)
        #expect(r.values[d(3)] == 65_000)
    }

    /// What was sold isn't known, only that it brought in $400, which a later purchase used.
    @Test func moneyFromAPlansUnknownSalePaysForALaterBuy() {
        let holdings = [holding("aaa", qty: 10, price: 100, value: 100_000)]
        let bought = txn("b", 2, "buy", sec: "aaa", qty: 4, price: 100, amount: 40_000)
        let unnamed = txn("s", 4, "sell", qty: -8, price: 50, amount: -40_000)
        var countless = txn("s", 4, "sell", sec: "bbb", amount: -40_000)
        countless.incomplete = true
        for sale in [unnamed, countless] {
            let r = runPlan(plan(), holdings: holdings, txns: [bought, sale])
            #expect((0...6).map { r.values[d($0)] } == Array(repeating: 100_000, count: 7), "\(sale)")
            #expect((0...6).map { r.sources[d($0)] } == Array(repeating: .rebuilt, count: 5) + [.estimated, .estimated], "\(sale)")
        }
    }

    /// One unnamed fund exchanged for another leaves the plan's worth, and the cash it kept, as they were.
    @Test func aPlansUnnamedExchangeChangesNothing() {
        let holdings = [holding("aaa", qty: 10, price: 100, value: 100_000), holding("usd", qty: 50, price: 1, value: 5_000)]
        let r = runPlan(plan(), holdings: holdings, txns: [txn("s", 3, "sell", qty: -4, price: 100, amount: -40_000),
                                                           txn("b", 3, "buy", qty: 8, price: 50, amount: 40_000)])
        #expect(Set(r.values.values) == [105_000])
        #expect(r.sources[d(3)] == .rebuilt && r.sources[d(4)] == .estimated)
    }

    @Test func planThatReportsContributionsWalksBackAsBefore() {
        let holdings = [holding("aaa", qty: 10, price: 100, value: 100_000)]
        let txns = [txn("c", 3, "cash", sub: "contribution", amount: -40_000),
                    txn("b", 3, "buy", sec: "aaa", qty: 4, price: 100, amount: 40_000)]
        #expect(!InvestmentBackfill.fundedByUnreportedPayroll(account: plan(), txns: txns, from: d(6)))
        let r = runPlan(plan(), holdings: holdings, txns: txns)
        #expect(r.values[d(3)] == 100_000)
        #expect(r.values[d(4)] == 60_000)
    }

    @Test func dividendAddsCashFromItsDay() {
        let holdings = [holding("aaa", qty: 10, price: 100, value: 100_000), holding("usd", qty: 100, price: 1, value: 10_000)]
        let txns = [txn("div", 1, "cash", sub: "dividend", sec: "aaa", amount: -500)]
        let prices = MarketPrices(bySecurity: ["aaa": closes((0...6).map { ($0, 100.0) })])
        let r = run(holdings: holdings, txns: txns, prices: prices)
        #expect(r.values[d(1)] == 110_000)
        #expect(r.values[d(2)] == 109_500)
        #expect(r.values[d(6)] == 109_500)
    }

    @Test func splitIsNotUndone() {
        let holdings = [holding("aaa", qty: 20, price: 50, value: 100_000)]
        let txns = [txn("sp", 2, "transfer", sub: "split", sec: "aaa", qty: 10, amount: 0)]
        let prices = MarketPrices(bySecurity: ["aaa": closes((0...6).map { ($0, 50.0) })])
        let r = run(holdings: holdings, txns: txns, prices: prices)
        #expect(r.values[d(3)] == 100_000)
        #expect(r.values[d(6)] == 100_000)
    }

    @Test func securityWithoutPricesScalesWithIndexAndIsEstimated() {
        let holdings = [holding("aaa", qty: 10, price: 100, value: 100_000)]
        let index = closes([(6, 3500), (5, 3600), (4, 3800), (3, 4000), (2, 4500), (1, 4800), (0, 5000)])
        let r = run(holdings: holdings, prices: MarketPrices(index: index))
        #expect(r.values[d(3)] == 80_000)
        #expect(r.values[d(0)] == 100_000)
        #expect(r.sources[d(3)] == .estimated)
        #expect(r.sources[d(0)] == .estimated)
    }

    @Test func daysBeforeFirstCloseAreEstimatedOthersRebuilt() {
        let holdings = [holding("aaa", qty: 10, price: 100, value: 100_000)]
        let prices = MarketPrices(bySecurity: ["aaa": closes([(3, 100), (2, 100), (1, 100), (0, 100)])])
        let r = run(holdings: holdings, prices: prices)
        #expect(r.sources[d(3)] == .rebuilt)
        #expect(r.sources[d(4)] == .estimated)
        #expect(r.values[d(4)] == 100_000)   // flat, no index
    }

    @Test func anchorFailureTriggersPinningThroughEveryAnchor() {
        let holdings = [holding("aaa", qty: 10, price: 100, value: 100_000)]
        let prices = MarketPrices(bySecurity: ["aaa": closes((0...6).map { ($0, 100.0) })])
        let anchors = [live(0, 100_000), NWFixture.snap("inv", d(4), 80_000, .statement)]
        let r = run(holdings: holdings, anchors: anchors, prices: prices)
        #expect(abs((r.maxAnchorErrorFraction ?? 0) - 0.25) < 1e-9)
        #expect(r.values[d(0)] == 100_000)
        #expect(r.values[d(4)] == 80_000)
        #expect(r.values[d(5)] == 80_000)
        #expect(r.values[d(6)] == 80_000)
        #expect(r.values[d(3)] == 85_000)
        #expect(r.values[d(2)] == 90_000)
        #expect(r.values[d(1)] == 95_000)
        #expect(r.sources[d(3)] == .estimated)
        #expect(r.sources[d(4)] == .rebuilt)
    }

    @Test func passingAnchorCheckKeepsWalkAndDoesNotPin() {
        let holdings = [holding("aaa", qty: 10, price: 100, value: 100_000)]
        let prices = MarketPrices(bySecurity: ["aaa": closes((0...6).map { ($0, 100.0) })])
        let r = run(holdings: holdings, anchors: [NWFixture.snap("inv", d(4), 100_500, .statement)], prices: prices)
        #expect(r.values[d(4)] == 100_500)
        #expect(r.values[d(5)] == 100_000)
        #expect(r.values[d(3)] == 100_000)
        #expect(r.sources[d(5)] == .rebuilt)
    }

    // MARK: Fallbacks

    @Test func noHoldingsScalesEarliestAnchorByIndex() {
        let index = closes([(5, 100), (4, 110), (3, 120), (2, 125), (1, 130), (0, 125)])
        let r = run(holdings: [], anchors: [live(2, 100_000)], prices: MarketPrices(index: index), startBack: 5)
        #expect(r.method == .indexScaled)
        #expect(r.values[d(5)] == 80_000)
        #expect(r.values[d(4)] == 88_000)
        #expect(r.values[d(3)] == 96_000)
        #expect(r.values[d(2)] == 100_000)
        #expect(r.sources[d(3)] == .estimated)
        #expect(r.sources[d(2)] == .rebuilt)
    }

    @Test func noHoldingsHoldsLatestValueAfterIt() {
        // After the last statement the value is carried, not extrapolated, so it matches the account's balance.
        let index = closes([(5, 100), (4, 110), (3, 120), (2, 125), (1, 130), (0, 140)])
        let statement = NWFixture.snap("inv", d(3), 120_000, .statement)
        let r = run(holdings: [], anchors: [statement], prices: MarketPrices(index: index), startBack: 5)
        #expect(r.values[d(5)] == 100_000)
        #expect(r.values[d(3)] == 120_000)
        #expect(r.values[d(2)] == 120_000)
        #expect(r.values[today] == 120_000)
        #expect(r.sources[d(4)] == .estimated)
        #expect(r.sources[d(2)] == .carried)
        #expect(r.sources[today] == .carried)

        let inv = NWFixture.account("inv", .investment, current: 120_000)
        let cash = Dictionary(uniqueKeysWithValues: DayRange(d(5), today).days.map { ($0, Cents(0)) })
        let days = NetWorthSeries.build(cash: cash, accounts: [inv], investmentSnapshots: [], backfill: ["inv": r], today: today)
        let byDay = Dictionary(uniqueKeysWithValues: days.map { ($0.day, $0) })
        #expect(byDay[today]?.investmentsSource == .carried)
        #expect(byDay[today]?.totalCents == 120_000)
        #expect(NetWorthSeries.change(days, over: .oneMonth, today: today)?.investmentsEstimatedUntil == d(3))
    }

    @Test func noHoldingsNoIndexIsFlat() {
        let r = run(holdings: [], anchors: [live(2, 100_000)], startBack: 5)
        #expect(r.method == .flat)
        #expect(r.values[d(5)] == 100_000)
        #expect(r.sources[d(5)] == .estimated)
    }

    @Test func nothingToGoOnReturnsNone() {
        let r = run(holdings: [])
        #expect(r.method == .none)
        #expect(r.values.isEmpty)
        #expect(r.sources.isEmpty)
    }

    @Test func valuesStayInsideWindowAndNeverNegative() {
        // Holding says 10 shares, a later "buy" of 20 before start would go negative: clamped at 0.
        let holdings = [holding("aaa", qty: 10, price: 100, value: 100_000)]
        let txns = [txn("b", 1, "buy", sec: "aaa", qty: 20, price: 100, amount: 200_000)]
        let prices = MarketPrices(bySecurity: ["aaa": closes((0...6).map { ($0, 100.0) })])
        let r = run(holdings: holdings, txns: txns, prices: prices, startBack: 3)
        #expect(r.values.keys.allSatisfy { $0 >= d(3) && $0 <= today })
        #expect(r.values.values.allSatisfy { $0 >= 0 })
        #expect(r.values.count == 4)
    }

    // MARK: NetWorthSeries

    @Test func noJumpOnFirstReadingDayForSteadyPortfolio() {
        let inv = NWFixture.account("inv", .investment, current: 100_000)
        let holdings = [holding("aaa", qty: 10, price: 100, value: 100_000)]
        let prices = MarketPrices(bySecurity: ["aaa": closes((0...6).map { ($0, 100.0) })])
        let readings = [live(2, 100_000), live(1, 100_000), live(0, 100_000)]
        let r = run(holdings: holdings, anchors: readings, prices: prices)
        let cash = Dictionary(uniqueKeysWithValues: DayRange(d(6), today).days.map { ($0, Cents(100_000)) })
        let days = NetWorthSeries.build(cash: cash, accounts: [inv], investmentSnapshots: readings,
                                        backfill: ["inv": r], today: today)
        #expect(days.count == 7)
        #expect(days.allSatisfy { $0.totalCents == 200_000 })
        let byDay = Dictionary(uniqueKeysWithValues: days.map { ($0.day, $0) })
        #expect(byDay[d(3)]?.investmentsSource == .rebuilt)
        #expect(byDay[d(2)]?.investmentsSource == .reading)
        #expect(byDay[d(1)]?.investmentsSource == .carried || byDay[d(1)]?.investmentsSource == .reading)
    }

    @Test func emptyBackfillKeepsOldBehaviour() {
        let inv = NWFixture.account("inv", .investment, current: 100_000)
        let cash = Dictionary(uniqueKeysWithValues: DayRange(d(6), today).days.map { ($0, Cents(100_000)) })
        let days = NetWorthSeries.build(cash: cash, accounts: [inv], investmentSnapshots: [live(2, 100_000)], today: today)
        #expect(days.first?.investmentsSource == InvestmentsSource.none)
        #expect(days.first?.investmentsCents == nil)
    }

    @Test func changeReportsEstimatedUntilAndTreatsBackfillAsCovered() {
        let inv = NWFixture.account("inv", .investment, current: 100_000)
        let readings = [live(2, 100_000), live(0, 100_000)]
        let r = run(holdings: [], anchors: readings, startBack: 6)   // flat → estimated
        let cash = Dictionary(uniqueKeysWithValues: DayRange(d(6), today).days.map { ($0, Cents(100_000)) })
        let withBackfill = NetWorthSeries.build(cash: cash, accounts: [inv], investmentSnapshots: readings,
                                                backfill: ["inv": r], today: today)
        let c = NetWorthSeries.change(withBackfill, over: .oneMonth, today: today)
        #expect(c?.cashOnly == false)
        #expect(c?.investmentsEstimatedUntil == d(3))
        #expect(c?.deltaCents == 0)

        let without = NetWorthSeries.build(cash: cash, accounts: [inv], investmentSnapshots: readings, today: today)
        let c2 = NetWorthSeries.change(without, over: .oneMonth, today: today)
        #expect(c2?.cashOnly == true)
        #expect(c2?.investmentsEstimatedUntil == nil)
    }

    @Test func seriesReachesBackToBackfillBeforeCashStarts() {
        // Statements older than the bank history: the series starts at the backfill, cash carried back, approximate.
        let inv = NWFixture.account("inv", .investment, current: 120_000)
        let bank = NWFixture.account("bank", .depository, current: 50_000)
        let statements = [NWFixture.snap("inv", d(6), 100_000, .statement), NWFixture.snap("inv", d(4), 110_000, .statement)]
        let r = run(holdings: [], anchors: statements, startBack: 6)
        let cash = Dictionary(uniqueKeysWithValues: DayRange(d(2), today).days.map { ($0, Cents(50_000)) })
        let days = NetWorthSeries.build(cash: cash, accounts: [inv, bank], investmentSnapshots: [],
                                        backfill: ["inv": r], cashBefore: 65_000, today: today)
        #expect(days.count == 7)
        #expect(days.first?.day == d(6))
        let byDay = Dictionary(uniqueKeysWithValues: days.map { ($0.day, $0) })
        #expect(byDay[d(6)]?.investmentsCents == 100_000)
        #expect(byDay[d(6)]?.cashCents == 65_000)
        #expect(byDay[d(3)]?.cashCents == 65_000)
        #expect(byDay[d(2)]?.cashCents == 50_000)
        #expect(byDay[d(6)]?.approximate == true)
        #expect(byDay[d(4)]?.investmentsCents == 110_000)
        #expect(byDay[d(2)]?.approximate == false)
    }

    @Test func seriesWithNoBanksIsNotApproximateBeforeCash() {
        let inv = NWFixture.account("inv", .investment, current: 100_000)
        let r = run(holdings: [], anchors: [NWFixture.snap("inv", d(5), 100_000, .statement)], startBack: 5)
        let days = NetWorthSeries.build(cash: [today: 0], accounts: [inv], investmentSnapshots: [],
                                        backfill: ["inv": r], today: today)
        #expect(days.count == 6)
        #expect(days.allSatisfy { !$0.approximate && $0.cashCents == 0 })
    }

    @Test func windowStartReachesEarliestAnchorWithinTwoYears() {
        let snaps = [NWFixture.snap("inv", d(200), 1, .statement), NWFixture.snap("inv", d(40), 1, .live),
                     NWFixture.snap("inv", d(300), 1, .rebuilt)]
        #expect(InvestmentBackfill.windowStart(cashStart: d(30), anchors: snaps, today: today) == d(200))
        #expect(InvestmentBackfill.windowStart(cashStart: d(500), anchors: snaps, today: today) == d(500))
        let old = [NWFixture.snap("inv", d(900), 1, .statement)]
        #expect(InvestmentBackfill.windowStart(cashStart: d(30), anchors: old, today: today) == d(730))
    }

    // MARK: Tickers

    @Test func tickersNeedingPricesFiltersCashAndJunk() {
        let sec = [
            Security(id: "a", ticker: "vti", name: "A", type: "etf"),
            Security(id: "b", ticker: "CUR:USD", name: "B", type: "cash"),
            Security(id: "c", ticker: "BRK.B", name: "C", type: "equity"),
            Security(id: "d", ticker: nil, name: "D", type: "equity"),
            Security(id: "e", ticker: "BAD TICKER!", name: "E", type: "equity"),
            Security(id: "f", ticker: "WAYTOOLONGTICKER", name: "F", type: "equity"),
            Security(id: "g", ticker: "VMFXX", name: "G", type: "cash"),
            Security(id: "h", ticker: "^GSPC", name: "H", type: "other"),
            Security(id: "i", ticker: "CUR:EUR", name: "I", type: "equity"),
            Security(id: "j", ticker: "NOHOLD", name: "J", type: "equity"),
        ]
        let holdings = ["a", "b", "c", "d", "e", "f", "g", "h", "i"].map { holding($0, qty: 1, price: 1, value: 100) }
        let out = InvestmentBackfill.tickersNeedingPrices(holdings: holdings, txns: [], securities: sec)
        // Yahoo writes a share class with a dash.
        #expect(out == ["a": "VTI", "c": "BRK-B", "h": "^GSPC"])
    }
}
