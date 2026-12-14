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
        let qs = Questions(data: AskData(insights: insights, matcher: matcher))
        var outs: [Out] = []
        for item in items {
            guard let kind = QuestionKind.named(item.type) else { throw HarnessError("no type \(item.type)") }
            let nq = NarrowEval.normalized(item.question, qs)
            let reading = await qs.read(nq, for: kind, fill: nil)
            if let answer = await qs.answer(kind, reading) {
                outs.append(Out(key: item.key, type: item.type, interpretation: answer.description, text: answer.text))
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
