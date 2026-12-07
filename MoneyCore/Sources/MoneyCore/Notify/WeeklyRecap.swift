import Foundation

/// One line of the recap's "where it went" list.
public struct RecapCategory: Sendable, Equatable {
    public var name: String
    public var cents: Cents
    public init(name: String, cents: Cents) {
        self.name = name
        self.cents = cents
    }
}

/// A seven-day summary the app turns into a weekly notification. Pure: built from `Insights` only.
public struct WeeklyRecap: Sendable, Equatable {
    /// The 7 days ending on `end` (inclusive).
    public var range: DayRange
    /// Last day with data: min(end, insights.today).
    public var throughDay: DayKey
    /// `throughDay >= range.end`.
    public var isComplete: Bool
    public var spentCents: Cents
    /// Same number of days, one week earlier (Mon-Wed vs last Mon-Wed when the week is incomplete).
    public var previousCents: Cents
    public var topCategories: [RecapCategory]
    public var incomeCents: Cents
    /// Bills due in the 7 days after `end`.
    public var billsDueCount: Int
    public var billsDueCents: Cents
    /// Over the range, from the net worth history; nil when there are not enough days.
    public var netWorthChangeCents: Cents?
    public var title: String
    public var body: String

    /// Longest body the builder produces, in characters.
    public static let maxBodyLength = 180

    public static func build(_ insights: Insights, weekEnding end: DayKey) -> WeeklyRecap {
        let range = DayRange(end.adding(days: -6), end)
        let through = min(end, insights.today)
        let complete = through >= end
        let hasData = through >= range.start

        var spent: Cents = 0, previous: Cents = 0, income: Cents = 0
        var top: [RecapCategory] = []
        if hasData {
            let seen = DayRange(range.start, through)
            let byCategory = insights.summary.spendingByCategory(range: seen)
            spent = byCategory.values.reduce(0, +)
            previous = insights.summary.totalSpending(range: DayRange(range.start.adding(days: -7), through.adding(days: -7)))
            income = insights.summary.income(range: seen).reduce(0) { $0 + $1.cents }
            top = byCategory.filter { $0.value > 0 }
                .sorted { ($1.value, $0.key) < ($0.value, $1.key) }
                .prefix(3)
                .map { RecapCategory(name: insights.category($0.key).name, cents: $0.value) }
        }

        let dueStart = end.adding(days: 1), dueEnd = end.adding(days: 7)
        let due = insights.upcoming(days: max(1, dueEnd.days(since: insights.today) + 1))
            .filter { $0.kind == .bill && $0.day >= dueStart && $0.day <= dueEnd }
        let dueCents = due.reduce(Cents(0)) { $0 + $1.cents }

        var netChange: Cents?
        if hasData {
            let days = insights.netWorthDays
            if let open = days.last(where: { $0.day < range.start }),
               let close = days.last(where: { $0.day <= through }), close.day > open.day {
                netChange = close.totalCents - open.totalCents
            }
        }

        var recap = WeeklyRecap(range: range, throughDay: through, isComplete: complete, spentCents: spent,
                                previousCents: previous, topCategories: top, incomeCents: income,
                                billsDueCount: due.count, billsDueCents: dueCents, netWorthChangeCents: netChange,
                                title: complete ? "Your week" : "Your week so far", body: "")
        recap.body = recap.makeBody()
        return recap
    }

    // MARK: Body

    private static let locale = Locale(identifier: "en_US")
    private static func money(_ cents: Cents) -> String { MoneyFormat.string(cents, showCents: false, locale: locale) }

    private func makeBody() -> String {
        var clauses = [spendingClause()]
        if let c = categoriesClause() { clauses.append(c) }
        if let c = billsClause() { clauses.append(c) }
        if let c = netWorthClause() { clauses.append(c) }
        while clauses.count > 1, clauses.joined(separator: " ").count > Self.maxBodyLength { clauses.removeLast() }
        return clauses.joined(separator: " ")
    }

    private func spendingClause() -> String {
        let m = Self.money
        guard spentCents != 0 else { return isComplete ? "No spending this week." : "No spending so far this week." }
        let head = isComplete ? "You spent \(m(spentCents))" : "You spent \(m(spentCents)) so far"
        guard previousCents > 0 else { return head + "." }
        let basis = isComplete ? "last week" : "the same days last week"
        let diff = spentCents - previousCents
        if diff == 0 || m(spentCents) == m(previousCents) { return head + ", about the same as \(basis)." }
        return head + ", \(m(abs(diff))) \(diff < 0 ? "less" : "more") than \(basis)."
    }

    private func categoriesClause() -> String? {
        guard spentCents > 0, !topCategories.isEmpty else { return nil }
        let items = topCategories.map { "\($0.name) (\(Self.money($0.cents)))" }
        let list: String
        switch items.count {
        case 1: list = items[0]
        case 2: list = items[0] + " and " + items[1]
        default: list = items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
        }
        return "Most went to \(list)."
    }

    private func billsClause() -> String? {
        guard billsDueCount > 0 else { return nil }
        return "\(billsDueCount) \(billsDueCount == 1 ? "bill" : "bills") due next week, \(Self.money(billsDueCents))."
    }

    private func netWorthClause() -> String? {
        guard let change = netWorthChangeCents, change != 0, Self.money(change) != "$0" else { return nil }
        return "Net worth \(change > 0 ? "up" : "down") \(Self.money(abs(change)))."
    }
}
