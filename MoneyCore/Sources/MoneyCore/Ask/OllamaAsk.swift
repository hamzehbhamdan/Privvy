import Foundation

/// Answers a question with the person's own Ollama model. It gets every tool Apple Intelligence has, plus more
/// (spending by category and by month, a merchant's history, subscriptions, cash flow by month, investments, and
/// exact arithmetic), and may call as many as it needs, one after another, before it answers.
///
/// The same rules hold: tools return totals, never single transactions; every dollar figure in the answer must
/// have come from a tool (`AskEngine.checked`), and `calculate` only works with figures tools returned.
public struct OllamaAsk {
    let model: String
    /// For a model that can reason first: whether it should. Nil for models that can't.
    let think: Bool?
    let client: any OllamaChatting

    public init(model: String, think: Bool?, client: any OllamaChatting = OllamaClient()) {
        self.model = model
        self.think = think
        self.client = client
    }

    /// Tool rounds before the model must answer with what it has.
    static let maxRounds = 8
    /// Earlier questions and answers carried into a new question.
    static let historyLimit = 6
    /// Times the model is asked to fix an answer whose figures didn't come from a tool, before giving up on it.
    static let maxCorrections = 2

    public struct Outcome {
        public var text: String
        public var results: [AskResult]
    }

    /// `known` is every figure the chat's tools have produced so far, so `calculate` can tell a real figure from a
    /// made-up one. `progress` hears what's happening, for the line under the question.
    public func answer(_ question: String, history: [(question: String, answer: String)], data: AskData, context: AskContext,
                       known: [Cents], progress: @escaping @MainActor (String) -> Void) async throws -> Outcome {
        var messages: [OllamaMessage] = [.init(role: .system, content: Self.instructions(today: data.today))]
        for h in history.suffix(Self.historyLimit) {
            messages.append(.init(role: .user, content: h.question))
            messages.append(.init(role: .assistant, content: h.answer))
        }
        messages.append(.init(role: .user, content: question))
        var results: [AskResult] = []
        var figures = known
        var corrections = 0
        let options = OllamaClient.ChatOptions(temperature: 0.2, contextTokens: 16_384, think: think, timeout: 300)
        for round in 0...Self.maxRounds {
            await progress(round == 0 ? "Thinking it through" : "Working it out")
            // The last round gets no tools, so the model answers with what it has.
            let tools = round < Self.maxRounds ? Self.tools : []
            Self.trace("round \(round): asking")
            let reply = try await client.reply(model: model, messages: messages, tools: tools, options: options)
            Self.trace("round \(round): \(reply.toolCalls?.map(\.function.name).joined(separator: ", ") ?? "answer")")
            var calls = reply.toolCalls ?? []
            if calls.isEmpty, !tools.isEmpty, let written = OllamaToolCall.writtenAsText(reply.content, tools: Self.toolNames) { calls = [written] }
            guard !calls.isEmpty, !tools.isEmpty else {
                // Without the workings a small model leaves in: a call written out, talk about tools, a pasted result.
                let text = AnswerCheck.withoutWorkings(Self.withoutThinking(reply.content), tools: Self.toolNames)
                // JSON on its own isn't an answer.
                if text.hasPrefix("["), JSONValue.parse(text) != nil { return Outcome(text: "", results: results) }
                // It looked things up, then left nothing but workings, or answered as if the question were small talk
                // (llama3.1 copies the instructions' "I can help with..." line): ask again, then give up so another
                // answer is used.
                if !results.isEmpty, text.isEmpty || Self.isSmallTalkReply(text) {
                    guard corrections < Self.maxCorrections, round < Self.maxRounds else { return Outcome(text: "", results: results) }
                    corrections += 1
                    Self.trace("answer ignored the tool results; asking again")
                    messages.append(.init(role: .assistant, content: reply.content))
                    messages.append(.init(role: .user, content: "Answer my question from the tool results above, in one or two sentences."))
                    continue
                }
                if text.isEmpty { return Outcome(text: "", results: results) }
                // It looked this question up but answered with figures from an earlier answer only (a small model may
                // repeat the last reply): ask again.
                let fresh = results.filter { $0.source != nil }.flatMap { AnswerCheck.amounts(in: $0.detail) }
                if !fresh.isEmpty, !AnswerCheck.amounts(in: text).isEmpty, !fresh.contains(where: { AnswerCheck.mentions(text, $0) }),
                   corrections < Self.maxCorrections, round < Self.maxRounds {
                    corrections += 1
                    Self.trace("answer repeated an earlier answer; asking again")
                    messages.append(.init(role: .assistant, content: reply.content))
                    messages.append(.init(role: .user, content: "That repeats an earlier answer. Answer this question from the tool results you just got."))
                    continue
                }
                // A figure no tool gave: point to it and let the model fix its answer, a couple of times at most.
                let unsupported = AnswerCheck.unsupported(in: text, known: figures)
                if !unsupported.isEmpty, corrections < Self.maxCorrections, round < Self.maxRounds {
                    corrections += 1
                    Self.trace("answer had \(unsupported.count) figure(s) no tool gave; asking again")
                    messages.append(.init(role: .assistant, content: reply.content))
                    messages.append(.init(role: .user, content: Self.correction(unsupported)))
                    continue
                }
                return Outcome(text: text, results: results)
            }
            messages.append(.init(role: .assistant, content: reply.content, toolCalls: calls))
            for call in calls.prefix(6) {
                await progress(Self.label(call.function.name))
                let r = await run(call, data: data, context: context, known: figures)
                Self.trace("\(call.function.name) \(call.function.arguments.jsonText)\(r.detail.hasPrefix("Error:") ? " refused" : "")")
                results.append(r)
                figures += AnswerCheck.amounts(in: r.detail) + AnswerCheck.amounts(in: r.sentence)
                messages.append(.init(role: .tool, content: r.detail, toolName: call.function.name))
            }
        }
        return Outcome(text: "", results: results)
    }

