import Foundation
import FoundationModels
import Synchronization

/// The names Ask's tools are called by, in a model's calls and in each result (`AskResult.tool`).
public enum AskToolName {
    public static let spending = "spending"
    public static let income = "income"
    public static let categoryBreakdown = "categoryBreakdown"
    public static let monthlyTotals = "monthlyTotals"
    public static let topMerchants = "topMerchants"
    public static let merchantProfile = "merchantProfile"
    public static let findTransactions = "findTransactions"
    public static let budgetStatus = "budgetStatus"
    public static let cashFlow = "cashFlow"
    public static let recurring = "recurring"
    public static let subscriptions = "subscriptions"
    public static let accounts = "accounts"
    public static let netWorth = "netWorth"
    public static let investments = "investments"
    public static let showChart = "showChart"
    public static let exportData = "exportData"
    public static let calculate = "calculate"
}

/// One of Ask's tools: its name, what a model is told about it and its arguments, and what it runs. `AskTool.all` is
/// the one list: the person's own model gets every tool (`OllamaAsk`), Apple Intelligence the `onDevice` ones (the
/// app's `AppleAskModel` turns each into a FoundationModels tool, its arguments described by `generationSchema`). Every tool returns totals, never single
/// transactions, and every figure it states is one its source stands behind.
public struct AskTool: Sendable {
    public struct Parameter: Sendable {
        public enum Kind: Sendable, Equatable {
            case text
            /// One of these words.
            case choice([String])
            /// A whole number. Apple Intelligence is held to the range; the person's model reads it in the description,
            /// and a number outside it is brought into it.
            case integer(ClosedRange<Int>)
            /// Dollars.
            case number
        }

        public let name: String
        public let description: String
        public let kind: Kind
        /// May be left out.
        public let optional: Bool

        init(_ name: String, _ kind: Kind, _ description: String, optional: Bool = false) {
            self.name = name; self.kind = kind; self.description = description; self.optional = optional
        }

        /// The one figure that answers the question, picked from a short list: required, so Apple's guided generation
        /// always fills it in. `options`: each value with a few words on what it is.
        static func figure(_ options: [(String, String)]) -> Parameter {
            Parameter("figure", .choice(options.map(\.0)),
                      "Which figure answers the question: " + options.map { "\($0.0) (\($0.1))" }.joined(separator: ", "))
        }

        /// False for a number nothing can count: past what a whole number or whole cents hold, of either sign, or not
        /// finite (a model's "nan" or "inf"). A missing value, or one that isn't a number, is left to the tool.
        func accepts(_ value: JSONValue?) -> Bool {
            guard let n = value?.number else { return true }
            switch kind {
            case .integer: return value?.int != nil
            case .number: return Cents(dollars: n) != nil
            case .text, .choice: return true
            }
        }
    }

    /// A call's arguments as a model wrote them: missing text reads as empty, a missing number as the default. Each
    /// key a tool reads is noted, so the registry's tests hold every tool to its parameters.
    final class Arguments: Sendable {
        let json: JSONValue
        let read = Mutex<Set<String>>([])
        init(json: JSONValue) { self.json = json }
        func text(_ key: String) -> String { value(key)?.string?.trimmingCharacters(in: .whitespaces) ?? "" }
        /// A choice as the list spells it ("Last Month " is "lastMonth"); empty when it isn't on the list.
        func choice(_ key: String, in names: [String]) -> String { AskChoices.match(text(key), in: names) ?? "" }
        func whole(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
            min(max(value(key)?.int ?? fallback, range.lowerBound), range.upperBound)
        }
        /// Dollars as cents (`Cents(dollars:)`), written as a number or as text.
        func dollars(_ key: String) -> Cents? {
            switch value(key) {
            case .number(let n): Cents(dollars: n)
            case .string(let s): Cents(dollars: s)
            default: nil
            }
        }
        private func value(_ key: String) -> JSONValue? { read.withLock { _ = $0.insert(key) }; return json[key] }
    }

    public let name: String
    public let description: String
    public let parameters: [Parameter]
    /// Apple Intelligence gets it too. Its 4,096-token window holds only these.
    public let onDevice: Bool
    /// Words for the line under the question while it runs.
    public let progress: String
    let run: @Sendable (_ arguments: Arguments, _ data: AskData, _ context: AskContext, _ known: [Cents]) async -> AskResult

