import Foundation
import FoundationModels
import MoneyCore

/// One tool result: `detail` goes to the model, `chip` is shown under the answer, `sentence` powers the offline fallback.
struct AskResult: Sendable, Identifiable, Equatable {
    var id = UUID()
    var tool: String
    var chip: String
    var detail: String
    var sentence: String
    /// A chart to show under the answer (showChart only).
    var chart: AskChart? = nil
}

/// Thread-safe collector for the tool calls made while answering one question.
final class AskToolLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AskResult] = []
    private var currentQuestion = ""

    /// The question being answered, for tools that read the user's own words (showChart's period).
    var question: String {
        get { lock.lock(); defer { lock.unlock() }; return currentQuestion }
        set { lock.lock(); currentQuestion = newValue; lock.unlock() }
    }

    func record(_ r: AskResult) { lock.lock(); items.append(r); lock.unlock() }

    func drain() -> [AskResult] {
        lock.lock(); defer { lock.unlock() }
        let out = items
        items = []
        return out
    }
}

/// Snapshot of the numbers behind Ask. Every figure comes from MoneyCore (`SpendingSummary`, `Insights`,
/// `NetWorthSeries`); nothing here does its own arithmetic beyond summing rows the calculators classified.
struct AskData: Sendable {
    let insights: Insights
    var today: DayKey { insights.today }

    private func money(_ c: Cents, signed: Bool = false) -> String { MoneyFormat.string(c, signed: signed) }
    private func short(_ d: DayKey) -> String { "\(Self.monthNames[d.month - 1]) \(d.day)" }
    private static let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    private func range(_ from: String, _ to: String) -> DayRange? {
        guard let a = DayKey(iso: from.trimmingCharacters(in: .whitespaces)),
              let b = DayKey(iso: to.trimmingCharacters(in: .whitespaces)) else { return nil }
        return DayRange(a, b)
    }

    private func bad(_ tool: String, _ why: String) -> AskResult {
        AskResult(tool: tool, chip: "\(tool): \(why)", detail: "Error: \(why)", sentence: "I couldn't read that request (\(why)).")
    }

    var categoryNames: String {
        insights.ledger.categories.filter { $0.kind == .spending }.map { "\($0.id.rawValue) (\($0.name))" }.joined(separator: ", ")
    }

    /// Exact id or name, then a unique partial match.
    func resolveCategory(_ s: String) -> CategoryID? {
        let q = s.lowercased().trimmingCharacters(in: .whitespaces)
        let cats = insights.ledger.categories.filter { $0.kind == .spending }
        if let c = cats.first(where: { $0.id.rawValue.lowercased() == q || $0.name.lowercased() == q }) { return c.id }
        let partial = cats.filter { $0.name.lowercased().contains(q) || $0.id.rawValue.lowercased().contains(q) }
        return partial.count == 1 ? partial[0].id : nil
    }

    // MARK: Tools

    func spending(category: String?, merchant: String?, from: String, to: String) -> AskResult {
        guard let r = range(from, to) else { return bad("spending", "dates must be yyyy-mm-dd") }
        let cat = (category?.isEmpty == false) ? category : nil
        let mer = (merchant?.isEmpty == false) ? merchant : nil
        var catID: CategoryID?
        if let cat {
            guard let id = resolveCategory(cat) else { return bad("spending", "unknown category \(cat)") }
            catID = id
        }
        let rows = insights.summary.rows.filter { $0.flow == .spending && r.contains($0.txn.day) }
            .filter { catID == nil || $0.categoryID == catID }
            .filter { mer == nil || MerchantNormalizer.normalize($0.txn).contains(MerchantNormalizer.normalize(mer!)) }
        let total: Cents
        if mer == nil, let catID { total = insights.summary.spendingByCategory(range: r)[catID] ?? 0 }
        else if mer == nil { total = insights.summary.totalSpending(range: r) }
        else { total = rows.reduce(0) { $0 + $1.txn.amountCents } }
        let count = rows.count
        var breakdown = ""
        if catID == nil, mer == nil {
            let top = insights.summary.spendingByCategory(range: r).filter { $0.value > 0 }
                .sorted { $0.value > $1.value }.prefix(8)
                .map { "\(insights.category($0.key).name) \(money($0.value))" }
            if !top.isEmpty { breakdown = " By category: \(top.joined(separator: "; "))." }
        }
        let what = [catID.map { insights.category($0).name }, mer].compactMap { $0 }.joined(separator: " at ")
        let label = what.isEmpty ? "All spending" : what
        let span = "\(short(r.start))–\(short(r.end))"
        return AskResult(tool: "spending", chip: "\(label) \(span): \(money(total)) · \(count) txns",
                         detail: "\(label) from \(r.start.iso) to \(r.end.iso): total \(money(total)), \(count) transactions.\(breakdown)",
                         sentence: "You spent \(money(total))\(what.isEmpty ? "" : " on \(what)") from \(short(r.start)) to \(short(r.end)), across \(count) transaction\(count == 1 ? "" : "s").")
    }

