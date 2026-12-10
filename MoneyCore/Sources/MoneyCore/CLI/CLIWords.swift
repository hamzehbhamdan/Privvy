// The words `finances` tables use for the codes `--json` keeps: the app's own words, and days and times on the
// person's clock. A code this tool doesn't know (sent by a newer app) is shown as it came, never dropped.
import Foundation

struct CLIWords {
    let locale: Locale
    let timeZone: TimeZone
    let now: Date

    var today: DayKey { DayKey.today(now: now, timeZone: timeZone) }

    // MARK: Codes

    func budgetStatus(_ code: String) -> String { BudgetStatus(rawValue: code)?.label ?? code }
    func access(_ code: String) -> String { CLIAccessLevel(rawValue: code)?.title ?? code }
    func unlockFor(_ code: String) -> String { CLIUnlockDuration(rawValue: code)?.title ?? code }
    func lockAfter(_ code: String) -> String { AppLockAfter(rawValue: code)?.label ?? code }
    func syncMode(_ code: String) -> String { DeviceSyncMode.allCases.first { $0.cliCode == code }?.title ?? code }
    func accountKind(_ code: String) -> String { AccountKind(rawValue: code).map(DataExport.type) ?? code }
    func cadence(_ code: String) -> String { Cadence(rawValue: code)?.label ?? code }
    func upcomingKind(_ code: String) -> String { UpcomingItem.Kind(rawValue: code)?.label ?? code }
    func onOff(_ on: Bool) -> String { on ? "On" : "Off" }

    /// "Apple Intelligence", or "Ollama (llama3.1:8b)" for the person's own model.
    func engine(_ code: String) -> String {
        if code == "apple" { return "Apple Intelligence" }
        if code.hasPrefix("ollama:") { return "Ollama (\(code.dropFirst("ollama:".count)))" }
        return code
    }

    /// A history range: "1 month" … "1 year", "all time".
    func range(_ code: String) -> String {
        switch code {
        case "1m": "1 month"
        case "3m": "3 months"
        case "6m": "6 months"
        case "1y": "1 year"
        case "all": "all time"
        default: code
        }
    }

    // MARK: Days and times

    /// "Dec 8", with the year when it isn't this year.
    func day(_ iso: String) -> String { DayKey(iso: iso)?.title(today: today) ?? iso }

    /// "Today", "Tomorrow", or as `day`: for what's coming up.
    func soon(_ iso: String) -> String { DayKey(iso: iso)?.relativeTitle(today: today) ?? iso }

    /// "December 2026"
    func month(_ code: String) -> String { MonthKey(string: code)?.title ?? code }

    /// When the CLI unlock ends, as the Settings window says it: "3:41 PM" later today, else with the date.
    func time(_ iso: String) -> String {
        guard let date = Self.date(iso) else { return iso }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let sameDay = calendar.isDate(date, inSameDayAs: now)
        return Date.FormatStyle(date: sameDay ? .omitted : .abbreviated, time: .shortened, locale: locale,
                                calendar: calendar, timeZone: timeZone).format(date)
    }

    /// How long ago, as Settings says the iPhone last synced: "Just now", "3 hours ago"; "Never" without a time.
    func ago(_ iso: String?) -> String {
        guard let iso else { return "Never" }
        guard let date = Self.date(iso) else { return iso }
        if now.timeIntervalSince(date) < 60 { return "Just now" }
        let f = RelativeDateTimeFormatter()
        f.locale = locale
        f.unitsStyle = .full
        f.dateTimeStyle = .numeric
        return f.localizedString(for: date, relativeTo: now)
    }

    private static func date(_ iso: String) -> Date? { ISO8601DateFormatter().date(from: iso) }
}
