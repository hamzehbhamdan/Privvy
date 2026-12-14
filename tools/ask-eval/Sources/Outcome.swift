import Foundation
@testable import MoneyCore

/// One question answered once, as the app would show it, with what it took.
struct Outcome: Codable, Sendable {
    var id: String
    var engine: String
    var mode: String
    var run: Int
    /// smallTalk, ollama, or "ollamaFailed>..." (chart, exportFallback, fallback, unanswered) when the model's answer
    /// wasn't used and another one was; timeout.
    var route: String = ""
    /// Tool calls in order (the model's; for a worked-out answer, the functions it used, marked "fallback:").
    var tools: [String] = []
    var toolArgs: [String] = []
    /// The model's own words, before the figure check.
    var raw: String = ""
    /// What the app shows.
    var answer: String = ""
    /// The app showed something other than the model's words (`Swap.classify`). A caveat added after the words doesn't
    /// count, and neither does a pass-through; the same rule reads every state of the app.
    var replaced = false
    var seconds: Double = 0
    /// Time in the model call(s), tool calls included (Apple runs tools inside `respond`).
    var modelSeconds: Double = 0
    /// Time inside the tools themselves (the data, and on a cold phrase the merchant matcher's own model calls).
    var toolSeconds: Double = 0
    /// Ollama: from the request to the first token of the first round (load + prompt evaluation, as Ollama reports).
    var firstTokenSeconds: Double? = nil
    /// Apple: the session's input tokens for this question (instructions, tool definitions, question, tool results)
    /// and what was cached; Ollama: prompt tokens evaluated across rounds (cached prefixes aren't counted again).
    var inputTokens: Int? = nil
    var cachedTokens: Int? = nil
    var outputTokens: Int? = nil
    /// Ollama: prompt tokens of the first round alone (instructions + tools + question when nothing was cached).
    var firstPromptTokens: Int? = nil
    var rounds: Int? = nil
    /// Why the model's own words weren't shown as written (`AskTrace.Replacement`'s raw value), or nil.
    var replacedBecause: String? = nil
    /// Calls the call guard skipped (`AskTrace.Call.skipped`).
    var skippedCalls: Int? = nil
    var error: String? = nil
    var note: String? = nil
    /// Phrases whose places were a guess (`AskResult.guess`).
    var guesses: [String] = []
    /// Every dollar figure the tools produced (cents), for the checks.
    var toolFigures: [Cents] = []
    /// The tools' text (what the model read, and the app's sentences), for the number check.
    var toolText: String = ""
}

extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
