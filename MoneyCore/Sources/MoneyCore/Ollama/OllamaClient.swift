import Foundation

/// A model installed in Ollama on this computer.
public struct OllamaModel: Sendable, Equatable, Identifiable, Hashable {
    public var name: String
    public var sizeBytes: Int64
    /// "8.0B", "25.8B".
    public var parameterSize: String?
    public var family: String?
    /// "completion", "tools", "thinking", "vision"...
    public var capabilities: Set<String>
    /// Runs on Ollama's servers rather than this computer (a "cloud" model). Finances never uses these: money
    /// questions would leave the computer.
    public var isRemote: Bool

    public var id: String { name }
    /// Can call tools, which Ask needs to look anything up.
    public var supportsTools: Bool { capabilities.contains("tools") }
    /// Thinks before answering when asked to; Finances turns that off for speed.
    public var canThink: Bool { capabilities.contains("thinking") }

    public init(name: String, sizeBytes: Int64 = 0, parameterSize: String? = nil, family: String? = nil,
                capabilities: Set<String> = [], isRemote: Bool = false) {
        self.name = name
        self.sizeBytes = sizeBytes
        self.parameterSize = parameterSize
        self.family = family
        self.capabilities = capabilities
        self.isRemote = isRemote
    }

    /// Names Ollama gives its cloud models ("gpt-oss:120b-cloud", "qwen3-coder:480b-cloud", "x:cloud").
    public static func looksRemote(_ name: String) -> Bool {
        let tag = name.split(separator: ":").dropFirst().joined(separator: ":").lowercased()
        return tag == "cloud" || tag.hasSuffix("-cloud") || name.lowercased().hasSuffix("-cloud")
    }
}

/// One message in a chat with a model.
public struct OllamaMessage: Sendable, Equatable, Codable {
    public enum Role: String, Sendable, Codable { case system, user, assistant, tool }

    public var role: Role
    public var content: String
    /// Tools the model asked to run (assistant messages).
    public var toolCalls: [OllamaToolCall]?
    /// Which tool a result came from (tool messages).
    public var toolName: String?

    public init(role: Role, content: String, toolCalls: [OllamaToolCall]? = nil, toolName: String? = nil) {
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.toolName = toolName
    }

    enum CodingKeys: String, CodingKey {
        case role, content
        case toolCalls = "tool_calls"
        case toolName = "tool_name"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        role = (try? c.decode(Role.self, forKey: .role)) ?? .assistant
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        toolCalls = try c.decodeIfPresent([OllamaToolCall].self, forKey: .toolCalls)
        toolName = try c.decodeIfPresent(String.self, forKey: .toolName)
    }
}

/// A tool the model asked to run, with its arguments.
public struct OllamaToolCall: Sendable, Equatable, Codable {
    public struct Function: Sendable, Equatable, Codable {
        public var name: String
        /// Always an object: some models send the arguments as JSON text, which is parsed here.
        public var arguments: JSONValue

        public init(name: String, arguments: JSONValue) {
            self.name = name
            self.arguments = arguments
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            let raw = try c.decodeIfPresent(JSONValue.self, forKey: .arguments) ?? .object([:])
            if case .string(let text) = raw, let parsed = JSONValue.parse(text) {
                arguments = parsed
            } else if case .object = raw {
                arguments = raw
            } else {
                arguments = .object([:])
            }
        }

        enum CodingKeys: String, CodingKey { case name, arguments }
    }

    public var function: Function

    public init(name: String, arguments: JSONValue) {
        function = Function(name: name, arguments: arguments)
    }
}

/// A tool offered to the model: its name, what it's for, and a JSON schema for its arguments.
extension OllamaToolCall {
    /// Some models (llama3.1) sometimes write a tool call as JSON in their answer instead of making it:
    /// {"name": "spending", "parameters": {"what": "coffee"}}, maybe in a code fence. That's read as the call it
    /// meant, when it names one of `tools`. Nil for anything else.
    public static func writtenAsText(_ content: String, tools: Set<String>) -> OllamaToolCall? {
        // On its own, in a code block, or after a sentence about what it's going to do.
        let text = OllamaClient.withoutThinking(content)
        guard let json = JSONValue.objects(in: text).map(\.value).first(where: { $0["name"]?.string.map(tools.contains) == true }),
              let name = json["name"]?.string else { return nil }
        var arguments = json["parameters"] ?? json["arguments"] ?? [:]
        if case .string(let inner) = arguments { arguments = JSONValue.parse(inner) ?? [:] }
        if case .object = arguments {} else { arguments = [:] }
        return OllamaToolCall(name: name, arguments: arguments)
    }
}

public struct OllamaTool: Sendable, Equatable {
    public var name: String
    public var description: String
    /// A JSON schema object: `["type": "object", "properties": [...], "required": [...]]`.
    public var parameters: JSONValue

    public init(name: String, description: String, parameters: JSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }

    var json: JSONValue {
        ["type": "function", "function": ["name": .string(name), "description": .string(description), "parameters": parameters]]
    }
}