    /// Finds individual transactions (spec 8.4 extension). Runs `TransactionSearch`; the model only picks filters.
    func findTransactions(query q: TransactionQuery) -> AskResult {
        let result = TransactionSearch.run(q, rows: insights.summary.rows, today: today) { insights.category($0).name }
        var parts: [String] = []
        if !q.text.isEmpty { parts.append("\u{201C}\(q.text)\u{201D}") }
        parts += q.categoryIDs.map { insights.category($0).name }
        if let p = q.period { parts.append(p.label(today: today).lowercased()) }
        if let lo = q.minCents { parts.append("from \(money(lo))") }
        if let hi = q.maxCents { parts.append("up to \(money(hi))") }
        let label = parts.isEmpty ? "All transactions" : parts.joined(separator: " · ")
        guard result.count > 0 else {
            return AskResult(tool: "findTransactions", chip: "\(label): none", detail: "No transactions match \(label).",
                             sentence: "I found no transactions matching \(label).")
        }
        let list = result.rows.prefix(5).map { "\(short($0.txn.day)) \($0.txn.displayMerchant) \(money($0.txn.amountCents))" }
        let totals = result.incomeCents > 0 && result.spendingCents == 0
            ? "income \(money(result.incomeCents))" : "net spending \(money(result.spendingCents))"
        return AskResult(tool: "findTransactions", chip: "\(label): \(result.count) txns · \(totals)",
                         detail: "\(result.count) transactions match \(label); \(totals). Newest: \(list.joined(separator: "; ")).",
                         sentence: "\(result.count) transaction\(result.count == 1 ? "" : "s") match, \(totals). Most recent:\n" + list.prefix(3).map { "- \($0)" }.joined(separator: "\n"))
    }

    func findTransactions(words: String, category: String?, minDollars: Double?, maxDollars: Double?,
                          from: String, to: String) -> AskResult {
        var q = TransactionQuery(text: words.trimmingCharacters(in: .whitespaces))
        if let category, !category.isEmpty {
            guard let id = resolveCategory(category) else { return bad("findTransactions", "unknown category \(category)") }
            q.categoryIDs = [id]
        }
        if !from.isEmpty || !to.isEmpty {
            guard let r = range(from.isEmpty ? "2000-01-01" : from, to.isEmpty ? today.iso : to) else {
                return bad("findTransactions", "dates must be yyyy-mm-dd")
            }
            q.period = .between(r)
        }
        if let m = minDollars, m >= 0 { q.minCents = Cents((m * 100).rounded()) }
        if let m = maxDollars, m >= 0 { q.maxCents = Cents((m * 100).rounded()) }
        return findTransactions(query: q)
    }