    /// Runs the tool a model called. An unknown name is refused, and so is a number argument nothing can count
    /// (`Parameter.accepts`). `known`: every figure the chat's tools have produced, which `calculate` may use.
    public static func run(_ name: String, arguments: JSONValue, data: AskData, context: AskContext,
                           known: [Cents] = []) async -> AskResult {
        guard let tool = named[name] else { return data.bad(name, "there's no tool called \(name)") }
        if let p = tool.parameters.first(where: { !$0.accepts(arguments[$0.name]) }) {
            return data.bad(name, "\(p.name) is out of range")
        }
        return await tool.run(Arguments(json: arguments), data, context, known)
    }

    static let named = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })

    /// The tools Apple Intelligence gets.
    public static var onDeviceTools: [AskTool] { all.filter(\.onDevice) }

    /// The tool as Ollama's chat API takes it: a JSON schema whose required arguments are the ones that may not be
    /// left out.
    public var ollama: OllamaTool {
        var properties: [String: JSONValue] = [:]
        for p in parameters {
            switch p.kind {
            case .text, .integer, .number:
                let type = p.kind == .text ? "string" : p.kind == .number ? "number" : "integer"
                properties[p.name] = ["type": .string(type), "description": .string(p.description)]
            case .choice(let values):
                properties[p.name] = ["type": "string", "enum": .array(values.map { .string($0) }), "description": .string(p.description)]
            }
        }
        return OllamaTool(name: name, description: description, parameters: [
            "type": "object",
            "properties": .object(properties),
            "required": .array(parameters.filter { !$0.optional }.map(\.name).sorted().map { .string($0) }),
        ])
    }

    /// The tool's arguments as Apple Intelligence takes them, in order; integers are held to their range. Throws only
    /// for arguments FoundationModels can't describe, and every on-device tool's is built in the registry's tests.
    public func generationSchema() throws -> GenerationSchema {
        let properties = parameters.map { p in
            let schema = switch p.kind {
            case .text: DynamicGenerationSchema(type: String.self)
            case .number: DynamicGenerationSchema(type: Double.self)
            case .integer(let range): DynamicGenerationSchema(type: Int.self, guides: [.range(range)])
            case .choice(let values): DynamicGenerationSchema(type: String.self, guides: [.anyOf(values)])
            }
            return DynamicGenerationSchema.Property(name: p.name, description: p.description, schema: schema, isOptional: p.optional)
        }
        return try GenerationSchema(root: DynamicGenerationSchema(name: "Arguments", properties: properties), dependencies: [])
    }
}

// MARK: - The tools

extension AskTool {
    private static let periodNames = AskChoices.periods.map(\.name)
    private static let compareNames = ["over", "under", "about", "exactly"]
    private static let perNames = ["total", "month"]
    private static let monthNames = ["thisMonth", "lastMonth"]
    private static let windowNames = ["next7Days", "next30Days", "next60Days"]

    /// The period a tool covers, picked from the list; code turns the name into dates.
    private static let period = Parameter("period", .choice(periodNames),
                                          "The period: " + AskChoices.periods.map { "\($0.name) (\($0.about))" }.joined(separator: "; ") + ".")
    private static let per = Parameter("per", .choice(perNames), "total: the whole period; month: average full month")

    // Each tool's figures. A figure's value is what the tool's `figure` argument is matched against.
    static let spendingFigures = [("total", "total spent"), ("count", "number of purchases"), ("average", "average purchase")]
    static let incomeFigures = [("in", "money that came in"), ("left", "left after spending"), ("spent", "spending in the same period")]
    static let findFigures = [("total", "total of the matches"), ("count", "how many matched")]
    static let budgetFigures = [("free", "left to spend this month"), ("spent", "spent so far"), ("plan", "the month's budget"),
                                ("overUnder", "over or under the plan"), ("overCategories", "which categories are over pace")]
    static let accountsFigures = [("netWorth", "everything owned minus owed"), ("cash", "checking and savings"),
                                  ("owed", "card and loan balances"), ("invested", "investment accounts"), ("account", "one account's balance")]
    static let netWorthFigures = [("now", "net worth now"), ("change", "change over the range")]
    static let recurringFigures = [("total", "total due in the window"), ("next", "the next one due")]
    static let subscriptionsFigures = [("perMonth", "subscriptions, per month"), ("perYear", "subscriptions, per year"),
                                      ("billsPerMonth", "other recurring bills, per month"),
                                      ("allPerMonth", "subscriptions and bills together, per month"),
                                      ("service", "one service's usual charge")]
    static let merchantFigures = [("total", "all-time total"), ("thisMonth", "this month"), ("lastMonth", "last month"),
                                  ("average", "average purchase")]
    static let monthlyFigures = [("average", "average full month"), ("latest", "this month so far"), ("highest", "highest month"),
                                 ("lowest", "lowest month")]
    static let cashFlowFigures = [("leftAverage", "left over, average month"), ("inAverage", "income, average month"),
                                  ("spentAverage", "spending, average month")]
    static let investmentFigures = [("total", "total value"), ("change", "change, last 30 days")]

