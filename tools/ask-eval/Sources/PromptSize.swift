import Foundation
import FoundationModels
@testable import MoneyCore

/// The prompt each engine gets before the person's question: instructions plus tool definitions.
/// Apple: counted by the on-device model itself (`SystemLanguageModel.tokenCount(for:)`, macOS 26.4 and later), for
/// the instructions a new chat starts with (`AskInstructions.apple`) and the on-device tools' definitions as
/// `AppleAskModel` hands them over (`SizeTool` stands in for `AppleAskTool`: the same name, description and
/// `generationSchema()`, which the app file builds the same way). Needs Apple Intelligence available on this Mac.
/// Ollama: the prompt tokens llama3.1 evaluates for "hi" with the model freshly loaded (so nothing is cached), less
/// the same request with no instructions or tools; and characters for both.
enum PromptSize {
    /// One on-device tool, described to the model the way `AppleAskTool` does. Never called: it's only counted.
    struct SizeTool: Tool {
        let tool: AskTool
        let parameters: GenerationSchema

        var name: String { tool.name }
        var description: String { tool.description }

        init(_ tool: AskTool) throws { self.tool = tool; parameters = try tool.generationSchema() }

        func call(arguments: GeneratedContent) async throws -> String { "" }
    }

    /// Apple: the tokens of a new chat's instructions and of the on-device tool definitions, counted by the model.
    static func apple(today: DayKey, say: (String) -> Void) async throws {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else {
            say("Apple A (on-device tools): not counted, Apple Intelligence is \(model.availability)")
            return
        }
        let on = AskTool.onDeviceTools
        let tools = try on.map(SizeTool.init)
        let instructions = AskInstructions.apple(today: today)
        let instructionTokens = try await model.tokenCount(for: Instructions(instructions))
        let toolTokens = try await model.tokenCount(for: tools)
        let window = model.contextSize
        say("Apple A (\(on.count) on-device tools): instructions \(instructions.count) chars, \(instructionTokens) tokens; tool definitions "
            + "\(toolTokens) tokens; \(instructionTokens + toolTokens) tokens before the question (context window \(window); "
            + "Dec 10 measured 2,236 with fewer tools)")
    }

    static func report(questions: [Question], insights: Insights, out: String?) async throws {
        let data = AskData(insights: insights)
        let subset = questions.filter(\.subset)
        var lines: [String] = []
        func say(_ s: String) { print(s); lines.append(s) }

        // Ollama: characters, then tokens measured cold.
        let model = "llama3.1:8b"
        func toolJSON(_ tools: [OllamaTool]) -> Int {
            tools.reduce(0) { sum, t in
                let o: JSONValue = ["type": "function", "function": ["name": .string(t.name), "description": .string(t.description), "parameters": t.parameters]]
                return sum + o.jsonText.count
            }
        }
        func cold(_ system: String?, _ tools: [OllamaTool]) async throws -> Int {
            let recorder = OllamaRecorder()
            let c = OllamaClient(transport: recorder)
            try? await c.unload(model)
            var messages: [OllamaMessage] = []
            if let system { messages.append(.init(role: .system, content: system)) }
            messages.append(.init(role: .user, content: "hi"))
            _ = try await c.chat(model: model, messages: messages, tools: tools, options: OllamaClient.ChatOptions(temperature: 0, contextTokens: 16_384))
            return recorder.stats.last?.promptTokens ?? 0
        }
        try await apple(today: insights.today, say: say)
        let bare = try await cold(nil, [])
        let oi = AskInstructions.ollama(today: insights.today)
        let oa = try await cold(oi, AskTool.all.map(\.ollama))
        say("Ollama A (17 tools): instructions \(oi.count) chars, tool JSON \(toolJSON(AskTool.all.map(\.ollama))) chars; \(oa - bare) prompt tokens before the question (llama3.1:8b, cold; a bare 'hi' is \(bare))")
        var seen: [Set<String>: Int] = [:]
        var oTotals: [Int] = []
        for q in subset {
            let base = q.oracleTools(ollama: true)
            let only = Set(base + (base.isEmpty ? [] : ["calculate"]))
            if let n = seen[only] { oTotals.append(n); continue }
            let n = try await cold(AskInstructions.ollama(today: insights.today), AskTool.all.map(\.ollama).filter { only.contains($0.name) }) - bare
            seen[only] = n
            oTotals.append(n)
        }
        let os = oTotals.sorted()
        say("Ollama B (oracle tools + calculate, subset): prompt tokens median \(os[os.count / 2]), min \(os.first!), max \(os.last!), mean \(oTotals.reduce(0, +) / oTotals.count) (\(seen.count) distinct tool sets)")
        let pick = try await cold(PickEval.instructions, []) - bare
        say("Ollama D (skill picker): \(pick) prompt tokens before the question (plus a JSON-schema format)")
        try? await OllamaClient().unload(model)
        if let out { try lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8) }
    }
}
