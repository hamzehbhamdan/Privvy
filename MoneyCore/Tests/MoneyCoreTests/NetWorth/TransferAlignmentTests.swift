import Foundation
import Testing
@testable import MoneyCore

/// Money moving between the user's own accounts is lined up in past net worth once both sides have posted; nothing
/// is estimated for money still on its way, and today is the balances as reported.
@Suite struct TransferAlignmentTests {
    let today = NWFixture.today
    let chk = NWFixture.account("chk", .depository, current: 100_000)
    let card = NWFixture.account("card", .credit, current: 20_000)
    var brokerage: Account { Account(id: "brk", itemID: "i", name: "Brokerage", kind: .investment, subtype: "brokerage") }

    func leg(_ id: String, _ account: String, daysAgo: Int, _ cents: Cents, name: String = "Payment",
             category: CategoryID? = .cardPayment, user: CategoryID? = nil, pending: Bool = false) -> Transaction {
        Transaction(id: id, accountID: account, day: today.adding(days: -daysAgo), amountCents: cents, name: name,
                    pending: pending, categoryID: category, userCategoryID: user)
    }

    /// A zero-amount row a while back, so the series starts before the rows under test.
    var opening: Transaction { leg("open", "chk", daysAgo: 9, 0, name: "Opening", category: nil) }

    func deposit(_ id: String, daysAgo: Int, _ cents: Cents, subtype: String = "deposit") -> InvestmentTxn {
        InvestmentTxn(id: id, accountID: "brk", day: today.adding(days: -daysAgo), type: "cash", subtype: subtype,
                      quantity: 0, price: 0, amountCents: -cents)
    }

    // MARK: Bank and card legs

    @Test func cardPaymentFiveDaysApartIsMatchedAndSeriesIsFlat() {
        var txns = [leg("out", "chk", daysAgo: 6, 10_000), leg("in", "card", daysAgo: 1, -10_000)]
        let pairs = TransferMatcher.match(txns, accounts: [chk, card])
        #expect(pairs.count == 2)
        for i in txns.indices { txns[i].transferPairID = pairs[txns[i].id] }
        let series = CashSeries.build(accounts: [chk, card], transactions: txns, today: today)
        #expect(Set(series.values) == [80_000])
    }

    @Test func gapLimitsDependOnAccountKinds() {
        let sav = NWFixture.account("sav", .depository, current: 5_000)
        func pairCount(_ a: String, _ b: String, gap: Int, _ accts: [Account]) -> Int {
            let t = [leg("o", a, daysAgo: gap, 5_000, category: .transfer), leg("i", b, daysAgo: 0, -5_000, category: .transfer)]
            return TransferMatcher.match(t, accounts: accts).count
        }
        #expect(pairCount("chk", "sav", gap: 7, [chk, sav]) == 2)
        #expect(pairCount("chk", "sav", gap: 8, [chk, sav]) == 0)
        #expect(pairCount("chk", "card", gap: 7, [chk, card]) == 2)
        #expect(pairCount("chk", "card", gap: 8, [chk, card]) == 0)
    }

    @Test func userCategorizedNonTransferIsNeverTransferLike() {
        let t = leg("a", "chk", daysAgo: 1, 10_000, name: "Payment thank you", category: nil, user: .dining)
        #expect(!TransferMatcher.isTransferLike(t))
        let untouched = leg("b", "chk", daysAgo: 1, 10_000, name: "Payment thank you", category: nil)
        #expect(TransferMatcher.isTransferLike(untouched))
    }

    @Test func aPaymentWhoseOtherSideHasntPostedIsNotEstimated() {
        // Left checking two days ago; the card hasn't shown it. Nothing is held as on its way.
        let txns = [opening, leg("out", "chk", daysAgo: 2, 10_000)]
        let series = CashSeries.build(accounts: [chk, card], transactions: txns, today: today)
        #expect(series[today.adding(days: -3)] == 90_000)
        #expect(series[today.adding(days: -2)] == 80_000)
        #expect(series[today] == 80_000)
        let insights = Insights(ledger: Ledger(accounts: [chk, card], transactions: txns), netWorthDays: [], today: today)
        #expect(insights.netWorthCents == 80_000)
        #expect(NetWorthParts.build(insights).totalCents == 80_000)
    }

