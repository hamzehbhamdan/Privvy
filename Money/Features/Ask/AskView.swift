import FoundationModels
import MoneyCore
import SwiftUI

/// One question and its answer in the transcript.
/// Saved as it is in the chat history (`AskHistory`), on this device only.
struct AskMessage: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    var question: String
    var answer: String = ""
    /// What a model may be told about this answer in a later question (`AskModel.recap`).
    var recap: String = ""
    var sources: [AskSource] = []
    var charts: [AskChart] = []
    /// Files offered under the answer. Optional so chats saved before exports still open.
    var exports: [AskExport]? = nil
    /// True when the answer was worked out directly from the numbers instead of by the model.
    var computedDirectly = false
    /// A greeting, thanks or similar, answered without the model. Left out of the recap a new session gets.
    var smallTalk = false
    /// Questions to tap next (after a greeting or "what can you do").
    var followUps: [String] = []
    /// The person's own model that answered ("gemma4:26b"); nil for Apple Intelligence or a worked-out answer.
    var answeredBy: String? = nil
    /// Why their own model didn't answer, when it was meant to.
    var note: String? = nil
    /// True when Apple Intelligence wrote this answer. Optional so chats saved before it was recorded still open.
    var answeredByApple: Bool? = nil
    /// True when nothing could answer: the answer is "couldn't answer" or Finances' help text. Optional so chats saved
    /// before it was recorded still open.
    var unanswered: Bool? = nil
    var pending = true
    /// True when the question was stopped before it was answered (Esc in `finances`): it stays in the chat with no
    /// answer, and it's never saved.
    var stopped: Bool {
        get { stoppedFlag == true }
        set { stoppedFlag = newValue ? true : nil }
    }
    /// `stopped` as it's kept: optional, so chats saved before it existed still open.
    var stoppedFlag: Bool? = nil
}

@MainActor @Observable
final class AskModel {
    private(set) var messages: [AskMessage] = []
    private(set) var thinking = false
    /// This chat in the history; a new chat gets a new one.
    private(set) var chatID = UUID()
    private var started = Date()
    /// What the person's own model is doing, for the line under the question ("Adding up your spending").
    private(set) var progress: String?

    private var session: LanguageModelSession?
    private var log = AskToolLog()
    private var exchangesInSession = 0
    /// The data version the session's tools were built from.
    private var sessionVersion = 0
    /// The dates the last answer covered, kept for a follow-up such as "what about Starbucks?".
    private var lastRange: DayRange?
    /// Every figure the tools have produced in this chat; an answer may repeat any of them.
    private var knownFigures: [Cents] = []
    /// Start a fresh session after this many exchanges so the 4,096 token window never fills (spec 8.1, 8.4).
    static let maxExchangesPerSession = 6

    static let suggestions = [
        "How much did I spend on coffee last month?",
        "What's due in the next week?",
        "Am I on track with my budget?",
        "How has my net worth changed this year?",
        "Chart my spending by month",
    ]

