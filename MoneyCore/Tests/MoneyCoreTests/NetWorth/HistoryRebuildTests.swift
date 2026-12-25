import Testing
@testable import MoneyCore

@Suite struct HistoryRebuildTests {
    typealias F = NWFixture
    let today = F.today

    /// Bank ends at $3,000.00; a $1,000 deposit on Dec 4, $50 spent Dec 3, $20 spent Dec 6.
    var bankTxns: [Transaction] {
        [F.txn("a", "bank", DayKey(2026, 12, 3), 5_000),
         F.txn("b", "bank", DayKey(2026, 12, 4), -100_000),
         F.txn("c", "bank", DayKey(2026, 12, 6), 2_000)]
    }

    @Test func bankReverseWalkKnownBalances() {
        let bank = F.account("bank", current: 300_000)
        let h = HistoryRebuild.rebuild(account: bank, transactions: bankTxns, today: today)
        #expect(h.balances[DayKey(2026, 12, 6)] == 300_000)
        #expect(h.balances[DayKey(2026, 12, 5)] == 302_000)
        #expect(h.balances[DayKey(2026, 12, 4)] == 302_000)
        // Before the deposit: 3020.00 - 1000.00 ... walk back: B(d-1) = B(d) + amount(d), amount(Dec 4) = -1000.00.
        #expect(h.balances[DayKey(2026, 12, 3)] == 202_000)
        #expect(h.coverageStart == DayKey(2026, 12, 3))
        #expect(h.balances[DayKey(2026, 12, 2)] == nil)
        #expect(h.balances.count == 4)
        #expect(h.postedOnlyToday == 300_000)
    }

    @Test func cardSignsOwedGoesBackDown() {
        // Owed $500 today; $10 purchase today, $200 payment on Dec 5.
        let card = F.account("card", .credit, current: 50_000)
        let txns = [F.txn("p", "card", DayKey(2026, 12, 6), 1_000),
                    F.txn("pay", "card", DayKey(2026, 12, 5), -20_000)]
        let h = HistoryRebuild.rebuild(account: card, transactions: txns, today: today)
        #expect(h.balances[DayKey(2026, 12, 6)] == 50_000)
        #expect(h.balances[DayKey(2026, 12, 5)] == 49_000)  // before today's purchase
        #expect(h.coverageStart == DayKey(2026, 12, 5))
        #expect(h.balances[DayKey(2026, 12, 4)] == nil)
    }

    @Test func pendingExcludedAndIncludedStartBalances() {
        let pendingRow = F.txn("pend", "bank", DayKey(2026, 12, 6), 4_000, pending: true)
        let txns = bankTxns + [pendingRow]
        let bank = F.account("bank", current: 300_000)
        let excluded = HistoryRebuild.rebuild(account: bank, transactions: txns, today: today, startBalanceOverride: .no)
        #expect(excluded.postedOnlyToday == 300_000)
        let unknown = HistoryRebuild.rebuild(account: bank, transactions: txns, today: today, startBalanceOverride: .unknown)
        #expect(unknown.postedOnlyToday == 300_000)
        let included = HistoryRebuild.rebuild(account: bank, transactions: txns, today: today, startBalanceOverride: .yes)
        #expect(included.postedOnlyToday == 304_000)   // bank: current + pending
        #expect(included.balances[DayKey(2026, 12, 5)] == 306_000)

        // The account's own setting is used when there is no override.
        let setYes = F.account("bank", current: 300_000, pending: .yes)
        #expect(HistoryRebuild.rebuild(account: setYes, transactions: txns, today: today).postedOnlyToday == 304_000)

        // Card: owed = current - pending.
        let card = F.account("card", .credit, current: 50_000, pending: .yes)
        let cardTxns = [F.txn("pp", "card", DayKey(2026, 12, 6), 3_000, pending: true)]
        #expect(HistoryRebuild.startBalance(account: card, transactions: cardTxns) == 47_000)
    }

    @Test func ignoresOtherAccountsAndFutureRows() {
        let bank = F.account("bank", current: 100_000)
        let txns = [F.txn("x", "other", DayKey(2026, 12, 5), 9_999),
                    F.txn("y", "bank", DayKey(2026, 12, 8), 7_000),
                    F.txn("z", "bank", DayKey(2026, 12, 5), 1_000)]
        let h = HistoryRebuild.rebuild(account: bank, transactions: txns, today: today)
        #expect(h.balances[DayKey(2026, 12, 5)] == 100_000)   // the Dec 8 row is in the future: ignored
        #expect(h.balances[DayKey(2026, 12, 4)] == nil)       // before coverage
        #expect(h.balances.count == 2)
    }

