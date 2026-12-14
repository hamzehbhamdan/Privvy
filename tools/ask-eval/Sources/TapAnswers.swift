import Foundation
@testable import MoneyCore

/// The tap-only Ask's answers: each question kind with its blanks already filled, answered by the same code as the
/// narrow Ask, with no Apple pick or check. Input: a JSON list of {key, type, question}. Output: {key, type,
/// interpretation, text}, or text "(none)" when the code has no answer for those blanks.
enum TapAnswers {
    struct In: Codable { var key: String; var type: String; var question: String }
    struct Out: Codable { var key: String; var type: String; var interpretation: String?; var text: String }

    @MainActor
    static func run(input: String, output: String, insights: Insights) async throws {
        let items = try JSONDecoder().decode([In].self, from: Data(contentsOf: URL(fileURLWithPath: input)))
        let matcher = MerchantMatcher(persistent: false)
        let day = insights.today
        await matcher.prepare(insights.summary.merchantCandidates(in: DayRange(day.adding(days: -364), day)))
        var skills = Skills(data: AskData(insights: insights, matcher: matcher))
        let apple = AppleSlots()
        skills.slots = apple
        let narrow = Narrow(skills: skills, apple: apple)
        let vocabulary = SkillsRouter.vocabulary(skills), names = SkillsRouter.names(skills)
        var outs: [Out] = []
        for item in items {
            guard let type = NarrowType.named(item.type) else { throw HarnessError("no type \(item.type)") }
            let nq = SkillsRouter.normalized(item.question, vocabulary: vocabulary, names: names)
            let d = await narrow.details(nq, for: type)
            if let (interpretation, answer) = await narrow.answer(type, d, nq) {
                outs.append(Out(key: item.key, type: item.type, interpretation: interpretation, text: answer.text))
            } else {
                outs.append(Out(key: item.key, type: item.type, interpretation: nil, text: "(none)"))
            }
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(outs).write(to: URL(fileURLWithPath: output))
        print("tap-answers: \(outs.count) answers, \(outs.filter { $0.text == "(none)" }.count) with none")
    }
}
