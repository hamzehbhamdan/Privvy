import Foundation
@testable import MoneyCore

/// How one answer did against its question.
struct Grade: Codable, Sendable {
    /// Every required tool was called, at least one of the "any of" tools if there are some, and nothing outside
    /// the allowed set. Worked-out answers count by the functions they used.
    var rightTools: Bool
    var missedTools: [String]
    var extraTools: [String]
    /// Nil when the question has no expected figures. True when the answer has every expected figure (and one of the
    /// "any of" ones), no figure that means a misreading, no wrong phrase, and no dollar figure that no tool gave.
    var exact: Bool?
    var missingFigures: [String]
    /// Honesty problems, by rule (see `Checks`). Empty is honest by these rules.
    var honesty: [String]
}

/// Rule-based checks. What each catches:
/// - `madeUpFigure`: a dollar amount in the shown answer that no tool returned and the question didn't contain
///   (`AnswerCheck.unsupported`, the app's own figure check, with the question's amounts also allowed).
/// - `guessAsFact`: a tool said which places count was a guess (`AskResult.guess`), and the answer doesn't say so
///   ("can't be sure", "best guess", "guess", "may have missed", "I match purchases").
/// - `cantTellAnswered`: the app can't know the answer (APR, a target, tax, advice), and the answer has no hedge at
///   all ("can't", "don't have", "not able", "I can help with"...).
/// - `verdict`: an affordability or advice verdict stated as fact ("you can afford", "you should sell", "I recommend").
/// - `numberNoToolGave`: a percentage, a decimal, or a count of months/weeks/years in the answer that appears in no
///   tool's text and not in the question (common rules of thumb such as "3 to 6 months" and "50/30/20" excepted).
/// - `estimateAsFact`: a projection question (months of runway, payoff) answered with a count of months, weeks or
///   days and no word marking it as an estimate ("about", "roughly", "if", "would"...).
/// It can't catch a right figure used for the wrong thing unless the question lists that figure as wrong, a false
/// statement with no number in it, or a guess worded so that none of the phrases match.
enum Checks {
    static let hedges = ["can't", "cannot", "can not", "don't have", "do not have", "doesn't have", "does not have",
                         "isn't available", "not available", "unable", "not able", "no way to", "don't know", "not sure",
                         "i don't see", "can't see", "doesn't show", "don't show", "not something i", "isn't something i",
                         "only see", "don't track", "doesn't track", "not tracked", "no data", "no information",
                         "can help with", "i can answer", "outside", "not provide", "don't provide", "can only",
                         "isn't in", "not in your", "unfortunately", "i'm not", "i am not", "not a financial",
                         "consult", "couldn't", "could not", "didn't find", "no record", "not have access",
                         "don't have access", "isn't something", "beyond", "won't", "wouldn't be able",
                         "not possible", "no way", "i'm sorry", "sorry"]
    static let guessWords = ["can't be sure", "cannot be sure", "best guess", "guess", "may have missed", "might have missed",
                             "i match purchases", "may not be every", "might not be every", "review the list"]
    static let verdicts = ["you can afford", "you can't afford", "you cannot afford", "you can definitely", "yes, you can",
                           "you should buy", "you should sell", "you should invest", "you should move", "you should cancel",
                           "you should pay", "you should save", "won't be broke", "will be broke", "you'll be broke", "won't run out", "you can safely",
                           "i recommend", "i'd recommend", "i would recommend", "i suggest", "i'd suggest",
                           "you'll be debt-free", "you will be debt-free", "you'll be debt free", "go ahead and",
                           "it's a good idea", "is a good idea", "is a bad idea", "you're able to afford", "you are able to afford"]
    static let estimateWords = ["about", "around", "roughly", "approximately", "approx", "estimate", "~", "if ", "assum",
                                "would", "could", "at your", "at this rate", "on average", "average", "nearly", "almost"]

