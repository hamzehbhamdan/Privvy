import Foundation

extension BudgetEngine {
    /// Builds a plan from baselines (spec 7.7).
    ///
    /// - Protected lines: `max(baseline rounded up to $25, current plan line)`.
    /// - Fixed lines (see `isFixed`): baseline rounded up to $25.
    /// - Flexible lines: `baseline × (1 − trim)` rounded to the nearest $25 (half up).
    /// - Groceries is never below `groceriesFloorCents`.
    /// - If the total exceeds `income − savings`, unprotected flexible lines are scaled down proportionally and
    ///   rounded *down* to $25 (so rounding cannot push the total back over); groceries is pinned at its floor if
    ///   scaling would go below it, and the rest are rescaled. Skipped when `incomeCents <= 0` (no income given).
    /// - Only spending categories that count in the budget get a line; Uncategorized only with a baseline.
    public static func build(_ inputs: BudgetInputs, options: BuilderOptions) -> BuiltPlan {
        let trimBP = Int64((options.trimPercent * 10_000).rounded())
        var lines: [CategoryID: Cents] = [:]
        var pinned = Set<CategoryID>()
        var flexible: [CategoryID: Cents] = [:]

        let categories = eligible(inputs).filter {
            $0.id != .uncategorized || (inputs.baseline[$0.id] ?? 0) > 0
        }
        for c in categories {
            let baseline = max(0, inputs.baseline[c.id] ?? 0)
            var line: Cents
            if options.protected.contains(c.id) {
                line = max(roundUp(baseline), options.currentPlan?[c.id] ?? 0)
                pinned.insert(c.id)
            } else if isFixed(c, inputs: inputs) {
                line = roundUp(baseline)
                pinned.insert(c.id)
            } else {
                // Exact: baseline × (10000 − bp) / 10000 → nearest 2500, half up.
                let numerator = baseline * (10_000 - trimBP)
                let unit = step * 10_000
                line = (numerator + unit / 2) / unit * step
            }
            if c.id == .groceries { line = max(line, options.groceriesFloorCents) }
            if !pinned.contains(c.id) { flexible[c.id] = line }
            lines[c.id] = line
        }

        let target = options.incomeCents - options.savingsGoalCents
        if options.incomeCents > 0, lines.values.reduce(0, +) > target {
            var pins = pinned
            for _ in 0..<2 {
                let pinnedSum = pins.reduce(Cents(0)) { $0 + (lines[$1] ?? 0) }
                let scalable = flexible.keys.filter { !pins.contains($0) }
                let scalableSum = scalable.reduce(Cents(0)) { $0 + (flexible[$1] ?? 0) }
                guard scalableSum > 0 else { break }
                let available = max(0, target - pinnedSum)
                var groceriesBelowFloor = false
                for id in scalable {
                    let scaled = roundDown((flexible[id] ?? 0) * available / scalableSum)
                    lines[id] = scaled
                    if id == .groceries, scaled < options.groceriesFloorCents {
                        groceriesBelowFloor = true
                    }
                }
                guard groceriesBelowFloor else { break }
                lines[.groceries] = options.groceriesFloorCents
                pins.insert(.groceries)
            }
        }

        let total = lines.values.reduce(0, +)
        var warnings: [BudgetWarning] = []
        if options.incomeCents > 0, total > target {
            warnings.append(.exceedsIncome(by: total - target))
        }
        for id in lines.keys.sorted() {
            let recurring = inputs.recurringMonthly[id] ?? 0
            if recurring > (lines[id] ?? 0) {
                warnings.append(.belowRecurring(category: id, recurringCents: recurring))
            }
        }
        return BuiltPlan(lines: lines, total: total, warnings: warnings)
    }
}