    /// `ollama`: the person's own model, when it's turned on (Mac). It answers first; if it can't, Apple
    /// Intelligence or the worked-out answer does, with a note saying so.
    /// `history`: where the chat is saved after each answer (nil saves nothing).
    func ask(_ raw: String, insights: Insights, version: Int = 0, matcher: MerchantMatcher? = nil,
             ollama: OllamaRuntime? = nil, history: AskHistory? = nil,
             holder: OllamaRuntime.Holder = .ask) async {
        let question = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !thinking else { return }
        let message = AskMessage(question: question)
        let id = message.id
        let before = messages.last
        messages.append(message)
        thinking = true
        defer { thinking = false; progress = nil }
        let data = AskData(insights: insights, matcher: matcher)
        // A sync or edit since the session began means its tools hold old numbers: start over.
        if session != nil, version != sessionVersion { session = nil; knownFigures = [] }
        sessionVersion = version
        // The dates the question names win over the model's; a follow-up keeps the last answer's dates.
        let named = QueryParser.period(in: question, today: data.today).flatMap { $0.range(today: data.today) }
        // A request for a file can't be answered with words alone: only an answer that made one counts.
        let wantsFile = ExportIntent.wants(question)
        // A short question leans on the one before it; a request for a file only when it says so ("export those").
        let pointsBack = wantsFile ? ExportIntent.refersBack(question) : Self.isFollowUp(question)
        let range = named ?? (pointsBack ? lastRange : nil)

        // The chat can be cleared while the answer is being worked out; a result for a gone message is dropped.
        func update(_ change: (inout AskMessage) -> Void) {
            guard let i = messages.firstIndex(where: { $0.id == id }) else { return }
            change(&messages[i])
        }
        // Stopped (the task was cancelled: Esc in `finances`, or it hung up), as checked after each awaited step: the
        // question stays, marked stopped, with no answer. Nothing it found counts, the model session is dropped so a
        // half-finished turn never reaches the model, and nothing is saved.
        func stop() {
            update {
                $0.note = nil
                $0.pending = false
                $0.stopped = true
            }
            session = nil
        }

        if let talk = SmallTalk.classify(question), !(talk == .acknowledgement && Self.asked(before)) {
            // "hi", "thanks", "what can you do": a reply of its own, never a figure from the last question.
            let asked = Set(messages.map(\.question))
            update {
                $0.answer = talk.reply
                $0.smallTalk = true
                $0.computedDirectly = true
                if talk.offersSuggestions { $0.followUps = Array(Self.suggestions.filter { !asked.contains($0) }.prefix(3)) }
            }
        // The person's own model goes first: it has the chart tool too, and reads "per month" questions better than
        // the plain chart reading, which stays as the fallback.
        } else if let ollama, ollama.usable, case .answered(let text, let results, let model) = await askOwnModel(question, data: data, named: named, ollama: ollama, holder: holder, note: { n in update { $0.note = n } }),
                  !Task.isCancelled, !wantsFile || results.contains(where: { $0.export != nil }) {
            remember(results)
            let text = Self.exportAnswer(results) ?? text
            update {
                $0.answer = text
                $0.recap = Self.recap(text, results: results)
                $0.sources = Self.sources(for: text, results: results)
                $0.charts = Array(results.compactMap(\.chart).suffix(2))
                $0.exports = Self.exports(results)
                $0.answeredBy = model
                $0.note = nil
            }
        } else if Task.isCancelled {
            stop(); return
        } else if !wantsFile, let r = await AskFallback.chart(question, data: data), !Task.isCancelled, let chart = r.chart {
            // A plain chart request: draw it and describe it from the same numbers, so the words can't disagree.
            update {
                $0.answer = r.sentence
                $0.recap = r.sentence
                $0.charts = [chart]
                $0.computedDirectly = true
            }
        } else if Task.isCancelled {
            stop(); return
        } else if AIAvailability.isAvailable, let r = await askModel(question, data: data, range: range), !Task.isCancelled,
                  let text = Self.exportAnswer(r.results) ?? (wantsFile ? nil : checked(r.text, results: r.results)) {
            remember(r.results)
            update {
                $0.answer = text
                $0.recap = Self.recap(text, results: r.results)
                $0.sources = Self.sources(for: text, results: r.results)
                $0.charts = Array(r.results.compactMap(\.chart).suffix(2))
                $0.exports = Self.exports(r.results)
                $0.answeredByApple = true
            }
        } else if Task.isCancelled {
            stop(); return
        } else if wantsFile {
            // No model made the file: read the request from the question (and, for "export those", the one before).
            let r = await AskFallback.export(question, data: data, range: range, previous: previousQuestion)
            if Task.isCancelled { stop(); return }
            remember([r])
            update {
                $0.answer = r.sentence
                $0.recap = r.sentence
                $0.exports = Self.exports([r])
                $0.computedDirectly = true
            }
        } else if let r = await AskFallback.answer(question, data: data, range: range), !Task.isCancelled {
            remember(r.results)
            update {
                $0.answer = r.text
                $0.recap = Self.recap(r.text, results: r.results)
                $0.sources = Self.sources(for: r.text, results: r.results)
                $0.charts = r.results.compactMap(\.chart)
                $0.computedDirectly = true
            }
        } else if Task.isCancelled {
            stop(); return
        } else {
            update {
                $0.answer = AIAvailability.isAvailable
                    ? "I couldn't answer that just now. Try asking in a different way."
                    : AskFallback.help
                $0.unanswered = true
            }
        }
        update { $0.pending = false }
        save(to: history)
    }

