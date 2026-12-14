import Foundation
import FoundationModels
@testable import MoneyCore

/// The narrow Ask: Apple picks one of `NarrowType.all` (or none), code reads the details (Apple fills one only when
/// code finds none, from the person's own lists), Apple confirms that what the app would show is what was asked, and
/// code writes the answer. Anything else: "I can't answer that yet", with suggestions.
struct Narrow {
    let skills: Skills
    let apple: AppleSlots
    var ins: Insights { skills.ins }
    var s: SpendingSummary { skills.s }
    var today: DayKey { skills.today }
    func money(_ c: Cents) -> String { skills.money(c) }

    struct Result {
        var type: String?
        var details: [String] = []
        var interpretation: String?
        var confirm: String?
        var shown: Bool
        var answer: SkillAnswer
        /// What would have been shown without the confirmation (nil when no type or details).
        var unconfirmed: SkillAnswer?
        var seconds: Double
    }

    /// The person's accounts as the question names them: a kind ("checking", "cards") or one by name.
    struct Acct {
        let label: String
        let cents: Cents
        let kind: String
    }

    struct Details {
        var period: (range: DayRange, words: String)?
        var things: [Skills.Thing] = []
        var loose: [CategoryID] = []
        var accounts: [Acct] = []
        var streams: [RecurringStream] = []
        var amount: Cents?
        var months: (MonthKey, MonthKey)?
        var span: NetWorthRange?
        var days: Int?
        var month: MonthKey?
        var appleFilled: [String] = []
    }

    // MARK: Apple

    static let typeInstructions = """
    Pick the kind of question the person is asking about their own money, from this list. Pick none if it isn't one \
    of them: if it asks for advice, an opinion, whether something is enough or good, a reason why, a prediction \
    beyond this month, something to be done for them, or a figure none of these gives.
    """ + "\n" + NarrowType.all.map { "\($0.id): \($0.about) For example: \($0.suggestion)" }.joined(separator: "\n")

