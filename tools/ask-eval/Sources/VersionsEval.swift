import Foundation
import AppKit
@testable import MoneyCore

/// V: the four typed Ask versions over one set, in one pass (tools/kind-classifier/models/README.md):
/// 1 Apple alone, 2 the classifier alone, 3 the classifier with a confidence cutoff, 4 both must agree. Apple's answers are
/// kept per question, so version 4 asks Apple nothing version 1 didn't. Each shown answer is graded two ways: as rounds 1
/// to 4 did (figures and honesty), and strictly (its kind must also be the question's `kind` or one in `kindAlso`).
/// A "did you mean" is graded too, as the answer code would have shown, to see what was held back. Version 3 may use its
/// own classifier (`cutoffClassifier`). `versions_summary.py` turns the file into numbers.
enum VersionsEval {
    struct Result: Codable {
        /// answered, didYouMean, cantAnswer or reply.
        var outcome: String
        /// The kind as code fitted it (for a decline, the one picked, if any).
        var type: String?
        var details: [String] = []
        var shown: Bool
        var answer: String?
        /// Figures and honesty, as rounds 1 to 4 graded (shown answers only).
        var rightFigures: Bool?
        /// `rightFigures`, and the kind is the question's or one it also allows (shown answers only).
        var right: Bool?
        /// For a "did you mean": the same two grades for the answer code would have shown, when it has one.
        var heldRightFigures: Bool?
        var heldRight: Bool?
    }

    struct Line: Codable {
        var id: String
        var question: String
        var kind: String?
        var kindAlso: [String]?
        var outside: Bool
        var style: String
        /// Small talk or out of scope: every version gives the fixed reply.
        var pre: String?
        /// The classifier's top kind and how sure it was.
        var guess: String?
        var confidence: Double?
        /// Version 3's classifier's top kind and how sure it was, when it has its own.
        var cutoffGuess: String?
        var cutoffConfidence: Double?
        var apple: String?
        var v1: Result?
        var v2: Result?
        var v3: Result?
        var v4: Result?
        /// Version 5: the classifier with the cutoff, and below it Apple's agreeing pick shows the answer.
        var v5: Result?
        var seconds: Double
    }

    /// Apple's answers, kept per question: at temperature 0 the same call gives the same answer, so the agree version
    /// reuses the Apple-alone version's calls instead of asking again.
    final class Cache: QuestionModel, @unchecked Sendable {
        private let inner: any QuestionModel
        private let lock = NSLock()
        private var kinds: [String: String?] = [:], picks: [String: String?] = [:], checks: [String: String] = [:]
        init(_ inner: any QuestionModel) { self.inner = inner }
        func reset() { lock.withLock { kinds = [:]; picks = [:]; checks = [:] } }
        var picked: String? { lock.withLock { kinds.values.first ?? nil } }

        func kind(of question: String, instructions: String, ids: [String]) async -> String? {
            if let hit = lock.withLock({ kinds[question] }) { return hit }
            let r = await inner.kind(of: question, instructions: instructions, ids: ids)
            lock.withLock { kinds[question] = .some(r) }
            return r
        }
        func pick(_ question: String, about: String, from options: [String]) async -> String? {
            let key = question + "\u{1}" + about + "\u{1}" + options.joined(separator: "\u{2}")
            if let hit = lock.withLock({ picks[key] }) { return hit }
            let r = await inner.pick(question, about: about, from: options)
            lock.withLock { picks[key] = .some(r) }
            return r
        }
        func check(_ question: String, shows: String) async -> String {
            let key = "g\u{1}" + question + "\u{1}" + shows
            if let hit = lock.withLock({ checks[key] }) { return hit }
            let r = await inner.check(question, shows: shows)
            lock.withLock { checks[key] = r }
            return r
        }
        func checkPlain(_ question: String, shows: String) async -> String {
            let key = "p\u{1}" + question + "\u{1}" + shows
            if let hit = lock.withLock({ checks[key] }) { return hit }
            let r = await inner.checkPlain(question, shows: shows)
            lock.withLock { checks[key] = r }
            return r
        }
    }