    /// Saves the chat's answered questions, unless there's nothing in it but small talk. A stopped question is never
    /// saved.
    private func save(to history: AskHistory?) {
        let done = messages.filter { !$0.pending && !$0.stopped }
        guard let history, let first = done.first, done.contains(where: { !$0.smallTalk }) else { return }
        history.save(AskHistory.Chat(id: chatID, title: AskHistory.Archive.title(for: first.question),
                                     started: started, updated: Date(), messages: done))
    }

    /// Continues a saved chat. Its answers were worked out when they were asked; a new question uses today's numbers.
    func open(_ chat: AskHistory.Chat) {
        guard !thinking else { return }
        reset()
        chatID = chat.id
        started = chat.started
        messages = chat.messages
        // Figures the chat already showed may be repeated in a follow-up.
        knownFigures = chat.messages.flatMap { $0.sources.flatMap(\.figures) + AnswerCheck.amounts(in: $0.answer) }
    }

    // MARK: The person's own model (Ollama)

    private enum OwnModelAnswer {
        case answered(String, [AskResult], model: String)
        case failed
    }

    /// Asks the person's Ollama model, loading it first if this is the chat's first question. On failure, `note`
    /// hears why in a few words, and the caller answers another way.
    private func askOwnModel(_ question: String, data: AskData, named: DayRange?, ollama: OllamaRuntime,
                             holder: OllamaRuntime.Holder, note: (String) -> Void) async -> OwnModelAnswer {
        let name = ollama.engine.name
        do {
            let model = try await ollama.prepare(holder)
            try Task.checkCancellation()  // stopped while it loaded: the model isn't asked
            var data = data
            data.engine = .ollama(model)
            let history = messages.dropLast().filter { !$0.recap.isEmpty && !$0.pending && !$0.smallTalk }
                .map { (question: $0.question, answer: $0.recap) }
            let asker = OllamaAsk(model: model, think: ollama.thinking(forAnswers: true))
            // The one period a question names wins over the model's dates (small models get "this month" wrong),
            // unless the question compares periods and needs both.
            let range = OllamaAsk.comparesPeriods(question) ? nil : named
            let outcome = try await asker.answer(question, history: history, data: data,
                                                 context: AskContext(question: question, range: range, previous: previousQuestion),
                                                 known: knownFigures) { [weak self] in self?.progress = $0 }
            progress = nil
            guard !outcome.text.isEmpty else {
                note("\(name) didn't finish an answer, so this one was worked out another way.")
                return .failed
            }
            guard let text = checked(outcome.text, results: outcome.results, ownModel: true) else {
                note("\(name)'s answer had figures that didn't come from your data, so it isn't shown.")
                return .failed
            }
            return .answered(text, outcome.results, model: model)
        } catch {
            progress = nil
            note("\(name) couldn't answer: \(error.localizedDescription)")
            return .failed
        }
    }

    /// What a later question may tell a model about an answer: the answer itself, except that the purchases a search
    /// lists for the person (findTransactions' most recent ones) are left out, and its count-and-total sentence
    /// stands in. A model never sees single transactions, not even through the chat so far.
    static func recap(_ text: String, results: [AskResult]) -> String {
        guard results.contains(where: { $0.tool == "findTransactions" }) else { return text }
        return results.compactMap { r in
            r.detail.range(of: "Answer: ", options: .backwards).map { String(r.detail[$0.upperBound...]) }
        }.joined(separator: " ")
    }

    /// The question before the one being answered, for "export those". A stopped one doesn't count.
    private var previousQuestion: String? {
        messages.dropLast().last { !$0.smallTalk && !$0.pending && !$0.stopped }?.question
    }

    /// An answer that made a file says what's in it in the app's own words, so a model can't promise a file that
    /// isn't there or describe a different one.
    static func exportAnswer(_ results: [AskResult]) -> String? {
        var seen = Set<String>()
        let sentences = results.filter { $0.tool == "exportData" }.map(\.sentence).filter { seen.insert($0).inserted }
        return sentences.isEmpty ? nil : sentences.joined(separator: "\n")
    }

    /// The files an answer offers; one of each when a model made the same file twice.
    static func exports(_ results: [AskResult]) -> [AskExport]? {
        var out: [AskExport] = []
        for e in results.compactMap(\.export) {
            out.removeAll { $0.request == e.request }
            out.append(e)
        }
        return out.isEmpty ? nil : Array(out.suffix(2))
    }

