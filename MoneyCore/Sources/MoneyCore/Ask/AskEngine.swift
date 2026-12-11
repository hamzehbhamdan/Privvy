import Foundation
import Observation

/// Apple's on-device model as Ask uses it. The app wraps FoundationModels in it; tests use a script.
@MainActor
public protocol AskAppleModel {
    /// True when the model can answer on this device now.
    var isAvailable: Bool { get }
    /// A new conversation that follows `instructions` and may call Ask's tools; each call is recorded in `log`.
    func session(instructions: String, data: AskData, log: AskToolLog) -> any AskAppleSession
}

/// One conversation with Apple's model.
@MainActor
public protocol AskAppleSession: AnyObject {
    /// The model's reply. Throws `AskModelError.contextFull` when the conversation no longer fits its window.
    func respond(to prompt: String) async throws -> String
}

public enum AskModelError: Error, Equatable {
    /// The conversation no longer fits the model's context window; a new one is needed.
    case contextFull
}

/// The person's own model (Ollama, on the Mac) as Ask uses it.
@MainActor
public protocol AskLocalModel {
    /// Turned on and set up, so it answers first.
    var usable: Bool { get }
    /// What a note calls it ("gemma4:26b").
    var name: String { get }
    /// Starts it if needed and loads the model; returns the model's name.
    func prepare() async throws -> String
    /// For a model that can reason first: whether it should. Nil for models that can't. Read after `prepare`.
    var think: Bool? { get }
    /// Where its replies come from.
    var client: any OllamaChatting { get }
}

/// Where a chat is saved after each answer (`AskHistory` in the app).
@MainActor
public protocol AskChatSaving: AnyObject {
    func save(_ chat: SavedChat<AskMessage>)
}

/// Ask: answers questions about the person's money, keeps the chat, and decides who answers. In order: small talk;
/// the person's own model when it's set up; a plain chart request; Apple Intelligence; a request for a file read from
/// the question; the keyword reading of the question; else "couldn't answer" (or the help text, with no model).
///
/// A model's answer is shown only when every dollar figure in it came from a tool (`checked`).
@MainActor @Observable
public final class AskEngine {
    public private(set) var messages: [AskMessage] = []
    public private(set) var thinking = false
    /// This chat in the history; a new chat gets a new one.
    public private(set) var chatID = UUID()
    private var started = Date()
    /// What the person's own model is doing, for the line under the question ("Adding up your spending").
    public private(set) var progress: String?

    private let apple: any AskAppleModel
    private var session: (any AskAppleSession)?
    private var log = AskToolLog()
    private var exchangesInSession = 0
    /// The data version the session's tools were built from.
    private var sessionVersion = 0
    /// The dates the last answer covered, kept for a follow-up such as "what about Starbucks?".
    private var lastRange: DayRange?
    /// Every figure the tools have produced in this chat; an answer may repeat any of them.
    private var knownFigures: [Cents] = []
    /// Start a fresh session after this many exchanges so the 4,096 token window never fills (spec 8.1, 8.4).
    public static let maxExchangesPerSession = 6

    public static let suggestions = [
        "How much did I spend on coffee last month?",
        "What's due in the next week?",
        "Am I on track with my budget?",
        "How has my net worth changed this year?",
        "Chart my spending by month",
    ]

    public init(apple: any AskAppleModel) {
        self.apple = apple
    }

    /// Answers `raw` and adds it to the chat. Nil when there was nothing to ask, or another question is being answered.
    /// `local`: the person's own model, when it's turned on (Mac). It answers first; if it can't, Apple Intelligence
    /// or the worked-out answer does, with a note saying so.
    /// `history`: where the chat is saved after each answer (nil saves nothing).
    @discardableResult
    public func ask(_ raw: String, insights: Insights, version: Int = 0, matcher: (any MerchantMatching)? = nil,
                    local: (any AskLocalModel)? = nil, history: (any AskChatSaving)? = nil) async -> AskAnswer? {
        let question = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !thinking else { return nil }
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
        // Why the person's own model didn't answer; shown at once, and kept with whatever answers instead.
        var note: String?

        let answer: AskAnswer
        if let talk = SmallTalk.classify(question), !(talk == .acknowledgement && Self.asked(before)) {
            // "hi", "thanks", "what can you do": a reply of its own, never a figure from the last question.
            let asked = Set(messages.map(\.question))
            answer = AskAnswer(text: talk.reply, provenance: .smallTalk,
                               followUps: talk.offersSuggestions ? Array(Self.suggestions.filter { !asked.contains($0) }.prefix(3)) : [])
        // The person's own model goes first: it has the chart tool too, and reads "per month" questions better than
        // the plain chart reading, which stays as the fallback.
        } else if let local, local.usable,
                  case .answered(let text, let results, let model) = await askOwnModel(question, data: data, named: named, local: local,
                                                                                    note: { n in note = n; update { $0.note = n } }),
                  !wantsFile || results.contains(where: { $0.export != nil }) {
            remember(results)
            let text = Self.exportAnswer(results) ?? text
            answer = AskAnswer(text: text, provenance: .localModel(model), recap: Self.recap(text, results: results),
                               sources: Self.sources(for: text, results: results),
                               charts: Array(results.compactMap(\.chart).suffix(2)), exports: Self.exports(results))
        } else if !wantsFile, let r = await AskFallback.chart(question, data: data), let chart = r.chart {
            // A plain chart request: draw it and describe it from the same numbers, so the words can't disagree.
            answer = AskAnswer(text: r.sentence, provenance: .computed, recap: r.sentence, charts: [chart], note: note)
        } else if apple.isAvailable, let r = await askApple(question, data: data, range: range),
                  let text = Self.exportAnswer(r.results) ?? (wantsFile ? nil : checked(r.text, results: r.results)) {
            remember(r.results)
            answer = AskAnswer(text: text, provenance: .appleModel, recap: Self.recap(text, results: r.results),
                               sources: Self.sources(for: text, results: r.results),
                               charts: Array(r.results.compactMap(\.chart).suffix(2)), exports: Self.exports(r.results), note: note)
        } else if wantsFile {
            // No model made the file: read the request from the question (and, for "export those", the one before).
            let r = await AskFallback.export(question, data: data, range: range, previous: previousQuestion)
            remember([r])
            answer = AskAnswer(text: r.sentence, provenance: .computed, recap: r.sentence, exports: Self.exports([r]), note: note)
        } else if let r = await AskFallback.answer(question, data: data, range: range) {
            remember(r.results)
            answer = AskAnswer(text: r.text, provenance: .fallback, recap: Self.recap(r.text, results: r.results),
                               sources: Self.sources(for: r.text, results: r.results), charts: r.results.compactMap(\.chart),
                               note: note)
        } else {
            let available = apple.isAvailable
            answer = AskAnswer(text: available ? "I couldn't answer that just now. Try asking in a different way." : AskFallback.help,
                               provenance: .unanswered(help: !available), note: note)
        }
        update {
            $0.apply(answer)
            $0.pending = false
        }
        save(to: history)
        return answer
    }

