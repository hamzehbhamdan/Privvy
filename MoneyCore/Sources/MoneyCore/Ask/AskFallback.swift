import Foundation

/// Deterministic answers from the same functions the tools call, used when the on-device model is unavailable
/// (and when the model's wording can't be trusted).
public enum AskFallback {
    /// What Ask can answer, alone where no questions are shown to tap (Siri, `finances ask`: `AskAnswer.textAlone`).
    static let topics = "I can answer questions about spending, income, upcoming bills, your budget, net worth and balances."
    static let help = topics + " Try one of the questions below."

    static func answer(_ question: String, data: AskData, range: DayRange? = nil) async -> (text: String, results: [AskResult])? {
        let q = question.lowercased()
        func has(_ words: String...) -> Bool { words.contains { q.contains($0) } }
        let ctx = AskContext(question: question, range: range ?? QueryParser.period(in: question, today: data.today)?.range(today: data.today))

        if let r = await chart(question, data: data) { return (r.sentence, [r]) }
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
            let r = data.budgetStatus(month: data.today.monthKey.string, context: ctx)
            return (r.sentence, [r])
        }
        if has("show", "find", "list", "search", "transactions", "purchases from", "charges from") {
            var query = QueryParser.parse(question, today: data.today, categories: data.insights.ledger.categories)
            if let r = ctx.range { query.period = .between(r) }
            if !query.isEmpty {
                let r = await data.findTransactions(query: query)
                return (r.sentence, [r])
            }
        }
        if has("top merchant", "biggest", "most at", "where do i spend", "where did", "where does") {
            let r = data.topMerchants(from: "", to: "", limit: 5, context: ctx)
            return (r.sentence, [r])
        }
        if has("balance", "account", "how much do i have") {
            let r = data.accounts()
            return (r.sentence, [r])
        }
        if has("earn", "income", "made", "paycheck", "got paid", "salary", "save", "saved", "left over") {
            let r = data.income(from: "", to: "", context: ctx)
            return (r.sentence, [r])
        }
        if has("spend", "spent", "cost", "paid", "pay on", "pay for", "what about", "how about") {
            let r = await data.spending(what: "", from: "", to: "", context: ctx)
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
    static func chart(_ question: String, data: AskData) async -> AskResult? {
        guard wantsChart(question) else { return nil }
        let q = question.lowercased()
        func has(_ words: String...) -> Bool { words.contains { q.contains($0) } }
        let subject = has("net worth", "worth") ? "net worth" : has("invest", "portfolio", "brokerage") ? "investments"
            : has("income", "earn", "paycheck", "salary") ? "income" : "spending"
        let by = has("by category", "categories", "per category", "break down", "breakdown") ? "category"
            : has("merchant", "store", "where") ? "merchant" : has("week") ? "week"
            : has("daily", "each day", "per day") ? "day" : "month"
        let period = AskData.periodHint(question) ?? (by == "category" || by == "merchant" ? "this month" : "6 months")
        // "Chart my coffee spending": every coffee shop, not the whole dining category.
        var cat: String?, phrase: String?
        if subject == "spending", by != "category" {
            switch SpendingSubject.named(in: question, today: data.today, categories: data.insights.ledger.categories) {
            case .category(let id): cat = id.rawValue
            case .phrase(let p): phrase = p
            case .all: cat = detectCategory(in: q, data: data)
            }
        }
        return await data.chart(subject: subject, by: by, period: period, category: cat, merchant: phrase, title: "")
    }

    private static let aliases: [(String, String)] = [
        ("eating out", "dining"), ("restaurant", "dining"), ("takeout", "dining"), ("grocer", "groceries"),
    ]

    static func detectCategory(in q: String, data: AskData) -> String? {
        for (key, id) in aliases where q.contains(key) { return id }
        for c in data.insights.ledger.categories where c.kind == .spending {
            if q.contains(c.id.rawValue.lowercased()) || q.contains(c.name.lowercased()) { return c.id.rawValue }
        }
        return nil
    }
}
