import Foundation

extension BudgetEngine {
    /// Pace and summary for a month against `plan` (spec 7.7). Works for the current month and past months
    /// (a past month behaves as if today were its last day; a future month as if no day had elapsed).
    ///
    /// Per line, with `E` = days elapsed, `D` = days in month, `L = D − E` days after today, `A = max(0, spent − paidRecurring)`
    /// and `R = max(0, baseline − recurringMonthly)` where `paidRecurring = max(0, recurringMonthly − upcoming)`
    /// (or the bills actually paid this month, when `inputs.paidRecurring` is given):
    /// `rate = (E/D)·(A/E) + (1 − E/D)·(R/D) = A/D + (D − E)·R/D²` cents per day (fixed categories: 0).
    /// `projected = spent + upcoming + rate × L`, computed as one exact fraction and rounded half up once.
    /// Status: on track when `projected <= target`, close when `projected <= 110% of target`, else over pace.
    /// `roomPerDay = perDay(target − spent − upcoming)` over the days left including today (`daysLeft(in:today:)`).
    public static func evaluate(_ inputs: BudgetInputs, plan: [CategoryID: Cents]) -> BudgetMonth {
        let d = Int64(inputs.month.daysInMonth)
        let elapsed: Int64
        if inputs.today < inputs.month.firstDay { elapsed = 0 }
        else if inputs.today >= inputs.month.lastDay { elapsed = d }
        else { elapsed = Int64(inputs.today.day) }
        let daysAfterToday = d - elapsed
        let daysLeft = Self.daysLeft(in: inputs.month, today: inputs.today)

        var lines: [BudgetLine] = []
        for c in eligible(inputs) {
            let target = plan[c.id] ?? 0
            let spent = inputs.spentThisMonth[c.id] ?? 0
            let upcoming = max(0, inputs.upcomingRecurring[c.id] ?? 0)
            guard plan[c.id] != nil || spent != 0 || upcoming != 0 else { continue }

            var extra: Cents = 0
            if !isFixed(c, inputs: inputs), daysAfterToday > 0 {
                let recurring = inputs.recurringMonthly[c.id] ?? 0
                let baseline = inputs.baseline[c.id] ?? 0
                let paidRecurring = inputs.paidRecurring.map { max(0, $0[c.id] ?? 0) } ?? max(0, recurring - upcoming)
                let a = max(0, spent - paidRecurring)
                let r = max(0, baseline - recurring)
                let numerator = daysAfterToday * (a * d + (d - elapsed) * r)
                let denominator = d * d
                extra = (numerator + denominator / 2) / denominator
            }
            let projected = spent + upcoming + extra
            lines.append(BudgetLine(category: c.id, targetCents: target, spentCents: spent, upcomingCents: upcoming,
                                    projectedCents: projected, status: status(projected: projected, target: target),
                                    roomPerDayCents: perDay(target - spent - upcoming, daysLeft: daysLeft)))
        }

        let planTotal = lines.reduce(Cents(0)) { $0 + $1.targetCents }
        let spent = lines.reduce(Cents(0)) { $0 + $1.spentCents }
        let bills = lines.reduce(Cents(0)) { $0 + $1.upcomingCents }
        let projectedTotal = lines.reduce(Cents(0)) { $0 + $1.projectedCents }
        let free = planTotal - spent - bills
        let summary = BudgetSummary(planTotalCents: planTotal, spentCents: spent, billsDueCents: bills,
                                    freeToSpendCents: free, safePerDayCents: perDay(free, daysLeft: daysLeft),
                                    projectedTotalCents: projectedTotal,
                                    status: status(projected: projectedTotal, target: planTotal),
                                    daysLeft: daysLeft, daysInMonth: Int(d))
        return BudgetMonth(lines: lines, summary: summary)
    }

    /// Days of `month` from `today` on, today included: every day before the month starts, none after it ends.
    /// The budget screens, `finances budget` and the widget show this as days left.
    public static func daysLeft(in month: MonthKey, today: DayKey) -> Int {
        if today < month.firstDay { return month.daysInMonth }
        if today > month.lastDay { return 0 }
        return month.daysInMonth - today.day + 1
    }

    /// Money spread over the days left (at least one), never negative: safe per day, and a line's room per day.
    public static func perDay(_ cents: Cents, daysLeft: Int) -> Cents {
        max(0, cents) / Cents(max(1, daysLeft))
    }

    static func status(projected: Cents, target: Cents) -> BudgetStatus {
        if projected <= target { return .onTrack }
        if projected * 10 <= target * 11 { return .close }
        return .overPace
    }
}
