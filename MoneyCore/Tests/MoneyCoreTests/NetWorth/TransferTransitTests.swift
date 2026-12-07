import Testing
import Foundation
@testable import MoneyCore

/// Money moving between the user's own counted accounts never reads as a gain or loss.
@Suite struct TransferTransitTests {
    let today = NWFixture.today
    let chk = NWFixture.account("chk", .depository, current: 100_000)
    let card = NWFixture.account("card", .credit, current: 20_000)

    func leg(_ id: String, _ account: String, daysAgo: Int, _ cents: Cents, name: String = "Payment",
             category: CategoryID? = .cardPayment, user: CategoryID? = nil, primary: String? = nil,
             pending: Bool = false) -> Transaction {
        Transaction(id: id, accountID: account, day: today.adding(days: -daysAgo), amountCents: cents, name: name,
                    pfcPrimary: primary, pending: pending, categoryID: category, userCategoryID: user)
    }

    func adjust(_ accounts: [Account], _ txns: [Transaction], pairs: [String: String]? = nil) -> [DayKey: Cents] {
        let p = pairs ?? TransferMatcher.match(txns, accounts: accounts)
        return TransferTransit.adjustments(accounts: accounts, transactions: txns, categories: Category.seed,
                                           pairs: p, today: today)
    }

    // MARK: Matching

    @Test func cardPaymentFiveDaysApartIsMatchedAndSeriesIsFlat() {
        var txns = [leg("out", "chk", daysAgo: 6, 10_000), leg("in", "card", daysAgo: 1, -10_000)]
        let pairs = TransferMatcher.match(txns, accounts: [chk, card])
        #expect(pairs.count == 2)
        for i in txns.indices { txns[i].transferPairID = pairs[txns[i].id] }
        #expect(adjust([chk, card], txns, pairs: pairs).isEmpty)
        let series = CashSeries.build(accounts: [chk, card], transactions: txns, today: today)
        #expect(Set(series.values) == [80_000])
    }

    @Test func gapLimitsDependOnAccountKinds() {
        let sav = NWFixture.account("sav", .depository, current: 5_000)
        func pairCount(_ a: String, _ b: String, gap: Int, _ accts: [Account]) -> Int {
            let t = [leg("o", a, daysAgo: gap, 5_000, category: .transfer), leg("i", b, daysAgo: 0, -5_000, category: .transfer)]
            return TransferMatcher.match(t, accounts: accts).count
        }
        // A week either way: the same window money is held as on its way.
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
        #expect(adjust([chk, card], [t]).isEmpty)
    }

    // MARK: In-transit adjustment

    @Test func recentUnmatchedCardPaymentIsAdjustedThroughToday() {
        let txns = [leg("out", "chk", daysAgo: 2, 10_000)]
        let adj = adjust([chk, card], txns)
        #expect(adj == [today.adding(days: -2): 10_000, today.adding(days: -1): 10_000, today: 10_000])
        let series = CashSeries.build(accounts: [chk, card], transactions: txns, today: today)
        #expect(Set(series.values) == [90_000])   // no dip: 110k before, 100k + 10k in flight - 20k owed
    }

    @Test func headlineMatchesSeriesToday() {
        let txns = [leg("out", "chk", daysAgo: 2, 10_000)]
        let ledger = Ledger(accounts: [chk, card], transactions: txns)
        let series = CashSeries.build(accounts: [chk, card], transactions: txns, today: today)
        let insights = Insights(ledger: ledger, netWorthDays: [], today: today)
        #expect(insights.inTransitCents == 10_000)
        #expect(insights.netWorthCents == 90_000)
        #expect(insights.netWorthCents == series[today])
        #expect(insights.netWorthBreakdown().checking == 100_000)   // raw balances untouched
    }

    @Test func unmatchedAndOlderThanLagWindowIsARealOutflow() {
        #expect(adjust([chk, card], [leg("out", "chk", daysAgo: 8, 10_000)]).isEmpty)
        #expect(!adjust([chk, card], [leg("out", "chk", daysAgo: 7, 10_000)]).isEmpty)
    }

    @Test func cardCreditWithNoDebitYetIsAdjustedNegatively() {
        let adj = adjust([chk, card], [leg("in", "card", daysAgo: 1, -10_000)])
        #expect(adj == [today.adding(days: -1): -10_000, today: -10_000])
    }

