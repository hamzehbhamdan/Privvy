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
        // Nov 25 still matches; Nov 15 and Nov 8 are off by $50. The row could be missing anywhere up to Nov 25.
        #expect(o.reliableFrom == DayKey(2026, 11, 25))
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
    }

    // MARK: Sync readings are taken during a day, not at the end of it

    /// The status of one sync reading of `bank` on `day`.
    func reading(_ cents: Cents, on day: DayKey, _ txns: [Transaction]) -> HistoryStatus {
        outcome(txns, anchors: [F.snap("bank", day, cents)]).status
    }

    @Test func aReadingTakenBeforeTheDaysRowsPostedMatches() {
        // Nov 20 ends at 2420.00 after a $50 row; a sync that morning still saw 2470.00.
        #expect(reading(247_000, on: DayKey(2026, 11, 20), allTxns) == .verified)
    }

    @Test func aReadingTakenBetweenTwoOfTheDaysRowsMatches() {
        // Nov 20 also has a $700 row, so it runs from 2470.00 to 1720.00. Either row can post first.
        let bank = F.account("bank", current: 168_500)
        let h = HistoryRebuild.rebuild(account: bank, transactions: allTxns + [F.txn("t6", "bank", DayKey(2026, 11, 20), 70_000)],
                                       today: today)
        func status(_ cents: Cents) -> HistoryStatus {
            HistoryCheck.evaluate(account: bank, history: h, anchors: [F.snap("bank", DayKey(2026, 11, 20), cents)],
                                  today: today, checkedAt: checkedAt).status
        }
        #expect(status(242_000) == .verified)  // only the $50 row
        #expect(status(177_000) == .verified)  // only the $700 row
        #expect(status(200_000) == .drift)     // neither explains this
    }

    @Test func aReadingMatchesUpToThreeDaysOfPostingDelay() {
        // The $50 row dated Nov 20 can reach the balance up to 3 days late...
        #expect(reading(247_000, on: DayKey(2026, 11, 22), allTxns) == .verified)
        #expect(reading(247_000, on: DayKey(2026, 11, 23), allTxns) == .drift)
        // ...or be in it up to 3 days early, while it was still pending.
        #expect(reading(242_000, on: DayKey(2026, 11, 17), allTxns) == .verified)
        #expect(reading(242_000, on: DayKey(2026, 11, 16), allTxns) == .drift)
    }

    // MARK: A miss between matches

    /// Three weeks of matching readings around Nov 20, one of which is off by $12.
    func withMiss(on day: DayKey, matching: [DayKey]) -> HistoryCheckOutcome {
        let truth = HistoryRebuild.rebuild(account: bank, transactions: allTxns, today: today).balances
        return outcome(allTxns, anchors: matching.map { F.snap("bank", $0, truth[$0]!) } + [F.snap("bank", day, truth[day]! + 1_200)])
    }

    @Test func aMissBetweenMatchesTwoWeeksApartIsTiming() {
        // Both sides match, so the rows between them add up: only when one of them posted can be off.
        let o = withMiss(on: DayKey(2026, 11, 14), matching: [DayKey(2026, 11, 8), DayKey(2026, 11, 22)])
        #expect(o.status == .verified && o.reliableFrom == nil)
        #expect(o.largestDiff == 1_200)
        #expect(o.results.map { HistoryCheck.fit($0, among: o.results, today: today) } == [.match, .timing, .match])
        #expect(HistoryCheck.stretches(o.results, today: today).isEmpty)
    }

    @Test func aMissBetweenMatchesFurtherApartMarksOnlyTheDaysBetweenThem() {
        let o = withMiss(on: DayKey(2026, 11, 14), matching: [DayKey(2026, 11, 6), DayKey(2026, 11, 8), DayKey(2026, 11, 23)])
        #expect(o.status == .drift && o.reliableFrom == DayKey(2026, 11, 23))
        #expect(HistoryCheck.stretches(o.results, today: today)
                == [HistoryStretch(from: DayKey(2026, 11, 9), through: DayKey(2026, 11, 22))])
    }

    @Test func todaysBalanceClosesARecentMiss() {
        // Nothing after Dec 4 to compare with but today's balance, which the walk starts from.
        let o = withMiss(on: DayKey(2026, 12, 4), matching: [DayKey(2026, 11, 28)])
        #expect(o.status == .verified)
    }

    @Test func aMissOnTheFirstReadingIsTimingOnlyWhenTheNextOnesMatchRightAway() {
        // Nothing older to compare with: a delay clears within 3 days, a missing row wouldn't.
        #expect(withMiss(on: DayKey(2026, 11, 14), matching: [DayKey(2026, 11, 17)]).status == .verified)
        let o = withMiss(on: DayKey(2026, 11, 14), matching: [DayKey(2026, 11, 18)])
        #expect(o.status == .drift)
        #expect(HistoryCheck.stretches(o.results, today: today) == [HistoryStretch(from: nil, through: DayKey(2026, 11, 17))])
    }

    @Test func aStatementBeforeEveryReadingIsNeverExcusedAsTiming() {
        let o = outcome(allTxns, anchors: [F.snap("bank", DayKey(2026, 11, 14), 200_000, .statement),
                                           F.snap("bank", DayKey(2026, 11, 16), 247_000)])
        #expect(o.status == .drift)
    }

    @Test func aStatementThatDisagreesIsNeverTiming() {
        // A typed-in balance of $1.00 between two matching syncs is wrong, not late: it marks its own days.
        let o = outcome(allTxns, anchors: [F.snap("bank", DayKey(2026, 11, 13), 247_000),
                                           F.snap("bank", DayKey(2026, 11, 15), 100, .statement),
                                           F.snap("bank", DayKey(2026, 11, 17), 247_000)])
        #expect(o.status == .drift)
        #expect(HistoryCheck.stretches(o.results, today: today)
                == [HistoryStretch(from: DayKey(2026, 11, 14), through: DayKey(2026, 11, 16))])
    }

    @Test func aDayKeepsOneResultAndAStatementWins() {
        // The store keeps one result per day, so the check must decide on the same one.
        let day = DayKey(2026, 11, 15)
        for anchors in [[F.snap("bank", day, 100, .statement), F.snap("bank", day, 247_000)],
                        [F.snap("bank", day, 247_000), F.snap("bank", day, 100, .statement)]] {
            let o = outcome(allTxns, anchors: anchors)
            #expect(o.results.map(\.anchorSource) == [.statement])
            #expect(o.status == .drift)
        }
    }

    // MARK: A missing transaction that nearby ones could explain

    /// Checks daily readings of the last `days` days. `rows` are what the bank sent; `lost` it never did, but its
    /// balance includes it. Rows post on the day they carry, or after that day's sync when `late`.
    func daily(_ days: Int, rows: [(back: Int, cents: Cents)], lost: (back: Int, cents: Cents)?, late: Bool = false) -> HistoryCheckOutcome {
        func balance(_ back: Int, reading: Bool) -> Cents {
            let all = rows + (lost.map { [$0] } ?? [])
            return 1_000_000 - all.filter { reading && late ? $0.back > back : $0.back >= back }.reduce(0) { $0 + $1.cents }
        }
        let bank = F.account("bank", current: balance(0, reading: false))
        let h = HistoryRebuild.rebuild(account: bank, transactions: rows.enumerated().map {
            F.txn("r\($0.offset)", "bank", today.adding(days: -$0.element.back), $0.element.cents)
        }, today: today)
        return HistoryCheck.evaluate(account: bank, history: h, anchors: (1...days).map {
            F.snap("bank", today.adding(days: -$0), balance($0, reading: true))
        }, today: today, checkedAt: checkedAt)
    }

    @Test func aMissingPaycheckIsNotExcusedByTheOnesBeforeIt() {
        // Each earlier payday fits once its own $2,000 is left out, but the days between are all off by $2,000.
        let paydays = [80, 66, 52, 38, 24].map { (back: $0, cents: Cents(-200_000)) }
        let o = daily(38, rows: paydays, lost: (10, -200_000))
        #expect(o.status == .drift)
        #expect(HistoryCheck.stretches(o.results, today: today) == [HistoryStretch(from: nil, through: today.adding(days: -11))])
        #expect(daily(38, rows: paydays + [(10, -200_000)], lost: nil).status == .verified)
    }

    @Test func aMissingPurchaseIsCaughtOnABusyCard() {
        // Three purchases a day, all different: some combination near a day often comes close to $47.50.
        let rows = (0..<270).map { (back: $0 / 3, cents: Cents(400 + ($0 * 1_733) % 8_100)) }
        let o = daily(60, rows: rows, lost: (10, 4_750))
        #expect(HistoryCheck.stretches(o.results, today: today) == [HistoryStretch(from: nil, through: today.adding(days: -11))])
        #expect(daily(60, rows: rows, lost: nil).status == .verified)
    }

    @Test func theSameFareEveryDayAfterTheSyncIsNotMissing() {
        // Every reading is off by the same $2.90, and that day's own fare explains each one.
        #expect(daily(40, rows: (0..<80).map { (back: $0, cents: 290) }, lost: nil, late: true).status == .verified)
    }

    // MARK: A month of daily syncs

    enum Posting: CaseIterable { case laterThatDay, datedByPurchase, countedWhilePending }

    /// A card with a purchase every other day and one sync a day for 28 days. Every purchase is there; only when it
    /// reaches the balance differs from the day it carries.
    func month(_ posting: Posting, missing: Bool) -> (card: Account, txns: [Transaction], anchors: [BalanceSnapshot]) {
        struct Row { var day: DayKey, inBalanceFrom: DayKey, cents: Cents }
        var rows: [Row] = []
        for (i, back) in stride(from: 90, through: 4, by: -2).enumerated() {
            let bought = today.adding(days: -back), lag = 1 + i % 3, cents = Cents(2_000 + 37 * i)
            switch posting {
            case .laterThatDay: rows.append(Row(day: bought, inBalanceFrom: bought.adding(days: i % 2), cents: cents))
            case .datedByPurchase: rows.append(Row(day: bought, inBalanceFrom: bought.adding(days: lag), cents: cents))
            case .countedWhilePending: rows.append(Row(day: bought.adding(days: lag), inBalanceFrom: bought, cents: cents))
            }
        }
        // A $47.50 purchase 10 days ago that the bank never sent. (An amount that happens to equal a few neighboring
        // purchases could pass for a posting delay.)
        let lost = Row(day: today.adding(days: -10), inBalanceFrom: today.adding(days: -10), cents: 4_750)
        let all = missing ? rows + [lost] : rows
        func owed(_ day: DayKey) -> Cents { all.filter { $0.inBalanceFrom <= day }.reduce(0) { $0 + $1.cents } }
        return (F.account("card", .credit, current: owed(today)),
                rows.enumerated().map { F.txn("r\($0.offset)", "card", $0.element.day, $0.element.cents) },
                (1...28).map { F.snap("card", today.adding(days: -$0), owed(today.adding(days: -$0))) })
    }

    @Test(arguments: Posting.allCases) func dailySyncsOfACompleteCardLeaveNoUncertainDays(_ posting: Posting) {
        let (card, txns, anchors) = month(posting, missing: false)
        let h = HistoryRebuild.rebuild(account: card, transactions: txns, today: today)
        let o = HistoryCheck.evaluate(account: card, history: h, anchors: anchors, today: today, checkedAt: checkedAt)
        #expect(o.status == .verified)
    }

    @Test(arguments: Posting.allCases) func dailySyncsStillCatchAMissingPurchase(_ posting: Posting) {
        let (card, txns, anchors) = month(posting, missing: true)
        let h = HistoryRebuild.rebuild(account: card, transactions: txns, today: today)
        let o = HistoryCheck.evaluate(account: card, history: h, anchors: anchors, today: today, checkedAt: checkedAt)
        #expect(o.status == .drift)
        // Everything before the first reading depends on the missing row.
        #expect(HistoryCheck.stretches(o.results, today: today).first?.from == nil)
        #expect((o.reliableFrom ?? today) <= today.adding(days: -6))
    }
}

