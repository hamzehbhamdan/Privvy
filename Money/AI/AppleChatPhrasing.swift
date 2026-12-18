import Foundation
import FoundationModels
import MoneyCore

/// Apple Intelligence's friendly line in Ask's conversation (`ChatPhrasing`): one short sentence saying back what the
/// person asked about, shown before code's message, so the chat feels less like a form. It never decides anything. It's given code's message and the
/// person's words, and `ChatLine.keep` drops any line with a digit, a new name or too many words; code's message is
/// shown either way. Nil when the model isn't there or fails.
struct AppleChatPhrasing: ChatPhrasing {
    static let instructions = """
        You write one short, plain sentence that goes just before a personal-finance app's message to a person. \
        Say back, in a few everyday words, what the person asked about, the way a helpful person would before \
        handing over the reply: start with words like "You're asking about", "Got it, you want" or "So, this is \
        about", and name the topic in general words or in the person's own words. \
        Don't say whether the app can answer or help, don't answer the question, don't promise anything, and \
        don't repeat the app's message. You know nothing about the person's money: never say or hint how they're \
        doing, never praise, reassure or advise. Never add a store, person, account or category they didn't name, \
        and never mention numbers, amounts or dates. No exclamation marks. At most 12 words. \
        Reply with the sentence only.
        """

    func line(turn: String, message: String, words: String) async -> String? {
        guard case .available = SystemLanguageModel.default.availability else { return nil }
        do {
            let session = LanguageModelSession(instructions: Self.instructions)
            let prompt = """
                The person wrote: \(words)

                The app's message, which \(Self.situation(turn)): \(message)

                Write the one sentence that goes before it.
                """
            let r = try await session.respond(to: prompt, options: GenerationOptions(temperature: 0.6, maximumResponseTokens: 60))
            return r.content
        } catch {
            return nil
        }
    }

    /// What code's message does, in words the model can follow.
    static func situation(_ turn: String) -> String {
        switch turn {
        case "answer": "answers the question"
        case "guesses": "isn't sure which question was meant and offers a few to pick from"
        case "askBack": "needs one more detail and offers choices"
        case "confirm": "checks whether this follows on from the last answer"
        case "cantAnswer": "can't answer this and suggests questions it can"
        case "notMatched": "says none of its questions matched"
        default: "replies"
        }
    }
}