    @Test func noTransactionsAndNoBalance() {
        let bank = F.account("bank", current: 12_345)
        let h = HistoryRebuild.rebuild(account: bank, transactions: [], today: today)
        #expect(h.balances == [today: 12_345])
        #expect(h.coverageStart == nil)
        let none = F.account("bank", current: nil)
        #expect(HistoryRebuild.rebuild(account: none, transactions: bankTxns, today: today).balances.isEmpty)
        let inv = F.account("inv", .investment, current: 5)
        #expect(HistoryRebuild.rebuild(account: inv, transactions: [], today: today).balances.isEmpty)
    }

    // MARK: Pending inference

    @Test func infersPendingIncludedFromAnchor() {
        let bank = F.account("bank", current: 300_000)
        let txns = bankTxns + [F.txn("pend", "bank", DayKey(2026, 12, 6), 4_000, pending: true)]
        // If pending is included, posted-only today is 3040.00 and Dec 5 was 3060.00.
        let anchors = [F.snap("bank", DayKey(2026, 12, 5), 306_000)]
        #expect(HistoryRebuild.inferPendingInclusion(account: bank, transactions: txns, anchors: anchors, today: today) == .yes)
    }

    @Test func infersPendingExcludedFromAnchor() {
        let bank = F.account("bank", current: 300_000)
        let txns = bankTxns + [F.txn("pend", "bank", DayKey(2026, 12, 6), 4_000, pending: true)]
        let anchors = [F.snap("bank", DayKey(2026, 12, 5), 302_050)] // within $1 of 302_000
        #expect(HistoryRebuild.inferPendingInclusion(account: bank, transactions: txns, anchors: anchors, today: today) == .no)
    }

    @Test func inferenceNeedsMostAnchorsToMatchNotAll() {
        let bank = F.account("bank", current: 300_000)
        let txns = bankTxns + [F.txn("pend", "bank", DayKey(2026, 12, 6), 4_000, pending: true)]
        // Dec 5 fits "pending included"; one odd reading doesn't hide that, two do.
        let fits = F.snap("bank", DayKey(2026, 12, 5), 306_000)
        let odd = [F.snap("bank", DayKey(2026, 12, 4), 111_111), F.snap("bank", DayKey(2026, 12, 3), 111_111)]
        #expect(HistoryRebuild.inferPendingInclusion(account: bank, transactions: txns, anchors: [fits, odd[0]], today: today) == .yes)
        #expect(HistoryRebuild.inferPendingInclusion(account: bank, transactions: txns, anchors: [fits] + odd, today: today) == .unknown)
    }

    @Test func inferenceIsUnknownWhenAmbiguous() {
        let bank = F.account("bank", current: 300_000)
        let withPending = bankTxns + [F.txn("pend", "bank", DayKey(2026, 12, 6), 4_000, pending: true)]
        // No anchors.
        #expect(HistoryRebuild.inferPendingInclusion(account: bank, transactions: withPending, anchors: [], today: today) == .unknown)
        // Today's anchor is ignored.
        #expect(HistoryRebuild.inferPendingInclusion(account: bank, transactions: withPending,
                                                     anchors: [F.snap("bank", today, 300_000)], today: today) == .unknown)
        // Neither matches.
        #expect(HistoryRebuild.inferPendingInclusion(account: bank, transactions: withPending,
                                                     anchors: [F.snap("bank", DayKey(2026, 12, 5), 111_111)], today: today) == .unknown)
        // No pending rows: both assumptions agree.
        #expect(HistoryRebuild.inferPendingInclusion(account: bank, transactions: bankTxns,
                                                     anchors: [F.snap("bank", DayKey(2026, 12, 5), 302_000)], today: today) == .unknown)
        // Anchors for other accounts or outside coverage are not usable.
        #expect(HistoryRebuild.inferPendingInclusion(account: bank, transactions: withPending,
                                                     anchors: [F.snap("other", DayKey(2026, 12, 5), 306_000),
                                                               F.snap("bank", DayKey(2026, 11, 1), 306_000)], today: today) == .unknown)
    }
}
