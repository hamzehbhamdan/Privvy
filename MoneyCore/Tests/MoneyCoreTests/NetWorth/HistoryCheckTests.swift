import Foundation
import Testing
@testable import MoneyCore

@Suite struct HistoryCheckTests {
    typealias F = NWFixture
    let today = F.today
    let checkedAt = Date(timeIntervalSince1970: 1_800_000_000)
    let bank = F.account("bank", current: 238_500)

    /// True history: $500 opening, then rows below. End-of-day truth is 2500.00 (Nov 5), 2470.00 (Nov 10),
    /// 2420.00 (Nov 20), 2410.00 (Nov 28), 2385.00 (Dec 2 onward).
    let allTxns = [
        NWFixture.txn("t1", "bank", DayKey(2026, 11, 5), -200_000),
        NWFixture.txn("t2", "bank", DayKey(2026, 11, 10), 3_000),
        NWFixture.txn("t3", "bank", DayKey(2026, 11, 20), 5_000),
        NWFixture.txn("t4", "bank", DayKey(2026, 11, 28), 1_000),
        NWFixture.txn("t5", "bank", DayKey(2026, 12, 2), 2_500),
    ]

    var truthAnchors: [BalanceSnapshot] {
        [F.snap("bank", DayKey(2026, 11, 8), 250_000),
         F.snap("bank", DayKey(2026, 11, 15), 247_000),
         F.snap("bank", DayKey(2026, 11, 25), 242_000)]
    }

    func outcome(_ txns: [Transaction], anchors: [BalanceSnapshot]) -> HistoryCheckOutcome {
        let h = HistoryRebuild.rebuild(account: bank, transactions: txns, today: today)
        return HistoryCheck.evaluate(account: bank, history: h, anchors: anchors, today: today, checkedAt: checkedAt)
    }

    @Test func completeHistoryIsVerified() {
        let o = outcome(allTxns, anchors: truthAnchors)
        #expect(o.status == .verified)
        #expect(o.reliableFrom == nil)
        #expect(o.largestDiff == 0)
        #expect(o.results.count == 3)
        #expect(o.results.map(\.day) == [DayKey(2026, 11, 8), DayKey(2026, 11, 15), DayKey(2026, 11, 25)])
        #expect(o.results.allSatisfy { $0.checkedAt == checkedAt && $0.anchorSource == .live })
    }

    @Test func missingTransactionMidHistoryIsDriftWithReliableFrom() {
        let missing = allTxns.filter { $0.id != "t3" } // the Nov 20 row never arrived
        let o = outcome(missing, anchors: truthAnchors)
        #expect(o.status == .drift)
        // Nov 25 still matches; Nov 15 and Nov 8 are off by $50. Latest failing anchor: Nov 15.
        #expect(o.reliableFrom == DayKey(2026, 11, 16))
        #expect(o.largestDiff == 5_000)
        let failing = o.results.filter { abs($0.diffCents) > 100 }
        #expect(failing.map(\.day) == [DayKey(2026, 11, 8), DayKey(2026, 11, 15)])
        #expect(failing.allSatisfy { $0.diffCents == -5_000 })
    }

    @Test func toleranceIsInclusiveAtOneDollar() {
        let edge = [F.snap("bank", DayKey(2026, 11, 25), 242_100)]
        #expect(outcome(allTxns, anchors: edge).status == .verified)
        let over = [F.snap("bank", DayKey(2026, 11, 25), 242_101)]
        let o = outcome(allTxns, anchors: over)
        #expect(o.status == .drift)
        #expect(o.reliableFrom == DayKey(2026, 11, 26))
    }

    @Test func insufficientWithoutAnAnchorAtLeastSevenDaysOld() {
        #expect(outcome(allTxns, anchors: []).status == .insufficient)
        let recent = [F.snap("bank", DayKey(2026, 12, 3), 238_500)]
        #expect(outcome(allTxns, anchors: recent).status == .insufficient)
        let sevenDays = [F.snap("bank", DayKey(2026, 11, 29), 241_000)]
        #expect(outcome(allTxns, anchors: sevenDays).status == .verified)
    }

    @Test func recentFailingAnchorIsStillDrift() {
        let o = outcome(allTxns, anchors: [F.snap("bank", DayKey(2026, 12, 4), 999_999)])
        #expect(o.status == .drift)
        #expect(o.reliableFrom == DayKey(2026, 12, 5))
    }

    @Test func ignoresAnchorsOutsideCoverageTodayOtherAccountsAndNonAnchorSources() {
        let anchors = truthAnchors + [
            F.snap("bank", DayKey(2026, 11, 1), 1),                   // before coverage
            F.snap("bank", today, 1),                                  // today's
            F.snap("other", DayKey(2026, 11, 15), 1),                  // other account
            F.snap("bank", DayKey(2026, 11, 15), 1, .rebuilt),         // not an anchor source
            F.snap("bank", DayKey(2026, 11, 15), 1, .carried),
        ]
        let o = outcome(allTxns, anchors: anchors)
        #expect(o.status == .verified)
        #expect(o.results.count == 3)
    }

