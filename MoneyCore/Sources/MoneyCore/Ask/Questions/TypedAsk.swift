import Foundation

/// Apple Intelligence's jobs in typed Ask. The app implements it (`AppleQuestionModel`); tests fake it.
/// Apple never writes an answer: it picks a kind, fills one missing detail from the person's own list, and says
/// yes or no to whether what the app would show is what was asked.
public protocol QuestionModel: Sendable {
    /// One of `ids` or "none", guided; nil when the model fails. `instructions` is `TypedAsk.kindInstructions`.
    func kind(of question: String, instructions: String, ids: [String]) async -> String?
    /// One of `options`, guided (`about` says what); nil when the model fails.
    func pick(_ question: String, about: String, from options: [String]) async -> String?
    /// The lenient check, variant C ("asks", "shows", then the verdict): "yes", "no" or "failed".
    func check(_ question: String, shows: String) async -> String
    /// The same check as plain text under the permissive guardrails, for when `check` fails: "yes", "no" or "failed".
    func checkPlain(_ question: String, shows: String) async -> String
}

/// What typed Ask does with a question.
public enum TypedOutcome: Sendable, Equatable {
    /// Small talk or out of scope: the fixed reply.
    case reply(String)
    /// Apple said yes: the figure is shown.
    case answered(QuestionKind, Reading, QuestionAnswer)
    /// The check said no or failed: offer the sentence, with no figure.
    case didYouMean(QuestionKind, Reading)
    /// No kind, can't know, past, before the data, missing details: say so, with questions to try. `text` is the whole
    /// message: `lead` (what's wrong), then the list of `suggested` questions (`Questions.declineText`).
    case cantAnswer(String, lead: String, suggested: [QuestionKind])
}

/// The typed path: small talk and out of scope first, then Apple picks a kind, code adjusts the pick, declines what
/// it can't know, reads the details (Apple fills a missing one), answers, and Apple checks the description.
public struct TypedAsk: Sendable {
    let questions: Questions
    let model: any QuestionModel

    public init(questions: Questions, model: any QuestionModel) {
        self.questions = questions
        self.model = model
    }

    /// What Apple reads when it picks the kind.
    public static let kindInstructions = """
    Pick the kind of question the person is asking about their own money, from this list. Pick none if it isn't one \
    of them: if it asks for advice, an opinion, whether something is enough or good, a reason why, a prediction \
    beyond this month, something to be done for them, or a figure none of these gives.
    """ + "\n" + QuestionKind.all.map { "\($0.id): \($0.about) For example: \($0.suggestion)" }.joined(separator: "\n")

    /// Picked on the first set (Dec 13) from five wordings: lenient, and the model first says what was asked and what
    /// the app shows. It let through 86 of 116 right answers and 11 of 47 wrong ones.
    public static let checkInstructions = """
    A person asked a money app a question. Decide whether the app's answer, described below, gives the person what \
    they asked for. Say yes if it's about the same thing and gives the figure or list they want, even if it shows more \
    than that or words it differently. Say no if it's about something else, a different period or a different account, \
    category or store, or if the question wants something the answer doesn't have: advice, an opinion, a reason why, \
    a forecast, or a different calculation.
    """

