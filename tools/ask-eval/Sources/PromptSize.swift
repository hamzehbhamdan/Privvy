import Foundation
@testable import MoneyCore

/// The prompt each engine gets before the person's question: instructions plus tool definitions.
/// Apple: counted by the model itself (`SystemLanguageModel.tokenCount`, macOS 27). Ollama: the prompt tokens
/// llama3.1 evaluates for "hi" with the model freshly loaded (so nothing is cached), less the same request with no
/// instructions or tools; and characters for both.
enum PromptSize {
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