    /// Debug builds: what the loop is doing (tool names and timings, never data), for checks run from Terminal.
    public static func trace(_ what: @autoclosure () -> String) {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains(where: { $0 == "-askText" || $0.hasPrefix("-ollamaS") || $0.hasPrefix("-ollamaR") }) {
            print("  [ollama \(Date().formatted(.dateTime.hour().minute().second()))] \(what())")
            fflush(stdout)
        }
        #endif
    }

    static func traced(_ what: String) -> Bool { trace(what); return true }

    /// Reasoning some models write into the answer itself, removed.
    public static func withoutThinking(_ text: String) -> String { OllamaClient.withoutThinking(text) }

    /// True when a question weighs periods against each other ("compare", "than last month", "month to month"), so
    /// the one period it names mustn't override the model's dates for every tool.
    public static func comparesPeriods(_ question: String) -> Bool {
        let q = " " + question.lowercased() + " "
        return [" compar", " vs", "versus", " than ", "differ", "change", "trend", "month to month", "each month",
                "per month", "by month", "every month", " average", " both ", " and last ", " and this "].contains { q.contains($0) }
    }

    /// The instructions' reply for small talk, which a small model sometimes gives after looking something up.
    static func isSmallTalkReply(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("help with spending") && t.contains("net worth") && AnswerCheck.amounts(in: text).isEmpty
    }

    /// What the model hears when its answer has figures no tool returned.
    static func correction(_ figures: [Cents]) -> String {
        let list = figures.prefix(4).map { MoneyFormat.string($0) }.joined(separator: ", ")
        return "Check before answering: \(list) didn't come from any tool result. Call the tools that give the figures you need, "
            + "use calculate for any arithmetic, then answer again using only figures from tool results."
    }

    // MARK: Instructions

