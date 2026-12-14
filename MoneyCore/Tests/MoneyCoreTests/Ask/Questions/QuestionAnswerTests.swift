import Testing
import Foundation
@testable import MoneyCore

@Suite struct QuestionAnswerTests {
    @Test func everyTypedGoldenAnswersAsMeasured() async throws {
        let qs = try await QuestionReadingTests.questions()
        var checked = 0
        for g in Golden.typed {
            guard let kind = QuestionKind.named(g.type), let want = g.answer else { continue }
            let r = await qs.read(g.normalized, for: kind, fill: QuestionReadingTests.fill(for: g))
            let a = await qs.answer(kind, r)
            #expect(a?.description == g.interpretation, "\(g.id) description")
            #expect(a?.text == want, "\(g.id) text")
            checked += 1
        }
        #expect(checked == 213, "checked \(checked)")
    }

    @Test func everyTapGoldenAnswersAsMeasured() async throws {
        let qs = try await QuestionReadingTests.questions()
        var checked = 0
        for g in Golden.tap {
            let kind = try #require(QuestionKind.named(g.type), "no kind \(g.type)")
            #expect(g.text != "(none)", "\(g.key) has no answer in the golden")
            let r = await qs.read(g.question, for: kind, fill: nil)
            let a = await qs.answer(kind, r)
            #expect(a?.text == g.text, "\(g.key) text")
            #expect(a?.description == g.interpretation, "\(g.key) description")
            checked += 1
        }
        #expect(checked == 214, "checked \(checked)")
    }
}
