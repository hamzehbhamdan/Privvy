import Foundation
import Testing
@testable import MoneyCore

/// Who answers a question, and that a model's figures are shown only when the tools gave them. The models are
/// scripts: Apple Intelligence and the person's own model call the real tools on the CLI fixture.
@Suite("Ask engine")
@MainActor
struct AskEngineTests {
    let insights = CLIQueriesTests.insights()

    // MARK: Scripted models

    /// Apple Intelligence as a script: `reply` may call tools (each call is recorded as the real tools do), then
    /// answers. A nil `reply` means the model must not be asked.
    struct Apple: AskAppleModel {
        var isAvailable = true
        var reply: (@MainActor (_ prompt: String, _ call: (OllamaToolCall) async -> Void) async throws -> String)?

        func session(instructions: String, run: @escaping AskToolRunner) -> any AskAppleSession {
            Session(run: run, reply: reply)
        }

        final class Session: AskAppleSession {
            let run: AskToolRunner
            let reply: (@MainActor (String, (OllamaToolCall) async -> Void) async throws -> String)?

            init(run: @escaping AskToolRunner,
                 reply: (@MainActor (String, (OllamaToolCall) async -> Void) async throws -> String)?) {
                self.run = run; self.reply = reply
            }

            func respond(to prompt: String) async throws -> String {
                guard let reply else {
                    Issue.record("Apple Intelligence was asked \"\(prompt)\"")
                    throw CancellationError()
                }
                return try await reply(prompt) { call in _ = await self.run(call.function.name, call.function.arguments) }
            }
        }
    }

    static let noModel = Apple(isAvailable: false)

    /// The person's own model: `prepare` runs `loading`, then fails with `down`, else the client's script answers.
    struct Local: AskLocalModel {
        var usable = true
        var name = "Gemma"
        var down: String? = nil
        var client: any OllamaChatting
        var loading: (@MainActor () -> Void)? = nil

        func prepare() async throws -> (model: String, think: Bool?) {
            loading?()
            if let down { throw Down(reason: down) }
            return ("gemma4:26b", nil)
        }

        struct Down: LocalizedError { var reason: String; var errorDescription: String? { reason } }
    }

    /// Asks for `call` on the question's first turn, then answers `answer`.
    struct Script: OllamaChatting {
        var call: OllamaToolCall?
        var answer: String

        func reply(model: String, messages: [OllamaMessage], tools: [OllamaTool], options: OllamaClient.ChatOptions) async throws
            -> OllamaMessage {
            if let call, !messages.contains(where: { $0.role == .tool }) {
                return OllamaMessage(role: .assistant, content: "", toolCalls: [call])
            }
            return OllamaMessage(role: .assistant, content: answer)
        }
    }

    static let lastMonthsIncome = OllamaToolCall(name: "income", arguments: ["period": "lastMonth", "per": "total"])
    static let incomeSentence = "You took in $3,000.00 in November, in one deposit, and $2,900.00 was left after spending $100.00."

    // MARK: Who answers

    @Test func smallTalkIsAnsweredWithoutAModel() async throws {
        let engine = AskEngine(apple: Apple())
        let a = try #require(await engine.ask("hi", insights: insights))
        #expect(a.provenance == .smallTalk)
        #expect(a.text == SmallTalk.greeting.reply)
        #expect(a.followUps == Array(AskEngine.suggestions.prefix(3)))
        #expect(engine.messages.last?.smallTalk == true)
        #expect(engine.messages.last?.pending == false)
    }

    /// A question Finances has no data for gets its fixed reply: no model is asked, no tool runs.
    @Test func outOfScopeSkipsTheModel() async throws {
        let engine = AskEngine(apple: Apple())
        let local = Local(client: Script(call: Self.lastMonthsIncome, answer: "Your credit score is 750."))
        let a = try #require(await engine.ask("What's my credit score?", insights: insights, local: local))
        #expect(a.text == OutOfScope.creditScore.reply)
        #expect(a.provenance == .computed)
        #expect(a.sources.isEmpty && a.charts.isEmpty)
        #expect(engine.messages.last?.computedDirectly == true)
        #expect(engine.lastTrace.calls.isEmpty)
        #expect(engine.lastTrace.replaced == nil)
        #expect(engine.lastTrace.modelText == nil)
    }

    /// A request for a file goes to the export path, even when its wording ("send me", "tax-deductible") would
    /// otherwise be turned away as an action or a tax question.
    @Test func fileRequestsAreNotOutOfScope() async throws {
        for q in ["Send me my transactions as a CSV", "Export my tax-deductible spending as a CSV"] {
            let engine = AskEngine(apple: Self.noModel)
            let a = try #require(await engine.ask(q, insights: insights))
            #expect(!OutOfScope.allCases.map(\.reply).contains(a.text), "\(q)")
        }
    }

    @Test func aPlainChartRequestIsDrawnFromTheNumbers() async throws {
        let engine = AskEngine(apple: Apple())
        let a = try #require(await engine.ask("Chart my spending by month", insights: insights))
        #expect(a.provenance == .computed)
        #expect(a.text == "$200.00 in total. The largest was Nov at $100.00.")
        #expect(a.charts.count == 1)
        #expect(engine.messages.last?.computedDirectly == true)
    }

    @Test func aFileTheModelDidntMakeIsReadFromTheQuestion() async throws {
        let engine = AskEngine(apple: Apple { _, _ in "Sure, here's your file." })
        let a = try #require(await engine.ask("export my groceries as csv", insights: insights))
        #expect(a.provenance == .computed)
        #expect(a.text == "Here's a CSV file of 6 transactions in Groceries from all your history. They come to $322.00. Download it below.")
        #expect(a.exports.map(\.request.format) == [.csv])
        #expect(engine.messages.last?.exports?.count == 1)
    }

    @Test func appleIntelligenceAnswersFromItsTools() async throws {
        let engine = AskEngine(apple: Apple { _, call in
            await call(Self.lastMonthsIncome)
            return "You took in $3,000.00 in November."
        })
        let a = try #require(await engine.ask("How much did I earn last month?", insights: insights))
        #expect(a.provenance == .appleModel)
        #expect(a.text == "You took in $3,000.00 in November.")
        #expect(a.sources.count == 1)
        #expect(engine.messages.last?.answeredByApple == true)
        #expect(engine.messages.last?.computedDirectly == false)
    }

    @Test func aFullConversationStartsAgain() async throws {
        var sessions = 0
        let engine = AskEngine(apple: Apple { _, call in
            sessions += 1
            if sessions == 1 { throw AskModelError.contextFull }
            await call(Self.lastMonthsIncome)
            return "You took in $3,000.00 in November."
        })
        let a = try #require(await engine.ask("How much did I earn last month?", insights: insights))
        #expect(sessions == 2)
        #expect(a.provenance == .appleModel)
    }

