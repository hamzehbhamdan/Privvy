import Foundation
import FoundationModels
import MoneyCore

// MARK: - Tools

struct SpendingTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "spending"
    let description = "How much the user spent over a date range, in total or on one thing: a category, a kind of purchase like coffee or gas, or a store."

    @Generable
    struct Arguments {
        @Guide(description: "What it was spent on, in the user's own words: groceries, coffee, gas, Starbucks. Empty for all spending.")
        var what: String
        @Guide(description: "First day, yyyy-mm-dd")
        var from: String
        @Guide(description: "Last day, yyyy-mm-dd")
        var to: String
    }

    func call(arguments a: Arguments) async throws -> String {
        let r = await data.spending(what: a.what, from: a.from, to: a.to, context: log.context)
        log.record(r)
        return r.detail
    }
}

struct IncomeTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "income"
    let description = "Money that came in over a date range (pay, interest, other deposits), with spending and what was left over."

    @Generable
    struct Arguments {
        @Guide(description: "First day, yyyy-mm-dd")
        var from: String
        @Guide(description: "Last day, yyyy-mm-dd")
        var to: String
    }

    func call(arguments a: Arguments) async throws -> String {
        let r = data.income(from: a.from, to: a.to, context: log.context)
        log.record(r)
        return r.detail
    }
}

struct FindTransactionsTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "findTransactions"
    let description = "Finds and counts individual transactions by store or purchase words, category, amount and dates."

    @Generable
    struct Arguments {
        @Guide(description: "Store or purchase words, lowercase; empty for none")
        var words: String
        @Guide(description: "Category name; empty for any")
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
        let r = await data.findTransactions(words: a.words, category: a.category, minDollars: a.minDollars,
                                      maxDollars: a.maxDollars, from: a.from, to: a.to, context: log.context)
        log.record(r)
        return r.detail
    }
}

struct TopMerchantsTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "topMerchants"
    let description = "The stores and merchants the user spent the most at over a date range."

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
        let r = data.topMerchants(from: a.from, to: a.to, limit: a.limit, context: log.context)
        log.record(r)
        return r.detail
    }
}

struct BudgetStatusTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "budgetStatus"
    let description = "The user's budget for a month: plan, spent, projected, free to spend and each category's status."

    @Generable
    struct Arguments {
        @Guide(description: "Month as yyyy-mm")
        var month: String
    }

    func call(arguments a: Arguments) async throws -> String {
        let r = data.budgetStatus(month: a.month, context: log.context)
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
    let description = "Bills, subscriptions, card payments and expected paychecks coming up in the next N days."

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
