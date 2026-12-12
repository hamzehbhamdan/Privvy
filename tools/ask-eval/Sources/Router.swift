import Foundation
@testable import MoneyCore

/// C: a deterministic router prototype, the way `AskFallback` routes: keywords, plus the app's own question
/// readers (`SmallTalk`, `QueryParser`, `SpendingSubject`). It scores every skill and picks the best; it's "unsure"
/// when nothing scores or two skills tie, which is where a tiny model call (D) would decide.
///
/// Written from the research report's skill definitions (section 4) and everyday money words, before it was scored.
/// `tuned` adds what one pass over the first-pass subset's misses taught; the questions outside the subset are its
/// held-out check.
enum Router {
    struct Decision: Codable, Sendable {
        var skill: String
        var sure: Bool
        var scores: [String: Int]
    }

    /// (skill, weight, phrases). A phrase matches as a substring of the lowercased question padded with spaces.
    typealias Rule = (skill: String, weight: Int, phrases: [String])

    static let rules: [Rule] = [
        ("afford", 4, ["afford", "can i buy", "should i buy", "enough money for", "enough for a", "free to spend",
                       "how much can i spend", "before payday", "before my paycheck", "broke", "fit in my budget",
                       "put me over", "over budget if"]),
        ("subscriptions", 4, ["subscription", " subs ", " subs?", "cancel", "membership", "recurring", "streaming",
                              "charging me", "go up in price", "price increase"]),
        ("cardPayoff", 4, ["pay off", "payoff", "paid off", " apr", "interest", "credit card debt", "card debt",
                           "minimum payment", "avalanche", "snowball", "balance transfer", "utilization", "debt free",
                           "debt-free", "get out of debt"]),
        ("emergencyFund", 4, ["emergency", "rainy day", "cushion", "safety net", "lost my job", "lose my job",
                              "live off", "money last", "savings last", "months of expenses", "surprise"]),
        ("monthDiff", 4, ["why did i spend", "why was", "what changed", "different", "compared to", " vs ", " vs. ",
                          "versus", "more than usual", "spike", "go up", "went up", "spending up", "biggest change",
                          "new places", "one-off", "how come"]),
        ("paycheckSplit", 4, ["50/30/20", "50 30 20", "needs vs wants", "needs and wants", "take home", "take-home",
                              "savings rate", "percent of my income", "% of my", "portion of my income", "fixed costs",
                              "split my paycheck", "paycheck go", "paycheck split"]),
        ("irregularIncome", 4, ["income varies", "irregular", "pay myself", "side income", "freelance", "client",
                                "estimated tax", "quarterly tax", "set aside for tax", "slow month", "income steady",
                                "lowest income", "worst month for income"]),
        ("investments", 4, ["invest", "portfolio", "401k", "401(k)", " ira", "holding", "stocks", "bonds", " vti",
                            "fees", "rate of return", "gains", "diversified", "retirement"]),
        ("spending", 2, ["spend", "spent", "spending", "blown", "blew", "cost me"]),
        ("budget", 3, ["budget", "on track", "budgt"]),
        ("bills", 3, ["due", "bills", "bill ", "upcoming", "coming up", "coming out", "next paycheck"]),
        ("netWorth", 4, ["net worth", "networth", "richer", "poorer"]),
        ("accounts", 3, ["balance", "checking", "account", "how much money do i have", "overdrawn", "owe "]),
        ("transactions", 3, ["find ", "transaction", "purchases", "search", "list my", "how many times", "charge from",
                             "refund", "charged twice", "biggest purchase"]),
        ("irregularIncome", 2, ["earn", "income", "made in", "make in", "paycheck amounts"]),
        ("other", 4, ["weather", "poem", "credit score", "bitcoin", "stock market", "get rich", "stressed", "transfer $",
                      "who are you", "what can you do"]),
    ]

    /// Added after one pass over the subset's misses (see the report).
    static let tunedRules: [Rule] = [
        ("afford", 3, ["if i buy", "ok if i buy", "aford", "lowest balance", "before my next paycheck"]),
        ("monthDiff", 3, ["money go"]),
        ("paycheckSplit", 6, ["needs vs wants", "needs and wants"]),
        ("paycheckSplit", 4, ["of my paycheck", "of my income"]),
        ("other", 5, ["tax will i owe", "how much tax"]),
    ]

