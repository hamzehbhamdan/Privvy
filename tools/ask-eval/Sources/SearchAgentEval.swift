import Foundation
@testable import MoneyCore

/// `ask-eval search-agent`: Claude with ONE tool, a plain search over every transaction, and none of Ask's own tools
/// (no balances, bills, budgets, typed lookups or stand-ins). The baseline the owner asked for on Dec 18: "a single tool
/// that it can use that searches your transaction, without the tools we've built out". PAID: runs only on his okay.
///
///   ask-eval search-agent --model ID --questions F --out O.jsonl [--only a,b] [--max-dollars D] [--effort E] [--jobs N]
///
/// The world is the eval's own (`World.insights()`, today Dec 10, 2026), the one the labels were worked out on.
/// Amounts are shown to Claude. The key is read from the Keychain as `ask-eval agent` reads it (service
/// finances-ask-eval, account anthropic) and goes into the request header only: it is never printed, logged or written.
/// Requests are shaped as the app's `AnthropicModel` sends them: adaptive thinking, effort low, the server-side
/// fallback for Sonnet and Opus, system and tool cached.
enum SearchAgentEval {
    struct Txn: Sendable {
        var day: DayKey
        var store: String
        var description: String
        var category: String
        var account: String
        var accountType: String
        /// Signed: money in is positive, money out negative.
        var cents: Int
        var pending: Bool
    }

    struct Row: Codable {
        var id: String
        var model: String
        /// The model that wrote the last reply; differs from `model` only when the server-side fallback answered.
        var answeredBy: String?
        var question: String
        var answer: String
        var error: String?
        var stopReason: String?
        var rounds: Int
        var searches: [String]
        var seconds: Double
        var input: Int
        var output: Int
        var cacheRead: Int
        var cacheWrite: Int
        var cost: Double
    }

    static let prices: [String: (input: Double, output: Double)] = [
        "claude-sonnet-5-5": (2, 10), "claude-haiku-5-5": (0.10, 0.50), "claude-opus-5-5": (4, 20),
    ]

    // MARK: The data

    static func transactions(_ ins: Insights) -> [Txn] {
        let ledger = ins.ledger
        var rows: [Txn] = []
        for t in ledger.transactions {
            let account = ledger.account(t.accountID)
            let category: String = ledger.category(t.effectiveCategoryID)?.name ?? "Uncategorized"
            let name: String = account?.displayName ?? "Account"
            let type: String = account?.kind.rawValue ?? "other"
            rows.append(Txn(day: t.day, store: t.displayMerchant, description: t.name, category: category,
                            account: name, accountType: type, cents: -Int(t.amountCents), pending: t.pending))
        }
        return rows.sorted { $0.day.daysSinceEpoch > $1.day.daysSinceEpoch }
    }

    static func dollars(_ cents: Int) -> String { String(format: "%.2f", Double(cents) / 100) }

    /// The one tool: rows that match every filter given, newest first, with how many matched and their totals.
    static func search(_ all: [Txn], _ input: JSONValue) -> String {
        func text(_ k: String) -> String? {
            guard let s = input[k]?.string?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
            return s.lowercased()
        }
        let words = text("text")
        let category = text("category"), account = text("account"), direction = text("direction")
        let from = text("from").flatMap { DayKey(iso: $0) }, to = text("to").flatMap { DayKey(iso: $0) }
        let minC = input["min_amount"]?.number.map { Int(($0 * 100).rounded()) }
        let maxC = input["max_amount"]?.number.map { Int(($0 * 100).rounded()) }
        let limit = min(max(input["limit"]?.int ?? 50, 1), 200)
        let matched = all.filter { t in
            if let words {
                let hay = "\(t.store) \(t.description) \(t.category)".lowercased()
                let parts = words.split(separator: " ").map(String.init).filter { $0.count > 1 }
                if !hay.contains(words) && !(parts.isEmpty == false && parts.allSatisfy { hay.contains($0) }) { return false }
            }
            if let category, !t.category.lowercased().contains(category) { return false }
            if let account, !"\(t.account) \(t.accountType)".lowercased().contains(account) { return false }
            if let from, t.day.daysSinceEpoch < from.daysSinceEpoch { return false }
            if let to, t.day.daysSinceEpoch > to.daysSinceEpoch { return false }
            if let minC, abs(t.cents) < minC { return false }
            if let maxC, abs(t.cents) > maxC { return false }
            if direction == "in", t.cents <= 0 { return false }
            if direction == "out", t.cents >= 0 { return false }
            return true
        }
        let moneyIn = matched.filter { $0.cents > 0 }.reduce(0) { $0 + $1.cents }
        let moneyOut = matched.filter { $0.cents < 0 }.reduce(0) { $0 - $1.cents }
        let rows: [JSONValue] = matched.prefix(limit).map { t in
            var o: [String: JSONValue] = ["date": .string(t.day.iso), "store": .string(t.store),
                                          "category": .string(t.category), "account": .string(t.account),
                                          "amount": .string(dollars(t.cents))]
            if t.description != t.store { o["description"] = .string(t.description) }
            if t.pending { o["pending"] = true }
            return .object(o)
        }
        let out: JSONValue = [
            "matched": .number(Double(matched.count)), "money_in": .string(dollars(moneyIn)),
            "money_out": .string(dollars(moneyOut)), "rows": .array(rows),
            "rows_not_shown": .number(Double(max(matched.count - limit, 0))),
        ]
        return out.jsonText
    }

