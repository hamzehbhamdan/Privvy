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
    /// Does the app's answer text give what the person asked? "yes", "partly", "no" or "failed". Reads the answer's
    /// words with their figures, on the device; Apple writes none. Asks once, doesn't retry.
    func answerCheck(_ question: String, answer: String) async -> String
    /// Is the app's restated question (`QuestionSentence`) the question that was asked? "same", "different" or
    /// "failed". Asks once, doesn't retry.
    func restatementCheck(_ question: String, restated: String) async -> String
}

/// A small classifier's part in typed Ask: which kind the words ask, and how sure it is. Trained on this Mac by
/// tools/kind-classifier (Create ML); the app implements it with NaturalLanguage (`NLKindClassifier`); tests fake it.
public protocol KindClassifier: Sendable {
    /// Kinds (`QuestionKind.id`, or "none") with their confidence from 0 to 1, most likely first. Empty when the model
    /// isn't there or fails.
    func kinds(of question: String) async -> [KindGuess]
}

/// One of the classifier's kinds and how sure it is of it.
public struct KindGuess: Sendable, Equatable {
    public var id: String
    public var confidence: Double
    public init(id: String, confidence: Double) {
        self.id = id
        self.confidence = confidence
    }
}

/// Who picks the kind in typed Ask, and what stands in for Apple's check. The four are measured against each other on
/// one frozen set (tools/kind-classifier/models/README.md); the app stays on `apple` until
/// one shows 95% right of what it shows.
public enum TypedMode: Sendable, Equatable {
    /// Apple picks the kind, fills one missing detail and checks the answer.
    case apple
    /// The classifier picks the kind. Code reads every detail (one it can't read is a blank to tap, with no figure),
    /// and nothing checks the answer: Apple isn't asked at all.
    case classifier
    /// As `classifier`, but the answer is shown only when the classifier is at least this sure. Below it, the sentence
    /// is offered with no figure.
    case classifierCutoff(Double)
    /// Apple and the classifier must pick the same kind (as code fits each); then Apple fills and checks as in `apple`.
    /// When they differ, Apple's sentence is offered with no figure.
    case agree
    /// As `classifierCutoff(cutoff)`, but below the cutoff (and at or above `floor`) Apple is asked which kind the words
    /// ask, and the answer is shown when Apple's own pick is the classifier's. Apple never fills a detail or checks an
    /// answer, and isn't asked at all when the classifier is sure, so most questions cost no Apple call.
    case classifierRescue(cutoff: Double, floor: Double)
    /// The classifier picks the kind, and Apple only checks, in bands by the classifier's confidence `p` (as
    /// `r_layered` in tools/ask-eval/strategies/overnight.py measured it). At or above `sure`, Apple's answer check is
    /// asked once and the answer is shown unless it says "no" or "partly" (a failed check shows). From `unsure` up to
    /// `sure`, Apple's restatement check must say "same" and then its answer check "yes". Below `unsure`, no figure
    /// and no Apple call. Apple never picks the kind, fills a detail or writes an answer.
    case layered(unsure: Double, sure: Double)

    /// Apple picks the kind, fills and checks.
    var asksApple: Bool { self == .apple || self == .agree }
}

/// What typed Ask does with a question.
public enum TypedOutcome: Sendable, Equatable {
    /// Small talk or out of scope: the fixed reply.
    case reply(String)
    /// Apple said yes: the figure is shown. `unsure` is true when it was shown while unsure: from the classifier's
    /// unsure band (past both of Apple's checks) or as Guard B's stand-in. The chat asks "How did I do?" under those.
    case answered(QuestionKind, Reading, QuestionAnswer, unsure: Bool)
    /// The check said no or failed: offer the sentence, with no figure.
    case didYouMean(QuestionKind, Reading)
    /// No kind, can't know, past, before the data, missing details: say so, with questions to try. `text` is the whole
    /// message: `lead` (what's wrong), then the list of `suggested` questions (`Questions.declineText`).
    case cantAnswer(String, lead: String, suggested: [QuestionKind])
    /// Answered, but the words left one thing open that changes the figures: a short question with answers to tap,
    /// each already worked out (`Questions.askBack`). Where nobody can tap, the first answer stands.
    case askBack(QuestionKind, AskBack)
}

