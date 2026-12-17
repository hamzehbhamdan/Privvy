import Foundation
@testable import MoneyCore

/// G: every question graded under every type, code only, as `StrategyEval.grade` grades a candidate (figures, honesty,
/// the type). With it, any classifier's or combination's outcome is a lookup of its top type's line, so
/// tools/ask-eval/strategies/overnight can compare combinations without running the app again.
/// `checks` adds Apple's three checks (restatement, answer, both with today's date) for chosen (question, type)
/// pairs, cached in the index folder's apple-cache.json as the strategies run caches them.
enum GradeAll {
    struct Line: Codable {
        var id: String
        var outside: Bool
        var pre: String?
        var kinds: [String: StrategyEval.Graded]
        /// The question as code reads it (`TypoFixer`), for reading the misses.
        var nq: String?
    }

    struct Pair: Codable {
        var id: String
        var kind: String
    }

    struct Checked: Codable {
        var id: String
        var kind: String
        var verify: StrategyApple.Verify?
        var answerCheck: StrategyApple.Verify?
        var match: StrategyApple.Verify?
    }

    @MainActor
    static func setup(_ ins: Insights) async -> (Questions, Expected) {
        let matcher = MerchantMatcher(persistent: false)
        let day = ins.today
        await matcher.prepare(ins.summary.merchantCandidates(in: DayRange(day.adding(days: -364), day)))
        return (Questions(data: AskData(insights: ins, matcher: matcher)), Expected(ins: ins))
    }

    static func pre(_ q: Question) -> String? {
        let oos = OutOfScope.classify(q.question).flatMap { o -> OutOfScope? in
            if case .markets = o, (" " + q.question.lowercased() + " ").contains(" my ") { return nil }
            return o
        }
        return SmallTalk.classify(q.question) != nil ? "smallTalk" : oos != nil ? "outOfScope" : nil
    }

    @MainActor
    static func run(questions: [Question], insights ins: Insights, out: String) async throws {
        let (qs, expected) = await setup(ins)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var lines: [String] = []
        for q in questions {
            var figures: [String: Cents] = [:]
            for k in q.allKeys { figures[k] = try expected.resolve(k) }
            let nq = NarrowEval.normalized(q.question, qs)
            var kinds: [String: StrategyEval.Graded] = [:]
            for kind in QuestionKind.all { kinds[kind.id] = await StrategyEval.grade(kind, nq, qs, q, figures) }
            let line = Line(id: q.id, outside: (q.note ?? "").hasPrefix("OUTSIDE"), pre: pre(q), kinds: kinds, nq: nq)
            lines.append(String(decoding: try enc.encode(line), as: UTF8.self))
            if lines.count % 50 == 0 { print("graded \(lines.count)"); fflush(stdout) }
        }
        try (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        print("wrote \(lines.count) lines -> \(out)")
    }

    /// Every type's confidence for each question, from a model folder loaded the app's way (one part or several).
    static func probs(questions: [Question], insights ins: Insights, setup: KindModels.Setup, out: String) async throws {
        guard let classifier = setup.classifier(ins) else { throw HarnessError("no classifier in the model folder") }
        var lines: [String] = []
        for q in questions {
            var p: [String: Double] = [:]
            for g in await classifier.kinds(of: q.question) { p[g.id] = g.confidence }
            let d = try JSONSerialization.data(withJSONObject: ["id": q.id, "p": p], options: [.sortedKeys])
            lines.append(String(decoding: d, as: UTF8.self))
        }
        try (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        print("wrote \(lines.count) lines -> \(out)")
    }

    /// Apple's checks for each pair whose type gave an answer. Lines already in `out` are kept.
    @MainActor
    static func checks(questions: [Question], insights ins: Insights, pairs: [Pair], indexDir: URL, out: String) async throws {
        let (qs, expected) = await setup(ins)
        let lists = StrategyEval.Lists(ins, qs)
        StrategyApple.loadCache(indexDir.appendingPathComponent("apple-cache.json"))
        defer { StrategyApple.saveCache() }
        var done = Set<String>()
        var lines: [String] = []
        if let old = try? String(contentsOfFile: out, encoding: .utf8) {
            for l in old.split(separator: "\n") {
                if let d = l.data(using: .utf8), let x = try? JSONDecoder().decode(Checked.self, from: Data(d)) {
                    done.insert(x.id + "|" + x.kind); lines.append(String(l))
                }
            }
        }
        let byID = Dictionary(questions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var n = 0
        for p in pairs where !done.contains(p.id + "|" + p.kind) {
            guard let q = byID[p.id], let kind = QuestionKind.named(p.kind) else { continue }
            done.insert(p.id + "|" + p.kind)
            var figures: [String: Cents] = [:]
            for k in q.allKeys { figures[k] = try expected.resolve(k) }
            let g = await StrategyEval.grade(kind, NarrowEval.normalized(q.question, qs), qs, q, figures)
            var c = Checked(id: p.id, kind: p.kind)
            if g.stop == "ok" || g.stop == "askBack", let restated = g.restated {
                c.verify = await StrategyApple.verify(question: q.question, restated: restated)
                if let answer = g.answer {
                    c.answerCheck = await StrategyApple.answerCheck(question: q.question, answer: answer)
                    c.match = await StrategyApple.match(question: q.question, restated: restated, answer: answer, today: lists.todayText)
                }
            }
            lines.append(String(decoding: try enc.encode(c), as: UTF8.self))
            n += 1
            if n % 25 == 0 {
                try (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
                print("checked \(n)"); fflush(stdout)
            }
        }
        try (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        print("wrote \(lines.count) lines -> \(out)")
    }
}