public enum OllamaError: Error, Equatable, LocalizedError {
    /// Nothing is listening on this computer's Ollama port.
    case notRunning
    /// The model isn't installed (Ollama answered 404).
    case modelMissing(String)
    /// A cloud model: Finances refuses to send money questions off this computer.
    case remoteModel(String)
    case timedOut
    /// The answer reached its length cap (`ChatOptions.maxTokens`) before it ended: a model that ran on.
    case answerTooLong
    case http(Int, String)
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .notRunning: "Ollama isn't running on this Mac."
        case .modelMissing(let m): "\(m) isn't installed in Ollama."
        case .remoteModel(let m): "\(m) runs on Ollama's servers, so Finances won't use it."
        case .timedOut: "The model took too long to answer."
        case .answerTooLong: "Its answer ran on too long, so it was stopped."
        case .http(let code, let message): message.isEmpty ? "Ollama answered with an error (\(code))." : message
        case .badResponse: "Ollama's answer couldn't be read."
        }
    }
}

/// Talks to Ollama on this computer only. The address is fixed to the loopback interface: Finances never sends
/// your money data to another machine, and a remote Ollama (OLLAMA_HOST elsewhere) is never used.
public struct OllamaClient: Sendable {
    public static let baseURL = URL(string: "http://127.0.0.1:11434")!

    /// How long Ollama keeps a model loaded after a chat request if Finances never says to unload it (if it quits
    /// unexpectedly, say). Finances unloads it as soon as you leave the chat.
    public static let keepAlive = "20m"

    private let transport: HTTPTransport

    public init(transport: HTTPTransport = URLSessionTransport(resourceTimeout: 600)) {
        self.transport = transport
    }

    public struct ChatOptions: Sendable, Equatable {
        /// The context size every Finances chat asks for (merchant sorting and Ask). Ollama may reload a model when
        /// the size changes, so they all use this one.
        public static let sharedContextTokens = 16_384

        public var temperature: Double
        /// Context window in tokens. Ollama's default is small; tool schemas and a few exchanges need more.
        public var contextTokens: Int
        /// For models that can think: false answers sooner.
        public var think: Bool?
        public var timeout: TimeInterval
        /// The most tokens one reply may have (Ollama's `num_predict`). A reply that reaches it throws
        /// `OllamaError.answerTooLong`, so a model that runs on stops in seconds, not at the timeout. Nil: no cap.
        public var maxTokens: Int?

        public init(temperature: Double = 0.2, contextTokens: Int = ChatOptions.sharedContextTokens, think: Bool? = nil, timeout: TimeInterval = 300,
                    maxTokens: Int? = nil) {
            self.temperature = temperature
            self.contextTokens = contextTokens
            self.think = think
            self.timeout = timeout
            self.maxTokens = maxTokens
        }
    }

    // MARK: Server and models

    /// Ollama's version, which also tells that it's running.
    public func version() async throws -> String {
        let data = try await send("api/version", method: "GET", timeout: 3)
        guard let v = (try? JSONDecoder().decode(JSONValue.self, from: data))?["version"]?.string else { throw OllamaError.badResponse }
        return v
    }