    public static let all: [AskTool] = [
        AskTool(name: AskToolName.spending,
                description: "How much the person spent over a period, in total or on one thing: a category (groceries), a kind of purchase (coffee, gas) or a store (Starbucks). Gives the total, the number of purchases and, for a kind of purchase, the places it counted.",
                parameters: [Parameter("what", .text, "What it was spent on, in the person's own words: groceries, coffee, gas, Starbucks. Empty for all spending."),
                             period, per, .figure(spendingFigures)],
                onDevice: true, progress: "Adding up your spending") { a, data, ctx, _ in
            await data.spending(what: a.text("what"), period: a.choice("period", in: periodNames),
                                per: a.choice("per", in: perNames), figure: a.choice("figure", in: spendingFigures.map(\.0)), context: ctx)
        },
        AskTool(name: AskToolName.income,
                description: "Money that came in over a period (pay, interest, other deposits), with spending and what was left over.",
                parameters: [period, per, .figure(incomeFigures)], onDevice: true, progress: "Looking at money in and out") { a, data, ctx, _ in
            data.income(period: a.choice("period", in: periodNames), per: a.choice("per", in: perNames),
                        figure: a.choice("figure", in: incomeFigures.map(\.0)), context: ctx)
        },
        AskTool(name: AskToolName.categoryBreakdown,
                description: "Spending by category over a period, biggest first, with each category's share of the total.",
                parameters: [period], onDevice: false, progress: "Adding up your spending") { a, data, ctx, _ in
            data.categoryBreakdown(period: a.choice("period", in: periodNames), context: ctx)
        },
        AskTool(name: AskToolName.monthlyTotals,
                description: "Spending per month for the last N months (the current month so far), on everything, a category or a kind of purchase, with the average, highest and lowest full month.",
                parameters: [Parameter("what", .text, "What it was spent on, in the person's words; empty for all spending"),
                             Parameter("months", .integer(1...24), "How many months, 1 to 24"), .figure(monthlyFigures)],
                onDevice: false, progress: "Adding up your spending") { a, data, ctx, _ in
            await data.monthlyTotals(what: a.text("what"), months: a.whole("months", 6, 1...24),
                                     figure: a.choice("figure", in: monthlyFigures.map(\.0)), context: ctx)
        },
        AskTool(name: AskToolName.topMerchants,
                description: "The stores and merchants the person spent the most at over a period.",
                parameters: [period, Parameter("limit", .integer(1...10), "How many merchants, 1 to 10")],
                onDevice: true, progress: "Adding up your spending") { a, data, ctx, _ in
            data.topMerchants(period: a.choice("period", in: periodNames), limit: a.whole("limit", 5, 1...10), context: ctx)
        },
        AskTool(name: AskToolName.merchantProfile,
                description: "Everything about the person's spending at one store or merchant: total, purchases, average purchase, first and most recent purchase, this month and last month, and its category.",
                parameters: [Parameter("name", .text, "The store or merchant's name"), .figure(merchantFigures)],
                onDevice: false, progress: "Adding up your spending") { a, data, _, _ in
            data.merchantProfile(name: a.text("name"), figure: a.choice("figure", in: merchantFigures.map(\.0)))
        },
        AskTool(name: AskToolName.findTransactions,
                description: "Finds and counts individual transactions by store or purchase words, category, amount and period. Gives the count and the total.",
                parameters: [Parameter("words", .text, "Store or purchase words, lowercase; empty for none"),
                             Parameter("category", .text, "Category name; empty for any"),
                             Parameter("amount", .number, "An amount in dollars; omit for none", optional: true),
                             Parameter("compare", .choice(compareNames),
                                       "How to read the amount: over, under, about (within 10%) or exactly; omit for exactly", optional: true),
                             Parameter("period", .choice(periodNames),
                                       "The period: use allTime unless the person named a period. " + AskChoices.periods.map { "\($0.name) (\($0.about))" }.joined(separator: "; ") + "."),
                             .figure(findFigures)],
                onDevice: true, progress: "Adding up your spending") { a, data, ctx, _ in
            await data.findTransactions(words: a.text("words"), category: a.text("category"), amount: a.dollars("amount"),
                                        compare: a.choice("compare", in: compareNames), period: a.choice("period", in: periodNames),
                                        figure: a.choice("figure", in: findFigures.map(\.0)), context: ctx)
        },
        AskTool(name: AskToolName.budgetStatus,
                description: "The person's budget for a month: plan, spent, projected, free to spend and each category's status.",
                parameters: [Parameter("month", .choice(monthNames), "thisMonth or lastMonth"), .figure(budgetFigures)],
                onDevice: true, progress: "Checking your budget") { a, data, ctx, _ in
            data.budgetStatus(month: a.choice("month", in: monthNames), figure: a.choice("figure", in: budgetFigures.map(\.0)), context: ctx)
        },
        AskTool(name: AskToolName.cashFlow,
                description: "Income, spending and what was left over for each of the last N months (the current month so far), and in total.",
                parameters: [Parameter("months", .integer(1...12), "How many months, 1 to 12"), .figure(cashFlowFigures)],
                onDevice: false, progress: "Looking at money in and out") { a, data, _, _ in
            data.cashFlow(months: a.whole("months", 6, 1...12), figure: a.choice("figure", in: cashFlowFigures.map(\.0)))
        },
        AskTool(name: AskToolName.recurring,
                description: "Bills, subscriptions, card payments and expected paychecks coming up in the next N days.",
                parameters: [Parameter("window", .choice(windowNames), "How far ahead: next7Days, next30Days or next60Days; the default is next30Days"),
                             .figure(recurringFigures)],
                onDevice: true, progress: "Looking at your bills") { a, data, ctx, _ in
            data.recurring(window: a.choice("window", in: windowNames), figure: a.choice("figure", in: recurringFigures.map(\.0)), context: ctx)
        },
        AskTool(name: AskToolName.subscriptions,
                description: "Every subscription and recurring bill the app tracks, with each one's usual amount, how often it comes, and what they come to per month.",
                parameters: [Parameter("name", .text, "One service's name, for a question about one; empty for all", optional: true),
                             .figure(subscriptionsFigures)],
                onDevice: false, progress: "Looking at your bills") { a, data, ctx, _ in
            data.subscriptions(name: a.text("name"), figure: a.choice("figure", in: subscriptionsFigures.map(\.0)), context: ctx)
        },
        AskTool(name: AskToolName.accounts, description: "Current balances by account type and total net worth.",
                parameters: [Parameter("account", .text, "One account's name or kind, such as checking, savings, 401k or credit card; empty for all",
                                       optional: true),
                             .figure(accountsFigures)],
                onDevice: true, progress: "Reading your balances") { a, data, ctx, _ in
            data.accounts(account: a.text("account"), figure: a.choice("figure", in: accountsFigures.map(\.0)), context: ctx)
        },
        AskTool(name: AskToolName.netWorth,
                description: "Net worth at the start and end of a range, the change, and the lowest and highest values.",
                parameters: [Parameter("range", .choice(["1W", "1M", "3M", "6M", "1Y", "all"]), "Range: 1W, 1M, 3M, 6M, 1Y or all"),
                             .figure(netWorthFigures)],
                onDevice: true, progress: "Reading your balances") { a, data, _, _ in
            data.netWorth(range: a.text("range").isEmpty ? "1M" : a.text("range"), figure: a.choice("figure", in: netWorthFigures.map(\.0)))
        },
        AskTool(name: AskToolName.investments,
                description: "The investment accounts: total value, change over the last 30 days, allocation by type and the biggest holdings.",
                parameters: [.figure(investmentFigures)], onDevice: false, progress: "Reading your balances") { a, data, _, _ in
            data.investments(figure: a.choice("figure", in: investmentFigures.map(\.0)))
        },
        AskTool(name: AskToolName.showChart,
                description: "Shows the person a chart of spending, income, net worth or investments. Use when they ask to see, chart, plot, compare or track something over time.",
                parameters: [Parameter("subject", .choice(["spending", "income", "net worth", "investments"]), "What to chart: spending, income, net worth or investments"),
                             Parameter("by", .choice(["month", "week", "day", "category", "merchant"]), "Split by: month, week, day, category or merchant"),
                             Parameter("period", .choice(AskData.chartPeriods), "Period: " + AskData.chartPeriods.joined(separator: ", ")),
                             Parameter("category", .text, "Category id or name; empty for all"),
                             Parameter("merchant", .text, "Merchant name; empty for all"),
                             Parameter("title", .text, "Short title, under 6 words")],
                onDevice: true, progress: "Drawing a chart") { a, data, ctx, _ in
            // The period the question names wins over the model's.
            await data.chart(subject: a.text("subject"), by: a.text("by"), period: AskData.periodHint(ctx.question) ?? a.text("period"),
                             category: a.text("category"), merchant: a.text("merchant"), title: a.text("title"))
        },
        AskTool(name: AskToolName.exportData,
                description: "Makes a CSV or Excel file of the person's transactions, accounts, holdings, investment activity, net worth or bills, filtered by words, category, account, investment and dates. The app shows the file under the answer for them to save or share; the tool says how many rows it holds and their total.",
                parameters: [Parameter("what", .text, "What to export: transactions, accounts, holdings, investment activity, net worth, bills, or everything"),
                             Parameter("format", .choice(["csv", "excel"]), "File format: csv or excel"),
                             Parameter("words", .text, "Store or purchase words, lowercase; empty for none"),
                             Parameter("category", .text, "Category name; empty for any"),
                             Parameter("account", .text, "Account name, last 4 digits or kind like checking or credit card; empty for all accounts"),
                             Parameter("investment", .text, "Ticker or fund name; empty for none"),
                             Parameter("from", .text, "First day, yyyy-mm-dd; empty unless the person named dates"),
                             Parameter("to", .text, "Last day, yyyy-mm-dd; empty unless the person named dates")],
                onDevice: true, progress: "Making your file") { a, data, ctx, _ in
            await data.export(what: a.text("what"), format: a.text("format"), words: a.text("words"), category: a.text("category"),
                              account: a.text("account"), investment: a.text("investment"), from: a.text("from"), to: a.text("to"),
                              context: ctx)
        },
        AskTool(name: AskToolName.calculate,
                description: "Exact arithmetic on figures from tool results: + - * / and parentheses, for example (1240.50 - 980.25) / 3. Use it for every difference, sum, average, percentage or per-month figure.",
                parameters: [Parameter("expression", .text, "The arithmetic, using figures tools returned")],
                onDevice: false, progress: "Doing the math") { a, _, _, known in
            calculate(a.text("expression"), known: known)
        },
    ]

