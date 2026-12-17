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

    private enum Detail { case period, months, store, account, bill, amount }

    /// Whether `nq` changes the question above (`kind`, read as `above`) or asks one of its own. Code decides; when the
    /// words name something the question above has no blank for, or anything is unclear, it's a new question.
    public func followUp(_ nq: String, after kind: QuestionKind, _ above: Reading, best: KindGuess?, floor: Double) async -> FollowUp {
        let words = Self.followUpWords(nq)
        let openers = Self.followUpOpeners.sorted { $0.count > $1.count }
        let opener = openers.first { words.hasPrefix($0) }
        // A message that asks a question of its own isn't a follow-up, even of the same kind.
        if let best, best.id != "none" {
            if opener == nil, best.confidence >= floor { return .newQuestion }
            if opener != nil, best.id != kind.id, best.confidence >= Self.followUpSure { return .newQuestion }
        }
        // Openers chain ("and what about ..."): strip them all.
        var rest = words
        while let o = openers.first(where: { rest.hasPrefix($0) }) { rest = String(rest.dropFirst(o.count)) }
        let stripped = rest.trimmingCharacters(in: .whitespaces)
        guard !stripped.isEmpty else { return .newQuestion }

        let slots = Self.slots(of: kind)
        let probe = await read(stripped, for: QuestionKind.named("spendOn") ?? kind, fill: nil)
        let reading = await read(stripped, for: kind, fill: nil)
        let named = detailsNamed(stripped, probe, kindSlots: slots)
        guard !named.isEmpty else { return .newQuestion }
        // Nothing may be left over that the question can't use.
        guard leftover(stripped, probe, named).isEmpty else { return .newQuestion }
        // Every detail named must be one of the blanks of the question above.
        for d in named where !slots.contains(where: { Self.slot($0, holds: d) }) { return .newQuestion }
        // Two places or accounts named for a kind with room for one are a pair nobody asked for; a pair's months or
        // spans can't tell which one is replaced.
        if reading.things.count >= 2, !slots.contains(.thing2) { return .newQuestion }
        if reading.streams.count >= 2, !slots.contains(.stream2), !slots.contains(.paying) { return .newQuestion }
        if reading.accounts.count >= 2, !slots.contains(.account2), !["balance", "payFrom"].contains(kind.id) { return .newQuestion }
        if named.contains(.period) || named.contains(.months), slots.contains(.month2) || slots.contains(.span2)
            || above.spans.count >= 2 || above.months.count == 2 { return .newQuestion }

        // Build: the blanks of the question above that the words set, put on the reading above.
        var out = above, copied = Set<String>()
        for slot in slots {
            guard slot != .soFar, let value = value(of: slot, kind, reading, fallbacks: false) else { continue }
            guard let detail = Self.detail(of: slot, value), Self.shouldCopy(slot, value, stripped, self) else { continue }
            guard named.contains(detail) || (detail == .period && named.contains(.months)) else { continue }
            out = setting(out, slot, to: value, in: kind)
            copied.insert("\(detail)")
        }
        // Everything named must have been set.
        for d in named where !copied.contains("\(d)") && !(d == .months && copied.contains("\(Detail.period)")) { return .newQuestion }
        guard !copied.isEmpty else { return .newQuestion }
        return opener == nil ? .confirm(out) : .followUp(out)
    }

    // MARK: The words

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
        "holiday", "season", "half", "quarter", "whole", "entire", "full", "first", "second", "ytd", "sept",
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]

    /// Everyday words for an account, allowed when an account was matched.
    private static let accountWords: Set<String> = ["card", "cards", "account", "accounts", "checking", "savings", "saving", "cash",
                                                     "credit", "investment", "investments"]

    /// The words that are none of: filler, a time word (when a period was named), a word of a store, category, account
    /// or bill that was matched, or part of a figure.
    private func leftover(_ words: String, _ probe: Reading, _ named: Set<Detail>) -> [String] {
        var text = " " + words + " "
        for f in Self.questionFrames { text = text.replacingOccurrences(of: " " + f + " ", with: " ") }
        var matched = Set<String>()
        func add(_ called: String) {
            matched.formUnion(called.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        }
        probe.things.forEach { add(k.name($0)) }
        k.accountsNamed(words).forEach { add($0.name) }
        accountsIn(words).forEach { add($0.label) }
        k.streamsNamed(words).forEach { add($0.merchant) }
        let timed = named.contains(.period) || named.contains(.months)
        let months = Set(QuestionWords.monthNames + QuestionWords.monthShort)
        return text.split(separator: " ").map(String.init).filter { raw in
            let w = raw.hasSuffix("'s") ? String(raw.dropLast(2)) : raw
            if Self.fillerWords.contains(w) || matched.contains(w) { return false }
            if named.contains(.account), Self.accountWords.contains(w) { return false }
            if w.hasPrefix("$") || (named.contains(.amount) && w.allSatisfy { $0.isNumber || ".,k".contains($0) }) { return false }
            if timed, Self.timeWords.contains(w) || months.contains(w) || w.first?.isNumber == true { return false }
            // A category by an everyday word ("restaurants", "food").
            return k.categoriesNamed(w).isEmpty
        }
    }

    // MARK: The details

    /// The kinds of detail the words name, read with code's own readers and not tied to the question above.
    private func detailsNamed(_ words: String, _ probe: Reading, kindSlots: [BlankSlot]) -> Set<Detail> {
        var out = Set<Detail>()
        if probe.period != nil || !k.monthsNamed(words).isEmpty || k.periodNamed(words) != nil { out.insert(.period) }
        else if namedAverageMonths(words) != nil { out.insert(.months) }
        // A name both a store and a bill ("Streamflix") is whichever the question above has a blank for.
        let bills = k.streamsNamed(words).map(\.merchant)
        let stores = probe.things.filter { if case .store(let n) = $0 { return bills.contains(n) } else { return false } }
        let onlyStores = probe.things.filter { !stores.contains($0) }
        if !onlyStores.isEmpty { out.insert(.store) }
        if bills.contains(where: { b in !stores.contains(.store(b)) }) { out.insert(.bill) }
        if !stores.isEmpty { out.insert(kindSlots.contains(where: { [.thing, .thing2].contains($0) }) ? .store : .bill) }
        if !k.accountsNamed(words).isEmpty || !accountsIn(words).isEmpty { out.insert(.account) }
        if AnswerCheck.amounts(in: words).first != nil { out.insert(.amount) }
        return out
    }

    private static func slot(_ slot: BlankSlot, holds d: Detail) -> Bool {
        switch d {
        case .period: return [.period, .month, .span, .overMonths].contains(slot)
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
        default: return nil
        }
    }

    /// A blank the reading's own field sets; a months blank only when the words name the months (6 is the default).
    private static func shouldCopy(_ slot: BlankSlot, _ value: BlankValue, _ words: String, _ q: Questions) -> Bool {
        if slot == .overMonths || { if case .overMonths = value { return true } else { return false } }() {
            return q.namedAverageMonths(words) != nil
        }
        return ![.count, .window, .soFar, .month2, .span2].contains(slot)
    }
}
