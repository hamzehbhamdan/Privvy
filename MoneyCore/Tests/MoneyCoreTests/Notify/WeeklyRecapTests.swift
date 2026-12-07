import Foundation
import Testing
@testable import MoneyCore

@Suite struct WeeklyRecapTests {
    typealias F = NotifyFixtures

    /// Week 11-30...12-06 spending: 140 + 96 + 176 = $412. Week before: $498.
    static func ledgerTxns() -> [Transaction] {
        [
            F.charge("a", DayKey(2026, 11, 30), 14_000, "Market", category: .groceries),
            F.charge("b", DayKey(2026, 12, 2), 9_600, "Bistro", category: .dining),
            F.charge("c", DayKey(2026, 12, 5), 17_600, "Shop", category: .shopping),
            // Not spending: a card payment and a transfer.
            F.charge("pay", DayKey(2026, 12, 3), 90_000, "Card payment", category: .cardPayment),
            F.charge("xfer", DayKey(2026, 12, 3), 70_000, "Move", category: .transfer),
            // Previous week.
            F.charge("p1", DayKey(2026, 11, 24), 30_000, "Market", category: .groceries),
            F.charge("p2", DayKey(2026, 11, 28), 19_800, "Shop", category: .shopping),
            Transaction(id: "inc", accountID: "card", day: DayKey(2026, 12, 4), amountCents: -250_000, name: "Pay",
                        categoryID: .salary),
        ]
    }

    @Test func totalsMatchSpendingSummary() {
        let insights = F.insights(Self.ledgerTxns())
        let recap = WeeklyRecap.build(insights, weekEnding: F.weekEnd)
        #expect(recap.range == DayRange(DayKey(2026, 11, 30), DayKey(2026, 12, 6)))
        #expect(recap.isComplete)
        #expect(recap.throughDay == F.weekEnd)
        #expect(recap.spentCents == 41_200)
        #expect(recap.spentCents == insights.summary.totalSpending(range: recap.range))
        #expect(recap.previousCents == 49_800)
        #expect(recap.incomeCents == 250_000)
        #expect(recap.topCategories == [RecapCategory(name: "Shopping", cents: 17_600),
                                        RecapCategory(name: "Groceries", cents: 14_000),
                                        RecapCategory(name: "Drinks & dining", cents: 9_600)])
        #expect(recap.title == "Your week")
        #expect(recap.body.hasPrefix("You spent $412, $86 less than last week. Most went to Shopping ($176), Groceries ($140) and Drinks & dining ($96)."))
    }

    @Test func incompleteWeekComparesSameDays() {
        // Wednesday 12-02: Mon-Wed so far against last Mon-Wed.
        let insights = F.insights(Self.ledgerTxns() + [F.charge("p3", DayKey(2026, 11, 25), 5_000, "Cafe")],
                                  today: DayKey(2026, 12, 2))
        let recap = WeeklyRecap.build(insights, weekEnding: F.weekEnd)
        #expect(!recap.isComplete)
        #expect(recap.throughDay == DayKey(2026, 12, 2))
        #expect(recap.title == "Your week so far")
        #expect(recap.spentCents == 14_000 + 9_600)
        #expect(recap.previousCents == 30_000 + 5_000)          // 11-23...11-25, not the whole prior week
        #expect(recap.body.hasPrefix("You spent $236 so far, $114 less than the same days last week."))
    }

    @Test func bodyDropsLeastImportantClausesToFit() {
        let big: [Transaction] = [
            F.charge("a", DayKey(2026, 12, 1), 90_000_000, "A", category: .fitness),
            F.charge("b", DayKey(2026, 12, 2), 80_000_000, "B", category: .dining),
            F.charge("c", DayKey(2026, 12, 3), 70_000_000, "C", category: .groceries),
            F.charge("p", DayKey(2026, 11, 24), 10_000_000, "D"),
        ]
        let streams = [F.stream("Rent", cents: 150_000, last: DayKey(2026, 11, 10)),
                       F.stream("Gym", cents: 41_500, last: DayKey(2026, 11, 10))]
        let nw = [F.netWorth(DayKey(2026, 11, 29), 1_000_000), F.netWorth(DayKey(2026, 12, 6), 1_124_000)]
        let full = WeeklyRecap.build(F.insights(big, streams: streams, netWorth: nw), weekEnding: F.weekEnd)
        #expect(full.body.count <= WeeklyRecap.maxBodyLength)
        #expect(full.body.hasPrefix("You spent $2,400,000"))
        // Net worth is the first clause to go.
        #expect(full.netWorthChangeCents == 124_000)
        #expect(!full.body.contains("Net worth"))
    }

    @Test func shortBodyKeepsEverything() {
        let streams = [F.stream("Rent", cents: 150_000, last: DayKey(2026, 11, 10)),
                       F.stream("Gym", cents: 41_500, last: DayKey(2026, 11, 10))]
        let nw = [F.netWorth(DayKey(2026, 11, 29), 1_000_000), F.netWorth(DayKey(2026, 12, 6), 1_124_000)]
        let txns = [F.charge("a", DayKey(2026, 12, 1), 41_200, "Market", category: .groceries),
                    F.charge("p", DayKey(2026, 11, 24), 49_800, "Market", category: .groceries)]
        let recap = WeeklyRecap.build(F.insights(txns, streams: streams, netWorth: nw), weekEnding: F.weekEnd)
        #expect(recap.billsDueCount == 2)
        #expect(recap.billsDueCents == 191_500)
        #expect(recap.body == "You spent $412, $86 less than last week. Most went to Groceries ($412). 2 bills due next week, $1,915. Net worth up $1,240.")
        #expect(recap.body.count <= 180)
    }

    @Test func emptyWeekIsGraceful() {
        let recap = WeeklyRecap.build(F.insights([]), weekEnding: F.weekEnd)
        #expect(recap.spentCents == 0)
        #expect(recap.previousCents == 0)
        #expect(recap.topCategories.isEmpty)
        #expect(recap.billsDueCount == 0)
        #expect(recap.netWorthChangeCents == nil)
        #expect(recap.body == "No spending this week.")
    }

    @Test func noPreviousWeekSkipsComparison() {
        let txns = [F.charge("a", DayKey(2026, 12, 1), 12_000, "Market", category: .groceries)]
        let recap = WeeklyRecap.build(F.insights(txns), weekEnding: F.weekEnd)
        #expect(recap.body == "You spent $120. Most went to Groceries ($120).")
    }

    @Test func netWorthNeedsADayBeforeTheWeek() {
        let nw = [F.netWorth(DayKey(2026, 12, 2), 100), F.netWorth(DayKey(2026, 12, 6), 900)]
        #expect(WeeklyRecap.build(F.insights([], netWorth: nw), weekEnding: F.weekEnd).netWorthChangeCents == nil)
        let down = [F.netWorth(DayKey(2026, 11, 29), 500_000), F.netWorth(DayKey(2026, 12, 6), 380_000)]
        let recap = WeeklyRecap.build(F.insights([F.charge("a", DayKey(2026, 12, 1), 1_000, "X")], netWorth: down),
                                      weekEnding: F.weekEnd)
        #expect(recap.netWorthChangeCents == -120_000)
        #expect(recap.body.hasSuffix("Net worth down $1,200."))
    }

    @Test func futureWeekHasNoData() {
        let recap = WeeklyRecap.build(F.insights(Self.ledgerTxns()), weekEnding: DayKey(2026, 12, 20))
        #expect(recap.spentCents == 0)
        #expect(!recap.isComplete)
        #expect(recap.body == "No spending so far this week.")
    }
}