@Suite struct NetWorthHistoryGapTests {
    typealias F = NWFixture

    /// A check result for `account`, off by `diff`.
    func check(_ account: String, _ day: DayKey, off diff: Cents = 0) -> HistoryCheckResult {
        HistoryCheckResult(accountID: account, day: day, knownCents: 1_000, rebuiltCents: 1_000 + diff, anchorSource: .live,
                           checkedAt: Date(timeIntervalSince1970: 0))
    }

    func accounts(cardStatus: HistoryStatus = .unchecked, reliableFrom: DayKey? = nil) -> [Account] {
        var card = F.account("card", .credit, current: 10_000, status: cardStatus, reliableFrom: reliableFrom)
        card.name = "Harbor Rewards"
        var savings = F.account("savings", current: 50_000)
        savings.name = "Rainy Day Savings"
        return [card, savings]
    }

    let txns = [NWFixture.txn("a", "card", DayKey(2026, 1, 3), 1_000), NWFixture.txn("b", "savings", DayKey(2026, 2, 10), -1_000)]
    let savingsStarts = NetWorthHistoryGap(from: nil, before: DayKey(2026, 2, 10), accountID: "savings",
                                           accountName: "Rainy Day Savings", reason: .historyStarts)

    func gaps(_ accounts: [Account], _ checks: [HistoryCheckResult] = []) -> [NetWorthHistoryGap] {
        let starts = HistoryCoverage.starts(accounts: accounts, items: [], transactions: txns, snapshots: [], today: F.today)
        return NetWorthSeries.historyGaps(accounts: accounts, coverageStarts: starts, checks: checks, today: F.today)
    }

