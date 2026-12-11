import Foundation
import Testing
@testable import MoneyCore

@Suite struct CashSeriesTests {
    typealias F = NWFixture
    let today = F.today

    @Test func bankPlusCardMatchesPerAccountHistories() throws {
        let bank = F.account("bank", current: 300_000)
        let card = F.account("card", .credit, current: 50_000)
        let txns = [
            F.txn("b1", "bank", DayKey(2026, 12, 1), -100_000),   // deposit
            F.txn("b2", "bank", DayKey(2026, 12, 3), 7_000),
            F.txn("c1", "card", DayKey(2026, 12, 2), 12_000),     // purchase: owed up
            F.txn("c2", "card", DayKey(2026, 12, 4), -30_000),    // payment: owed down
            F.txn("c3", "card", DayKey(2026, 12, 6), 2_500),
        ]
        let series = CashSeries.build(accounts: [bank, card], transactions: txns, today: today)
        let hb = HistoryRebuild.rebuild(account: bank, transactions: txns, today: today)
        let hc = HistoryRebuild.rebuild(account: card, transactions: txns, today: today)

        // Today: 3000.00 - 500.00.
        #expect(series[today] == 250_000)
        // Every day both accounts have coverage: cash = bank - owed.
        for d in DayRange(DayKey(2026, 12, 2), today).days {
            let expected = try #require(hb.balances[d]) - #require(hc.balances[d])
            #expect(series[d] == expected, "day \(d)")
        }
        // The series starts at the earliest coverage (Dec 1).
        #expect(series.keys.min() == DayKey(2026, 12, 1))
        #expect(series.count == 6)
    }

    @Test func cardPurchaseLowersNetWorthOnItsDay() {
        let card = F.account("card", .credit, current: 10_000)
        let txns = [F.txn("c", "card", DayKey(2026, 12, 5), 10_000)]
        let s = CashSeries.build(accounts: [card], transactions: txns, today: today)
        #expect(s[DayKey(2026, 12, 5)] == -10_000)
        #expect(s[today] == -10_000)
        // Before the purchase nothing was owed (day before coverage is not in the series).
        #expect(s[DayKey(2026, 12, 4)] == nil)
    }

    @Test func openingIsTheBalanceBeforeTheFirstRow() {
        let bank = F.account("bank", current: 100_000)
        let card = F.account("card", .credit, current: 10_000)
        let txns = [F.txn("b", "bank", DayKey(2026, 12, 3), 30_000),    // spend on the series' first day
                    F.txn("c", "card", DayKey(2026, 12, 5), 10_000)]
        let r = CashSeries.buildWithOpening(accounts: [bank, card], transactions: txns, today: today)
        #expect(r.series.keys.min() == DayKey(2026, 12, 3))
        #expect(r.series[DayKey(2026, 12, 3)] == 100_000)
        // Before the spend: 1,300.00 in the bank and nothing owed on the card.
        #expect(r.opening == 130_000)
        #expect(r.series == CashSeries.build(accounts: [bank, card], transactions: txns, today: today))
    }

    @Test func transferLegsOnDifferentDaysDoNotSpike() {
        let a = F.account("a", current: 400_000)
        let b = F.account("b", current: 600_000)
        // $1,000 leaves A on Dec 3, arrives in B on Dec 5.
        let txns = [
            F.txn("out", "a", DayKey(2026, 12, 3), 100_000, pair: "p1"),
            F.txn("in", "b", DayKey(2026, 12, 5), -100_000, pair: "p1"),
        ]
        let s = CashSeries.build(accounts: [a, b], transactions: txns, today: today)
        for d in DayRange(DayKey(2026, 12, 3), today).days {
            #expect(s[d] == 1_000_000, "day \(d)")
        }
        // Per-account histories keep the real posting days.
        let ha = HistoryRebuild.rebuild(account: a, transactions: txns, today: today)
        #expect(ha.balances[DayKey(2026, 12, 3)] == 400_000)
        #expect(ha.balances[DayKey(2026, 12, 2)] == nil)
        let hb = HistoryRebuild.rebuild(account: b, transactions: txns, today: today)
        #expect(hb.balances[DayKey(2026, 12, 5)] == 600_000)
        #expect(hb.balances[DayKey(2026, 12, 4)] == nil)
    }

    @Test func unalignedTransferWouldSpike() {
        // Without a pair id the gap shows as a two-day dip: documents what alignment fixes.
        let a = F.account("a", current: 400_000)
        let b = F.account("b", current: 600_000)
        let txns = [
            F.txn("out", "a", DayKey(2026, 12, 3), 100_000),
            F.txn("in", "b", DayKey(2026, 12, 5), -100_000),
        ]
        let s = CashSeries.build(accounts: [a, b], transactions: txns, today: today)
        #expect(s[DayKey(2026, 12, 4)] == 900_000)
        #expect(s[DayKey(2026, 12, 3)] == 900_000)
    }

    @Test func transferToExcludedAccountIsRealMoneyMovement() {
        let a = F.account("a", current: 400_000)
        let excluded = F.account("x", current: 600_000, include: false)
        let txns = [
            F.txn("out", "a", DayKey(2026, 12, 3), 100_000, pair: "p1"),
            F.txn("in", "x", DayKey(2026, 12, 5), -100_000, pair: "p1"),
        ]
        let s = CashSeries.build(accounts: [a, excluded], transactions: txns, today: today)
        #expect(s[today] == 400_000)
        #expect(s[DayKey(2026, 12, 3)] == 400_000)
        // Dec 2 is before A's first row, so it is outside the series.
        #expect(s[DayKey(2026, 12, 2)] == nil)
        let earlier = txns + [F.txn("old", "a", DayKey(2026, 12, 1), 0)]
        let s2 = CashSeries.build(accounts: [a, excluded], transactions: earlier, today: today)
        #expect(s2[DayKey(2026, 12, 2)] == 500_000)
    }