    /// Saves the chat's answered questions, unless there's nothing in it but small talk.
    private func save(to history: (any AskChatSaving)?) {
        let done = messages.filter { !$0.pending }
        guard let history, let first = done.first, done.contains(where: { !$0.smallTalk }) else { return }
        history.save(SavedChat(id: chatID, title: ChatArchive<AskMessage>.title(for: first.question),
                               started: started, updated: Date(), messages: done))
    }

    /// Continues a saved chat. Its answers were worked out when they were asked; a new question uses today's numbers.
    public func open(_ chat: SavedChat<AskMessage>) {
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
    private func askOwnModel(_ question: String, data: AskData, named: DayRange?, local: any AskLocalModel,
                             note: (String) -> Void) async -> OwnModelAnswer {
        let name = local.name
        do {
            let model = try await local.prepare()
            var data = data
            data.engine = .ollama(model)
            let history = messages.dropLast().filter { !$0.recap.isEmpty && !$0.pending && !$0.smallTalk }
                .map { (question: $0.question, answer: $0.recap) }
            let asker = OllamaAsk(model: model, think: local.think, client: local.client)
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
        guard results.contains(where: { $0.tool == AskToolName.findTransactions }) else { return text }
        return results.compactMap { r in
            r.detail.range(of: "Answer: ", options: .backwards).map { String(r.detail[$0.upperBound...]) }
        }.joined(separator: " ")
    }

    /// The question before the one being answered, for "export those".
    private var previousQuestion: String? {
        messages.dropLast().last { !$0.smallTalk && !$0.pending }?.question
    }

    /// An answer that made a file says what's in it in the app's own words, so a model can't promise a file that
    /// isn't there or describe a different one.
    static func exportAnswer(_ results: [AskResult]) -> String? {
        var seen = Set<String>()
        let sentences = results.filter { $0.tool == AskToolName.exportData }.map(\.sentence).filter { seen.insert($0).inserted }
        return sentences.isEmpty ? nil : sentences.joined(separator: "\n")
    }

    /// The files an answer offers; one of each when a model made the same file twice.
    static func exports(_ results: [AskResult]) -> [AskExport] {
        var out: [AskExport] = []
        for e in results.compactMap(\.export) {
            out.removeAll { $0.request == e.request }
            out.append(e)
        }
        return Array(out.suffix(2))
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
    func checked(_ text: String, results: [AskResult], ownModel: Bool = false) -> String? {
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
        guard !results.contains(where: { $0.tool == AskToolName.exportData }) else { return [] }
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
    public func refresh(_ id: UUID, review: AskReview, insights: Insights, matcher: (any MerchantMatching)?,
                        history: (any AskChatSaving)? = nil) async {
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

    public func reset() {
        messages = []
        chatID = UUID()
        started = Date()
        session = nil
        exchangesInSession = 0
        lastRange = nil
        knownFigures = []
    }

    // MARK: Apple Intelligence

    private func askApple(_ question: String, data: AskData, range: DayRange?) async -> (text: String, results: [AskResult])? {
        for attempt in 0..<2 {
            if session == nil || exchangesInSession >= Self.maxExchangesPerSession || attempt > 0 {
                startSession(data: data)
            }
            guard let session else { return nil }
            _ = log.drain()
            log.context = AskContext(question: question, range: range, previous: previousQuestion)
            do {
                let text = try await session.respond(to: question)
                exchangesInSession += 1
                return (text, log.drain())
            } catch AskModelError.contextFull {
                self.session = nil
                continue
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
        Today is \(DayKey.weekdayNames[today.weekday]), \(MonthKey.fullNames[today.month - 1]) \(today.day), \(today.year) (\(today.iso)).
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
        session = apple.session(instructions: text, data: data, log: log)
        exchangesInSession = 0
    }
}