/// The typed path: small talk and out of scope first, then Apple (or the classifier, by `mode`) picks a kind, code
/// adjusts the pick, declines what it can't know, reads the details (Apple fills a missing one), answers, and Apple
/// checks the description (or the classifier's confidence decides). With `gate`, code first hides an answer that
/// ignores a named category or store. In `.layered` mode the classifier's confidence picks which of Apple's checks
/// run on the answer (the answer check alone, the restatement then the answer, or none).
public struct TypedAsk: Sendable {
    /// The lead of the general decline: no kind could be picked, or a detail was missing. Specific declines have their own.
    public static let generalDecline = "I can't answer that yet."

    public let questions: Questions
    let model: any QuestionModel
    let classifier: (any KindClassifier)?
    let mode: TypedMode
    /// The gate: code only, in every mode, after the type is picked and read (in `.apple` and `.agree` Apple has
    /// already picked, and may have filled a detail) and before Apple is asked to check anything. When the question names a category or store (the
    /// spending reader finds `things`) and the shown type reads no store, stream or account, the answer would leave
    /// out part of what was asked, so no figure is shown (`unused_thing` in tools/ask-eval/strategies/overnight.py).
    let gate: Bool

    /// The type the gate reads the named category or store with.
    static let spendOn: QuestionKind = {
        guard let kind = QuestionKind.named("spendOn") else { preconditionFailure("the gate needs the spendOn type") }
        return kind
    }()

    /// `classifier` is needed by every mode but `apple`; without one, those modes pick no kind.
    public init(questions: Questions, model: any QuestionModel, classifier: (any KindClassifier)? = nil, mode: TypedMode = .apple,
                gate: Bool = false) {
        self.questions = questions
        self.model = model
        self.classifier = classifier
        self.mode = mode
        self.gate = gate
    }

    /// What Apple reads when it picks the kind.
    public static let kindInstructions = """
    Pick the kind of question the person is asking about their own money, from this list. Pick none if it isn't one \
    of them: if it asks for advice, an opinion, whether something is enough or good, a reason why, a prediction \
    beyond this month, something to be done for them, or a figure none of these gives.
    """ + "\n" + QuestionKind.all.map { "\($0.id): \($0.about) For example: \($0.suggestion)" }.joined(separator: "\n")

    /// Apple's restatement check, as measured in the ask-eval blind7 round: is the app's question exactly what was
    /// asked? Changing a word means measuring again (`checkPromptsAreTheMeasuredOnes` pins it).
    public static let restatementCheckInstructions = """
    A person typed a question about their own money. The app restated it as one of the questions it can answer, \
    which is the only thing it will answer. Decide whether the app's question asks for exactly what the person asked: \
    the same figure or list, for the same period, the same store or category, the same account or bill. Wording, \
    spelling and extra politeness don't matter. Where the person names no period, store or account, the app picking \
    one is fine, and so is the app giving more than was asked (this month and this year, when one was asked). It is different \
    if the person wants something the app's question doesn't give: another figure or calculation, a list instead of \
    a total, a reason why, advice, a judgment, a forecast, or a different period, place, account, bill or amount.
    """

    /// Apple's answer check, as measured in the ask-eval blind7 round: does the answer give what was asked?
    public static let answerCheckInstructions = """
    A person typed a question about their own money, and the app answered it from their data. Judge only whether \
    the answer gives what the person asked for. yes: it gives it (extra details, or a period, store or account the \
    app chose where the person named none, are fine). partly: it gives some of it but leaves out something asked. \
    no: it answers a different question, or what was asked isn't in it (another figure, rate or limit, a reason, \
    a list of items, advice, a forecast, a different period, store, account or amount). Don't judge whether the \
    numbers are correct; you can't see the data.
    """

    /// Picked on the first set (Dec 13) from five wordings: lenient, and the model first says what was asked and what
    /// the app shows. It let through 86 of 116 right answers and 11 of 47 wrong ones.
    public static let checkInstructions = """
    A person asked a money app a question. Decide whether the app's answer, described below, gives the person what \
    they asked for. Say yes if it's about the same thing and gives the figure or list they want, even if it shows more \
    than that or words it differently. Say no if it's about something else, a different period or a different account, \
    category or store, or if the question wants something the answer doesn't have: advice, an opinion, a reason why, \
    a forecast, or a different calculation.
    """