    @Test func pendingRowsAreIgnoredButAffectStartWhenIncluded() {
        let a = F.account("a", current: 100_000, pending: .yes)
        let txns = [F.txn("p", "a", DayKey(2026, 12, 6), 5_000, pending: true),
                    F.txn("q", "a", DayKey(2026, 12, 4), 1_000)]
        let s = CashSeries.build(accounts: [a], transactions: txns, today: today)
        // Today shows the reported balance; earlier days walk back from the posted-only balance.
        #expect(s[today] == 100_000)
        #expect(s[today.adding(days: -1)] == 105_000)
        let off = CashSeries.build(accounts: [a], transactions: txns, today: today,
                                   pendingOverrides: ["a": .no])
        #expect(off[today] == 100_000)
    }

    @Test func manualAssetStepFunction() {
        let bank = F.account("bank", current: 100_000)
        let asset = ManualAsset(name: "Car", valueCents: 1_200_000, updatedAt: Date())
        let other = ManualAsset(name: "Gold", valueCents: 500_000, updatedAt: Date())
        let txns = [F.txn("t", "bank", DayKey(2026, 11, 1), 0)]
        let snaps = [F.snap(asset.snapshotAccountID, DayKey(2026, 11, 10), 1_000_000, .live),
                     F.snap(asset.snapshotAccountID, DayKey(2026, 11, 20), 1_200_000, .live),
                     F.snap(other.snapshotAccountID, DayKey(2026, 11, 15), 500_000, .live)]
        let s = CashSeries.build(accounts: [bank], transactions: txns, manualAssets: [asset, other],
                                 manualSnapshots: snaps, today: today)
        #expect(s[DayKey(2026, 11, 9)] == 100_000)                // before the first snapshot: nothing
        #expect(s[DayKey(2026, 11, 10)] == 1_100_000)             // first snapshot
        #expect(s[DayKey(2026, 11, 14)] == 1_100_000)             // carried
        #expect(s[DayKey(2026, 11, 15)] == 1_600_000)             // second asset joins
        #expect(s[DayKey(2026, 11, 19)] == 1_600_000)
        #expect(s[DayKey(2026, 11, 20)] == 1_800_000)             // edit steps the value
        #expect(s[today] == 1_800_000)                            // carried to today

        // Excluding an asset removes it everywhere.
        var excluded = other
        excluded.includeInNetWorth = false
        let s2 = CashSeries.build(accounts: [bank], transactions: txns, manualAssets: [asset, excluded],
                                  manualSnapshots: snaps, today: today)
        #expect(s2[today] == 1_300_000)
    }

    /// Stored snapshots spell a manual asset's account as "manual:" and its id; the device sync records carry it too.
    @Test func manualAssetValuesAreKeptUnderTheirOwnAccountID() throws {
        let id = try #require(UUID(uuidString: "00000000-0000-0000-0000-00000000CA45"))
        #expect(ManualAsset.snapshotAccountID(id) == "manual:00000000-0000-0000-0000-00000000CA45")
        #expect(F.snap(ManualAsset.snapshotAccountID(id), today, 1).isManualAssetValue)
        #expect(!F.snap("bank", today, 1).isManualAssetValue)
    }

    @Test func twoDatedManualValuesStepThroughTime() {
        let bank = F.account("bank", current: 100_000)
        let asset = ManualAsset(name: "Cash", valueCents: 300_000, updatedAt: Date())
        let txns = [F.txn("t", "bank", DayKey(2026, 11, 1), 0)]
        let snaps = [F.snap(asset.snapshotAccountID, DayKey(2026, 11, 10), 200_000, .live),
                     F.snap(asset.snapshotAccountID, DayKey(2026, 11, 20), 300_000, .live)]
        let s = CashSeries.build(accounts: [bank], transactions: txns, manualAssets: [asset], manualSnapshots: snaps, today: today)
        #expect(s[DayKey(2026, 11, 9)] == 100_000)
        #expect(s[DayKey(2026, 11, 10)] == 300_000)
        #expect(s[DayKey(2026, 11, 19)] == 300_000)
        #expect(s[DayKey(2026, 11, 20)] == 400_000)
    }

    @Test func manualOnlyStartsWindowAtFirstSnapshot() {
        let asset = ManualAsset(name: "Car", valueCents: 700, updatedAt: Date())
        let s = CashSeries.build(accounts: [], transactions: [], manualAssets: [asset],
                                 manualSnapshots: [F.snap(asset.snapshotAccountID, DayKey(2026, 12, 1), 700)], today: today)
        #expect(s.keys.min() == DayKey(2026, 12, 1))
        #expect(s[today] == 700)
    }

    @Test func windowIsCappedAtWindowDays() {
        let a = F.account("a", current: 1_000)
        let txns = [F.txn("old", "a", DayKey(2020, 1, 1), 100), F.txn("new", "a", DayKey(2026, 12, 1), 100)]
        let s = CashSeries.build(accounts: [a], transactions: txns, today: today, windowDays: 30)
        #expect(s.keys.min() == today.adding(days: -30))
        #expect(s.count == 31)
        let full = CashSeries.build(accounts: [a], transactions: txns, today: today)
        #expect(full.keys.min() == today.adding(days: -CashSeries.defaultWindowDays))
    }

    @Test func emptyInputGivesToday() {
        let s = CashSeries.build(accounts: [F.account("a", current: 42)], transactions: [], today: today)
        #expect(s == [today: 42])
        #expect(CashSeries.build(accounts: [], transactions: [], today: today) == [today: 0])
    }
}
