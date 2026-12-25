import Foundation
import Testing
@testable import MoneyCore

@Suite struct NetWorthSeriesTests {
    typealias F = NWFixture
    let today = F.today

    func cash(from start: DayKey, value: Cents = 100_000) -> [DayKey: Cents] {
        Dictionary(uniqueKeysWithValues: DayRange(start, today).days.map { ($0, value) })
    }

    // MARK: Investments

    @Test func investmentsStartAtFirstReadingAndCarryForward() {
        let inv = F.account("inv", .investment, current: 500_000)
        let readings = [F.snap("inv", DayKey(2026, 12, 2), 400_000),
                        F.snap("inv", DayKey(2026, 12, 4), 450_000),
                        F.snap("inv", today, 500_000)]
        let days = NetWorthSeries.build(cash: cash(from: DayKey(2026, 12, 1)), accounts: [inv],
                                        investmentSnapshots: readings, today: today)
        let byDay = Dictionary(uniqueKeysWithValues: days.map { ($0.day, $0) })
        #expect(days.count == 6)
        #expect(byDay[DayKey(2026, 12, 1)]?.investmentsSource == InvestmentsSource.none)
        #expect(byDay[DayKey(2026, 12, 1)]?.investmentsCents == nil)
        #expect(byDay[DayKey(2026, 12, 1)]?.totalCents == 100_000)
        #expect(byDay[DayKey(2026, 12, 2)]?.investmentsSource == .reading)
        #expect(byDay[DayKey(2026, 12, 2)]?.totalCents == 500_000)
        #expect(byDay[DayKey(2026, 12, 3)]?.investmentsSource == .carried)
        #expect(byDay[DayKey(2026, 12, 3)]?.investmentsCents == 400_000)
        #expect(byDay[DayKey(2026, 12, 4)]?.investmentsCents == 450_000)
        #expect(byDay[DayKey(2026, 12, 5)]?.investmentsSource == .carried)
        #expect(byDay[DayKey(2026, 12, 5)]?.investmentsCents == 450_000)
        #expect(byDay[today]?.investmentsSource == .reading)
        #expect(byDay[today]?.totalCents == 600_000)
        #expect(byDay[today]?.cashCents == 100_000)
    }

    @Test func investmentsSumAccountsAndSkipNonLiveOrExcluded() {
        let i1 = F.account("i1", .investment, current: 1)
        let i2 = F.account("i2", .investment, current: 1)
        let hidden = F.account("i3", .investment, current: 1, include: false)
        let readings = [F.snap("i1", DayKey(2026, 12, 4), 100_000),
                        F.snap("i2", DayKey(2026, 12, 5), 50_000),
                        F.snap("i3", DayKey(2026, 12, 4), 999_999),
                        F.snap("i1", DayKey(2026, 12, 3), 7, .rebuilt)]
        let days = NetWorthSeries.build(cash: cash(from: DayKey(2026, 12, 3), value: 0), accounts: [i1, i2, hidden],
                                        investmentSnapshots: readings, today: today)
        let byDay = Dictionary(uniqueKeysWithValues: days.map { ($0.day, $0) })
        #expect(byDay[DayKey(2026, 12, 3)]?.investmentsCents == nil)
        #expect(byDay[DayKey(2026, 12, 4)]?.investmentsCents == 100_000)
        #expect(byDay[DayKey(2026, 12, 5)]?.investmentsCents == 150_000)
        #expect(byDay[DayKey(2026, 12, 5)]?.investmentsSource == .reading)
        #expect(byDay[today]?.investmentsCents == 150_000)
        #expect(byDay[today]?.investmentsSource == .carried)
    }

    // MARK: Approximate flag

    @Test func approximateBeforeAnyCountedCoverageStart() {
        let a = F.account("a", current: 1)
        let b = F.account("b", .credit, current: 1)
        let days = NetWorthSeries.build(cash: cash(from: DayKey(2026, 12, 1)), accounts: [a, b], investmentSnapshots: [],
                                        coverageStarts: ["a": DayKey(2026, 12, 1), "b": DayKey(2026, 12, 3)], today: today)
        #expect(days.filter(\.approximate).map(\.day) == [DayKey(2026, 12, 1), DayKey(2026, 12, 2)])
    }