    static func instructions(today: DayKey) -> String {
        let lastMonth = today.monthKey.adding(months: -1)
        return """
        You are the assistant in Finances, a private money app. You answer the person's questions about their own \
        money with tools that read their data on this Mac.
        Today is \(DayKey.weekdayNames[today.weekday]), \(MonthKey.fullNames[today.month - 1]) \(today.day), \(today.year) (\(today.iso)). \
        This month is \(today.monthKey.firstDay.iso) to \(today.iso). Last month is \(lastMonth.firstDay.iso) to \(lastMonth.lastDay.iso). \
        The last 30 days are \(today.adding(days: -29).iso) to \(today.iso). This year is \(DayKey(today.year, 1, 1).iso) to \(today.iso). \
        Dates are yyyy-mm-dd. With no dates named, use this month. A follow-up like "what about Starbucks?" keeps the \
        dates of the question before it.

        Which tool: spending for how much they spent on anything; categoryBreakdown for where it went by category; \
        monthlyTotals for spending month by month; merchantProfile for one store; cashFlow or income for money in, \
        money left over and saving; budgetStatus for the budget; subscriptions and recurring for bills; accounts, \
        netWorth and investments for balances; findTransactions to count purchases; showChart to draw a chart; \
        exportData when they ask for a file, an export, a CSV, Excel or a spreadsheet (leave its dates empty unless \
        they named some, or the question points back at an earlier answer).

        How to answer:
        - For anything about their money, call tools first. Call as many as the question needs: for a comparison, one \
        for each side; for "why", look at categories, months or merchants.
        - Use only figures that tools returned, written as the tools wrote them, like $1,240.50. Never estimate or make \
        up a number.
        - For any arithmetic (a difference, sum, average, percentage, or a per-month or per-day figure), call calculate \
        with figures from tool results. Never do arithmetic yourself.
        - A tool result ending in "Answer:" gives a correct answer to the simple question. Use it as it is, or build \
        on it when the question asks for more.
        - Give the answer, not how you got it: never mention tools or what you're going to call. Write a difference \
        as an amount more or less (like "$45.20 less than last month"), never with a minus sign.
        - Keep any caveat a tool gives, for example that it can't be sure which places count as coffee.
        - Tools give totals and counts, never the transactions themselves. If the tools can't tell you something, say \
        so plainly instead of guessing.
        - Write to the person as "you", in two to five short sentences. For three or more items, write one short lead \
        sentence, then one item per line starting with "- ". No headings, bold or tables.
        - If the message is small talk or not about money, reply in one short friendly sentence without tools, and say \
        you can help with spending, income, budgets, bills, subscriptions, balances, investments and net worth.
        """
    }

    // MARK: Tools

    private static func tool(_ name: String, _ description: String, _ properties: [String: JSONValue] = [:],
                             required: [String]? = nil) -> OllamaTool {
        OllamaTool(name: name, description: description, parameters: [
            "type": "object",
            "properties": .object(properties),
            "required": .array((required ?? Array(properties.keys.sorted())).map { .string($0) }),
        ])
    }

    private static func text(_ description: String) -> JSONValue { ["type": "string", "description": .string(description)] }
    private static func whole(_ description: String) -> JSONValue { ["type": "integer", "description": .string(description)] }
    private static func choice(_ values: [String], _ description: String) -> JSONValue {
        ["type": "string", "enum": .array(values.map { .string($0) }), "description": .string(description)]
    }

    private static let first = text("First day, yyyy-mm-dd")
    private static let last = text("Last day, yyyy-mm-dd")

