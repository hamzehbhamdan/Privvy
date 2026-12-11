import Foundation
import FoundationModels
import MoneyCore

/// Apple Intelligence for Ask (`AskEngine`): a `LanguageModelSession` with Ask's on-device tools.
struct AppleAskModel: AskAppleModel {
    var isAvailable: Bool { AIAvailability.isAvailable }

    func session(instructions: String, data: AskData, log: AskToolLog) -> any AskAppleSession {
        let tools = AskTool.onDeviceTools.compactMap { AppleAskTool($0, data: data, log: log) }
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

/// One of Ask's tools (`AskTool`) as Apple Intelligence calls it. Each result is recorded in `log`, and the model
/// hears its `detail`.
struct AppleAskTool: Tool {
    let tool: AskTool
    let data: AskData
    let log: AskToolLog
    let parameters: GenerationSchema

    var name: String { tool.name }
    var description: String { tool.description }

    /// Nil only if the tool's arguments can't be described to the model.
    init?(_ tool: AskTool, data: AskData, log: AskToolLog) {
        let properties = tool.parameters.map { p in
            DynamicGenerationSchema.Property(name: p.name, description: p.description, schema: Self.schema(p.kind),
                                             isOptional: p.optional)
        }
        guard let schema = try? GenerationSchema(root: DynamicGenerationSchema(name: "Arguments", properties: properties),
                                                 dependencies: []) else { return nil }
        self.tool = tool; self.data = data; self.log = log; self.parameters = schema
    }

    private static func schema(_ kind: AskTool.Parameter.Kind) -> DynamicGenerationSchema {
        switch kind {
        case .text: DynamicGenerationSchema(type: String.self)
        case .number: DynamicGenerationSchema(type: Double.self)
        case .integer(let range): DynamicGenerationSchema(type: Int.self, guides: [.range(range)])
        case .choice(let values): DynamicGenerationSchema(type: String.self, guides: [.anyOf(values)])
        }
    }

    func call(arguments: GeneratedContent) async throws -> String {
        let r = await AskTool.run(tool.name, arguments: JSONValue.parse(arguments.jsonString) ?? .object([:]), data: data,
                                  context: log.context)
        log.record(r)
        return r.detail
    }
}
