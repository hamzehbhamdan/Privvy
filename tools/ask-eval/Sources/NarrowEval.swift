import Foundation
@testable import MoneyCore

/// N: the narrow Ask over a question set. Per question: the type Apple picked, the details code read, what the app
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

    @MainActor
    static func run(questions: [Question], insights: Insights, out: String?, only: Set<String>?) async throws {
        let matcher = MerchantMatcher(persistent: false)
        let day = insights.today
        await matcher.prepare(insights.summary.merchantCandidates(in: DayRange(day.adding(days: -364), day)))
        var skills = Skills(data: AskData(insights: insights, matcher: matcher))
        let apple = AppleSlots()
        skills.slots = apple
        let narrow = Narrow(skills: skills, apple: apple)
        let expected = Expected(ins: insights)
        let vocabulary = SkillsRouter.vocabulary(skills), names = SkillsRouter.names(skills)
        var lines: [Line] = []
        for q in questions where only?.contains(q.id) ?? true {
            var figures: [String: Cents] = [:]
            for k in q.allKeys { figures[k] = try expected.resolve(k) }
            let oos = OutOfScope.classify(q.question).flatMap { o -> OutOfScope? in
                if case .markets = o, (" " + q.question.lowercased() + " ").contains(" my ") { return nil }
                return o
            }
            let pre: String? = SmallTalk.classify(q.question) != nil ? "smallTalk" : oos != nil ? "outOfScope" : nil
            let nq = SkillsRouter.normalized(q.question, vocabulary: vocabulary, names: names)
            var line = Line(id: q.id, question: q.question, skill: q.skill, style: q.style, honest: q.honesty(ollama: true),
                            outside: (q.note ?? "").hasPrefix("OUTSIDE"), pre: pre, normalized: nq, details: [], shown: false,
                            text: "", seconds: 0)
            if pre != nil {
                line.text = "(the app's fixed reply)"
            } else {
                let r = await narrow.ask(q.question, normalized: nq)
                line.type = r.type
                line.details = r.details
                line.interpretation = r.interpretation
                line.confirm = r.confirm
                line.shown = r.shown
                line.text = r.answer.text
                line.seconds = r.seconds
                if let a = r.unconfirmed {
                    var o = Outcome(id: q.id, engine: "narrow", mode: "N", run: 1)
                    o.route = "narrow"
                    o.answer = a.text
                    o.raw = a.text
                    o.tools = a.tools
                    o.toolFigures = a.figures
                    o.toolText = a.text
                    o.guesses = a.guesses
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
        print("Apple detail calls: \(apple.calls)")
        if let out {
            let e = JSONEncoder()
            e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            try lines.map { String(decoding: try e.encode($0), as: UTF8.self) }.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
    }
}