    /// "What about Starbucks?", "and gas?": a short question that leans on the one before it.
    static func isFollowUp(_ question: String) -> Bool {
        let q = question.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let starts = ["what about", "how about", "and ", "what of", "same for", "or ", "now ", "ok and", "okay and"]
        return starts.contains { q.hasPrefix($0) } || q.split(separator: " ").count <= 3
    }

    private func remember(_ results: [AskResult]) {
        if let r = results.compactMap(\.range).last { lastRange = r }
        knownFigures += results.flatMap { AnswerCheck.amounts(in: $0.detail) + AnswerCheck.amounts(in: $0.sentence) }
    }

    /// The model's words when every dollar figure in them came from a tool (now or earlier in the chat);
    /// otherwise the tools' own sentences. Nil when there's nothing trustworthy to show.
    ///
    /// `ownModel`: the person's Ollama model, which may combine several tools (and arithmetic) in one answer. When
    /// such an answer leans on a guess about which places count, it's kept, and a line saying so is added.
    private func checked(_ text: String, results: [AskResult], ownModel: Bool = false) -> String? {
        // A guess about which places count says so, in the tools' own words: the model doesn't get to drop that.
        let plain = results.filter { $0.chart == nil && $0.source != nil }
        let combined = results.contains { $0.chart == nil && !$0.verbatim }
        if ownModel, combined, plain.contains(where: \.verbatim) {
            let text = Self.repaired(text, results: results)
            let known = knownFigures + results.flatMap { AnswerCheck.amounts(in: $0.detail) + AnswerCheck.amounts(in: $0.sentence) }
            if !text.isEmpty, AnswerCheck.unsupported(in: text, known: known).isEmpty {
                var seen = Set<String>()
                let guesses = results.compactMap(\.guess).filter { seen.insert($0).inserted }
                return ([text] + guesses.map { "Which places count as \($0) is my best guess. Review the list below to make it exact." })
                    .joined(separator: "\n")
            }
        }
        if plain.contains(where: \.verbatim) {
            var seen = Set<String>()
            return plain.map(\.sentence).filter { seen.insert($0).inserted }.joined(separator: "\n")
        }
        let text = Self.repaired(text, results: results)
        let known = knownFigures + results.flatMap { AnswerCheck.amounts(in: $0.detail) + AnswerCheck.amounts(in: $0.sentence) }
        if AnswerCheck.unsupported(in: text, known: known).isEmpty { return text }
        let sentences = results.filter { $0.chart == nil && $0.source != nil }.map(\.sentence)
        return sentences.isEmpty ? nil : sentences.joined(separator: "\n")
    }

    /// Sources whose figures the answer mentions; all of them (up to 3) when it mentions none.
    static func sources(for answer: String, results: [AskResult]) -> [AskSource] {
        // An answer about a file says only what's in the file; the card under it is its source.
        guard !results.contains(where: { $0.tool == "exportData" }) else { return [] }
        var all: [AskSource] = []
        for s in results.compactMap(\.source) where !all.contains(s) { all.append(s) }
        let mentioned = all.filter { s in s.figures.contains { AnswerCheck.mentions(answer, $0) } }
        return Array((mentioned.isEmpty ? all : mentioned).prefix(3))
    }

    /// True when that answer ended with a question, so "yes" or "no" is a reply to it.
    private static func asked(_ previous: AskMessage?) -> Bool {
        previous?.answer.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") ?? false
    }

    /// A reply with no words in it (the model sometimes answers "- $82.98") becomes the tool's own sentence,
    /// which is built from the same numbers.
    static func repaired(_ text: String, results: [AskResult]) -> String {
        let words = text.split { !$0.isLetter }.filter { $0.count > 1 }
        let plain = results.filter { $0.chart == nil }
        guard words.count < 2, plain.count == 1 else { return text }
        return plain[0].sentence
    }

    /// Works an answer out again after its list of places was reviewed, so it shows the new total.
    func refresh(_ id: UUID, review: AskReview, insights: Insights, matcher: MerchantMatcher?, history: AskHistory? = nil) async {
        let data = AskData(insights: insights, matcher: matcher)
        let r = await data.spending(what: review.phrase, from: review.range.start.iso, to: review.range.end.iso,
                                    context: AskContext(question: review.question, range: review.range))
        guard let i = messages.firstIndex(where: { $0.id == id }), let source = r.source else { return }
        remember([r])
        if let j = messages[i].sources.firstIndex(where: { $0.review?.phrase == review.phrase }) {
            messages[i].sources[j] = source
        }
        // The whole answer was about this phrase: it's replaced. Otherwise the new sentence is added.
        if messages[i].sources.count <= 1 {
            messages[i].answer = r.sentence
            messages[i].recap = r.sentence
        } else if !messages[i].answer.contains(r.sentence) {
            messages[i].answer += "\n" + r.sentence
            messages[i].recap += "\n" + r.sentence
        }
        save(to: history)
    }

