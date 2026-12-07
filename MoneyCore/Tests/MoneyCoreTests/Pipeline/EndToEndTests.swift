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
        #expect(items.count == 5)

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

        // A category's monthly total equals the sum of the rows shown in it.
        let summaryCalc = SpendingSummary(ledger: ledger)
        let month = MonthKey(year: 2026, month: 11)
        let range = DayRange(month.firstDay, month.lastDay)
        for (cat, total) in summaryCalc.spendingByCategory(range: range) {
            let rows = summaryCalc.spendingRows(category: cat, range: range)
            #expect(rows.reduce(Cents(0)) { $0 + $1.amountCents } == total)
        }

        // Second recompute is stable (idempotent).
        let (_, again) = try await Recompute.run(store: store, today: Self.today, now: Self.noon)
        #expect(again.categorized == 0)
    }
}
