import Foundation
@testable import MoneyCore

/// P: dev sets through the app's real typed path (`TypedAsk`), with any classifier's saved predictions replayed. Per
/// question: what version 2 (classifier alone, no cutoff), version 1 (Apple alone) and version 4 (both agree) would
/// do, and the classifier's confidence, so `pipeline.py` can apply any cutoff afterwards. Apple's answers are kept in
/// a file, so after one pass every later run is free. Dev sets only: type-level grading, no figures.
enum PipelineEval {
    struct Item: Codable {
        var id: String
        var text: String
        var kind: String
        var also: [String] = []
        var outside: Bool = false
    }

    struct Label: Codable {
        var label: String
        var p: Double
    }

    struct Pred: Codable {
        var id: String
        var top: [Label]
    }

    struct Result: Codable {
        /// answered, didYouMean, cantAnswer or reply.
        var outcome: String
        var type: String?
    }

    struct Line: Codable {
        var id: String
        var kind: String
        var also: [String]
        var outside: Bool
        var guess: String?
        var confidence: Double?
        var v2: Result
        var v1: Result?
        var v4: Result?
        var apple: String?
    }

    /// Saved predictions as a classifier, looked up by the question's text.
    final class Replay: KindClassifier, @unchecked Sendable {
        let byText: [String: [KindGuess]]
        init(items: [Item], preds: [Pred]) {
            let byID = Dictionary(preds.map { ($0.id, $0.top) }, uniquingKeysWith: { a, _ in a })
            var m: [String: [KindGuess]] = [:]
            for it in items {
                m[it.text] = (byID[it.id] ?? []).map { KindGuess(id: $0.label, confidence: $0.p) }
            }
            byText = m
        }
        func kinds(of question: String) async -> [KindGuess] { byText[question] ?? [] }
    }

    /// Apple's answers by prompt, kept on disk.
    final class Saved: QuestionModel, @unchecked Sendable {
        private let inner: any QuestionModel
        private let url: URL
        private let lock = NSLock()
        private var answers: [String: String] = [:]
        private(set) var asked = 0
        /// The last kind Apple picked (for the line).
        var lastKind: String?
        init(_ inner: any QuestionModel, file: URL) {
            self.inner = inner
            url = file
            if let d = try? Data(contentsOf: file), let a = try? JSONDecoder().decode([String: String].self, from: d) { answers = a }
        }
        func save() throws {
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            try lock.withLock { try enc.encode(answers) }.write(to: url)
        }
        private func cached(_ key: String, _ make: () async -> String?) async -> String? {
            if let hit = lock.withLock({ answers[key] }) { return hit == "\u{0}" ? nil : hit }
            let r = await make()
            lock.withLock { answers[key] = r ?? "\u{0}"; asked += 1 }
            return r
        }
        func kind(of question: String, instructions: String, ids: [String]) async -> String? {
            let r = await cached("k\u{1}" + question) { await inner.kind(of: question, instructions: instructions, ids: ids) }
            lastKind = r
            return r
        }
        func pick(_ question: String, about: String, from options: [String]) async -> String? {
            await cached("p\u{1}" + question + "\u{1}" + about + "\u{1}" + options.joined(separator: "\u{2}")) {
                await inner.pick(question, about: about, from: options)
            }
        }
        func check(_ question: String, shows: String) async -> String {
            await cached("c\u{1}" + question + "\u{1}" + shows) { await inner.check(question, shows: shows) } ?? "no"
        }
        func checkPlain(_ question: String, shows: String) async -> String {
            await cached("q\u{1}" + question + "\u{1}" + shows) { await inner.checkPlain(question, shows: shows) } ?? "no"
        }
        /// The two Apple checks aren't used by this wrapper's runs; the strategies round asks them through StrategyApple.
        func answerCheck(_ question: String, answer: String) async -> String { "failed" }
        func restatementCheck(_ question: String, restated: String) async -> String { "failed" }
    }

    static func result(_ o: TypedOutcome) -> Result {
        switch o {
        case .reply: Result(outcome: "reply")
        case .answered(let k, _, _, _): Result(outcome: "answered", type: k.id)
        case .didYouMean(let k, _): Result(outcome: "didYouMean", type: k.id)
        case .cantAnswer: Result(outcome: "cantAnswer")
        // Asked back: graded as what's shown when nobody taps, the first choice.
        case .askBack(let k, _): Result(outcome: "askBack", type: k.id)
        }
    }

    @MainActor
    static func run(items: [Item], preds: [Pred], live: (any KindClassifier)? = nil, insights: Insights, out: String, apple: URL?,
                    model: any QuestionModel = AppleQuestionModel()) async throws {
        let matcher = MerchantMatcher(persistent: false)
        let day = insights.today
        await matcher.prepare(insights.summary.merchantCandidates(in: DayRange(day.adding(days: -364), day)))
        let qs = Questions(data: AskData(insights: insights, matcher: matcher))
        let replay: any KindClassifier = live ?? Replay(items: items, preds: preds)
        let saved = apple.map { Saved(model, file: $0) }
        var lines: [String] = []
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        for (n, it) in items.enumerated() {
            let nq = NarrowEval.normalized(it.text, qs)
            let top = await replay.kinds(of: it.text).first
            let v2 = await TypedAsk(questions: qs, model: (saved as (any QuestionModel)?) ?? Never(), classifier: replay, mode: .classifier).ask(it.text, normalized: nq)
            var line = Line(id: it.id, kind: it.kind, also: it.also, outside: it.outside, guess: top?.id,
                            confidence: top?.confidence, v2: result(v2))
            if let saved {
                saved.lastKind = nil
                line.v1 = result(await TypedAsk(questions: qs, model: saved, mode: .apple).ask(it.text, normalized: nq))
                line.apple = saved.lastKind
                line.v4 = result(await TypedAsk(questions: qs, model: saved, classifier: replay, mode: .agree).ask(it.text, normalized: nq))
                if saved.asked > 0, saved.asked % 25 == 0 { try saved.save() }
            }
            lines.append(String(decoding: try enc.encode(line), as: UTF8.self))
            if saved != nil, n % 25 == 0 { print("  \(n + 1)/\(items.count)"); fflush(stdout) }
        }
        try saved?.save()
        try (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        print("wrote \(lines.count) lines to \(out)\(saved.map { ", asked Apple \($0.asked) new times" } ?? "")")
    }

    /// For the classifier-only pass: a model that is never asked.
    struct Never: QuestionModel {
        func kind(of question: String, instructions: String, ids: [String]) async -> String? { nil }
        func pick(_ question: String, about: String, from options: [String]) async -> String? { nil }
        func check(_ question: String, shows: String) async -> String { "no" }
        func checkPlain(_ question: String, shows: String) async -> String { "no" }
        func answerCheck(_ question: String, answer: String) async -> String { "failed" }
        func restatementCheck(_ question: String, restated: String) async -> String { "failed" }
    }
}