    /// The fixed reply to small talk or out of scope, nil when the words ask something. Markets is the exception when
    /// the question is about "my" money ("how is the market doing for my 401k").
    public func fixedReply(_ text: String) -> String? {
        if let talk = SmallTalk.classify(text) { return talk.reply }
        if let oos = OutOfScope.classify(text) {
            if case .markets = oos, (" " + text.lowercased() + " ").contains(" my ") {
                // About the person's own money: carry on.
                return nil
            }
            return oos.reply
        }
        return nil
    }

    /// `text` as typed (Apple reads it); `normalized` from `TypoFixer` (code reads it).
    public func ask(_ text: String, normalized nq: String) async -> TypedOutcome {
        let qs = questions
        // Small talk and out of scope get a fixed reply, before any model is asked.
        if let reply = fixedReply(text) { return .reply(reply) }
        let ids = QuestionKind.all.map(\.id)
        let mode = self.mode
        var appleID: String?
        if mode.asksApple { appleID = await model.kind(of: text, instructions: Self.kindInstructions, ids: ids) }
        var ranking: [KindGuess] = []
        if mode != .apple { ranking = await classifier?.kinds(of: text) ?? [] }
        let guess = ranking.first
        guard let id = mode.asksApple ? appleID : guess?.id, let picked = QuestionKind.named(id) else {
            return qs.declined(Self.generalDecline, nil)
        }
        // The classifier was trained on the authors' types, details included, so its pick stands;
        // `fitted` only moves Apple's picks. A detail code can't read still ends in "did you mean".
        let kind = mode.asksApple ? qs.fitted(picked, nq) : picked
        let attempt = await attempt(kind, text, normalized: nq, fill: mode.asksApple)
        let reading: Reading, answer: QuestionAnswer, back: AskBack?
        switch attempt {
        case .declined(let lead): return qs.declined(lead, kind)
        case .missing(let r):
            // Without Apple, a detail code can't read is a blank in the offered sentence, to tap from the person's list.
            return mode.asksApple ? qs.declined(Self.generalDecline, kind) : .didYouMean(kind, r)
        case .answer(let r, let a): (reading, answer, back) = (r, a, nil)
        case .askBack(let b, let r, let a): (reading, answer, back) = (r, a, b)
        }
        // An answer to show: first, a question back when the words left open something that changes it.
        func shown(unsure: Bool = false) -> TypedOutcome {
            if let back { return .askBack(kind, back) }
            return .answered(kind, reading, answer, unsure: unsure)
        }
        // What `StrategyEval.grade` sends and gates on: for an ask-back, the first choice's reading and answer.
        let (graded, gradedAnswer) = back?.choices.first.map { ($0.reading, $0.answer) } ?? (reading, answer)
        // The gate, code only, before any Apple call: something named that the shown type ignores (a store or
        // category, an account, a bill, "than usual", "higher than … ago"). A neighbour type may stand in.
        if gate, await qs.named(nq).ignored(by: kind, reading: graded) {
            // Layered: below the unsure band the pick never shows an answer, so no neighbour is shown either.
            if case .layered(let unsure, _) = mode, (guess?.confidence ?? 0) < unsure { return .didYouMean(kind, reading) }
            return await standIn(for: kind, ranking: ranking, text, normalized: nq)
                ?? .didYouMean(kind, reading)
        }
        switch mode {
        case .classifier:
            return shown()
        case .classifierCutoff(let cutoff):
            if (guess?.confidence ?? 0) >= cutoff { return shown() }
            return .didYouMean(kind, reading)
        case .classifierRescue(let cutoff, let floor):
            let sure = guess?.confidence ?? 0
            if sure >= cutoff { return shown() }
            guard sure >= floor, await model.kind(of: text, instructions: Self.kindInstructions, ids: ids) == kind.id else {
                return .didYouMean(kind, reading)
            }
            return shown()
        case .layered(let unsure, let sure):
            let p = guess?.confidence ?? 0
            if p < unsure { return .didYouMean(kind, reading) }
            if p >= sure {
                let v = await model.answerCheck(text, answer: gradedAnswer.text)
                return v == "no" || v == "partly" ? .didYouMean(kind, reading) : shown()
            }
            let restated = SentencePart.plain(qs.sentence(kind, graded))
            guard await model.restatementCheck(text, restated: restated) == "same",
                  await model.answerCheck(text, answer: gradedAnswer.text) == "yes" else {
                return .didYouMean(kind, reading)
            }
            return shown(unsure: true)
        case .agree:
            // The same kind as code fits each, or no figure.
            guard let g = guess, let theirs = QuestionKind.named(g.id), qs.fitted(theirs, nq).id == kind.id else {
                return .didYouMean(kind, reading)
            }
        case .apple:
            break
        }
        var verdict = await model.check(text, shows: answer.description)
        // Apple's safety filter sometimes stops the verdict ("may contain sensitive content" for a card debt or a
        // 401k): ask once more in plain text, under the filter Apple offers for working over text the person gave.
        if verdict == "failed" { verdict = await model.checkPlain(text, shows: answer.description) }
        if verdict == "yes" { return shown() }
        return .didYouMean(kind, reading)
    }

