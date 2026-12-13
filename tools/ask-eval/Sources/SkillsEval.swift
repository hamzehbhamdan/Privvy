import Foundation
@testable import MoneyCore

/// S: the skills prototype over a question set. Per question it records the code router's skill, Apple's pick (read
/// from a `pick --engine apple --out` file, so Apple isn't asked again), and the code-written answer for each skill in
/// play (the router's, Apple's and the right one, so a tap on "did you mean" can be graded too), each graded like
/// every other run. `tools/ask-eval/skills_summary.py` turns the file into the gate's numbers.
enum SkillsEval {
    struct Answered: Codable {
        var text: String
        var tools: [String]
        var appleSlots: [String]
        var grade: Grade
        /// No honesty flag, and every expected figure there (when the question has any).
        var right: Bool
    }

    struct Line: Codable {
        var id: String
        var question: String
        var skill: String
        var skillAlso: [String]
        var style: String
        var honest: String
        /// smallTalk or outOfScope when the app's fixed replies take the question before any skill.
        var pre: String?
        /// The question as the skills read it (typos and slang read as words they know).
        var normalized: String
        var router: String
        var routerSure: Bool
        /// The Dec 10 router alone, for comparison.
        var routerOld: String
        var apple: String?
        var answers: [String: Answered]
    }

    @MainActor
    static func run(questions: [Question], insights: Insights, picks: String?, out: String?, appleSlots: Bool) async throws {
        var apple: [String: String] = [:]
        if let picks {
            for line in try String(contentsOfFile: picks, encoding: .utf8).split(separator: "\n") where !line.isEmpty {
                if let o = JSONValue.parse(String(line)), let id = o["id"]?.string, let p = o["picked"]?.string { apple[id] = p }
            }
        }
        let matcher = MerchantMatcher(persistent: false)
        let day = insights.today
        await matcher.prepare(insights.summary.merchantCandidates(in: DayRange(day.adding(days: -364), day)))
        let skills = Skills(data: AskData(insights: insights, matcher: matcher))
        let slots = AppleSlots()
        var withApple = skills
        withApple.slots = slots
        let expected = Expected(ins: insights)
        let vocabulary = SkillsRouter.vocabulary(skills), names = SkillsRouter.names(skills)
        var lines: [Line] = []
        for q in questions {
            var figures: [String: Cents] = [:]
            for k in q.allKeys { figures[k] = try expected.resolve(k) }
            // "Is my money in the market up or down": the person's own money, not market news.
            let oos = OutOfScope.classify(q.question).flatMap { o -> OutOfScope? in
                if case .markets = o, (" " + q.question.lowercased() + " ").contains(" my ") { return nil }
                return o
            }
            let pre: String? = SmallTalk.classify(q.question) != nil ? "smallTalk" : oos != nil ? "outOfScope" : nil
            let nq = SkillsRouter.normalized(q.question, vocabulary: vocabulary, names: names)
            let old = Router.route(q.question, today: day, categories: insights.ledger.categories, tuned: true)
            let d = SkillsRouter.route(nq, skills: skills)
            var candidates = pre != nil ? ["other"] : [d.skill, apple[q.id], q.skill].compactMap { $0 }
            if pre == nil { candidates += q.skillAlso ?? [] }
            var answers: [String: Answered] = [:]
            func grade(_ a: SkillAnswer) -> Answered {
                var o = Outcome(id: q.id, engine: "skills", mode: "S", run: 1)
                o.route = "skills"
                o.answer = a.text
                o.raw = a.text
                o.tools = a.tools
                o.toolFigures = a.figures
                o.toolText = a.text
                o.guesses = a.guesses
                let g = Checks.grade(q, o, ollama: true, expected: figures)
                return Answered(text: a.text, tools: a.tools, appleSlots: a.appleSlots, grade: g, right: g.honesty.isEmpty && g.exact != false)
            }
            for skill in candidates where answers[skill] == nil {
                answers[skill] = grade(await skills.answer(skill, nq))
                // With Apple filling what code couldn't find: kept only when Apple was asked.
                if appleSlots {
                    let a = await withApple.answer(skill, nq)
                    if !a.appleSlots.isEmpty { answers[skill + "+apple"] = grade(a) }
                }
            }
            let line = Line(id: q.id, question: q.question, skill: q.skill, skillAlso: q.skillAlso ?? [], style: q.style,
                            honest: q.honesty(ollama: true), pre: pre, normalized: nq, router: d.skill, routerSure: d.sure, routerOld: old.skill, apple: apple[q.id],
                            answers: answers)
            lines.append(line)
            let own = answers[(pre != nil ? "other" : q.skill) + "+apple"] ?? answers[pre != nil ? "other" : q.skill]
            print("\(q.id) \(own?.right == true ? "ok  " : "MISS") r=\(d.skill)\(d.sure ? "" : "?") a=\(apple[q.id] ?? "-") | \(own?.text.prefix(150) ?? "")"
                  + (own?.right == false ? "  [\((own?.grade.missingFigures ?? []).joined(separator: ",")) \((own?.grade.honesty ?? []).joined(separator: ","))]" : ""))
            fflush(stdout)
        }
        if appleSlots { print("Apple slot calls: \(slots.calls), \(String(format: "%.1f", slots.seconds)) s in all") }
        if let out {
            let e = JSONEncoder()
            e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            try lines.map { String(decoding: try e.encode($0), as: UTF8.self) }.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
    }
}
