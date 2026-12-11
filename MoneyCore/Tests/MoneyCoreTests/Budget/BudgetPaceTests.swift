import Testing
@testable import MoneyCore

@Suite struct BudgetPaceTests {
    let month = MonthKey(year: 2026, month: 12)   // 31 days

    /// Dec 4 of 31: dining baseline $600, $200 of it recurring, $300 spent of which $150 was recurring (paid),
    /// $50 of recurring still to come.
    func diningInputs(today: DayKey = DayKey(2026, 12, 4)) -> BudgetInputs {
        BudgetInputs(month: month, today: today,
                     baseline: [.dining: 60_000, .household: 150_000],
                     spentThisMonth: [.dining: 30_000, .household: 150_000],
                     recurringMonthly: [.dining: 20_000],
                     upcomingRecurring: [.dining: 5_000])
    }

    func line(_ m: BudgetMonth, _ id: CategoryID) -> BudgetLine? { m.lines.first { $0.category == id } }

    @Test func projectionOnDec4MatchesHandMath() throws {
        // E = 4, D = 31, daysLeft = 27. paidRecurring = 200 - 50 = 150, A = 300 - 150 = 150.00, R = 600 - 200 = 400.00.
        // rate = 4/31 * (15000/4) + 27/31 * (40000/31) = 483.871 + 1123.829 = 1607.70 cents/day
        // extra = 27 * rate = 43407.9 -> 43408; projected = 30000 + 5000 + 43408.
        let m = BudgetEngine.evaluate(diningInputs(), plan: [.dining: 80_000, .household: 150_000])
        let dining = try #require(line(m, .dining))
        #expect(dining.projectedCents == 78_408)
        #expect(dining.status == .onTrack)
        // room = (80000 - 30000 - 5000) / 28 = 1607.14 -> 1607
        #expect(dining.roomPerDayCents == 1_607)
        #expect(dining.spentCents == 30_000 && dining.upcomingCents == 5_000)
    }

    @Test func statusThresholds() throws {
        func status(target: Cents) throws -> BudgetStatus {
            let m = BudgetEngine.evaluate(diningInputs(), plan: [.dining: target])
            return try #require(line(m, .dining)).status
        }
        #expect(try status(target: 78_408) == .onTrack)      // projected <= target
        #expect(try status(target: 78_407) == .close)
        #expect(try status(target: 71_280) == .close)        // 78408 <= 1.1 * 71280 = 78408
        #expect(try status(target: 71_279) == .overPace)
    }

    @Test func fixedCategoryHasZeroRate() throws {
        var inputs = diningInputs()
        inputs.spentThisMonth[.household] = 40_000
        let m = BudgetEngine.evaluate(inputs, plan: [.household: 150_000])
        let h = try #require(line(m, .household))
        #expect(h.projectedCents == 40_000)       // spent + upcoming, no rate
        #expect(h.status == .onTrack)
    }

    @Test func recurringDominatedCategoryIsTreatedAsFixed() throws {
        let inputs = BudgetInputs(month: month, today: DayKey(2026, 12, 4),
                                  baseline: [.software: 10_000], spentThisMonth: [.software: 4_000],
                                  recurringMonthly: [.software: 9_500], upcomingRecurring: [.software: 5_500])
        let m = BudgetEngine.evaluate(inputs, plan: [.software: 10_000])
        #expect(try #require(line(m, .software)).projectedCents == 9_500)
    }

    @Test func targetZeroWithSpendingIsOverPace() throws {
        var inputs = diningInputs()
        inputs.spentThisMonth[.shopping] = 1_000
        let m = BudgetEngine.evaluate(inputs, plan: [.dining: 80_000])
        let shopping = try #require(line(m, .shopping))   // no plan line, still shown
        #expect(shopping.targetCents == 0)
        #expect(shopping.status == .overPace)
        #expect(shopping.roomPerDayCents == 0)
        // A zero target with nothing spent and nothing projected is fine.
        let none = BudgetEngine.evaluate(BudgetInputs(month: month, today: DayKey(2026, 12, 4)), plan: [.shopping: 0])
        #expect(try #require(line(none, .shopping)).status == .onTrack)
    }