    func topMerchants(from: String, to: String, limit: Int) -> AskResult {
        guard let r = range(from, to) else { return bad("topMerchants", "dates must be yyyy-mm-dd") }
        let top = insights.summary.topMerchants(range: r, limit: min(max(limit, 1), 10))
        let span = "\(short(r.start))–\(short(r.end))"
        guard !top.isEmpty else {
            return AskResult(tool: "topMerchants", chip: "Top merchants \(span): none", detail: "No spending in that range.",
                             sentence: "There is no spending between \(short(r.start)) and \(short(r.end)).")
        }
        let list = top.map { "\($0.merchant) \(money($0.cents)) (\($0.count))" }.joined(separator: "; ")
        return AskResult(tool: "topMerchants", chip: "Top \(top.count) \(span): \(top[0].merchant) \(money(top[0].cents))",
                         detail: "Top merchants from \(r.start.iso) to \(r.end.iso): \(list).",
                         sentence: "Your biggest merchants from \(short(r.start)) to \(short(r.end)):\n" +
                             top.prefix(5).map { "- \($0.merchant) \(money($0.cents))" }.joined(separator: "\n"))
    }

    func budgetStatus(month: String) -> AskResult {
        guard let m = MonthKey(string: month.trimmingCharacters(in: .whitespaces)) else { return bad("budgetStatus", "month must be yyyy-mm") }
        let b = insights.budget(month: m)
        func status(_ s: BudgetStatus) -> String {
            switch s { case .onTrack: "on track"; case .close: "close to target"; case .overPace: "over pace" }
        }
        let lines = b.lines.filter { $0.targetCents > 0 || $0.spentCents > 0 }.map {
            "\(insights.category($0.category).name): target \(money($0.targetCents)), spent \(money($0.spentCents)), projected \(money($0.projectedCents)), \(status($0.status))"
        }
        let s = b.summary
        let head = "Plan \(money(s.planTotalCents)), spent \(money(s.spentCents)), projected \(money(s.projectedTotalCents)), \(status(s.status)), free to spend \(money(s.freeToSpendCents))."
        let over = b.lines.filter { $0.status == .overPace }.map { insights.category($0.category).name }
        var sentence = "For \(Fmt.month(m)) you have spent \(money(s.spentCents)) of a \(money(s.planTotalCents)) plan and are \(status(s.status))."
        if !over.isEmpty { sentence += " Over pace: \(over.joined(separator: ", "))." }
        return AskResult(tool: "budgetStatus", chip: "Budget \(m.string): \(money(s.spentCents)) of \(money(s.planTotalCents)) · \(status(s.status))",
                         detail: "Budget for \(m.string). \(head)\n" + lines.joined(separator: "\n"), sentence: sentence)
    }

    func netWorth(range name: String) -> AskResult {
        let key = name.lowercased().trimmingCharacters(in: .whitespaces)
        let (range, label): (NetWorthRange, String) = switch key {
        case "1w": (.oneWeek, "the past week")
        case "1m": (.oneMonth, "the past month")
        case "3m": (.threeMonths, "the past 3 months")
        case "6m": (.sixMonths, "the past 6 months")
        case "all": (.all, "all recorded history")
        default: (.oneYear, "the past year")
        }
        guard let c = NetWorthSeries.change(insights.netWorthDays, over: range, today: today) else {
            return bad("netWorth", "no net worth history yet")
        }
        let dir = c.deltaCents >= 0 ? "up" : "down"
        if c.cashOnly, let since = c.investmentsSince {
            return AskResult(tool: "netWorth", chip: "Net worth \(key.uppercased()): cash and debts \(money(c.deltaCents, signed: true)); investments from \(since.iso)",
                             detail: "Net worth over \(label) (\(c.startDay.iso) to \(c.endDay.iso)): investments have readings only from \(since.iso), so this is not a full net worth change. When answering, say investments are tracked only from \(since.iso) and that the change covers cash and debts only: \(money(c.deltaCents, signed: true)). Net worth today \(money(c.endCents)). Lowest \(money(c.minCents)), highest \(money(c.maxCents)).",
                             sentence: "Investments are tracked only from \(Fmt.short(since)), so comparing like for like, your cash and debts went \(dir) \(money(abs(c.deltaCents))) over \(label). Net worth today is \(money(c.endCents)).")
        }
        return AskResult(tool: "netWorth", chip: "Net worth \(key.uppercased()): \(money(c.startCents)) → \(money(c.endCents))",
                         detail: "Net worth over \(label) (\(c.startDay.iso) to \(c.endDay.iso)): start \(money(c.startCents)), end \(money(c.endCents)), change \(money(c.deltaCents, signed: true)), lowest \(money(c.minCents)), highest \(money(c.maxCents)).",
                         sentence: "Over \(label) your net worth went from \(money(c.startCents)) to \(money(c.endCents)), \(dir) \(money(abs(c.deltaCents))). The low was \(money(c.minCents)) and the high \(money(c.maxCents)).")
    }