    @Test func withoutAModelTheKeywordReadingAnswers() async throws {
        let engine = AskEngine(apple: Self.noModel)
        let a = try #require(await engine.ask("How much did I spend last month?", insights: insights))
        #expect(a.provenance == .fallback)
        #expect(a.text == "You spent $100.00 in November, across 3 purchases.")
        #expect(engine.messages.last?.computedDirectly == true)
    }

    @Test func withoutAModelAnUnreadableQuestionGetsTheHelpText() async throws {
        let engine = AskEngine(apple: Self.noModel)
        let a = try #require(await engine.ask("Zorp the flibbertigibbet", insights: insights))
        #expect(a.provenance == .unanswered(help: true))
        #expect(a.text == AskFallback.help)
        #expect(engine.messages.last?.unanswered == true)
    }

    @Test func aModelThatFailsLeavesTheQuestionUnanswered() async throws {
        let engine = AskEngine(apple: Apple { _, _ in throw CancellationError() })
        let a = try #require(await engine.ask("Zorp the flibbertigibbet", insights: insights))
        #expect(a.provenance == .unanswered(help: false))
        #expect(a.text == "I couldn't answer that just now. Try asking in a different way.")
    }

    @Test func thePersonsOwnModelAnswersFirst() async throws {
        let engine = AskEngine(apple: Apple())
        let local = Local(client: Script(call: Self.lastMonthsIncome, answer: "You took in $3,000.00 in November."))
        let a = try #require(await engine.ask("How much did I earn last month?", insights: insights, local: local))
        #expect(a.provenance == .localModel("gemma4:26b"))
        #expect(a.text == "You took in $3,000.00 in November.")
        #expect(a.note == nil)
        #expect(engine.messages.last?.answeredBy == "gemma4:26b")
    }

    @Test func whenTheirModelCantAnswerTheNoteSaysWhy() async throws {
        let engine = AskEngine(apple: Self.noModel)
        let local = Local(down: "Ollama isn't running", client: Script(answer: ""))
        let a = try #require(await engine.ask("How much did I spend last month?", insights: insights, local: local))
        #expect(a.provenance == .fallback)
        #expect(a.note == "Gemma couldn't answer: Ollama isn't running")
        #expect(engine.messages.last?.note == a.note)
    }

    @Test func aModelThatAnswersWithoutWordsGetsTheToolsSentence() async throws {
        let engine = AskEngine(apple: Self.noModel)
        let local = Local(client: Script(call: Self.lastMonthsIncome, answer: "- $3,000.00"))
        let a = try #require(await engine.ask("How much did I earn last month?", insights: insights, local: local))
        #expect(a.provenance == .localModel("gemma4:26b"))
        #expect(a.text == Self.incomeSentence)
    }

