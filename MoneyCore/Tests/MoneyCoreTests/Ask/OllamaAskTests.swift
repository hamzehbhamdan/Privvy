import Foundation
import Testing
@testable import MoneyCore

/// The Ollama loop's call guard: the same call twice in one question isn't run again.
@Suite("Ollama ask")
struct OllamaAskTests {
    /// Asks for each call in turn, one a round, then answers. Keeps what the last reply saw.
    final class Calls: OllamaChatting, @unchecked Sendable {
        let calls: [OllamaToolCall]
        private(set) var lastMessages: [OllamaMessage] = []

        init(_ calls: [OllamaToolCall]) { self.calls = calls }

        func reply(model: String, messages: [OllamaMessage], tools: [OllamaTool], options: OllamaClient.ChatOptions) async throws
            -> OllamaMessage {
            lastMessages = messages
            let round = messages.filter { $0.role == .assistant && $0.toolCalls != nil }.count
            if round < calls.count { return OllamaMessage(role: .assistant, content: "", toolCalls: [calls[round]]) }
            return OllamaMessage(role: .assistant, content: "Done.")
        }

        var toolMessages: [String] { lastMessages.filter { $0.role == .tool }.map(\.content) }
    }

    func run(_ calls: [OllamaToolCall]) async throws -> (outcome: OllamaAsk.Outcome, client: Calls) {
        let client = Calls(calls)
        let asker = OllamaAsk(model: "test", think: nil, client: client)
        let data = AskData(insights: CLIQueriesTests.insights())
        let outcome = try await asker.answer("How is my cash flow?", history: [], data: data, context: AskContext(), known: [],
                                             progress: { _ in })
        return (outcome, client)
    }

    /// `calculate` accepts the question's own amounts, for this question only.
    @Test func calculateAcceptsTheQuestionsAmounts() async throws {
        let client = Calls([OllamaToolCall(name: "calculate", arguments: ["expression": "2500 / 5"])])
        let asker = OllamaAsk(model: "test", think: nil, client: client)
        let data = AskData(insights: CLIQueriesTests.insights())
        let outcome = try await asker.answer("Can I split a $2,500 couch into 5 payments?", history: [], data: data,
                                             context: AskContext(), known: [], progress: { _ in })
        #expect(outcome.results.first?.isError == false, "\(outcome.results.first?.detail ?? "none")")
        // Not the same without the amount in the question.
        let other = Calls([OllamaToolCall(name: "calculate", arguments: ["expression": "2500 / 5"])])
        let again = try await OllamaAsk(model: "test", think: nil, client: other)
            .answer("Can I split a couch into 5 payments?", history: [], data: data, context: AskContext(), known: [], progress: { _ in })
        #expect(again.results.first?.isError == true)
    }

    /// Earlier figures in the chat are known, but their sum is not: the model is asked to fix it.
    @Test func earlierFiguresDoNotMakeASumKnown() async throws {
        final class Says: OllamaChatting, @unchecked Sendable {
            private(set) var seen: [OllamaMessage] = []
            func reply(model: String, messages: [OllamaMessage], tools: [OllamaTool], options: OllamaClient.ChatOptions) async throws
                -> OllamaMessage {
                seen = messages
                return OllamaMessage(role: .assistant, content: "Together that is $26.48.")
            }
        }
        let client = Says()
        let data = AskData(insights: CLIQueriesTests.insights())
        _ = try await OllamaAsk(model: "test", think: nil, client: client)
            .answer("And together?", history: [], data: data, context: AskContext(), known: [15_49, 10_99], progress: { _ in })
        #expect(client.seen.contains { $0.role == .user && $0.content.hasPrefix("Check before answering") })
    }

    @Test func repeatedCallIsNotRunAgain() async throws {
        let call = OllamaToolCall(name: "cashFlow", arguments: ["months": 6])
        let (outcome, client) = try await run([call, call])
        #expect(outcome.results.count == 1)
        #expect(outcome.trace.calls.count == 2)
        #expect(outcome.trace.calls[0].skipped == false)
        #expect(outcome.trace.calls[1].skipped == true)
        #expect(client.toolMessages.count == 2)
        #expect(client.toolMessages[1] == OllamaAsk.alreadyHave)
        #expect(outcome.text == "Done.")
    }

    @Test func sameToolOtherArgumentsRuns() async throws {
        let (outcome, _) = try await run([OllamaToolCall(name: "cashFlow", arguments: ["months": 6]),
                                          OllamaToolCall(name: "cashFlow", arguments: ["months": 3])])
        #expect(outcome.results.count == 2)
        #expect(outcome.trace.calls.allSatisfy { !$0.skipped })
    }

    /// The same call with its keys in another order is the same call. The two come from JSON text, whose key order
    /// is the model's.
    @Test func argumentOrderDoesNotMatter() async throws {
        let a = try #require(JSONValue.parse(#"{"months": 3, "a": 1, "b": 2}"#))
        let b = try #require(JSONValue.parse(#"{"b": 2, "a": 1, "months": 3}"#))
        let (outcome, client) = try await run([OllamaToolCall(name: "cashFlow", arguments: a),
                                               OllamaToolCall(name: "cashFlow", arguments: b)])
        #expect(outcome.results.count == 1)
        #expect(outcome.trace.calls[1].skipped)
        #expect(client.toolMessages[1] == OllamaAsk.alreadyHave)
    }

    /// A reply is capped: 600 tokens for an answer, 4,096 when the model reasons first.
    @Test func replyCapsAreSet() {
        #expect(OllamaAsk.options(think: false).maxTokens == 600)
        #expect(OllamaAsk.options(think: nil).maxTokens == 600)
        #expect(OllamaAsk.options(think: true).maxTokens == 4096)
    }

    /// Looks up spending with a figure chosen, then answers every time without stating it.
    final class NeverStates: OllamaChatting, @unchecked Sendable {
        private(set) var lastMessages: [OllamaMessage] = []

        func reply(model: String, messages: [OllamaMessage], tools: [OllamaTool], options: OllamaClient.ChatOptions) async throws
            -> OllamaMessage {
            lastMessages = messages
            if !messages.contains(where: { $0.role == .tool }) {
                return OllamaMessage(role: .assistant, content: "", toolCalls: [
                    OllamaToolCall(name: "spending", arguments: ["what": "", "period": "thisMonth", "per": "total", "figure": "total"])])
            }
            return OllamaMessage(role: .assistant, content: "You spent a fair bit this month.")
        }

        var headlineCorrections: Int {
            lastMessages.filter { $0.role == .user && $0.content.hasPrefix("Your answer leaves out the figure you asked for") }.count
        }
    }

    /// The model is asked for the headline once; after that the app's own sentence is shown (`AskEngine.checked`).
    @Test func headlineIsAskedForOnlyOnce() async throws {
        let client = NeverStates()
        let asker = OllamaAsk(model: "test", think: nil, client: client)
        let data = AskData(insights: CLIQueriesTests.insights())
        let outcome = try await asker.answer("How much did I spend this month?", history: [], data: data, context: AskContext(),
                                             known: [], progress: { _ in })
        #expect(client.headlineCorrections == 1)
        #expect(outcome.text == "You spent a fair bit this month.")
        #expect(outcome.trace.rounds == 3)
    }
}
