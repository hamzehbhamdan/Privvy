import Foundation
import FoundationModels
import MoneyCore

/// Apple Intelligence's part in typed Ask (`QuestionModel`): pick a kind, fill one missing detail from the person's own
/// list, and say yes or no to whether what the app would show is what was asked. Guided generation, temperature 0.
/// It never sees a figure and never writes an answer. When the model fails or isn't there, it gives nil (or "failed").
/// The bodies are the ones measured in the narrow Ask eval (`tools/ask-eval`, round 3).
struct AppleQuestionModel: QuestionModel {
    func kind(of question: String, instructions: String, ids: [String]) async -> String? {
        do {
            let choice = DynamicGenerationSchema(type: String.self, guides: [.anyOf(ids + ["none"])])
            let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Kind", properties: [
                DynamicGenerationSchema.Property(name: "kind", description: "The kind of question, or none", schema: choice, isOptional: false),
            ]), dependencies: [])
            let session = LanguageModelSession(instructions: instructions)
            let r = try await session.respond(to: question, schema: schema, options: GenerationOptions(temperature: 0))
            return try r.content.value(String.self, forProperty: "kind")
        } catch { return nil }
    }

    func pick(_ question: String, about: String, from options: [String]) async -> String? {
        do {
            let choice = DynamicGenerationSchema(type: String.self, guides: [.anyOf(options)])
            let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Pick", properties: [
                DynamicGenerationSchema.Property(name: "choice", description: about, schema: choice, isOptional: false),
            ]), dependencies: [])
            let session = LanguageModelSession(instructions: "Read the person's question about their own money and pick from the list. " + about)
            let r = try await session.respond(to: question, schema: schema, options: GenerationOptions(temperature: 0))
            return try r.content.value(String.self, forProperty: "choice")
        } catch {
            return nil
        }
    }

    func check(_ question: String, shows: String) async -> String {
        do {
            let properties = [
                DynamicGenerationSchema.Property(name: "asks", description: "In a few words, what figure or list the question asks for",
                                                 schema: DynamicGenerationSchema(type: String.self), isOptional: false),
                DynamicGenerationSchema.Property(name: "shows", description: "In a few words, what the app's answer gives",
                                                 schema: DynamicGenerationSchema(type: String.self), isOptional: false),
                DynamicGenerationSchema.Property(name: "verdict", description: "yes or no",
                                                 schema: DynamicGenerationSchema(type: String.self, guides: [.anyOf(["yes", "no"])]), isOptional: false),
            ]
            let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Check", properties: properties), dependencies: [])
            let session = LanguageModelSession(instructions: TypedAsk.checkInstructions)
            let r = try await session.respond(to: "Question: \(question)\n\nThe app's answer shows: \(shows)",
                                              schema: schema, options: GenerationOptions(temperature: 0))
            return try r.content.value(String.self, forProperty: "verdict")
        } catch {
            return "failed"
        }
    }

    func checkPlain(_ question: String, shows: String) async -> String {
        do {
            let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
            let session = LanguageModelSession(model: model, instructions: TypedAsk.checkInstructions + " Reply with one word: yes or no.")
            let r = try await session.respond(to: "Question: \(question)\n\nThe app's answer shows: \(shows)",
                                              options: GenerationOptions(temperature: 0))
            let word = r.content.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            return word.hasPrefix("yes") ? "yes" : word.hasPrefix("no") ? "no" : "failed"
        } catch {
            return "failed"
        }
    }
}
