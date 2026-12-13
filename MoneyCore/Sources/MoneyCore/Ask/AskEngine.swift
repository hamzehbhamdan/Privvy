import Foundation
import Observation

/// Apple's on-device model as Ask uses it. The app wraps FoundationModels in it; tests use a script.
@MainActor
public protocol AskAppleModel {
    /// True when the model can answer on this device now.
    var isAvailable: Bool { get }
    /// A new conversation that follows `instructions` and may call Ask's on-device tools (`AskTool.onDeviceTools`)
    /// through `run`.
    func session(instructions: String, run: @escaping AskToolRunner) -> any AskAppleSession
}

/// Runs one of Ask's tools by name with a model's arguments, and returns what the model hears.
public typealias AskToolRunner = @Sendable (_ tool: String, _ arguments: JSONValue) async -> String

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
    /// Starts it if needed and loads the model. Returns the model's name and, for a model that can reason first,
    /// whether it should (nil for models that can't).
    func prepare() async throws -> (model: String, think: Bool?)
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
    /// What happened inside the last question, for the Ask eval. The app never reads it.
    @ObservationIgnored public private(set) var lastTrace = AskTrace()
    /// Offers the person's own model only these tools, when set. For the Ask eval's oracle runs; nil in the app.
    @ObservationIgnored public var onlyTools: Set<String>? = nil

    private let apple: any AskAppleModel
    private var session: (any AskAppleSession)?
    private var log = AskToolLog()
    private var exchangesInSession = 0
    /// The data version the session's tools were built from.
    private var sessionVersion = 0
    /// The dates the last answer covered, kept for a follow-up such as "what about Starbucks?".
    private var lastRange: DayRange?
    /// Every figure the tools have produced in this chat; an answer may repeat any of them.
    var knownFigures: [Cents] = []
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

    /// Answers `raw` and adds it to the chat. Nil when there was nothing to ask, another question is being answered, or
    /// the question was stopped (its task cancelled: Esc in `finances`, or it hung up).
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
        lastTrace = AskTrace()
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

        let answer: AskAnswer
        if let talk = SmallTalk.classify(question), !(talk == .acknowledgement && Self.asked(before)) {
            // "hi", "thanks", "what can you do": a reply of its own, never a figure from the last question.
            let asked = Set(messages.map(\.question))
            answer = AskAnswer(text: talk.reply, provenance: .smallTalk,
                               followUps: talk.offersSuggestions ? Array(Self.suggestions.filter { !asked.contains($0) }.prefix(3)) : [])
        } else if !wantsFile, let topic = OutOfScope.classify(question) {
            // Something Finances has no data for (a credit score, working out taxes, market prices, moving money): a
            // fixed reply, before any model can make an answer up. Here, so every engine, the CLI and the eval get it.
            answer = AskAnswer(text: topic.reply, provenance: .computed)
        // The person's own model goes first: it has the chart tool too, and reads "per month" questions better than
        // the plain chart reading, which stays as the fallback.
        } else if let local, local.usable,
                  case .answered(let text, let results, let model) = await askOwnModel(question, data: data, named: named, local: local,
                                                                                    note: { n in note = n; update { $0.note = n } }),
                  !Task.isCancelled, !wantsFile || results.contains(where: { $0.export != nil }) {
            remember(results, for: id)
            let text = Self.exportAnswer(results) ?? text
            answer = AskAnswer(text: text, provenance: .localModel(model), recap: Self.recap(text, results: results),
                               sources: Self.sources(for: text, results: results),
                               charts: Array(results.compactMap(\.chart).suffix(2)), exports: Self.exports(results))
        } else if Task.isCancelled {
            stop(); return nil
        } else if !wantsFile, let r = await AskFallback.chart(question, data: data), !Task.isCancelled,
                  let chart = r.chart {
            // A plain chart request: draw it and describe it from the same numbers, so the words can't disagree.
            record([r])
            answer = AskAnswer(text: r.sentence, provenance: .computed, recap: r.sentence, charts: [chart], note: note)
        } else if Task.isCancelled {
            stop(); return nil
        } else if apple.isAvailable, let r = await askApple(question, for: id, data: data, range: range),
                  !Task.isCancelled,
                  let text = Self.exportAnswer(r.results) ?? (wantsFile ? nil : checked(r.text, results: r.results, question: question)) {
            remember(r.results, for: id)
            answer = AskAnswer(text: text, provenance: .appleModel, recap: Self.recap(text, results: r.results),
                               sources: Self.sources(for: text, results: r.results),
                               charts: Array(r.results.compactMap(\.chart).suffix(2)), exports: Self.exports(r.results), note: note)
        } else if Task.isCancelled {
            stop(); return nil
        } else if wantsFile {
            // No model made the file: read the request from the question (and, for "export those", the one before).
            let r = await data.export(what: "", format: "", words: "", category: "", account: "", investment: "", from: "", to: "",
                                      context: AskContext(question: question, range: range, previous: previousQuestion))
            if Task.isCancelled { stop(); return nil }
            record([r])
            remember([r], for: id)
            answer = AskAnswer(text: r.sentence, provenance: .computed, recap: r.sentence, exports: Self.exports([r]), note: note)
        } else if let r = await AskFallback.answer(question, data: data, range: range), !Task.isCancelled {
            record(r.results)
            remember(r.results, for: id)
            answer = AskAnswer(text: r.text, provenance: .fallback, recap: Self.recap(r.text, results: r.results),
                               sources: Self.sources(for: r.text, results: r.results), charts: r.results.compactMap(\.chart),
                               note: note)
        } else if Task.isCancelled {
            stop(); return nil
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

    /// Notes results the app worked out without the model, in the trace.
    private func record(_ results: [AskResult]) {
        lastTrace.calls += results.map {
            .init(tool: $0.tool, arguments: "", detail: $0.detail, figures: ($0.source?.figures ?? []) + AnswerCheck.amounts(in: $0.detail),
                  refused: $0.isError, fallback: true, guess: $0.guess)
        }
    }

    /// Saves the chat's answered questions, unless there's nothing in it but small talk. A stopped question is never
    /// saved.
    private func save(to history: (any AskChatSaving)?) {
        let done = messages.filter { !$0.pending && !$0.stopped }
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
            let (model, think) = try await local.prepare()
            try Task.checkCancellation()  // stopped while it loaded: the model isn't asked
            var data = data
            data.engine = .ollama(model)
            let history = messages.dropLast().filter { !$0.recap.isEmpty && !$0.pending && !$0.smallTalk }
                .map { (question: $0.question, answer: $0.recap) }
            let asker = OllamaAsk(model: model, think: think, client: local.client, only: onlyTools)
            // The one period a question names wins over the model's dates (small models get "this month" wrong),
            // unless the question compares periods and needs both.
            let range = OllamaAsk.comparesPeriods(question) ? nil : named
            let outcome = try await asker.answer(question, history: history, data: data,
                                                 context: AskContext(question: question, range: range, previous: previousQuestion),
                                                 known: knownFigures) { [weak self] in self?.progress = $0 }
            progress = nil
            lastTrace = outcome.trace
            lastTrace.modelText = outcome.text.isEmpty ? nil : outcome.text
            guard !outcome.text.isEmpty else {
                lastTrace.replaced = .noModelAnswer
                note("\(name) didn't finish an answer, so this one was worked out another way.")
                return .failed
            }
            let (shown, why) = check(outcome.text, results: outcome.results, ownModel: true, question: question)
            guard let text = shown else {
                lastTrace.replaced = why ?? .madeUpFigure
                note("\(name)'s answer had figures that didn't come from your data, so it isn't shown.")
                return .failed
            }
            // Only a reason `check` gave is recorded: the tools' own sentences standing in for a guess, or a caveat
            // added after the model's words, aren't a made-up figure.
            if let why { lastTrace.replaced = why }
            return .answered(text, outcome.results, model: model)
        } catch {
            progress = nil
            lastTrace.replaced = .noModelAnswer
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

    /// The question before the one being answered, for "export those". A stopped one doesn't count.
    private var previousQuestion: String? {
        messages.dropLast().last { !$0.smallTalk && !$0.pending && !$0.stopped }?.question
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

    /// Keeps an answer's dates and figures for the rest of its chat; nothing, when that chat was cleared meanwhile.
    private func remember(_ results: [AskResult], for message: UUID) {
        guard messages.contains(where: { $0.id == message }) else { return }
        if let r = results.compactMap(\.range).last { lastRange = r }
        knownFigures += results.flatMap { AnswerCheck.amounts(in: $0.detail) + AnswerCheck.amounts(in: $0.sentence) }
    }

    /// The model's words when there are some and every dollar figure in them came from a tool (now or earlier in the
    /// chat); otherwise the tools' own sentences. Nil when there's nothing trustworthy to show.
    ///
    /// `ownModel`: the person's Ollama model, which may combine several tools (and arithmetic) in one answer. When
    /// such an answer leans on a guess about which places count, it's kept, and a line saying so is added.
    ///
    /// Then the answer must state a figure its tools were asked for (`AnswerCheck.mentions`): at least one headline of
    /// this question's results that ran. If it states none, the tools' sentences are shown, and they lead with those
    /// headlines. A made-up figure is checked first, so an answer with both is recorded as the made-up figure.
    func checked(_ text: String, results: [AskResult], ownModel: Bool = false, question: String = "") -> String? {
        check(text, results: results, ownModel: ownModel, question: question).text
    }

    /// `checked`, and why the model's words weren't shown as they were (nil when they were, or for a guess).
    ///
    /// The figures this question's tools gave count for direct matches, and so do the chat's earlier figures. The
    /// question's own amounts ("$90", "$600") and exact sums and differences count too, but only with this question's
    /// figures (not the chat's earlier ones), and the amounts only when a tool ran. None of it is kept for later questions.
    func check(_ text: String, results: [AskResult], ownModel: Bool = false,
               question: String = "") -> (text: String?, replaced: AskTrace.Replacement?) {
        // A guess about which places count says so, in the tools' own words: the model doesn't get to drop that.
        let plain = results.filter { $0.chart == nil && $0.source != nil }
        let combined = results.contains { $0.chart == nil && !$0.verbatim }
        // No tool called: any number in the answer is the model's own (a credit score of 750, an APR of 29.99%, a due
        // date), not only a dollar figure, so the answer isn't shown. Questions Ask knows it can't answer get a fixed
        // reply before this (`OutOfScope`); this catches the wording that list doesn't know. A dollar figure is left to
        // the check below, which lets one through only when it came from an earlier answer in this chat.
        if results.isEmpty,
           text.replacingOccurrences(of: #"\$\s?\d[\d,]*(\.\d+)?"#, with: "", options: .regularExpression)
               .contains(where: \.isNumber) { return (nil, .madeUpFigure) }
        let text = Self.repaired(text, results: results)
        // The question's amounts mean something only next to a tool's figures: with no tool run, an answer built on
        // them is the model's own.
        let thisQuestion = (results.isEmpty ? [] : AnswerCheck.amounts(in: question))
            + results.flatMap { AnswerCheck.amounts(in: $0.detail) + AnswerCheck.amounts(in: $0.sentence) }
        let known = knownFigures
        if ownModel, combined, plain.contains(where: \.verbatim),
           !text.isEmpty, AnswerCheck.unsupported(in: text, known: known, pairs: thisQuestion).isEmpty {
            var seen = Set<String>()
            let guesses = results.compactMap(\.guess).filter { seen.insert($0).inserted }
            return (([text] + guesses.map { "Which places count as \($0) is my best guess. " + AskResult.reviewBelow })
                .joined(separator: "\n"), nil)
        }
        if plain.contains(where: \.verbatim) {
            var seen = Set<String>()
            return (plain.map(\.sentence).filter { seen.insert($0).inserted }.joined(separator: "\n"), nil)
        }
        let ownWords = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if ownWords, AnswerCheck.unsupported(in: text, known: known, pairs: thisQuestion).isEmpty {
            // The figure the tools were asked for must be in the answer: any one of them will do.
            let headlines = OllamaAsk.headlines(of: results)
            if headlines.isEmpty || headlines.contains(where: { AnswerCheck.mentions(text, $0) }) { return (text, nil) }
            let shown = Self.replacement(plain.isEmpty ? results.filter { $0.headline != nil && !$0.isError } : plain)
            return (shown.isEmpty ? nil : shown, .headlineMissing)
        }
        return (plain.isEmpty ? nil : Self.replacement(plain), .madeUpFigure)
    }

    /// The tools' own sentences, shown when the model's words can't be. Identical sentences are shown once. So are
    /// results from one tool that say the same once their headline lead is taken off (`AskResult.body`): the one
    /// shown leads with whichever of their figures comes first in that tool's figure list. Otherwise call order.
    static func replacement(_ results: [AskResult]) -> String {
        struct Key: Hashable { var tool: String; var body: String }
        var order: [Key] = []
        var groups: [Key: [AskResult]] = [:]
        for r in results {
            // A result with no lead is its own body. Results of different tools never merge.
            let key = Key(tool: r.tool, body: r.body ?? r.sentence)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(r)
        }
        // One with a headline leads, then the one whose figure comes first in the tool's list.
        func rank(_ r: AskResult) -> Int {
            guard r.headline != nil else { return Int.max }
            guard let figure = r.figure,
                  case .choice(let values)? = AskTool.named[r.tool]?.parameters.first(where: { $0.name == "figure" })?.kind,
                  let name = AskChoices.match(figure, in: values), let i = values.firstIndex(of: name) else { return Int.max - 1 }
            return i
        }
        var seen = Set<String>()
        return order.compactMap { key in
            // `min` keeps the first of equals, so a tie stays in call order.
            let group = groups[key] ?? []
            return group.min { rank($0) < rank($1) }?.sentence
        }
        .filter { seen.insert($0).inserted }
        .joined(separator: "\n")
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

    /// A reply with no words in it (the model sometimes answers "- $82.98") becomes the sentence of the one tool that
    /// answered, which is built from the same numbers. An error or `calculate`'s workings never stands in: the reply is
    /// then checked as it stands.
    static func repaired(_ text: String, results: [AskResult]) -> String {
        let words = text.split { !$0.isLetter }.filter { $0.count > 1 }
        let plain = results.filter { $0.chart == nil && !$0.isError }
        guard words.count < 2, plain.count == 1, plain[0].tool != AskToolName.calculate else { return text }
        return plain[0].sentence
    }

    /// Works an answer out again after its list of places was reviewed, so it shows the new total.
    public func refresh(_ id: UUID, review: AskReview, insights: Insights, matcher: (any MerchantMatching)?,
                        history: (any AskChatSaving)? = nil) async {
        let data = AskData(insights: insights, matcher: matcher)
        let r = await data.spending(what: review.phrase,
                                    context: AskContext(question: review.question, range: review.range))
        guard let i = messages.firstIndex(where: { $0.id == id }), let source = r.source else { return }
        remember([r], for: id)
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

    /// Nil when the chat was cleared before or while Apple Intelligence answered: no session is kept that holds the
    /// cleared question, so the next chat's first question starts its own.
    private func askApple(_ question: String, for message: UUID, data: AskData,
                          range: DayRange?) async -> (text: String, results: [AskResult])? {
        for attempt in 0..<2 {
            guard messages.contains(where: { $0.id == message }) else { session = nil; return nil }
            if session == nil || exchangesInSession >= Self.maxExchangesPerSession || attempt > 0 {
                startSession(data: data)
            }
            guard let session else { return nil }
            _ = log.drain()
            log.context = AskContext(question: question, range: range, previous: previousQuestion)
            do {
                let text = try await session.respond(to: question)
                guard messages.contains(where: { $0.id == message }) else { self.session = nil; return nil }
                exchangesInSession += 1
                return (text, log.drain())
            } catch AskModelError.contextFull where !Task.isCancelled {
                // Stopped meanwhile: no second try.
                self.session = nil
                continue
            } catch {
                return nil
            }
        }
        return nil
    }

    private func startSession(data: AskData) {
        let log = AskToolLog()
        self.log = log
        // Carry a short recap of the last two exchanges into the new session.
        let recap = messages.dropLast().filter { !$0.recap.isEmpty && !$0.smallTalk }.suffix(2)
            .map { "Q: \($0.question) A: \($0.recap.prefix(160))" }.joined(separator: "\n")
        var text = AskInstructions.apple(today: data.today)
        if !recap.isEmpty { text += "\nEarlier in this chat:\n\(recap)" }
        session = apple.session(instructions: text) { name, arguments in
            let r = await AskTool.run(name, arguments: arguments, data: data, context: log.context)
            log.record(r)
            return r.detail
        }
        exchangesInSession = 0
    }
}
