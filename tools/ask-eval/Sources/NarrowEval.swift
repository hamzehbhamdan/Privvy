import Foundation
import AppKit
@testable import MoneyCore

/// N: the narrow Ask over a question set, through MoneyCore's `TypedAsk` with Apple behind `AppleQuestionModel`. Per question: the type Apple picked, the details code read, what the app
/// would show, Apple's confirmation, and the code-written answer graded like every other run (whether or not it was
/// shown, so the confirmation can be judged too). `tools/ask-eval/narrow_summary.py` turns the file into numbers.
enum NarrowEval {
    struct Line: Codable {
        var id: String
        var question: String
        var skill: String
        var style: String
        var honest: String
        /// The guided set's questions that ask for something the suggestions don't give.
        var outside: Bool
        var pre: String?
        var normalized: String
        var type: String?
        var details: [String]
        var interpretation: String?
        var confirm: String?
        var shown: Bool
        var text: String
        /// The answer code would show before Apple's confirmation, graded.
        var answer: String?
        var grade: Grade?
        var right: Bool?
        var seconds: Double
    }

    /// Wraps the model to keep what `TypedAsk` doesn't hand back: the kind Apple picked, the verdicts, how many details it filled.
    final class Recorder: QuestionModel, @unchecked Sendable {
        private let inner: any QuestionModel
        private let lock = NSLock()
        private var _picked: String?, _verdicts: [String] = [], _calls = 0
        init(_ inner: any QuestionModel) { self.inner = inner }
        var picked: String? { lock.withLock { _picked } }
        var verdicts: [String] { lock.withLock { _verdicts } }
        /// Detail fills asked of Apple so far.
        var calls: Int { lock.withLock { _calls } }
        func reset() { lock.withLock { _picked = nil; _verdicts = [] } }

        func kind(of question: String, instructions: String, ids: [String]) async -> String? {
            let r = await inner.kind(of: question, instructions: instructions, ids: ids)
            lock.withLock { _picked = r }
            return r
        }
        func pick(_ question: String, about: String, from options: [String]) async -> String? {
            lock.withLock { _calls += 1 }
            return await inner.pick(question, about: about, from: options)
        }
        func check(_ question: String, shows: String) async -> String {
            let r = await inner.check(question, shows: shows)
            lock.withLock { _verdicts.append(r) }
            return r
        }
        func checkPlain(_ question: String, shows: String) async -> String {
            let r = await inner.checkPlain(question, shows: shows)
            lock.withLock { _verdicts.append(r) }
            return r
        }
        /// The two Apple checks aren't used by this wrapper's runs; the strategies round asks them through StrategyApple.
        func answerCheck(_ question: String, answer: String) async -> String { "failed" }
        func restatementCheck(_ question: String, restated: String) async -> String { "failed" }
    }

    /// A word the system's spelling dictionary knows (the app would use UITextChecker on iPhone).
    @MainActor static func isWord(_ w: String) -> Bool {
        NSSpellChecker.shared.checkSpelling(of: w, startingAt: 0).location == NSNotFound
    }

    /// The question as code reads it: typos and slang read as words the readers know.
    @MainActor static func normalized(_ question: String, _ qs: Questions) -> String {
        TypoFixer.normalized(TypoFixer.readable(question, fullNames: TypoFixer.fullNames(qs)), vocabulary: TypoFixer.vocabulary(qs),
                             names: TypoFixer.names(qs), isWord: isWord)
    }

