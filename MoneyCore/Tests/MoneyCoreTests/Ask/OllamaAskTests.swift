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

    @Test func argumentOrderDoesNotMatter() async throws {
        let (outcome, client) = try await run([OllamaToolCall(name: "cashFlow", arguments: ["a": 1, "b": 2]),
                                               OllamaToolCall(name: "cashFlow", arguments: ["b": 2, "a": 1])])
        #expect(outcome.results.count == 1)
        #expect(outcome.trace.calls[1].skipped)
        #expect(client.toolMessages[1] == OllamaAsk.alreadyHave)
    }
}
