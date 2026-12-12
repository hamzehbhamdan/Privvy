import Foundation

/// Money is always integer cents. Never use Double for money.
public typealias Cents = Int64

/// The one reading of dollars as cents: `init(dollars:)`, from a number a model wrote or from text as typed. Every
/// place that turns dollars into cents goes through it.
extension Cents {
    /// Dollars a model wrote as a number, to the nearest cent: nil past what cents hold, or for a value that isn't a
    /// finite number.
    public init?(dollars: Double) { self.init(exactly: (dollars * 100).rounded()) }

    /// Dollars as typed: "1,000", "$12", "1000.5", "-3", "+3", "(12.00)" (negative), "12,50" (a decimal comma: a comma
    /// before the last one or two digits, or at the end, with no point). Read exactly, never through `Double`; a third
    /// decimal rounds half up, away from zero. Nil for empty text, anything else that isn't an amount, more than 15
    /// whole digits, or an amount that could be read two ways: a comma after the point ("1.000,50") or commas that don't
    /// group thousands ("1,2,3", ",500"), so a field shows it as not an amount instead of saving another number.
    public init?(dollars text: String) {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var negative = false
        if s.hasPrefix("(") && s.hasSuffix(")") {
            negative = true
            s = String(s.dropFirst().dropLast())
        }
        s = s.replacingOccurrences(of: "$", with: "").replacingOccurrences(of: " ", with: "")
        if s.hasPrefix("-") { negative.toggle(); s.removeFirst() }
        else if s.hasPrefix("+") { s.removeFirst() }
        if let point = s.firstIndex(of: "."), s[point...].contains(",") { return nil }
        if !s.contains("."), let comma = s.lastIndex(of: ","), (0...2).contains(s.distance(from: comma, to: s.endIndex) - 1) {
            s.replaceSubrange(comma...comma, with: ".")
        }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let groups = parts[0].split(separator: ",", omittingEmptySubsequences: false)
        guard groups.count == 1 || (!groups[0].isEmpty && groups.dropFirst().allSatisfy { $0.count == 3 }) else { return nil }
        let whole = groups.joined(), frac = parts.count == 2 ? Array(parts[1]) : []
        guard whole.allSatisfy(\.isASCIIDigit), frac.allSatisfy(\.isASCIIDigit), !(whole.isEmpty && frac.isEmpty),
              whole.count <= 15 else { return nil }
        var cents = (Int64(whole.isEmpty ? "0" : whole) ?? 0) * 100
        if frac.count >= 1 { cents += Int64(String(frac[0]))! * 10 }
        if frac.count >= 2 { cents += Int64(String(frac[1]))! }
        if frac.count >= 3, Int64(String(frac[2]))! >= 5 { cents += 1 }
        self = negative ? -cents : cents
    }

    /// Typed dollars for an amount that gets added up (a search range, a budget's income, lines and goal): as
    /// `init(dollars:)`, but nil for a negative amount or $100 million or more, so sums of them stay inside what cents
    /// hold.
    public init?(summedDollars text: String) {
        guard let c = Cents(dollars: text), c >= 0, c < 100_000_000 * 100 else { return nil }
        self = c
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}

/// A calendar day with no time zone, stored as `yyyymmdd`.
/// Plaid's `date` and `authorized_date` map straight onto this, which avoids time-zone drift.
public struct DayKey: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public let raw: Int

    public init(raw: Int) {
        self.raw = raw
    }

    public init(_ year: Int, _ month: Int, _ day: Int) {
        self.raw = year * 10_000 + month * 100 + day
    }

