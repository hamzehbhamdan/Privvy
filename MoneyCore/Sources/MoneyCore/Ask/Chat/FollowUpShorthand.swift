import Foundation

/// The shorthand people use after an answer ("the month before", "14", "than my IRA", "now"), spelled out in words
/// the readers know, against the question above.
extension Questions {
    private static let wordNumbers: [String: Int] = ["two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
                                                     "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12]

    /// The words with the shorthand spelled out; whether the one thing named is the second of a pair ("than my IRA");
    /// and whether the reading must be asked first even after an opener (a bare "before" or "earlier"). The slots of
    /// the question above say what a bare number is: days (what's due), months (an average), money (an amount).
    func spelledOut(_ stripped: String, kind: QuestionKind, slots: [BlankSlot], above: Reading) -> (String, Bool, Bool) {
        var w = stripped
        var second = false
        for lead in ["than ", "vs ", "versus ", "against "] where w.hasPrefix(lead) {
            w = String(w.dropFirst(lead.count))
            second = true
            break
        }
        for sep in [" vs ", " versus ", " against ", " v "] { w = w.replacingOccurrences(of: sep, with: " or ") }
        func matches(_ pattern: String) -> Bool { w.range(of: pattern, options: .regularExpression) != nil }
        // "all of last month", "the whole of march".
        w = w.replacingOccurrences(of: #"\b(all|the whole|the entire) of "#, with: "", options: .regularExpression)
        // "the whole year so far", "the year so far": this year.
        if !matches(#"\b(last|next|past|previous) year\b"#),
           matches(#"\b(the )?(whole |entire |full )year\b|\byear( so far| to date)\b"#) {
            w = w.replacingOccurrences(of: #"\b(this )?(the )?(whole |entire |full |all )?year( so far| to date)?\b"#, with: "this year", options: .regularExpression)
        }
        // "now": the month so far.
        if ["now", "right now", "currently", "as of now", "these days"].contains(w), slots.contains(.period) { return ("this month", second, false) }
        // "the month before (that)": one month back from the question above. A bare "before" or "earlier" is asked first.
        if matches(#"^(the )?(month |one |period )?(before|prior|earlier)( that| it| this| then)?$"#), let m = monthAbove(kind, above, slots) {
            let back = m.previous
            let bare = !matches(#"\b(month|one|period)\b"#)
            return ("in " + k.monthName(back).lowercased() + (back.year == today.year ? "" : " \(back.year)"), second, bare)
        }
        // "one" is never a number here ("the one before", "the savings one").
        let number = #"(\d{1,3}|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)"#
        let count: (String) -> Int? = { Int($0) ?? Self.wordNumbers[$0] }
        // A bare number: days for what's due (a month's worth at most, or one of the offered choices), months for an
        // average, money for an amount. A year is none of these.
        if slots.contains(.window), let m = w.range(of: "^(the |over the |for the |in the |within )?(next |last |coming )?" + number + "( days?)?$", options: .regularExpression),
           let n = String(w[m]).split(separator: " ").compactMap({ count(String($0)) }).first,
           n >= 1, n <= 31 || listed(.window, in: kind).contains(.window(n)) {
            return ("next \(n) days", second, false)
        }
        if slots.contains(.overMonths) {
            if let m = w.range(of: "^(the |over the |over |for the |in the |last |past )*" + number + "( months?)?$", options: .regularExpression),
               let n = String(w[m]).split(separator: " ").compactMap({ count(String($0)) }).first, (1...12).contains(n) {
                return ("last \(n) months", second, false)
            }
            if matches(#"^(the |over the |over |for the |in the |last |past )*(a|one|1) year$"#) { return ("past year", second, false) }
        }
        if slots.contains(.amount) || slots.contains(.paying), !w.contains("$"),
           !matches(#"^(over |above |more than |under |below |less than |around |about )?(19|20)\d{2}$"#),
           matches(#"^(over |above |more than |under |below |less than |around |about )?\$?(\d[\d,]*(\.\d+)?k?)$"#) {
            return (w.replacingOccurrences(of: #"(\d[\d,]*(\.\d+)?k?)$"#, with: "\\$$1", options: .regularExpression), second, false)
        }
        return (w, second, false)
    }

    /// The month the question above is about, only when it is exactly one: its period is a whole calendar month (this
    /// month so far counts), or, with no period, the month the kind starts from (this month: not spending on a place,
    /// which starts from this month and this year, nor the kinds that start from this year, last month or a span).
    private func monthAbove(_ kind: QuestionKind, _ above: Reading, _ slots: [BlankSlot]) -> MonthKey? {
        if slots.contains(.month), !slots.contains(.month2) {
            return above.month ?? (kind.id == "budgetPastMonth" ? nil : today.monthKey)
        }
        guard slots.contains(.period), !slots.contains(.month2) else { return nil }
        guard let p = above.period else {
            guard case .period(let d?)? = value(of: .period, kind, Reading()), d.range == k.monthRange(today.monthKey) else { return nil }
            return today.monthKey
        }
        let m = p.range.start.monthKey
        let words = p.words.lowercased()
        // A year so far is the month's own days in January: it isn't a month to step back from.
        guard p.range == k.monthRange(m),
              !["week", "weekend", "day", "yesterday", "today", "year", "ytd", "to date"].contains(where: { words.contains($0) }) else { return nil }
        return m
    }
}
