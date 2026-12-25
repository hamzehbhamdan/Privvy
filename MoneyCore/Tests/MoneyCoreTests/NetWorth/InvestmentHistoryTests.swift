import Foundation
import Testing
@testable import MoneyCore

/// Which past days of an investment account are estimates, and why.
@Suite struct InvestmentHistoryTests {
    let today = DayKey(2026, 12, 25)
    let fund = Security(id: "f", ticker: "FND", name: "Total Fund", type: "etf")
    let sold = Security(id: "s", ticker: "SLD", name: "Sold Fund", type: "etf")
    var acct: Account { Account(id: "inv", itemID: "item", name: "Harbor Brokerage", kind: .investment, currentCents: 100_000) }

    func d(_ back: Int) -> DayKey { today.adding(days: -back) }
    func flat(_ price: Double, _ backs: ClosedRange<Int> = 0...100) -> [IndexClose] {
        backs.map { IndexClose(day: d($0), close: price) }
    }
    func holding(_ sid: String = "f", qty: Decimal = 10, price: Decimal = 100, value: Cents = 100_000) -> Holding {
        Holding(accountID: "inv", securityID: sid, quantity: qty, price: price, valueCents: value)
    }
    func live(_ back: Int, _ cents: Cents) -> BalanceSnapshot { NWFixture.snap("inv", d(back), cents) }
    func statement(_ back: Int, _ cents: Cents) -> BalanceSnapshot { NWFixture.snap("inv", d(back), cents, .statement) }
    func trade(_ id: String, _ back: Int, _ sid: String, qty: Decimal, price: Decimal, type: String? = nil) -> InvestmentTxn {
        InvestmentTxn(id: id, accountID: "inv", securityID: sid, day: d(back), type: type ?? (qty > 0 ? "buy" : "sell"), quantity: qty,
                      price: price, amountCents: Cents(NSDecimalNumber(decimal: qty * price * 100).doubleValue.rounded()))
    }
    func run(_ holdings: [Holding]? = nil, txns: [InvestmentTxn] = [], anchors: [BalanceSnapshot], prices: [String: [IndexClose]]? = nil,
             securities: [Security]? = nil, back: Int = 100) -> InvestmentBackfillResult {
        InvestmentBackfill.rebuild(account: acct, holdings: holdings ?? [holding()], securities: securities ?? [fund, sold], txns: txns,
                                   anchors: anchors, prices: MarketPrices(bySecurity: prices ?? ["f": flat(100)]), from: d(back), today: today)
    }
    func estimated(_ r: InvestmentBackfillResult) -> [Int] {
        r.sources.filter { $0.value == .estimated }.map { today.days(since: $0.key) }.sorted()
    }

    // MARK: Balances that match

    /// A sync in the morning reads the value at the last close: each reading here is a day behind a market moving 3% a day.
    @Test func readingsThatCarryYesterdaysPricesMatch() {
        let closes = (0...30).map { IndexClose(day: d($0), close: 100 * pow(1.03, Double(-$0))) }
        func value(_ back: Int) -> Cents { Cents((10_000_000 * pow(1.03, Double(-back))).rounded()) }
        let r = run([holding(qty: 1_000, value: 10_000_000)], anchors: (0...10).map { live($0, value($0 + 1)) },
                    prices: ["f": closes], back: 30)
        #expect(estimated(r) == [])
        #expect(r.values[d(11)] == value(11) && r.values[d(30)] == value(30))
        #expect(r.estimate == nil)
    }

    @Test func oneOddReadingBetweenMatchingOnesIsPassedOver() {
        let r = run(anchors: [statement(12, 100_000), live(10, 85_000)] + (0...9).map { live($0, 100_000) })
        #expect(estimated(r) == [])
        #expect(r.values[d(11)] == 100_000)
    }

    /// Money added on the reading's day can carry a later day. It's then the shares that are ahead, not the prices.
    @Test func aReadingAheadOfADepositsDayMatches() {
        let closes = (0...100).map { IndexClose(day: d($0), close: $0 > 9 ? 100 : 110) }
        let deposit = InvestmentTxn(id: "c", accountID: "inv", day: d(8), type: "cash", quantity: 0, price: 0, amountCents: -50_000)
        let buy = InvestmentTxn(id: "b", accountID: "inv", securityID: "f", day: d(8), type: "buy", quantity: 5, price: 100, amountCents: 50_000)
        let r = run([holding(price: 110, value: 110_000)], txns: [deposit, buy], anchors: [live(10, 100_000), live(0, 110_000)], prices: ["f": closes])
        #expect(estimated(r) == [])
        #expect(r.values[d(11)] == 50_000)
    }

