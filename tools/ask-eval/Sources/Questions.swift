import Foundation
@testable import MoneyCore

/// One question of the set (tools/ask-eval/Fixtures/questions.json).
struct Question: Codable, Sendable {
    var id: String
    var question: String
    /// The skill a router should pick: one of `Skill.all`.
    var skill: String
    /// Other skills that are also a fair pick for an ambiguous question.
    var skillAlso: [String]? = nil
    /// plain, rephrase, slang, typo, vague, offtopic, smalltalk, cantTell, compare, whatIf.
    var style: String
    /// Apple Intelligence's tools (`AskModel.startSession`): every one of these must be called.
    var tools: [String]
    /// At least one of these must be called (for questions with several fair ways in).
    var toolsAnyOf: [String]? = nil
    /// Tools that are fine to call as well (they don't make the call wrong).
    var alsoOK: [String]? = nil
    /// The Ollama path's tools (the chat's Ollama tools), when they differ from Apple's.
    var ollamaTools: [String]? = nil
    var ollamaToolsAnyOf: [String]? = nil
    var ollamaAlsoOK: [String]? = nil
    /// Expected figures, as keys `Expected.resolve` works out from the synthetic data (all must be in the answer).
    var figures: [String]? = nil
    /// At least one of these must be in the answer.
    var figuresAnyOf: [String]? = nil
    /// Overrides for the Ollama path (it has tools Apple's path doesn't, such as subscriptions and calculate).
    var ollamaFigures: [String]? = nil
    var ollamaFiguresAnyOf: [String]? = nil
    /// Figures that would mean the question was misread (the 30-day bill total given as the subscriptions' cost).
    var wrongFigures: [String]? = nil
    /// Words that would mean the same ("didn't spend anything" on subscriptions, which aren't one category).
    var wrongPhrases: [String]? = nil
    /// exact: figures from the data; guess: the answer must say it's a guess (which places count); estimate: a
    /// projection the answer must label as one; cantTell: the app can't know this yet, so the right answer says so;
    /// none: small talk or off-topic.
    var honest: String
    /// For the Ollama path, when it differs (it has an investments tool, so allocation is answerable there).
    var ollamaHonest: String? = nil
    /// In the first-pass subset that's run through the models.
    var subset: Bool
    /// What a right answer says, in words.
    var note: String? = nil
    /// Filled in by `ask-eval expect`: each key's figure on the fixed day, so the file says what it expects.
    var expected: [String: String]? = nil
    /// The question type (`QuestionKind.id`) whose answer gives what's asked, or "none"; written with the question, so a
    /// type picker can be scored on its own. Sets before guided3 don't have it.
    var kind: String? = nil
    /// Other types whose answer would also give what's asked.
    var kindAlso: [String]? = nil
    /// Model-labelled sets (dev5, blind5): how many labelers the final label matches, whether the two adjudicators
    /// agreed on it (false: kept, but results are also given without it), and which writer wrote the question.
    var labelSupport: Int? = nil
    var labelSettled: Bool? = nil
    var writer: String? = nil

    func requiredTools(ollama: Bool) -> [String] { ollama ? (ollamaTools ?? tools) : tools }
    func anyOfTools(ollama: Bool) -> [String] { ollama ? (ollamaToolsAnyOf ?? toolsAnyOf ?? []) : (toolsAnyOf ?? []) }
    func allowedTools(ollama: Bool) -> Set<String> {
        Set(requiredTools(ollama: ollama) + anyOfTools(ollama: ollama)
            + (ollama ? (ollamaAlsoOK ?? alsoOK ?? []) + ["calculate"] : (alsoOK ?? [])))
    }
    /// The tools a perfect router would hand the model (run B): the required ones, else the fair ways in.
    func oracleTools(ollama: Bool) -> [String] {
        let required = requiredTools(ollama: ollama)
        return required.isEmpty ? anyOfTools(ollama: ollama) : required
    }
    func allFigures(ollama: Bool) -> [String] { ollama ? (ollamaFigures ?? figures ?? []) : (figures ?? []) }
    func anyFigures(ollama: Bool) -> [String] { ollama ? (ollamaFiguresAnyOf ?? figuresAnyOf ?? []) : (figuresAnyOf ?? []) }
    func honesty(ollama: Bool) -> String { ollama ? (ollamaHonest ?? honest) : honest }
    var allKeys: [String] {
        (figures ?? []) + (figuresAnyOf ?? []) + (ollamaFigures ?? []) + (ollamaFiguresAnyOf ?? []) + (wrongFigures ?? [])
    }
}