    @Test func onceTheOtherSidePostsThePastIsFlat() {
        var txns = [leg("out", "chk", daysAgo: 4, 10_000), leg("in", "card", daysAgo: 1, -10_000)]
        let pairs = TransferMatcher.match(txns, accounts: [chk, card])
        for i in txns.indices { txns[i].transferPairID = pairs[txns[i].id] }
        let series = CashSeries.build(accounts: [chk, card], transactions: txns, today: today, windowDays: 10)
        #expect(Set(series.values) == [80_000])
    }

    // MARK: Bank and investment legs

    @Test func aDepositThatReachesTheBrokerageLaterIsLinedUp() {
        let out = leg("out", "chk", daysAgo: 5, 50_000, name: "Transfer to brokerage", category: .transfer)
        let adj = TransferAlignment.investmentLegs(accounts: [chk, brokerage], transactions: [out],
                                                   investmentTxns: [deposit("d", daysAgo: 3, 50_000)], today: today)
        #expect(adj == [today.adding(days: -5): 50_000, today.adding(days: -4): 50_000])
        let series = CashSeries.build(accounts: [chk, brokerage], transactions: [out], today: today, windowDays: 10,
                                      investmentTxns: [deposit("d", daysAgo: 3, 50_000)])
        // Cash stays at 150k until the brokerage shows the deposit, then 100k.
        #expect(series[today.adding(days: -4)] == 150_000)
        #expect(series[today.adding(days: -3)] == 100_000)
    }

    @Test func aWithdrawalThatReachesTheBankLaterIsLinedUp() {
        let into = leg("in", "chk", daysAgo: 1, -20_000, name: "Brokerage withdrawal", category: .transfer)
        let w = InvestmentTxn(id: "w", accountID: "brk", day: today.adding(days: -3), type: "cash", subtype: "withdrawal",
                              quantity: 0, price: 0, amountCents: 20_000)
        let adj = TransferAlignment.investmentLegs(accounts: [chk, brokerage], transactions: [into], investmentTxns: [w],
                                                   today: today)
        #expect(adj == [today.adding(days: -3): 20_000, today.adding(days: -2): 20_000])
    }

    @Test func onlyExactAmountsWithinAWeekAndCountedAccountsPair() {
        let out = leg("out", "chk", daysAgo: 9, 50_000, name: "Transfer to brokerage", category: .transfer)
        #expect(TransferAlignment.investmentLegs(accounts: [chk, brokerage], transactions: [out],
                                                 investmentTxns: [deposit("d", daysAgo: 1, 50_000)], today: today).isEmpty)
        #expect(TransferAlignment.investmentLegs(accounts: [chk, brokerage], transactions: [out],
                                                 investmentTxns: [deposit("d", daysAgo: 8, 49_000)], today: today).isEmpty)
        var excluded = brokerage
        excluded.includeInNetWorth = false
        #expect(TransferAlignment.investmentLegs(accounts: [chk, excluded], transactions: [out],
                                                 investmentTxns: [deposit("d", daysAgo: 8, 50_000)], today: today).isEmpty)
        // A dividend isn't money moved in.
        let dividend = InvestmentTxn(id: "dv", accountID: "brk", day: today.adding(days: -8), type: "cash",
                                     subtype: "dividend", quantity: 0, price: 0, amountCents: -50_000)
        #expect(TransferAlignment.investmentLegs(accounts: [chk, brokerage], transactions: [out],
                                                 investmentTxns: [dividend], today: today).isEmpty)
    }

    @Test func todayIsNeverAdjusted() {
        let out = leg("out", "chk", daysAgo: 0, 50_000, name: "Transfer to brokerage", category: .transfer)
        let series = CashSeries.build(accounts: [chk, brokerage], transactions: [opening, out], today: today, windowDays: 10,
                                      investmentTxns: [deposit("d", daysAgo: 2, 50_000)])
        #expect(series[today] == 100_000)
        #expect(series[today.adding(days: -2)] == 100_000)   // the brokerage had it first; cash lined up with it
        #expect(series[today.adding(days: -3)] == 150_000)
    }
}