    static let tools: [OllamaTool] = [
        tool("spending", "How much the person spent over a date range, in total or on one thing: a category (groceries), a kind of purchase (coffee, gas) or a store (Starbucks). Gives the total, the number of purchases and, for a kind of purchase, the places it counted.",
             ["what": text("What it was spent on, in the person's own words: groceries, coffee, gas, Starbucks. Empty for all spending."),
              "from": first, "to": last]),
        tool("income", "Money that came in over a date range (pay, interest, other deposits), with spending and what was left over.",
             ["from": first, "to": last]),
        tool("categoryBreakdown", "Spending by category over a date range, biggest first, with each category's share of the total.",
             ["from": first, "to": last]),
        tool("monthlyTotals", "Spending per month for the last N months (the current month so far), on everything, a category or a kind of purchase, with the average, highest and lowest full month.",
             ["what": text("What it was spent on, in the person's words; empty for all spending"),
              "months": whole("How many months, 1 to 24")]),
        tool("topMerchants", "The stores and merchants the person spent the most at over a date range.",
             ["from": first, "to": last, "limit": whole("How many merchants, 1 to 10")]),
        tool("merchantProfile", "Everything about the person's spending at one store or merchant: total, purchases, average purchase, first and most recent purchase, this month and last month, and its category.",
             ["name": text("The store or merchant's name")]),
        tool("findTransactions", "Finds and counts transactions by store or purchase words, category, amount and dates. Gives the count and the total.",
             ["words": text("Store or purchase words, lowercase; empty for none"),
              "category": text("Category name; empty for any"),
              "minDollars": ["type": "number", "description": "Smallest amount in dollars; omit for none"],
              "maxDollars": ["type": "number", "description": "Largest amount in dollars; omit for none"],
              "from": text("First day, yyyy-mm-dd; empty for no limit"), "to": text("Last day, yyyy-mm-dd; empty for today")],
             required: ["words", "category", "from", "to"]),
        tool("budgetStatus", "The person's budget for a month: plan, spent, projected, free to spend and each category's status.",
             ["month": text("Month as yyyy-mm")]),
        tool("cashFlow", "Income, spending and what was left over for each of the last N months (the current month so far), and in total.",
             ["months": whole("How many months, 1 to 12")]),
        tool("recurring", "Bills, subscriptions, card payments and expected paychecks coming up in the next N days.",
             ["upcomingDays": whole("Days ahead, 1 to 60")]),
        tool("subscriptions", "Every subscription and recurring bill the app tracks, with each one's usual amount, how often it comes, and what they come to per month."),
        tool("accounts", "Current balances by account type and total net worth."),
        tool("netWorth", "Net worth at the start and end of a range, the change, and the lowest and highest values.",
             ["range": choice(["1W", "1M", "3M", "6M", "1Y", "all"], "Range")]),
        tool("investments", "The investment accounts: total value, change over the last 30 days, allocation by type and the biggest holdings."),
        tool("showChart", "Shows the person a chart of spending, income, net worth or investments. Use when they ask to see, chart, plot, compare or track something over time.",
             ["subject": choice(["spending", "income", "net worth", "investments"], "What to chart"),
              "by": choice(["month", "week", "day", "category", "merchant"], "Split by"),
              "period": choice(AskData.chartPeriods, "Period"),
              "category": text("Category id or name; empty for all"),
              "merchant": text("Merchant name; empty for all"),
              "title": text("Short title, under 6 words")]),
        tool("exportData", "Makes a CSV or Excel file of the person's transactions, accounts, holdings, investment activity, net worth or bills, filtered by words, category, account, investment and dates. The app shows the file under the answer for them to save or share; the tool says how many rows it holds and their total.",
             ["what": text("What to export: transactions, accounts, holdings, investment activity, net worth, bills, or everything"),
              "format": choice(["csv", "excel"], "File format"),
              "words": text("Store or purchase words, lowercase; empty for none"),
              "category": text("Category name; empty for any"),
              "account": text("Account name, last 4 digits or kind like checking or credit card; empty for all accounts"),
              "investment": text("Ticker or fund name; empty for none"),
              "from": text("First day, yyyy-mm-dd; empty unless the person named dates"),
              "to": text("Last day, yyyy-mm-dd; empty unless the person named dates")]),
        tool("calculate", "Exact arithmetic on figures from tool results: + - * / and parentheses, for example (1240.50 - 980.25) / 3. Use it for every difference, sum, average, percentage or per-month figure.",
             ["expression": text("The arithmetic, using figures tools returned")]),
    ]

    static let toolNames = Set(tools.map(\.name))

    /// Words for the line under the question while a tool runs.
    static func label(_ tool: String) -> String {
        switch tool {
        case "spending", "monthlyTotals", "categoryBreakdown", "topMerchants", "findTransactions", "merchantProfile":
            "Adding up your spending"
        case "income", "cashFlow": "Looking at money in and out"
        case "budgetStatus": "Checking your budget"
        case "recurring", "subscriptions": "Looking at your bills"
        case "accounts", "netWorth", "investments": "Reading your balances"
        case "showChart": "Drawing a chart"
        case "exportData": "Making your file"
        case "calculate": "Doing the math"
        default: "Working it out"
        }
    }

