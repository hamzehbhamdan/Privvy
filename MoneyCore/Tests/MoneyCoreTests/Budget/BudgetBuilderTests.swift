import Testing
@testable import MoneyCore

@Suite struct BudgetBuilderTests {
    let month = MonthKey(year: 2026, month: 12)
    let today = DayKey(2026, 12, 4)

    func inputs(baseline: [CategoryID: Cents], recurring: [CategoryID: Cents] = [:]) -> BudgetInputs {
        BudgetInputs(month: month, today: today, baseline: baseline, recurringMonthly: recurring)
    }

    func options(income: Cents = 10_000_000, savings: Cents = 0, trim: Double = 0,
                 protected: Set<CategoryID> = [], current: [CategoryID: Cents]? = nil,
                 floor: Cents = 20_000) -> BuilderOptions {
        BuilderOptions(incomeCents: income, savingsGoalCents: savings, trimPercent: trim,
                       protected: protected, currentPlan: current, groceriesFloorCents: floor)
    }

    @Test func fixedRoundsUpFlexibleRoundsNearestAfterTrim() {
        let plan = BudgetEngine.build(inputs(baseline: [.household: 150_100, .dining: 41_000, .shopping: 31_249]),
                                      options: options(trim: 0.10))
        #expect(plan.lines[.household] == 152_500)           // isFixed: 1501.00 up to 1525.00
        #expect(plan.lines[.dining] == 37_500)               // 369.00 -> nearest $25 = 375.00
        #expect(plan.lines[.shopping] == 27_500)             // 281.241 -> 275.00
        #expect(plan.warnings.isEmpty)
    }

    @Test func exactMultiplesAndZeroTrim() {
        let plan = BudgetEngine.build(inputs(baseline: [.household: 150_000, .dining: 40_000]), options: options())
        #expect(plan.lines[.household] == 150_000)
        #expect(plan.lines[.dining] == 40_000)
        #expect(plan.total == plan.lines.values.reduce(0, +))
    }

    @Test func halfRoundsUp() {
        // 1250 cents is exactly half a step.
        let plan = BudgetEngine.build(inputs(baseline: [.dining: 11_250]), options: options())
        #expect(plan.lines[.dining] == 12_500)
        let below = BudgetEngine.build(inputs(baseline: [.dining: 11_249]), options: options())
        #expect(below.lines[.dining] == 10_000)
    }

    @Test func trimIsClamped() {
        let plan = BudgetEngine.build(inputs(baseline: [.dining: 100_000]), options: options(trim: 0.9))
        #expect(plan.lines[.dining] == 60_000)  // clamped to 40%
        #expect(BuilderOptions(incomeCents: 0, trimPercent: -1).trimPercent == 0)
    }

    @Test func recurringDominatedCategoryIsFixed() {
        // 4700 / 5100 = 92%: fixed, so rounded up instead of trimmed.
        let a = BudgetEngine.build(inputs(baseline: [.software: 5_100], recurring: [.software: 4_700]),
                                   options: options(trim: 0.4))
        #expect(a.lines[.software] == 7_500)
        // 4500 / 5100 = 88%: flexible.
        let b = BudgetEngine.build(inputs(baseline: [.software: 5_100], recurring: [.software: 4_500]),
                                   options: options(trim: 0))
        #expect(b.lines[.software] == 5_000)
        // Exactly 90% counts as fixed.
        let c = BudgetEngine.build(inputs(baseline: [.software: 10_000], recurring: [.software: 9_000]),
                                   options: options(trim: 0.4))
        #expect(c.lines[.software] == 10_000)
    }

    @Test func protectedKeepsLargerOfBaselineAndCurrentPlan() {
        let base: [CategoryID: Cents] = [.dining: 41_000, .shopping: 41_000, .fitness: 41_000]
        let plan = BudgetEngine.build(inputs(baseline: base),
                                      options: options(trim: 0.4, protected: [.dining, .shopping],
                                                       current: [.dining: 50_000, .shopping: 20_000]))
        #expect(plan.lines[.dining] == 50_000)     // current plan is larger
        #expect(plan.lines[.shopping] == 42_500)   // baseline (rounded up) is larger
        #expect(plan.lines[.fitness] == 25_000)    // unprotected: 246.00 -> 250.00
    }

