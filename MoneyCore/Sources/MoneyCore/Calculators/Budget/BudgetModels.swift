import Foundation

/// Pre-aggregated inputs for the budget builder and pace calculator (spec 7.7). All amounts are positive cents.
public struct BudgetInputs: Sendable {
    public var month: MonthKey
    public var today: DayKey
    public var categories: [Category]
    /// 12-month average spending per category (net of refunds).
    public var baseline: [CategoryID: Cents]
    public var spentThisMonth: [CategoryID: Cents]
    /// Sum of recurring charges per category per month.
    public var recurringMonthly: [CategoryID: Cents]
    /// Recurring charges still unpaid this month, per category.
    public var upcomingRecurring: [CategoryID: Cents]
    public var takeHomeCents: Cents
    public var sideIncomeCents: Cents
    /// Recurring charges actually paid this month, per category. When nil, pace assumes the monthly recurring
    /// total minus what is still upcoming has been paid.
    public var paidRecurring: [CategoryID: Cents]?

    public init(month: MonthKey, today: DayKey, categories: [Category] = Category.seed,
                baseline: [CategoryID: Cents] = [:], spentThisMonth: [CategoryID: Cents] = [:],
                recurringMonthly: [CategoryID: Cents] = [:], upcomingRecurring: [CategoryID: Cents] = [:],
                takeHomeCents: Cents = 0, sideIncomeCents: Cents = 0,
                paidRecurring: [CategoryID: Cents]? = nil) {
        self.month = month
        self.today = today
        self.categories = categories
        self.baseline = baseline
        self.spentThisMonth = spentThisMonth
        self.recurringMonthly = recurringMonthly
        self.upcomingRecurring = upcomingRecurring
        self.takeHomeCents = takeHomeCents
        self.sideIncomeCents = sideIncomeCents
        self.paidRecurring = paidRecurring
    }

    /// Take-home plus side income.
    public var totalIncomeCents: Cents { takeHomeCents + sideIncomeCents }
}

/// Knobs for the deterministic plan builder.
public struct BuilderOptions: Sendable {
    public var incomeCents: Cents
    public var savingsGoalCents: Cents
    /// Share trimmed from flexible lines, clamped to 0...0.4.
    public var trimPercent: Double
    public var protected: Set<CategoryID>
    public var currentPlan: [CategoryID: Cents]?
    public var groceriesFloorCents: Cents

    public init(incomeCents: Cents, savingsGoalCents: Cents = 0, trimPercent: Double = 0,
                protected: Set<CategoryID> = [], currentPlan: [CategoryID: Cents]? = nil,
                groceriesFloorCents: Cents = 20_000) {
        self.incomeCents = incomeCents
        self.savingsGoalCents = savingsGoalCents
        self.trimPercent = min(max(trimPercent, 0), 0.4)
        self.protected = protected
        self.currentPlan = currentPlan
        self.groceriesFloorCents = groceriesFloorCents
    }
}

/// Problems the builder reports alongside the plan.
public enum BudgetWarning: Hashable, Sendable {
    /// The plan total is above income minus the savings goal, by this much.
    case exceedsIncome(by: Cents)
    /// A line is below the category's own recurring charges.
    case belowRecurring(category: CategoryID, recurringCents: Cents)
}

/// Builder output: a line per budgeted category.
public struct BuiltPlan: Hashable, Sendable {
    public var lines: [CategoryID: Cents]
    public var total: Cents
    public var warnings: [BudgetWarning]
}

/// Pace status of one line.
public enum BudgetStatus: String, Sendable {
    case onTrack, close, overPace

    /// The words the Budget screen and `finances` tables show.
    public var label: String {
        switch self {
        case .onTrack: "On track"
        case .close: "Close"
        case .overPace: "Over pace"
        }
    }
}

/// One category's month so far and projection.
public struct BudgetLine: Hashable, Sendable {
    public var category: CategoryID
    public var targetCents: Cents
    public var spentCents: Cents
    /// Unpaid recurring charges left this month.
    public var upcomingCents: Cents
    public var projectedCents: Cents
    public var status: BudgetStatus
    /// What is left per remaining day (including today) after spent and upcoming, never negative.
    public var roomPerDayCents: Cents
}

/// Whole-month summary.
public struct BudgetSummary: Hashable, Sendable {
    public var planTotalCents: Cents
    public var spentCents: Cents
    /// Σ upcoming recurring charges.
    public var billsDueCents: Cents
    /// Plan - spent - bills due (can be negative).
    public var freeToSpendCents: Cents
    /// Free to spend over the days left including today; 0 when free to spend is negative.
    public var safePerDayCents: Cents
    public var projectedTotalCents: Cents
    public var status: BudgetStatus
    public var daysLeft: Int
    public var daysInMonth: Int
}

extension BudgetSummary {
    /// Days left as the budget screens show them. `daysLeft` counts only the days after today (0 on the last day),
    /// but Safe per day divides by those days plus today, so in the current month today counts:
    /// "Safe per day × days left ≈ Free to spend" stays true. Another month shows `daysLeft` as it is.
    public func daysLeftShown(isCurrentMonth: Bool) -> Int { isCurrentMonth ? daysLeft + 1 : daysLeft }
}

/// Lines plus summary for a month.
public struct BudgetMonth: Sendable {
    public var lines: [BudgetLine]
    public var summary: BudgetSummary
}

/// Budget builder and pace calculator (spec 7.7). Pure integer-cent math.
public enum BudgetEngine {
    /// One budget step in cents ($25).
    public static let step: Cents = 2_500

    /// Categories that can have a budget line: spending kind, counted in the budget.
    static func eligible(_ inputs: BudgetInputs) -> [Category] {
        inputs.categories
            .filter { $0.kind == .spending && $0.countsInBudget }
            .sorted { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }
    }

    /// Fixed: marked fixed, or recurring charges make up at least 90% of a positive baseline.
    public static func isFixed(_ category: Category, inputs: BudgetInputs) -> Bool {
        if category.isFixed { return true }
        let baseline = inputs.baseline[category.id] ?? 0
        let recurring = inputs.recurringMonthly[category.id] ?? 0
        return baseline > 0 && recurring > 0 && recurring * 10 >= baseline * 9
    }

    static func roundUp(_ x: Cents) -> Cents { x <= 0 ? 0 : (x + step - 1) / step * step }
    static func roundDown(_ x: Cents) -> Cents { x <= 0 ? 0 : x / step * step }
}
