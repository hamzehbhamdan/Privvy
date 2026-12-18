import Foundation

/// What a message typed after an answer is: a change to the question above (shown at once, or asked first), or a
/// question of its own.
public enum FollowUp: Sendable, Equatable {
    /// "and last month": the question above with the details the words name changed.
    case followUp(Reading)
    /// The same change, with no opener ("last month"): the chat asks "Did you mean ...?" before showing a figure.
    case confirm(Reading)
    /// Not a follow-up. Typed Ask handles it.
    case newQuestion
}

extension Questions {
    /// Words that say "the same, but ...", matched at the start of the normalized words.
    static let followUpOpeners = ["and ", "what about ", "how about ", "what of ", "just ", "only ", "same for ", "same but ",
                                  "same thing for ", "now ", "ok and ", "ok what about ", "then ", "also ", "for ", "in ",
                                  "what if it's ", "what if it was "]
    /// How sure the classifier must be of a different question for an opener not to count.
    public static let followUpSure = 0.8

    private enum Detail { case period, months, days, store, account, bill, amount }

    /// Whether `nq` changes the question above (`kind`, read as `above`) or asks one of its own. Code decides; when the
    /// words name something the question above has no blank for, or anything is unclear, it's a new question.
    public func followUp(_ nq: String, after kind: QuestionKind, _ above: Reading, best: KindGuess?, floor: Double) async -> FollowUp {
        let words = Self.followUpWords(nq)
        let openers = Self.followUpOpeners.sorted { $0.count > $1.count }
        let opener = openers.first { words.hasPrefix($0) }
        // Openers chain ("and what about ..."): strip them all.
        var rest = words
        while let o = openers.first(where: { rest.hasPrefix($0) }) { rest = String(rest.dropFirst(o.count)) }
        let stripped = rest.trimmingCharacters(in: .whitespaces)
        guard !stripped.isEmpty else { return .newQuestion }
        // A classifier that is sure the message is a question of its own (or another question than the one above, after
        // an opener). On a whole question (it has a question frame) that settles it. On details alone ("October",
        // "the savings one") the classifier is guessing from a fragment: the follow-up is read, but asked first.
        var classifierSure = false
        if let best, best.id != "none" {
            if opener == nil, best.confidence >= floor { classifierSure = true }
            if opener != nil, best.id != kind.id, best.confidence >= Self.followUpSure { classifierSure = true }
        }
        if classifierSure, Self.isWholeQuestion(stripped) { return .newQuestion }

        let slots = Self.slots(of: kind)
        // The shorthand spelled out ("the month before", "14", "than my IRA") in words the readers know.
        let (said, second) = spelledOut(stripped, slots: slots, above: above)
        let probe = await read(said, for: QuestionKind.named("spendOn") ?? kind, fill: nil)
        var reading = await read(said, for: kind, fill: nil)
        let named = detailsNamed(said, probe, reading, kindSlots: slots)
        guard !named.isEmpty else { return .newQuestion }
        // Nothing may be left over that the question can't use.
        guard leftover(said, probe, named).isEmpty else { return .newQuestion }
        // Every detail named must be one of the blanks of the question above.
        for d in named where !slots.contains(where: { Self.slot($0, holds: d) }) { return .newQuestion }
        // Two places or accounts named for a kind with room for one are a pair nobody asked for; a pair's months or
        // spans can't tell which one is replaced (two months for a pair of months replace both).
        if reading.things.count >= 2, !slots.contains(.thing2) { return .newQuestion }
        if reading.streams.count >= 2, !slots.contains(.stream2), !slots.contains(.paying) { return .newQuestion }
        if reading.accounts.count >= 2, !slots.contains(.account2), !["balance", "payFrom"].contains(kind.id) { return .newQuestion }
        let monthPair = slots.contains(.month2) && reading.months.count == 2 && k.monthsNamed(said).count == 2
        if named.contains(.period) || named.contains(.months), !monthPair, slots.contains(.month2) || slots.contains(.span2)
            || above.spans.count >= 2 || above.months.count == 2 { return .newQuestion }
        // "than my IRA", "versus savings": the one named is the second of the pair.
        if second {
            if slots.contains(.thing2), reading.things.count == 1, let first = above.things.first { reading.things = [first] + reading.things }
            if slots.contains(.account2), reading.accounts.count == 1, let first = above.accounts.first { reading.accounts = [first] + reading.accounts }
            if slots.contains(.stream2), reading.streams.count == 1, let first = above.streams.first { reading.streams = [first] + reading.streams }
        }

        // Build: the blanks of the question above that the words set, put on the reading above.
        var out = above, copied = Set<String>()
        for slot in slots {
            guard slot != .soFar, let value = value(of: slot, kind, reading, fallbacks: false) else { continue }
            guard let detail = Self.detail(of: slot, value), Self.shouldCopy(slot, value, said, self, monthPair: monthPair) else { continue }
            // A card named after "paying" is what is paid.
            let paidCard = slot == .paying && named.contains(.account) && !named.contains(.bill)
            guard named.contains(detail) || (detail == .period && named.contains(.months)) || paidCard else { continue }
            out = setting(out, slot, to: value, in: kind)
            copied.insert(paidCard ? "\(Detail.account)" : "\(detail)")
        }
        // Everything named must have been set.
        for d in named where !copied.contains("\(d)") && !(d == .months && copied.contains("\(Detail.period)")) { return .newQuestion }
        guard !copied.isEmpty else { return .newQuestion }
        return opener == nil || classifierSure ? .confirm(out) : .followUp(out)
    }