    @Test func postedDebitWithPendingCardCreditAdjustsHistoryNotToday() {
        let cardPending = NWFixture.account("card", .credit, current: 10_000, pending: .yes)
        let txns = [leg("out", "chk", daysAgo: 1, 10_000),
                    leg("in", "card", daysAgo: 0, -10_000, pending: true)]
        let adj = adjust([chk, cardPending], txns)
        #expect(adj == [today.adding(days: -1): 10_000])

        // When the card's current does not include pending, today is still short of the credit.
        let cardExcl = NWFixture.account("card", .credit, current: 20_000, pending: .no)
        let adj2 = adjust([chk, cardExcl], txns)
        #expect(adj2 == [today.adding(days: -1): 10_000, today: 10_000])
    }

    @Test func pendingDebitInCheckingWhoseCurrentIncludesPendingAdjustsToday() {
        let chkPending = NWFixture.account("chk", .depository, current: 90_000, pending: .yes)
        let txns = [leg("out", "chk", daysAgo: 0, 10_000, pending: true)]
        #expect(adjust([chkPending, card], txns) == [today: 10_000])
        // Not included in current: nothing to cancel.
        #expect(adjust([chk, card], txns).isEmpty)
    }

    @Test func transferToExcludedAccountIsNotAdjusted() {
        let sav = NWFixture.account("sav", .depository, current: 5_000, include: false)
        let txns = [leg("out", "chk", daysAgo: 1, 10_000, name: "Transfer to savings", category: .transfer)]
        #expect(adjust([chk, sav, card], txns).isEmpty)
        // Hidden but still counted in net worth: it takes part like any other counted account.
        let hidden = Account(id: "sav", itemID: "i", name: "sav", kind: .depository, currentCents: 5_000, isHidden: true)
        #expect(adjust([chk, hidden], txns) == [today.adding(days: -1): 10_000, today: 10_000])
        let back = [leg("o", "chk", daysAgo: 3, 10_000, name: "Transfer to savings", category: .transfer),
                    leg("i", "sav", daysAgo: 2, -10_000, name: "Transfer from checking", category: .transfer)]
        #expect(TransferMatcher.match(back, accounts: [chk, hidden]).count == 2)
    }

    // MARK: Accounts that aren't linked

    /// A purchase long ago so the card's history covers the earlier payments.
    func cardHistory() -> Transaction { leg("buy", "card", daysAgo: 120, 2_000, name: "Grocer", category: .groceries) }

    @Test func paymentsThatNeverPairedBeforeGoSomewhereElse() {
        // Checking pays a card that isn't linked every month; the linked card is paid separately.
        var txns = [cardHistory()]
        for (i, back) in [70, 40].enumerated() {
            txns.append(leg("amex\(i)", "chk", daysAgo: back, 30_000, name: "NORTHWIND CARD EPAYMENT ACH PMT"))
            txns.append(leg("gout\(i)", "chk", daysAgo: back + 2, 10_000, name: "Granite Card Payment"))
            txns.append(leg("gin\(i)", "card", daysAgo: back, -10_000, name: "Payment Thank You"))
        }
        // This month's unlinked card payment is money gone; this month's Granite payment is on its way.
        let amex = leg("amexNow", "chk", daysAgo: 1, 30_000, name: "NORTHWIND CARD EPAYMENT ACH PMT")
        #expect(adjust([chk, card], txns + [amex]).isEmpty)
        let granite = leg("gNow", "chk", daysAgo: 1, 10_000, name: "Granite Card Payment")
        #expect(adjust([chk, card], txns + [granite]) == [today.adding(days: -1): 10_000, today: 10_000])
    }

    @Test func cardPaidFromABankThatIsNotLinked() {
        // Every earlier payment on the card came from somewhere that isn't linked.
        let txns = [cardHistory(), leg("chkOld", "chk", daysAgo: 120, 500, name: "Coffee", category: .dining),
                    leg("p1", "card", daysAgo: 60, -10_000, name: "Payment Thank You"),
                    leg("p2", "card", daysAgo: 30, -10_000, name: "Payment Thank You")]
        let now = leg("pNow", "card", daysAgo: 1, -10_000, name: "Payment Thank You")
        #expect(adjust([chk, card], txns + [now]).isEmpty)
    }

