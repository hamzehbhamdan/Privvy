import MoneyCore
import SwiftUI

/// Display formatting shortcuts. All money is cents in; strings out.
enum Fmt {
    static func money(_ cents: Cents, cents showCents: Bool = true, signed: Bool = false) -> String {
        MoneyFormat.string(cents, showCents: showCents, signed: signed)
    }

    static func compact(_ cents: Cents) -> String { MoneyFormat.compact(cents) }

    static let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    static let dayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    /// "Dec 4"
    static func short(_ d: DayKey) -> String { "\(monthNames[d.month - 1]) \(d.day)" }
    /// "Dec 9", with the year when it isn't this year ("Dec 9, 2024").
    static func dated(_ d: DayKey, today: DayKey = .today()) -> String {
        d.year == today.year ? short(d) : "\(short(d)), \(d.year)"
    }

    /// "Friday, Dec 4"
    static func long(_ d: DayKey) -> String { "\(dayNames[d.weekday]), \(short(d))" }

    /// "Friday, Dec 4", with the year when it isn't this year ("Friday, Dec 4, 2025").
    /// For lists that can reach back more than a year, where two "Friday, Dec 4" would look alike.
    static func longDated(_ d: DayKey, today: DayKey = .today()) -> String {
        "\(dayNames[d.weekday]), \(dated(d, today: today))"
    }
    /// "December 2026"
    static func month(_ m: MonthKey) -> String {
        let full = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        return "\(full[m.month - 1]) \(m.year)"
    }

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
