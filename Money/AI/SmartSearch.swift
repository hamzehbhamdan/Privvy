import Foundation
import FoundationModels
import MoneyCore

/// What the on-device model understood from a typed search. Only the request text, today's date and the category
/// and account names go to the model; transactions never do. The query itself runs in MoneyCore.
@Generable
struct SearchIntent {
    @Guide(description: "Merchant, store or note words to look for, lowercase. Empty when the request names no merchant. Never put dates, amounts or category words here.")
    var words: String
    @Guide(description: "Category ids the request asks for, from the list. Empty when none.")
    var categoryIDs: [String]
    @Guide(description: "Smallest amount in dollars, or null")
    var minDollars: Double?
    @Guide(description: "Largest amount in dollars, or null")
    var maxDollars: Double?
    @Guide(description: "The time window", .anyOf(SmartSearch.periods))
    var period: String
    @Guide(description: "Number of days for lastNDays, otherwise null")
    var days: Int?
    @Guide(description: "Month number 1 to 12 for period month, otherwise null")
    var month: Int?
    @Guide(description: "Four-digit year for period month or year, otherwise null")
    var year: Int?
    @Guide(description: "Money out (spending), money in (income), refunds, or any", .anyOf(["any", "spending", "income", "refunds"]))
    var direction: String
    @Guide(description: "Account name from the list when the request names one, otherwise empty")
    var account: String
}

enum SmartSearch {
    static let periods = ["any", "today", "yesterday", "thisWeek", "lastWeek", "thisMonth", "lastMonth", "thisYear",
                          "lastYear", "lastNDays", "month", "year"]

    struct Outcome: Sendable {
        var query: TransactionQuery
        /// True when Apple Intelligence produced the query; false when the built-in parser did.
        var usedModel: Bool
    }

    /// Understands a search. The built-in parser reads amounts, dates and direction exactly; when Apple Intelligence
    /// is available it fills the gaps and cleans up merchant words (`QueryMerge`). If the model fails, or its version
    /// finds nothing while the parser's does, the parser's reading is used.
    static func interpret(_ text: String, insights: Insights) async -> Outcome {
        let parsed = QueryParser.parse(text, today: insights.today, categories: insights.ledger.categories)
        guard AIAvailability.isAvailable, let intent = await ask(text, insights: insights),
              let model = query(from: intent, insights: insights) else {
            return Outcome(query: parsed, usedModel: false)
        }
        let merged = QueryMerge.combine(parsed: parsed, model: model, request: text, accounts: insights.ledger.accounts)
        guard merged != parsed else { return Outcome(query: parsed, usedModel: false) }
        let name = { (id: CategoryID) in insights.category(id).name }
        let rows = insights.summary.rows
        if TransactionSearch.run(merged, rows: rows, today: insights.today, categoryName: name).count == 0,
           TransactionSearch.run(parsed, rows: rows, today: insights.today, categoryName: name).count > 0 {
            return Outcome(query: parsed, usedModel: false)
        }
        return Outcome(query: merged, usedModel: true)
    }

    /// Pure: validates the model's answer and turns it into a query. Unknown categories and accounts are dropped,
    /// impossible dates fall back to no period, and a negative amount is dropped. Nil when an amount is one nothing
    /// can count (`AskTool.cents(dollars:)`): the answer is unusable, as a tool call with that number is a bad request.
    static func query(from i: SearchIntent, insights: Insights) -> TransactionQuery? {
        let today = insights.today
        let known = Set(insights.ledger.categories.map(\.id))
        var q = TransactionQuery()
        q.text = i.words.trimmingCharacters(in: .whitespacesAndNewlines)
        q.categoryIDs = i.categoryIDs.map { CategoryID($0) }.filter { known.contains($0) && $0 != .uncategorized }
        let amounts = [i.minDollars, i.maxDollars].compactMap { $0 }
        guard amounts.allSatisfy({ AskTool.cents(dollars: $0) != nil }) else { return nil }
        q.minCents = i.minDollars.flatMap { $0 >= 0 ? AskTool.cents(dollars: $0) : nil }
        q.maxCents = i.maxDollars.flatMap { $0 >= 0 ? AskTool.cents(dollars: $0) : nil }
        if let lo = q.minCents, let hi = q.maxCents, lo > hi { (q.minCents, q.maxCents) = (hi, lo) }
        q.direction = QueryDirection(rawValue: i.direction) ?? .any
        switch i.period {
        case "today": q.period = .today
        case "yesterday": q.period = .yesterday
        case "thisWeek": q.period = .thisWeek
        case "lastWeek": q.period = .lastWeek
        case "thisMonth": q.period = .thisMonth
        case "lastMonth": q.period = .lastMonth
        case "thisYear": q.period = .thisYear
        case "lastYear": q.period = .lastYear
        case "lastNDays": if let d = i.days, (1...3660).contains(d) { q.period = .lastDays(d) }
        case "month":
            if let m = i.month, (1...12).contains(m) {
                if let y = i.year, (2000...today.year).contains(y) { q.period = .month(MonthKey(year: y, month: m)) }
                else { q.period = .month(QueryPeriod.recentMonth(m, today: today)) }
            }
        case "year": if let y = i.year, (2000...today.year).contains(y) { q.period = .year(y) }
        default: break
        }
        let account = i.account.lowercased().trimmingCharacters(in: .whitespaces)
        if !account.isEmpty {
            let matches = insights.ledger.accounts.filter { !$0.isHidden && $0.displayName.lowercased().contains(account) }
            q.accountIDs = matches.map(\.id)
        }
        return q
    }

    private static func ask(_ text: String, insights: Insights) async -> SearchIntent? {
        let cats = insights.ledger.categories.filter { $0.id != .uncategorized }
            .map { "\($0.id.rawValue): \($0.name)" }.joined(separator: "; ")
        // Names only: the last digits of an account number stay on the device.
        let accounts = insights.ledger.accounts.filter { !$0.isHidden }.map(\.name).joined(separator: "; ")
        let instructions = """
        You turn a search typed in a personal finance app into filters. Today is \(insights.today.iso).
        Categories (id: name): \(cats).
        Accounts: \(accounts).
        Put merchant or store names in words. Use a category only when the request clearly names a kind of spending, \
        such as "restaurants" or "groceries"; a store name alone is words, not a category. \
        "over $20" means minDollars 20; "under $20" means maxDollars 20. \
        "spent", "bought" and "purchases" mean direction spending; "paychecks" and "income" mean income; "refunds" means refunds.
        """
        let session = LanguageModelSession(instructions: instructions)
        do {
            let r = try await session.respond(to: "Search: \(text)", generating: SearchIntent.self,
                                              options: GenerationOptions(temperature: 0))
            return r.content
        } catch {
            return nil
        }
    }
}