    @Test func historyOnlyCountsOnceEveryTargetHadHistory() {
        // The card's history starts after the old payment, so the old payment says nothing: wording decides.
        let txns = [leg("amexOld", "chk", daysAgo: 40, 30_000, name: "NORTHWIND CARD EPAYMENT ACH PMT"),
                    leg("buy", "card", daysAgo: 20, 2_000, name: "Grocer", category: .groceries)]
        let amex = leg("amexNow", "chk", daysAgo: 1, 30_000, name: "NORTHWIND CARD EPAYMENT ACH PMT")
        #expect(adjust([chk, card], txns + [amex]) == [today.adding(days: -1): 30_000, today: 30_000])
    }

    @Test func lastDigitsDecideWhenThereIsNoHistory() {
        var sav = NWFixture.account("sav", .depository, current: 5_000)
        sav.mask = "4821"
        var mine = chk
        mine.mask = "1111"
        func held(_ name: String) -> Bool {
            !adjust([mine, sav], [leg("o", "chk", daysAgo: 1, 10_000, name: name, category: .transfer)]).isEmpty
        }
        #expect(held("Online transfer to SAV x4821"))
        #expect(held("Online transfer from CHK 1111 to SAV ...4821"))
        // Savings somewhere else: the digits name no counted account.
        #expect(!held("Online transfer to SAV x9999"))
        #expect(!held("Online transfer from CHK 1111 to SAV x9999"))
        // Only this account's own digits: wording decides.
        #expect(held("Online transfer from CHK 1111"))
    }

    // MARK: Already in the other balance

    func reading(_ account: String, daysAgo: Int, _ cents: Cents) -> BalanceSnapshot {
        NWFixture.snap(account, today.adding(days: -daysAgo), cents, .live)
    }

    @Test func cardBalanceThatAlreadyDroppedIsNotOnItsWay() {
        // Checking paid $100 yesterday. The card reported $300 owed three days ago and $200 now, with no row yet.
        let txns = [leg("out", "chk", daysAgo: 1, 10_000)]
        let readings = [reading("card", daysAgo: 3, 30_000)]
        let adj = TransferTransit.adjustments(accounts: [chk, card], transactions: txns, categories: Category.seed,
                                              pairs: [:], today: today, readings: readings, historyWindowDays: 10)
        #expect(adj[today] == nil && adj[today.adding(days: -1)] == nil)
        #expect(adj[today.adding(days: -2)] == -10_000 && adj[today.adding(days: -10)] == -10_000)
        // The whole series is flat: $1,100 - $300 before, $1,000 - $200 after.
        let series = CashSeries.build(accounts: [chk, card], transactions: txns, today: today, windowDays: 10, readings: readings)
        #expect(Set(series.values) == [80_000])
        let insights = Insights(ledger: Ledger(accounts: [chk, card], transactions: txns, snapshots: readings), netWorthDays: [], today: today)
        #expect(insights.inTransitCents == 0 && insights.netWorthCents == 80_000)
    }

    @Test func listedPurchasesSinceTheReadingAreExplained() {
        // $300 owed three days ago, a $50 purchase two days ago, and the $100 payment already in the $250 balance.
        let card250 = NWFixture.account("card", .credit, current: 25_000)
        let txns = [leg("out", "chk", daysAgo: 1, 10_000),
                    leg("buy", "card", daysAgo: 2, 5_000, name: "Grocer", category: .groceries)]
        let adj = TransferTransit.adjustments(accounts: [chk, card250], transactions: txns, categories: Category.seed,
                                              pairs: [:], today: today, readings: [reading("card", daysAgo: 3, 30_000)],
                                              historyWindowDays: 10)
        #expect(adj[today] == nil)
    }

    @Test func cardBalanceNotYetLowerIsStillOnItsWay() {
        let card300 = NWFixture.account("card", .credit, current: 30_000)
        let adj = TransferTransit.adjustments(accounts: [chk, card300], transactions: [leg("out", "chk", daysAgo: 1, 10_000)],
                                              categories: Category.seed, pairs: [:], today: today,
                                              readings: [reading("card", daysAgo: 3, 30_000)])
        #expect(adj == [today.adding(days: -1): 10_000, today: 10_000])
    }

