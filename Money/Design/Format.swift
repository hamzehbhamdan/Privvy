import MoneyCore
import SwiftUI

/// Display formatting shortcuts. All money is cents in; strings out.
enum Fmt {
    static func money(_ cents: Cents, cents showCents: Bool = true, signed: Bool = false) -> String {
        MoneyFormat.string(cents, showCents: showCents, signed: signed)
    }

    static func compact(_ cents: Cents) -> String { MoneyFormat.compact(cents) }

    /// "Dec 4"
    static func short(_ d: DayKey) -> String { d.shortTitle }
    /// "Dec 9", with the year when it isn't this year ("Dec 9, 2024").
    static func dated(_ d: DayKey, today: DayKey = .today()) -> String { d.title(today: today) }
    /// "before Nov 20", "from Nov 3 to Nov 20" or "on Nov 3", with "and some earlier days" when there are more.
    static func span(_ s: HistoryStretch, andEarlier: Bool, today: DayKey = .today()) -> String {
        guard let from = s.from else { return "before \(dated(s.through.adding(days: 1), today: today))" }
        let days = from == s.through ? "on \(dated(from, today: today))" : "from \(dated(from, today: today)) to \(dated(s.through, today: today))"
        return andEarlier ? days + " and some earlier days" : days
    }
    /// "Less certain before Dec 6: Harbor IRA doesn't list its holdings". `pricesOn`: "Look up prices for my funds" is on.
    static func lessCertain(_ gap: InvestmentHistoryGap, pricesOn: Bool, today: DayKey = .today()) -> String {
        "Less certain \(span(gap.estimate.stretch, andEarlier: false, today: today)): \(gap.cause(pricesOn: pricesOn))"
    }

    /// "Friday, Dec 4"
    static func long(_ d: DayKey) -> String { "\(DayKey.weekdayNames[d.weekday]), \(short(d))" }

    /// "Friday, Dec 4", with the year when it isn't this year ("Friday, Dec 4, 2025").
    /// For lists that can reach back more than a year, where two "Friday, Dec 4" would look alike.
    static func longDated(_ d: DayKey, today: DayKey = .today()) -> String {
        "\(DayKey.weekdayNames[d.weekday]), \(dated(d, today: today))"
    }
    /// "December 2026"
    static func month(_ m: MonthKey) -> String { m.title }

    /// "Today", "Yesterday", "Tomorrow" or "Dec 4".
    static func relative(_ d: DayKey, today: DayKey) -> String {
        switch d.days(since: today) {
        case 0: "Today"
        case -1: "Yesterday"
        case 1: "Tomorrow"
        default: short(d)
        }
    }

    /// Chart value in dollars (drawing only).
    static func dollars(_ cents: Cents) -> Double { Double(cents) / 100 }

    static func percent(_ x: Double) -> String {
        guard x.isFinite else { return "–" }
        let p = x * 100
        return abs(p) < 10 ? String(format: "%.1f%%", p) : "\(Int(p.rounded()))%"
    }

    static func ago(_ date: Date?) -> String {
        guard let date else { return "never" }
        let m = Int(Date().timeIntervalSince(date) / 60)
        if m < 1 { return "just now" }
        if m < 60 { return "\(m) min ago" }
        let h = m / 60
        if h < 48 { return "\(h) h ago" }
        return "\(h / 24) days ago"
    }
}

extension MoneyCore.Category {
    var color: Color { Color(hexString: colorHex) }
}