    /// A fund pays 8% out and reinvests it, and the account is linked the day after: the reading has the lower price
    /// but not yet the new shares.
    @Test func aReadingBehindADistributionsSharesMatches() {
        let closes = (0...100).map { IndexClose(day: d($0), close: $0 > 11 ? 100 : 92) }
        let payout = InvestmentTxn(id: "p", accountID: "inv", securityID: "f", day: d(11), type: "cash", quantity: 0, price: 0, amountCents: -800_000)
        let shares = Decimal(1_000) + Decimal(8_000) / 92
        let r = run([holding(qty: shares, price: 92, value: 10_000_000)], txns: [payout, trade("r", 11, "f", qty: Decimal(8_000) / 92, price: 92)],
                    anchors: [live(10, 9_200_000)] + (0...6).map { live($0, 10_000_000) }, prices: ["f": closes])
        #expect(estimated(r) == [])
        #expect(r.values[d(50)] == 10_000_000)
    }

    // MARK: Balances that don't

    @Test func aMissDashesOnlyTheDaysUpToTheMatchesAroundIt() {
        let r = run(anchors: [statement(60, 100_000), statement(40, 80_000), statement(20, 100_000), live(5, 100_000), live(0, 100_000)])
        #expect(estimated(r) == Array(21...39) + Array(41...59))
        #expect(r.values[d(30)] == 90_000 && r.values[d(50)] == 90_000 && r.values[d(40)] == 80_000)
        #expect(r.values[d(70)] == 100_000 && r.values[d(10)] == 100_000)
        #expect(r.estimate == InvestmentEstimate(stretch: HistoryStretch(from: d(59), through: d(21)), reason: .doesNotMatch))
    }

    @Test func aMissWithNoMatchBeforeItLeavesEveryEarlierDayEstimated() {
        let r = run(anchors: [statement(40, 80_000), statement(20, 100_000), live(0, 100_000)])
        #expect(estimated(r) == Array(21...39) + Array(41...100))
        #expect(r.values[d(90)] == 80_000 && r.values[d(10)] == 100_000)
        #expect(r.estimate == InvestmentEstimate(stretch: HistoryStretch(from: nil, through: d(21)), reason: .doesNotMatch))
    }

    /// Holdings that leave part of the account out miss every reading, so nothing before the first one is trusted.
    @Test func holdingsThatNeverMatchEstimateEverything() {
        let r = run(anchors: (0...20).map { live($0, 125_000) })
        #expect(estimated(r) == Array(21...100))
        #expect(r.values[d(50)] == 125_000)
        #expect(r.estimate == InvestmentEstimate(stretch: HistoryStretch(from: nil, through: d(21)), reason: .doesNotMatch))
    }

    /// Most of the account was sold and withdrawn three days after the link, and the bank doesn't list the
    /// withdrawal. The later readings match, but every day before the link is short by it.
    @Test func moneyThatLeavesRightAfterTheLinkIsNotTiming() {
        let r = run([holding(qty: 4, value: 40_000)], txns: [trade("s", 7, "f", qty: -6, price: 100)],
                    anchors: (8...10).map { live($0, 100_000) } + (0...7).map { live($0, 40_000) })
        #expect(estimated(r) == Array(11...100))
        #expect(r.values[d(50)] == 100_000)
        #expect(r.estimate?.reason == .doesNotMatch)
    }

    /// A reading can carry older prices, not later ones: a rise after it doesn't make up for money missing from it.
    @Test func aLaterRiseDoesNotHideMissingMoney() {
        let closes = (0...100).map { IndexClose(day: d($0), close: 100 * pow(1.0105, Double(min(3, max(0, 10 - $0))))) }
        let now = Cents((9_500_000 * pow(1.0105, 3)).rounded())
        let r = run([holding(qty: 950, value: now)], anchors: [live(10, 10_000_000), live(0, now)], prices: ["f": closes])
        #expect(estimated(r) == Array(1...9) + Array(11...100))
        #expect(r.values[d(50)] == 10_000_000)
    }

    /// Nothing after the miss vouches for the days since.
    @Test func aMissWithNoMatchAfterItReachesToday() {
        let r = run(anchors: [statement(60, 100_000), statement(40, 80_000)])
        #expect(estimated(r) == Array(0...39) + Array(41...59))
    }

    // MARK: Prices

