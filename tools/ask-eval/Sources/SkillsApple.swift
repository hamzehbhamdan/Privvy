import Foundation
import FoundationModels

/// Apple Intelligence filling one detail code couldn't find, by choosing from a fixed list (guided generation, so it
/// can't answer outside the list). It never sees figures and never writes the answer.
final class AppleSlots: @unchecked Sendable {
    private(set) var calls = 0
    private(set) var seconds = 0.0

    /// One of `options`, or nil when the model fails. `about` says what the choice is.
    func pick(_ question: String, about: String, from options: [String]) async -> String? {
        let clock = ContinuousClock(), t0 = clock.now
        defer { calls += 1; seconds += (clock.now - t0).seconds }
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
}
