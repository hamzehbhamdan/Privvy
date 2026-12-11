import Foundation
import FoundationModels
import MoneyCore

/// Apple Intelligence for Ask (`AskEngine`): a `LanguageModelSession` with Ask's on-device tools.
struct AppleAskModel: AskAppleModel {
    var isAvailable: Bool { AIAvailability.isAvailable }

    func session(instructions: String, run: @escaping AskToolRunner) -> any AskAppleSession {
        let tools = AskTool.onDeviceTools.map { AppleAskTool($0, run: run) }
        return AppleAskSession(LanguageModelSession(tools: tools, instructions: instructions))
    }
}

@MainActor
final class AppleAskSession: AskAppleSession {
    private let session: LanguageModelSession

    init(_ session: LanguageModelSession) { self.session = session }

    func respond(to prompt: String) async throws -> String {
        do {
            return try await session.respond(to: prompt, options: GenerationOptions(temperature: 0.2)).content
        } catch let error as LanguageModelSession.GenerationError {
            if case .exceededContextWindowSize = error { throw AskModelError.contextFull }
            throw error
        }
    }
}

/// One of Ask's tools (`AskTool`) as Apple Intelligence calls it: `run` runs it, and the model hears what it returns.
/// A call whose arguments can't be read throws, so `respond` does and Ask answers another way.
struct AppleAskTool: Tool {
    struct UnreadableArguments: Error {}

    let tool: AskTool
    let run: AskToolRunner
    let parameters: GenerationSchema

    var name: String { tool.name }
    var description: String { tool.description }

    init(_ tool: AskTool, run: @escaping AskToolRunner) {
        // MoneyCore's tests build every on-device tool's schema, so `try!` can't fail.
        self.tool = tool; self.run = run; parameters = try! tool.generationSchema()
    }

    func call(arguments: GeneratedContent) async throws -> String {
        guard let json = JSONValue.parse(arguments.jsonString) else { throw UnreadableArguments() }
        return await run(tool.name, json)
    }
}
