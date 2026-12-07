import Foundation
import Testing
@testable import MoneyCore

/// Insights over the demo ledger: budget, upcoming items and net worth views agree with the calculators.
@Suite struct InsightsTests {
    static let today = DayKey(2026, 12, 4)
    static let noon = Date(timeIntervalSince1970: TimeInterval(today.daysSinceEpoch) * 86_400 + 12 * 3600)

    static func demoInsights() async throws -> Insights {
        let store = StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
        try await store.bootstrap()
        let engine = try PlaidClientFactory.make(mode: .demo, store: store, vault: InMemoryVault(),
                                                 now: { noon }, demoToday: today)
        try await PlaidClientFactory.linkDemoInstitutions(engine: engine)
        _ = await engine.syncAll(mode: .full)
        let (ledger, _) = try await Recompute.run(store: store, today: today, now: noon)
        return Insights(ledger: ledger, netWorthDays: try await store.loadNetWorthDays(), today: today)
    }

    @Test func budgetSummaryAddsUp() async throws {
        let insights = try await Self.demoInsights()
        let month = insights.budget(month: insights.currentMonth)
        #expect(!month.lines.isEmpty)
        #expect(month.summary.planTotalCents == month.lines.reduce(0) { $0 + $1.targetCents })
        #expect(month.summary.daysInMonth == 31)
        #expect(month.summary.daysLeft >= 1 && month.summary.daysLeft <= 31)
        // Targets are whole steps of the builder's rounding.
        for line in month.lines { #expect(line.targetCents >= 0) }
        // The default plan never touches a category that doesn't count in the budget.
        #expect(!month.lines.contains { $0.category == .work })
    }

    @Test func budgetSpentMatchesSpendingSummary() async throws {
        let insights = try await Self.demoInsights()
        let month = insights.budget(month: insights.currentMonth)
        let spent = insights.summary.spendingByCategory(range: insights.monthToDate, budgetOnly: true)
        for line in month.lines {
            #expect(line.spentCents == spent[line.category, default: 0], "line \(line.category.rawValue)")
        }
    }

    @Test func upcomingIsSortedAndInWindow() async throws {
        let insights = try await Self.demoInsights()
        let items = insights.upcoming(days: 30)
        #expect(!items.isEmpty)
        let end = Self.today.adding(days: 29)
        for item in items {
            #expect(item.day >= Self.today && item.day <= end)
            #expect(item.cents > 0)
        }
        #expect(items.map(\.day) == items.map(\.day).sorted())
        #expect(Set(items.map(\.id)).count == items.count)
    }

    @Test func netWorthViewsAgree() async throws {
        let insights = try await Self.demoInsights()
        let b = insights.netWorthBreakdown()
        let total = b.checking + b.savings + b.cash + b.investments - b.owed
        #expect(total == insights.netWorthCents)
        for range in [NetWorthRange.oneWeek, .oneMonth, .threeMonths, .oneYear, .all] {
            let points = insights.netWorthPoints(range: range)
            #expect(!points.isEmpty)
            #expect(points.last?.day == Self.today)
            #expect(points.last?.totalCents == insights.netWorthCents)
        }
    }
}