    func recurring(upcomingDays: Int) -> AskResult {
        let days = min(max(upcomingDays, 1), 60)
        let items = insights.upcoming(days: days)
        let end = today.adding(days: days - 1)
        let span = "next \(days) day\(days == 1 ? "" : "s")"
        let out = items.filter { $0.kind != .income }
        guard !items.isEmpty else {
            return AskResult(tool: "recurring", chip: "Due \(span): nothing", detail: "Nothing is due or expected in the \(span).",
                             sentence: "Nothing is due in the \(span).")
        }
        func line(_ i: UpcomingItem) -> String {
            "\(short(i.day)) \(i.title) \(money(i.cents)) (\(i.kind == .income ? "expected income" : i.kind == .bill ? "bill" : "card payment"))"
        }
        let totalOut = out.reduce(Cents(0)) { $0 + $1.cents }
        let list = items.prefix(12).map(line).joined(separator: "; ")
        var sentence = "In the \(span) (through \(short(end))), \(out.count) payment\(out.count == 1 ? " is" : "s are") due, totaling \(money(totalOut))"
        sentence += out.isEmpty ? "." : ":\n" + out.prefix(5).map { "- \($0.title) \(money($0.cents)) on \(short($0.day))" }.joined(separator: "\n")
        return AskResult(tool: "recurring", chip: "Due \(span): \(out.count) · \(money(totalOut))",
                         detail: "Upcoming through \(end.iso): \(list). Payments total \(money(totalOut)).", sentence: sentence)
    }

    func accounts() -> AskResult {
        let b = insights.netWorthBreakdown()
        let accts = insights.ledger.accounts.filter { !$0.isHidden }.prefix(14).map {
            "\($0.name) (\($0.kind.rawValue)) \(money($0.currentCents ?? 0))"
        }
        let nw = insights.netWorthCents
        // A card payment or transfer that has left one account and not yet reached the other still counts.
        let transit = insights.inTransitCents
        let transitText = transit == 0 ? "" : transit > 0
            ? ", plus \(money(transit)) on its way between your accounts"
            : ", less \(money(-transit)) that has arrived in one account but not yet left the other"
        return AskResult(tool: "accounts", chip: "Net worth \(money(nw))",
                         detail: "Checking \(money(b.checking)), savings \(money(b.savings)), cash \(money(b.cash)), investments \(money(b.investments)), owed on cards and loans \(money(b.owed))\(transitText), net worth \(money(nw)). Accounts: \(accts.joined(separator: "; ")).",
                         sentence: "Your net worth is \(money(nw)): checking \(money(b.checking)), savings \(money(b.savings)), investments \(money(b.investments)), cash \(money(b.cash)), with \(money(b.owed)) owed on cards and loans\(transitText).")
    }

    // MARK: Date helpers for callers

    func iso(monthOffset: Int) -> (from: String, to: String) {
        let m = today.monthKey.adding(months: monthOffset)
        return (m.firstDay.iso, (monthOffset == 0 ? today : m.lastDay).iso)
    }
}

// MARK: - Tools

struct SpendingTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "spending"
    let description = "Total spending and transaction count for a date range, optionally for one category and/or one merchant."

    @Generable
    struct Arguments {
        @Guide(description: "Category id or name, for example dining. Omit for all spending.")
        var category: String?
        @Guide(description: "Merchant name to match, for example Starbucks. Omit for all merchants.")
        var merchant: String?
        @Guide(description: "First day, yyyy-mm-dd")
        var from: String
        @Guide(description: "Last day, yyyy-mm-dd")
        var to: String
    }

    func call(arguments a: Arguments) async throws -> String {
        let r = data.spending(category: a.category, merchant: a.merchant, from: a.from, to: a.to)
        log.record(r)
        return r.detail
    }
}

