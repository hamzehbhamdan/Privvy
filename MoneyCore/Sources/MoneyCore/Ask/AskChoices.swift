import Foundation

/// The fixed choices Ask's tools offer instead of free-form dates. A small model picks a name; the dates come from here.
public enum AskChoices {
    /// Every period name, with a few words for the parameter's description.
    public static let periods: [(name: String, about: String)] = [
        ("thisMonth", "the 1st through today"),
        ("lastMonth", "the whole previous month"),
        ("thisYear", "January 1 through today"),
        ("lastYear", "the whole previous year"),
        ("last30Days", "today and the 29 days before"),
        ("last3Months", "3 full months before this"),
        ("last6Months", "6 full months before this"),
        ("last12Months", "12 full months before this"),
        ("allTime", "everything on record"),
    ] + MonthKey.fullNames.map { (name: $0.lowercased(), about: "the latest \($0) so far") }

    /// The range a period names, never past today; nil for a name not in `periods` (after trimming and ignoring
    /// case). `firstDay`: the first transaction's day, for allTime.
    public static func range(period: String, today: DayKey, firstDay: DayKey?) -> DayRange? {
        guard let name = match(period, in: periods.map(\.name)) else { return nil }
        switch name {
        case "thisMonth": return QueryPeriod.thisMonth.range(today: today)
        case "lastMonth": return QueryPeriod.lastMonth.range(today: today)
        case "thisYear": return QueryPeriod.thisYear.range(today: today)
        case "lastYear": return QueryPeriod.lastYear.range(today: today)
        case "last30Days": return QueryPeriod.lastDays(30).range(today: today)
        case "last3Months": return fullMonthsBefore(3, today: today)
        case "last6Months": return fullMonthsBefore(6, today: today)
        case "last12Months": return fullMonthsBefore(12, today: today)
        case "allTime":
            return DayRange(min(firstDay ?? DayKey(today.year, 1, 1), today), today)
        default:
            guard let i = MonthKey.fullNames.firstIndex(where: { $0.lowercased() == name }) else { return nil }
            return QueryPeriod.month(QueryPeriod.recentMonth(i + 1, today: today)).range(today: today)
        }
    }

    private static func fullMonthsBefore(_ n: Int, today: DayKey) -> DayRange {
        let current = today.monthKey
        return DayRange(current.adding(months: -n).firstDay, current.previous.lastDay)
    }

    /// The full calendar months inside `range`, oldest first; the current month never counts as full.
    public static func fullMonths(in range: DayRange, today: DayKey) -> [MonthKey] {
        var result: [MonthKey] = []
        var m = range.start.monthKey
        while m < today.monthKey {
            if m.firstDay >= range.start && m.lastDay <= range.end { result.append(m) }
            m = m.next
        }
        return result
    }

    /// Days ahead a question names ("next 14 days", "in the next 5 days", "over the next 3 weeks"), 1...60; nil if none.
    public static func daysAhead(in question: String) -> Int? {
        let pattern = #"\bnext\s+(\d{1,4})\s+(day|days|week|weeks)\b"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = re.firstMatch(in: question, range: NSRange(question.startIndex..., in: question)),
              let nr = Range(m.range(at: 1), in: question), let n = Int(question[nr]),
              let ur = Range(m.range(at: 2), in: question) else { return nil }
        let days = question[ur].lowercased().hasPrefix("week") ? n * 7 : n
        return min(max(days, 1), 60)
    }

    /// next7Days 7, next30Days 30, next60Days 60; nil otherwise.
    public static func windowDays(_ name: String) -> Int? {
        switch name {
        case "next7Days": 7
        case "next30Days": 30
        case "next60Days": 60
        default: nil
        }
    }

    /// The list's own spelling for a value a model wrote ("Last Month " -> "lastMonth"); nil when it isn't one.
    /// Case and spaces are ignored; nothing else is forgiven.
    public static func match(_ value: String, in names: [String]) -> String? {
        let key = squash(value)
        guard !key.isEmpty else { return nil }
        return names.first { squash($0) == key }
    }

    private static func squash(_ s: String) -> String {
        s.lowercased().filter { !$0.isWhitespace }
    }
}
