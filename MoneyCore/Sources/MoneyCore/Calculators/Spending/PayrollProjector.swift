import Foundation

/// A detected salary pattern.
public struct PayrollSchedule: Sendable, Hashable {
    /// `.semimonthly`, `.biweekly` or `.monthly`.
    public var cadence: Cadence
    /// Median of the last three deposits.
    public var typicalCents: Cents
    public var lastDay: DayKey
    /// Monthly only: day of month, or nil when paid on the last business day.
    public var monthlyDay: Int?
}

/// A salary deposit still to come.
public struct ExpectedDeposit: Sendable, Hashable {
    public var day: DayKey
    public var cents: Cents
    /// Expected before today and not yet seen (a few days late).
    public var isOverdue: Bool
}

/// Detects the salary cadence from deposits and projects the ones still due (spec 7.4).
public struct PayrollProjector: Sendable {
    public let schedule: PayrollSchedule?
    private let receipts: [(day: DayKey, cents: Cents)]

    /// Uses deposits in category `.salary` (negative amounts, Plaid sign). Pending deposits count as
    /// received but are not used to detect the cadence.
    public init(transactions: [Transaction]) {
        let salary = transactions.filter { ($0.categoryID ?? $0.userCategoryID) == .salary && $0.amountCents < 0 }
        func daily(_ rows: [Transaction]) -> [(day: DayKey, cents: Cents)] {
            Dictionary(grouping: rows, by: \.day).map { (day: $0.key, cents: -$0.value.reduce(0) { $0 + $1.amountCents }) }
                .sorted { $0.day < $1.day }
        }
        self.receipts = daily(salary)
        self.schedule = Self.detect(daily(salary.filter { !$0.pending }))
    }

    /// Salary deposits expected in `month` that have not arrived yet, soonest first.
    /// Expected days before `today` that are still missing show up as overdue for up to five days.
    public func expected(month: MonthKey, today: DayKey) -> [ExpectedDeposit] {
        guard let s = schedule else { return [] }
        var unmatched = receipts
        var out: [ExpectedDeposit] = []
        for day in Self.paydays(of: s, in: month) {
            // A deposit within 3 days (before or after) of the expected day counts as that payday.
            if let i = unmatched.indices
                .filter({ abs(unmatched[$0].day.days(since: day)) <= 3 })
                .min(by: { abs(unmatched[$0].day.days(since: day)) < abs(unmatched[$1].day.days(since: day)) }) {
                unmatched.remove(at: i)
                continue
            }
            if day >= today { out.append(ExpectedDeposit(day: day, cents: s.typicalCents, isOverdue: false)) }
            else if today.days(since: day) <= 5 { out.append(ExpectedDeposit(day: day, cents: s.typicalCents, isOverdue: true)) }
        }
        return out.sorted { $0.day < $1.day }
    }

    // MARK: - Calendar helpers

    /// Weekday 1...5 (Mon-Fri).
    public static func isBusinessDay(_ d: DayKey) -> Bool { (1...5).contains(d.weekday) }

    /// The nearest business day on or before `d`.
    public static func rollBack(_ d: DayKey) -> DayKey {
        var x = d
        while !isBusinessDay(x) { x = x.adding(days: -1) }
        return x
    }

    /// Last business day of a month.
    public static func lastBusinessDay(of m: MonthKey) -> DayKey { rollBack(m.lastDay) }

    /// Semimonthly paydays: the 15th and the last day, each rolled back to a business day.
    public static func semimonthlyPaydays(in m: MonthKey) -> [DayKey] {
        [rollBack(DayKey(m.year, m.month, 15)), lastBusinessDay(of: m)]
    }

    // MARK: - Detection

    static func paydays(of s: PayrollSchedule, in m: MonthKey) -> [DayKey] {
        switch s.cadence {
        case .semimonthly: return semimonthlyPaydays(in: m)
        case .biweekly:
            return DayRange(m.firstDay, m.lastDay).days.filter { (($0.days(since: s.lastDay) % 14) + 14) % 14 == 0 }
        default:
            if let d = s.monthlyDay { return [rollBack(DayKey(m.year, m.month, min(d, m.daysInMonth)))] }
            return [lastBusinessDay(of: m)]
        }
    }

    static func detect(_ deposits: [(day: DayKey, cents: Cents)]) -> PayrollSchedule? {
        guard deposits.count >= 2 else { return nil }
        let recent = Array(deposits.suffix(6))
        let last = recent[recent.count - 1].day
        let typical = RecurringDetector.median(deposits.suffix(3).map(\.cents))

        // Semimonthly: every deposit lands on the 15th or last business day (up to 2 days early), both seen.
        var seenMid = false, seenEnd = false, allMatch = true
        for d in recent {
            let m = d.day.monthKey
            let mid = rollBack(DayKey(m.year, m.month, 15)), end = lastBusinessDay(of: m)
            if (0...2).contains(mid.days(since: d.day)) { seenMid = true }
            else if (0...2).contains(end.days(since: d.day)) { seenEnd = true }
            else { allMatch = false }
        }
        if allMatch && seenMid && seenEnd {
            return PayrollSchedule(cadence: .semimonthly, typicalCents: typical, lastDay: last, monthlyDay: nil)
        }

        let gaps = zip(recent.dropFirst(), recent).map { $0.day.days(since: $1.day) }
        if gaps.filter({ (13...15).contains($0) }).count * 3 >= gaps.count * 2 {
            return PayrollSchedule(cadence: .biweekly, typicalCents: typical, lastDay: last, monthlyDay: nil)
        }
        if gaps.filter({ (25...35).contains($0) }).count * 3 >= gaps.count * 2 {
            let onLastBiz = recent.suffix(3).allSatisfy { $0.day == lastBusinessDay(of: $0.day.monthKey) }
            let dom = RecurringDetector.median(recent.suffix(3).map { Cents($0.day.day) })
            return PayrollSchedule(cadence: .monthly, typicalCents: typical, lastDay: last,
                                   monthlyDay: onLastBiz ? nil : Int(dom))
        }
        return nil
    }
}