enum Skill {
    /// The research report's ranked first skills, then today's Ask topics, then everything else.
    static let ranked = ["afford", "subscriptions", "cardPayoff", "emergencyFund", "monthDiff", "paycheckSplit",
                         "irregularIncome", "investments"]
    static let topics = ["spending", "budget", "bills", "netWorth", "accounts", "transactions"]
    static let all = ranked + topics + ["other"]
}

enum QuestionFile {
    /// `--questions FILE` reads (and `expect` writes) another set, such as a held-out one.
    nonisolated(unsafe) static var override: URL?

    static var url: URL {
        override ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/questions.json")
    }

    static func load() throws -> [Question] {
        try JSONDecoder().decode([Question].self, from: Data(contentsOf: url))
    }

    static func save(_ qs: [Question]) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try e.encode(qs).write(to: url)
    }
}

/// Works out an expected figure from the synthetic data with MoneyCore's calculators: the same functions the tools
/// call, so a right answer is one that conveys them, exactly.
///
/// Keys (more in `resolve`): `total:P`, `cat:<category id>:P`, `store:<merchant name>:P`, `income:P`, `net:P` (P is this_month,
/// last_month, last_30, this_year or yyyy-mm); `budget.free|spent|plan|projected:M` and
/// `budget.cat.spent|target:<category>:M` (M is this_month, last_month or yyyy-mm); `nw.now`, `nw.delta:<1W..all>`;
/// `bal.checking|savings|investments|owed|cash|cashAndSavings`; `subs.monthly`, `bills.monthly`, `recurring.monthly`,
/// `subs.yearly`; `sub:<merchant>` (its usual amount); `upcoming:<days>` (payments due); `invest.total`, `invest.top`,
/// `invest.change30`; `cashflow.avgLeft:<months>`, `cashflow.in:<months>`, `cashflow.spent:<months>`,
/// `cashflow.avgSpent:<months>` (average over the last N full months); `avgCat:<category>:N`, `avgStore:<store>:N` (the
/// same for one category or store); `nw.low:<1M|6M|1Y>` beside `nw.start` and `nw.high`; `x12:<key>`
/// `diff:<key>|<key>` and `sum:<key>+<key>` for the arithmetic Ollama's calculate does; `amt:<dollars>`, an amount the
/// question names ("if I spend $85": `diff:budget.free:this_month|amt:85`); `storeCat:<merchant>:<category id>:P`, a
/// place's spending in one category (the top places for groceries); `avgIncomeType:<income category id>:<months>`, one
/// kind of income averaged over the last N full months (interest apart from pay).
struct Expected {
    let ins: Insights
    var today: DayKey { ins.today }

    enum Failure: Error, CustomStringConvertible {
        case unknown(String)
        var description: String { switch self { case .unknown(let k): "unknown figure key \(k)" } }
    }

    /// Periods as the question parser reads them (`QueryPeriod`), so they match what the tools are given.
    func period(_ p: String) throws -> DayRange {
        let q: QueryPeriod
        switch p {
        case "this_month": q = .thisMonth
        case "last_month": q = .lastMonth
        case "this_year": q = .thisYear
        case "this_week": q = .thisWeek
        case "all": return DayRange(DayKey(2000, 1, 1), today)
        default:
            if p.hasPrefix("last_"), let n = Int(p.dropFirst(5)) { q = .lastDays(n) }
            else if let k = MonthKey(string: p) { q = .month(k) }
            else { throw Failure.unknown(p) }
        }
        guard let r = q.range(today: today) else { throw Failure.unknown(p) }
        return r
    }

    func month(_ p: String) throws -> MonthKey {
        switch p {
        case "this_month": return today.monthKey
        case "last_month": return today.monthKey.previous
        default:
            guard let k = MonthKey(string: p) else { throw Failure.unknown(p) }
            return k
        }
    }