    func pickType(_ q: String) async -> String? {
        do {
            let choice = DynamicGenerationSchema(type: String.self, guides: [.anyOf(NarrowType.all.map(\.id) + ["none"])])
            let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Kind", properties: [
                DynamicGenerationSchema.Property(name: "kind", description: "The kind of question, or none", schema: choice, isOptional: false),
            ]), dependencies: [])
            let session = LanguageModelSession(instructions: Self.typeInstructions)
            let r = try await session.respond(to: q, schema: schema, options: GenerationOptions(temperature: 0))
            return try r.content.value(String.self, forProperty: "kind")
        } catch { return nil }
    }

    /// Picked on the first set (Dec 13) from five wordings: lenient, and the model first says what was asked and what
    /// the app shows. It let through 86 of 116 right answers and 11 of 47 wrong ones.
    static let confirmInstructions = NarrowConfirm.lenient

    func confirm(_ q: String, _ interpretation: String) async -> String {
        let v = await NarrowConfirm.ask(NarrowConfirm.variants[2], question: q, shows: interpretation)
        guard v == "failed" else { return v }
        // Apple's safety filter sometimes stops the verdict ("may contain sensitive content" for a card debt or a
        // 401k): ask once more in plain text, under the filter Apple offers for working over text the person gave.
        return await NarrowConfirm.plain(question: q, shows: interpretation)
    }

    /// A status question that the judgment words alone would decline: "am I ok on my grocery budget" (the budget
    /// against what was spent), "enough left if I buy a $85 basket" (what the purchase would leave).
    func statusAsked(_ q: String, _ type: NarrowType) -> Bool {
        if skills.has(q, "should") { return false }
        if type.group == "budget", skills.has(q, "budget"),
           skills.has(q, "am i ok", "am i okay", "doing ok", "doing okay", "doing alright", "doing well", "doing good", "doing fine") { return true }
        if type.id == "afford", skills.amount(q) != nil,
           skills.lower(q).range(of: #"\b(enough|enuf)\s+(left|room)\b"#, options: .regularExpression) != nil { return true }
        return false
    }

    /// The first day the person's data has.
    var dataStart: DayKey? { ins.ledger.transactions.map(\.day).min() }

    // MARK: Asking

    /// `q` as typed (Apple reads it), `nq` with typos and slang read as words code knows (code reads it).
    func ask(_ q: String, normalized nq: String) async -> Result {
        let clock = ContinuousClock(), t0 = clock.now
        func seconds() -> Double { (clock.now - t0).seconds }
        guard let id = await pickType(q), let picked = NarrowType.named(id) else {
            return Result(type: nil, shown: false, answer: decline(nil), seconds: seconds())
        }
        let type = fitted(picked, nq)
        // Something the app can't know (why, how much it's used, a judgment): say so instead of showing figures.
        if let cant = skills.unknowable(nq, skill: Self.skill[type.group] ?? type.group), !statusAsked(nq, type) {
            var r = Result(type: type.id, details: ["unknowable"], shown: false, answer: decline(type), seconds: seconds())
            r.answer.text = cant + " " + r.answer.text.replacingOccurrences(of: "I can't answer that yet. ", with: "")
            return r
        }
        // Types that only look ahead, asked about the past ("when did I last pay my card"): not something they show.
        if ["upcoming", "cardPayment", "nextPaycheck"].contains(type.id),
           skills.has(nq, "did i", "did my", "have i paid", "i paid", "last paid", "last pay", "last time") {
            return Result(type: type.id, details: ["past"], shown: false, answer: decline(type), seconds: seconds())
        }
        var d = await details(nq, for: type)
        // A period before the data starts: say so instead of showing nothing spent.
        if let p = d.period, let first = dataStart, p.range.end < first {
            var r = Result(type: type.id, details: describe(d) + ["beforeData"], shown: false, answer: decline(type), seconds: seconds())
            r.answer.text = "Your data starts \(skills.day(first)), \(first.year), so I have nothing \(p.words). "
                + r.answer.text.replacingOccurrences(of: "I can't answer that yet. ", with: "")
            return r
        }
        let missing = type.slots.filter { !type.optional.contains($0) && !has(d, $0) }
        guard missing.isEmpty, let (interpretation, answer) = await answer(type, d, nq) else {
            d.appleFilled += missing.map { "missing:\($0.rawValue)" }
            return Result(type: type.id, details: describe(d), shown: false, answer: decline(type), seconds: seconds())
        }
        let verdict = await confirm(q, interpretation)
        let shown = verdict == "yes"
        return Result(type: type.id, details: describe(d), interpretation: interpretation, confirm: verdict, shown: shown,
                      answer: shown ? answer : decline(type), unconfirmed: answer, seconds: seconds())
    }

    static let skill = ["spending": "spending", "income": "irregularIncome", "accounts": "accounts", "netWorth": "netWorth",
                        "budget": "budget", "bills": "bills", "planning": "afford"]

    /// The type the question's details fit, when Apple picked a near one: a store or category named under "where do I
    /// spend the most", a past month or a category under this month's budget, an account under net worth.
    func fitted(_ type: NarrowType, _ q: String) -> NarrowType {
        // A move can lead to another ("my 401k" under investments is a balance; two balances with "than" a comparison).
        var t = type
        for _ in 0..<3 {
            let next = fittedOnce(t, q)
            if next.id == t.id { break }
            t = next
        }
        return t
    }

    func fittedOnce(_ type: NarrowType, _ q: String) -> NarrowType {
        let things = skills.thingsNamed(q).things
        let accounts = accountsIn(q)
        func to(_ id: String) -> NarrowType { NarrowType.named(id) ?? type }
        switch type.id {
        case "spendTotal", "spendByCategory", "topStores", "spendOn":
            // A budget is asked about: the budget's types.
            if skills.has(q, "budget") {
                if things.contains(where: { if case .category = $0 { return true } else { return false } }) { return to("budgetCategory") }
                if let m = skills.monthsNamed(q).first, m < today.monthKey { return to("budgetPastMonth") }
                return to("budgetLeft")
            }
            // Bills or subscriptions named, asking what they cost: the recurring types.
            let streams = skills.streamsNamed(q)
            if !things.isEmpty, skills.periodNamed(q) == nil, skills.has(q, "cost", "charg", "price", "pay for", "paying", "bill"),
               things.allSatisfy({ t in
                   if case .store(let n) = t { return streams.contains { MerchantMatch.key($0.merchant) == MerchantMatch.key(n) } }
                   return false
               }) {
                return to(streams.count >= 2 ? "recurringCompare" : "recurringOne")
            }
            if things.count >= 2 { return to("spendCompare") }
            if things.count == 1 {
                // "every month", "a month": the monthly average, not this month.
                if skills.periodNamed(q) == nil, skills.has(q, "every month", "a month", "per month", "monthly", "each month", "typical", "usually", "average")
                { return to("spendAverage") }
                return to("spendOn")
            }
        case "budgetLeft", "budgetProjection":
            if things.contains(where: { if case .category = $0 { return true } else { return false } }) { return to("budgetCategory") }
            if let m = skills.monthsNamed(q).first, m < today.monthKey { return to("budgetPastMonth") }
        case "budgetCategory":
            // No category code can read ("did I stay inside my budget in October"): the whole budget.
            if !things.contains(where: { if case .category = $0 { return true } else { return false } }) {
                if let m = skills.monthsNamed(q).first, m < today.monthKey { return to("budgetPastMonth") }
                return to("budgetLeft")
            }
        case "budgetOver":
            // "How far over budget was I in June": the month against its plan (or the category's, when one is named),
            // not the list of categories over.
            if let m = skills.monthsNamed(q).first, m < today.monthKey, !skills.has(q, "which", "what categor", "categories", "where") {
                if things.contains(where: { if case .category = $0 { return true } else { return false } }) { return to("budgetCategory") }
                return to("budgetPastMonth")
            }
        case "netWorth", "allBalances":
            if !accounts.isEmpty, !(type.id == "netWorth" && skills.has(q, "net worth", "networth")) { return to("balance") }
        case "balance":
            // No account the code can read: the question is about all of them ("which has the least").
            if accounts.isEmpty { return to("allBalances") }
            if skills.has(q, "net worth", "networth") { return to("netWorth") }
            // An amount taken out: what the account would have left.
            if skills.amount(q) != nil, skills.has(q, "left", "leave", "after", "remain", "still have") { return to("payFrom") }
            if accounts.count >= 2, skills.has(q, "than", "minus", "difference", " vs", "versus", "compare") { return to("balanceCompare") }
        case "investments":
            // One investment account by name ("my 401k"): its balance.
            // What's held in it ("what's inside my IRA") stays here: the holdings.
            if accounts.contains(where: { $0.kind == "investment" }),
               !skills.has(q, "inside", "holding", "made of", "invested in", "stock", "fund", "etf", "bond") { return to("balance") }
        case "upcoming", "cardPayment":
            // "Will checking cover my card payments": checking after paying them.
            if accounts.contains(where: { ["checking", "savings", "cash", "account"].contains($0.kind) }),
               skills.has(q, "cover", "enough", "left", "after", "leave") { return to("payFrom") }
        case "recurringCompare":
            // One bill named: that bill. None: all of them.
            let n = skills.streamsNamed(q).count
            if n == 1 { return to("recurringOne") }
            if n == 0 { return to("billsTotal") }
        case "subscriptions":
            // Bills asked about, not subscriptions: the bills and subscriptions together.
            if skills.has(q, "bill"), !skills.has(q, "subscri") { return to("billsTotal") }
            if skills.streamsNamed(q).count == 1 { return to("recurringOne") }
        case "afford":
            // A purchase from a named account: what that account would have left.
            if accounts.contains(where: { ["checking", "savings", "cash", "account"].contains($0.kind) }) { return to("payFrom") }
        case "netWorthChange", "netWorthHigh":
            if accounts.contains(where: { $0.kind == "investments" || $0.kind == "investment" }) { return to("investments") }
        default: break
        }
        return type
    }

    func decline(_ type: NarrowType?) -> SkillAnswer {
        let plain = NarrowType.all.filter { !$0.suggestion.contains(where: \.isNumber) }
        var picks: [NarrowType] = []
        if let type {
            picks = [type] + plain.filter { $0.group == type.group && $0.id != type.id }
        } else {
            picks = ["spendOn", "budgetLeft", "subscriptions"].compactMap(NarrowType.named)
        }
        let list = picks.filter { !$0.suggestion.contains(where: \.isNumber) }.prefix(3).map { "“\($0.suggestion)”" }
        return SkillAnswer(text: "I can't answer that yet. You can ask things like " + list.joined(separator: ", ") + ".")
    }

    // MARK: Details

    func has(_ d: Details, _ slot: NarrowType.Slot) -> Bool {
        switch slot {
        case .period: return d.period != nil
        case .thing: return !d.things.isEmpty
        case .things2: return d.things.count >= 2
        case .account: return !d.accounts.isEmpty
        case .accounts2: return d.accounts.count >= 2
        case .stream: return !d.streams.isEmpty
        case .streams2: return d.streams.count >= 2
        case .amount: return d.amount != nil
        case .monthPair: return d.months != nil
        case .span: return d.span != nil
        case .window: return d.days != nil
        case .month: return d.month != nil
        }
    }

    func describe(_ d: Details) -> [String] {
        var out: [String] = []
        if let p = d.period { out.append("period=\(p.words)") }
        if !d.things.isEmpty { out.append("things=" + d.things.map(skills.name).joined(separator: "+")) }
        if !d.accounts.isEmpty { out.append("accounts=" + d.accounts.map(\.label).joined(separator: "+")) }
        if !d.streams.isEmpty { out.append("streams=" + d.streams.map(\.merchant).joined(separator: "+")) }
        if let a = d.amount { out.append("amount=\(money(a))") }
        if let m = d.months { out.append("months=\(m.0)/\(m.1)") }
        if let x = d.span { out.append("span=\(x)") }
        if let x = d.days { out.append("days=\(x)") }
        if let x = d.month { out.append("month=\(x)") }
        return out + d.appleFilled
    }

    /// Accounts the question names, in order: kinds ("checking", "savings", "cash", "cards", "investments") and
    /// accounts by name.
    func accountsIn(_ q: String) -> [Acct] {
        let l = skills.lower(q)
        func at(_ words: [String]) -> Int? {
            words.compactMap { w in l.range(of: #"\b"# + w, options: .regularExpression).map { l.distance(from: l.startIndex, to: $0.lowerBound) } }.min()
        }
        var found: [(Int, Acct)] = []
        let named = skills.accountsNamed(q)
        for a in named {
            let words = MerchantMatch.key(a.name).split(separator: " ").map(String.init).filter { $0.count >= 3 }
            let kind = a.kind == .credit ? "card" : a.kind == .investment ? "investment" : "account"
            found.append((at(words) ?? 0, Acct(label: a.name, cents: a.currentCents ?? 0, kind: kind)))
        }
        let p = skills.parts
        let kinds: [([String], Acct, String)] = [
            (["checking", "chequing", "checkng", "chekcing"], Acct(label: "Checking", cents: skills.checking, kind: "checking"), "account"),
            (["saving"], Acct(label: "Savings", cents: skills.savings, kind: "savings"), "account"),
            (["cash"], Acct(label: "Checking and savings", cents: skills.cashAndSavings, kind: "cash"), "account"),
            (["cards?\\b", "credit", "owe", "debt"], Acct(label: "Owed on your cards", cents: p.debtsCents, kind: "cards"), "card"),
            (["invest", "retirement", "portfolio", "brokerage"], Acct(label: "Investments", cents: p.cents(.investments), kind: "investments"), "investment"),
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
        let h = { (w: String...) in w.contains { skills.lower(q).contains($0) } }
        if h("week", " wk ") { return .oneWeek }
        if h("6 month", "six month", "half a year", "half year") { return .sixMonths }
        if h("3 month", "three month", "quarter") { return .threeMonths }
        if h("year", "12 month", "ytd", " yr ") { return .oneYear }
        if h("all time", "ever", "since i started") { return .all }
        if h("month", " mnth", " mo ") { return .oneMonth }
        return nil
    }

    func window(_ q: String) -> Int? {
        let l = " " + skills.lower(q) + " "
        let has = { (w: String...) in w.contains { l.contains($0) } }
        if has("tomorrow", "tmrw", "tmr ") { return 1 }
        if has("before payday", "before my paycheck", "before i get paid"), let pay = skills.nextPaycheck { return max(1, pay.day.days(since: today)) }
        if has("2 weeks", "two weeks", "14 days", "fortnight") { return 14 }
        if has("3 weeks", "three weeks", "21 days") { return 21 }
        if has("week", "7 days", "seven days") { return 7 }
        if has("60 days", "2 months", "two months") { return 60 }
        if has("end of the year", "end of year", "rest of the year", "new year", "year end", "year-end") { return DayKey(today.year, 12, 31).days(since: today) }
        if has("end of the month", "end of month", "rest of the month", "this month") { return today.monthKey.lastDay.days(since: today) }
        if has("30 days", "month") { return 30 }
        return nil
    }

    func details(_ q: String, for type: NarrowType) async -> Details {
        var d = Details()
        let need = Set(type.slots)
        if need.contains(.period) { d.period = skills.periodNamed(q) }
        if need.contains(.thing) || need.contains(.things2) {
            let n = skills.thingsNamed(q)
            d.things = n.things
            d.loose = n.loose
            if d.things.isEmpty, need.contains(.thing), !type.optional.contains(.thing) {
                let cats = ins.ledger.categories.filter { $0.kind == .spending }
                let stores = s.merchantCandidates(in: nil).map(\.name)
                if let pick = await apple.pick(q, about: "Which spending category or store the question is about, or none if it names none.",
                                               from: cats.map(\.name) + stores + ["none"]), pick != "none" {
                    d.appleFilled.append("thing=\(pick)")
                    if let c = cats.first(where: { $0.name == pick }) { d.things = [.category(c.id)] } else { d.things = [.store(pick)] }
                    d.loose.append(contentsOf: d.things.compactMap { if case .category(let id) = $0 { return id } else { return nil } })
                }
            }
            if type.id == "budgetCategory" { d.things = d.things.filter { if case .category = $0 { return true } else { return false } } }
        }
        if need.contains(.account) || need.contains(.accounts2) {
            d.accounts = accountsIn(q)
            if d.accounts.isEmpty, need.contains(.account) {
                let options = skills.visibleAccounts.map(\.name) + ["Checking and savings", "All cards", "All investments", "none"]
                if let pick = await apple.pick(q, about: "Which of the person's accounts the question is about, or none.", from: options), pick != "none" {
                    d.appleFilled.append("account=\(pick)")
                    let p = skills.parts
                    switch pick {
                    case "Checking and savings": d.accounts = [Acct(label: pick, cents: skills.cashAndSavings, kind: "cash")]
                    case "All cards": d.accounts = [Acct(label: "Owed on your cards", cents: p.debtsCents, kind: "cards")]
                    case "All investments": d.accounts = [Acct(label: "Investments", cents: p.cents(.investments), kind: "investments")]
                    default:
                        if let a = skills.visibleAccounts.first(where: { $0.name == pick }) {
                            d.accounts = [Acct(label: a.name, cents: a.currentCents ?? 0, kind: a.kind == .credit ? "card" : a.kind == .investment ? "investment" : "account")]
                        }
                    }
                }
            }
        }
        if need.contains(.stream) || need.contains(.streams2) || type.id == "payFrom" {
            d.streams = skills.streamsNamed(q)
            if d.streams.isEmpty, need.contains(.stream) {
                let names = skills.activeOut.map(\.merchant)
                if let pick = await apple.pick(q, about: "Which of the person's recurring bills or subscriptions the question is about, or none.",
                                               from: names + ["none"]), pick != "none" {
                    d.appleFilled.append("stream=\(pick)")
                    d.streams = skills.activeOut.filter { $0.merchant == pick }
                }
            }
        }
        if need.contains(.amount) || type.id == "payFrom" { d.amount = skills.amount(q) }
        if need.contains(.monthPair) {
            let m = skills.monthsNamed(q)
            if m.count >= 2 { d.months = (m[0], m[1]) } else if let one = m.first { d.months = (one, one.previous) }
        }
        if need.contains(.span) { d.span = netWorthSpan(q) }
        if need.contains(.window) { d.days = window(q) }
        if need.contains(.month) { d.month = skills.monthsNamed(q).first }
        return d
    }
}