    // MARK: The request

    static let system = """
    You are the assistant in a personal money app. The person has linked their bank accounts, credit cards and \
    investment accounts. You can see their money only through the search_transactions tool, which searches every \
    transaction on every linked account. Today is Thursday, December 10, 2026.

    Answer the person's question from what the tool returns. Give exact dollar figures. If their data can't answer \
    it, say so plainly; don't guess or make up figures. Keep the answer short.
    """

    static let tool: JSONValue = [
        "name": "search_transactions",
        "description": """
        Searches the person's transactions on all linked accounts (bank, cards, investment), from 2025-10-10 to today \
        (2026-12-10). Every filter is optional; a transaction must match all that are given. Returns how many \
        matched, the total money in and money out over all matches, and the matching rows newest first (up to \
        `limit`). Each row has date, store, category, account and amount (money in positive, money out negative).
        """,
        "input_schema": [
            "type": "object",
            "properties": [
                "text": ["type": "string", "description": "Words to find in the store, the bank's description or the category."],
                "category": ["type": "string", "description": "Category name, or part of it."],
                "account": ["type": "string", "description": "Account name or type (checking, savings, credit, investment), or part of it."],
                "from": ["type": "string", "description": "First date, YYYY-MM-DD, inclusive."],
                "to": ["type": "string", "description": "Last date, YYYY-MM-DD, inclusive."],
                "min_amount": ["type": "number", "description": "Smallest amount in dollars, ignoring sign."],
                "max_amount": ["type": "number", "description": "Largest amount in dollars, ignoring sign."],
                "direction": ["type": "string", "enum": ["in", "out"], "description": "Only money in, or only money out."],
                "limit": ["type": "integer", "description": "Most rows to return, 1-200 (default 50). Totals always cover every match."],
            ],
            "additionalProperties": false,
        ],
    ]

    /// Which one tool Claude gets: `search` (transactions only, the first baseline) or `all` (AllDataTool, all data).
    struct ToolSet: Sendable {
        var system: String
        var tool: JSONValue
        var call: @Sendable (JSONValue) -> String
        var name: String { tool["name"]?.string ?? "" }
    }

    static func body(model: String, effort: String, messages: [JSONValue], last: Bool, tools: ToolSet) -> JSONValue {
        let cache: JSONValue = ["type": "ephemeral"]
        guard case .object(var t) = tools.tool else { fatalError() }
        t["cache_control"] = cache
        var b: [String: JSONValue] = [
            "model": .string(model), "max_tokens": 16000, "thinking": ["type": "adaptive"],
            "output_config": ["effort": .string(effort)],
            "system": [["type": "text", "text": .string(tools.system), "cache_control": cache]],
            "tools": [.object(t)], "messages": .array(messages),
        ]
        if last { b["tool_choice"] = ["type": "none"] }
        if fallback(model) { b["fallbacks"] = "default" }
        return .object(b)
    }

    static func fallback(_ model: String) -> Bool { model.contains("sonnet") || model.contains("opus") }

    struct Busy: Error {}

    static func post(_ body: JSONValue, key: String, model: String) async throws -> JSONValue {
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        if fallback(model) { req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta") }
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        req.httpBody = try enc.encode(body)
        var wait: UInt64 = 5
        for attempt in 0..<5 {
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if status == 429 || status == 529 || status >= 500 { throw Busy() }
                guard let json = try? JSONDecoder().decode(JSONValue.self, from: data) else {
                    throw HarnessError("HTTP \(status): not JSON")
                }
                guard (200..<300).contains(status) else {
                    // The error's own message only; the request (and its key header) is never echoed.
                    throw HarnessError("HTTP \(status): \(json["error"]?["message"]?.string ?? "no message")")
                }
                return json
            } catch is Busy where attempt < 4 {
            } catch let e as URLError where attempt < 4 && [.timedOut, .networkConnectionLost].contains(e.code) {
            }
            try await Task.sleep(nanoseconds: wait * 1_000_000_000)
            wait *= 2
        }
        throw HarnessError("still busy after 5 tries")
    }

    // MARK: One question