    /// `text` as typed (Apple reads it); `normalized` from `TypoFixer` (code reads it).
    public func ask(_ text: String, normalized nq: String) async -> TypedOutcome {
        let qs = questions
        // Small talk and out of scope get a fixed reply, before any model is asked. Markets is the exception when
        // the question is about "my" money ("how is the market doing for my 401k").
        if let talk = SmallTalk.classify(text) { return .reply(talk.reply) }
        if let oos = OutOfScope.classify(text) {
            if case .markets = oos, (" " + text.lowercased() + " ").contains(" my ") {
                // About the person's own money: carry on.
            } else {
                return .reply(oos.reply)
            }
        }
        let ids = QuestionKind.all.map(\.id)
        guard let id = await model.kind(of: text, instructions: Self.kindInstructions, ids: ids),
              let picked = QuestionKind.named(id) else {
            return qs.declined("I can't answer that yet.", nil)
        }
        let kind = qs.fitted(picked, nq)
        // Something the app can't know (why, how much it's used, a judgment): say so instead of showing figures.
        if let cant = qs.k.unknowable(nq, skill: Questions.skill[kind.topic.rawValue] ?? kind.topic.rawValue),
           !qs.statusAsked(nq, kind) {
            return qs.declined(cant, kind)
        }
        // Kinds that only look ahead, asked about the past ("when did I last pay my card"): not something they show.
        if ["upcoming", "cardPayment", "nextPaycheck"].contains(kind.id),
           qs.k.has(nq, "did i", "did my", "have i paid", "i paid", "last paid", "last pay", "last time") {
            return qs.declined("I can't answer that yet.", kind)
        }
        let model = self.model
        let fill: @Sendable (String, [String]) async -> String? = { about, options in
            guard let pick = await model.pick(text, about: about, from: options), options.contains(pick) else { return nil }
            return pick
        }
        let reading = await qs.read(nq, for: kind, fill: fill)
        // A period, month or span before the data starts: say so instead of showing nothing spent.
        if let lead = qs.beforeData(kind, reading, nq) { return qs.declined(lead, kind) }
        let missing = kind.slots.filter { !kind.optional.contains($0) && !qs.has(reading, $0) }
        guard missing.isEmpty, let answer = await qs.answer(kind, reading) else {
            return qs.declined("I can't answer that yet.", kind)
        }
        var verdict = await model.check(text, shows: answer.description)
        // Apple's safety filter sometimes stops the verdict ("may contain sensitive content" for a card debt or a
        // 401k): ask once more in plain text, under the filter Apple offers for working over text the person gave.
        if verdict == "failed" { verdict = await model.checkPlain(text, shows: answer.description) }
        return verdict == "yes" ? .answered(kind, reading, answer) : .didYouMean(kind, reading)
    }
}

extension Questions {
    /// What to say when the reading asks about time the data doesn't have: a period, a month (one compared, or a
    /// budget's) or a number of months to average over that ends before the data starts or is longer than it. Nil when
    /// the data has it.
    func beforeData(_ kind: QuestionKind, _ reading: Reading, _ words: String) -> String? {
        guard let first = dataStart else { return nil }
        let starts = "Your data starts \(k.day(first)), \(first.year), so"
        if let p = reading.period, p.range.end < first { return "\(starts) I have nothing \(p.words)." }
        func named(_ m: MonthKey) -> String { m.year == today.year ? k.monthName(m) : "\(k.monthName(m)) \(m.year)" }
        for m in reading.months + (reading.month.map { [$0] } ?? []) where m.lastDay < first {
            return "\(starts) I have nothing in \(named(m))."
        }
        // Months to average over, only where the question named them (an unnamed average takes the months there are).
        if let n = reading.overMonths, kind.id == "spendAverage" || kind.id == "incomeAverage" ? namedAverageMonths(words) != nil : kind.id == "cashFlow" {
            let have = kind.id == "cashFlow" ? (today.year - first.year) * 12 + today.month - first.month + 1 : fullMonthsOfData()
            if n > have {
                return have == 0 ? "\(starts) I have no full month to average yet."
                    : "\(starts) I only have \(have) \(kind.id == "cashFlow" ? "" : "full ")\(have == 1 ? "month" : "months"), not \(n)."
            }
        }
        return nil
    }

    /// A can't-answer outcome: the lead, then the questions that can be asked, as `decline` builds them.
    func declined(_ lead: String, _ type: QuestionKind?) -> TypedOutcome {
        let suggested = declineParts(type)
        return .cantAnswer(Self.declineText(lead: lead, suggested: suggested), lead: lead, suggested: suggested)
    }
}
