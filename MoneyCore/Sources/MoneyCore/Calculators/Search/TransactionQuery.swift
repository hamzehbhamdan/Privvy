import Foundation

/// A time window named the way people say it ("last month", "November"). Resolved against "today".
public enum QueryPeriod: Hashable, Sendable, Codable {
    case today, yesterday, thisWeek, lastWeek, thisMonth, lastMonth, thisYear, lastYear
    /// The last N days including today.
    case lastDays(Int)
    case month(MonthKey)
    case year(Int)
    case between(DayRange)

    /// Weeks start on Sunday. Ranges never run past today. Nil when the period hasn't started yet
    /// (a month or year after today), so it matches nothing.
    public func range(today: DayKey) -> DayRange? {
        func capped(_ r: DayRange) -> DayRange? { r.start > today ? nil : DayRange(r.start, min(r.end, today)) }
        switch self {
        case .today: return DayRange(today, today)
        case .yesterday: let y = today.adding(days: -1); return DayRange(y, y)
        case .thisWeek: return DayRange(today.adding(days: -today.weekday), today)
        case .lastWeek:
            let start = today.adding(days: -today.weekday - 7)
            return DayRange(start, start.adding(days: 6))
        case .thisMonth: return DayRange(today.monthKey.firstDay, today)
        case .lastMonth: let m = today.monthKey.previous; return DayRange(m.firstDay, m.lastDay)
        case .thisYear: return DayRange(DayKey(today.year, 1, 1), today)
        case .lastYear: return DayRange(DayKey(today.year - 1, 1, 1), DayKey(today.year - 1, 12, 31))
        case .lastDays(let n): return DayRange(today.adding(days: -(max(n, 1) - 1)), today)
        case .month(let m): return capped(DayRange(m.firstDay, m.lastDay))
        case .year(let y): return capped(DayRange(DayKey(y, 1, 1), DayKey(y, 12, 31)))
        case .between(let r): return r
        }
    }

    /// Short label for a filter chip.
    public func label(today: DayKey) -> String {
        switch self {
        case .today: "Today"
        case .yesterday: "Yesterday"
        case .thisWeek: "This week"
        case .lastWeek: "Last week"
        case .thisMonth: "This month"
        case .lastMonth: "Last month"
        case .thisYear: "This year"
        case .lastYear: "Last year"
        case .lastDays(let n): "Last \(n) days"
        case .month(let m): m.year == today.year ? Self.monthNames[m.month - 1] : "\(Self.monthNames[m.month - 1]) \(m.year)"
        case .year(let y): String(y)
        case .between(let r): "\(r.start.iso) to \(r.end.iso)"
        }
    }

    static let monthNames = ["January", "February", "March", "April", "May", "June", "July", "August",
                             "September", "October", "November", "December"]

    /// The most recent month with this number that has started by `today`.
    public static func recentMonth(_ month: Int, today: DayKey) -> MonthKey {
        let year = month <= today.month ? today.year : today.year - 1
        return MonthKey(year: year, month: month)
    }
}

/// Which way money moved.
public enum QueryDirection: String, Hashable, Sendable, Codable, CaseIterable {
    /// Every row, including transfers.
    case any
    /// Rows that count as spending (refunds included, they reduce totals).
    case spending
    /// Rows that count as income.
    case income
    /// Spending rows with money coming back.
    case refunds
}

/// A structured transaction search. Built by `QueryParser` or the on-device model, run deterministically here.
public struct TransactionQuery: Hashable, Sendable, Codable {
    /// Words that must all appear in the merchant, raw name, note or category name.
    public var text: String
    public var categoryIDs: [CategoryID]
    public var accountIDs: [String]
    /// Bounds on the absolute amount, inclusive.
    public var minCents: Cents?
    public var maxCents: Cents?
    public var period: QueryPeriod?
    public var direction: QueryDirection

    public init(text: String = "", categoryIDs: [CategoryID] = [], accountIDs: [String] = [], minCents: Cents? = nil,
                maxCents: Cents? = nil, period: QueryPeriod? = nil, direction: QueryDirection = .any) {
        self.text = text
        self.categoryIDs = categoryIDs
        self.accountIDs = accountIDs
        self.minCents = minCents
        self.maxCents = maxCents
        self.period = period
        self.direction = direction
    }

    public var isEmpty: Bool {
        words.isEmpty && categoryIDs.isEmpty && accountIDs.isEmpty && minCents == nil && maxCents == nil
            && period == nil && direction == .any
    }

    /// Search words, lowercased, with punctuation kept inside words ("trader joe's" → ["trader", "joes"]).
    public var words: [String] {
        text.lowercased()
            .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    /// Whether one classified row matches. `categoryName` resolves names for text matching.
    public func matches(_ row: ClassifiedTransaction, today: DayKey, categoryName: (CategoryID) -> String) -> Bool {
        let t = row.txn
        if let period {
            guard let range = period.range(today: today), range.contains(t.day) else { return false }
        }
        if !categoryIDs.isEmpty, !categoryIDs.contains(row.categoryID) { return false }
        if !accountIDs.isEmpty, !accountIDs.contains(t.accountID) { return false }
        let size = abs(t.amountCents)
        if let minCents, size < minCents { return false }
        if let maxCents, size > maxCents { return false }
        switch direction {
        case .any: break
        case .spending: if row.flow != .spending { return false }
        case .income: if row.flow != .income { return false }
        case .refunds: if row.flow != .spending || t.amountCents >= 0 { return false }
        }
        let needles = words
        if !needles.isEmpty {
            let hay = Self.haystack(row, categoryName: categoryName)
            for w in needles where !hay.contains(w) { return false }
        }
        return true
    }

    static func haystack(_ row: ClassifiedTransaction, categoryName: (CategoryID) -> String) -> String {
        let t = row.txn
        let raw = "\(t.merchantName ?? "") \(t.name) \(MerchantNormalizer.normalize(t)) \(t.note ?? "") \(categoryName(row.categoryID))"
        return raw.lowercased().replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "")
    }
}

/// Result of running a query: rows newest first, plus totals the UI and Ask can quote.
public struct TransactionSearchResult: Sendable {
    public var rows: [ClassifiedTransaction]
    /// Net spending of the matched rows (refunds subtract).
    public var spendingCents: Cents
    /// Income of the matched rows, as a positive number.
    public var incomeCents: Cents

    public var count: Int { rows.count }
}

public enum TransactionSearch {
    public static func run(_ query: TransactionQuery, rows: [ClassifiedTransaction], today: DayKey,
                           categoryName: (CategoryID) -> String) -> TransactionSearchResult {
        let hits = rows.filter { query.matches($0, today: today, categoryName: categoryName) }
            .sorted { ($0.txn.day, $0.txn.id) > ($1.txn.day, $1.txn.id) }
        var spending: Cents = 0, income: Cents = 0
        for r in hits {
            switch r.flow {
            case .spending: spending += r.txn.amountCents
            case .income: income -= r.txn.amountCents
            default: break
            }
        }
        return TransactionSearchResult(rows: hits, spendingCents: spending, incomeCents: income)
    }
}