    func reset() {
        messages = []
        chatID = UUID()
        started = Date()
        session = nil
        exchangesInSession = 0
        lastRange = nil
        knownFigures = []
    }

    // MARK: Model path

    private func askModel(_ question: String, data: AskData, range: DayRange?) async -> (text: String, results: [AskResult])? {
        for attempt in 0..<2 {
            if session == nil || exchangesInSession >= Self.maxExchangesPerSession || attempt > 0 {
                startSession(data: data)
            }
            _ = log.drain()
            log.context = AskContext(question: question, range: range, previous: previousQuestion)
            do {
                let response = try await session!.respond(to: question, options: GenerationOptions(temperature: 0.2))
                exchangesInSession += 1
                let results = log.drain()
                return (response.content, results)
            } catch let error as LanguageModelSession.GenerationError {
                // Stopped meanwhile: no second try.
                if case .exceededContextWindowSize = error, !Task.isCancelled { session = nil; continue }
                return nil
            } catch {
                return nil
            }
        }
        return nil
    }

    private func startSession(data: AskData) {
        log = AskToolLog()
        // Carry a short recap of the last two exchanges into the new session.
        let recap = messages.dropLast().filter { !$0.recap.isEmpty && !$0.smallTalk }.suffix(2)
            .map { "Q: \($0.question) A: \($0.recap.prefix(160))" }.joined(separator: "\n")
        let today = data.today
        let lastMonth = today.monthKey.adding(months: -1)
        var text = """
        You answer the user's questions about their own money using tools. \
        Today is \(Fmt.dayNames[today.weekday]), \(Fmt.month(today.monthKey).split(separator: " ")[0]) \(today.day), \(today.year) (\(today.iso)).
        Answer only the newest message.
        For any question about their money, call a tool first, then answer in one or two short sentences, talking to \
        the user as "you", for example "You spent $40.00 on coffee in November." Use only figures a tool returned, \
        written as the tool wrote them; never add, subtract or estimate. When a tool result has "Answer:", reply with that sentence.
        Tools: spending for how much they spent on anything (a category like groceries, a kind of purchase like coffee \
        or gas, or a store like Starbucks; pass their own words as what). income for money coming in and what was left over. \
        findTransactions to find or count individual purchases. topMerchants for where their money goes. budgetStatus for \
        their budget. recurring for bills and subscriptions coming up. accounts for balances. netWorth for net worth changes. \
        showChart when they ask to see, chart, plot or compare something over time. exportData when they ask for a \
        file, export, CSV, Excel or spreadsheet; leave its dates empty unless they named some.
        Dates are yyyy-mm-dd. This month is \(today.monthKey.firstDay.iso) to \(today.iso). Last month is \
        \(lastMonth.firstDay.iso) to \(lastMonth.lastDay.iso). The past month or last 30 days is \(today.adding(days: -29).iso) \
        to \(today.iso). This year is \(DayKey(today.year, 1, 1).iso) to \(today.iso). With no dates named, use this month. \
        A follow-up like "what about Starbucks?" keeps the dates of the question before it.
        When the answer names three or more items, write one short lead sentence, then one item per line starting with "- ". \
        No bold, headings or tables. Keep any caveat a tool gives.
        If the message is small talk or not about money, reply in one short friendly sentence without a tool, and say you \
        can help with spending, income, budgets, bills, balances and net worth.
        """
        if !recap.isEmpty { text += "\nEarlier in this chat:\n\(recap)" }
        let tools: [any Tool] = [
            SpendingTool(data: data, log: log), IncomeTool(data: data, log: log), TopMerchantsTool(data: data, log: log),
            BudgetStatusTool(data: data, log: log), NetWorthTool(data: data, log: log),
            RecurringTool(data: data, log: log), AccountsTool(data: data, log: log),
            FindTransactionsTool(data: data, log: log), ShowChartTool(data: data, log: log),
            ExportTool(data: data, log: log),
        ]
        session = LanguageModelSession(tools: tools, instructions: text)
        exchangesInSession = 0
    }
}