    /// A tool's error is never shown, not even for a reply too short for anything else to stand in: the answer is
    /// the one the same reply gets when no tool was called.
    @Test func aToolErrorNeverStandsInForAWordlessReply() async throws {
        let outOfRange = OllamaToolCall(name: "findTransactions", arguments: ["words": "coffee", "amount": .number(1e300)])
        for reply in ["Sorry.", "$0"] {
            let erred = try #require(await AskEngine(apple: Apple { _, call in await call(outOfRange); return reply })
                .ask("Find my coffee purchases", insights: insights))
            let quiet = try #require(await AskEngine(apple: Apple { _, _ in reply }).ask("Find my coffee purchases", insights: insights))
            #expect(!erred.text.contains("out of range"), "\(reply)")
            #expect(erred.text == quiet.text && erred.provenance == quiet.provenance, "\(reply)")
        }
    }

    /// An empty reply from Apple Intelligence is no answer, after a tool's error too: the keyword reading answers.
    @Test func anEmptyReplyIsNoAnswer() async throws {
        let outOfRange = OllamaToolCall(name: "findTransactions", arguments: ["words": "coffee", "amount": .number(1e300)])
        for call in [nil, outOfRange] {
            let engine = AskEngine(apple: Apple { _, run in if let call { await run(call) }; return " " })
            let a = try #require(await engine.ask("How much did I earn last month?", insights: insights))
            #expect(a.provenance == .fallback && a.text == Self.incomeSentence, "\(String(describing: call))")
        }
    }

    /// A reply with no words takes the sentence of the one tool that answered, a "nothing found" one included. Arithmetic
    /// is never that tool: a figure worked out with `calculate` stays as the model wrote it.
    @Test func aWordlessReplyTakesTheOneAnsweringToolsSentence() async throws {
        let data = AskToolsTests.data()
        let subscriptions = await AskTool.run("subscriptions", arguments: [:], data: data, context: AskContext())
        let yearly = await AskTool.run("calculate", arguments: ["expression": "15.99 * 12"], data: data, context: AskContext(),
                                       known: [1_599])
        #expect(yearly.detail == "15.99 * 12 = 191.88 (as money, $191.88)")
        #expect(AskEngine.repaired("$191.88", results: [subscriptions, yearly]) == "$191.88")
        #expect(AskEngine(apple: Self.noModel).checked("$191.88", results: [subscriptions, yearly], ownModel: true) == "$191.88")
        #expect(AskEngine.repaired("$191.88", results: [yearly]) == "$191.88")
        let nothingDue = await AskTool.run("recurring", arguments: [:], data: data,
                                             context: AskContext(question: "what's due in the next 1 day"))
        #expect(nothingDue.source == nil && !nothingDue.isError)
        #expect(AskEngine.repaired("None.", results: [nothingDue]) == "Nothing is due in the next 1 day.")
    }

    @Test func theirModelsMadeUpFigureIsNotShown() async throws {
        let engine = AskEngine(apple: Self.noModel)
        let local = Local(client: Script(answer: "You have $123.45 left."))
        let a = try #require(await engine.ask("How much did I spend last month?", insights: insights, local: local))
        #expect(a.provenance == .fallback)
        #expect(a.note == "Gemma's answer had figures that didn't come from your data, so it isn't shown.")
    }

    // MARK: The trace (for the Ask eval; the app never reads it)

    @Test func traceRecordsOwnModelCalls() async throws {
        let engine = AskEngine(apple: Self.noModel)
        let reply = "You took in $3,000.00 in November."
        let local = Local(client: Script(call: Self.lastMonthsIncome, answer: reply))
        _ = try #require(await engine.ask("How much did I earn last month?", insights: insights, local: local))
        #expect(engine.lastTrace.calls.map(\.tool) == ["income"])
        let call = try #require(engine.lastTrace.calls.first)
        #expect(call.figures.contains(300_000) && !call.refused && !call.skipped)
        #expect(call.arguments.contains("lastMonth"))
        #expect(engine.lastTrace.modelText == reply)
        #expect(engine.lastTrace.replaced == nil)
        #expect(engine.lastTrace.rounds == 2)
    }

    @Test func traceNotesMadeUpFigure() async throws {
        let engine = AskEngine(apple: Self.noModel)
        let local = Local(client: Script(call: Self.lastMonthsIncome, answer: "You have $123.45 left."))
        _ = await engine.ask("How much did I earn last month?", insights: insights, local: local)
        #expect(engine.lastTrace.replaced == .madeUpFigure)
        #expect(engine.lastTrace.modelText == "You have $123.45 left.")
    }

    @Test func traceNotesNoModelAnswer() async throws {
        let engine = AskEngine(apple: Self.noModel)
        let local = Local(client: Script(answer: ""))
        _ = await engine.ask("How much did I spend last month?", insights: insights, local: local)
        #expect(engine.lastTrace.replaced == .noModelAnswer)
    }

    @Test func traceRecordsFallbackResults() async throws {
        let engine = AskEngine(apple: Self.noModel)
        let local = Local(down: "Ollama isn't running", client: Script(answer: ""))
        let a = try #require(await engine.ask("What's my net worth?", insights: insights, local: local))
        #expect(a.provenance == .fallback)
        #expect(engine.lastTrace.replaced == .noModelAnswer)
        let calls = engine.lastTrace.calls
        #expect(!calls.isEmpty && calls.allSatisfy(\.fallback))
        #expect(calls.map(\.tool).contains("netWorth"))
    }

    @Test func traceStartsOverWithEachQuestion() async throws {
        let engine = AskEngine(apple: Self.noModel)
        let local = Local(client: Script(call: Self.lastMonthsIncome, answer: "You took in $3,000.00 in November."))
        _ = await engine.ask("How much did I earn last month?", insights: insights, local: local)
        _ = await engine.ask("hi", insights: insights, local: local)
        #expect(engine.lastTrace == AskTrace())
    }

    final class Offers: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [[String]] = []
        var value: [[String]] { lock.lock(); defer { lock.unlock() }; return items }
        func add(_ x: [String]) { lock.lock(); items.append(x); lock.unlock() }
    }

    /// Records the tools Ollama is offered.
    final class Spy: OllamaChatting, @unchecked Sendable {
        private let seen = Offers()
        var offered: [[String]] { seen.value }
        func reply(model: String, messages: [OllamaMessage], tools: [OllamaTool], options: OllamaClient.ChatOptions) async throws
            -> OllamaMessage {
            seen.add(tools.map(\.name))
            return OllamaMessage(role: .assistant, content: "Nothing to add.")
        }
    }

    @Test func onlyToolsLimitsWhatOllamaSees() async throws {
        let engine = AskEngine(apple: Self.noModel)
        engine.onlyTools = ["income"]
        let spy = Spy()
        _ = await engine.ask("How much did I earn last month?", insights: insights, local: Local(client: spy))
        #expect(spy.offered.first == ["income"])
    }

    @Test func withoutOnlyToolsOllamaSeesEveryTool() async throws {
        let engine = AskEngine(apple: Self.noModel)
        let spy = Spy()
        _ = await engine.ask("How much did I earn last month?", insights: insights, local: Local(client: spy))
        #expect(spy.offered.first == AskTool.all.map(\.name))
    }

    // MARK: The chat so far

    /// Apple Intelligence starts a new session after six exchanges, so its window never fills.
    @Test func aSessionLastsSixExchanges() async {
        var sessions = 0
        let engine = AskEngine(apple: AskInstructionsTests.Heard { _ in sessions += 1 })
        for _ in 1...6 { _ = await engine.ask("How much did I earn last month?", insights: insights) }
        #expect(sessions == 1)
        _ = await engine.ask("How much did I earn last month?", insights: insights)
        #expect(sessions == 2)
    }

    /// A chat cleared while a question is being answered keeps nothing of it: not its figures, not its dates.
    @Test func aChatClearedWhileAnsweringStartsClean() async throws {
        final class Holder { var engine: AskEngine?; var resets = 1 }
        let holder = Holder()
        let thisMonth = OllamaToolCall(name: "income", arguments: ["period": "thisMonth", "per": "total"])
        func model() -> Apple {
            Apple { prompt, call in
                if prompt == "and income?" { await call(thisMonth); return "Done." }
                await call(Self.lastMonthsIncome)
                if holder.resets > 0 { holder.resets -= 1; holder.engine?.reset() }
                return "You took in $3,000.00 in November."
            }
        }
        let engine = AskEngine(apple: model())
        holder.engine = engine
        defer { holder.engine = nil }
        _ = await engine.ask("How much did I earn last month?", insights: insights)
        #expect(engine.messages.isEmpty)
        #expect(engine.checked("That's the $2,900.00 left over.", results: []) == nil)
        // A follow-up in the new chat reads as it would in a chat of its own: it doesn't take November's dates.
        let cleared = try #require(await engine.ask("and income?", insights: insights))
        let fresh = try #require(await AskEngine(apple: model()).ask("and income?", insights: insights))
        #expect(cleared.sources == fresh.sources)
    }

    /// Apple Intelligence that keeps what each session it opens was asked, one list per session. `reply` gets the
    /// session's number, from 0.
    struct Sessions: AskAppleModel {
        final class Asked { var lists: [[String]] = [] }
        let asked = Asked()
        var reply: @MainActor (_ session: Int, _ prompt: String) async throws -> Void = { _, _ in }
        var isAvailable: Bool { true }

        func session(instructions: String, run: @escaping AskToolRunner) -> any AskAppleSession {
            asked.lists.append([])
            let asked = asked, n = asked.lists.count - 1, reply = reply
            return Apple { prompt, call in
                asked.lists[n].append(prompt)
                try await reply(n, prompt)
                await call(AskEngineTests.lastMonthsIncome)
                return "You took in $3,000.00 in November."
            }.session(instructions: instructions, run: run)
        }
    }

    /// A chat cleared while the person's own model works, which then fails, gives Apple Intelligence nothing to answer:
    /// no session is left holding the cleared question, and the new chat's first question starts its own.
    @Test func aChatClearedBeforeAppleIntelligencesTurnLeavesItNoSession() async throws {
        final class Holder { var engine: AskEngine? }
        let holder = Holder()
        let apple = Sessions()
        let engine = AskEngine(apple: apple)
        holder.engine = engine
        defer { holder.engine = nil }
        let local = Local(down: "Ollama stopped", client: Script(answer: ""), loading: { holder.engine?.reset() })
        _ = await engine.ask("How much did I earn last month?", insights: insights, local: local)
        #expect(engine.messages.isEmpty)
        #expect(apple.asked.lists.isEmpty)
        _ = await engine.ask("How much did I spend last month?", insights: insights)
        #expect(apple.asked.lists == [["How much did I spend last month?"]])
    }

    /// A conversation too long for the model's window starts again in a new session, which answers. A chat cleared
    /// while the full one answered starts none: the next chat's first question opens its own.
    @Test func aFullSessionStartsAgainUnlessTheChatWasCleared() async throws {
        let full = Sessions { n, _ in if n == 0 { throw AskModelError.contextFull } }
        let answered = try #require(await AskEngine(apple: full).ask("How much did I earn last month?", insights: insights))
        #expect(answered.provenance == .appleModel)
        #expect(full.asked.lists == [["How much did I earn last month?"], ["How much did I earn last month?"]])

        final class Holder { var engine: AskEngine? }
        let holder = Holder()
        let cleared = Sessions { n, _ in
            if n == 0 { holder.engine?.reset(); throw AskModelError.contextFull }
        }
        let engine = AskEngine(apple: cleared)
        holder.engine = engine
        defer { holder.engine = nil }
        _ = await engine.ask("How much did I earn last month?", insights: insights)
        #expect(engine.messages.isEmpty)
        #expect(cleared.asked.lists == [["How much did I earn last month?"]])
        _ = await engine.ask("How much did I spend last month?", insights: insights)
        #expect(cleared.asked.lists.last == ["How much did I spend last month?"])
    }

    /// Where a chat is saved: keeps every save.
    final class Saved: AskChatSaving {
        var chats: [SavedChat<AskMessage>] = []
        func save(_ chat: SavedChat<AskMessage>) { chats.append(chat) }
    }

    /// A question stopped while the person's own model loads (Esc in `finances`) stays in the chat, marked stopped,
    /// with no answer or note. Nothing else answers it (Apple Intelligence here must not be asked), nothing is saved,
    /// and the next question is answered as usual and saved without it.
    @Test func aStoppedQuestionStaysUnansweredAndIsntSaved() async throws {
        let engine = AskEngine(apple: Apple())
        let saved = Saved()
        let answers = Script(call: Self.lastMonthsIncome, answer: "You took in $3,000.00 in November.")
        let stopping = Local(client: answers, loading: { withUnsafeCurrentTask { $0?.cancel() } })
        let insights = insights
        let stopped = await Task {
            await engine.ask("How much did I earn last month?", insights: insights, local: stopping, history: saved)
        }.value
        #expect(stopped == nil)
        let m = try #require(engine.messages.last)
        #expect(m.stopped)
        #expect(!m.pending)
        #expect(m.answer.isEmpty)
        #expect(m.note == nil)
        #expect(!engine.thinking)
        #expect(saved.chats.isEmpty)

        let next = try #require(await engine.ask("How much did I earn last month?", insights: insights,
                                                 local: Local(client: answers), history: saved))
        #expect(next.provenance == .localModel("gemma4:26b"))
        #expect(engine.messages.count == 2)
        #expect(saved.chats.last?.messages.map(\.stopped) == [false])
    }

    /// A short follow-up keeps the dates of the answer before it.
    @Test func aFollowUpKeepsTheLastDates() async throws {
        let engine = AskEngine(apple: Self.noModel)
        _ = await engine.ask("How much did I spend last month?", insights: insights)
        let a = try #require(await engine.ask("what about groceries?", insights: insights))
        #expect(a.text == "You spent $60.00 on groceries in November, in one purchase.")
    }

    /// A model hears an earlier search as its count and total, never the purchases it listed.
    @Test func theRecapOfASearchLeavesOutThePurchases() async throws {
        let engine = AskEngine(apple: Self.noModel)
        let a = try #require(await engine.ask("Show transactions at whole foods", insights: insights))
        #expect(a.text.contains("- Dec 2 Whole Foods $40.00"))
        #expect(a.recap == "I found 3 transactions for whole foods in all your history, $120.00 in all.")
        #expect(engine.messages.last?.recap == a.recap)
    }

    /// "Yes" answers the model's question when the last answer asked one; otherwise it's small talk.
    @Test func yesAnswersAQuestion() async throws {
        let asking = AskEngine(apple: Apple { prompt, call in
            await call(Self.lastMonthsIncome)
            return prompt == "yes" ? "You took in $3,000.00 in November." : "You took in $3,000.00. Want it by month?"
        })
        _ = await asking.ask("How much did I earn last month?", insights: insights)
        #expect(try #require(await asking.ask("yes", insights: insights)).provenance == .appleModel)

        let telling = AskEngine(apple: Apple { _, call in
            await call(Self.lastMonthsIncome)
            return "You took in $3,000.00 in November."
        })
        _ = await telling.ask("How much did I earn last month?", insights: insights)
        #expect(try #require(await telling.ask("yes", insights: insights)).provenance == .smallTalk)
    }

    // MARK: Figures must come from the tools

    @Test func checkedKeepsAnAnswerWhoseFiguresCameFromTheTools() {
        let engine = AskEngine(apple: Self.noModel)
        let income = AskToolsTests.data().income(period: "lastMonth")
        #expect(engine.checked("You took in $3,000.00 in November and kept $2,900.00.", results: [income])
            == "You took in $3,000.00 in November and kept $2,900.00.")
    }

    @Test func checkedRefusesAFigureNoToolGave() {
        let engine = AskEngine(apple: Self.noModel)
        let income = AskToolsTests.data().income(period: "lastMonth")
        // The tool's own sentence stands in for the model's words.
        #expect(engine.checked("You took in $3,500.00 in November.", results: [income]) == Self.incomeSentence)
        // With no tool to stand in, nothing is shown.
        #expect(engine.checked("You took in $3,500.00 in November.", results: []) == nil)
    }

    // MARK: The answer must state the figure it asked for

    /// Asks for `income` (last month, figure `figure`), then gives each answer in turn; keeps the messages it saw.
    final class Answers: OllamaChatting, @unchecked Sendable {
        let figure: String?
        let answers: [String]
        private let lock = NSLock()
        private var seen: [[OllamaMessage]] = []
        private var given = 0

        init(figure: String?, _ answers: [String]) { self.figure = figure; self.answers = answers }

        var userMessages: [String] { lock.withLock { (seen.last ?? []).filter { $0.role == .user }.map(\.content) } }

        func reply(model: String, messages: [OllamaMessage], tools: [OllamaTool], options: OllamaClient.ChatOptions) async throws
            -> OllamaMessage {
            lock.withLock { seen.append(messages) }
            if !messages.contains(where: { $0.role == .tool }) {
                var args: [String: JSONValue] = ["period": "lastMonth", "per": "total"]
                if let figure { args["figure"] = .string(figure) }
                return OllamaMessage(role: .assistant, content: "", toolCalls: [OllamaToolCall(name: "income", arguments: .object(args))])
            }
            let n = lock.withLock { () -> Int in defer { given += 1 }; return given }
            return OllamaMessage(role: .assistant, content: answers[min(n, answers.count - 1)])
        }
    }

    static func result(_ headline: AskHeadline?, sentence: String = "A sentence.", detail: String = "A detail.") -> AskResult {
        var r = AskResult(tool: "t", source: AskSource(icon: "x", title: "T", detail: "d"), detail: detail, sentence: sentence)
        r.headline = headline
        return r
    }

    @Test func answerWithoutHeadlineIsReplaced() async throws {
        let engine = AskEngine(apple: Self.noModel)
        // $100.00 is a real figure from the tool, but the figure asked for was what came in ($3,000.00).
        let local = Local(client: Answers(figure: "in", ["You spent $100.00 in November."]))
        let a = try #require(await engine.ask("How much did I earn last month?", insights: insights, local: local))
        #expect(a.text == "$3,000.00 came in. " + Self.incomeSentence, "\(a.text)")
        #expect(engine.lastTrace.replaced == .headlineMissing)
        #expect(engine.lastTrace.modelText == "You spent $100.00 in November.")
    }

    @Test func ollamaGetsOneHeadlineCorrection() async throws {
        let engine = AskEngine(apple: Self.noModel)
        let client = Answers(figure: "in", ["You spent $100.00 in November.", "You took in $3,000.00 in November."])
        let local = Local(client: client)
        let a = try #require(await engine.ask("How much did I earn last month?", insights: insights, local: local))
        #expect(a.text == "You took in $3,000.00 in November.")
        #expect(engine.lastTrace.replaced == nil)
        #expect(engine.lastTrace.rounds == 3)
        let asked = OllamaAsk.missedHeadline([.money(300_000, "came in")])
        #expect(asked == "Your answer leaves out the figure you asked for: $3,000.00 (came in).")
        #expect(client.userMessages.filter { $0 == asked }.count == 1)
    }

    @Test func zeroAndNegativeHeadlinesMatch() {
        let engine = AskEngine(apple: Self.noModel)
        let zero = Self.result(.money(0, "spent"), sentence: "$0.00 spent. You spent nothing.")
        #expect(AnswerCheck.mentions("You spent $0.", .money(0, "spent")))
        #expect(AnswerCheck.mentions("You spent $0.00.", .money(0, "spent")))
        #expect(!AnswerCheck.mentions("You spent nothing.", .money(0, "spent")))
        #expect(engine.checked("You spent $0.", results: [zero], ownModel: true) == "You spent $0.")
        #expect(engine.checked("You spent nothing.", results: [zero], ownModel: true) == zero.sentence)
        // overUnder is stored as an amount; its label says over or under.
        let under = Self.result(.money(4_000, "under plan"), sentence: "$40.00 under plan.")
        #expect(engine.checked("You're $40 under plan.", results: [under], ownModel: true) == "You're $40 under plan.")
        // A change that fell is stored negative, and "$40" matches it.
        let fell = Self.result(.money(-4_000, "change in net worth"), sentence: "$40.00 change in net worth.")
        #expect(AnswerCheck.mentions("Your net worth fell by $40.", .money(-4_000, "change in net worth")))
        #expect(engine.checked("Your net worth fell by $40.", results: [fell], ownModel: true) == "Your net worth fell by $40.")
    }

    @Test func countHeadlineMatchesDigitsOrWords() {
        let three = AskHeadline.count(3, "purchases")
        #expect(AnswerCheck.mentions("You made 3 purchases.", three))
        #expect(AnswerCheck.mentions("You made three purchases.", three))
        #expect(AnswerCheck.mentions("Three purchases.", three))
        #expect(!AnswerCheck.mentions("You made 13 purchases.", three))
        #expect(!AnswerCheck.mentions("You made 30 purchases.", three))
        #expect(!AnswerCheck.mentions("You made 3.5 purchases.", three))
        #expect(!AnswerCheck.mentions("You spent $3.", three))
        #expect(AnswerCheck.mentions("There were twelve of them.", .count(12, "x")))
        #expect(!AnswerCheck.mentions("There were twelve of them.", .count(21, "x")))
        #expect(AnswerCheck.mentions("There were 1,234 of them.", .count(1_234, "x")))
        #expect(!AnswerCheck.mentions("Someone paid.", .count(1, "x")))
    }

    @Test func missingFigureLeavesAnswerAlone() async throws {
        let engine = AskEngine(apple: Self.noModel)
        let client = Answers(figure: nil, ["You took in $3,000.00 in November."])
        let a = try #require(await engine.ask("How much did I earn last month?", insights: insights, local: Local(client: client)))
        #expect(a.text == "You took in $3,000.00 in November.")
        #expect(engine.lastTrace.replaced == nil)
        #expect(engine.lastTrace.rounds == 2)
    }

    @Test func theQuestionsAmountsAndExactArithmeticAreKept() {
        let engine = AskEngine(apple: Self.noModel)
        let budget = Self.result(.money(78_772, "free to spend"), sentence: "$787.72 free to spend.", detail: "Free to spend: $787.72.")
        let text = "$787.72 free to spend, so after the $600 couch you'd have $187.72 left"
        #expect(engine.check(text, results: [budget], ownModel: true, question: "Can I afford a $600 couch?").text == text)
        #expect(engine.check(text, results: [budget], ownModel: true).replaced == .madeUpFigure)
        // The question's amount is not remembered for the next question.
        #expect(engine.check("$787.72 free to spend, and $600 more.", results: [budget], ownModel: true).replaced == .madeUpFigure)
    }

    /// Exact arithmetic draws on this question's figures only; the chat's earlier figures match directly, nothing more.
    @Test func arithmeticUsesThisQuestionsFiguresOnly() {
        let engine = AskEngine(apple: Self.noModel)
        engine.knownFigures = [15_49, 10_99]
        let spent = Self.result(.money(50_00, "spent so far"), sentence: "$50.00 spent so far.", detail: "Spent $50.00.")
        let text = "You spent $50.00, and $26.48 is those two services together."
        #expect(engine.check(text, results: [spent], ownModel: true).replaced == .madeUpFigure)
        // An earlier figure alone is still fine.
        #expect(engine.check("You spent $50.00, like the $15.49 before.", results: [spent], ownModel: true).text != nil)
        #expect(engine.check("You spent $50.00, like the $15.49 before.", results: [spent], ownModel: true).replaced == nil)
        // The same two figures in this question's results make the sum fine.
        let both = Self.result(.money(50_00, "spent so far"), sentence: "$50.00 spent so far.", detail: "Spent $50.00. $15.49 and $10.99.")
        #expect(engine.check(text, results: [both], ownModel: true).text == text)
    }

    /// With no tool run, the question's own amounts are not known: a made-up answer to "Can I afford a $600 couch?".
    @Test func theQuestionsAmountsNeedAToolToHaveRun() {
        let engine = AskEngine(apple: Self.noModel)
        let r = engine.check("Yes, you can afford the $600 couch.", results: [], ownModel: true, question: "Can I afford a $600 couch?")
        #expect(r.text == nil && r.replaced == .madeUpFigure, "\(String(describing: r))")
    }

    @Test func sameToolWithAndWithoutAHeadlineIsShownOnceLedByTheHeadline() {
        let engine = AskEngine(apple: Self.noModel)
        var led = Self.result(.money(10_000, "spent so far"), sentence: "$100.00 spent so far. Body.")
        led.body = "Body."
        let plain = Self.result(nil, sentence: "Body.")
        #expect(AskEngine.replacement([led, plain]) == "$100.00 spent so far. Body.")
        #expect(AskEngine.replacement([plain, led]) == "$100.00 spent so far. Body.")
        _ = engine
    }

    @Test func anyOneHeadlineIsEnough() {
        let engine = AskEngine(apple: Self.noModel)
        let a = Self.result(.money(300_000, "came in"), sentence: "$3,000.00 came in.")
        let b = Self.result(.money(10_000, "spent"), sentence: "$100.00 spent.", detail: "Spent $100.00.")
        let text = "You spent $100.00."
        #expect(engine.checked(text, results: [a, b], ownModel: true) == text)
        #expect(engine.checked(text, results: [a, b]) == text)
        #expect(engine.checked("Nothing to report.", results: [a, b]) == "$3,000.00 came in.\n$100.00 spent.")
    }

    // MARK: The tools' sentences, when the model's words aren't shown

    /// The model asked the budget tool for the plan, then for what's free: one sentence, led by what's free.
    @Test func sameToolTwiceIsShownOnceLedByTheFirstFigureInItsList() {
        let engine = AskEngine(apple: Self.noModel)
        let data = AskData(insights: insights)
        let plan = data.budgetStatus(month: "thisMonth", figure: "plan")
        let free = data.budgetStatus(month: "thisMonth", figure: "free")
        for results in [[plan, free], [free, plan]] {
            for text in ["Nothing to report.", "You'll have $4.00 left."] {
                let shown = engine.check(text, results: results, ownModel: true, question: "Can I afford a $600 couch?")
                #expect(shown.text?.hasPrefix("$395.99 more than is free to spend. ") == true, "\(shown.text ?? "nil")")
                #expect(shown.text?.components(separatedBy: "For December 2026").count == 2, "\(shown.text ?? "nil")")
                #expect(shown.text?.contains("planned for the month") == false, "\(shown.text ?? "nil")")
            }
        }
    }

    @Test func identicalSentencesAreShownOnce() {
        let engine = AskEngine(apple: Self.noModel)
        let data = AskData(insights: insights)
        let a = data.cashFlow(months: 3, figure: "leftAverage")
        let b = data.cashFlow(months: 3, figure: "leftAverage")
        #expect(a.sentence == b.sentence)
        let shown = engine.check("Nothing to report.", results: [a, b], ownModel: true)
        #expect(shown.text == a.sentence)
        // Made-up figure branch too.
        #expect(engine.check("You have $1,234.56.", results: [a, b], ownModel: true).text == a.sentence)
    }

    @Test func differentToolsKeepCallOrder() {
        let engine = AskEngine(apple: Self.noModel)
        let data = AskData(insights: insights)
        let budget = data.budgetStatus(month: "thisMonth", figure: "spent")
        let flow = data.cashFlow(months: 3, figure: "")
        #expect(engine.check("Nothing.", results: [budget, flow], ownModel: true).text == budget.sentence + "\n" + flow.sentence)
        #expect(engine.check("Nothing.", results: [flow, budget], ownModel: true).text == flow.sentence + "\n" + budget.sentence)
    }

    @Test func budgetSentenceAlwaysSaysWhatIsFree() {
        let data = AskData(insights: insights)
        let r = data.budgetStatus(month: "thisMonth", figure: "plan")
        #expect(r.sentence.hasPrefix("$700.00 planned for the month. "), "\(r.sentence)")
        #expect(r.body?.hasPrefix("For December 2026 you've spent $80.00 of your $700.00 plan, with $395.99 more than is free to spend, and are over pace.") == true,
                "\(r.body ?? "nil")")
        #expect(!(r.body ?? "").contains("-$"))
        #expect(r.source?.figures.contains(-39_599) == true)
        // With no figure chosen there is no lead, and the sentence says the same.
        let plain = data.budgetStatus(month: "thisMonth")
        #expect(plain.sentence == r.body && plain.body == nil)
    }

    @Test func replacementOrderFollowsTheToolsFigureList() {
        func r(_ figure: String, _ h: AskHeadline) -> AskResult {
            var x = Self.result(h, sentence: "\(h.phrase). Body.")
            x.tool = "budgetStatus"; x.body = "Body."; x.figure = figure
            return x
        }
        let engine = AskEngine(apple: Self.noModel)
        let overUnder = r("overUnder", .money(5_000, "over plan"))
        let spent = r("spent", .money(10_000, "spent so far"))
        #expect(engine.check("Nothing.", results: [overUnder, spent], ownModel: true).text == "$100.00 spent so far. Body.")
    }

    @Test func refusedAndHeadlinelessResultsAddNoHeadline() {
        let engine = AskEngine(apple: Self.noModel)
        var refused = Self.result(.money(999, "spent"), detail: "Error: nope")
        refused.sentence = "Refused."
        let plain = Self.result(nil, sentence: "$100.00 spent.", detail: "Spent $100.00.")
        #expect(engine.checked("You spent $100.00.", results: [refused, plain]) == "You spent $100.00.")
    }

    @Test func madeUpFigureStillWinsOverMissingHeadline() async throws {
        let engine = AskEngine(apple: Self.noModel)
        let local = Local(client: Answers(figure: "in", ["You have $123.45 left."]))
        _ = await engine.ask("How much did I earn last month?", insights: insights, local: local)
        #expect(engine.lastTrace.replaced == .madeUpFigure)
    }

    // MARK: calculate's figure is not a headline

    /// Looks up income, then does the arithmetic, then answers; keeps every message it was shown.
    final class Steps: OllamaChatting, @unchecked Sendable {
        let calls: [OllamaToolCall]
        let answer: String
        private let lock = NSLock()
        private var seen: [OllamaMessage] = []

        init(_ calls: [OllamaToolCall], answer: String) { self.calls = calls; self.answer = answer }

        var userMessages: [String] { lock.withLock { seen.filter { $0.role == .user }.map(\.content) } }

        func reply(model: String, messages: [OllamaMessage], tools: [OllamaTool], options: OllamaClient.ChatOptions) async throws
            -> OllamaMessage {
            lock.withLock { seen = messages }
            let done = messages.filter { $0.role == .assistant && $0.toolCalls != nil }.count
            if done < calls.count { return OllamaMessage(role: .assistant, content: "", toolCalls: [calls[done]]) }
            return OllamaMessage(role: .assistant, content: answer)
        }
    }

    /// "You save 96.7% of your income" is a percent: it is shown as written, with no correction asking for dollars.
    @Test func aPercentFromCalculateIsShownAsWritten() async throws {
        let engine = AskEngine(apple: Self.noModel)
        let steps = Steps([Self.lastMonthsIncome, OllamaToolCall(name: "calculate", arguments: ["expression": "2900 / 3000 * 100"])],
                          answer: "You save 96.7% of your income.")
        let a = try #require(await engine.ask("What share of my income do I save?", insights: insights, local: Local(client: steps)))
        #expect(a.text == "You save 96.7% of your income.", "\(a.text)")
        #expect(engine.lastTrace.replaced == nil)
        #expect(engine.lastTrace.rounds == 3)
        #expect(steps.userMessages == ["What share of my income do I save?"], "\(steps.userMessages)")
        #expect(engine.lastTrace.calls.map(\.tool) == ["income", "calculate"] && engine.lastTrace.calls.allSatisfy { !$0.refused })
    }

    // MARK: What the trace says was replaced

    /// A guess about which places count is shown in the tools' own words, and a combined answer gets a caveat added
    /// after the model's words. Neither is a made-up figure, so the trace records no replacement.
    @Test func aPassThroughOrAnAddedCaveatIsNotAMadeUpFigure() async throws {
        let bottle = OllamaToolCall(name: "spending", arguments: ["what": "Blue Bottle", "period": "thisYear", "per": "total"])
        let engine = AskEngine(apple: Self.noModel)
        let guess = Steps([bottle], answer: "You spent $55.00 at Blue Bottle.")
        let a = try #require(await engine.ask("How much did I spend at Blue Bottle this year?", insights: insights, local: Local(client: guess)))
        #expect(a.text.hasPrefix("I can't be sure I found every Blue Bottle purchase."), "\(a.text)")
        #expect(engine.lastTrace.replaced == nil, "\(String(describing: engine.lastTrace.replaced))")

        let both = Steps([bottle, Self.lastMonthsIncome], answer: "You spent $55.00 at Blue Bottle and took in $3,000.00 in November.")
        let b = try #require(await engine.ask("How much at Blue Bottle this year, and what I earned last month?", insights: insights, local: Local(client: both)))
        #expect(b.text.hasPrefix("You spent $55.00 at Blue Bottle and took in $3,000.00 in November.\nWhich places count as Blue Bottle is my best guess."), "\(b.text)")
        #expect(engine.lastTrace.replaced == nil, "\(String(describing: engine.lastTrace.replaced))")

        // A made-up figure is still recorded as one.
        let made = Steps([Self.lastMonthsIncome], answer: "You took in $3,500.00 in November.")
        _ = await engine.ask("How much did I earn last month?", insights: insights, local: Local(client: made))
        #expect(engine.lastTrace.replaced == .madeUpFigure)
    }

    // MARK: A guess stays a guess

    static func blueBottleGuess() async -> AskResult {
        await AskToolsTests.data().spending(what: "Blue Bottle", context: AskContext(range: DayRange(DayKey(2026, 10, 1), DayKey(2026, 12, 6))))
    }

    static let blueBottleSentence = "I can't be sure I found every Blue Bottle purchase. Here's what you spent in the last 67 days "
        + "at the place I matched to Blue Bottle:\n- Blue Bottle: $55.00\nReview the list to make it exact."

    /// A guessed place list is shown in the tool's own words, whatever the model wrote, figures right or not.
    @Test func aGuessedListReplacesTheModelsWords() async {
        let engine = AskEngine(apple: Self.noModel)
        let guess = await Self.blueBottleGuess()
        #expect(guess.verbatim && guess.guess == "Blue Bottle")
        #expect(engine.checked("You spent $55.00 on Blue Bottle.", results: [guess]) == Self.blueBottleSentence)
        // With another tool's figures too, Apple Intelligence's words still give way to every tool's sentence.
        let income = AskToolsTests.data().income(period: "lastMonth")
        #expect(engine.checked("You spent $55.00 at Blue Bottle and took in $3,000.00.", results: [guess, income])
            == Self.blueBottleSentence + "\n" + Self.incomeSentence)
        // The person's own model, with nothing else to combine, gets the tool's sentence too.
        #expect(engine.checked("You spent $55.00 on Blue Bottle.", results: [guess], ownModel: true) == Self.blueBottleSentence)
    }

    /// The person's own model may combine a guess with other figures; its words are kept and the guess is named.
    @Test func theirModelsCombinedAnswerSaysWhatIsAGuess() async {
        let engine = AskEngine(apple: Self.noModel)
        let guess = await Self.blueBottleGuess()
        let income = AskToolsTests.data().income(period: "lastMonth")
        let text = "You spent $55.00 at Blue Bottle and took in $3,000.00 in November."
        #expect(engine.checked(text, results: [guess, income], ownModel: true)
            == text + "\nWhich places count as Blue Bottle is my best guess. Review the list below to make it exact.")
        // One figure no tool gave, and only the tools' sentences are shown.
        #expect(engine.checked("You spent $56.00 at Blue Bottle and took in $3,000.00.", results: [guess, income], ownModel: true)
            == Self.blueBottleSentence + "\n" + Self.incomeSentence)
    }

    // MARK: How figures are matched

    /// A figure said to the dollar may round, one in thousands may round to the thousand; anything else must match.
    @Test func checkedAllowsTheRoundingPeopleUse() {
        let engine = AskEngine(apple: Self.noModel)
        let income = AskToolsTests.data().income(period: "lastMonth")
        for text in ["You took in $3,000 in November.", "You took in $3K in November.", "You took in $3,000.00 in November."] {
            #expect(engine.checked(text, results: [income]) == text)
        }
        for text in ["You took in $3,001 in November.", "You took in $3,000.50 in November."] {
            #expect(engine.checked(text, results: [income]) == Self.incomeSentence, "\(text)")
        }
        // A figure with cents, $2,933.33 a month left over, may be said to the dollar or in thousands.
        let flow = AskToolsTests.data().cashFlow(months: 3)
        #expect(flow.detail.contains("$2,933.33"))
        for text in ["You kept $2,933 a month.", "You kept $2.9K a month."] {
            #expect(engine.checked(text, results: [flow]) == text, "\(text)")
        }
        for text in ["You kept $2,935 a month.", "You kept $2,933.30 a month."] {
            #expect(engine.checked(text, results: [flow]) == flow.sentence, "\(text)")
        }
    }

    /// Today the check reads amounts without their sign or the words around them: the tool said $2,900.00 was left
    /// over, and an answer saying $2,900.00 short passes. This pins that gap so closing it is a deliberate change.
    @Test func checkedDoesNotReadSigns() {
        let engine = AskEngine(apple: Self.noModel)
        let income = AskToolsTests.data().income(period: "lastMonth")
        #expect(income.detail.contains("left over +$2,900.00"))
        for text in ["You ended November -$2,900.00.", "You were $2,900.00 short in November."] {
            #expect(engine.checked(text, results: [income]) == text)
        }
    }

    @Test func appleIntelligenceCantShowAFigureNoToolGave() async throws {
        let engine = AskEngine(apple: Apple { _, call in
            await call(Self.lastMonthsIncome)
            return "You took in $3,500.00 in November."
        })
        let a = try #require(await engine.ask("How much did I earn last month?", insights: insights))
        #expect(a.provenance == .appleModel)
        #expect(a.text == Self.incomeSentence)
    }

    @Test func aFigureFromEarlierInTheChatMayBeRepeated() async throws {
        let engine = AskEngine(apple: Apple { _, call in
            await call(Self.lastMonthsIncome)
            return "You took in $3,000.00 in November."
        })
        _ = await engine.ask("How much did I earn last month?", insights: insights)
        #expect(engine.checked("That's the $2,900.00 left over.", results: []) == "That's the $2,900.00 left over.")
        engine.reset()
        #expect(engine.checked("That's the $2,900.00 left over.", results: []) == nil)
    }
}