    @Test func aSoldFundsPricesMakeItsDaysReal() {
        let txns = [trade("s1", 30, "s", qty: -4, price: 50), trade("b1", 30, "f", qty: 2, price: 100)]
        let anchors = [live(5, 100_000), live(0, 100_000)]
        let without = run(txns: txns, anchors: anchors)
        #expect(estimated(without) == Array(31...100))
        #expect(without.estimate == InvestmentEstimate(stretch: HistoryStretch(from: nil, through: d(31)), reason: .noPrices(["Sold Fund"])))
        let with = run(txns: txns, anchors: anchors, prices: ["f": flat(100), "s": flat(50, 0...50) + flat(25, 51...100)])
        #expect(estimated(with) == [])
        #expect(with.values[d(40)] == 100_000 && with.values[d(60)] == 90_000)
    }

    /// Closes are adjusted for later splits, and a ticker can pass to another company: a price far from the one the
    /// fund traded at isn't its price.
    @Test func aSoldFundsPricesAreUsedOnlyWhenTheyAgreeWithItsTrades() {
        let txns = [trade("s1", 30, "s", qty: -4, price: 50), trade("b1", 30, "f", qty: 2, price: 100)]
        let r = run(txns: txns, anchors: [live(0, 100_000)], prices: ["f": flat(100), "s": flat(5)])
        #expect(estimated(r) == Array(31...100))
        #expect(r.values[d(40)] == 100_000)
        #expect(r.estimate?.reason == .noPrices(["Sold Fund"]))
    }

    /// Bought before a 10-for-1 split and sold after it: the sale agrees with the closes, the purchase doesn't, and
    /// the share counts don't add up.
    @Test func aSoldFundThatSplitIsNotTrusted() {
        let txns = [trade("b", 60, "s", qty: 10, price: 950), trade("s", 20, "s", qty: -100, price: 95)]
        let r = run(txns: txns, anchors: [live(0, 100_000)], prices: ["f": flat(100), "s": flat(95)])
        #expect(estimated(r) == Array(21...100))
        #expect(r.estimate?.reason == .noPrices(["Sold Fund"]))
    }

    /// An employee plan sells its stock below the market, sometimes far below. The sale vouches for the closes.
    @Test func aSoldFundBoughtAtADiscountKeepsItsPrices() {
        for discounted in [85, 40] as [Decimal] {
            let txns = [trade("b", 60, "s", qty: 10, price: discounted), trade("s", 20, "s", qty: -10, price: 100)]
            let r = run(txns: txns, anchors: [live(0, 100_000)], prices: ["f": flat(100), "s": flat(100)])
            #expect(estimated(r) == [] && r.estimate == nil)
        }
    }

    /// Bought before a 1-for-10 reverse split and sold after it: the purchase looks discounted, but it bought more
    /// shares than were ever sold.
    @Test func aSoldFundWhoseSharesDoNotAddUpIsNotTrusted() {
        let txns = [trade("b", 60, "s", qty: 100, price: 10), trade("s", 20, "s", qty: -10, price: 100)]
        let r = run(txns: txns, anchors: [live(0, 100_000)], prices: ["f": flat(100), "s": flat(100)])
        #expect(estimated(r) == Array(21...100))
    }

    /// A dividend row can carry its amount per share as the price.
    @Test func aSoldFundsDividendIsNotItsPrice() {
        let txns = [trade("s1", 30, "s", qty: -4, price: 50), trade("b1", 30, "f", qty: 2, price: 100),
                    trade("v", 28, "s", qty: 0, price: 0.4, type: "cash")]
        let r = run(txns: txns, anchors: [live(0, 100_000)], prices: ["f": flat(100), "s": flat(50)])
        #expect(estimated(r) == [] && r.values[d(40)] == 100_000)
        #expect(run(txns: txns, anchors: [live(0, 100_000)]).values[d(40)] == 100_000)
    }

    @Test func fundsWithoutPricesAreNamedLargestFirst() {
        let small = Security(id: "x", name: "Small Trust"), big = Security(id: "y", name: "Big Trust")
        let r = run([holding(), holding("x", qty: 1, price: 10, value: 1_000), holding("y", qty: 1, price: 900, value: 90_000)],
                    anchors: [live(0, 191_000)], securities: [fund, small, big])
        #expect(r.estimate == InvestmentEstimate(stretch: HistoryStretch(from: nil, through: d(1)), reason: .noPrices(["Big Trust", "Small Trust"])))
    }

    @Test func anAccountWithoutHoldingsSaysSo() {
        let r = run([], anchors: [statement(60, 90_000), statement(30, 95_000), live(10, 100_000), live(0, 100_000)])
        #expect(r.estimate == InvestmentEstimate(stretch: HistoryStretch(from: nil, through: d(11)), reason: .noHoldings))
    }

    // MARK: Tickers to look up