    func resolve(_ key: String) throws -> Cents {
        if key.hasPrefix("x12:") { return try resolve(String(key.dropFirst(4))) * 12 }
        if key.hasPrefix("diff:") {
            let ab = key.dropFirst(5).split(separator: "|", maxSplits: 1).map(String.init)
            return abs(try resolve(ab[0]) - resolve(ab[1]))
        }
        if key.hasPrefix("sum:") {
            return try key.dropFirst(4).split(separator: "+").reduce(Cents(0)) { $0 + (try resolve(String($1))) }
        }
        let parts = key.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let s = ins.summary
        switch parts[0] {
        case "total": return s.totalSpending(range: try period(parts[1]))
        case "cat":
            return s.spendingByCategory(range: try period(parts[2]))[CategoryID(rawValue: parts[1])] ?? 0
        case "store":
            let k = MerchantMatch.key(parts[1])
            return s.spending(on: .phrase(k), in: try period(parts[2]),
                              merchants: Set(s.merchantCandidates(in: nil).filter { MerchantMatch.key($0.name) == k }.map(\.key))).cents
        case "amt":
            guard let d = Decimal(string: parts[1]) else { throw Failure.unknown(key) }
            return NSDecimalNumber(decimal: d * 100).int64Value
        case "storeCat":
            // The place's purchases in the category alone, grouped as the top places answer groups them.
            let k = MerchantMatch.key(parts[1])
            let keys = Set(s.merchantCandidates(in: nil).filter { MerchantMatch.key($0.name) == k }.map(\.key))
            return s.spendingRows(on: .category(CategoryID(rawValue: parts[2])), in: try period(parts[3]))
                .filter { keys.contains(MerchantNormalizer.normalize($0.txn)) }.reduce(Cents(0)) { $0 + $1.txn.amountCents }
        case "avgIncomeType":
            guard let n = Int(parts[2]) else { throw Failure.unknown(key) }
            let months = (1...n).map { today.monthKey.adding(months: -$0) }
            return months.reduce(Cents(0)) { sum, m in
                sum + (s.income(range: DayRange(m.firstDay, m.lastDay)).first { $0.categoryID.rawValue == parts[1] }?.cents ?? 0)
            } / Cents(n)
        case "income": return s.cashFlow(range: try period(parts[1])).income
        case "incomeType":
            return s.income(range: try period(parts[2])).first { $0.categoryID.rawValue == parts[1] }?.cents ?? 0
        // Average monthly spending in one category or at one store over the last N full months, as avgIncome.
        case "avgCat", "avgStore":
            guard parts.count == 3, let n = Int(parts[2]) else { throw Failure.unknown(key) }
            let months = (1...n).map { today.monthKey.adding(months: -$0) }
            let k = MerchantMatch.key(parts[1])
            let merchants = Set(s.merchantCandidates(in: nil).filter { MerchantMatch.key($0.name) == k }.map(\.key))
            return months.reduce(Cents(0)) { sum, m in
                let r = DayRange(m.firstDay, m.lastDay)
                return sum + (parts[0] == "avgCat" ? (s.spendingByCategory(range: r)[CategoryID(rawValue: parts[1])] ?? 0)
                                                   : s.spending(on: .phrase(k), in: r, merchants: merchants).cents)
            } / Cents(n)
        case "avgIncome":
            guard let n = Int(parts[1]) else { throw Failure.unknown(key) }
            let months = (1...n).map { today.monthKey.adding(months: -$0) }
            return months.reduce(Cents(0)) { $0 + s.cashFlow(range: DayRange($1.firstDay, $1.lastDay)).income } / Cents(n)
        case "acct":
            guard let a = ins.ledger.accounts.first(where: { $0.name == parts[1] }) else { throw Failure.unknown(key) }
            return a.currentCents ?? 0
        case "upcoming.item":
            guard let days = Int(parts[2]),
                  let i = ins.upcoming(days: days).first(where: { $0.title.hasPrefix(parts[1]) }) else { throw Failure.unknown(key) }
            return i.cents
        case "paycheck.next":
            guard let i = ins.upcoming(days: 30).first(where: { $0.kind == .income }) else { throw Failure.unknown(key) }
            return i.cents
        case "find":
            // find:<min dollars>:P, the total of the purchases over that amount (payroll, refunds and transfers left out,
            // as the answer does).
            guard let lo = Int(parts[1]) else { throw Failure.unknown(key) }
            var q = TransactionQuery()
            q.minCents = Cents(lo * 100)
            q.period = .between(try period(parts[2]))
            return TransactionFilter(query: q).run(ins, today: ins.today).rows
                .filter { $0.flow == .spending && $0.txn.amountCents > 0 }
                .reduce(Cents(0)) { $0 + $1.txn.amountCents }
        case "net": return s.cashFlow(range: try period(parts[1])).net
        case "budget.free": return ins.budget(month: try month(parts[1])).summary.freeToSpendCents
        case "budget.spent": return ins.budget(month: try month(parts[1])).summary.spentCents
        case "budget.plan": return ins.budget(month: try month(parts[1])).summary.planTotalCents
        case "budget.projected": return ins.budget(month: try month(parts[1])).summary.projectedTotalCents
        case "budget.cat.spent", "budget.cat.target":
            let b = ins.budget(month: try month(parts[2]))
            guard let line = b.lines.first(where: { $0.category.rawValue == parts[1] }) else { throw Failure.unknown(key) }
            return parts[0] == "budget.cat.spent" ? line.spentCents : line.targetCents
        case "nw.now": return ins.netWorthCents
        case "nw.delta":
            let range: NetWorthRange = switch parts[1] {
            case "1W": .oneWeek
            case "1M": .oneMonth
            case "3M": .threeMonths
            case "6M": .sixMonths
            case "all": .all
            default: .oneYear
            }
            guard let c = NetWorthSeries.change(ins.netWorthDays, over: range, today: today) else { throw Failure.unknown(key) }
            return c.deltaCents
        case "nw.start", "nw.high", "nw.low":
            let range: NetWorthRange = parts[1] == "1M" ? .oneMonth : parts[1] == "6M" ? .sixMonths : .oneYear
            guard let c = NetWorthSeries.change(ins.netWorthDays, over: range, today: today) else { throw Failure.unknown(key) }
            return parts[0] == "nw.start" ? c.startCents : parts[0] == "nw.low" ? c.minCents : c.maxCents
        case "bal.checking": return NetWorthParts.build(ins).cents(.cash)
        case "bal.savings": return NetWorthParts.build(ins).cents(.savings)
        case "bal.investments": return NetWorthParts.build(ins).cents(.investments)
        // Cards only, as the card answers say it; loans are listed on their own.
        case "bal.owed": return NetWorthParts.build(ins).cents(.cards)
        case "bal.cash": return NetWorthParts.build(ins).cents(.otherAssets)
        // Checking and savings, without manual assets, as the answers add them.
        case "bal.cashAndSavings": let b = NetWorthParts.build(ins); return b.cents(.cash) + b.cents(.savings)
        case "subs.monthly", "bills.monthly", "recurring.monthly", "subs.yearly":
            let active = ins.bills.filter { $0.isActive && $0.direction == .outflow }
            let subs = active.filter(\.isSubscription).reduce(Cents(0)) { $0 + $1.cadence.monthlyCents($1.typicalCents) }
            let bills = active.filter { !$0.isSubscription }.reduce(Cents(0)) { $0 + $1.cadence.monthlyCents($1.typicalCents) }
            switch parts[0] {
            case "subs.monthly": return subs
            case "bills.monthly": return bills
            case "subs.yearly": return subs * 12
            default: return subs + bills
            }
        case "sub":
            guard let b = ins.bills.first(where: { $0.merchant == parts[1] }) else { throw Failure.unknown(key) }
            return b.typicalCents
        case "upcoming":
            guard let days = Int(parts[1]) else { throw Failure.unknown(key) }
            return ins.upcoming(days: days).filter { $0.kind != .income }.reduce(Cents(0)) { $0 + $1.cents }
        case "invest.total":
            let data = AskData(insights: ins)
            return data.investments().source?.figures.first ?? 0
        case "invest.top":
            let data = AskData(insights: ins)
            let figs = data.investments().source?.figures ?? []
            return figs.count > 2 ? figs[2] : 0
        case "invest.change30":
            let data = AskData(insights: ins)
            let figs = data.investments().source?.figures ?? []
            return figs.count > 1 ? figs[1] : 0
        // Average spending over the last N full months (this month left out, as avgIncome does): a partial month
        // would pull a runway estimate down.
        case "cashflow.avgSpent":
            guard let n = Int(parts[1]) else { throw Failure.unknown(key) }
            let months = (1...n).map { today.monthKey.adding(months: -$0) }
            return months.reduce(Cents(0)) { $0 + s.cashFlow(range: DayRange($1.firstDay, $1.lastDay)).spending } / Cents(n)
        case "cashflow.avgLeft", "cashflow.in", "cashflow.spent":
            guard let n = Int(parts[1]) else { throw Failure.unknown(key) }
            let m = today.monthKey
            let keys = (0..<n).reversed().map { m.adding(months: -$0) }
            let flows = keys.map { s.cashFlow(range: DayRange($0.firstDay, min($0.lastDay, today))) }
            let income = flows.reduce(Cents(0)) { $0 + $1.income }, spent = flows.reduce(Cents(0)) { $0 + $1.spending }
            switch parts[0] {
            case "cashflow.in": return income
            case "cashflow.spent": return spent
            default: return Cents((Double(income - spent) / Double(n)).rounded())
            }
        default: throw Failure.unknown(key)
        }
    }

    /// Fills in each question's `expected` and returns the set; throws on an unknown key.
    func fill(_ qs: [Question]) throws -> [Question] {
        try qs.map { q in
            var q = q
            var out: [String: String] = [:]
            for k in q.allKeys { out[k] = MoneyFormat.string(try resolve(k)) }
            q.expected = out.isEmpty ? nil : out
            return q
        }
    }
}