    // MARK: Running a tool

    func run(_ call: OllamaToolCall, data: AskData, context ctx: AskContext, known: [Cents]) async -> AskResult {
        let a = call.function.arguments
        func s(_ key: String) -> String { a[key]?.string?.trimmingCharacters(in: .whitespaces) ?? "" }
        func n(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int { min(max(a[key]?.int ?? fallback, range.lowerBound), range.upperBound) }
        switch call.function.name {
        case "spending": return await data.spending(what: s("what"), from: s("from"), to: s("to"), context: ctx)
        case "income": return data.income(from: s("from"), to: s("to"), context: ctx)
        case "categoryBreakdown": return data.categoryBreakdown(from: s("from"), to: s("to"), context: ctx)
        case "monthlyTotals": return await data.monthlyTotals(what: s("what"), months: n("months", 6, 1...24), context: ctx)
        case "topMerchants": return data.topMerchants(from: s("from"), to: s("to"), limit: n("limit", 5, 1...10), context: ctx)
        case "merchantProfile": return data.merchantProfile(name: s("name"))
        case "findTransactions":
            return await data.findTransactions(words: s("words"), category: s("category"), minDollars: a["minDollars"]?.number,
                                               maxDollars: a["maxDollars"]?.number, from: s("from"), to: s("to"), context: ctx)
        case "budgetStatus": return data.budgetStatus(month: s("month"), context: ctx)
        case "cashFlow": return data.cashFlow(months: n("months", 6, 1...12), context: ctx)
        case "recurring": return data.recurring(upcomingDays: n("upcomingDays", 30, 1...60))
        case "subscriptions": return data.subscriptions()
        case "accounts": return data.accounts()
        case "netWorth": return data.netWorth(range: s("range").isEmpty ? "1M" : s("range"))
        case "investments": return data.investments()
        case "showChart":
            return await data.chart(subject: s("subject"), by: s("by"), period: AskData.periodHint(ctx.question) ?? s("period"),
                                    category: s("category"), merchant: s("merchant"), title: s("title"))
        case "exportData":
            return await data.export(what: s("what"), format: s("format"), words: s("words"), category: s("category"),
                                     account: s("account"), investment: s("investment"), from: s("from"), to: s("to"), context: ctx)
        case "calculate": return Self.calculate(s("expression"), known: known)
        default: return data.bad(call.function.name, "there's no tool called \(call.function.name)")
        }
    }

    /// Works out arithmetic exactly. Every number in it must be a figure a tool returned (to the dollar), or a small
    /// whole number such as a count of months or 100 for a percentage; otherwise it's refused, so a made-up figure
    /// can't become a "known" one by passing through here.
    static func calculate(_ expression: String, known: [Cents]) -> AskResult {
        func refuse(_ why: String) -> AskResult {
            AskResult(tool: "calculate", source: nil, detail: "Error: \(why)", sentence: "")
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
        return AskResult(tool: "calculate", source: nil, detail: detail, sentence: detail)
    }
}

private extension Decimal {
    func rounded(_ places: Int) -> Decimal {
        var source = self, out = Decimal()
        NSDecimalRound(&out, &source, places, .plain)
        return out
    }
}

/// Where the Ollama loop's replies come from: `OllamaClient` on this Mac, or a script in tests.
public protocol OllamaChatting: Sendable {
    /// One turn: the model either answers (`content`) or asks for tools (`toolCalls`).
    func reply(model: String, messages: [OllamaMessage], tools: [OllamaTool], options: OllamaClient.ChatOptions) async throws
        -> OllamaMessage
}

extension OllamaClient: OllamaChatting {
    public func reply(model: String, messages: [OllamaMessage], tools: [OllamaTool], options: ChatOptions) async throws
        -> OllamaMessage {
        try await chat(model: model, messages: messages, tools: tools, options: options)
    }
}
