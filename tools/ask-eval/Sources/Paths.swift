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
    /// The figure check (`AskAnswer.shown`) put the tools' own sentences in place of the model's words. (A caveat
    /// added after the model's words doesn't count.)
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

/// The Ask engine asked one question the way the app does, in a new chat: `AskEngine.ask` itself, with Apple
/// Intelligence off and the person's Ollama model on. The harness reads `AskEngine.lastTrace` for what happened.
enum AskPath {
    /// Apple Intelligence, off: the engine goes straight to the other answers when Ollama can't.
    @MainActor struct NoApple: AskAppleModel {
        var isAvailable: Bool { false }
        func session(instructions: String, run: @escaping AskToolRunner) -> any AskAppleSession { fatalError("Apple is off") }
    }

    /// The person's Ollama model, as the app sets it up for Ask (the model is loaded, no thinking).
    @MainActor struct Local: AskLocalModel {
        let model: String
        let client: any OllamaChatting
        var usable: Bool { true }
        var name: String { model }
        func prepare() async throws -> (model: String, think: Bool?) { (model, nil) }
    }

    /// Where the question was answered, by the engine's answer and trace.
    static func route(_ a: AskAnswer) -> String {
        switch a.provenance {
        case .smallTalk: return "smallTalk"
        case .localModel: return "ollama"
        case .computed: return "ollamaFailed>chart"
        case .fallback: return "ollamaFailed>fallback"
        case .appleModel: return "apple"
        case .unanswered: return "ollamaFailed>unanswered"
        }
    }

    @MainActor
    static func ollama(_ question: String, insights: Insights, matcher: any MerchantMatching, model: String,
                       only: Set<String>?) async -> Outcome {
        var o = Outcome(id: "", engine: "ollama", mode: "", run: 0)
        let recorder = OllamaRecorder()
        let engine = AskEngine(apple: NoApple())
        engine.onlyTools = only
        let local = Local(model: model, client: OllamaClient(transport: recorder))
        let clock = ContinuousClock()
        let t0 = clock.now
        let answer = await engine.ask(question, insights: insights, version: 0, matcher: matcher, local: local, history: nil)
        o.modelSeconds = (clock.now - t0).seconds
        guard let answer else {
            o.route = "stopped"
            o.error = "no answer (stopped)"
            return o
        }
        let trace = engine.lastTrace
        o.route = route(answer)
        o.answer = answer.text
        o.raw = trace.modelText ?? ""
        // A worked-out answer's tools are marked "fallback:", as on Dec 10.
        o.tools = trace.calls.map { ($0.fallback ? "fallback:" : "") + $0.tool }
        o.toolArgs = trace.calls.filter { !$0.fallback }.map { "\($0.tool) \($0.arguments)" }
        for g in trace.calls.compactMap(\.guess) where !o.guesses.contains(g) { o.guesses.append(g) }
        o.rounds = recorder.stats.count
        o.replacedBecause = trace.replaced?.rawValue
        o.replaced = trace.replaced == .madeUpFigure || trace.replaced == .headlineMissing
        o.skippedCalls = trace.calls.filter(\.skipped).count
        o.note = answer.note
        for c in trace.calls {
            o.toolFigures += c.figures
            o.toolText += c.detail + "\n"
        }
        // A worked-out answer is built from the tools' own numbers, so its figures count as theirs.
        o.toolFigures += answer.sources.flatMap(\.figures)
        if case .localModel = answer.provenance {} else {
            o.toolFigures += AnswerCheck.amounts(in: answer.text)
            o.toolText += answer.text + "\n"
        }
        let stats = recorder.stats
        o.inputTokens = stats.reduce(0) { $0 + $1.promptTokens }
        o.outputTokens = stats.reduce(0) { $0 + $1.evalTokens }
        o.firstPromptTokens = stats.first?.promptTokens
        o.firstTokenSeconds = stats.first.map { $0.loadSeconds + $0.promptSeconds }
        return o
    }
}

extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

/// Passes requests to Ollama on 127.0.0.1 unchanged and keeps what each chat reply says about itself: tokens and
/// time. (OllamaClient itself refuses any other host.)
final class OllamaRecorder: HTTPTransport, @unchecked Sendable {
    struct Stat: Sendable {
        var promptTokens: Int
        var evalTokens: Int
        var loadSeconds: Double
        var promptSeconds: Double
        var totalSeconds: Double
    }

    private let inner = URLSessionTransport(resourceTimeout: 600)
    private let lock = NSLock()
    private var items: [Stat] = []
    var stats: [Stat] { lock.lock(); defer { lock.unlock() }; return items }
    private func append(_ s: Stat) { lock.lock(); items.append(s); lock.unlock() }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let response = try await inner.send(request)
        if request.url.path.hasSuffix("api/chat"), let json = try? JSONDecoder().decode(JSONValue.self, from: response.data) {
            func n(_ k: String) -> Double { json[k]?.number ?? 0 }
            let s = Stat(promptTokens: Int(n("prompt_eval_count")), evalTokens: Int(n("eval_count")),
                         loadSeconds: n("load_duration") / 1e9, promptSeconds: n("prompt_eval_duration") / 1e9,
                         totalSeconds: n("total_duration") / 1e9)
            append(s)
        }
        return response
    }
}