    // MARK: Shorthand

    private static let wordNumbers: [String: Int] = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
                                                     "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12]

    /// The words with the shorthand people use after an answer spelled out in words the readers know, and whether the
    /// one thing named is the second of a pair ("than my IRA"). The slots of the question above say what a bare number
    /// is: days (what's due), months (an average), money (an amount).
    private func spelledOut(_ stripped: String, slots: [BlankSlot], above: Reading) -> (String, Bool) {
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
           matches(#"\b(the )?(whole |entire |full |all )?year( so far| to date)\b|\b(the )?(whole|entire|full) year\b"#) {
            w = w.replacingOccurrences(of: #"\b(the )?(whole |entire |full |all )?year( so far| to date)?\b"#, with: "this year", options: .regularExpression)
        }
        // "now": the month so far.
        if ["now", "right now", "currently", "as of now", "these days"].contains(w), slots.contains(.period) { return ("this month", second) }
        // "the month before (that)": one month back from the question above.
        if matches(#"^(the )?(month |one |period )?(before|prior|earlier)( that| it| this| then)?$"#), let m = monthAbove(above, slots) {
            let back = m.previous
            return ("in " + k.monthName(back).lowercased() + (back.year == today.year ? "" : " \(back.year)"), second)
        }
        let number = #"(\d{1,3}|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)"#
        let count: (String) -> Int? = { Int($0) ?? Self.wordNumbers[$0] }
        // A bare number: days for what's due, months for an average, money for an amount.
        if slots.contains(.window), let m = w.range(of: "^(the |over the |for the |in the |within )?(next |last |coming )?" + number + "( days?)?$", options: .regularExpression),
           let n = String(w[m]).split(separator: " ").compactMap({ count(String($0)) }).first {
            return ("next \(n) days", second)
        }
        if slots.contains(.overMonths) {
            if let m = w.range(of: "^(the |over the |over |for the |in the |last |past )*" + number + "( months?)?$", options: .regularExpression),
               let n = String(w[m]).split(separator: " ").compactMap({ count(String($0)) }).first, (1...12).contains(n) {
                return ("last \(n) months", second)
            }
            if matches(#"^(the |over the |over |for the |in the |last |past )*(a|one|1) year$"#) { return ("past year", second) }
        }
        if slots.contains(.amount) || slots.contains(.paying), !w.contains("$"),
           matches(#"^(over |above |more than |under |below |less than |around |about )?\$?(\d[\d,]*(\.\d+)?k?)$"#) {
            return (w.replacingOccurrences(of: #"(\d[\d,]*(\.\d+)?k?)$"#, with: "\\$$1", options: .regularExpression), second)
        }
        return (w, second)
    }

    /// The month the question above is about, when it is about one: its period is a single month (none: this month), or
    /// its month blank.
    private func monthAbove(_ above: Reading, _ slots: [BlankSlot]) -> MonthKey? {
        if slots.contains(.month), !slots.contains(.month2) { return above.month ?? today.monthKey }
        guard slots.contains(.period), slots.contains(.month2) == false else { return nil }
        guard let p = above.period else { return today.monthKey }
        return p.range.start.monthKey == p.range.end.monthKey ? p.range.start.monthKey : nil
    }

    // MARK: The words

    /// Words that only a whole question has ("what did i spend", "how much", "is it", "does").
    private static let questionWords: Set<String> = ["spend", "spent", "did", "does", "do", "how", "what", "what's", "which",
                                                     "when", "who", "is", "was", "are", "can", "show", "tell", "much", "many"]

    /// Whether the words are a question, not just details: a question frame, or a word only a question has.
    private static func isWholeQuestion(_ words: String) -> Bool {
        let text = " " + words + " "
        if questionFrames.contains(where: { text.contains(" " + $0 + " ") }) { return true }
        return words.split(separator: " ").contains { questionWords.contains(String($0)) }
    }

    /// Lowercase, no question marks or commas (a comma inside a figure stays), single spaces, no full stop at the end.
    private static func followUpWords(_ text: String) -> String {
        var s = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: #"[?!;:()]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #",(?!\d{3}\b)"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        while s.hasSuffix(".") { s.removeLast() }
        return s
    }

    /// The words without "30 days", "last week", "a year": a span of time can share a word with an account's name
    /// ("Rainy Day Savings" and "the last 30 days").
    private static func withoutSpans(_ words: String) -> String {
        words.replacingOccurrences(of: #"\b(\d+|a|one|last|next|past|this|every|each|per)\s+(days?|weeks?|months?|years?)\b"#, with: " ", options: .regularExpression)
    }

    /// Function words and softeners that add nothing to a question.
    private static let fillerWords: Set<String> = [
        "at", "on", "in", "for", "the", "my", "a", "an", "of", "to", "over", "during", "from", "about", "with", "by", "and", "or",
        "spend", "spent", "there", "it", "that", "those", "same", "too", "instead", "then", "also", "again", "please", "now", "ok"]
    /// Question frames, said before what is asked ("how much did i spend"); longest first.
    private static let questionFrames = ["how much did i spend", "how much did i", "how much", "did i spend", "what did i", "what's",
                                         "what is", "what was", "show me", "tell me", "is it", "was it", "do i"]
    /// Words that say when, allowed only when the words name a period or months.
    private static let timeWords: Set<String> = [
        "last", "this", "past", "previous", "next", "month", "months", "year", "years", "week", "weeks", "day", "days", "ago",
        "since", "so", "far", "through", "until", "today", "yesterday", "weekend", "summer", "christmas", "xmas", "holidays",
        "holiday", "season", "half", "quarter", "whole", "entire", "full", "all", "first", "second", "ytd", "sept",
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]

    /// Everyday words for an account, allowed when an account was matched ("my investments in total").
    private static let accountWords: Set<String> = ["card", "cards", "account", "accounts", "checking", "savings", "saving", "cash",
                                                     "credit", "investment", "investments", "total", "combined"]
    /// Words that say what kind of thing a bill, store or category is ("the electric bill", "the household category").
    private static let thingWords: Set<String> = ["bill", "bills", "subscription", "payment", "category", "categories", "place",
                                                  "store", "shop"]
    /// The shorthand around a detail ("the savings one", "versus", "than").
    private static let shorthandWords: Set<String> = ["one", "ones", "vs", "versus", "than", "against"]

    /// The words that are none of: filler, a time word (when a period was named), a word of a store, category, account
    /// or bill that was matched, or part of a figure.
    private func leftover(_ words: String, _ probe: Reading, _ named: Set<Detail>) -> [String] {
        var text = " " + words + " "
        for f in Self.questionFrames { text = text.replacingOccurrences(of: " " + f + " ", with: " ") }
        var matched = Set<String>()
        func add(_ called: String) {
            matched.formUnion(called.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
            // "401(k)" is said "401k".
            matched.formUnion(called.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }.split(separator: " ").map(String.init))
        }
        probe.things.forEach { add(k.name($0)) }
        let untimed = Self.withoutSpans(words)
        k.accountsNamed(untimed).forEach { add($0.name) }
        accountsIn(untimed).forEach { add($0.label) }
        k.streamsNamed(words).forEach { add($0.merchant) }
        let timed = named.contains(.period) || named.contains(.months) || named.contains(.days)
        let months = Set(QuestionWords.monthNames + QuestionWords.monthShort)
        return text.split(separator: " ").map(String.init).filter { raw in
            let w = raw.hasSuffix("'s") ? String(raw.dropLast(2)) : raw
            if Self.fillerWords.contains(w) || Self.shorthandWords.contains(w) || matched.contains(w) { return false }
            if named.contains(.account), Self.accountWords.contains(w) { return false }
            if named.contains(.bill) || named.contains(.store), Self.thingWords.contains(w) { return false }
            if w.hasPrefix("$") || (named.contains(.amount) && w.allSatisfy { $0.isNumber || ".,k".contains($0) }) { return false }
            if timed, Self.timeWords.contains(w) || months.contains(w) || w.first?.isNumber == true { return false }
            // A word one of the readers knows alone: a category ("restaurants", "food"), a bill ("internet"), an account.
            return k.categoriesNamed(w).isEmpty && k.streamsNamed(w).isEmpty && k.accountsNamed(w).isEmpty
        }
    }

    // MARK: The details

    /// The kinds of detail the words name, read with code's own readers and not tied to the question above.
    private func detailsNamed(_ words: String, _ probe: Reading, _ reading: Reading, kindSlots: [BlankSlot]) -> Set<Detail> {
        var out = Set<Detail>()
        if probe.period != nil || !k.monthsNamed(words).isEmpty || k.periodNamed(words) != nil { out.insert(.period) }
        else if namedAverageMonths(words) != nil { out.insert(.months) }
        // Days for what's due, a span of net worth.
        if kindSlots.contains(.window), reading.days != nil { out.insert(.days); out.remove(.period); out.remove(.months) }
        if kindSlots.contains(.span), reading.span != nil || !reading.spans.isEmpty { out.insert(.period) }
        // A name both a store and a bill ("Streamflix") is whichever the question above has a blank for.
        let bills = k.streamsNamed(words).map(\.merchant)
        let stores = probe.things.filter { if case .store(let n) = $0 { return bills.contains(n) } else { return false } }
        let onlyStores = probe.things.filter { !stores.contains($0) }
        if !onlyStores.isEmpty { out.insert(.store) }
        // A word that is a category and part of a bill's name ("fitness") is the category where the question has no bill.
        let billBlank = kindSlots.contains(where: { [.stream, .stream2, .paying].contains($0) })
        let categoryNamed = !onlyStores.isEmpty && !billBlank
        if !categoryNamed, bills.contains(where: { b in !stores.contains(.store(b)) }) { out.insert(.bill) }
        if !stores.isEmpty { out.insert(kindSlots.contains(where: { [.thing, .thing2].contains($0) }) ? .store : .bill) }
        let untimed = Self.withoutSpans(words)
        if !k.accountsNamed(untimed).isEmpty || !accountsIn(untimed).isEmpty { out.insert(.account) }
        // A number is money only with a dollar sign, or where the question has a blank for money ("30 days" isn't).
        if AnswerCheck.amounts(in: words).first != nil, words.contains("$") || kindSlots.contains(.amount) || kindSlots.contains(.paying) {
            out.insert(.amount)
        }
        return out
    }

    private static func slot(_ slot: BlankSlot, holds d: Detail) -> Bool {
        switch d {
        case .period: return [.period, .month, .month2, .span, .overMonths].contains(slot)
        case .days: return slot == .window
        case .months: return slot == .overMonths || slot == .period
        case .store: return [.thing, .thing2].contains(slot)
        case .account: return [.account, .account2, .card].contains(slot)
        case .bill: return [.stream, .stream2, .paying].contains(slot)
        case .amount: return slot == .amount || slot == .paying
        }
    }

    /// The kind of detail a blank's value holds.
    private static func detail(of slot: BlankSlot, _ value: BlankValue) -> Detail? {
        switch value {
        case .period(let p): return p == nil ? nil : .period
        case .month, .span(.some), .overMonths: return .period
        case .thing(let t): return t == nil ? nil : .store
        case .account, .accounts: return .account
        case .card(let c): return c == nil ? nil : .account
        case .stream: return .bill
        case .paying: return .bill
        case .amount: return .amount
        case .window: return .days
        default: return nil
        }
    }

    /// A blank the reading's own field sets; a months blank only when the words name the months (6 is the default).
    private static func shouldCopy(_ slot: BlankSlot, _ value: BlankValue, _ words: String, _ q: Questions, monthPair: Bool) -> Bool {
        if slot == .overMonths || { if case .overMonths = value { return true } else { return false } }() {
            return q.namedAverageMonths(words) != nil
        }
        if slot == .month2 { return monthPair }
        return ![.count, .soFar, .span2].contains(slot)
    }
}
