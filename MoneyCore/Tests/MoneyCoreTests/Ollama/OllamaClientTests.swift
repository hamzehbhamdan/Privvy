import Foundation
import Synchronization
import Testing
@testable import MoneyCore

private final class FakeOllama: HTTPTransport {
    private let requests = Mutex<[HTTPRequest]>([])
    private let responder: @Sendable (HTTPRequest) throws -> HTTPResponse

    init(_ responder: @escaping @Sendable (HTTPRequest) throws -> HTTPResponse) { self.responder = responder }

    var sent: [HTTPRequest] { requests.withLock { $0 } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.withLock { $0.append(request) }
        return try responder(request)
    }
}

private func ok(_ json: String) -> HTTPResponse { HTTPResponse(status: 200, data: Data(json.utf8)) }
private func body(_ r: HTTPRequest) -> JSONValue? { try? JSONDecoder().decode(JSONValue.self, from: r.body) }

@Suite("Ollama client")
struct OllamaClientTests {
    @Test func talksOnlyToThisComputer() async throws {
        let fake = FakeOllama { _ in ok(#"{"version":"0.40.19"}"#) }
        let v = try await OllamaClient(transport: fake).version()
        #expect(v == "0.40.19")
        #expect(fake.sent.allSatisfy { $0.url.host == "127.0.0.1" && $0.url.port == 11434 && $0.url.scheme == "http" })
    }

    @Test func listsModelsAndMarksCloudOnes() async throws {
        let fake = FakeOllama { _ in ok("""
        {"models":[
          {"name":"llama3.1:8b","size":4920753328,"details":{"family":"llama","parameter_size":"8.0B"},"capabilities":["completion","tools"]},
          {"name":"gpt-oss:120b-cloud","size":384,"remote_model":"gpt-oss:120b","remote_host":"https://ollama.com:443","capabilities":["completion","tools"]},
          {"name":"gemma4:26b","size":17987581215,"details":{"family":"gemma4","parameter_size":"25.8B"},"capabilities":["completion","tools","thinking"]}
        ]}
        """) }
        let models = try await OllamaClient(transport: fake).models()
        #expect(models.map(\.name) == ["gemma4:26b", "gpt-oss:120b-cloud", "llama3.1:8b"])
        let gemma = try #require(models.first)
        #expect(gemma.supportsTools && gemma.canThink && !gemma.isRemote && gemma.parameterSize == "25.8B")
        #expect(models[1].isRemote)
        #expect(!models[2].isRemote && models[2].supportsTools && !models[2].canThink)
    }

    @Test func recognizesCloudNames() {
        #expect(OllamaModel.looksRemote("gpt-oss:120b-cloud"))
        #expect(OllamaModel.looksRemote("deepseek-v3.1:671b-cloud"))
        #expect(OllamaModel.looksRemote("kimi-k2:cloud"))
        #expect(!OllamaModel.looksRemote("llama3.1:8b"))
        #expect(!OllamaModel.looksRemote("cloudy-model:7b"))
    }

    @Test func refusesCloudModelsBeforeSendingAnything() async {
        let fake = FakeOllama { _ in ok(#"{"message":{"role":"assistant","content":"hi"}}"#) }
        await #expect(throws: OllamaError.remoteModel("gpt-oss:120b-cloud")) {
            _ = try await OllamaClient(transport: fake).chat(model: "gpt-oss:120b-cloud", messages: [.init(role: .user, content: "hi")])
        }
        #expect(fake.sent.isEmpty)
    }

    @Test func chatSendsToolsAndOptions() async throws {
        let fake = FakeOllama { _ in ok(#"{"message":{"role":"assistant","content":"You spent $4.50."},"done":true}"#) }
        let tool = OllamaTool(name: "spending", description: "How much", parameters: ["type": "object", "properties": [:]])
        let reply = try await OllamaClient(transport: fake).chat(
            model: "llama3.1:8b", messages: [.init(role: .system, content: "rules"), .init(role: .user, content: "coffee?")],
            tools: [tool], options: .init(temperature: 0.1, contextTokens: 8192, think: false))
        #expect(reply.content == "You spent $4.50." && reply.toolCalls == nil)
        let sent = try #require(fake.sent.first.flatMap(body))
        #expect(sent["stream"] == false && sent["think"] == false && sent["model"] == "llama3.1:8b")
        #expect(sent["options"]?["num_ctx"]?.int == 8192)
        #expect(sent["keep_alive"]?.string == OllamaClient.keepAlive)
        #expect(sent["tools"] == [["type": "function", "function": ["name": "spending", "description": "How much",
                                                                     "parameters": ["type": "object", "properties": [:]]]]])
        #expect(sent["messages"] == [["role": "system", "content": "rules"], ["role": "user", "content": "coffee?"]])
    }

    /// Ask eval: llama3.1 sometimes kept writing (7,700 tokens and counting) until the 300 s request timeout. An
    /// answer's length is capped, and one that hits the cap is an error of its own, not a cut-off answer.
    @Test func capsAnAnswersLengthAndSaysWhenItRanOn() async throws {
        let fake = FakeOllama { _ in ok(#"{"message":{"role":"assistant","content":"You spent"},"done":true,"done_reason":"length"}"#) }
        await #expect(throws: OllamaError.answerTooLong) {
            _ = try await OllamaClient(transport: fake).chat(model: "llama3.1:8b", messages: [.init(role: .user, content: "q")],
                                                             options: .init(maxTokens: 400))
        }
        #expect(try #require(fake.sent.first.flatMap(body))["options"]?["num_predict"]?.int == 400)
        #expect(OllamaError.answerTooLong.errorDescription == "Its answer ran on too long, so it was stopped.")
        // Without a cap nothing is sent, and a finished answer is read as before.
        let done = FakeOllama { _ in ok(#"{"message":{"role":"assistant","content":"You spent $4.50."},"done":true,"done_reason":"stop"}"#) }
        let reply = try await OllamaClient(transport: done).chat(model: "llama3.1:8b", messages: [.init(role: .user, content: "q")])
        #expect(reply.content == "You spent $4.50.")
        #expect(try #require(done.sent.first.flatMap(body))["options"]?["num_predict"] == nil)
    }

    /// A different context size can make Ollama reload the model, so merchant sorting and Ask ask for the same one.
    @Test func sortingAndAskShareContextSize() {
        #expect(OllamaClient.ChatOptions.sharedContextTokens == 16_384)
        #expect(OllamaClient.ChatOptions().contextTokens == OllamaClient.ChatOptions.sharedContextTokens)
        #expect(OllamaAsk.options(think: nil).contextTokens == OllamaClient.ChatOptions.sharedContextTokens)
    }

    @Test func readsToolCallsGivenAsObjectsOrText() async throws {
        let fake = FakeOllama { _ in ok("""
        {"message":{"role":"assistant","content":"","tool_calls":[
          {"function":{"name":"spending","arguments":{"what":"coffee","from":"2026-11-01","to":"2026-11-30"}}},
          {"function":{"name":"calculate","arguments":"{\\"expression\\": \\"12 + 3\\"}"}}
        ]}}
        """) }
        let reply = try await OllamaClient(transport: fake).chat(model: "llama3.1:8b", messages: [.init(role: .user, content: "q")])
        let calls = try #require(reply.toolCalls)
        #expect(calls.count == 2)
        #expect(calls[0].function.name == "spending" && calls[0].function.arguments["what"]?.string == "coffee")
        #expect(calls[1].function.arguments["expression"]?.string == "12 + 3")
    }

    @Test func echoesToolMessagesInTheShapeOllamaWants() {
        let call = OllamaToolCall(name: "spending", arguments: ["what": "coffee"])
        let assistant = OllamaClient.json(.init(role: .assistant, content: "", toolCalls: [call]))
        #expect(assistant["tool_calls"] == [["function": ["name": "spending", "arguments": ["what": "coffee"]]]])
        let tool = OllamaClient.json(.init(role: .tool, content: "$4.50", toolName: "spending"))
        #expect(tool == ["role": "tool", "content": "$4.50", "tool_name": "spending"])
    }

    @Test func mapsFailures() async {
        let down = FakeOllama { _ in throw URLError(.cannotConnectToHost) }
        await #expect(throws: OllamaError.notRunning) { _ = try await OllamaClient(transport: down).version() }
        let missing = FakeOllama { _ in HTTPResponse(status: 404, data: Data(#"{"error":"model 'x:1b' not found"}"#.utf8)) }
        await #expect(throws: OllamaError.modelMissing("x:1b")) {
            _ = try await OllamaClient(transport: missing).chat(model: "x:1b", messages: [])
        }
        let slow = FakeOllama { _ in throw URLError(.timedOut) }
        await #expect(throws: OllamaError.timedOut) { try await OllamaClient(transport: slow).load("llama3.1:8b") }
    }

    /// A request stopped on purpose (Esc in `finances` while the model loads cancels the task, and URLSession then
    /// fails the request with `cancelled`) is a stop, not "Ollama isn't running": it comes back as CancellationError,
    /// so the caller can tell the two apart.
    @Test func aCancelledRequestIsAStopNotAFailure() async {
        let stopped = FakeOllama { _ in throw URLError(.cancelled) }
        let client = OllamaClient(transport: stopped)
        await #expect(throws: CancellationError.self) { try await client.load("llama3.1:8b") }
        await #expect(throws: CancellationError.self) { _ = try await client.chat(model: "llama3.1:8b", messages: []) }
        await #expect(throws: CancellationError.self) { _ = try await client.version() }
    }

    @Test func readsToolCallsWrittenAsText() {
        let tools: Set<String> = ["spending", "calculate"]
        let plain = OllamaToolCall.writtenAsText(#"{"name": "spending", "parameters": {"what": "coffee"}}"#, tools: tools)
        #expect(plain == OllamaToolCall(name: "spending", arguments: ["what": "coffee"]))
        let fenced = OllamaToolCall.writtenAsText("```json\n{\"name\": \"calculate\", \"arguments\": \"{\\\"expression\\\": \\\"1 + 2\\\"}\"}\n```", tools: tools)
        #expect(fenced?.function.arguments["expression"]?.string == "1 + 2")
        // Arguments it couldn't write as JSON become none, so the tool answers with an error the model can read.
        let broken = OllamaToolCall.writtenAsText(#"{"name": "calculate", "parameters": "{a: 127.61, b: 23}"}"#, tools: tools)
        #expect(broken == OllamaToolCall(name: "calculate", arguments: [:]))
        #expect(OllamaToolCall.writtenAsText(#"{"name": "deleteEverything"}"#, tools: tools) == nil)
        #expect(OllamaToolCall.writtenAsText("You spent $4.50 on coffee.", tools: tools) == nil)
        // After a sentence about what it's about to do (llama3.1 does this).
        let inProse = OllamaToolCall.writtenAsText(
            "To work out the average, we need the total.\n{\"name\": \"spending\", \"parameters\": {\"what\": \"{coffee}\"}}", tools: tools)
        #expect(inProse == OllamaToolCall(name: "spending", arguments: ["what": "{coffee}"]))
        #expect(OllamaToolCall.writtenAsText(#"Here it is: {"name": "nope"} and {"name": "calculate"}"#, tools: tools)?.function.name == "calculate")
    }

    @Test func findsJSONObjectsInProse() {
        let text = #"Before {"a": {"b": "}"}} middle {not json} after {"c": 1}"#
        let found = JSONValue.objects(in: text)
        #expect(found.map(\.value) == [["a": ["b": "}"]], ["c": 1]])
        #expect(text[found[0].range] == #"{"a": {"b": "}"}}"#)
        #expect(JSONValue.objects(in: "No braces here.").isEmpty)
    }

    /// A whole number only when there is one: a number too big for any, of either sign, or one a model wrote as "nan"
    /// or "inf", is none (converting it would crash). JSON text can't carry anything past a Double, so 1e400 doesn't read.
    @Test func wholeNumbersOnlyWhenTheyFit() {
        #expect(JSONValue.number(2.6).int == 3)
        #expect(JSONValue.string("12").int == 12)
        for value: JSONValue in [.number(1e300), .number(-1e300), .number(9_223_372_036_854_775_808.0), "nan", "inf", "-infinity"] {
            #expect(value.int == nil, "\(value)")
        }
        #expect(JSONValue.parse(#"{"months": 1e300}"#) == ["months": .number(1e300)])
        #expect(JSONValue.parse(#"{"months": 1e400}"#) == nil)
    }

    @Test func answersLoseTheirWorkings() {
        let tools: Set<String> = ["spending", "categoryBreakdown", "cashFlow"]
        // Talk about tools, a pasted tool result and a written-out call go; the answer stays.
        let messy = """
        You spent $219.40 on groceries this month. To compare, we need to call the tools that give last month's figure.
        Spending by category (2026-11-01 to 2026-11-30): Groceries $788.20 (20%). Answer: You spent $3,846.86 in November.
        {"name": "cashFlow", "parameters": {"months": "3"}}
        That's $568.80 less than last month.
        """
        #expect(AnswerCheck.withoutWorkings(messy, tools: tools)
                == "You spent $219.40 on groceries this month.\nThat's $568.80 less than last month.")
        // A line that is only the tools' answer keeps it, without the marker.
        #expect(AnswerCheck.withoutWorkings("Answer: You spent $4.50 on coffee.", tools: tools) == "You spent $4.50 on coffee.")
        // A tool named in the answer gives the sentence away; ordinary words don't.
        #expect(AnswerCheck.withoutWorkings("I used categoryBreakdown. Your spending was $12.00.", tools: tools) == "Your spending was $12.00.")
        #expect(AnswerCheck.withoutWorkings("Your biggest category was Household.\n- Rent $1,800.00\n- Power $92.10", tools: tools)
                == "Your biggest category was Household.\n- Rent $1,800.00\n- Power $92.10")
        #expect(AnswerCheck.withoutWorkings(#"{"name": "cashFlow", "parameters": {}}"#, tools: tools).isEmpty)
    }

    @Test func dropsWrittenReasoning() {
        #expect(OllamaClient.withoutThinking("<think>add them up</think>\nYou spent $4.50.") == "You spent $4.50.")
        #expect(OllamaClient.withoutThinking("<think>a</think>One <think>b</think>two") == "One two")
        #expect(OllamaClient.withoutThinking("No reasoning here.") == "No reasoning here.")
    }

    @Test func unloadAsksForZeroKeepAlive() async throws {
        let fake = FakeOllama { _ in ok(#"{"done":true}"#) }
        try await OllamaClient(transport: fake).unload("gemma4:26b")
        let sent = try #require(fake.sent.first)
        #expect(sent.url.path == "/api/generate")
        #expect(body(sent) == ["model": "gemma4:26b", "keep_alive": 0])
    }
}

@Suite("Arithmetic for models")
struct ArithmeticTests {
    @Test func basics() {
        #expect(Arithmetic.evaluate("1 + 2 * 3") == 7)
        #expect(Arithmetic.evaluate("(1 + 2) * 3") == 9)
        #expect(Arithmetic.evaluate("-4 + 10") == 6)
        #expect(Arithmetic.evaluate("10 / 4") == Decimal(string: "2.5"))
        #expect(Arithmetic.evaluate("$1,240.50 - $980") == Decimal(string: "260.5"))
        #expect(Arithmetic.evaluate("3 × 4 ÷ 2") == 6)
    }

    @Test func exactInDecimal() {
        #expect(Arithmetic.evaluate("0.1 + 0.2") == Decimal(string: "0.3"))
        #expect(Arithmetic.cents("412.30 / 3") == 13743)
        #expect(Arithmetic.cents("-0.005") == -1)
        #expect(Arithmetic.cents("0.005") == 1)
    }

    @Test func listsTheNumbersUsed() {
        #expect(Arithmetic.numbers(in: "($1,240.50 - 980) / 12") == [Decimal(string: "1240.50")!, 980, 12])
        #expect(Arithmetic.numbers(in: "sqrt(4)") == nil)
    }

    @Test func onlyFiguresToolsGaveCountAsMoney() {
        let known: [Cents] = [124_050, 98_000, 267_760]
        #expect(Arithmetic.unknownNumber(in: "(1240.50 - 980) / 3", known: known) == nil)
        #expect(Arithmetic.unknownNumber(in: "$2,677.60 / 3", known: known) == nil)
        #expect(Arithmetic.unknownNumber(in: "1240 * 12", known: known) == nil)        // to the dollar, and a count
        #expect(Arithmetic.unknownNumber(in: "980 / 2677.60 * 100", known: known) == nil)
        #expect(Arithmetic.unknownNumber(in: "1240.50 - 450", known: known) == 450)    // 450 came from nowhere
        #expect(Arithmetic.unknownNumber(in: "12.5 * 3", known: known) == Decimal(string: "12.5"))
        #expect(Arithmetic.unknownNumber(in: "-980 + 1240.50", known: known) == nil)
    }

    @Test func refusesWhatItCantRead() {
        #expect(Arithmetic.evaluate("") == nil)
        #expect(Arithmetic.evaluate("1 / 0") == nil)
        #expect(Arithmetic.evaluate("2 ^ 3") == nil)
        #expect(Arithmetic.evaluate("(1 + 2") == nil)
        #expect(Arithmetic.evaluate("1 + ") == nil)
        #expect(Arithmetic.evaluate("1..2") == nil)
        #expect(Arithmetic.evaluate("sqrt(4)") == nil)
        #expect(Arithmetic.evaluate(String(repeating: "1+", count: 150) + "1") == nil)
    }
}

@Suite("Match cache resets")
struct MatchCacheResetTests {
    @Test func clearingVerdictsKeepsTheList() {
        var cache = MerchantMatchCache()
        let a = MerchantCandidate(key: "corner bean", name: "Corner Bean", cents: 100)
        cache.record("coffee", ["corner bean": true])
        cache.review("coffee", title: "Coffee", ["corner bean": false])
        cache.describe("corner bean", as: "coffee shop")
        cache.clearVerdicts("Coffee")
        #expect(cache.judgedPhrases.isEmpty)
        #expect(cache.list("coffee") == ["corner bean": false])
        #expect(cache.undescribed([a]).isEmpty)
        cache.clearKinds(["corner bean"])
        #expect(cache.undescribed([a]).count == 1)
    }

    @Test func remembersWhichModelAnswered() throws {
        var cache = MerchantMatchCache()
        cache.record("coffee", ["corner bean": true])
        cache.describe("corner bean", as: "coffee shop")
        #expect(cache.judge(of: "Coffee") == "apple" && cache.describer(of: "corner bean") == "apple")
        cache.record("coffee", ["blue bottle": true], by: "ollama:gemma4:26b")
        cache.describe("corner bean", as: "café", by: "ollama:gemma4:26b")
        #expect(cache.judge(of: "coffee") == "ollama:gemma4:26b" && cache.describer(of: "corner bean") == "ollama:gemma4:26b")
        cache.record("coffee", ["new place": false])
        #expect(cache.judge(of: "coffee") == "ollama:gemma4:26b")
        cache.describe("corner bean", as: "coffee shop")
        #expect(cache.describer(of: "corner bean") == "apple")
        // Kept across launches, and files written before models were told apart still load.
        let again = try JSONDecoder().decode(MerchantMatchCache.self, from: JSONEncoder().encode(cache))
        #expect(again == cache)
        let old = try JSONDecoder().decode(MerchantMatchCache.self, from: Data(#"{"kinds":{"a":"bar"},"verdicts":{"coffee":{"a":false}}}"#.utf8))
        #expect(old.judge(of: "coffee") == "apple" && old.hasVerdicts("coffee"))
        cache.clearVerdicts("coffee")
        #expect(cache.judge(of: "coffee") == "apple" && !cache.hasVerdicts("coffee"))
    }
}