    /// Installed models, cloud ones included (marked `isRemote`) so the app can say why it won't use them.
    public func models() async throws -> [OllamaModel] {
        let data = try await send("api/tags", method: "GET", timeout: 5)
        guard case .array(let list)? = (try? JSONDecoder().decode(JSONValue.self, from: data))?["models"] else {
            throw OllamaError.badResponse
        }
        var out: [OllamaModel] = []
        for entry in list {
            guard let name = entry["name"]?.string ?? entry["model"]?.string else { continue }
            var model = Self.model(from: entry, name: name)
            // Older Ollama versions list capabilities only in /api/show.
            if entry["capabilities"] == nil, let caps = try? await capabilities(of: name) { model.capabilities = caps }
            out.append(model)
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func model(from entry: JSONValue, name: String) -> OllamaModel {
        let details = entry["details"]
        var caps = Set<String>()
        if case .array(let a)? = entry["capabilities"] { caps = Set(a.compactMap(\.string)) }
        let remoteHost = entry["remote_host"]?.string ?? ""
        let remoteModel = entry["remote_model"]?.string ?? ""
        return OllamaModel(name: name,
                           sizeBytes: Int64(entry["size"]?.number ?? 0),
                           parameterSize: details?["parameter_size"]?.string,
                           family: details?["family"]?.string,
                           capabilities: caps,
                           isRemote: !remoteHost.isEmpty || !remoteModel.isEmpty || OllamaModel.looksRemote(name))
    }

    public func capabilities(of model: String) async throws -> Set<String> {
        let data = try await send("api/show", body: ["model": .string(model)], timeout: 10)
        guard case .array(let a)? = (try? JSONDecoder().decode(JSONValue.self, from: data))?["capabilities"] else { return [] }
        return Set(a.compactMap(\.string))
    }

    /// Models loaded in memory right now.
    public func loaded() async throws -> [String] {
        let data = try await send("api/ps", method: "GET", timeout: 5)
        guard case .array(let list)? = (try? JSONDecoder().decode(JSONValue.self, from: data))?["models"] else { return [] }
        return list.compactMap { $0["name"]?.string ?? $0["model"]?.string }
    }

    /// Loads a model into memory without asking it anything, so the first answer doesn't wait for the load.
    public func load(_ model: String) async throws {
        try Self.refuseRemote(model)
        _ = try await send("api/generate", body: ["model": .string(model), "keep_alive": .string(Self.keepAlive)], timeout: 180)
    }

    /// Frees the memory a model is using.
    public func unload(_ model: String) async throws {
        _ = try await send("api/generate", body: ["model": .string(model), "keep_alive": 0], timeout: 20)
    }

    /// The answer without reasoning some models write into it (<think>…</think>), trimmed.
    public static func withoutThinking(_ text: String) -> String {
        var t = text
        while let start = t.range(of: "<think>"), let end = t.range(of: "</think>", range: start.upperBound..<t.endIndex) {
            t.removeSubrange(start.lowerBound..<end.upperBound)
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Chat

    /// One turn: the model either answers (`content`) or asks for tools (`toolCalls`). With `format` (a JSON
    /// schema), the answer is JSON in that shape.
    public func chat(model: String, messages: [OllamaMessage], tools: [OllamaTool] = [], format: JSONValue? = nil,
                     options: ChatOptions = ChatOptions()) async throws -> OllamaMessage {
        try Self.refuseRemote(model)
        let body = Self.chatBody(model: model, messages: messages, tools: tools, format: format, options: options)
        let data = try await send("api/chat", body: body, timeout: options.timeout)
        guard let response = try? JSONDecoder().decode(ChatResponse.self, from: data) else { throw OllamaError.badResponse }
        if response.doneReason == "length" { throw OllamaError.answerTooLong }
        return response.message
    }

    private struct ChatResponse: Decodable {
        var message: OllamaMessage
        /// "stop" when the model ended its reply, "length" when it hit `num_predict`.
        var doneReason: String?
        enum CodingKeys: String, CodingKey { case message, doneReason = "done_reason" }
    }

    static func chatBody(model: String, messages: [OllamaMessage], tools: [OllamaTool], format: JSONValue?,
                         options: ChatOptions) -> JSONValue {
        var settings: [String: JSONValue] = ["temperature": .number(options.temperature),
                                             "num_ctx": .number(Double(options.contextTokens))]
        if let cap = options.maxTokens { settings["num_predict"] = .number(Double(cap)) }
        var body: [String: JSONValue] = [
            "model": .string(model),
            "messages": .array(messages.map(json)),
            "stream": false,
            "keep_alive": .string(keepAlive),
            "options": .object(settings),
        ]
        if !tools.isEmpty { body["tools"] = .array(tools.map(\.json)) }
        if let format { body["format"] = format }
        if let think = options.think { body["think"] = .bool(think) }
        return .object(body)
    }

    static func json(_ m: OllamaMessage) -> JSONValue {
        var o: [String: JSONValue] = ["role": .string(m.role.rawValue), "content": .string(m.content)]
        if let calls = m.toolCalls, !calls.isEmpty {
            o["tool_calls"] = .array(calls.map { ["function": ["name": .string($0.function.name), "arguments": $0.function.arguments]] })
        }
        if let name = m.toolName { o["tool_name"] = .string(name) }
        return .object(o)
    }

    static func refuseRemote(_ model: String) throws {
        if OllamaModel.looksRemote(model) { throw OllamaError.remoteModel(model) }
    }

    // MARK: Transport

    private func send(_ path: String, method: String = "POST", body: JSONValue? = nil, timeout: TimeInterval) async throws -> Data {
        let url = Self.baseURL.appendingPathComponent(path)
        // The fixed loopback address is the whole privacy promise; refuse anything else even if a path were odd.
        guard url.host == "127.0.0.1", url.scheme == "http" else { throw OllamaError.badResponse }
        var request = HTTPRequest(url: url, method: method, timeout: timeout)
        if let body {
            request.headers = ["Content-Type": "application/json"]
            request.body = (try? JSONEncoder().encode(body)) ?? Data()
        }
        let response: HTTPResponse
        do {
            response = try await transport.send(request)
        } catch let error as URLError {
            switch error.code {
            // Stopped on purpose (the task was cancelled), not a failure: the caller keeps things as they were.
            case .cancelled: throw CancellationError()
            case .timedOut: throw OllamaError.timedOut
            case .cannotConnectToHost, .networkConnectionLost, .cannotFindHost, .notConnectedToInternet:
                throw OllamaError.notRunning
            default: throw OllamaError.notRunning
            }
        }
        guard (200..<300).contains(response.status) else {
            let message = (try? JSONDecoder().decode(JSONValue.self, from: response.data))?["error"]?.string ?? ""
            if response.status == 404, let model = body?["model"]?.string { throw OllamaError.modelMissing(model) }
            throw OllamaError.http(response.status, message)
        }
        return response.data
    }
}
