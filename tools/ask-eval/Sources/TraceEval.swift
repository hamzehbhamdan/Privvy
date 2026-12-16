import Foundation
@testable import MoneyCore

/// Each question through typed Ask step by step, as the app runs it with a bundled model folder and no Apple: what each
/// step read and what it made. For the explainer page (tools/ask-eval/explain), not for grading.
enum TraceEval {
    struct Guess: Codable {
        var id: String
        var confidence: Double
    }

    struct Line: Codable {
        var id: String
        var question: String
        /// Small talk or out of scope (which one), and the fixed reply; then nothing else runs.
        var caught: String?
        var reply: String?
        /// What code reads: typos and slang as known words (`TypoFixer`).
        var normalized: String?
        /// What the word and letter models read: the person's names as placeholders (`KindPlaceholders`).
        var placeholders: String?
        /// The letter model's first pieces of that (`KindCharGrams`).
        var letterPieces: String?
        /// Each model's top three on its own, then the combined top three.
        var words: [Guess] = []
        var meaning: [Guess] = []
        var letters: [Guess] = []
        var combined: [Guess] = []
        var cutoff: Double
        var outcome: String = ""
        var type: String?
        /// The question as the app reads it (`Questions.sentence`), blanks in place.
        var sentence: String?
        /// The same sentence in parts: ["w", words] or ["b", a blank's text, its slot]. Every blank can be tapped.
        var parts: [[String]] = []
        var details: [String] = []
        var answer: String?
        /// What `finances ask` prints for it.
        var printed: String?
        var askBack: String?
        var choices: [String] = []
        /// Where it stopped, step by step as `TypedAsk.ask` checks: fixed, none, unknowable, pastLookAhead,
        /// beforeData, missing, noAnswer, lowScore, askBack or shown. `why` is that check's own words.
        var stop: String = ""
        var why: String?
        /// The details a question needs that code couldn't read (for `missing`).
        var missing: [String] = []
        /// The answer code worked out before the score check (shown only at 0.80 or more).
        var worked: String?
    }