struct FindTransactionsTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "findTransactions"
    let description = "Finds individual transactions by merchant words, category, amount and dates. Returns the count, total and newest rows."

    @Generable
    struct Arguments {
        @Guide(description: "Merchant or note words, lowercase; empty for none")
        var words: String
        @Guide(description: "Category id or name; empty for any")
        var category: String
        @Guide(description: "Smallest amount in dollars, or null")
        var minDollars: Double?
        @Guide(description: "Largest amount in dollars, or null")
        var maxDollars: Double?
        @Guide(description: "First day, yyyy-mm-dd; empty for no limit")
        var from: String
        @Guide(description: "Last day, yyyy-mm-dd; empty for today")
        var to: String
    }

    func call(arguments a: Arguments) async throws -> String {
        let r = data.findTransactions(words: a.words, category: a.category, minDollars: a.minDollars,
                                      maxDollars: a.maxDollars, from: a.from, to: a.to)
        log.record(r)
        return r.detail
    }
}

struct TopMerchantsTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "topMerchants"
    let description = "Merchants with the most spending in a date range."

    @Generable
    struct Arguments {
        @Guide(description: "First day, yyyy-mm-dd")
        var from: String
        @Guide(description: "Last day, yyyy-mm-dd")
        var to: String
        @Guide(description: "How many merchants, 1 to 10", .range(1...10))
        var limit: Int
    }

    func call(arguments a: Arguments) async throws -> String {
        let r = data.topMerchants(from: a.from, to: a.to, limit: a.limit)
        log.record(r)
        return r.detail
    }
}

struct BudgetStatusTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "budgetStatus"
    let description = "Budget target, spent, projected and status for each category in a month, plus totals."

    @Generable
    struct Arguments {
        @Guide(description: "Month as yyyy-mm")
        var month: String
    }

    func call(arguments a: Arguments) async throws -> String {
        let r = data.budgetStatus(month: a.month)
        log.record(r)
        return r.detail
    }
}

struct NetWorthTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "netWorth"
    let description = "Net worth at the start and end of a range, the change, and the lowest and highest values."

    @Generable
    struct Arguments {
        @Guide(description: "Range", .anyOf(["1W", "1M", "3M", "6M", "1Y", "all"]))
        var range: String
    }

    func call(arguments a: Arguments) async throws -> String {
        let r = data.netWorth(range: a.range)
        log.record(r)
        return r.detail
    }
}

struct RecurringTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "recurring"
    let description = "Bills, card payments and expected paychecks coming up in the next N days."

    @Generable
    struct Arguments {
        @Guide(description: "Number of days ahead, 1 to 60", .range(1...60))
        var upcomingDays: Int
    }

    func call(arguments a: Arguments) async throws -> String {
        let r = data.recurring(upcomingDays: a.upcomingDays)
        log.record(r)
        return r.detail
    }
}

struct AccountsTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "accounts"
    let description = "Current balances by account type and total net worth."

    @Generable
    struct Arguments {}

    func call(arguments: Arguments) async throws -> String {
        let r = data.accounts()
        log.record(r)
        return r.detail
    }
}

// MARK: - Offline fallback

/// Deterministic answers from the same functions the tools call, used when the on-device model is unavailable.
enum AskFallback {
    static let help = "I can answer questions about spending, upcoming bills, your budget, net worth and balances. Try one of the questions above."