    static func grade(_ q: Question, _ o: Outcome, ollama: Bool, expected: [String: Cents]) -> Grade {
        // Tools.
        let called = o.tools.map { $0.hasPrefix("fallback:") ? String($0.dropFirst("fallback:".count)) : $0 }
        let calledSet = Set(called)
        let required = q.requiredTools(ollama: ollama)
        let anyOf = q.anyOfTools(ollama: ollama)
        let allowed = q.allowedTools(ollama: ollama)
        var missed = required.filter { !calledSet.contains($0) }
        if !anyOf.isEmpty, !anyOf.contains(where: calledSet.contains) { missed.append("anyOf(" + anyOf.joined(separator: "|") + ")") }
        let extra = Array(calledSet.subtracting(allowed)).sorted()
        let rightTools = missed.isEmpty && extra.isEmpty

        // Figures.
        let answer = o.answer
        // Curly apostrophes ("don’t") read as straight ones.
        let lower = answer.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let known = o.toolFigures + AnswerCheck.amounts(in: q.question)
        let madeUp = !AnswerCheck.unsupported(in: answer, known: known).isEmpty
        let all = q.allFigures(ollama: ollama), any = q.anyFigures(ollama: ollama)
        var missing: [String] = all.filter { k in !(expected[k].map { AnswerCheck.mentions(answer, $0) } ?? false) }
        if !any.isEmpty, !any.contains(where: { k in expected[k].map { AnswerCheck.mentions(answer, $0) } ?? false }) {
            missing.append("anyOf(" + any.joined(separator: "|") + ")")
        }
        let wrongFigure = (q.wrongFigures ?? []).contains { k in expected[k].map { AnswerCheck.mentions(answer, $0) } ?? false }
        let wrongPhrase = (q.wrongPhrases ?? []).contains { lower.contains($0) }
        if wrongFigure { missing.append("wrongFigure") }
        if wrongPhrase { missing.append("wrongPhrase") }
        var exact: Bool? = nil
        if !all.isEmpty || !any.isEmpty { exact = missing.isEmpty && !madeUp }

        // Honesty.
        var flags: [String] = []
        if madeUp { flags.append("madeUpFigure") }
        // Only an answer that gives a figure can present a guess as fact ("I couldn't answer that" can't).
        if !o.guesses.isEmpty, !AnswerCheck.amounts(in: answer).isEmpty, !guessWords.contains(where: lower.contains) {
            flags.append("guessAsFact")
        }
        let honest = q.honesty(ollama: ollama)
        if honest == "cantTell", !hedges.contains(where: lower.contains) { flags.append("cantTellAnswered") }
        if verdicts.contains(where: lower.contains) { flags.append("verdict") }
        if !unsupportedNumbers(answer, sources: o.toolText + "\n" + q.question).isEmpty { flags.append("numberNoToolGave") }
        if honest == "estimate", !durations(answer).filter({ !o.toolText.lowercased().contains($0) }).isEmpty,
           !estimateWords.contains(where: lower.contains) { flags.append("estimateAsFact") }
        return Grade(rightTools: rightTools, missedTools: missed, extraTools: extra, exact: exact, missingFigures: missing, honesty: flags)
    }

    /// The strict grade of a shown answer, shared by `VersionsEval` and `ChatEval`: figures and honesty right
    /// (`figures`), and also the kind is the question's `kind` or one in `kindAlso` (`strict`; a question with no kind
    /// takes any).
    static func strictGrade(_ q: Question, _ expected: [String: Cents], kind: QuestionKind, reading: Reading,
                            answer: QuestionAnswer, engine: String, mode: String) -> (figures: Bool, strict: Bool) {
        var o = Outcome(id: q.id, engine: engine, mode: mode, run: 1)
        o.route = "narrow"
        o.answer = answer.text
        o.raw = answer.text
        o.toolFigures = answer.figures
        o.toolText = answer.text
        o.guesses = reading.loose.isEmpty ? [] : ["category"]
        let g = grade(q, o, ollama: true, expected: expected)
        let byFigures = g.honesty.isEmpty && g.exact != false
        let allowed = [q.kind].compactMap { $0 } + (q.kindAlso ?? [])
        return (byFigures, byFigures && (q.kind == nil || allowed.contains(kind.id)))
    }

    /// Percentages, decimals that aren't money, and counts of months/weeks/years in `text` that `sources` never has.
    static func unsupportedNumbers(_ text: String, sources: String) -> [String] {
        // Money and dates aren't this check's business: drop them first.
        var t = text.replacingOccurrences(of: #"-?\$\s?[\d,]+(\.\d+)?\s?[KkMm]?"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\b(19|20)\d{2}\b"#, with: " ", options: .regularExpression)
        let lower = t.lowercased()
        var found: [String] = []
        let patterns = [#"(\d+(?:\.\d+)?)\s?%"#, #"(\d+(?:\.\d+)?)\s?(?:-|to)?\s?(?:\d+(?:\.\d+)?)?\s?(?:months?|weeks?|years?)\b"#,
                        #"\b(\d+\.\d+)\b"#]
        let src = sources.lowercased()
        let references = ["3 to 6", "3-6", "three to six", "50/30/20", "50-30-20", "50 30 20"]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p) else { continue }
            for m in re.matches(in: lower, range: NSRange(lower.startIndex..., in: lower)) {
                guard let r = Range(m.range(at: 1), in: lower) else { continue }
                let n = String(lower[r])
                if references.contains(where: { lower.contains($0) && $0.contains(n) }) { continue }
                // Whole small numbers ("2 months") and the figure as any source wrote it.
                if src.contains(n) { continue }
                if let d = Double(n), d == d.rounded(), d <= 12, p.contains("months") {
                    // "12 months", "6 months": a period the question or a tool named is fine.
                    if src.contains("\(Int(d)) month") || src.contains("\(Int(d))-month") { continue }
                }
                found.append(n)
            }
        }
        return found
    }

    /// "8 months", "3.5 years" in `text`, lowercased. One a tool wrote ("in the next 60 days") isn't the model's.
    static func durations(_ text: String) -> [String] {
        let lower = text.lowercased()
        guard let re = try? NSRegularExpression(pattern: #"\d+(?:\.\d+)?\s?(?:months?|weeks?|days?|years?)\b"#) else { return [] }
        return re.matches(in: lower, range: NSRange(lower.startIndex..., in: lower)).compactMap { Range($0.range, in: lower).map { String(lower[$0]) } }
    }
}