    @Test func fundsSoldSinceAreLookedUpToo() {
        let securities = [fund, sold, Security(id: "cash", ticker: "VMFXX", name: "Money Market", type: "cash"),
                          Security(id: "div", ticker: "DIV", name: "Never traded")]
        let txns = [trade("1", 30, "s", qty: -4, price: 50), trade("2", 30, "cash", qty: 200, price: 1),
                    trade("3", 20, "div", qty: 0, price: 0, type: "cash"), trade("4", 10, "unknown", qty: 1, price: 1)]
        #expect(InvestmentBackfill.tickersNeedingPrices(holdings: [holding()], txns: txns, securities: securities) == ["f": "FND", "s": "SLD"])
    }

    /// A fund sold before the chart starts is on none of its days, so its ticker stays on the device.
    @Test func fundsSoldBeforeTheChartStartsAreNot() {
        func tickers(soldBack back: Int) -> [String: String] {
            InvestmentBackfill.tickersNeedingPrices(Ledger(accounts: [acct], securities: [fund, sold], holdings: [holding()],
                                                           investmentTxns: [trade("1", back, "s", qty: -4, price: 50)]), today: today)
        }
        #expect(tickers(soldBack: 731) == ["f": "FND"])
        #expect(tickers(soldBack: 700) == ["f": "FND", "s": "SLD"])
    }

    // MARK: Named for the screens

    func ledger(_ accounts: [Account], holdings: [Holding] = [], snapshots: [BalanceSnapshot] = []) -> Ledger {
        Ledger(accounts: accounts, securities: [fund, sold], holdings: holdings, snapshots: snapshots)
    }

    @Test func theAccountAndReasonAreNamedLatestFirst() {
        var ira = acct
        (ira.id, ira.name) = ("ira", "Harbor IRA")
        var left = acct
        (left.id, left.name, left.includeInNetWorth) = ("out", "Left out", false)
        let snapshots = [live(5, 100_000), live(0, 100_000), NWFixture.snap("ira", d(50), 40_000, .statement),
                         NWFixture.snap("ira", d(3), 40_000), NWFixture.snap("ira", d(0), 40_000), NWFixture.snap("out", d(1), 1)]
        let ledger = ledger([acct, ira, left], holdings: [holding()], snapshots: snapshots)
        let cash = Dictionary(uniqueKeysWithValues: DayRange(d(80), today).days.map { ($0, Cents(0)) })
        func gaps(_ prices: MarketPrices) -> [InvestmentHistoryGap] {
            let from = InvestmentBackfill.windowStart(cashStart: d(80), anchors: snapshots, today: today)
            let days = NetWorthSeries.build(cash: cash, accounts: ledger.accounts, investmentSnapshots: snapshots.filter { $0.source == .live },
                                            backfill: InvestmentBackfill.rebuild(ledger, prices: prices, from: from, today: today), today: today)
            return Insights(ledger: ledger, netWorthDays: days, today: today, prices: prices).investmentGaps
        }
        let iraGap = InvestmentHistoryGap(accountID: "ira", accountName: "Harbor IRA",
                                          estimate: InvestmentEstimate(stretch: HistoryStretch(from: nil, through: d(4)), reason: .noHoldings))
        #expect(gaps(MarketPrices(bySecurity: ["f": flat(100)])) == [iraGap])
        #expect(gaps(MarketPrices()) == [iraGap, InvestmentHistoryGap(accountID: "inv", accountName: "Harbor Brokerage",
            estimate: InvestmentEstimate(stretch: HistoryStretch(from: nil, through: d(6)), reason: .noPrices(["Total Fund"])))])
    }

    @Test func reasonsReadPlainly() {
        func words(_ reason: InvestmentEstimate.Reason, pricesOn: Bool = true) -> String {
            InvestmentHistoryGap(accountID: "inv", accountName: "Harbor Brokerage",
                                 estimate: InvestmentEstimate(stretch: HistoryStretch(from: nil, through: d(1)), reason: reason)).cause(pricesOn: pricesOn)
        }
        #expect(words(.doesNotMatch) == "Harbor Brokerage doesn't match a balance it reported")
        #expect(words(.noHoldings) == "Harbor Brokerage doesn't list its holdings")
        #expect(words(.noPrices(["Total Fund"])) == "no usable price for Total Fund in Harbor Brokerage")
        #expect(words(.noPrices(["A", "B"])) == "no usable prices for A and B in Harbor Brokerage")
        #expect(words(.noPrices(["A", "B", "C", "D"])) == "no usable prices for A and 3 other funds in Harbor Brokerage")
        #expect(words(.noPrices(["A"]), pricesOn: false) == "fund prices for Harbor Brokerage aren't looked up (Settings)")
    }
}