    @Test func maskedDigitsIgnoreDatesAndAmounts() {
        func digits(_ name: String) -> [String] { TransferKeywords.maskedDigits(leg("x", "chk", daysAgo: 0, 1, name: name)) }
        #expect(digits("Transfer to x4821") == ["4821"])
        #expect(digits("PAYMENT TO CARD ENDING IN 1177") == ["1177"])
        #expect(digits("ONLINE TRANSFER TO SAV...9032") == ["9032"])
        #expect(digits("AUTOPAY XXXXX6604") == ["6604"])
        #expect(digits("ONLINE TRANSFER 12/05/2026 REF 7788 $1500.00").isEmpty)
        #expect(digits("Max 2025 savings").isEmpty)
    }

    @Test func transferBetweenCountedBankAccountsInTransitIsAdjusted() {
        let sav = NWFixture.account("sav", .depository, current: 5_000)
        let txns = [leg("out", "chk", daysAgo: 1, 10_000, name: "Transfer to savings", category: .transfer)]
        #expect(adjust([chk, sav], txns) == [today.adding(days: -1): 10_000, today: 10_000])
    }

    @Test func paymentAppTransfersToSomeoneElseAreNotHeld() {
        let sav = NWFixture.account("sav", .depository, current: 5_000)
        for name in ["Zelle payment to Sam", "VENMO PAYMENT 1023", "Transfer to Alex", "Wire transfer to title co"] {
            let txns = [leg("out", "chk", daysAgo: 1, 10_000, name: name, category: .transfer)]
            #expect(adjust([chk, sav], txns).isEmpty, "\(name)")
        }
        // Naming the savings account's last digits is enough.
        var masked = sav
        masked.mask = "4821"
        let txns = [leg("out", "chk", daysAgo: 1, 10_000, name: "Transfer to x4821", category: .transfer)]
        #expect(adjust([chk, masked], txns) == [today.adding(days: -1): 10_000, today: 10_000])
    }

    @Test func investmentAccountsNeverTakePart() {
        let inv = NWFixture.account("inv", .investment, current: 50_000)
        let txns = [leg("out", "chk", daysAgo: 1, 10_000, category: .cardPayment)]
        #expect(adjust([chk, inv], txns).isEmpty)
    }

    // MARK: Imported rows

    @Test func descriptionMatchedImportedRowsPairAndCategorize() {
        let importedCard = Account(id: "icard", itemID: "\(Item.importPrefix)card", name: "Card", kind: .credit,
                                   currentCents: 20_000)
        let importedChk = Account(id: "ichk", itemID: "\(Item.importPrefix)chk", name: "Chk", kind: .depository,
                                  currentCents: 100_000)
        let out = leg("o", "ichk", daysAgo: 6, 10_000, name: "AUTOPAY CARD PAYMENT", category: nil)
        let inn = leg("i", "icard", daysAgo: 0, -10_000, name: "ONLINE PAYMENT THANK YOU", category: nil)
        #expect(TransferMatcher.match([out, inn], accounts: [importedChk, importedCard]).count == 2)

        let result = Categorizer.categorize([out, inn], rules: [], merchantMap: [], liabilityAccountIDs: ["icard"])
        #expect(result.assignments["o"]?.0 == .cardPayment)
        #expect(result.assignments["i"]?.0 == .cardPayment)

        let xfer = leg("x", "ichk", daysAgo: 1, 500, name: "Online transfer to sav", category: nil)
        #expect(Categorizer.categorize([xfer], rules: [], merchantMap: []).assignments["x"]?.0 == .transfer)
        // The user's own category wins, and Plaid-categorized rows are left alone.
        var mine = xfer; mine.userCategoryID = .dining
        #expect(Categorizer.categorize([mine], rules: [], merchantMap: []).assignments["x"]?.0 == .dining)
    }

    @Test func descriptionRowsInTransitAreAdjusted() {
        let out = leg("o", "chk", daysAgo: 3, 10_000, name: "Online payment to card", category: nil)
        #expect(adjust([chk, card], [out])[today] == 10_000)
    }
}