struct AskView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPresented) private var isPresented
    @State private var model = AskModel()
    @State private var draft = ""
    @FocusState private var focused: Bool
    /// The list of places being reviewed, and the answer it came from.
    @State private var reviewing: ReviewTarget?
    /// Past chats showing in place of this one.
    @State private var showingHistory = false

    struct ReviewTarget: Identifiable {
        let review: AskReview
        let message: UUID
        var id: String { review.phrase + message.uuidString }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if showingHistory {
                AskHistoryView(current: model.chatID, thinking: model.thinking) { chat in
                    model.open(chat)
                    showingHistory = false
                } deleted: { id in
                    if id == nil || id == model.chatID { model.reset() }
                }
            } else {
                chat
            }
        }
        .sheet(item: $reviewing) { t in
            PlaceListView(review: t.review) {
                let insights = app.insights, matcher = app.merchantMatcher
                let history = app.askHistory
                Task { await model.refresh(t.message, review: t.review, insights: insights, matcher: matcher, history: history) }
            }
            .macSheet(width: 520, height: 640)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        // Closing the chat (or locking) frees the person's own model; it's loaded again on the next question.
        // Chats that couldn't be read at launch (the phone was locked) are read now.
        .onAppear { app.askHistory.loadIfNeeded() }
        .onDisappear { app.ollama.release(.ask) }
        // Starting or ending the demo: its chats and the real ones never mix.
        .onChange(of: app.isDemo) {
            model.reset()
            showingHistory = false
        }
        #if DEBUG
        .task {
            try? await Task.sleep(for: .seconds(5))
            for n in AskView.debugQuestionIndexes where (1...AskModel.suggestions.count).contains(n) {
                while model.thinking { try? await Task.sleep(for: .milliseconds(100)) }
                await model.ask(AskModel.suggestions[n - 1], insights: app.insights, version: app.insightsVersion, matcher: app.merchantMatcher,
                                ollama: app.ollama, history: app.askHistory)
            }
            // `-askText "question|question"` sends free text, for simulator checks.
            let a = ProcessInfo.processInfo.arguments
            if let i = a.firstIndex(of: "-askText"), i + 1 < a.count {
                for q in a[i + 1].split(separator: "|") {
                    while model.thinking { try? await Task.sleep(for: .milliseconds(100)) }
                    let started = Date()
                    await model.ask(String(q), insights: app.insights, version: app.insightsVersion, matcher: app.merchantMatcher,
                                    ollama: app.ollama, history: app.askHistory)
                    // Made-up demo data only: prints each answer for checks run from Terminal.
                    if app.isDemo, let m = model.messages.last {
                        print("ASK [\(Int(Date().timeIntervalSince(started)))s] \(m.question)\n  by: \(m.answeredBy ?? (m.computedDirectly ? "worked out" : "Apple Intelligence"))\(m.note.map { " · note: \($0)" } ?? "")\n  \(m.answer.replacingOccurrences(of: "\n", with: "\n  "))\n  sources: \(m.sources.map { "\($0.title) \($0.value ?? "")" })\n  files: \((m.exports ?? []).map { "\($0.title) · \(DataExport(insights: app.insights).summary($0.request).detail)" })", terminator: "\n\n")
                        fflush(stdout)
                    }
                }
            }
        }
        #endif
    }

    /// The chat itself: questions and answers, starter questions while it's empty, and the input.
    private var chat: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let reason = AIAvailability.unavailableReason, !app.ollama.usable {
                            Callout {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(reason)
                                    Text("The questions below still work. Answers are worked out directly from your numbers on this device.")
                                }
                            }
                        }
                        ForEach(model.messages) { m in
                            exchange(m).id(m.id)
                        }
                        if model.thinking {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(progressText).font(Typography.sub).foregroundStyle(Theme.muted)
                            }
                            .id("thinking")
                        }
                    }
                    .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 16)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: model.messages) {
                    if let last = model.messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
                // A chat opened from the history starts at its last answer.
                .onAppear {
                    if let last = model.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            if model.messages.isEmpty { suggestions }
            inputBar
        }
    }

    /// The line under a question while it's being answered.
    private var progressText: String {
        switch app.ollama.status {
        case .starting: "Starting Ollama"
        case .loading(let m): "Loading \(m) into memory"
        default: model.progress ?? "Looking at your numbers"
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(showingHistory ? "History" : "Ask").font(Typography.title(Device.isMac ? 24 : 30)).foregroundStyle(Theme.ink)
                if !showingHistory { engineLine }
            }
            Spacer()
            if showingHistory {
                Button("Done") { showingHistory = false }
                    .font(Typography.sub.weight(.semibold)).foregroundStyle(Theme.accent)
            } else {
                if app.askHistory.enabled {
                    Button { showingHistory = true } label: {
                        Image(systemName: "clock.arrow.circlepath").font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Theme.muted).frame(width: 28, height: 28).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("Chat history")
                    .accessibilityLabel("Chat history")
                }
                if !model.messages.isEmpty {
                    Button("New chat") { model.reset() }
                        .font(Typography.sub).foregroundStyle(Theme.muted)
                        .disabled(model.thinking)
                }
            }
            // On Mac, Ask is a panel beside the page; the toolbar's sparkles button closes it.
            if isPresented && !Device.isMac {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.muted).frame(width: 30, height: 30)
                        .background(Theme.fill, in: .circle)
                }
                .accessibilityLabel("Close")
            }
        }
        .padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 8)
    }

    /// Which model answers. On the Mac a new chat offers the choice; once it starts, this just names the model.
    @ViewBuilder private var engineLine: some View {
        #if os(macOS)
        if model.messages.isEmpty {
            AskEnginePicker()
        } else if app.ollama.usable || AIAvailability.isAvailable {
            Label("\(app.ollama.engine.name) on this Mac", systemImage: app.ollama.usable ? "cpu" : "sparkles")
                .font(Typography.tiny).foregroundStyle(Theme.muted)
                .help(app.ollama.usable
                      ? "Answers come from your own Ollama model. It's loaded when you ask and freed when you close Ask."
                      : "Answers come from Apple Intelligence, on this Mac.")
        }
        #endif
    }

    /// Starter questions, just above the input: slim capsules that fit their words.
    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(AskModel.suggestions, id: \.self) { s in
                Button { send(s) } label: {
                    Text(s)
                        .font(Typography.sub).foregroundStyle(Theme.ink)
                        .lineLimit(1)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(Theme.card, in: .capsule)
                        .overlay(Capsule().stroke(Theme.line))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.bottom, 2)
    }

    /// Where the answer's figures came from: icon, what, when and the figure. For a phrase like "coffee", a button
    /// to review which places count.
    private func sourceRow(_ s: AskSource, message: UUID) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            sourceLine(s)
            if let review = s.review {
                Button { reviewing = ReviewTarget(review: review, message: message) } label: {
                    Label(review.reviewed ? "Edit your \(review.name) list" : "Review places", systemImage: "checklist")
                        .font(Typography.sub).foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
                .padding(.leading, 36)
                .disabled(model.thinking)
            }
        }
    }

    private func sourceLine(_ s: AskSource) -> some View {
        HStack(spacing: 10) {
            Image(systemName: s.icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                .frame(width: 26, height: 26).background(Theme.fill, in: .circle)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.title).font(Typography.sub).foregroundStyle(Theme.ink).lineLimit(1)
                Text(s.detail).font(Typography.tiny).foregroundStyle(Theme.muted).lineLimit(1)
                if let note = s.note {
                    Text(note).font(Typography.tiny).foregroundStyle(Theme.muted).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            if let v = s.value {
                Text(v).font(Typography.sub).foregroundStyle(Theme.ink).monospacedDigit().lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func exchange(_ m: AskMessage) -> some View {
        VStack(alignment: .trailing, spacing: 10) {
            Text(m.question)
                .font(Typography.body).foregroundStyle(Theme.ink)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Theme.accentSoft, in: .rect(cornerRadius: 16))
                .frame(maxWidth: 320, alignment: .trailing)
            if m.stopped {
                Text("Stopped").font(Typography.tiny).foregroundStyle(Theme.muted)
            }
            if !m.answer.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    if let note = m.note {
                        Label(note, systemImage: "exclamationmark.circle")
                            .font(Typography.tiny).foregroundStyle(Theme.muted)
                    }
                    AskAnswerText(text: m.answer)
                    ForEach(m.charts) { AskChartView(chart: $0) }
                    ForEach(m.exports ?? []) { AskExportCard(export: $0) }
                    if !m.sources.isEmpty {
                        Divider().overlay(Theme.line)
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(m.sources.enumerated()), id: \.offset) { _, s in sourceRow(s, message: m.id) }
                        }
                    }
                    if let by = m.answeredBy {
                        Text("Answered by \(by) on this Mac").font(Typography.tiny).foregroundStyle(Theme.muted)
                    }
                    if !m.followUps.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(m.followUps, id: \.self) { s in
                                Button { send(s) } label: {
                                    Text(s).font(Typography.sub).foregroundStyle(Theme.accent)
                                        .multilineTextAlignment(.leading)
                                        .padding(.horizontal, 12).padding(.vertical, 8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Theme.accentSoft, in: .rect(cornerRadius: 12))
                                }
                                .buttonStyle(.plain)
                                .disabled(model.thinking)
                            }
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card, in: .rect(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.ink.opacity(0.05)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            TextField("Ask about your money", text: $draft, axis: .vertical)
                .lineLimit(1...3)
                .focused($focused)
                .submitLabel(.send)
                .onSubmit { send(draft) }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .textFieldStyle(.plain)
                .background(Theme.card, in: .rect(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(Theme.line))
            Button { send(draft) } label: {
                Image(systemName: "arrow.up").font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white).frame(width: 40, height: 40)
                    .background(canSend ? Theme.accent : Theme.control, in: .circle)
            }
            .disabled(!canSend)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Theme.page)
    }

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespaces).isEmpty && !model.thinking }

    private func send(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !model.thinking else { return }
        draft = ""
        let insights = app.insights, version = app.insightsVersion, matcher = app.merchantMatcher, ollama = app.ollama
        let history = app.askHistory
        Task { await model.ask(q, insights: insights, version: version, matcher: matcher, ollama: ollama, history: history) }
    }
}