    @Test func latestStartOrDriftWins() {
        #expect(gaps(accounts()) == [savingsStarts])
        // Nothing older than Nov 30 matches, so everything before Dec 2 is less certain.
        let checks = [check("card", DayKey(2026, 11, 20), off: 5_000), check("card", DayKey(2026, 11, 30), off: 5_000),
                      check("card", DayKey(2026, 12, 2))]
        var all = accounts(cardStatus: .drift, reliableFrom: DayKey(2026, 12, 2))
        #expect(gaps(all, checks) == [NetWorthHistoryGap(from: nil, before: DayKey(2026, 12, 2), accountID: "card",
                                                         accountName: "Harbor Rewards", reason: .doesNotMatch)])
        // Accounts left out of net worth don't count.
        all[0].includeInNetWorth = false
        #expect(gaps(all, checks) == [savingsStarts])
    }

    @Test func aStretchBetweenMatchesIsNamedAlongsideTheHistoryStart() {
        let checks = [check("card", DayKey(2026, 10, 1)), check("card", DayKey(2026, 10, 15), off: 5_000),
                      check("card", DayKey(2026, 11, 1))]
        let all = accounts(cardStatus: .drift, reliableFrom: DayKey(2026, 11, 1))
        let stretch = NetWorthHistoryGap(from: DayKey(2026, 10, 2), before: DayKey(2026, 11, 1), accountID: "card",
                                         accountName: "Harbor Rewards", reason: .doesNotMatch)
        #expect(gaps(all, checks) == [stretch, savingsStarts])
        // An account whose checks passed adds nothing, whatever its rows say.
        #expect(gaps(accounts(cardStatus: .verified), checks) == [savingsStarts])
    }

    @Test func theLatestStretchSaysWhenThereAreEarlierOnes() {
        let checks = [check("card", DayKey(2026, 8, 1)), check("card", DayKey(2026, 8, 15), off: 5_000), check("card", DayKey(2026, 9, 1)),
                      check("card", DayKey(2026, 10, 1)), check("card", DayKey(2026, 10, 15), off: 5_000), check("card", DayKey(2026, 11, 1))]
        let found = gaps(accounts(cardStatus: .drift, reliableFrom: DayKey(2026, 11, 1)), checks)
        #expect(found.map(\.from) == [DayKey(2026, 10, 2), nil])
        #expect(found.map(\.andEarlier) == [true, false])
    }

    @Test func driftWithoutItsCheckResultsFallsBackToTheSavedDay() {
        let all = accounts(cardStatus: .drift, reliableFrom: DayKey(2026, 12, 2))
        #expect(gaps(all).map(\.before) == [DayKey(2026, 12, 2)])
    }
}