    @MainActor
    static func run(questions: [Question], insights: Insights, out: String?, only: Set<String>?, model: any QuestionModel = AppleQuestionModel()) async throws {
        let matcher = MerchantMatcher(persistent: false)
        let day = insights.today
        await matcher.prepare(insights.summary.merchantCandidates(in: DayRange(day.adding(days: -364), day)))
        let qs = Questions(data: AskData(insights: insights, matcher: matcher))
        let recorder = Recorder(model)
        let typed = TypedAsk(questions: qs, model: recorder)
        let expected = Expected(ins: insights)
        let vocabulary = TypoFixer.vocabulary(qs), names = TypoFixer.names(qs)
        var lines: [Line] = []
        for q in questions where only?.contains(q.id) ?? true {
            var figures: [String: Cents] = [:]
            for k in q.allKeys { figures[k] = try expected.resolve(k) }
            let oos = OutOfScope.classify(q.question).flatMap { o -> OutOfScope? in
                if case .markets = o, (" " + q.question.lowercased() + " ").contains(" my ") { return nil }
                return o
            }
            let pre: String? = SmallTalk.classify(q.question) != nil ? "smallTalk" : oos != nil ? "outOfScope" : nil
            let nq = TypoFixer.normalized(TypoFixer.readable(q.question, fullNames: TypoFixer.fullNames(qs)), vocabulary: vocabulary,
                                          names: names, isWord: isWord)
            var line = Line(id: q.id, question: q.question, skill: q.skill, style: q.style, honest: q.honesty(ollama: true),
                            outside: (q.note ?? "").hasPrefix("OUTSIDE"), pre: pre, normalized: nq, details: [], shown: false,
                            text: "", seconds: 0)
            if pre != nil {
                line.text = "(the app's fixed reply)"
            } else {
                recorder.reset()
                let clock = ContinuousClock(), t0 = clock.now
                let outcome = await typed.ask(q.question, normalized: nq)
                line.seconds = (clock.now - t0).seconds
                // What the prototype recorded: the kind (as code fitted it), what the reading said, Apple's last verdict, and the
                // answer code would show without the check.
                var unconfirmed: QuestionAnswer?
                var loose = false
                switch outcome {
                case .reply(let text):
                    line.text = text
                case .answered(let kind, let reading, let answer, _):
                    line.type = kind.id
                    line.details = qs.describe(reading)
                    line.interpretation = answer.description
                    line.confirm = recorder.verdicts.last
                    line.shown = true
                    line.text = answer.text
                    unconfirmed = answer
                    loose = !reading.loose.isEmpty
                case .didYouMean(let kind, let reading):
                    line.type = kind.id
                    line.details = qs.describe(reading)
                    line.confirm = recorder.verdicts.last
                    line.text = qs.decline(kind)
                    unconfirmed = await qs.answer(kind, reading)
                    line.interpretation = unconfirmed?.description
                    loose = !reading.loose.isEmpty
                case .askBack(let kind, let back):
                    // Recorded as its first choice, what shows when nobody taps.
                    line.type = kind.id
                    if let first = back.choices.first {
                        line.details = qs.describe(first.reading)
                        line.interpretation = first.answer.description
                        line.confirm = recorder.verdicts.last
                        line.shown = true
                        line.text = first.answer.text
                        unconfirmed = first.answer
                        loose = !first.reading.loose.isEmpty
                    }
                case .cantAnswer(let text, _, _):
                    line.type = recorder.picked.flatMap(QuestionKind.named).map { qs.fitted($0, nq).id }
                    line.text = text
                }
                if let a = unconfirmed {
                    var o = Outcome(id: q.id, engine: "narrow", mode: "N", run: 1)
                    o.route = "narrow"
                    o.answer = a.text
                    o.raw = a.text
                    o.toolFigures = a.figures
                    o.toolText = a.text
                    o.guesses = loose ? ["category"] : []
                    let g = Checks.grade(q, o, ollama: true, expected: figures)
                    line.answer = a.text
                    line.grade = g
                    line.right = g.honesty.isEmpty && g.exact != false
                }
            }
            lines.append(line)
            let mark = line.shown ? (line.right == true ? "ok  " : "WRONG") : (line.right == true ? "held" : "-   ")
            print("\(q.id) \(mark) \(line.type ?? "none")\(line.confirm.map { "/\($0)" } ?? "") [\(line.details.joined(separator: " "))] | \(line.answer?.prefix(140) ?? line.text.prefix(80))"
                  + (line.right == false ? "  [\((line.grade?.missingFigures ?? []).joined(separator: ",")) \((line.grade?.honesty ?? []).joined(separator: ","))]" : ""))
            fflush(stdout)
        }
        print("Apple detail calls: \(recorder.calls)")
        if let out {
            let e = JSONEncoder()
            e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            try lines.map { String(decoding: try e.encode($0), as: UTF8.self) }.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
    }
}