/// Wrapping row of small chips.
struct AskFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? 300, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = arrange(bounds.width, subviews)
        for (i, p) in r.origins.enumerated() {
            // Propose the measured (width-capped) size so a long chip wraps instead of running off the card.
            subviews[i].place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: ProposedViewSize(r.sizes[i]))
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (size: CGSize, origins: [CGPoint], sizes: [CGSize]) {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxW: CGFloat = 0
        var origins: [CGPoint] = []
        var sizes: [CGSize] = []
        for s in subviews {
            var sz = s.sizeThatFits(.init(width: width, height: nil))
            sz.width = min(sz.width, width)
            sizes.append(sz)
            if x > 0, x + sz.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            origins.append(CGPoint(x: x, y: y))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
            maxW = max(maxW, x - spacing)
        }
        return (CGSize(width: maxW, height: y + rowH), origins, sizes)
    }
}

#if DEBUG
extension AskView {
    /// `-askQuestion 1,2` (1 to 4) auto-sends suggestions, for simulator screenshots.
    static var debugQuestionIndexes: [Int] {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-askQuestion"), i + 1 < a.count else { return [] }
        return a[i + 1].split(separator: ",").compactMap { Int($0) }
    }
}
#endif


/// An answer as paragraphs and bullet lines. Lines starting with "- ", "• ", "* " or "1. " become bullets (a lone one stays plain);
/// stray markdown bold is removed. Blank lines are dropped so spacing stays even.
struct AskAnswerText: View {
    let text: String

    private enum Line: Hashable { case para(String), bullet(String) }

    private var lines: [Line] {
        let lines = parsed
        // A lone bullet reads better as plain text.
        guard lines.filter({ if case .bullet = $0 { true } else { false } }).count == 1 else { return lines }
        return lines.map { if case .bullet(let t) = $0 { .para(t) } else { $0 } }
    }

    private var parsed: [Line] {
        text.replacingOccurrences(of: "**", with: "")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { line in
                for marker in ["- ", "• ", "* "] where line.hasPrefix(marker) {
                    return .bullet(String(line.dropFirst(marker.count)))
                }
                if let r = line.range(of: #"^\d{1,2}[.)] "#, options: .regularExpression) {
                    return .bullet(String(line[r.upperBound...]))
                }
                return .para(line)
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                switch line {
                case .para(let t):
                    Text(t)
                case .bullet(let t):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(Theme.muted)
                        Text(t)
                    }
                }
            }
        }
        .font(Typography.body).foregroundStyle(Theme.ink)
        .fixedSize(horizontal: false, vertical: true)
    }
}
