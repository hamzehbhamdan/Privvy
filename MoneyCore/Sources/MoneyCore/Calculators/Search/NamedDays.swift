import Foundation

/// Days a question names in words: a holiday ("christmas", "thanksgiving", "the 4th of july"), a weekday ("friday"), a
/// day of the month ("the 15th") or a month and day ("dec 20", "december 20th", "12/20"). Code only; the calendar is
/// the US one the app's data uses.
public enum NamedDays {
    /// A holiday by its words, and how to find it in a year.
    struct Holiday: Sendable {
        var name: String
        /// Regular expression, matched on lowercased words with apostrophes kept.
        var words: String
        var day: @Sendable (Int) -> DayKey
    }

    /// The nth `weekday` (0 Sunday ... 6 Saturday) of a month; `n` = -1 is the last one.
    static func nth(_ n: Int, _ weekday: Int, of month: Int, _ year: Int) -> DayKey {
        let m = MonthKey(year: year, month: month)
        if n < 0 {
            var d = m.lastDay
            while d.weekday != weekday { d = d.adding(days: -1) }
            return d
        }
        var d = m.firstDay
        while d.weekday != weekday { d = d.adding(days: 1) }
        return d.adding(days: 7 * (n - 1))
    }

    /// Easter Sunday (the Gregorian computus).
    static func easter(_ y: Int) -> DayKey {
        let a = y % 19, b = y / 100, c = y % 100, d = b / 4, e = b % 4, f = (b + 8) / 25, g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30, i = c / 4, k = c % 4, l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451, month = (h + l - 7 * m + 114) / 31, day = (h + l - 7 * m + 114) % 31 + 1
        return DayKey(y, month, day)
    }