    @Test func approximateThroughAnOpenStretch() {
        let days = NetWorthSeries.build(cash: cash(from: DayKey(2026, 12, 1)), accounts: [F.account("a", current: 1)],
                                        investmentSnapshots: [], coverageStarts: ["a": DayKey(2026, 12, 1)],
                                        uncertain: ["a": [HistoryStretch(from: nil, through: DayKey(2026, 12, 3))]], today: today)
        #expect(days.filter(\.approximate).map(\.day) == [DayKey(2026, 12, 1), DayKey(2026, 12, 2), DayKey(2026, 12, 3)])
    }

    @Test func daysBeforeAClosedStretchStaySolid() {
        let days = NetWorthSeries.build(cash: cash(from: DayKey(2026, 12, 1)), accounts: [F.account("a", current: 1)],
                                        investmentSnapshots: [], coverageStarts: ["a": DayKey(2026, 12, 1)],
                                        uncertain: ["a": [HistoryStretch(from: DayKey(2026, 12, 3), through: DayKey(2026, 12, 4))]],
                                        today: today)
        #expect(days.filter(\.approximate).map(\.day) == [DayKey(2026, 12, 3), DayKey(2026, 12, 4)])
    }

    @Test func excludedAccountsDoNotMakeDaysApproximate() {
        let a = F.account("a", current: 1)
        let x = F.account("x", current: 1, include: false)
        let days = NetWorthSeries.build(cash: cash(from: DayKey(2026, 12, 1)), accounts: [a, x], investmentSnapshots: [],
                                        coverageStarts: ["a": DayKey(2026, 12, 1), "x": today],
                                        uncertain: ["x": [HistoryStretch(from: nil, through: today)]], today: today)
        #expect(days.allSatisfy { !$0.approximate })
    }

    // MARK: Downsample

    func series(days n: Int) -> [NetWorthDay] {
        (0..<n).map { i in
            let d = today.adding(days: -(n - 1 - i))
            return NetWorthDay(day: d, totalCents: Cents(i) * 100, cashCents: Cents(i) * 100, investmentsCents: nil,
                               investmentsSource: .none)
        }
    }

