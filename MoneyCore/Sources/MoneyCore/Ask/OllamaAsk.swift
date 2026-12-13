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
    /// Only these tools are offered, when set (the Ask eval's oracle runs). Nil in the app: every tool.
    var only: Set<String>? = nil

    /// Tool rounds before the model must answer with what it has.
    static let maxRounds = 8
    /// Earlier questions and answers carried into a new question.
    static let historyLimit = 6
    /// Times the model is asked to fix an answer whose figures didn't come from a tool, before giving up on it.
    static let maxCorrections = 2

    /// The most tokens one reply may have. Answers run about 30 tokens a round at the median and 215 at p99, the
    /// longest about 300 (Ask eval, llama3.1:8b); llama3.1 sometimes ran on past 7,000 until the 300 s timeout. A
    /// reply that reaches the cap ends the model's turn (`OllamaError.answerTooLong`), and Ask answers another way.
    static let maxAnswerTokens = 600
    /// With reasoning on, the reasoning counts too.
    static let maxThinkingTokens = 4_096

    /// How Ask talks to the model: a little randomness, room for the tools and a few exchanges, and a capped reply.
    static func options(think: Bool?) -> OllamaClient.ChatOptions {
        OllamaClient.ChatOptions(temperature: 0.2, contextTokens: OllamaClient.ChatOptions.sharedContextTokens, think: think, timeout: 300,
                                 maxTokens: think == true ? maxThinkingTokens : maxAnswerTokens)
    }

    /// What the model hears when it asks for a call it already made in this question.
    static let alreadyHave = "You already have this result above. Answer from it."

    struct Outcome {
        var text: String
        var results: [AskResult]
        /// The calls it made and the rounds it took, for the Ask eval.
        var trace = AskTrace()
    }

    /// `known` is every figure the chat's tools have produced so far, so `calculate` can tell a real figure from a
    /// made-up one. `progress` hears what's happening, for the line under the question.
    func answer(_ question: String, history: [(question: String, answer: String)], data: AskData, context: AskContext,
                known: [Cents], progress: @escaping @MainActor (String) -> Void) async throws -> Outcome {
        var messages: [OllamaMessage] = [.init(role: .system, content: AskInstructions.ollama(today: data.today))]
        for h in history.suffix(Self.historyLimit) {
            messages.append(.init(role: .user, content: h.question))
            messages.append(.init(role: .assistant, content: h.answer))
        }
        messages.append(.init(role: .user, content: question))
        var results: [AskResult] = []
        var figures = known
        // The question's own amounts are known to its answer once a tool has run, and so is exact arithmetic on this
        // question's figures. The chat's earlier figures (`known`) match directly only.
        let asked = AnswerCheck.amounts(in: question)
        var thisQuestion: [Cents] = []
        // What the answer may be built from: this question's figures, and its amounts once a tool has run.
        func pairs() -> [Cents] { results.isEmpty ? [] : asked + thisQuestion }
        var corrections = 0
        // The headline is asked for once a question, whatever is left of the correction budget.
        var askedForHeadline = false
        var trace = AskTrace()
        let offered = only.map { set in Self.tools.filter { set.contains($0.name) } } ?? Self.tools
        let offeredNames = Set(offered.map(\.name))
        let options = Self.options(think: think)
        // Calls already run in this question: a small model sometimes asks for the same one round after round.
        var made: [(tool: String, arguments: JSONValue)] = []
        for round in 0...Self.maxRounds {
            await progress(round == 0 ? "Thinking it through" : "Working it out")
            // The last round gets no tools, so the model answers with what it has.
            let tools = round < Self.maxRounds ? offered : []
            Self.trace("round \(round): asking")
            let reply = try await client.reply(model: model, messages: messages, tools: tools, options: options)
            trace.rounds += 1
            Self.trace("round \(round): \(reply.toolCalls?.map(\.function.name).joined(separator: ", ") ?? "answer")")
            var calls = reply.toolCalls ?? []
            if calls.isEmpty, !tools.isEmpty, let written = OllamaToolCall.writtenAsText(reply.content, tools: offeredNames) { calls = [written] }
            guard !calls.isEmpty, !tools.isEmpty else {
                // Without the workings a small model leaves in: a call written out, talk about tools, a pasted result.
                let text = AnswerCheck.withoutWorkings(OllamaClient.withoutThinking(reply.content), tools: Self.toolNames)
                // JSON on its own isn't an answer.
                if text.hasPrefix("["), JSONValue.parse(text) != nil { return Outcome(text: "", results: results, trace: trace) }
                // It looked things up, then left nothing but workings, or answered as if the question were small talk
                // (llama3.1 copies the instructions' "I can help with..." line): ask again, then give up so another
                // answer is used.
                if !results.isEmpty, text.isEmpty || Self.isSmallTalkReply(text) {
                    guard corrections < Self.maxCorrections, round < Self.maxRounds else { return Outcome(text: "", results: results, trace: trace) }
                    corrections += 1
                    Self.trace("answer ignored the tool results; asking again")
                    messages.append(.init(role: .assistant, content: reply.content))
                    messages.append(.init(role: .user, content: "Answer my question from the tool results above, in one or two sentences."))
                    continue
                }
                if text.isEmpty { return Outcome(text: "", results: results, trace: trace) }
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
                let unsupported = AnswerCheck.unsupported(in: text, known: figures, pairs: pairs())
                if !unsupported.isEmpty, corrections < Self.maxCorrections, round < Self.maxRounds {
                    corrections += 1
                    Self.trace("answer had \(unsupported.count) figure(s) no tool gave; asking again")
                    messages.append(.init(role: .assistant, content: reply.content))
                    messages.append(.init(role: .user, content: Self.correction(unsupported)))
                    continue
                }
                // The figure the model chose for a tool isn't in its answer: ask once for it (the same budget as above). If
                // it still isn't, `AskEngine.checked` shows the tools' own sentences.
                let headlines = Self.headlines(of: results)
                if !headlines.isEmpty, !headlines.contains(where: { AnswerCheck.mentions(text, $0) }),
                   AnswerCheck.unsupported(in: text, known: figures, pairs: pairs()).isEmpty, !askedForHeadline,
                   corrections < Self.maxCorrections, round < Self.maxRounds {
                    corrections += 1
                    askedForHeadline = true
                    Self.trace("answer left out the headline figure; asking again")
                    messages.append(.init(role: .assistant, content: reply.content))
                    messages.append(.init(role: .user, content: Self.missedHeadline(headlines)))
                    continue
                }
                return Outcome(text: text, results: results, trace: trace)
            }
            messages.append(.init(role: .assistant, content: reply.content, toolCalls: calls))
            for call in calls.prefix(6) {
                if made.contains(where: { $0.tool == call.function.name && $0.arguments == call.function.arguments }) {
                    Self.trace("\(call.function.name) already run; skipped")
                    trace.calls.append(.init(tool: call.function.name, arguments: call.function.arguments.jsonText, detail: "",
                                             figures: [], refused: false, skipped: true))
                    messages.append(.init(role: .tool, content: Self.alreadyHave, toolName: call.function.name))
                    continue
                }
                made.append((call.function.name, call.function.arguments))
                await progress(Self.label(call.function.name))
                let r = await AskTool.run(call.function.name, arguments: call.function.arguments, data: data, context: context,
                                          known: figures + asked)
                Self.trace("\(call.function.name) \(call.function.arguments.jsonText)\(r.isError ? " refused" : "")")
                results.append(r)
                trace.calls.append(.init(tool: call.function.name, arguments: call.function.arguments.jsonText, detail: r.detail,
                                         figures: (r.source?.figures ?? []) + AnswerCheck.amounts(in: r.detail), refused: r.isError,
                                         guess: r.guess))
                let gave = AnswerCheck.amounts(in: r.detail) + AnswerCheck.amounts(in: r.sentence)
                figures += gave
                thisQuestion += gave
                messages.append(.init(role: .tool, content: r.detail, toolName: call.function.name))
            }
        }
        return Outcome(text: "", results: results, trace: trace)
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

    /// True when a question weighs periods against each other ("compare", "than last month", "month to month"), so
    /// the one period it names mustn't override the model's dates for every tool.
    static func comparesPeriods(_ question: String) -> Bool {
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

    /// The headlines of the results that ran. A refused call has none, and a skipped call has no result.
    static func headlines(of results: [AskResult]) -> [AskHeadline] {
        results.filter { !$0.isError && !$0.verbatim }.compactMap(\.headline)
    }

    /// What the model hears when its answer leaves out the figure it asked the tools for.
    static func missedHeadline(_ headlines: [AskHeadline]) -> String {
        "Your answer leaves out the figure you asked for: " + headlines.map { "\($0.text) (\($0.shownLabel))" }.joined(separator: "; ") + "."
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