    static func ask(_ q: Question, model: String, effort: String, key: String, tools: ToolSet) async -> Row {
        let start = Date()
        var row = Row(id: q.id, model: model, answeredBy: nil, question: q.question, answer: "", error: nil,
                      stopReason: nil, rounds: 0, searches: [], seconds: 0, input: 0, output: 0, cacheRead: 0,
                      cacheWrite: 0, cost: 0)
        var messages: [JSONValue] = [["role": "user", "content": [["type": "text", "text": .string(q.question)]]]]
        let maxRounds = 8
        do {
            for round in 0..<maxRounds {
                let json = try await post(body(model: model, effort: effort, messages: messages,
                                               last: round == maxRounds - 1, tools: tools), key: key, model: model)
                row.rounds += 1
                row.answeredBy = json["model"]?.string
                let u = json["usage"]
                row.input += u?["input_tokens"]?.int ?? 0
                row.output += u?["output_tokens"]?.int ?? 0
                row.cacheRead += u?["cache_read_input_tokens"]?.int ?? 0
                row.cacheWrite += u?["cache_creation_input_tokens"]?.int ?? 0
                row.stopReason = json["stop_reason"]?.string
                guard case .array(let content)? = json["content"] else { throw HarnessError("no content") }
                if row.stopReason == "refusal" { row.error = "refusal"; break }
                messages.append(["role": "assistant", "content": .array(content)])
                var results: [JSONValue] = []
                var text = ""
                for block in content {
                    switch block["type"]?.string {
                    case "text": text += block["text"]?.string ?? ""
                    case "tool_use":
                        let input = block["input"] ?? [:]
                        row.searches.append(input.jsonText)
                        let out = block["name"]?.string == tools.name ? tools.call(input) : #"{"error":"no such tool"}"#
                        results.append(["type": "tool_result", "tool_use_id": block["id"] ?? "", "content": .string(out)])
                    default: break
                    }
                }
                if results.isEmpty {
                    row.answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    break
                }
                messages.append(["role": "user", "content": .array(results)])
            }
        } catch {
            row.error = "\(error)"
        }
        let p = prices[model] ?? (0, 0)
        row.cost = (Double(row.input) * p.input + Double(row.output) * p.output
                    + Double(row.cacheRead) * p.input * 0.1 + Double(row.cacheWrite) * p.input * 1.25) / 1_000_000
        row.seconds = Date().timeIntervalSince(start)
        return row
    }

    // MARK: The run

    static func run(questions: [Question], insights: Insights, model: String, out: String, only: Set<String>?,
                    maxDollars: Double, effort: String, jobs: Int, toolSet: String = "search") async throws {
        guard prices[model] != nil else { throw HarnessError("no price for \(model); nothing is priced by guess") }
        guard let key = AgentKey.read() else { throw HarnessError("No key: save it with `security add-generic-password -s finances-ask-eval -a anthropic -w`") }
        let tools: ToolSet
        var size = ""
        switch toolSet {
        case "search":
            let txns = transactions(insights)
            tools = ToolSet(system: system, tool: tool, call: { search(txns, $0) })
            size = "\(txns.count) transactions"
        case "all":
            let data = AllDataTool.data(insights)
            tools = ToolSet(system: AllDataTool.system, tool: AllDataTool.tool, call: { AllDataTool.call(data, $0) })
            size = "all data, \(data.txns.count) transactions"
        default: throw HarnessError("--tool must be search or all")
        }
        let todo = questions.filter { only?.contains($0.id) ?? true }
        FileManager.default.createFile(atPath: out, contents: nil)
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: out))
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        var spent = 0.0, done = 0, next = 0
        print("search-agent: \(todo.count) questions, \(model), tool \(tools.name) (\(size)), cap $\(String(format: "%.2f", maxDollars))")
        await withTaskGroup(of: Row.self) { group in
            func start() {
                guard next < todo.count, spent < maxDollars else { return }
                let q = todo[next]
                next += 1
                group.addTask { await ask(q, model: model, effort: effort, key: key, tools: tools) }
            }
            for _ in 0..<max(jobs, 1) { start() }
            while let row = await group.next() {
                spent += row.cost
                done += 1
                if let data = try? enc.encode(row) { handle.write(data + Data("\n".utf8)) }
                print("\(row.id) rounds=\(row.rounds) searches=\(row.searches.count) \(String(format: "%.1f", row.seconds))s"
                      + " $\(String(format: "%.4f", row.cost))\(row.error.map { " error=\($0.prefix(80))" } ?? "")")
                start()
            }
        }
        try handle.close()
        print("search-agent: \(done)/\(todo.count) answered, $\(String(format: "%.2f", spent))"
              + (done < todo.count ? " (stopped at the cap)" : ""))
    }
}

/// The eval key from the login Keychain, through `security`'s standard output only. Never printed.
enum AgentKey {
    static func read() -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", "finances-ask-eval", "-a", "anthropic", "-w"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        let key = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }
}