    /// Longest words first where one holiday's words hold another's ("christmas eve" before "christmas").
    static let holidays: [Holiday] = [
        Holiday(name: "Christmas Eve", words: #"christmas eve|xmas eve"#, day: { DayKey($0, 12, 24) }),
        Holiday(name: "Christmas", words: #"christmas(?: day)?|xmas|x-mas"#, day: { DayKey($0, 12, 25) }),
        Holiday(name: "New Year's Eve", words: #"new year'?s eve|nye"#, day: { DayKey($0, 12, 31) }),
        Holiday(name: "New Year's Day", words: #"new year'?s day|new year'?s"#, day: { DayKey($0, 1, 1) }),
        Holiday(name: "Black Friday", words: #"black friday"#, day: { nth(4, 4, of: 11, $0).adding(days: 1) }),
        Holiday(name: "Cyber Monday", words: #"cyber monday"#, day: { nth(4, 4, of: 11, $0).adding(days: 4) }),
        Holiday(name: "Thanksgiving", words: #"thanksgiving(?: day)?"#, day: { nth(4, 4, of: 11, $0) }),
        Holiday(name: "Halloween", words: #"halloween"#, day: { DayKey($0, 10, 31) }),
        Holiday(name: "Labor Day", words: #"labou?r day"#, day: { nth(1, 1, of: 9, $0) }),
        Holiday(name: "Independence Day", words: #"(?:the )?(?:4th|fourth) of july|july (?:4th|4|fourth)|independence day"#,
                day: { DayKey($0, 7, 4) }),
        Holiday(name: "Juneteenth", words: #"juneteenth"#, day: { DayKey($0, 6, 19) }),
        Holiday(name: "Father's Day", words: #"father'?s day"#, day: { nth(3, 0, of: 6, $0) }),
        Holiday(name: "Memorial Day", words: #"memorial day"#, day: { nth(-1, 1, of: 5, $0) }),
        Holiday(name: "Mother's Day", words: #"mother'?s day"#, day: { nth(2, 0, of: 5, $0) }),
        Holiday(name: "Easter", words: #"easter(?: sunday)?"#, day: { easter($0) }),
        Holiday(name: "St. Patrick's Day", words: #"st\.? patrick'?s(?: day)?|saint patrick'?s(?: day)?"#, day: { DayKey($0, 3, 17) }),
        Holiday(name: "Presidents' Day", words: #"presidents'? day"#, day: { nth(3, 1, of: 2, $0) }),
        Holiday(name: "Valentine's Day", words: #"valentine'?s(?: day)?"#, day: { DayKey($0, 2, 14) }),
        Holiday(name: "Martin Luther King Day", words: #"mlk(?: day)?|martin luther king(?: jr\.?)?(?: day)?"#, day: { nth(3, 1, of: 1, $0) }),
    ]

    static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    static let months = "january|february|march|april|may|june|july|august|september|october|november|december|jan|feb|mar|apr|jun|jul|aug|sept|sep|oct|nov|dec"

    /// The pattern for any named day, for a caller to put after its own words ("before", "since"). Holidays first, so
    /// "the 4th of july" isn't read as "the 4th".
    public static var pattern: String {
        let h = holidays.map { "(?:\($0.words))" }.joined(separator: "|")
        let w = weekdays.joined(separator: "|")
        return "(?:" + [
            h,
            #"(?:next |this |last )?(?:"# + w + #")"#,
            #"(?:the )?(?:end|start|beginning) of (?:the |this )?(?:week|month|year)"#,
            #"(?:"# + months + #")\.? \d{1,2}(?:st|nd|rd|th)?(?:,? 20\d{2})?"#,
            #"(?:the )?\d{1,2}(?:st|nd|rd|th)? of (?:"# + months + #")"#,
            #"\d{1,2}/\d{1,2}(?:/(?:20)?\d{2})?"#,
            #"the \d{1,2}(?:st|nd|rd|th)"#,
        ].joined(separator: "|") + ")"
    }

    /// The day `words` name (all of them, as matched by `pattern`): the next one on or after `today` when `ahead`,
    /// else the latest one on or before it. Nil when the words name no day.
    public static func day(_ words: String, today: DayKey, ahead: Bool) -> DayKey? {
        let w = words.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: .whitespaces)
        func whole(_ p: String) -> Bool { w.range(of: "^(?:" + p + ")$", options: .regularExpression) != nil }
        /// The occurrence in this year, else the next (or last) year's.
        func pick(_ make: (Int) -> DayKey?) -> DayKey? {
            let years = ahead ? [today.year, today.year + 1] : [today.year, today.year - 1]
            for y in years { if let d = make(y), ahead ? d >= today : d <= today { return d } }
            return nil
        }
        for h in holidays where whole(h.words) { return pick(h.day) }
        // A weekday: ahead, the next one, today included ("by friday" on a Friday is today; "next friday" skips it);
        // looking back, the last one before today.
        for (i, name) in weekdays.enumerated() where w.hasSuffix(name) {
            let last = w.hasPrefix("last ")
            var d = today
            if ahead && !last {
                if w.hasPrefix("next "), d.weekday == i { d = d.adding(days: 7) }
                while d.weekday != i { d = d.adding(days: 1) }
            } else {
                d = d.adding(days: -1)
                while d.weekday != i { d = d.adding(days: -1) }
            }
            return d
        }
        if let m = w.firstMatch(of: #/(?:the )?(end|start|beginning) of (?:the |this )?(week|month|year)/#) {
            let end = m.1 == "end"
            switch m.2 {
            case "week": return end ? today.adding(days: 6 - today.weekday) : today.adding(days: -today.weekday)
            case "month": return end ? today.monthKey.lastDay : today.monthKey.firstDay
            default: return end ? DayKey(today.year, 12, 31) : DayKey(today.year, 1, 1)
            }
        }
        func monthNumber(_ s: Substring) -> Int? {
            let prefixes = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
            return prefixes.firstIndex { s.hasPrefix($0) }.map { $0 + 1 }
        }
        func valid(_ y: Int, _ m: Int, _ d: Int) -> DayKey? {
            guard (1...12).contains(m), d >= 1, d <= MonthKey(year: y, month: m).daysInMonth else { return nil }
            return DayKey(y, m, d)
        }
        if let m = w.firstMatch(of: #/^([a-z]+)\.? (\d{1,2})(?:st|nd|rd|th)?(?:,? (20\d{2}))?$/#), let month = monthNumber(m.1),
           let d = Int(m.2) {
            if let y = m.3.flatMap({ Int($0) }) { return valid(y, month, d) }
            return pick { valid($0, month, d) }
        }
        if let m = w.firstMatch(of: #/^(?:the )?(\d{1,2})(?:st|nd|rd|th)? of ([a-z]+)$/#), let d = Int(m.1), let month = monthNumber(m.2) {
            return pick { valid($0, month, d) }
        }
        if let m = w.firstMatch(of: #/^(\d{1,2})\/(\d{1,2})(?:\/(\d{2,4}))?$/#), let month = Int(m.1), let d = Int(m.2) {
            if let ys = m.3, var y = Int(ys) { if y < 100 { y += 2000 }; return valid(y, month, d) }
            return pick { valid($0, month, d) }
        }
        if let m = w.firstMatch(of: #/^the (\d{1,2})(?:st|nd|rd|th)$/#), let d = Int(m.1), (1...31).contains(d) {
            // This month's, else the next (or last) month's that has the day.
            for n in 0..<3 {
                let month = today.monthKey.adding(months: ahead ? n : -n)
                if let day = valid(month.year, month.month, d), ahead ? day >= today : day <= today { return day }
            }
        }
        return nil
    }

    /// The holiday on `day`, by name, or nil.
    public static func holiday(on day: DayKey) -> String? {
        holidays.first { $0.day(day.year) == day }?.name
    }
}