    @Test func statementAndAssetsAnchorsAreUsed() {
        let anchors = [F.snap("bank", DayKey(2026, 11, 15), 247_000, .statement),
                       F.snap("bank", DayKey(2026, 11, 8), 250_000, .assets)]
        let o = outcome(allTxns, anchors: anchors)
        #expect(o.status == .verified)
        #expect(Set(o.results.map(\.anchorSource)) == [.statement, .assets])
    }

    @Test func cardStatementAnchorFromLiability() {
        let full = Liability(accountID: "card", statementCents: 123_45, statementDay: DayKey(2026, 11, 20))
        let anchor = HistoryCheck.statementAnchor(for: full)
        #expect(anchor == BalanceSnapshot(accountID: "card", day: DayKey(2026, 11, 20), balanceCents: 12_345, source: .statement))
        #expect(HistoryCheck.statementAnchor(for: Liability(accountID: "card", statementCents: 5)) == nil)
        #expect(HistoryCheck.statementAnchor(for: Liability(accountID: "card", statementDay: DayKey(2026, 11, 20))) == nil)
    }

    @Test func cardHistoryChecksAgainstStatement() {
        let card = F.account("card", .credit, current: 20_000)
        let txns = [F.txn("c1", "card", DayKey(2026, 11, 22), -20_000),  // payment
                    F.txn("c2", "card", DayKey(2026, 11, 25), 5_000),    // purchases
                    F.txn("c3", "card", DayKey(2026, 11, 26), 15_000),
                    F.txn("c0", "card", DayKey(2026, 11, 10), 30_000)]
        let h = HistoryRebuild.rebuild(account: card, transactions: txns, today: today)
        // Owed today 200.00; before the Nov 25/26 purchases it was 0; the Nov 22 payment of 200.00 means it was 200.00 on Nov 21.
        #expect(h.balances[DayKey(2026, 11, 24)] == 0)
        #expect(h.balances[DayKey(2026, 11, 21)] == 20_000)
        let stmt = HistoryCheck.statementAnchor(for: Liability(accountID: "card", statementCents: 40_000,
                                                               statementDay: DayKey(2026, 11, 21)))!
        let o = HistoryCheck.evaluate(account: card, history: h, anchors: [stmt], today: today, checkedAt: checkedAt)
        #expect(o.status == .drift)  // 400.00 statement vs 200.00 rebuilt
        #expect(o.largestDiff == 20_000)
    }

    @Test func statementDatedTheDayAfterClosingStillMatches() {
        // The statement is dated Nov 25 but closed before that day's $50 of charges: it shows what was owed on Nov 24.
        let card = F.account("card", .credit, current: 20_000)
        let txns = [F.txn("c1", "card", DayKey(2026, 11, 22), -20_000),
                    F.txn("c2", "card", DayKey(2026, 11, 25), 5_000),
                    F.txn("c3", "card", DayKey(2026, 11, 26), 15_000),
                    F.txn("c0", "card", DayKey(2026, 11, 10), 30_000)]
        let h = HistoryRebuild.rebuild(account: card, transactions: txns, today: today)
        let stmt = BalanceSnapshot(accountID: "card", day: DayKey(2026, 11, 25), balanceCents: 0, source: .statement)
        let o = HistoryCheck.evaluate(account: card, history: h, anchors: [stmt], today: today, checkedAt: checkedAt)
        #expect(o.status == .verified)
        #expect(o.results.first?.rebuiltCents == 0)
        // A live reading means that exact day, so the same number dated Nov 25 is off by $50.
        let live = BalanceSnapshot(accountID: "card", day: DayKey(2026, 11, 25), balanceCents: 0, source: .live)
        #expect(HistoryCheck.evaluate(account: card, history: h, anchors: [live], today: today, checkedAt: checkedAt).status == .drift)
    }
}

@Suite struct NetWorthHistoryGapTests {
    typealias F = NWFixture

    @Test func latestStartOrDriftWins() {
        var card = F.account("card", .credit, current: 10_000)
        card.name = "Harbor Rewards"
        var savings = F.account("savings", current: 50_000)
        savings.name = "Rainy Day Savings"
        let txns = [F.txn("a", "card", DayKey(2026, 1, 3), 1_000), F.txn("b", "savings", DayKey(2026, 2, 10), -1_000)]
        let starts = NetWorthSeries.historyGap(accounts: [card, savings], transactions: txns, today: F.today)
        #expect(starts == NetWorthHistoryGap(before: DayKey(2026, 2, 10), accountID: "savings",
                                             accountName: "Rainy Day Savings", reason: .historyStarts))
        card.historyStatus = .drift
        card.historyReliableFrom = DayKey(2026, 12, 2)
        let drift = NetWorthSeries.historyGap(accounts: [card, savings], transactions: txns, today: F.today)
        #expect(drift?.reason == .doesNotMatch && drift?.before == DayKey(2026, 12, 2) && drift?.accountName == "Harbor Rewards")
        // Accounts left out of net worth don't count.
        card.includeInNetWorth = false
        #expect(NetWorthSeries.historyGap(accounts: [card, savings], transactions: txns, today: F.today)?.accountID == "savings")
    }
}