    static func route(_ question: String, today: DayKey, categories: [Category], tuned: Bool) -> Decision {
        if let talk = SmallTalk.classify(question) {
            return Decision(skill: "other", sure: true, scores: ["other": talk == .help ? 5 : 10])
        }
        let q = " " + question.lowercased().replacingOccurrences(of: "\u{2019}", with: "'") + " "
        var scores: [String: Int] = [:]
        for rule in rules + (tuned ? tunedRules : []) {
            // v1 added a rule's weight for every phrase it matched ("spend" and "spending" both); tuned counts a
            // rule once.
            let hits = rule.phrases.filter { q.contains($0) }.count
            scores[rule.skill, default: 0] += rule.weight * (tuned ? min(hits, 1) : hits)
        }
        // Two periods named ("October vs November"): the question parser leaves them to a comparison.
        let names = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october",
                     "november", "december", " jan ", " feb ", " mar ", " apr ", " jun ", " jul ", " aug ", " sep ", " oct ",
                     " nov ", " dec ", "last month", "this month"]
        if names.filter({ q.contains($0) }).count >= 2, QueryParser.period(in: question, today: today) == nil {
            scores["monthDiff", default: 0] += 3
        }
        // A category or a phrase the spending tools read ("groceries", "coffee", "Starbucks").
        if case .all = SpendingSubject.named(in: question, today: today, categories: categories) {} else {
            scores["spending", default: 0] += 1
        }
        let best = scores.values.max() ?? 0
        let top = scores.filter { $0.value == best }.map(\.key).sorted()
        guard best > 0 else { return Decision(skill: "other", sure: false, scores: scores) }
        // Ties: a ranked skill wins over a topic it overlaps with only when it scores alone.
        return Decision(skill: top[0], sure: top.count == 1 && best >= 3, scores: scores)
    }
}

/// Scores the router on the whole set: accuracy, how often it's sure, and the time per question.
enum RouterEval {
    struct Line: Codable {
        var id: String
        var skill: String
        var routed: String
        var sure: Bool
        var right: Bool
        var subset: Bool
        var tuned: Bool
    }

    static func run(questions: [Question], insights: Insights, out: String?) throws {
        let cats = insights.ledger.categories
        var lines: [Line] = []
        for tuned in [false, true] {
            let clock = ContinuousClock()
            var decisions: [Router.Decision] = []
            // Timed over many passes: a single question is far below the clock's resolution to matter.
            let passes = 50
            let t0 = clock.now
            for _ in 0..<passes {
                decisions = questions.map { Router.route($0.question, today: insights.today, categories: cats, tuned: tuned) }
            }
            let perQuestion = (clock.now - t0).seconds / Double(passes * questions.count)
            var right = 0, sure = 0, sureRight = 0
            var bySkill: [String: (n: Int, ok: Int)] = [:]
            var heldOut = (n: 0, ok: 0)
            for (q, d) in zip(questions, decisions) {
                let ok = d.skill == q.skill || (q.skillAlso ?? []).contains(d.skill)
                right += ok ? 1 : 0
                if d.sure { sure += 1; sureRight += ok ? 1 : 0 }
                bySkill[q.skill, default: (0, 0)].n += 1
                bySkill[q.skill, default: (0, 0)].ok += ok ? 1 : 0
                if !q.subset { heldOut.n += 1; heldOut.ok += ok ? 1 : 0 }
                lines.append(Line(id: q.id, skill: q.skill, routed: d.skill, sure: d.sure, right: ok, subset: q.subset, tuned: tuned))
            }
            print("Router \(tuned ? "tuned" : "v1 (as first written)"): \(right)/\(questions.count) right (\(pct(right, questions.count))); "
                  + "sure on \(sure) (\(pct(sure, questions.count))), right when sure \(sureRight)/\(sure) (\(pct(sureRight, sure))); "
                  + "outside the subset \(heldOut.ok)/\(heldOut.n) (\(pct(heldOut.ok, heldOut.n))); "
                  + String(format: "%.1f µs per question", perQuestion * 1e6))
            for s in Skill.all { if let v = bySkill[s] { print("  \(s): \(v.ok)/\(v.n)") } }
            if tuned {
                print("  Misses:")
                for (q, d) in zip(questions, decisions) where !(d.skill == q.skill || (q.skillAlso ?? []).contains(d.skill)) {
                    print("    \(q.id) -> \(d.skill)\(d.sure ? "" : " (unsure)")  \"\(q.question)\"")
                }
            }
        }
        if let out {
            let e = JSONEncoder()
            e.outputFormatting = [.sortedKeys]
            try lines.map { String(decoding: try e.encode($0), as: UTF8.self) }.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
    }

    static func pct(_ a: Int, _ b: Int) -> String { b == 0 ? "-" : String(format: "%.0f%%", Double(a) / Double(b) * 100) }
}
