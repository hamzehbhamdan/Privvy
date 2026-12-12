import Foundation
import FoundationModels
@testable import MoneyCore

/// D: a tiny model call that only picks a skill: no tools, no data, a short list of skills, the question.
@Generable
enum SkillID: String, CaseIterable {
    case afford, subscriptions, cardPayoff, emergencyFund, monthDiff, paycheckSplit, irregularIncome, investments
    case spending, budget, bills, netWorth, accounts, transactions, other
}

@Generable
struct SkillPick {
    @Guide(description: "The one skill that answers the question")
    var skill: SkillID
}

enum PickEval {
    /// One line per skill: what it's for. Kept short; this is the whole prompt besides the question.
    static let menu = """
    afford: can I afford a purchase, how much can I spend
    subscriptions: subscriptions and recurring bills, what they cost, cancelling
    cardPayoff: paying off credit cards, APR, interest, minimums
    emergencyFund: emergency fund, savings cushion, how long savings last
    monthDiff: why spending changed, comparing months
    paycheckSplit: paycheck split, 50/30/20, savings rate, take-home pay
    irregularIncome: income that varies, earnings, side income, taxes set aside
    investments: investments, 401k, IRA, holdings, allocation
    spending: how much was spent on something
    budget: budget status, over or under budget
    bills: what's due and when
    netWorth: net worth and its change
    accounts: account balances, what's owed
    transactions: finding or counting purchases
    other: greetings, help, anything not about the person's money
    """

    static let instructions = "Pick the skill that answers the person's question about their money. Skills:\n" + menu

    struct Line: Codable {
        var id: String
        var skill: String
        var picked: String
        var right: Bool
        var seconds: Double
        var inputTokens: Int?
        var error: String?
    }

    static func run(questions: [Question], insights: Insights, engine: String, model: String, out: String?) async throws {
        let clock = ContinuousClock()
        var lines: [Line] = []
        if engine == "ollama" { try await OllamaClient().load(model) }
        else { _ = try? await LanguageModelSession(instructions: "Reply with one word.").respond(to: "Hello") }
        let schema: JSONValue = [
            "type": "object",
            "properties": ["skill": ["type": "string", "enum": .array(SkillID.allCases.map { .string($0.rawValue) })]],
            "required": ["skill"],
        ]
        let recorder = OllamaRecorder()
        let client = OllamaClient(transport: recorder)
        let t0 = clock.now
        for q in questions {
            let start = clock.now
            var picked = "", error: String?, tokens: Int?
            do {
                if engine == "ollama" {
                    let reply = try await client.chat(model: model, messages: [.init(role: .system, content: instructions),
                                                                               .init(role: .user, content: q.question)],
                                                      format: schema, options: OllamaClient.ChatOptions(temperature: 0, contextTokens: 2048))
                    picked = JSONValue.parse(reply.content)?["skill"]?.string ?? "?"
                    tokens = recorder.stats.last?.promptTokens
                } else {
                    let session = LanguageModelSession(instructions: instructions)
                    let r = try await session.respond(to: q.question, generating: SkillPick.self, options: GenerationOptions(temperature: 0))
                    picked = r.content.skill.rawValue
                    tokens = r.usage.input.totalTokenCount
                }
            } catch let e {
                error = "\(e)"
            }
            let ok = picked == q.skill || (q.skillAlso ?? []).contains(picked)
            lines.append(Line(id: q.id, skill: q.skill, picked: picked, right: ok, seconds: (clock.now - start).seconds,
                              inputTokens: tokens, error: error))
            print("\(q.id) \(ok ? "ok " : "MISS") \(picked)  \"\(q.question)\"")
            fflush(stdout)
        }
        let total = (clock.now - t0).seconds
        let right = lines.filter(\.right).count
        let secs = lines.map(\.seconds).sorted()
        print("Pick (\(engine == "ollama" ? model : "Apple Intelligence")): \(right)/\(lines.count) right (\(RouterEval.pct(right, lines.count))); "
              + String(format: "p50 %.2f s, p95 %.2f s, %.0f s in all", secs[secs.count / 2], secs[Int(Double(secs.count) * 0.95)], total)
              + "; input tokens p50 \(lines.compactMap(\.inputTokens).sorted().dropFirst(lines.count / 2).first ?? 0)")
        var bySkill: [String: (Int, Int)] = [:]
        for l in lines { bySkill[l.skill, default: (0, 0)].0 += 1; bySkill[l.skill, default: (0, 0)].1 += l.right ? 1 : 0 }
        for s in Skill.all { if let v = bySkill[s] { print("  \(s): \(v.1)/\(v.0)") } }
        if let out {
            let e = JSONEncoder()
            e.outputFormatting = [.sortedKeys]
            try lines.map { String(decoding: try e.encode($0), as: UTF8.self) }.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
    }
}