    @Test func monthSummary() {
        let m = BudgetEngine.evaluate(diningInputs(), plan: [.dining: 80_000, .household: 150_000])
        let s = m.summary
        #expect(s.planTotalCents == 230_000)
        #expect(s.spentCents == 180_000)
        #expect(s.billsDueCents == 5_000)
        #expect(s.freeToSpendCents == 45_000)
        #expect(s.safePerDayCents == 1_607)     // 45000 / 28
        #expect(s.projectedTotalCents == 228_408)
        #expect(s.status == .onTrack)
        #expect(s.daysLeft == 28 && s.daysInMonth == 31)   // the 4th through the 31st
    }

    @Test func daysLeftCountTodayAndStopAtTheMonth() {
        let dec = MonthKey(year: 2026, month: 12)
        #expect(BudgetEngine.daysLeft(in: dec, today: DayKey(2026, 11, 30)) == 31)
        #expect(BudgetEngine.daysLeft(in: dec, today: DayKey(2026, 12, 1)) == 31)
        #expect(BudgetEngine.daysLeft(in: dec, today: DayKey(2026, 12, 31)) == 1)
        #expect(BudgetEngine.daysLeft(in: dec, today: DayKey(2027, 1, 1)) == 0)
        #expect(BudgetEngine.perDay(31_000, daysLeft: 0) == 31_000)
        #expect(BudgetEngine.perDay(-500, daysLeft: 3) == 0)
    }

    @Test func negativeFreeToSpendGivesZeroSafePerDay() {
        let m = BudgetEngine.evaluate(diningInputs(), plan: [.dining: 20_000])
        #expect(m.summary.freeToSpendCents == 20_000 - 180_000 - 5_000)  // household is spent but unplanned
        #expect(m.summary.safePerDayCents == 0)
    }

    @Test func pastMonthUsesLastDayAsToday() throws {
        let inputs = diningInputs(today: DayKey(2027, 1, 15))
        let m = BudgetEngine.evaluate(inputs, plan: [.dining: 80_000, .household: 150_000])
        let dining = try #require(line(m, .dining))
        #expect(dining.projectedCents == 35_000)     // spent + upcoming, no days left
        #expect(m.summary.daysLeft == 0)
        #expect(m.summary.safePerDayCents == 45_000) // divided by 1
        #expect(dining.roomPerDayCents == 45_000)
    }

    @Test func lastDayOfCurrentMonthHasNoRateLeft() throws {
        let m = BudgetEngine.evaluate(diningInputs(today: DayKey(2026, 12, 31)), plan: [.dining: 80_000])
        #expect(try #require(line(m, .dining)).projectedCents == 35_000)
    }

    @Test func firstDayUsesBaselineOnly() throws {
        // E = 1: A/D + (D-1)R/D^2 with A = 0 (nothing spent yet), R = 400.00: 30 * 40000 / 961 * ...
        let inputs = BudgetInputs(month: month, today: DayKey(2026, 12, 1), baseline: [.dining: 60_000],
                                  recurringMonthly: [.dining: 20_000])
        let m = BudgetEngine.evaluate(inputs, plan: [.dining: 60_000])
        // extra = 30 * (0 + 30 * 40000) / 961 = 36_000_000 / 961 = 37461.0 -> 37461
        #expect(try #require(line(m, .dining)).projectedCents == 37_461)
    }

    @Test func excludedCategoriesAreIgnored() {
        var inputs = diningInputs()
        inputs.spentThisMonth[.work] = 99_999
        inputs.spentThisMonth[.salary] = 99_999
        let m = BudgetEngine.evaluate(inputs, plan: [.work: 5_000, .dining: 80_000])
        #expect(line(m, .work) == nil)
        #expect(line(m, .salary) == nil)
    }

    @Test func linesFollowCategorySortOrder() {
        let m = BudgetEngine.evaluate(diningInputs(), plan: [.dining: 80_000, .household: 150_000])
        #expect(m.lines.map(\.category) == [.household, .dining])
    }
}
