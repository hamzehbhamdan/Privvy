import Foundation

extension QueryParser {
    /// The period a question names ("last month", "this past month", "in October", "2025"), or nil when it names
    /// none, or more than one ("October vs November" is for the model to split up).
    /// Same rules as the search box: "last month" is the previous calendar month, "past month" the last 30 days.
    public static func period(in text: String, today: DayKey) -> QueryPeriod? {
        var s = " " + text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'") + " "
        guard let first = parsePeriod(&s, today: today) else { return nil }
        return parsePeriod(&s, today: today) == nil ? first : nil
    }
}

extension QueryPeriod {
    /// Words for an answer: "this month", "in November", "in the last 30 days", "last week", "in 2025".
    public func phrase(today: DayKey) -> String {
        switch self {
        case .today: return "today"
        case .yesterday: return "yesterday"
        case .thisWeek: return "this week"
        case .lastWeek: return "last week"
        case .thisMonth: return "this month"
        case .lastMonth: return "in " + Self.monthNames[today.monthKey.previous.month - 1]
        case .thisYear: return "this year"
        case .lastYear: return "in \(today.year - 1)"
        case .lastDays(let n): return n == 1 ? "today" : "in the last \(n) days"
        case .month(let m): return "in " + Self.monthNames[m.month - 1] + (m.year == today.year ? "" : " \(m.year)")
        case .year(let y): return "in \(y)"
        case .between(let r):
            // "since Nov 26": a range up to today, as "since X" reads.
            if r.end == today, r.start < today { return "since \(r.start.shortLabel(today: today))" }
            return "from \(r.start.shortLabel(today: today)) to \(r.end.shortLabel(today: today))"
        }
    }
}

extension DayKey {
    /// "Nov 3", or "Nov 3, 2025" outside `today`'s year.
    public func shortLabel(today: DayKey) -> String {
        let m = String(QueryPeriod.monthNames[month - 1].prefix(3))
        return year == today.year ? "\(m) \(day)" : "\(m) \(day), \(year)"
    }
}

extension DayRange {
    /// Compact dates for a citation: "Dec 7", "Nov 1–30", "Nov 8 – Dec 7", "Dec 20, 2025 – Jan 4".
    public func shortLabel(today: DayKey) -> String {
        let month = { (d: DayKey) in String(QueryPeriod.monthNames[d.month - 1].prefix(3)) }
        if start == end { return start.shortLabel(today: today) }
        if start.year == end.year, start.month == end.month {
            let tail = end.year == today.year ? "" : ", \(end.year)"
            return "\(month(start)) \(start.day)–\(end.day)\(tail)"
        }
        return "\(start.shortLabel(today: today)) – \(end.shortLabel(today: today))"
    }
}

extension DayRange {
    /// Words for an answer about this range: "this month", "in November", "this year", "in 2025", "today",
    /// "in the last 30 days", or "from Nov 3 to Nov 20".
    public func phrase(today: DayKey) -> String {
        let m = start.monthKey
        if start == end { return start == today ? "today" : "on \(start.shortLabel(today: today))" }
        if start == m.firstDay, end == today, m == today.monthKey { return "this month" }
        if start == m.firstDay, end == m.lastDay { return QueryPeriod.month(m).phrase(today: today) }
        if start == DayKey(today.year, 1, 1), end == today { return "this year" }
        if start == DayKey(start.year, 1, 1), end == DayKey(start.year, 12, 31) { return "in \(start.year)" }
        if end == today { return "in the last \(dayCount) days" }
        return "from \(start.shortLabel(today: today)) to \(end.shortLabel(today: today))"
    }
}