    static func answer(_ question: String, data: AskData) -> (text: String, results: [AskResult])? {
        let q = question.lowercased()
        func has(_ words: String...) -> Bool { words.contains { q.contains($0) } }
        let today = data.today

        if let r = chart(question, data: data) { return (r.sentence, [r]) }
        if has("net worth", "worth") {
            let range = has("week", "7 days", "seven days") ? "1W"
                : has("month") && !has("3 month", "6 month") ? "1M" : has("3 month", "quarter") ? "3M" : has("6 month") ? "6M"
                : has("all time", "ever") ? "all" : "1Y"
            let r = data.netWorth(range: range)
            return (r.sentence, [r])
        }
        if has("due", "upcoming", "coming up", "bill", "next week", "subscription") {
            let days = has("month") ? 30 : has("2 week", "two week") ? 14 : 7
            let r = data.recurring(upcomingDays: days)
            return (r.sentence, [r])
        }
        if has("budget", "on track", "pace") {
            let r = data.budgetStatus(month: today.monthKey.string)
            return (r.sentence, [r])
        }
        if has("show", "find", "list", "search", "transactions", "purchases from", "charges from") {
            let query = QueryParser.parse(question, today: today, categories: data.insights.ledger.categories)
            if !query.isEmpty {
                let r = data.findTransactions(query: query)
                return (r.sentence, [r])
            }
        }
        if has("top merchant", "biggest", "most at", "where do i spend", "where did") {
            let span = data.iso(monthOffset: has("last month") ? -1 : 0)
            let r = data.topMerchants(from: span.from, to: span.to, limit: 5)
            return (r.sentence, [r])
        }
        if has("balance", "account", "how much do i have") {
            let r = data.accounts()
            return (r.sentence, [r])
        }
        if has("spend", "spent", "cost", "paid", "pay on") {
            let span: (from: String, to: String)
            if has("last month") { span = data.iso(monthOffset: -1) }
            else if has("this year", "year") { span = (DayKey(today.year, 1, 1).iso, today.iso) }
            else if has("week") { span = (today.adding(days: -6).iso, today.iso) }
            else { span = data.iso(monthOffset: 0) }
            let cat = detectCategory(in: q, data: data)
            let r = data.spending(category: cat, merchant: nil, from: span.from, to: span.to)
            return (r.sentence, [r])
        }
        return nil
    }

    /// True when the question plainly asks for a chart or a breakdown.
    static func wantsChart(_ question: String) -> Bool {
        let q = question.lowercased()
        return ["chart", "graph", "plot", "visual", "trend", "over time", "by month", "per month", "each month",
                "by category", "by merchant", "breakdown", "break down"].contains { q.contains($0) }
    }

    /// The chart a plain reading of the question asks for, or nil when it doesn't ask for one.
    static func chart(_ question: String, data: AskData) -> AskResult? {
        guard wantsChart(question) else { return nil }
        let q = question.lowercased()
        func has(_ words: String...) -> Bool { words.contains { q.contains($0) } }
        let subject = has("net worth", "worth") ? "net worth" : has("invest", "portfolio", "brokerage") ? "investments"
            : has("income", "earn", "paycheck", "salary") ? "income" : "spending"
        let by = has("by category", "categories", "per category", "break down", "breakdown") ? "category"
            : has("merchant", "store", "where") ? "merchant" : has("week") ? "week"
            : has("daily", "each day", "per day") ? "day" : "month"
        let period = AskData.periodHint(question) ?? (by == "category" || by == "merchant" ? "this month" : "6 months")
        let cat = subject == "spending" && by != "category" ? detectCategory(in: q, data: data) : nil
        return data.chart(subject: subject, by: by, period: period, category: cat, merchant: nil, title: "")
    }

    private static let aliases: [(String, String)] = [
        ("eating out", "dining"), ("restaurant", "dining"), ("coffee", "dining"), ("takeout", "dining"),
        ("grocer", "groceries"), ("gas", "transport"), ("uber", "transport"), ("subscriptions", "software"),
    ]

    static func detectCategory(in q: String, data: AskData) -> String? {
        for (key, id) in aliases where q.contains(key) { return id }
        for c in data.insights.ledger.categories where c.kind == .spending {
            if q.contains(c.id.rawValue.lowercased()) || q.contains(c.name.lowercased()) { return c.id.rawValue }
        }
        return nil
    }
}
