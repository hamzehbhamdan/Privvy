import Foundation
import FoundationModels
import MoneyCore

/// Apple Intelligence's part in typed Ask (`QuestionModel`): pick a kind, fill one missing detail from the person's own
/// list, and say yes or no to whether what the app would show is what was asked. Guided generation, temperature 0.
/// Apple writes no answer. The kind, detail and restatement checks never see a figure; the answer check reads the
/// answer's words with their figures, on the device. When the model fails or isn't there, it gives nil (or "failed").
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

    func answerCheck(_ question: String, answer: String) async -> String {
        do { return try await Self.answerCheckFields(question: question, answer: answer).verdict } catch { return "failed" }
    }

    func restatementCheck(_ question: String, restated: String) async -> String {
        do { return try await Self.restatementFields(question: question, restated: restated).verdict } catch { return "failed" }
    }

    /// The answer check's three fields, as measured: what the person asks, what the answer gives, then the verdict
    /// (yes, partly or no). Throws when the model fails; `StrategyApple` wraps it for timing and caching.
    static func answerCheckFields(question: String, answer: String) async throws -> (asks: String, gives: String, verdict: String) {
        let properties = [
            DynamicGenerationSchema.Property(name: "asks", description: "In a few words, exactly what the person asks for",
                                             schema: DynamicGenerationSchema(type: String.self), isOptional: false),
            DynamicGenerationSchema.Property(name: "gives", description: "In a few words, what the answer gives",
                                             schema: DynamicGenerationSchema(type: String.self), isOptional: false),
            DynamicGenerationSchema.Property(name: "verdict", description: "yes, partly or no",
                                             schema: DynamicGenerationSchema(type: String.self, guides: [.anyOf(["yes", "partly", "no"])]),
                                             isOptional: false),
        ]
        let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "AnswerCheck", properties: properties), dependencies: [])
        let session = LanguageModelSession(instructions: TypedAsk.answerCheckInstructions)
        let r = try await session.respond(to: "The person asked: \(question)\n\nThe app's answer: \(answer)",
                                          schema: schema, options: GenerationOptions(temperature: 0))
        return (try r.content.value(String.self, forProperty: "asks"),
                try r.content.value(String.self, forProperty: "gives"),
                try r.content.value(String.self, forProperty: "verdict"))
    }

    /// What differs, when the restatement isn't the question.
    static let restatementDifferences = ["nothing", "what is asked", "period", "place or category", "account", "bill", "amount", "other"]

    /// The restatement check's four fields, as measured: what the person asks, what the app's question gives, the
    /// verdict (same or different), and what differs. Throws when the model fails.
    static func restatementFields(question: String, restated: String) async throws -> (asks: String, app: String, verdict: String, differs: String) {
        let properties = [
            DynamicGenerationSchema.Property(name: "asks", description: "In a few words, exactly what the person asks for",
                                             schema: DynamicGenerationSchema(type: String.self), isOptional: false),
            DynamicGenerationSchema.Property(name: "app", description: "In a few words, exactly what the app's question gives",
                                             schema: DynamicGenerationSchema(type: String.self), isOptional: false),
            DynamicGenerationSchema.Property(name: "verdict", description: "same or different",
                                             schema: DynamicGenerationSchema(type: String.self, guides: [.anyOf(["same", "different"])]),
                                             isOptional: false),
            DynamicGenerationSchema.Property(name: "differs", description: "What differs, or nothing",
                                             schema: DynamicGenerationSchema(type: String.self, guides: [.anyOf(restatementDifferences)]),
                                             isOptional: false),
        ]
        let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Verify", properties: properties), dependencies: [])
        let session = LanguageModelSession(instructions: TypedAsk.restatementCheckInstructions)
        let r = try await session.respond(to: "The person asked: \(question)\n\nThe app's question: \(restated)",
                                          schema: schema, options: GenerationOptions(temperature: 0))
        return (try r.content.value(String.self, forProperty: "asks"),
                try r.content.value(String.self, forProperty: "app"),
                try r.content.value(String.self, forProperty: "verdict"),
                try r.content.value(String.self, forProperty: "differs"))
    }
}