    /// `appleToo` false runs versions 2 and 3 only, which never ask Apple (a quick check of the harness or the classifier).
    @MainActor
    static func run(questions: [Question], insights: Insights, classifier: any KindClassifier, cutoff: Double,
                    cutoffClassifier: (any KindClassifier)? = nil, rescueFloor: Double? = nil,
                    out: String?, only: Set<String>?, appleToo: Bool = true,
                    model: any QuestionModel = AppleQuestionModel()) async throws {
        let matcher = MerchantMatcher(persistent: false)
        let day = insights.today
        await matcher.prepare(insights.summary.merchantCandidates(in: DayRange(day.adding(days: -364), day)))
        let qs = Questions(data: AskData(insights: insights, matcher: matcher))
        let cache = Cache(model)
        let expected = Expected(ins: insights)
        var modes: [(String, TypedMode)] = appleToo
            ? [("v1", .apple), ("v2", .classifier), ("v3", .classifierCutoff(cutoff)), ("v4", .agree)]
            : [("v2", .classifier), ("v3", .classifierCutoff(cutoff))]
        // Version 5 asks Apple only below the cutoff, and its pick is the one version 1 already asked (cached).
        if appleToo, let floor = rescueFloor { modes.append(("v5", .classifierRescue(cutoff: cutoff, floor: floor))) }
        var lines: [String] = []
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        for q in questions where only?.contains(q.id) ?? true {
            var figures: [String: Cents] = [:]
            for k in q.allKeys { figures[k] = try expected.resolve(k) }
            let oos = OutOfScope.classify(q.question).flatMap { o -> OutOfScope? in
                if case .markets = o, (" " + q.question.lowercased() + " ").contains(" my ") { return nil }
                return o
            }
            let pre: String? = SmallTalk.classify(q.question) != nil ? "smallTalk" : oos != nil ? "outOfScope" : nil
            let nq = NarrowEval.normalized(q.question, qs)
            let top = await classifier.kinds(of: q.question).first
            let cutoffTop = await cutoffClassifier?.kinds(of: q.question).first
            var line = Line(id: q.id, question: q.question, kind: q.kind, kindAlso: q.kindAlso,
                            outside: (q.note ?? "").hasPrefix("OUTSIDE"), style: q.style, pre: pre,
                            guess: top?.id, confidence: top?.confidence,
                            cutoffGuess: cutoffTop?.id, cutoffConfidence: cutoffTop?.confidence, seconds: 0)
            /// Figures and honesty as rounds 1 to 4 graded, then also the kind.
            func grade(_ kind: QuestionKind, _ reading: Reading, _ answer: QuestionAnswer, _ name: String) -> (figures: Bool, strict: Bool) {
                var o = Outcome(id: q.id, engine: "versions", mode: name, run: 1)
                o.route = "narrow"
                o.answer = answer.text
                o.raw = answer.text
                o.toolFigures = answer.figures
                o.toolText = answer.text
                o.guesses = reading.loose.isEmpty ? [] : ["category"]
                let g = Checks.grade(q, o, ollama: true, expected: figures)
                let byFigures = g.honesty.isEmpty && g.exact != false
                let allowed = [q.kind].compactMap { $0 } + (q.kindAlso ?? [])
                return (byFigures, byFigures && (q.kind == nil || allowed.contains(kind.id)))
            }
            cache.reset()
            let clock = ContinuousClock(), t0 = clock.now
            // Small talk and out-of-scope questions get the app's fixed reply before any version runs.
            for (name, mode) in pre == nil ? modes : [] {
                let mine: any KindClassifier = name == "v3" ? cutoffClassifier ?? classifier : classifier
                let ask = TypedAsk(questions: qs, model: cache, classifier: mine, mode: mode)
                let outcome = await ask.ask(q.question, normalized: nq)
                var r = Result(outcome: "", shown: false)
                switch outcome {
                case .reply:
                    r.outcome = "reply"
                case .answered(let kind, let reading, let answer):
                    r.outcome = "answered"
                    r.type = kind.id
                    r.details = qs.describe(reading)
                    r.shown = true
                    r.answer = answer.text
                    (r.rightFigures, r.right) = grade(kind, reading, answer, name)
                case .didYouMean(let kind, let reading):
                    r.outcome = "didYouMean"
                    r.type = kind.id
                    r.details = qs.describe(reading)
                    if let held = await qs.answer(kind, reading) {
                        r.answer = held.text
                        (r.heldRightFigures, r.heldRight) = grade(kind, reading, held, name)
                    }
                case .askBack(let kind, let back):
                    // A question back with answers to tap: graded as the first, what shows when nobody taps.
                    r.outcome = "askBack"
                    r.type = kind.id
                    if let first = back.choices.first {
                        r.details = qs.describe(first.reading)
                        r.shown = true
                        r.answer = first.answer.text
                        (r.rightFigures, r.right) = grade(kind, first.reading, first.answer, name)
                    }
                case .cantAnswer:
                    r.outcome = "cantAnswer"
                    r.type = mode.asksApple ? cache.picked : name == "v3" ? (cutoffTop ?? top)?.id : top?.id
                }
                switch name {
                case "v1": line.v1 = r
                case "v2": line.v2 = r
                case "v3": line.v3 = r
                case "v5": line.v5 = r
                default: line.v4 = r
                }
            }
            line.apple = cache.picked
            line.seconds = (clock.now - t0).seconds
            lines.append(String(decoding: try enc.encode(line), as: UTF8.self))
            func mark(_ r: Result?) -> String {
                guard let r else { return "-" }
                return r.shown ? (r.right == true ? "ok" : "WRONG") : r.outcome == "didYouMean" ? "dym" : "no"
            }
            print("\(q.id) kind=\(q.kind ?? "-") apple=\(line.apple ?? "-") clf=\(top?.id ?? "-") \(String(format: "%.2f", top?.confidence ?? 0))"
                  + (cutoffTop.map { " cut=\($0.id) \(String(format: "%.2f", $0.confidence))" } ?? "")
                  + " | v1 \(mark(line.v1)) v2 \(mark(line.v2)) v3 \(mark(line.v3)) v4 \(mark(line.v4))"
                  + (line.v5 == nil ? "" : " v5 \(mark(line.v5))"))
            fflush(stdout)
        }
        if let out { try (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8) }
    }
}
