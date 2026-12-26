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

    // MARK: Splits

    /// Shares a split (or a row the bank files as something else) added, without money or a price.
    func split(_ back: Int, _ qty: Decimal, _ sid: String = "f", subtype: String = "split") -> InvestmentTxn {
        InvestmentTxn(id: "\(subtype)\(back)", accountID: "inv", securityID: sid, day: d(back), type: "transfer", subtype: subtype,
                      quantity: qty, price: 0, amountCents: 0)
    }
    /// `qty` shares of the fund held today, whose closes never moved from `close`. Trades at the market price only turn
    /// cash into shares and back, so the account was worth the same every day.
    func steady(_ qty: Decimal, at close: Decimal, _ txns: [InvestmentTxn]) -> (r: InvestmentBackfillResult, worth: Cents) {
        let worth = Cents(NSDecimalNumber(decimal: qty * close * 100).doubleValue.rounded())
        let r = run([holding(qty: qty, price: close, value: worth)], txns: txns, anchors: [live(0, worth)],
                    prices: ["f": flat(NSDecimalNumber(decimal: close).doubleValue)])
        return (r, worth)
    }
    let maySplit = InvestmentEstimate.Reason.mayHaveSplit(["Total Fund"])

    /// Bought and partly sold before a 10-for-1 split: the closes are in the new shares, the trades in the old.
    @Test func tradesBeforeASplitCountInTodaysShares() {
        let (r, worth) = steady(60, at: 95, [trade("b", 60, "f", qty: 10, price: 950), trade("s", 50, "f", qty: -4, price: 950), split(40, 54)])
        #expect(estimated(r) == [] && r.estimate == nil)
        #expect(Set(r.values.values) == [worth])
    }

    @Test func tradesBeforeAReverseSplitCountInTodaysShares() {
        let (r, worth) = steady(10, at: 100, [trade("b", 60, "f", qty: 100, price: 10), split(40, -90)])
        #expect(estimated(r) == [] && r.estimate == nil)
        #expect(Set(r.values.values) == [worth])
    }

    /// 2-for-1, then 10-for-1, with a purchase before, between and after them.
    @Test func eachSplitCountsForTheTradesBeforeIt() {
        let (r, worth) = steady(41, at: 95, [trade("a", 80, "f", qty: 1, price: 1_900), split(70, 1), trade("b", 50, "f", qty: 2, price: 950),
                                             split(40, 36), trade("c", 20, "f", qty: 1, price: 95)])
        #expect(estimated(r) == [])
        #expect(Set(r.values.values) == [worth])
    }

    /// The split's row can post a few days late, after trades already in the new shares.
    @Test func aTradeAtTheNewPriceBeforeTheSplitsRowIsInNewShares() {
        let (r, worth) = steady(105, at: 95, [trade("a", 60, "f", qty: 10, price: 950), trade("b", 42, "f", qty: 5, price: 95), split(40, 90)])
        #expect(estimated(r) == [])
        #expect(Set(r.values.values) == [worth])
    }

    /// The bank lists no split. The price says there may have been one, so the count is only certain back to that trade.
    /// What it cost still says about how many of today's shares it was.
    @Test func aSplitTheBankDoesNotListLeavesEarlierDaysEstimated() {
        for (qty, close, bought) in [(100, 95, trade("b", 60, "f", qty: 10, price: 950)), (10, 100, trade("b", 60, "f", qty: 100, price: 10)),
                                     (40, 95, trade("b", 60, "f", qty: -10, price: 950))] as [(Decimal, Decimal, InvestmentTxn)] {
            let (r, worth) = steady(qty, at: close, [bought])
            #expect(estimated(r) == Array(61...100))
            #expect(r.estimate == InvestmentEstimate(stretch: HistoryStretch(from: nil, through: d(61)), reason: maySplit))
            #expect(Set(r.values.values) == [worth])
        }
    }

    /// 1,000 shares held and 100 more bought at a tenth of the close: 110 are held after a 1-for-10 reverse split, so
    /// the share count alone doesn't give it away.
    @Test func aPurchaseFarBelowTheCloseMayComeBeforeAReverseSplit() {
        let (r, worth) = steady(110, at: 100, [trade("b", 60, "f", qty: 100, price: 10)])
        #expect(estimated(r) == Array(61...100))
        #expect(r.estimate?.reason == maySplit)
        #expect(r.values[d(70)] == worth)
    }

    /// Two purchases of 50 make 50 after a 1-for-2 reverse split: the later one seems to have bought all there is.
    @Test func equalPurchasesBeforeAReverseSplitAreNotDiscounts() {
        let (r, worth) = steady(50, at: 100, [trade("a", 80, "f", qty: 50, price: 50), trade("b", 60, "f", qty: 50, price: 50)])
        #expect(estimated(r) == Array(61...100))
        #expect(Set(r.values.values) == [worth])
    }

    /// Weeks before a split was listed, a price near today's is a deep discount or a mistake, not a late row.
    @Test func aTradeLongBeforeASplitIsNotInNewShares() {
        let half = steady(200, at: 95, [trade("b", 60, "f", qty: 50, price: 95), split(40, 100)])
        #expect(estimated(half.r) == Array(61...100))
        // 30% off, before a 3-for-2 split.
        let third = steady(150, at: 100, [trade("b", 60, "f", qty: 20, price: 105), split(40, 50)])
        #expect(estimated(third.r) == [])
        #expect(third.r.values[d(70)] == 1_410_000)
    }

    /// Around the day its row carries, a trade can be on either side of the split. The price says which.
    @Test func tradesAroundASplitsDayAreToldApartByTheirPrice() {
        // Bought the day before, settled the day after.
        let settled = steady(100, at: 95, [trade("b", 39, "f", qty: 10, price: 950), split(40, 90)])
        // On the day itself, in new shares at an employee's price, with an older trade in the old ones.
        let sameDay = steady(110, at: 100, [trade("a", 60, "f", qty: 10, price: 1_000), trade("b", 40, "f", qty: 10, price: 85), split(40, 90)])
        // Just after a 3-for-2 split.
        let after = steady(170, at: 100, [trade("a", 60, "f", qty: 100, price: 150), split(40, 50), trade("b", 38, "f", qty: 20, price: 100)])
        #expect(estimated(settled.r) == [] && estimated(sameDay.r) == [] && estimated(after.r) == [])
        #expect(Set(settled.r.values.values) == [settled.worth] && Set(after.r.values.values) == [after.worth])
        #expect(sameDay.r.values[d(50)] == 1_000_000 + 85_000 && sameDay.r.values[d(70)] == 1_085_000)
    }

    /// A split that adds a tenth is within the prices' own noise, so no trade can confirm it.
    @Test func aSplitTooSmallToConfirmIsNotCertain() {
        let (r, _) = steady(110, at: 100, [trade("b", 60, "f", qty: 20, price: 110), split(40, 10)])
        #expect(estimated(r) == Array(61...100))
        #expect(r.estimate?.reason == maySplit)
    }

    /// Plaid doesn't say what a split's quantity counts. If it's the new total, or the ratio, the price won't agree.
    @Test func aSplitRowThePriceDisagreesWithIsNotUsed() {
        for quantity in [100, 10, 0] as [Decimal] {
            let (r, worth) = steady(100, at: 95, [trade("b", 60, "f", qty: 10, price: 950), split(40, quantity)])
            #expect(estimated(r) == Array(61...100))
            #expect(r.estimate?.reason == maySplit)
            #expect(Set(r.values.values) == [worth])
        }
    }

    /// Without a price nothing says which shares a trade before a split was in.
    @Test func aTradeWithoutAPriceBeforeASplitIsNotCertain() {
        let moved = InvestmentTxn(id: "m", accountID: "inv", securityID: "f", day: d(60), type: "transfer", subtype: "transfer",
                                  quantity: 4, price: 0, amountCents: 0)
        let (r, worth) = steady(100, at: 95, [moved, split(40, 90)])
        #expect(estimated(r) == Array(61...100))
        #expect(r.estimate?.reason == maySplit)
        #expect(r.values[d(60)] == worth && r.values[d(70)] == 570_000)
        // No sign of a split: it's taken as it is.
        #expect(estimated(steady(100, at: 95, [moved]).r) == [])
        // An older trade shows there was one, on a day nobody knows.
        #expect(estimated(steady(100, at: 95, [moved, trade("b", 80, "f", qty: 5, price: 950)]).r) == Array(61...100))
    }

    /// An employee plan sells its stock below the market. That's a discount, not a split: every share counts.
    @Test func aDiscountIsNotASplit() {
        // Usual discounts, with shares already held.
        for price in [85, 60] as [Decimal] {
            let (r, _) = steady(10, at: 100, [trade("b", 60, "f", qty: 5, price: price)])
            #expect(estimated(r) == [] && r.estimate == nil)
            #expect(r.values[d(70)] == 50_000 + Cents(NSDecimalNumber(decimal: price * 500).intValue))
        }
        // A deeper one that bought all there was, or with an older trade at the market price.
        for older in [[], [trade("a", 80, "f", qty: 4, price: 100)]] {
            let (r, _) = steady(older.isEmpty ? 5 : 20, at: 100, older + [trade("b", 60, "f", qty: 5, price: 40)])
            #expect(estimated(r) == [] && r.estimate == nil)
        }
    }

    @Test func aDiscountedPurchaseBeforeASplitIsCountedInTodaysShares() {
        for (qty, close, bought, added) in [(200, 95, trade("b", 60, "f", qty: 10, price: 800), 180),
                                            (20, 100, trade("b", 60, "f", qty: 100, price: 8), -180)] as [(Decimal, Decimal, InvestmentTxn, Decimal)] {
            let (r, worth) = steady(qty, at: close, [bought, split(40, added)])
            #expect(estimated(r) == [] && r.estimate == nil)
            #expect(r.values[d(60)] == worth && r.values[d(70)] == worth / 2 + bought.amountCents)
        }
    }

    /// Plaid's date is usually the settlement's: the price can be a close from days before.
    @Test func aTradeSettledAfterTheMarketMovedFits() {
        let closes = flat(80, 0...30) + flat(100, 31...100)
        let r = run([holding(price: 80, value: 80_000)], txns: [trade("b", 30, "f", qty: 4, price: 100)], anchors: [live(0, 80_000)], prices: ["f": closes])
        #expect(estimated(r) == [] && r.estimate == nil)
    }

    /// Plaid's `split` is for forward ones, so a reverse split can come as an adjustment, which gives no cause.
    @Test func anAdjustmentCanBeASplit() {
        let cut = split(40, -90, subtype: "adjustment")
        // A trade before it settles the question.
        let confirmed = steady(10, at: 100, [trade("b", 60, "f", qty: 100, price: 10), cut])
        #expect(estimated(confirmed.r) == [])
        #expect(Set(confirmed.r.values.values) == [confirmed.worth])
        // Nothing does here.
        let alone = steady(10, at: 100, [cut])
        #expect(estimated(alone.r) == Array(41...100))
        #expect(alone.r.estimate?.reason == maySplit)
        #expect(Set(alone.r.values.values) == [alone.worth])
        // Too small to be one.
        let small = steady(10, at: 100, [split(40, 1, subtype: "adjustment")])
        #expect(estimated(small.r) == [])
        #expect(small.r.values[d(50)] == 90_000)
    }

    /// Subtypes that change the shares without saying why, so a large one may be a split.
    let withoutAReason = ["adjustment", "stock distribution"]

    /// A 10-for-1 split can be filed as 90 shares handed out.
    @Test func aStockDistributionCanBeASplit() {
        let given = split(40, 90, subtype: "stock distribution")
        let confirmed = steady(100, at: 95, [trade("b", 60, "f", qty: 10, price: 950), given])
        #expect(estimated(confirmed.r) == [] && confirmed.r.estimate == nil)
        #expect(Set(confirmed.r.values.values) == [confirmed.worth])
        let alone = steady(100, at: 95, [given])
        #expect(estimated(alone.r) == Array(41...100))
        #expect(alone.r.estimate?.reason == maySplit)
        #expect(Set(alone.r.values.values) == [alone.worth])
        // Shares moved in from elsewhere are taken as they are.
        let moved = steady(100, at: 95, [split(40, 90, subtype: "transfer")])
        #expect(estimated(moved.r) == [])
        #expect(moved.r.values[d(50)] == 95_000)
    }

    /// Everything sold, and the rounding put right or the last fraction taken away the next day or weeks later.
    @Test func closingOutAFundIsNotASplit() {
        for (left, back) in [(-0.0004, 19), (0.5, 19), (-0.0004, 5), (0.5, 5)] as [(Decimal, Int)] {
            let txns = [trade("b", 60, "s", qty: 100, price: 50), trade("s", 20, "s", qty: left - 100, price: 50),
                        split(back, -left, "s", subtype: "adjustment")]
            let r = run(txns: txns, anchors: [live(0, 100_000)], prices: ["f": flat(100), "s": flat(50)])
            #expect(estimated(r) == [] && r.estimate == nil)
            #expect(r.values[d(50)] == (left > 0 ? 102_500 : 99_998))
        }
        // A last payout was reinvested since: cents of the fund are still held, and the rounding is a large part of them.
        let r = run([holding(), holding("s", qty: 0.002, price: 50, value: 10)],
                    txns: [trade("b", 60, "s", qty: 100, price: 50), trade("s", 20, "s", qty: -100.0004, price: 50),
                           split(19, 0.0004, "s", subtype: "adjustment"), trade("r", 5, "s", qty: 0.002, price: 50)],
                    anchors: [live(0, 100_010)], prices: ["f": flat(100), "s": flat(50)])
        #expect(estimated(r) == [] && r.estimate == nil)
    }

    /// A split leaves shares on both sides of it. The first ones, as from a spin-off, came from somewhere else.
    @Test func theFirstSharesOfAFundAreNotASplit() {
        for subtype in withoutAReason {
            let (r, worth) = steady(50, at: 100, [split(40, 50, subtype: subtype)])
            #expect(estimated(r) == [] && r.estimate == nil)
            #expect(r.values[d(40)] == worth && r.values[d(50)] == 0)
        }
    }

    /// All of it sold two days after the split, so nothing is left when its row is reached.
    @Test func aSplitRightBeforeTheLastSaleIsStillFound() {
        for subtype in withoutAReason {
            let txns = [trade("b", 60, "s", qty: 10, price: 950), split(40, 90, "s", subtype: subtype), trade("s", 38, "s", qty: -100, price: 95)]
            let r = run(txns: txns, anchors: [live(0, 100_000)], prices: ["f": flat(100), "s": flat(95)])
            #expect(estimated(r) == [] && r.estimate == nil)
            #expect(Set(r.values.values) == [100_000])
        }
    }

    /// The old shares out and the new ones in, in either order.
    @Test func aSplitInTwoRowsIsOne() {
        for subtype in withoutAReason {
            for (out, into) in [(40, 39), (39, 40)] {
                for (old, new) in [(100, 10), (10, 100)] as [(Decimal, Decimal)] {
                    let (r, worth) = steady(new, at: 100, [trade("b", 60, "f", qty: old, price: 100 * new / old),
                                                           split(out, -old, subtype: subtype), split(into, new, subtype: subtype)])
                    #expect(estimated(r) == [])
                    #expect(Set(r.values.values) == [worth])
                }
            }
        }
    }

    /// A row that gives the new total, a hair off what's held, would make each old share a million of today's.
    @Test func aSplitThatLeavesNextToNothingBeforeItGivesNoRatio() {
        let moved = InvestmentTxn(id: "m", accountID: "inv", securityID: "f", day: d(60), type: "transfer", subtype: "transfer",
                                  quantity: 4, price: 0, amountCents: 0)
        let (r, _) = steady(100.0001, at: 95, [moved, split(40, 100)])
        #expect(estimated(r) == Array(61...100))
        #expect(r.values[d(70)] == 912_001)
    }

    /// An older sale at the close: nothing split since, so the shares really came in.
    @Test func sharesThatCameInAfterASaleAtTheCloseAreNotASplit() {
        for subtype in withoutAReason {
            let came = split(40, 200, subtype: subtype)
            let (r, worth) = steady(300, at: 100, [trade("s", 60, "f", qty: -20, price: 100), came])
            #expect(estimated(r) == [])
            #expect(r.values[d(40)] == worth && r.values[d(50)] == 1_000_000)
            // A purchase at that price may have been a discount before the split.
            #expect(estimated(steady(300, at: 100, [trade("b", 60, "f", qty: 100, price: 100), came]).r) == Array(41...100))
            // An even older trade at the price a split would have given says there was one.
            #expect(estimated(steady(300, at: 100, [trade("a", 80, "f", qty: 50, price: 300), trade("s", 60, "f", qty: -5, price: 100), came]).r)
                == Array(41...100))
        }
    }

    /// A rounding put right between a split and the trade before it doesn't hide what that trade says.
    @Test func aRoundingBeforeASplitChangesNothing() {
        let (r, worth) = steady(100, at: 95, [trade("b", 60, "f", qty: 10, price: 950), split(50, 0.0004, subtype: "adjustment"), split(40, 90)])
        #expect(estimated(r) == [] && r.estimate == nil)
        #expect(abs(r.values[d(70)]! - worth) < 100)
    }

    @Test func aSoldFundThatSplitIsPricedWhenTheBankListsTheSplit() {
        let txns = [trade("b", 60, "s", qty: 10, price: 950), split(40, 90, "s"), trade("s", 20, "s", qty: -100, price: 95)]
        let r = run(txns: txns, anchors: [live(0, 100_000)], prices: ["f": flat(100), "s": flat(95)])
        #expect(estimated(r) == [] && r.estimate == nil)
        #expect(r.values[d(50)] == 100_000 && r.values[d(70)] == 100_000)
    }

    /// Without prices nothing can be compared, and every day is an estimate for that reason already.
    @Test func aSplitWithoutPricesIsNamedForThePrices() {
        let r = run([holding(qty: 100, price: 95, value: 950_000)], txns: [trade("b", 60, "f", qty: 10, price: 950), split(40, 90)],
                    anchors: [live(0, 950_000)], prices: [:])
        #expect(r.estimate?.reason == .noPrices(["Total Fund"]))
    }

    // MARK: Trades that name no fund

    /// Which fund it was isn't known, so its shares can't be undone. Undoing its money alone would put $400 of cash that
    /// was never there into every earlier day.
    @Test func aTradeThatNamesNoFundLeavesEarlierDaysEstimated() {
        for row in [whole("buy", qty: 4, cents: 40_000), whole("sell", qty: -4, cents: -40_000), whole("buy", cents: 40_000)] {
            let r = run(txns: [row], anchors: steadyReadings)
            #expect(estimated(r) == Array(31...100), "\(row)")
            #expect(r.estimate == InvestmentEstimate(stretch: HistoryStretch(from: nil, through: d(31)), reason: .missingAmounts))
            #expect(Set(r.values.values) == [100_000], "\(row)")
        }
    }

    /// Money that came with them is still undone.
    @Test func sharesOfAnUnnamedFundThatMoveInLeaveEarlierDaysEstimated() {
        let inKind = run(txns: [whole("transfer", "transfer", qty: 4)], anchors: steadyReadings)
        #expect(estimated(inKind) == Array(31...100) && inKind.estimate?.reason == .missingAmounts)
        #expect(Set(inKind.values.values) == [100_000])
        let valued = run(txns: [whole("transfer", "transfer", qty: 4, cents: -40_000)], anchors: steadyReadings)
        #expect(estimated(valued) == Array(31...100))
        #expect(valued.values[d(30)] == 100_000 && valued.values[d(31)] == 60_000)
        #expect(estimated(run(txns: [whole("transfer", "split", qty: 4)], anchors: steadyReadings)) == Array(31...100))
        #expect(estimated(run(txns: [whole("fee", "adjustment", qty: 4)], anchors: steadyReadings)) == Array(31...100))
    }

    /// Money has no fund to name, whether or not the bank counts its units.
    @Test func moneyWithoutAFundIsCertain() {
        for row in [whole("cash", "deposit", cents: -40_000), whole("cash", "deposit", qty: 400, cents: -40_000),
                    whole("transfer", "transfer", cents: -40_000), whole("transfer", "transfer", qty: 400, cents: -40_000)] {
            let r = run(txns: [row], anchors: steadyReadings)
            #expect(estimated(r) == [] && r.estimate == nil, "\(row)")
            #expect(r.values[d(31)] == 60_000, "\(row)")
        }
        #expect(estimated(run(txns: [whole("fee", "account fee", qty: 1, cents: 500), whole("buy")], anchors: steadyReadings)) == [])
    }

    // MARK: Amounts the bank leaves out

    /// A row with nothing missing but the fund's name.
    func whole(_ type: String, _ subtype: String? = nil, qty: Decimal = 0, cents: Cents = 0) -> InvestmentTxn {
        InvestmentTxn(id: "\(type)30", accountID: "inv", day: d(30), type: type, subtype: subtype, quantity: qty, price: 0, amountCents: cents)
    }

    /// A row without its shares or its amount, which are 0 here.
    func partial(_ back: Int, _ type: String, _ subtype: String? = nil, _ sid: String? = "f", qty: Decimal = 0, cents: Cents = 0) -> InvestmentTxn {
        InvestmentTxn(id: "\(type)\(back)", accountID: "inv", securityID: sid, day: d(back), type: type, subtype: subtype, quantity: qty,
                      price: 0, amountCents: cents, incomplete: true)
    }
    func unknown(_ sid: String, qty: Decimal = 0, price: Decimal = 0, value: Cents = 0) -> Holding {
        Holding(accountID: "inv", securityID: sid, quantity: qty, price: price, valueCents: value, incomplete: true)
    }
    let steadyReadings = [5, 0].map { NWFixture.snap("inv", DayKey(2026, 12, 25).adding(days: -$0), 100_000) }

    /// How much of the account was the fund before it isn't known. Its value the day before is the best guess: a trade
    /// only turns cash into shares and back.
    @Test func aTradeWithoutItsSharesOrAmountLeavesEarlierDaysEstimated() {
        for row in [partial(30, "buy", cents: 40_000), partial(30, "buy", qty: 4), partial(30, "sell", cents: -40_000),
                    partial(30, "sell", qty: -4), partial(30, "", cents: 40_000), partial(30, "buy")] {
            let r = run(txns: [row], anchors: steadyReadings)
            #expect(estimated(r) == Array(31...100))
            #expect(r.estimate == InvestmentEstimate(stretch: HistoryStretch(from: nil, through: d(31)), reason: .missingAmounts))
            #expect(Set(r.values.values) == [100_000])
        }
    }

    @Test func theLatestMissingAmountIsWhereCertaintyEnds() {
        let r = run(txns: [partial(60, "buy", cents: 40_000), partial(20, "sell", cents: -1_000)], anchors: steadyReadings)
        #expect(estimated(r) == Array(21...100))
    }

    @Test func moneyMovedByAnUnknownAmountLeavesEarlierDaysEstimated() {
        let r = run(txns: [partial(30, "cash", "deposit", nil)], anchors: steadyReadings)
        #expect(estimated(r) == Array(31...100))
        #expect(r.estimate?.reason == .missingAmounts)
    }

    /// What the bank did say still counts: four shares came in, for an amount it left out.
    @Test func theKnownHalfOfATransferIsStillUndone() {
        let r = run(txns: [partial(30, "transfer", "transfer", qty: 4)], anchors: steadyReadings)
        #expect(estimated(r) == Array(31...100))
        #expect(r.values[d(30)] == 100_000 && r.values[d(31)] == 60_000)
    }

    /// Money swept into a cash fund stays in the account's cash, however much it was.
    @Test func aCashFundsPurchaseIsCertainWithoutItsShares() {
        let sweep = Security(id: "c", ticker: "CUR:USD", name: "Cash", type: "cash")
        let cash = Holding(accountID: "inv", securityID: "c", quantity: 0, price: 0, valueCents: 50_000)
        let r = run([holding(qty: 5, value: 50_000), cash], txns: [partial(30, "buy", nil, "c", cents: 20_000), partial(40, "sell", nil, "c")],
                    anchors: steadyReadings, securities: [fund, sweep])
        #expect(estimated(r) == [] && r.estimate == nil)
        #expect(Set(r.values.values) == [100_000])
    }

    /// A split's row moves no value, and the trades before it say how many shares it was.
    @Test func aSplitWithoutItsSharesIsLeftToThePrices() {
        let r = run(txns: [partial(30, "transfer", "split")], anchors: steadyReadings)
        #expect(estimated(r) == [])
        let traded = run(txns: [partial(30, "transfer", "split"), trade("b", 50, "f", qty: 1, price: 1_000)], anchors: steadyReadings)
        #expect(estimated(traded) == Array(51...100))
        #expect(traded.estimate?.reason == maySplit)
    }

    /// The fund counts at today's value on days nobody can price, and its trades are left alone.
    @Test func aHoldingWithoutItsSharesMakesEveryDayAnEstimate() {
        let r = run([holding(qty: 5, value: 50_000), unknown("s", value: 50_000)], txns: [trade("b", 30, "s", qty: 2, price: 100)],
                    anchors: steadyReadings, prices: ["f": flat(100), "s": flat(100)])
        #expect(estimated(r) == Array(1...4) + Array(6...100))   // all but the readings
        #expect(r.estimate?.reason == .missingAmounts)
        #expect(Set(r.values.values) == [100_000])
    }

    /// Its worth isn't needed: the shares and that day's price give it.
    @Test func aHoldingWithoutAValueIsStillPricedByItsShares() {
        let r = run([unknown("f", qty: 10)], anchors: steadyReadings)
        #expect(estimated(r) == [] && r.estimate == nil)
        #expect(r.values[d(50)] == 100_000)
    }

    @Test func cashWithoutAValueMakesEveryDayAnEstimate() {
        let sweep = Security(id: "c", ticker: "CUR:USD", name: "Cash", type: "cash")
        let r = run([holding(), unknown("c")], anchors: steadyReadings, securities: [fund, sweep])
        #expect(estimated(r) == Array(1...4) + Array(6...100))
        #expect(r.estimate?.reason == .missingAmounts)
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
        #expect(words(.missingAmounts) == "Harbor Brokerage left out some shares, amounts or fund names")
        #expect(words(.mayHaveSplit(["Total Fund"])) == "Total Fund in Harbor Brokerage may have split, so its earlier share count is a guess")
        #expect(words(.mayHaveSplit(["A", "B"])) == "A and B in Harbor Brokerage may have split, so their earlier share counts are a guess")
    }
}
