import Foundation
import SwiftData
import Testing
@testable import MoneyCore

/// Demo bank → SyncEngine → SwiftData store → Recompute, all in memory.
@Suite struct EndToEndTests {
    static let today = DayKey(2026, 12, 4)
    static let noon = Date(timeIntervalSince1970: TimeInterval(today.daysSinceEpoch) * 86_400 + 12 * 3600)

    @Test func demoPipelineProducesConsistentNumbers() async throws {
        let container = try MoneyContainer.make(inMemory: true)
        let store = StoreActor(modelContainer: container)
        try await store.bootstrap()
        let vault = InMemoryVault()
        let engine = try PlaidClientFactory.make(mode: .demo, store: store, vault: vault,
                                                 now: { Self.noon }, demoToday: Self.today)
        let items = try await PlaidClientFactory.linkDemoInstitutions(engine: engine)
        // The demo links the synthetic bank's own institutions, by its names.
        #expect(items.map(\.institutionName) == SyntheticBank.allInstitutions.map(\.name))
        #expect(items.map(\.institutionID) == SyntheticBank.allInstitutions.map(\.id))

        let report = await engine.syncAll(mode: .full)
        #expect(report.storeError == nil)
        #expect(report.newTransactions > 100)

        let (ledger, summary) = try await Recompute.run(store: store, today: Self.today, now: Self.noon)
        #expect(summary.transferPairs > 0)
        #expect(summary.localStreams > 0)
        #expect(summary.netWorthDays > 300)

        // Nothing left uncategorized for the synthetic bank's merchants with Plaid categories.
        let posted = ledger.transactions.filter { !$0.pending }
        let uncategorized = posted.filter { $0.categoryID == nil || $0.categoryID == .uncategorized }
        #expect(Double(uncategorized.count) / Double(max(posted.count, 1)) < 0.05)

        // Today's net worth equals the signed sum of counted account balances (no manual assets here).
        let days = try await store.loadNetWorthDays()
        let todayNW = try #require(days.first { $0.day == Self.today })
        let expected = ledger.accounts.filter(\.includeInNetWorth).reduce(Cents(0)) { $0 + $1.netWorthCents }
        #expect(todayNW.totalCents == expected)

        // Investment returns are time-weighted: every day with a value has a growth index, and the demo IRA's monthly
        // contributions and the 401(k)'s paycheck buys never show up as a jump.
        let invested = days.filter { $0.investmentsCents != nil }
        #expect(!invested.isEmpty && invested.allSatisfy { $0.investmentsGrowth != nil })
        let growth = invested.compactMap(\.investmentsGrowth)
        let worstDay = zip(growth.dropFirst(), growth).map { abs($0 / $1 - 1) }.max() ?? 0
        #expect(worstDay < 0.05)

        // Bills come out named and classified from their charges: the stream Plaid only called "Pro" is named for
        // its merchant, the blank-named savings transfer isn't a bill, and every bill in a month it was charged is paid.
        let insights = Insights(ledger: ledger, netWorthDays: days, today: Self.today)
        let billNames = Set(insights.bills.map(\.merchant))
        #expect(billNames.contains("AI Assist Pro") && billNames.contains("Maple Court Apartments"))
        #expect(!billNames.contains("Pro") && !billNames.contains("") && !billNames.contains { $0.contains("Transfer") })
        #expect(insights.bills.allSatisfy { !$0.transactionIDs.isEmpty && $0.categoryID != nil })
        let november = insights.billStatus(month: MonthKey(year: 2026, month: 11))
        #expect(!november.isEmpty && november.allSatisfy { $0.state == .paid })

        // A category's monthly total equals the sum of the rows shown in it.
        let summaryCalc = SpendingSummary(ledger: ledger)
        let month = MonthKey(year: 2026, month: 11)
        let range = DayRange(month.firstDay, month.lastDay)
        for (cat, total) in summaryCalc.spendingByCategory(range: range) {
            let rows = summaryCalc.spendingRows(category: cat, range: range)
            #expect(rows.reduce(Cents(0)) { $0 + $1.amountCents } == total)
        }

        // A statement balance that disagrees flips the account to drift; removing it restores the earlier status.
        let checking = try #require(ledger.accounts.first { $0.kind == .depository && $0.subtype == "checking" })
        let before = checking.historyStatus
        let anchorDay = Self.today.adding(days: -30)
        try await store.upsertSnapshots([BalanceSnapshot(accountID: checking.id, day: anchorDay, balanceCents: 1, source: .statement)])
        let (drifted, _) = try await Recompute.run(store: store, today: Self.today, now: Self.noon)
        #expect(drifted.account(checking.id)?.historyStatus == .drift)
        #expect(drifted.historyChecks.contains { $0.accountID == checking.id && $0.day == anchorDay })
        try await store.deleteStatementSnapshot(accountID: checking.id, day: anchorDay)
        let (restored, _) = try await Recompute.run(store: store, today: Self.today, now: Self.noon)
        #expect(restored.account(checking.id)?.historyStatus == before)
        #expect(!restored.historyChecks.contains { $0.accountID == checking.id && $0.day == anchorDay })

        // Second recompute is stable (idempotent).
        let (_, again) = try await Recompute.run(store: store, today: Self.today, now: Self.noon)
        #expect(again.categorized == 0)
    }
}