    @Test func downsampleCounts() {
        let all = series(days: 800)
        let oneWeek = NetWorthSeries.downsample(all, range: .oneWeek, today: today)
        #expect(oneWeek.count == 8)     // Nov 29 ... Dec 6, every day
        #expect(oneWeek.first?.day == DayKey(2026, 11, 29))
        #expect(oneWeek.last?.day == today)
        let oneMonth = NetWorthSeries.downsample(all, range: .oneMonth, today: today)
        #expect(oneMonth.count == 31)   // Nov 6 ... Dec 6
        #expect(oneMonth.first?.day == DayKey(2026, 11, 6))
        #expect(oneMonth.last?.day == today)

        let threeMonths = NetWorthSeries.downsample(all, range: .threeMonths, today: today)
        #expect(threeMonths.count == 14)  // 0, 7, ... 91 days back
        #expect(threeMonths.last?.day == today)
        #expect(zip(threeMonths, threeMonths.dropFirst()).allSatisfy { $1.day.days(since: $0.day) == 7 })

        let sixMonths = NetWorthSeries.downsample(all, range: .sixMonths, today: today)
        #expect(sixMonths.map(\.day) == [DayKey(2026, 6, 30), DayKey(2026, 7, 31), DayKey(2026, 8, 31),
                                         DayKey(2026, 9, 30), DayKey(2026, 10, 31), DayKey(2026, 11, 30), today])

        let oneYear = NetWorthSeries.downsample(all, range: .oneYear, today: today)
        #expect(oneYear.count == 13)
        #expect(oneYear.first?.day == DayKey(2025, 12, 31))

        let everything = NetWorthSeries.downsample(all, range: .all, today: today)
        #expect(everything.first?.day == DayKey(2024, 9, 30))   // series starts Sep 28, 2024
        #expect(everything.count == 28)                        // 27 month-ends + today
        #expect(everything.last?.day == today)
    }

    @Test func downsampleDoesNotDuplicateTodayOnMonthEnd() {
        let monthEnd = DayKey(2026, 11, 30)
        let days = (0..<100).map { i in
            NetWorthDay(day: monthEnd.adding(days: -(99 - i)), totalCents: 0, cashCents: 0, investmentsCents: nil,
                        investmentsSource: .none)
        }
        let out = NetWorthSeries.downsample(days, range: .sixMonths, today: monthEnd)
        #expect(out.filter { $0.day == monthEnd }.count == 1)
        #expect(out.last?.day == monthEnd)
    }

    @Test func downsampleHandlesEmptyAndUnsorted() {
        #expect(NetWorthSeries.downsample([], range: .all, today: today).isEmpty)
        let shuffled = series(days: 40).reversed() as [NetWorthDay]
        let out = NetWorthSeries.downsample(shuffled, range: .oneMonth, today: today)
        #expect(out.map(\.day) == out.map(\.day).sorted())
    }

    // MARK: Change

    @Test func changeOverRange() throws {
        let totals: [Cents] = [100, 300, 50, 200]
        let days = totals.enumerated().map { i, t in
            NetWorthDay(day: today.adding(days: i - 3), totalCents: t, cashCents: t, investmentsCents: nil, investmentsSource: .none)
        }
        let c = try #require(NetWorthSeries.change(days, over: .all, today: today))
        #expect(c.startCents == 100 && c.endCents == 200 && c.deltaCents == 100)
        #expect(c.minCents == 50 && c.maxCents == 300)
        #expect(c.startDay == today.adding(days: -3) && c.endDay == today)
        #expect(NetWorthSeries.change([], over: .oneMonth, today: today) == nil)

        let long = series(days: 100)
        let month = try #require(NetWorthSeries.change(long, over: .oneMonth, today: today))
        #expect(month.startDay == DayKey(2026, 11, 6))
        #expect(month.deltaCents == 3_000)   // 30 days × 100
    }

    @Test func changeIgnoresNewlyTrackedInvestments() throws {
        // Cash grows 100 → 150; investments of 10,000 are first read two days ago.
        let days = [
            NetWorthDay(day: today.adding(days: -3), totalCents: 100, cashCents: 100, investmentsCents: nil, investmentsSource: .none),
            NetWorthDay(day: today.adding(days: -2), totalCents: 10_120, cashCents: 120, investmentsCents: 10_000, investmentsSource: .reading),
            NetWorthDay(day: today.adding(days: -1), totalCents: 10_130, cashCents: 130, investmentsCents: 10_000, investmentsSource: .carried),
            NetWorthDay(day: today, totalCents: 10_250, cashCents: 150, investmentsCents: 10_100, investmentsSource: .reading),
        ]
        let all = try #require(NetWorthSeries.change(days, over: .all, today: today))
        #expect(all.cashOnly && all.investmentsSince == today.adding(days: -2))
        #expect(all.deltaCents == 50)
        // A window that starts inside coverage compares totals.
        let covered = try #require(NetWorthSeries.change(Array(days.dropFirst()), over: .all, today: today))
        #expect(!covered.cashOnly && covered.investmentsSince == nil && covered.deltaCents == 130)
    }

    @Test func rangeStartDays() {
        #expect(NetWorthRange.oneWeek.startDay(today: today) == DayKey(2026, 11, 29))
        #expect(NetWorthRange.oneMonth.startDay(today: today) == DayKey(2026, 11, 6))
        #expect(NetWorthRange.oneYear.startDay(today: today) == DayKey(2025, 12, 6))
        #expect(NetWorthRange.all.startDay(today: today) == nil)
    }
}
