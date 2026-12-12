import Foundation
@testable import MoneyCore

/// Whether, and why, the app showed something other than the model's words, worked out from what a saved row holds
/// (`raw`, `answer`, `toolFigures`, `tools`, and the trace's `replacedBecause`). One rule for every state of the app
/// (before, fixes, after), so the newest `summarize` reads results from any of them the same way. The engine's own
/// trace is only used for the one reason it alone knows (`headlineMissing`, which exists only in the after state).
enum Swap {
    enum Kind: String, CaseIterable {
        /// The model's words had a dollar figure no tool gave (or a number with no tool called).
        case madeUpFigure
        /// The words were fine but left out the figure the tools were asked for (after state only).
        case headlineMissing
        /// The model gave no words, so another answer was used.
        case noModelAnswer
        /// The words were fine, but the tools' own sentences were shown instead: a guess about which places count, or a
        /// reply with no words in it that the one answering tool's sentence stood in for.
        case toolsSentence
    }

    /// nil when the model's words were shown as written (verbatim), or with a caveat added after them: the answer then
    /// starts with the words. A caveat doesn't count as a swap.
    static func classify(_ o: Outcome) -> Kind? {
        if o.replacedBecause == Kind.headlineMissing.rawValue { return .headlineMissing }
        let raw = o.raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let answer = o.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return o.route.hasPrefix("ollamaFailed") ? .noModelAnswer : nil }
        if answer.hasPrefix(raw) { return nil }
        // The engine's own rules for a made-up figure: a dollar figure no tool gave, or, with no tool called, any number.
        let called = o.tools.contains { !$0.hasPrefix("fallback:") }
        if !AnswerCheck.unsupported(in: raw, known: o.toolFigures).isEmpty { return .madeUpFigure }
        if !called, raw.replacingOccurrences(of: #"\$\s?\d[\d,]*(\.\d+)?"#, with: "", options: .regularExpression)
            .contains(where: \.isNumber) { return .madeUpFigure }
        return .toolsSentence
    }
}