    /// Works out arithmetic exactly. Every number in it must be a figure a tool returned (to the dollar), or a small
    /// whole number such as a count of months or 100 for a percentage; otherwise it's refused, so a made-up figure
    /// can't become a "known" one by passing through here.
    static func calculate(_ expression: String, known: [Cents]) -> AskResult {
        func refuse(_ why: String) -> AskResult {
            AskResult(tool: AskToolName.calculate, source: nil, detail: "Error: \(why)", sentence: "")
        }
        guard let value = Arithmetic.evaluate(expression), let cents = Arithmetic.cents(expression) else {
            return refuse("write it with numbers, + - * / and parentheses only")
        }
        if let number = Arithmetic.unknownNumber(in: expression, known: known) {
            return refuse("\(number) isn't a figure any tool returned. First call the tool that gives the figure you need "
                          + "(for example cashFlow for money left over each month, monthlyTotals for spending by month), "
                          + "then calculate with the exact figures it returns.")
        }
        let plain = (value.rounded(2) as NSDecimalNumber).stringValue
        let detail = "\(expression) = \(plain) (as money, \(MoneyFormat.string(cents)))"
        return AskResult(tool: AskToolName.calculate, source: nil, detail: detail, sentence: detail)
    }
}

private extension Decimal {
    func rounded(_ places: Int) -> Decimal {
        var source = self, out = Decimal()
        NSDecimalRound(&out, &source, places, .plain)
        return out
    }
}
