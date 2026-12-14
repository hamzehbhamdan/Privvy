import Foundation

/// The Ask's questions: code reads what a question's words say into a `Reading`, and the answers (written next to
/// this file) read only that. Apple, when it helps at all, fills one detail code couldn't find, from the person's own
/// list; it never writes a figure.
public struct Questions: Sendable {
    public let data: AskData
    /// Places the person saved under a phrase. Used from the lists work on.
    public var savedLists: [(phrase: String, title: String)] = []

    public init(data: AskData, savedLists: [(phrase: String, title: String)] = []) {
        self.data = data
        self.savedLists = savedLists
    }

    var k: QuestionWords { QuestionWords(data: data) }
    var ins: Insights { data.insights }
    var s: SpendingSummary { ins.summary }
    var today: DayKey { ins.today }
    func money(_ c: Cents) -> String { MoneyFormat.string(c) }

    // MARK: Reading

    /// Whether the reading has what `slot` needs.
    func has(_ r: Reading, _ slot: QuestionKind.Slot) -> Bool {
        switch slot {
        case .period: return r.period != nil
        case .thing: return !r.things.isEmpty
        case .things2: return r.things.count >= 2
        case .account: return !r.accounts.isEmpty
        case .accounts2: return r.accounts.count >= 2
        case .stream: return !r.streams.isEmpty
        case .streams2: return r.streams.count >= 2
        case .amount: return r.amount != nil
        case .monthPair: return r.months.count == 2
        case .span: return r.span != nil
        case .window: return r.days != nil
        case .month: return r.month != nil
        }
    }

    /// What the words of a question say, for one kind. `fill`: Apple choosing from the person's own list a detail
    /// code couldn't find (it gets what the choice is about, and the options). Nil: code alone.
    public func read(_ words: String, for kind: QuestionKind,
                     fill: (@Sendable (_ about: String, _ options: [String]) async -> String?)?) async -> Reading {
        let q = words
        var r = Reading()
        let need = Set(kind.slots)
        if need.contains(.period) { r.period = k.periodNamed(q) }
        if need.contains(.thing) || need.contains(.things2) {
            let n = k.thingsNamed(q)
            r.things = n.things
            r.loose = n.loose
            if r.things.isEmpty, need.contains(.thing), !kind.optional.contains(.thing) {
                let cats = ins.ledger.categories.filter { $0.kind == .spending }
                let stores = s.merchantCandidates(in: nil).map(\.name)
                if let pick = await fill?("Which spending category or store the question is about, or none if it names none.",
                                          cats.map(\.name) + stores + ["none"]), pick != "none" {
                    r.appleFilled.append("thing=\(pick)")
                    if let c = cats.first(where: { $0.name == pick }) { r.things = [.category(c.id)] } else { r.things = [.store(pick)] }
                    r.loose.append(contentsOf: r.things.compactMap { if case .category(let id) = $0 { return id } else { return nil } })
                }
            }
            if kind.id == "budgetCategory" { r.things = r.things.filter { if case .category = $0 { return true } else { return false } } }
        }
        if need.contains(.account) || need.contains(.accounts2) {
            r.accounts = accountsIn(q)
            if r.accounts.isEmpty, need.contains(.account) {
                let options = k.visibleAccounts.map(\.name) + ["Checking and savings", "All cards", "All investments", "none"]
                if let pick = await fill?("Which of the person's accounts the question is about, or none.", options), pick != "none" {
                    r.appleFilled.append("account=\(pick)")
                    let p = k.parts
                    switch pick {
                    case "Checking and savings": r.accounts = [AccountPick(label: pick, cents: k.cashAndSavings, kind: "cash")]
                    case "All cards": r.accounts = [AccountPick(label: "Owed on your cards", cents: p.debtsCents, kind: "cards")]
                    case "All investments": r.accounts = [AccountPick(label: "Investments", cents: p.cents(.investments), kind: "investments")]
                    default:
                        if let a = k.visibleAccounts.first(where: { $0.name == pick }) {
                            r.accounts = [AccountPick(label: a.name, cents: a.currentCents ?? 0, kind: a.kind == .credit ? "card" : a.kind == .investment ? "investment" : "account")]
                        }
                    }
                }
            }
        }
        if need.contains(.stream) || need.contains(.streams2) || kind.id == "payFrom" {
            r.streams = k.streamsNamed(q)
            if r.streams.isEmpty, need.contains(.stream) {
                let names = k.activeOut.map(\.merchant)
                if let pick = await fill?("Which of the person's recurring bills or subscriptions the question is about, or none.",
                                          names + ["none"]), pick != "none" {
                    r.appleFilled.append("stream=\(pick)")
                    r.streams = k.activeOut.filter { $0.merchant == pick }
                }
            }
        }
        if need.contains(.amount) || kind.id == "payFrom" { r.amount = k.amount(q) }
        if need.contains(.monthPair) {
            let m = k.monthsNamed(q)
            if m.count >= 2 { r.months = [m[0], m[1]] } else if let one = m.first { r.months = [one, one.previous] }
        }
        if need.contains(.span) {
            r.span = netWorthSpan(q)
            if kind.id == "netWorthChange" {
                let named = netWorthSpans(q)
                r.spans = named.count >= 2 ? named : (r.span.map { [$0] } ?? [])
            } else {
                r.spans = r.span.map { [$0] } ?? []
            }
        }
        if need.contains(.window) { r.days = window(q) }
        if need.contains(.month) { r.month = k.monthsNamed(q).first }
        readWhatTheAnswersUse(q, kind, into: &r)
        return r
    }