    @MainActor
    static func run(questions: [Question], insights: Insights, setup: KindModels.Setup, out: String) async throws {
        let matcher = MerchantMatcher(persistent: false)
        let day = insights.today
        await matcher.prepare(insights.summary.merchantCandidates(in: DayRange(day.adding(days: -364), day)))
        let qs = Questions(data: AskData(insights: insights, matcher: matcher))
        guard let classifier = setup.classifier(insights) else { throw HarnessError("no classifier in the model folder") }
        let ph = KindPlaceholders(insights: insights)
        // Each part alone, reading the question the way the manifest says it does.
        var parts: [(String, any KindClassifier)] = []
        for (part, model) in zip(setup.manifest.parts, setup.parts) {
            guard let model else { continue }
            switch part.reads {
            case .plain: parts.append(("meaning", model))
            case .words: parts.append(("words", PlaceholderClassifier(model, placeholders: ph)))
            case .chars: parts.append(("letters", PlaceholderClassifier(CharGramClassifier(model), placeholders: ph)))
            }
        }
        func top(_ g: [KindGuess]) -> [Guess] { g.prefix(3).map { Guess(id: $0.id, confidence: $0.confidence) } }
        // Apple is never asked: the classifier with the manifest's cutoff, and a model that answers nothing.
        let ask = TypedAsk(questions: qs, model: PipelineEval.Never(), classifier: classifier,
                           mode: setup.manifest.mode(appleRescue: false))
        var lines: [String] = []
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        for q in questions {
            var l = Line(id: q.id, question: q.question, cutoff: setup.manifest.cutoff)
            if let t = SmallTalk.classify(q.question) {
                l.caught = "smallTalk.\(t)"
                l.reply = t.reply
            } else if let o = OutOfScope.classify(q.question) {
                if case .markets = o, (" " + q.question.lowercased() + " ").contains(" my ") {
                    // About the person's own money: carries on, as TypedAsk does.
                } else {
                    l.caught = "outOfScope.\(o)"
                    l.reply = o.reply
                }
            }
            let nq = NarrowEval.normalized(q.question, qs)
            l.normalized = nq
            let p = ph.apply(q.question)
            l.placeholders = p
            l.letterPieces = KindCharGrams.apply(p).split(separator: " ").prefix(12).joined(separator: " ")
            for (name, c) in parts {
                let g = top(await c.kinds(of: q.question))
                switch name {
                case "words": l.words = g
                case "meaning": l.meaning = g
                default: l.letters = g
                }
            }
            l.combined = top(await classifier.kinds(of: q.question))
            // The checks in `TypedAsk.ask`'s order, to say which one stopped it; the real outcome below must agree.
            if l.caught != nil {
                l.stop = "fixed"
            } else if let g = l.combined.first, let kind = QuestionKind.named(g.id) {
                if let cant = qs.k.unknowable(nq, skill: Questions.skill[kind.topic.rawValue] ?? kind.topic.rawValue),
                   !qs.statusAsked(nq, kind) {
                    l.stop = "unknowable"; l.why = cant
                } else if ["upcoming", "cardPayment", "nextPaycheck"].contains(kind.id),
                          qs.k.has(nq, "did i", "did my", "have i paid", "i paid", "last paid", "last pay", "last time") {
                    l.stop = "pastLookAhead"
                } else {
                    let reading = await qs.read(nq, for: kind, fill: nil)
                    let missing = kind.slots.filter { !kind.optional.contains($0) && !qs.has(reading, $0) }
                    if let lead = qs.beforeData(kind, reading, nq) {
                        l.stop = "beforeData"; l.why = lead
                    } else if !missing.isEmpty {
                        l.stop = "missing"; l.missing = missing.map { "\($0)" }
                    } else if let answer = await qs.answer(kind, reading) {
                        l.worked = answer.text
                        if g.confidence < setup.manifest.cutoff { l.stop = "lowScore" }
                        else if await qs.askBack(kind, reading, nq) != nil { l.stop = "askBack" }
                        else { l.stop = "shown" }
                    } else {
                        l.stop = "noAnswer"; l.why = qs.unansweredLine(kind)
                    }
                }
            } else {
                l.stop = "none"
            }
            let outcome = await ask.ask(q.question, normalized: nq)
            l.printed = outcome.printed(qs)
            func pieces(_ kind: QuestionKind, _ r: Reading) -> [[String]] {
                qs.sentence(kind, r).map {
                    switch $0 {
                    case .words(let w): ["w", w]
                    case .blank(let b): ["b", b.text, "\(b.slot)"]
                    }
                }
            }
            switch outcome {
            case .reply(let text):
                l.outcome = "reply"
                l.reply = text
            case .answered(let kind, let r, let answer):
                l.outcome = "answered"
                l.type = kind.id
                l.sentence = SentencePart.plain(qs.sentence(kind, r))
                l.parts = pieces(kind, r)
                l.details = qs.describe(r)
                l.answer = answer.text
            case .didYouMean(let kind, let r):
                l.outcome = "didYouMean"
                l.type = kind.id
                l.sentence = SentencePart.plain(qs.sentence(kind, r))
                l.parts = pieces(kind, r)
                l.details = qs.describe(r)
            case .cantAnswer(let text, _, _):
                l.outcome = "cantAnswer"
                l.answer = text
            case .askBack(let kind, let back):
                l.outcome = "askBack"
                l.type = kind.id
                l.askBack = back.question
                l.choices = back.choices.map(\.label)
                if let first = back.choices.first {
                    l.sentence = SentencePart.plain(qs.sentence(kind, first.reading))
                    l.parts = pieces(kind, first.reading)
                    l.details = qs.describe(first.reading)
                    l.answer = first.answer.text
                }
            }
            let agrees: Bool = switch (l.stop, l.outcome) {
            case ("fixed", "reply"), ("shown", "answered"), ("askBack", "askBack"), ("missing", "didYouMean"), ("lowScore", "didYouMean"): true
            case ("none", "cantAnswer"), ("unknowable", "cantAnswer"), ("pastLookAhead", "cantAnswer"), ("beforeData", "cantAnswer"),
                 ("noAnswer", "cantAnswer"): true
            default: false
            }
            if !agrees { throw HarnessError("\(q.id): the trace says \(l.stop) but typed Ask gave \(l.outcome)") }
            lines.append(String(decoding: try enc.encode(l), as: UTF8.self))
        }
        try (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        print("traced \(lines.count) questions -> \(out)")
    }
}
