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
                let r = await AskTool.run(call.function.name, arguments: call.function.arguments, data: data, context: context,
                                          known: figures)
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

    /// Every Ask tool (`AskTool.all`), as Ollama's chat API takes them.
    static let tools = AskTool.all.map(\.ollama)
    static let toolNames = Set(AskTool.all.map(\.name))

    /// Words for the line under the question while a tool runs.
    static func label(_ tool: String) -> String { AskTool.named[tool]?.progress ?? "Working it out" }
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