    /// The words the prototype's answers read for themselves, now read here: months to average, the cards named,
    /// "together", a card's payments, a default period, and the lines said before an answer.
    private func readWhatTheAnswersUse(_ q: String, _ kind: QuestionKind, into r: inout Reading) {
        switch kind.id {
        case "spendAverage", "incomeAverage": r.overMonths = averageMonths(q)
        case "cashFlow": r.overMonths = k.monthsSpan(q)
        case "cardPayment": r.cards = k.accountsNamed(q).filter { $0.kind == .credit }.map(\.name)
        case "payFrom":
            r.cards = k.accountsNamed(q).filter { $0.kind == .credit }.map(\.name)
            r.together = k.has(q, "together", "combined", "both", "total")
            let cardsNamed = r.accounts.contains { $0.kind == "card" || $0.kind == "cards" }
            r.cardPaymentsOnly = cardsNamed && k.has(q, "payment", "card bill")
        case "spendByCategory":
            // No period: where the money goes, so this year rather than ten days of this month; "a month" is this month.
            if r.period == nil {
                r.period = k.has(q, "a month", "per month", "monthly", "each month")
                    ? Period(range: k.monthRange(today.monthKey), words: "this month")
                    : Period(range: k.thisYear, words: "this year")
            }
        default: break
        }
        // Kinds of income or spending the data doesn't separate: say so, then show what it has.
        if ["incomeIn", "incomeAverage", "cashFlow"].contains(kind.id) {
            let kinds = ins.ledger.categories.filter { $0.kind == .income }.map { $0.name.lowercased() }
            if let w = ["freelance", "side", "gig", "bonus", "tips", "commission", "dividend", "refund", "rental", "contract"]
                .first(where: { w in k.lower(q).range(of: #"\b"# + w + #"s?\b"#, options: .regularExpression) != nil && !kinds.contains { $0.contains(w) } }) {
                r.notes.append("I can't tell which of it is \(w) income; here's everything that came in.")
            }
        }
        if ["spendTotal", "spendByCategory"].contains(kind.id),
           let w = ["essentials", "essential", "needs", "wants", "necessities", "discretionary", "fixed costs", "fun money"].first(where: { k.has(q, $0) }) {
            r.notes.append("I can't tell which spending counts as \(w); here it is by category.")
        }
    }

    // MARK: Describing

    /// The reading as short lines, for the record and the tests.
    public func describe(_ r: Reading) -> [String] {
        var out: [String] = []
        if let p = r.period { out.append("period=\(p.words)") }
        if !r.things.isEmpty { out.append("things=" + r.things.map(k.name).joined(separator: "+")) }
        if !r.accounts.isEmpty { out.append("accounts=" + r.accounts.map(\.label).joined(separator: "+")) }
        if !r.streams.isEmpty { out.append("streams=" + r.streams.map(\.merchant).joined(separator: "+")) }
        if let a = r.amount { out.append("amount=\(money(a))") }
        if r.months.count == 2 { out.append("months=\(r.months[0])/\(r.months[1])") }
        if let x = r.span { out.append("span=\(x)") }
        if let x = r.days { out.append("days=\(x)") }
        if let x = r.month { out.append("month=\(x)") }
        return out + r.appleFilled
    }

    // MARK: Words that read to a number or a kind

    /// Accounts the question names, in order: kinds ("checking", "savings", "cash", "cards", "investments") and
    /// accounts by name.
    func accountsIn(_ q: String) -> [AccountPick] {
        let l = k.lower(q)
        func at(_ words: [String]) -> Int? {
            words.compactMap { w in l.range(of: #"\b"# + w, options: .regularExpression).map { l.distance(from: l.startIndex, to: $0.lowerBound) } }.min()
        }
        var found: [(Int, AccountPick)] = []
        let named = k.accountsNamed(q)
        for a in named {
            let words = MerchantMatch.key(a.name).split(separator: " ").map(String.init).filter { $0.count >= 3 }
            let kind = a.kind == .credit ? "card" : a.kind == .investment ? "investment" : "account"
            found.append((at(words) ?? 0, AccountPick(label: a.name, cents: a.currentCents ?? 0, kind: kind)))
        }
        let p = k.parts
        let kinds: [([String], AccountPick, String)] = [
            (["checking", "chequing", "checkng", "chekcing"], AccountPick(label: "Checking", cents: k.checking, kind: "checking"), "account"),
            (["saving"], AccountPick(label: "Savings", cents: k.savings, kind: "savings"), "account"),
            (["cash"], AccountPick(label: "Checking and savings", cents: k.cashAndSavings, kind: "cash"), "account"),
            (["cards?\\b", "credit", "owe", "debt"], AccountPick(label: "Owed on your cards", cents: p.debtsCents, kind: "cards"), "card"),
            (["invest", "retirement", "portfolio", "brokerage"], AccountPick(label: "Investments", cents: p.cents(.investments), kind: "investments"), "investment"),
        ]
        for (words, acct, namedKind) in kinds {
            guard let pos = at(words) else { continue }
            // "my Granite card" is the Granite Card, not all cards; "Rainy Day Savings" is savings.
            if named.contains(where: { n in
                (namedKind == "card" && n.kind == .credit) || (namedKind == "investment" && n.kind == .investment)
                    || (acct.kind == "savings" && n.name.lowercased().contains("saving")) || (acct.kind == "checking" && n.name.lowercased().contains("checking"))
            }) { continue }
            if acct.kind == "cash", found.contains(where: { $0.1.kind == "checking" || $0.1.kind == "savings" }) { continue }
            found.append((pos, acct))
        }
        return found.sorted { $0.0 < $1.0 }.map(\.1)
    }

    func netWorthSpan(_ q: String) -> NetWorthRange? {
        let h = { (w: String...) in w.contains { k.lower(q).contains($0) } }
        if h("week", " wk ") { return .oneWeek }
        if h("6 month", "six month", "half a year", "half year") { return .sixMonths }
        if h("3 month", "three month", "quarter") { return .threeMonths }
        if h("year", "12 month", "ytd", " yr ") { return .oneYear }
        if h("all time", "ever", "since i started") { return .all }
        if h("month", " mnth", " mo ") { return .oneMonth }
        return nil
    }

    /// Every net worth span the question names, in the order named ("the last month or the last three months").
    func netWorthSpans(_ q: String) -> [NetWorthRange] {
        var l = " " + k.lower(q) + " "
        let patterns: [(String, NetWorthRange)] = [
            (#"\b(6|six) ?months?\b|half (a )?year"#, .sixMonths),
            (#"\b(3|three) ?months?\b|\bquarter\b"#, .threeMonths),
            (#"\b12 ?months?\b|\byears?\b|\bytd\b|\byr\b"#, .oneYear),
            (#"\bweeks?\b|\bwk\b"#, .oneWeek),
            (#"all time|\bever\b|since i started"#, .all),
            (#"\bmonths?\b|\bmnth\b"#, .oneMonth),
        ]
        var found: [(Int, NetWorthRange)] = []
        for (p, r) in patterns {
            while let at = l.range(of: p, options: .regularExpression) {
                found.append((l.distance(from: l.startIndex, to: at.lowerBound), r))
                l.replaceSubrange(at, with: String(repeating: "_", count: l.distance(from: at.lowerBound, to: at.upperBound)))
            }
        }
        var out: [NetWorthRange] = []
        for (_, r) in found.sorted(by: { $0.0 < $1.0 }) where !out.contains(r) { out.append(r) }
        return out
    }

    func window(_ q: String) -> Int? {
        let l = " " + k.lower(q) + " "
        let has = { (w: String...) in w.contains { l.contains($0) } }
        if has("tomorrow", "tmrw", "tmr ") { return 1 }
        if has("before payday", "before my paycheck", "before i get paid"), let pay = k.nextPaycheck { return max(1, pay.day.days(since: today)) }
        if has("2 weeks", "two weeks", "14 days", "fortnight") { return 14 }
        if has("3 weeks", "three weeks", "21 days") { return 21 }
        if has("week", "7 days", "seven days") { return 7 }
        if has("60 days", "2 months", "two months") { return 60 }
        if has("end of the year", "end of year", "rest of the year", "new year", "year end", "year-end") { return DayKey(today.year, 12, 31).days(since: today) }
        if has("end of the month", "end of month", "rest of the month", "this month") { return today.monthKey.lastDay.days(since: today) }
        if has("30 days", "month") { return 30 }
        return nil
    }

    /// Months to average over: the span the question names ("last 3 months", "the past year"), else 6.
    func averageMonths(_ q: String) -> Int {
        if let n = k.monthsSpan(q) { return n }
        if k.has(q, "past year", "last year", "over a year", "over the year", "12 months", "twelve months", "past 12", "last 12") { return 12 }
        if k.has(q, "this year", "ytd") { return max(today.month - 1, 1) }
        return 6
    }
}
