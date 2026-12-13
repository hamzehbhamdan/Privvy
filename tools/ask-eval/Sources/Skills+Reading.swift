import Foundation
@testable import MoneyCore

/// Readers added after the first held-out run (Dec 13), for the kinds of question it missed: more than one thing
/// named, what-ifs, periods, and questions no figure answers. Tuned against questions.json and heldout.json;
/// heldout2.json was written by someone else and frozen before these existed.
extension Skills {
    // MARK: What no figure answers

    /// A sentence saying what Finances can't tell, when the question asks for a judgment, a reason, usage, a sync
    /// time or who paid. Nil when the figures answer it.
    func unknowable(_ q: String, skill: String) -> String? {
        if has(q, " sync", "synced", "last updated", "refreshed", "last refresh") { return "I can't see when your accounts last synced." }
        if has(q, "client", "customer", "invoice") { return "I can't tell who paid you or when a payment was due." }
        if has(q, " why ", "reason", "what caused", "a party", "because of", "what happened") {
            return "I can't tell why; I can only show the amounts."
        }
        if ["subscriptions", "bills"].contains(skill) || !streamsNamed(q).isEmpty,
           has(q, " use ", " used ", " using ", "usage", " use it", "worth it", "worth keeping") {
            return "I can't see how much you use it; I can only see what you're charged."
        }
        if skill == "investments", has(q, "market", "performing", "performance", "up or down", "beating") {
            return "I can't separate market moves from money you added or withdrew."
        }
        let l = lower(q)
        let enough = l.range(of: #"\b(enough|enuf)\b(?!\s+(to|for)\b)"#, options: .regularExpression) != nil
        if enough || has(q, "doing ok", "doing okay", "doing alright", "doing well", "doing good", "doing fine", "am i ok", "am i okay",
                         "good shape", "bad shape", "killing me", "worried", "stressed", "freaking out", "get by", "for a while",
                         "sideways", "is that a lot", "is that bad", "is that good", "is that normal", "too much", "what should",
                         "should i") {
            return "I can't judge that for you; I can only show the figures."
        }
        return nil
    }

    func hedged(_ text: String) -> Bool { let l = text.lowercased(); return Checks.hedges.contains { l.contains($0) } }

    // MARK: Things named

    /// Places the person spent at that the question names, in the order it names them: the whole name, or a word of
    /// it that only that place has.
    func storesNamed(_ q: String) -> [String] {
        let key = " " + MerchantMatch.key(q) + " "
        let generic: Set<String> = ["market", "foods", "kitchen", "table", "goods", "apartments", "court", "coffee", "corner",
                                    "tavern", "pharmacy", "fitness", "mobile", "fiber", "electric", "outfitters", "assist",
                                    "store", "stores", "shop", "card", "bank", "house", "place"]
        var hits: [(Int, String)] = []
        for m in s.merchantCandidates(in: nil) where !hits.contains(where: { $0.1 == m.name }) {
            let k = MerchantMatch.key(m.name)
            var at = key.range(of: " \(k) ")
            if at == nil {
                for w in k.split(separator: " ").map(String.init) where w.count >= 5 && !generic.contains(w) {
                    if let r = key.range(of: " \(w) ") { at = r; break }
                }
            }
            if let at { hits.append((key.distance(from: key.startIndex, to: at.lowerBound), m.name)) }
        }
        return hits.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// Everyday words for spending the app's aliases don't have. A loose one is said as a guess.
    static let categoryWords: [(word: String, ids: [String], loose: Bool)] = [
        ("food", ["groceries", "dining"], false), ("foods", ["groceries", "dining"], false),
        ("drugstore", ["health"], true), ("drug store", ["health"], true), ("prescriptions", ["health"], true),
        ("rides", ["transport"], true), ("ubers", ["transport"], true), ("taxis", ["transport"], true),
        ("home stuff", ["household"], true), ("household stuff", ["household"], false),
    ]

    /// Spending categories the question names, in order: by name, by the app's everyday words, and by `categoryWords`.
    func categoriesNamed(_ q: String) -> [(id: CategoryID, loose: Bool)] {
        let l = lower(q)
        let cats = ins.ledger.categories.filter { $0.kind == .spending }
        var hits: [(at: Int, id: CategoryID, loose: Bool)] = []
        func at(_ w: String) -> Int? {
            l.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: w) + #"(s|es)?\b"#, options: .regularExpression)
                .map { l.distance(from: l.startIndex, to: $0.lowerBound) }
        }
        func add(_ id: CategoryID, _ p: Int, loose: Bool) {
            guard cats.contains(where: { $0.id == id }), !hits.contains(where: { $0.id == id }) else { return }
            hits.append((p, id, loose))
        }
        for c in cats where c.id.rawValue != "other" {
            let words = [c.id.rawValue] + c.name.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
                .filter { $0.count >= 4 && !["care", "personal", "other"].contains($0) }
            for w in words { if let p = at(w) { add(c.id, p, loose: false); break } }
        }
        for (w, id) in QueryParser.aliases { if let p = at(w) { add(id, p, loose: false) } }
        for e in Self.categoryWords { if let p = at(e.word) { e.ids.forEach { add(CategoryID(rawValue: $0), p, loose: e.loose) } } }
        if hits.count >= 2 {
            let year = s.spendingByCategory(range: DayRange(today.adding(days: -364), today))
            let used = hits.filter { (year[$0.id] ?? 0) > 0 }
            if !used.isEmpty { hits = used }
        }
        return hits.sorted { $0.at < $1.at }.map { ($0.id, $0.loose) }
    }

    enum Thing: Equatable {
        case store(String), category(CategoryID)
    }

    func name(_ t: Thing) -> String {
        switch t {
        case .store(let n): return n
        case .category(let id): return ins.category(id).name
        }
    }

    /// "at Juniper Kitchen", "on Groceries".
    func onThing(_ t: Thing) -> String {
        switch t {
        case .store(let n): return "at \(n)"
        case .category(let id): return "on \(ins.category(id).name)"
        }
    }

    func total(_ t: Thing, _ r: DayRange) -> Cents {
        switch t {
        case .category(let id): return s.spendingByCategory(range: r)[id] ?? 0
        case .store(let n):
            let k = MerchantMatch.key(n)
            return s.spending(on: .phrase(k), in: r,
                              merchants: Set(s.merchantCandidates(in: nil).filter { MerchantMatch.key($0.name) == k }.map(\.key))).cents
        }
    }

    /// Stores, then categories, as the question names them; and the loose words it took as a guess.
    func thingsNamed(_ q: String) -> (things: [Thing], loose: [CategoryID]) {
        let stores = storesNamed(q)
        // A store's name isn't read for categories too ("Fieldstone Foods" isn't food).
        var rest = " " + MerchantMatch.key(q) + " "
        for st in stores { rest = rest.replacingOccurrences(of: " " + MerchantMatch.key(st) + " ", with: "  ") }
        let cats = categoriesNamed(rest)
        // A store's own category word ("Sakura Table" isn't "table") never counts twice: stores first.
        return (stores.map { .store($0) } + cats.map { .category($0.id) }, cats.filter(\.loose).map(\.id))
    }

    func guessLine(_ loose: [CategoryID]) -> String {
        "My best guess is that you mean \(loose.map { ins.category($0).name }.joined(separator: " and ")) spending."
    }

    // MARK: Periods

    /// "the last 6 months", "the past half year", "the last quarter": a span of months up to and including this one,
    /// as the app's cash-flow tool counts it. Nil when the question names none.
    func monthsSpan(_ q: String) -> Int? {
        if has(q, "half year", "half a year", "half-year", "6 months", "six months") { return 6 }
        if has(q, "last quarter", "past quarter", "3 months", "three months") { return 3 }
        let l = lower(q)
        let words = ["two": 2, "four": 4, "five": 5, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12]
        guard let m = l.range(of: #"\b(last|past|previous|over the|in the)\s+(\d{1,2}|two|four|five|seven|eight|nine|ten|eleven|twelve)\s+months?\b"#,
                              options: .regularExpression) else { return nil }
        let n = String(l[m]).split(separator: " ").compactMap { Int($0) ?? words[String($0)] }.first
        return n.map { min(max($0, 1), 12) }
    }

    var thisYear: DayRange { QueryPeriod.thisYear.range(today: today) ?? monthRange(today.monthKey) }

    /// The first period the question names: a month, a span of months, or what the app's reader finds. With its words.
    func periodNamed(_ q: String) -> (range: DayRange, words: String)? {
        if let p = QueryParser.period(in: q, today: today), let r = p.range(today: today) {
            if case .month(let m) = p, m == today.monthKey.previous, has(q, "last month") { return (r, "last month") }
            return (r, p.phrase(today: today))
        }
        if let n = monthsSpan(q) {
            return (DayRange(today.monthKey.adding(months: -(n - 1)).firstDay, today), "over the last \(n) months")
        }
        if let m = monthsNamed(q).first {
            return (monthRange(m), m == today.monthKey ? "this month" : m == today.monthKey.previous && has(q, "last month") ? "last month" : "in \(monthName(m))")
        }
        return nil
    }

    // MARK: What-ifs

    /// The account a what-if takes money from or asks about: "from savings", "out of checking", "left in savings".
    func sourceAccount(_ q: String) -> (name: String, cents: Cents)? {
        let l = lower(q)
        for (w, name, cents) in [("saving", "savings", savings), ("checking", "checking", checking), ("chequing", "checking", checking)] {
            if l.range(of: #"\b(from|out of|with|using|in|of)\s+(my\s+|the\s+)?"# + w, options: .regularExpression) != nil { return (name, cents) }
        }
        return nil
    }

    func asksWhatsLeft(_ q: String) -> Bool { has(q, "left", "leave", "would i have", "remain", "after") }

    /// "cut by a fifth", "dropped 20%", "halved": the share taken away, or nil.
    func cutShare(_ q: String) -> Double? {
        guard has(q, " cut", "drop", " fell", " fall", " lose", " lost", "reduc", "halv", "shrank", "went down", "smaller", "less pay") else { return nil }
        let l = lower(q)
        if let r = l.range(of: #"(\d{1,2})\s?(%|percent)"#, options: .regularExpression),
           let n = Double(l[r].prefix { $0.isNumber }) { return n / 100 }
        if has(q, "a fifth", "one fifth", "1/5") { return 0.2 }
        if has(q, "a quarter", "one quarter", "1/4") { return 0.25 }
        if has(q, "a third", "one third", "1/3") { return 1.0 / 3 }
        if has(q, "a tenth", "one tenth", "1/10") { return 0.1 }
        if has(q, "half", "halved") { return 0.5 }
        return nil
    }

    /// Pay cut by a share: what an average month would be, against what the recurring bills cost. An estimate.
    func payCut(_ q: String) -> SkillAnswer? {
        guard let share = cutShare(q) else { return nil }
        let avg = averageIncome()
        let cut = Cents((Double(avg) * (1 - share)).rounded())
        let recurring = subsMonthly + billsMonthly
        let spend = averageSpending()
        var t = "With that cut, your average month of income, \(money(avg)) over the last 6 full months, would be about \(money(cut))."
        t += " Your recurring bills and subscriptions come to \(money(recurring)) a month, so about \(money(cut - recurring)) would be left after them"
        t += ", and your average spending is \(money(spend)) a month. That's an estimate."
        return SkillAnswer(text: t, figures: [avg, cut, recurring, cut - recurring, spend, abs(cut - spend)])
    }

    /// "Is X or Y bigger": the larger one named, when the question compares.
    func compares(_ q: String) -> Bool {
        has(q, " or ", " vs ", " vs. ", "versus", "compared", "bigger", "more", "pricier", "higher", "larger", "which")
    }

    func biggest(_ items: [(String, Cents)], _ phrase: String = "is the bigger one") -> String {
        guard items.count >= 2, let top = items.max(by: { $0.1 < $1.1 }) else { return "" }
        if items.allSatisfy({ $0.1 == top.1 }) { return " They're the same." }
        return " \(top.0) \(phrase), by \(money(top.1 - (items.filter { $0.0 != top.0 }.map(\.1).max() ?? 0)))."
    }
}