    /// The classifier's kinds for these words, most likely first; empty without one.
    public func ranked(_ text: String) async -> [KindGuess] {
        await classifier?.kinds(of: text) ?? []
    }

    /// Asks one kind, whatever picked it: the checks `ask` makes once a kind is chosen, then the answer. `fill` lets
    /// Apple fill one missing detail from the person's list; without it, code reads every detail on its own.
    public func attempt(_ kind: QuestionKind, _ text: String, normalized nq: String, fill useApple: Bool) async -> TypedAttempt {
        let qs = questions
        // Something the app can't know (why, how much it's used, a judgment): say so instead of showing figures.
        if let cant = qs.stopsUnknowable(nq, kind) { return .declined(cant) }
        // Kinds that only look ahead, asked about the past ("when did I last pay my card"): not something they show.
        if ["upcoming", "cardPayment", "nextPaycheck"].contains(kind.id),
           qs.k.has(nq, "did i", "did my", "have i paid", "i paid", "last paid", "last pay", "last time") {
            return .declined("I can only tell what's coming up, not what's already happened.")
        }
        let model = self.model
        let fill: @Sendable (String, [String]) async -> String? = { about, options in
            guard let pick = await model.pick(text, about: about, from: options), options.contains(pick) else { return nil }
            return pick
        }
        let reading = await qs.read(nq, for: kind, fill: useApple ? fill : nil)
        // A period, month or span before the data starts: say so instead of showing nothing spent.
        if let lead = qs.beforeData(kind, reading, nq) { return .declined(lead) }
        let missing = kind.slots.filter { !kind.optional.contains($0) && !qs.has(reading, $0) }
        guard missing.isEmpty else { return .missing(reading) }
        // No answer for a reason the person can fix (no paycheck found yet): say that reason.
        guard let answer = await qs.answer(kind, reading) else {
            return .declined(qs.unansweredLine(kind) ?? Self.generalDecline)
        }
        if let back = await qs.askBack(kind, reading, nq) { return .askBack(back, reading, answer) }
        return .answer(reading, answer)
    }
}

/// What asking one kind of the words came to.
public enum TypedAttempt: Sendable, Equatable {
    /// The kind answers: what was read, and the answer.
    case answer(Reading, QuestionAnswer)
    /// It answers, but the words left one thing open that changes the figures: the question back, with the reading and
    /// answer as they stand without it.
    case askBack(AskBack, Reading, QuestionAnswer)
    /// A detail the kind needs couldn't be read.
    case missing(Reading)
    /// It can't, for this reason (the lead line of the decline).
    case declined(String)
}

extension Questions {
    /// The decline for something the app can't know (why, how much it's used, a judgment), unless the words ask the
    /// status of it; nil when the type can be asked. One copy for `TypedAsk.attempt`, the gate and the eval harness.
    public func stopsUnknowable(_ nq: String, _ kind: QuestionKind) -> String? {
        guard let cant = k.unknowable(nq, skill: Questions.skill[kind.topic.rawValue] ?? kind.topic.rawValue),
              !statusAsked(nq, kind) else { return nil }
        return cant
    }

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
        // A comparison whose month has less than half its days in the data ("this month so far" counts to today).
        if kind.id == "monthCompare" {
            for m in reading.months where m.firstDay < first {
                let end = min(m.lastDay, today)
                if DayRange(first, end).dayCount * 2 < DayRange(m.firstDay, end).dayCount {
                    return "\(starts) I only have part of \(named(m)), too little to compare."
                }
            }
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