/// What Siri says for an Ask answer.
@Suite("Ask through Siri")
@MainActor
struct AskSiriTests {
    @Test func aFileIsNeverOfferedThroughSiri() async throws {
        let engine = AskEngine(apple: AskEngineTests.noModel)
        let answer = try #require(await engine.ask("export my groceries as csv", insights: CLIQueriesTests.insights()))
        #expect(!answer.exports.isEmpty)
        #expect(AskAnswer.spoken(answer)
            == "I can't give you a file through Siri. Ask for it in Finances, and it'll be there to save or share.")
    }

    @Test func aListIsSaidAsOneSentence() {
        let answer = AskAnswer(text: "2 payments are due:\n- Rent $1,850.00 on Dec 10\n- Netflix $15.49 on Dec 12\nThat's all.",
                               provenance: .fallback)
        #expect(AskAnswer.spoken(answer) == "2 payments are due: Rent $1,850.00 on Dec 10; Netflix $15.49 on Dec 12. That's all.")
    }

    /// Siri shows no questions to tap, so its help says what Finances can answer and points at none. The app's
    /// help, shown above its questions, is unchanged.
    @Test func siriHelpPointsAtNoQuestions() async throws {
        let engine = AskEngine(apple: AskEngineTests.noModel)
        let unanswered = try #require(await engine.ask("Zorp the flibbertigibbet", insights: CLIQueriesTests.insights()))
        #expect(unanswered.text == "I can answer questions about spending, income, upcoming bills, your budget, net worth and "
            + "balances. Try one of the questions below.")
        #expect(AskAnswer.spoken(unanswered)
            == "I can answer questions about spending, income, upcoming bills, your budget, net worth and balances.")
        let help = try #require(await engine.ask("What can you do?", insights: CLIQueriesTests.insights()))
        #expect(help.text.hasSuffix(" Try one of these:") && !help.followUps.isEmpty)
        #expect(AskAnswer.spoken(help) == "I can answer questions about your spending, budget, upcoming bills, balances and net "
            + "worth, and draw charts of them.")
    }

    /// Siri and `finances ask` show no list of places under a guess, so it says where the places are chosen instead of
    /// pointing at a list to review. The app shows its own words, with the list under them.
    @Test func aGuessPointsAtNoList() async throws {
        let guess = AskAnswer(text: AskEngineTests.blueBottleSentence, provenance: .appleModel)
        #expect(AskAnswer.spoken(guess) == "I can't be sure I found every Blue Bottle purchase. Here's what you spent in the "
            + "last 67 days at the place I matched to Blue Bottle: Blue Bottle: $55.00. You can choose the places that count in Finances.")
        // Spending On says the tool's result the same way.
        #expect(await AskEngineTests.blueBottleGuess().spoken == AskAnswer.spoken(guess))
        #expect(CLIAnswer(question: "Blue Bottle?", answer: guess, demo: false)?.answer
            == AskEngineTests.blueBottleSentence.replacingOccurrences(of: "Review the list to make it exact.",
                                                                      with: "You can choose the places that count in Finances."))
        // Every answer that guesses which places count, alone: spending and monthly totals with places and with none, and
        // the person's own model naming its guess beside another tool.
        let data = AskToolsTests.data()
        let guesses = [await AskEngineTests.blueBottleGuess(), await data.spending(what: "tea", period: "lastMonth"),
                       await data.monthlyTotals(what: "Blue Bottle", months: 3), await data.monthlyTotals(what: "tea", months: 3)]
        let income = data.income(period: "lastMonth")
        let named = try #require(AskEngine(apple: AskEngineTests.noModel).checked(
            "You spent $55.00 at Blue Bottle and took in $3,000.00 in November.", results: [guesses[0], income], ownModel: true))
        #expect(guesses.allSatisfy { $0.guess != nil })
        for text in guesses.map(\.sentence) + [named] {
            let alone = AskAnswer(text: text, provenance: .localModel("gemma4:26b")).textAlone
            #expect(alone.contains(AskAnswer.choosePlaces) && !AskResult.pointers.contains { alone.contains($0) }, "\(alone)")
        }
        // A model's own sentence about a list is its own: never rewritten.
        let own = "Review the list of subscriptions above."
        #expect(AskAnswer(text: own, provenance: .appleModel).textAlone == own)
        // `finances ask` shows no questions to tap after its help either.
        let help = try #require(await AskEngine(apple: AskEngineTests.noModel).ask("Zorp the flibbertigibbet", insights: CLIQueriesTests.insights()))
        #expect(CLIAnswer(question: "Zorp the flibbertigibbet", answer: help, demo: false)?.answer
            == "I can answer questions about spending, income, upcoming bills, your budget, net worth and balances.")
    }

    @Test func noAnswerSaysSo() {
        #expect(AskAnswer.spoken(nil) == "I couldn't answer that. Try asking in a different way.")
        #expect(AskAnswer.spoken(AskAnswer(text: " ", provenance: .unanswered(help: false)))
            == "I couldn't answer that. Try asking in a different way.")
    }
}
