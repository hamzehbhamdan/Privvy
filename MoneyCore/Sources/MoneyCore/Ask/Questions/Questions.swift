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

    /// The merchants each list phrase counts, set while an answer is worked out (see `answer`).
    var counted: [String: Set<String>] = [:]

    var k: QuestionWords { QuestionWords(data: data, savedLists: savedLists) }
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
        case .amount: return r.amount != nil || r.biggest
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
        // Two places compared as a habit ("do I spend more at…"), with no period named: this year.
        if kind.id == "spendCompare", r.period == nil, k.has(q, "do i spend", "do i usually", "do i normally", "do i tend to") {
            r.period = Period(range: k.thisYear, words: "this year")
        }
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
                    case "All cards": r.accounts = [AccountPick(label: "Owed on your cards", cents: p.cents(.cards), kind: "cards")]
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
        // An amount paid out of an account, said without "$" ("if I pay 2000 from savings", "after a 3k payment").
        if kind.id == "payFrom", r.amount == nil { r.amount = k.paidAmount(q) }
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
    /// What dropping something would save is asked ("if I cancel …, how much would I save"); a savings account isn't.
    private func asksSaving(_ q: String) -> Bool {
        k.has(q, " save", "saving", "cancel", " drop", "stopped", "stop ", "quit", "cut out", "get rid", "got rid")
            && !k.has(q, "savings account", "my savings")
    }

    private func readWhatTheAnswersUse(_ q: String, _ kind: QuestionKind, into r: inout Reading) {
        switch kind.id {
        case "spendAverage", "incomeAverage":
            r.overMonths = averageMonths(q)
            r.asksSaving = kind.id == "spendAverage" && asksSaving(q)
        case "cashFlow":
            r.overMonths = k.monthsSpan(q)
            r.eachMonth = k.lower(q).range(of: #"\b(each|every|per|a|by)\s+month\b|\bmonth by month\b|\bmonthly\b|\bavg\b|\baverage\b"#,
                                         options: .regularExpression) != nil
        case "upcoming":
            // A month ahead ("in January", "next month"): `window` runs through its last day, and the answer keeps its items.
            if let m = k.monthAhead(q), m > today.monthKey, !k.untilAMonth(q), r.days == m.lastDay.days(since: today) + 1 { r.month = m }
        case "cardPayment": r.cards = k.accountsNamed(q).filter { $0.kind == .credit }.map(\.name)
        case "recurringCompare":
            r.together = k.has(q, "together", "combined", "both", "total", "in all", "save", "cancel", " cut ", "drop")
            r.asksSaving = asksSaving(q)
            r.yearly = k.yearlyAsked(q)
        case "recurringOne", "subscriptions":
            r.asksSaving = asksSaving(q)
            r.yearly = k.yearlyAsked(q)
        case "billsTotal": r.yearly = k.yearlyAsked(q)
        case "incomeIn":
            // Interest alone: not pay and interest together ("everything from pay or interest").
            r.interestOnly = k.has(q, "interest") && !k.has(q, " pay ", " pay,", "salary", "paycheck", "wage", "everything", "all my income")
            if r.interestOnly {
                // An account named ("Rainy Day Savings"), or "my savings": the savings accounts.
                var named = k.accountsNamed(q).filter { $0.kind == .depository || $0.kind == .investment }
                if named.isEmpty, k.has(q, "saving") {
                    named = k.visibleAccounts.filter { $0.kind == .depository && ($0.subtype == "savings" || $0.name.lowercased().contains("saving")) }
                }
                r.interestAccounts = named.map(\.name)
            }
        // "My biggest purchase this month", "the most expensive thing I bought": not "my biggest monthly spend" (a month).
        case "bigPurchases":
            r.biggest = k.lower(q).range(of: #"\b(biggest|largest|most expensive|priciest)\s+((single|one)\s+)?(thing|purchase|buy|item|charge|transaction)s?\b"#,
                                         options: .regularExpression) != nil
        case "payFrom":
            r.cards = k.accountsNamed(q).filter { $0.kind == .credit }.map(\.name)
            r.together = k.has(q, "together", "combined", "both", "total")
            let cardsNamed = r.accounts.contains { $0.kind == "card" || $0.kind == "cards" }
            // Paying a card is paying what's due on it (the statement), unless the words say its whole balance.
            r.cardPaymentsOnly = cardsNamed && !Self.wholeBalance(q, k)
        case "topStores":
            r.count = placesCount(q)
            // A category named: the places in it ("where do I spend the most on groceries"). Not one said beside places
            // of every kind ("the shops and restaurants I go to"): that's all of them.
            let n = Self.everyKindOfPlace(q, k) ? (things: [Thing](), loose: [CategoryID]()) : k.thingsNamed(q)
            r.things = n.things.filter { if case .category = $0 { return true } else { return false } }
            r.loose = n.loose.filter { id in r.things.contains(.category(id)) }
        case "monthRank":
            r.overMonths = k.monthsSpan(q).map { $0 } ?? (k.has(q, "past year", "past 12 months", "last 12 months", "twelve months") ? 12 : nil)
            if r.overMonths == nil { r.period = rankPeriod(q) }
            r.withThisMonth = includesThisMonth(q) ?? false
        case "budgetLeft":
            // A purchase to take off what's left ("if I spend $85 on a basket").
            if let a = k.amount(q), k.has(q, "if i", "after", "spend", "buy", "purchase", "pay for", "get a", "cost") { r.amount = a }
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
        // "Wants" as spending ("needs vs wants", "on wants"), not "my accountant wants".
        let wantsNoun = k.lower(q).range(of: #"\b(on|for|vs\.?|versus|and|or|my|the|of)\s+wants\b|\bwants\s+(vs\.?|versus|and|or)\b"#,
                                       options: .regularExpression) != nil
        if ["spendTotal", "spendByCategory"].contains(kind.id),
           let w = ["essentials", "essential", "needs", "wants", "necessities", "discretionary", "fixed costs", "fun money"]
               .first(where: { k.has(q, $0) && ($0 != "wants" || wantsNoun) }) {
            r.notes.append("I can't tell which spending counts as \(w); here it is by category.")
        }
        // "Why was my spending so high in September": no reason, but where it went.
        if Self.spendingWhy.contains(kind.id), k.spendingWhyAsked(q) {
            r.notes.append("I can't tell why; here's where the money went.")
        }
    }

    /// The spending kinds that answer "why was my spending so high" with where the money went.
    static let spendingWhy: Set<String> = ["spendTotal", "spendByCategory", "spendOn", "monthCompare", "topStores"]

    /// The words say a card's whole balance, not the payment due on it.
    static func wholeBalance(_ q: String, _ k: QuestionWords) -> Bool {
        k.has(q, "pay off", "payoff", "paid off", "pay it off", "pay them off", "in full", "whole balance", "full balance",
              "entire balance", "total balance", "everything i owe", "all i owe", "what i owe", "the balance", "balances")
    }

    /// How many places a question asks for ("top 3", "my ten biggest merchants"), from 1 to 20. Nil: none named (5).
    /// "shops and restaurants", "stores or restaurants": a kind of place said beside places of every kind.
    static func everyKindOfPlace(_ q: String, _ k: QuestionWords) -> Bool {
        let places = #"(?:shops|stores|places|merchants|businesses|vendors|spots)"#
        let kind = #"(?:restaurants|bars|cafes|coffee shops|grocery stores|supermarkets)"#
        let l = k.lower(q)
        return l.range(of: #"\b"# + places + #"\s+(?:and|or|&)\s+(?:\w+\s+)?"# + kind + #"\b"#, options: .regularExpression) != nil
            || l.range(of: #"\b"# + kind + #"\s+(?:and|or|&)\s+(?:\w+\s+)?"# + places + #"\b"#, options: .regularExpression) != nil
    }

    func placesCount(_ q: String) -> Int? {
        let l = k.lower(q)
        let words = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
                     "ten": 10, "twelve": 12, "fifteen": 15, "twenty": 20]
        let n = #"(\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten|twelve|fifteen|twenty)"#
        let patterns = [#"\btop\s+"# + n + #"\b"#,
                        #"\b"# + n + #"\s+(?:biggest|largest|top|highest|most|main|favou?rite)\b"#,
                        #"\b"# + n + #"\s+(?:places|stores|shops|merchants|payees|restaurants|businesses|vendors|spots)\b"#]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p), let m = re.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)),
                  let r = Range(m.range(at: 1), in: l) else { continue }
            let w = String(l[r])
            if let v = Int(w) ?? words[w], (1...20).contains(v) { return v == 5 ? nil : v }
        }
        return nil
    }

    /// The months a ranking names, when not this year's: another year ("in 2025", "last year"), the months since one
    /// ("since June") or between two ("between January and June"). Nil: this year's full months.
    func rankPeriod(_ q: String) -> Period? {
        let named = k.monthsNamed(q)
        if named.count >= 2, k.has(q, "between", "from", " to ", "through", " thru ", " till ", " until ") {
            let a = min(named[0], named[1]), b = max(named[0], named[1])
            guard a < b, a.firstDay <= today else { return nil }
            func name(_ m: MonthKey) -> String { m.year == today.year ? k.monthName(m) : "\(k.monthName(m)) \(m.year)" }
            return Period(range: DayRange(a.firstDay, min(b.lastDay, today)), words: "from \(name(a)) to \(name(b))")
        }
        guard let p = k.periodNamed(q) else { return nil }
        let start = p.range.start, y = start.year
        if y < today.year, start == DayKey(y, 1, 1), p.range.end == DayKey(y, 12, 31) { return p }
        // Since a month: from its first day up to today.
        if p.range.end == today, start.day == 1, start < today.monthKey.firstDay, start != DayKey(today.year, 1, 1) {
            return Period(range: p.range, words: "since \(k.monthName(start.monthKey))" + (y == today.year ? "" : " \(y)"))
        }
        return nil
    }

    /// Whether a ranking of months takes this month so far too: true when the words say so ("including this month"),
    /// false when they leave it out ("full months only"), nil when they don't say.
    func includesThisMonth(_ q: String) -> Bool? {
        let name = k.monthName(today.monthKey).lowercased()
        let it = ["this month", name, "the current month", "this one"]
        if k.has(q, "full months", "complete months", "finished months", "leave out", "leaving out", "excluding", "exclude",
                 "without", "not counting", "except", "before this month", "before \(name)") { return false }
        for w in it where k.has(q, "including \(w)", "include \(w)", "with \(w)", "counting \(w)", "and \(w)", "plus \(w)",
                                 "\(w) too", "\(w) included", "\(w) so far") { return true }
        return nil
    }

    // MARK: Fitting and declining

    /// A status question that the judgment words alone would decline: "am I ok on my grocery budget" (the budget
    /// against what was spent), "enough left if I buy a $85 basket" (what the purchase would leave).
    func statusAsked(_ q: String, _ type: QuestionKind) -> Bool {
        if k.has(q, "should") { return false }
        if type.topic.rawValue == "budget", k.has(q, "budget"),
           k.has(q, "am i ok", "am i okay", "doing ok", "doing okay", "doing alright", "doing well", "doing good", "doing fine") { return true }
        if type.id == "afford", k.amount(q) != nil,
           k.lower(q).range(of: #"\b(enough|enuf)\s+(left|room)\b"#, options: .regularExpression) != nil { return true }
        return false
    }

    /// The reader's name for each topic, for the words only it can't know.
    static let skill = ["spending": "spending", "income": "irregularIncome", "accounts": "accounts", "netWorth": "netWorth",
                        "budget": "budget", "bills": "bills", "planning": "afford"]

    /// The type the question's details fit, when Apple picked a near one: a store or category named under "where do I
    /// spend the most", a past month or a category under this month's budget, an account under net worth.
    func fitted(_ type: QuestionKind, _ q: String) -> QuestionKind {
        // A move can lead to another ("my 401k" under investments is a balance; two balances with "than" a comparison).
        var t = type
        for _ in 0..<3 {
            let next = fittedOnce(t, q)
            if next.id == t.id { break }
            t = next
        }
        return t
    }

    func fittedOnce(_ type: QuestionKind, _ q: String) -> QuestionKind {
        let things = k.thingsNamed(q).things
        let accounts = accountsIn(q)
        func to(_ id: String) -> QuestionKind { QuestionKind.named(id) ?? type }
        switch type.id {
        case "spendTotal", "spendByCategory", "topStores", "spendOn":
            // A budget is asked about: the budget's types.
            if k.has(q, "budget") {
                if things.contains(where: { if case .category = $0 { return true } else { return false } }) { return to("budgetCategory") }
                if let m = k.monthsNamed(q).first, m < today.monthKey { return to("budgetPastMonth") }
                return to("budgetLeft")
            }
            // Bills or subscriptions named, asking what they cost: the recurring types.
            let streams = k.streamsNamed(q)
            if !things.isEmpty, k.periodNamed(q) == nil, k.has(q, "cost", "charg", "price", "pay for", "paying", "bill"),
               things.allSatisfy({ t in
                   if case .store(let n) = t { return streams.contains { MerchantMatch.key($0.merchant) == MerchantMatch.key(n) } }
                   return false
               }) {
                return to(streams.count >= 2 ? "recurringCompare" : "recurringOne")
            }
            if things.count >= 2 { return to("spendCompare") }
            if things.count == 1 {
                // "every month", "a month": the monthly average, not this month.
                if k.periodNamed(q) == nil, k.has(q, "every month", "a month", "per month", "monthly", "each month", "typical", "usually", "average")
                { return to("spendAverage") }
                return to("spendOn")
            }
        case "budgetLeft", "budgetProjection":
            if things.contains(where: { if case .category = $0 { return true } else { return false } }) { return to("budgetCategory") }
            if let m = k.monthsNamed(q).first, m < today.monthKey { return to("budgetPastMonth") }
        case "budgetCategory":
            // No category code can read ("did I stay inside my budget in October"): the whole budget.
            if !things.contains(where: { if case .category = $0 { return true } else { return false } }) {
                if let m = k.monthsNamed(q).first, m < today.monthKey { return to("budgetPastMonth") }
                return to("budgetLeft")
            }
        case "budgetOver":
            // "How far over budget was I in June": the month against its plan (or the category's, when one is named),
            // not the list of categories over.
            if let m = k.monthsNamed(q).first, m < today.monthKey, !k.has(q, "which", "what categor", "categories", "where") {
                if things.contains(where: { if case .category = $0 { return true } else { return false } }) { return to("budgetCategory") }
                return to("budgetPastMonth")
            }
        case "netWorth", "allBalances":
            // "owe", "debt", "cards", "retirement" and "investments" are part of what these two add up,
            // so only an account by name, or checking, savings or cash, moves them to one balance.
            let specific = accounts.filter { !["cards", "investments"].contains($0.kind) }
            if !specific.isEmpty, !(type.id == "netWorth" && k.has(q, "net worth", "networth")) { return to("balance") }
        case "balance":
            // No account the code can read: the question is about all of them ("which has the least").
            if accounts.isEmpty { return to("allBalances") }
            if k.has(q, "net worth", "networth") { return to("netWorth") }
            // An amount taken out: what the account would have left.
            if k.amount(q) != nil, k.has(q, "left", "leave", "after", "remain", "still have") { return to("payFrom") }
            if accounts.count >= 2, k.has(q, "than", "minus", "difference", " vs", "versus", "compare") { return to("balanceCompare") }
        case "investments":
            // One investment account by name ("my 401k"): its balance.
            // What's held in it ("what's inside my IRA") stays here: the holdings.
            if accounts.contains(where: { $0.kind == "investment" }),
               !k.has(q, "inside", "holding", "made of", "invested in", "stock", "fund", "etf", "bond") { return to("balance") }
        case "upcoming", "cardPayment":
            // "Will checking cover my card payments": checking after paying them.
            if accounts.contains(where: { ["checking", "savings", "cash", "account"].contains($0.kind) }),
               k.has(q, "cover", "enough", "left", "after", "leave") { return to("payFrom") }
        case "recurringCompare":
            // One bill named: that bill. None: all of them.
            let n = k.streamsNamed(q).count
            if n == 1 { return to("recurringOne") }
            if n == 0 { return to("billsTotal") }
        case "subscriptions":
            // Bills asked about, not subscriptions: the bills and subscriptions together.
            if k.has(q, "bill"), !k.has(q, "subscri") { return to("billsTotal") }
            if k.streamsNamed(q).count == 1 { return to("recurringOne") }
        case "afford":
            // A purchase from a named account: what that account would have left.
            if accounts.contains(where: { ["checking", "savings", "cash", "account"].contains($0.kind) }) { return to("payFrom") }
        case "netWorthChange", "netWorthHigh":
            if accounts.contains(where: { $0.kind == "investments" || $0.kind == "investment" }) { return to("investments") }
        default: break
        }
        return type
    }

    /// What to say when a question can't be answered: the sentence, with a few questions that can be.
    func decline(_ type: QuestionKind?) -> String {
        let parts = declineParts(type)
        return Self.declineText(lead: TypedAsk.generalDecline, suggested: parts)
    }

    /// The questions a decline offers, in the order it lists them.
    func declineParts(_ type: QuestionKind?) -> [QuestionKind] {
        let plain = QuestionKind.all.filter { !$0.suggestion.contains(where: \.isNumber) }
        var picks: [QuestionKind] = []
        if let type {
            picks = [type] + plain.filter { $0.topic == type.topic && $0.id != type.id }
        } else {
            picks = ["spendOn", "budgetLeft", "subscriptions"].compactMap(QuestionKind.named)
        }
        return Array(picks.filter { !$0.suggestion.contains(where: \.isNumber) }.prefix(3))
    }

    /// A decline as one text: the lead sentence(s), then the questions that can be asked.
    public static func declineText(lead: String, suggested: [QuestionKind]) -> String {
        lead + " You can ask things like " + suggested.map { "“\($0.suggestion)”" }.joined(separator: ", ") + "."
    }

    /// The first day the person's data has.
    var dataStart: DayKey? { ins.ledger.transactions.map(\.day).min() }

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
            (["cards?\\b", "credit", "owe", "debt"], AccountPick(label: "Owed on your cards", cents: p.cents(.cards), kind: "cards"), "card"),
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
        // "Since last December", "since June": the span back to that month.
        if h(" since "), let m = k.monthsNamed(q).first, m < today.monthKey {
            let n = (today.year - m.year) * 12 + (today.month - m.month)
            return n <= 1 ? .oneMonth : n <= 3 ? .threeMonths : n <= 6 ? .sixMonths : n <= 12 ? .oneYear : .all
        }
        if h("week", " wk ") { return .oneWeek }
        if h("6 month", "six month", "half a year", "half year") { return .sixMonths }
        if h("3 month", "three month", "quarter") { return .threeMonths }
        if h("year", "12 month", "ytd", " yr ") { return .oneYear }
        if h("all time", "ever", "since i started", " overall") { return .all }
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

    /// Days ahead, today first: `ins.upcoming(days: n)` runs from today through `today + n - 1`.
    func window(_ q: String) -> Int? {
        let l = " " + k.lower(q) + " "
        let has = { (w: String...) in w.contains { l.contains($0) } }
        if has("tomorrow", "tmrw", "tmr ") { return 1 }
        // A named day: "before christmas" runs through the day before it, "by friday" or "until the 15th" through it.
        if let re = try? NSRegularExpression(pattern: #"\b(before|by|until|till|til|thru|through|up to|ahead of|prior to)\s+("#
                                             + NamedDays.pattern + #")(?=[\s.?!,]|$)"#),
           let m = re.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)),
           let w = Range(m.range(at: 1), in: l), let d = Range(m.range(at: 2), in: l),
           let day = NamedDays.day(String(l[d]), today: today, ahead: true) {
            // The end of a month or year is said as a day the window takes in, whatever the word before it.
            let through = !["before", "ahead of", "prior to"].contains(String(l[w])) || l[d].contains("end of")
            let n = day.days(since: today) + (through ? 1 : 0)
            if n >= 1 { return n }
        }
        if has("before payday", "before my paycheck", "before i get paid"), let pay = k.nextPaycheck { return max(1, pay.day.days(since: today)) }
        // A month ahead ("in January", "next month"): through its last day; this month is the rest of it.
        if let m = k.monthAhead(q) { return m == today.monthKey ? restOfMonth() : m.lastDay.days(since: today) + 1 }
        if has("2 weeks", "two weeks", "14 days", "fortnight") { return 14 }
        if has("3 weeks", "three weeks", "21 days") { return 21 }
        if has("week", "7 days", "seven days") { return 7 }
        if has("60 days", "2 months", "two months") { return 60 }
        // Through the last day: `upcoming(days:)` counts today as the first of the days.
        if has("end of the year", "end of year", "rest of the year", "new year", "year end", "year-end") { return DayKey(today.year, 12, 31).days(since: today) + 1 }
        if has("end of the month", "end of month", "rest of the month", "this month") { return restOfMonth() }
        if has("30 days", "month") { return 30 }
        return nil
    }

    /// Months to average over, when the question names them ("last 3 months", "the past year", "this year").
    func namedAverageMonths(_ q: String) -> Int? {
        // A range of months that ends last month or this one ("Feb–Nov", "Aug through Dec"): its full months.
        if let ms = k.monthRangeNamed(q) {
            let full = ms.filter { $0 < today.monthKey }
            if let last = full.last, last == today.monthKey.previous { return full.count }
        }
        // "Since August": the full months from it.
        if let m = k.sinceMonth(q), m < today.monthKey {
            let last = today.monthKey.previous
            return (last.year - m.year) * 12 + last.month - m.month + 1
        }
        if let n = k.monthsSpan(q) { return n }
        if k.has(q, "past year", "last year", "over a year", "over the year", "12 months", "twelve months", "past 12", "last 12") { return 12 }
        if k.has(q, "this year", "ytd") { return max(today.month - 1, 1) }
        return nil
    }

    /// Months to average over: the span the question names, else 6.
    func averageMonths(_ q: String) -> Int { namedAverageMonths(q) ?? 6 }
}