    /// Parses `yyyy-MM-dd` (Plaid's date format).
    public init?(iso: String) {
        let parts = iso.prefix(10).split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), d >= 1, d <= MonthKey(year: y, month: m).daysInMonth
        else { return nil }
        self.init(y, m, d)
    }

    public var year: Int { raw / 10_000 }
    public var month: Int { (raw / 100) % 100 }
    public var day: Int { raw % 100 }
    public var monthKey: MonthKey { MonthKey(year: year, month: month) }
    public var iso: String { String(format: "%04d-%02d-%02d", year, month, day) }
    public var description: String { iso }

    /// Days since 1970-01-01 (proleptic Gregorian), using Howard Hinnant's civil-days algorithm.
    public var daysSinceEpoch: Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    public init(daysSinceEpoch z0: Int) {
        let z = z0 + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        let y = yoe + era * 400 + (m <= 2 ? 1 : 0)
        self.init(y, m, d)
    }

    public func adding(days: Int) -> DayKey {
        DayKey(daysSinceEpoch: daysSinceEpoch + days)
    }

    /// Whole days from `other` to `self` (positive when self is later).
    public func days(since other: DayKey) -> Int {
        daysSinceEpoch - other.daysSinceEpoch
    }

    /// "Sunday" ... "Saturday", indexed by `weekday`.
    public static let weekdayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    /// 0 = Sunday ... 6 = Saturday.
    public var weekday: Int {
        let w = (daysSinceEpoch + 4) % 7 // 1970-01-01 was a Thursday
        return w < 0 ? w + 7 : w
    }

    /// The same day-of-month in another month, clamped to that month's length.
    public func addingMonths(_ n: Int) -> DayKey {
        let target = monthKey.adding(months: n)
        return DayKey(target.year, target.month, min(day, target.daysInMonth))
    }

    /// Today's calendar day in the given time zone.
    public static func today(now: Date = Date(), timeZone: TimeZone = .current) -> DayKey {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day], from: now)
        return DayKey(c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    /// Midnight UTC of this day, for charts that need a `Date`.
    public var utcDate: Date {
        Date(timeIntervalSince1970: TimeInterval(daysSinceEpoch) * 86_400)
    }

    public static func < (a: DayKey, b: DayKey) -> Bool { a.raw < b.raw }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int.self) {
            raw = i
        } else if let s = try? c.decode(String.self), let d = DayKey(iso: s) {
            raw = d.raw
        } else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Bad DayKey")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(raw)
    }
}

/// A calendar month, `yyyy-MM`.
public struct MonthKey: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public let year: Int
    public let month: Int

    public init(year: Int, month: Int) {
        self.year = year
        self.month = month
    }

    public init?(string: String) {
        let p = string.split(separator: "-")
        guard p.count == 2, let y = Int(p[0]), let m = Int(p[1]), (1...12).contains(m) else { return nil }
        self.init(year: y, month: m)
    }

    public var string: String { String(format: "%04d-%02d", year, month) }
    public var description: String { string }

    public var daysInMonth: Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        default:
            let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
            return leap ? 29 : 28
        }
    }

    public var firstDay: DayKey { DayKey(year, month, 1) }
    public var lastDay: DayKey { DayKey(year, month, daysInMonth) }

    public func adding(months n: Int) -> MonthKey {
        let total = year * 12 + (month - 1) + n
        return MonthKey(year: total / 12, month: total % 12 + 1)
    }

    public var previous: MonthKey { adding(months: -1) }
    public var next: MonthKey { adding(months: 1) }

    public func contains(_ day: DayKey) -> Bool { day.year == year && day.month == month }

    public static func < (a: MonthKey, b: MonthKey) -> Bool {
        (a.year, a.month) < (b.year, b.month)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let s = try c.decode(String.self)
        guard let m = MonthKey(string: s) else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Bad MonthKey")
        }
        self = m
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(string)
    }
}

/// An inclusive range of days.
public struct DayRange: Hashable, Sendable, Codable {
    public let start: DayKey
    public let end: DayKey

    public init(_ start: DayKey, _ end: DayKey) {
        self.start = min(start, end)
        self.end = max(start, end)
    }

    public func contains(_ d: DayKey) -> Bool { d >= start && d <= end }
    public var dayCount: Int { end.days(since: start) + 1 }

    /// Every day in the range, in order.
    public var days: [DayKey] {
        (0..<dayCount).map { start.adding(days: $0) }
    }
}

// MARK: Days and months as the app shows them

extension DayKey {
    static let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// "Dec 4"
    public var shortTitle: String { "\(Self.monthNames[month - 1]) \(day)" }

    /// "Dec 9", with the year when it isn't `today`'s year ("Dec 9, 2024").
    public func title(today: DayKey) -> String {
        year == today.year ? shortTitle : "\(shortTitle), \(year)"
    }

    /// "Today", "Yesterday", "Tomorrow", or as `title(today:)`.
    public func relativeTitle(today: DayKey) -> String {
        switch days(since: today) {
        case 0: "Today"
        case -1: "Yesterday"
        case 1: "Tomorrow"
        default: title(today: today)
        }
    }
}

extension MonthKey {
    static let fullNames = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
                            "October", "November", "December"]

    /// "December 2026"
    public var title: String { "\(Self.fullNames[month - 1]) \(year)" }
}