    @Test func groceriesFloor() {
        let low = BudgetEngine.build(inputs(baseline: [.groceries: 30_000]), options: options(trim: 0.4))
        #expect(low.lines[.groceries] == 20_000)   // 180.00 trimmed, floored to 200.00
        let none = BudgetEngine.build(inputs(baseline: [:]), options: options())
        #expect(none.lines[.groceries] == 20_000)
        let custom = BudgetEngine.build(inputs(baseline: [.groceries: 30_000]), options: options(trim: 0.4, floor: 50_000))
        #expect(custom.lines[.groceries] == 50_000)
    }

    @Test func scaleDownProportionallyAndRoundsDown() {
        // Fixed 400.00; flexible dining 600.00, shopping 400.00, groceries 300.00; income 1000.00.
        let plan = BudgetEngine.build(
            inputs(baseline: [.household: 40_000, .dining: 60_000, .shopping: 40_000, .groceries: 30_000]),
            options: options(income: 100_000))
        // First pass would take groceries to 125.00, below the 200.00 floor: pin it and rescale the rest.
        #expect(plan.lines[.household] == 40_000)
        #expect(plan.lines[.groceries] == 20_000)
        #expect(plan.lines[.dining] == 22_500)    // 600 * 400/1000 = 240 -> 225
        #expect(plan.lines[.shopping] == 15_000)  // 160 -> 150
        #expect(plan.total == 97_500)
        #expect(plan.total <= 100_000)
        #expect(plan.warnings.isEmpty)
    }

    @Test func scaleDownRespectsSavingsGoalAndProtected() {
        let plan = BudgetEngine.build(
            inputs(baseline: [.household: 100_000, .dining: 100_000, .shopping: 100_000, .fitness: 100_000]),
            options: options(income: 400_000, savings: 50_000, protected: [.fitness], current: [:]))
        // Spendable 3500.00. Pinned: household 1000 + fitness 1000. Groceries (floor 200.00) would fall below its
        // floor, so it is pinned too and dining and shopping share the remaining 1300.
        #expect(plan.lines[.household] == 100_000)
        #expect(plan.lines[.fitness] == 100_000)
        #expect(plan.lines[.groceries] == 20_000)
        #expect(plan.lines[.dining] == 65_000)
        #expect(plan.lines[.shopping] == 65_000)
        #expect(plan.total == 350_000)
        #expect(plan.warnings.isEmpty)
    }

    @Test func exceedsIncomeWarningWhenFixedAndFloorAreTooBig() {
        let plan = BudgetEngine.build(inputs(baseline: [.household: 40_000, .dining: 30_000]),
                                      options: options(income: 50_000))
        #expect(plan.lines[.household] == 40_000)
        #expect(plan.lines[.dining] == 0)
        #expect(plan.lines[.groceries] == 20_000)
        #expect(plan.total == 60_000)
        #expect(plan.warnings.contains(.exceedsIncome(by: 10_000)))
    }

    @Test func exceedsAccountsForSavingsGoal() {
        let plan = BudgetEngine.build(inputs(baseline: [.household: 40_000]),
                                      options: options(income: 100_000, savings: 50_000))
        // 400 + 200 groceries floor = 600 vs 500 spendable.
        #expect(plan.warnings == [.exceedsIncome(by: 10_000)])
    }

    @Test func belowRecurringWarning() {
        // 20000 baseline, 15000 recurring (75%: flexible). 40% trim -> 12000 -> 12500 < 15000.
        let plan = BudgetEngine.build(inputs(baseline: [.dining: 20_000], recurring: [.dining: 15_000]),
                                      options: options(trim: 0.4))
        #expect(plan.lines[.dining] == 12_500)
        #expect(plan.warnings == [.belowRecurring(category: .dining, recurringCents: 15_000)])
    }

    @Test func onlyBudgetableCategoriesGetLines() {
        let plan = BudgetEngine.build(
            inputs(baseline: [.work: 90_000, .salary: 500_000, .transfer: 1_000, .dining: 10_000]),
            options: options())
        #expect(plan.lines[.work] == nil)        // countsInBudget == false
        #expect(plan.lines[.salary] == nil)      // income
        #expect(plan.lines[.transfer] == nil)
        #expect(plan.lines[.uncategorized] == nil)
        #expect(plan.lines[.dining] == 10_000)

        let withUncat = BudgetEngine.build(inputs(baseline: [.uncategorized: 5_000]), options: options())
        #expect(withUncat.lines[.uncategorized] == 5_000)
    }

    @Test func noIncomeSkipsScaling() {
        let plan = BudgetEngine.build(inputs(baseline: [.dining: 40_000]), options: options(income: 0))
        #expect(plan.lines[.dining] == 40_000)
        #expect(plan.warnings.isEmpty)
    }
}
