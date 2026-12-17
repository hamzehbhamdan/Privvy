import Testing
import Foundation
@testable import MoneyCore

/// `TypedAsk.attempt`: one kind tried on the words, with the checks `ask` makes once a kind is picked.
@Suite struct AttemptTests {
    static func typed() async throws -> TypedAsk {
        TypedAsk(questions: try await QuestionReadingTests.questions(), model: FakeModel(kind: nil), mode: .classifier)
    }

    @Test func attemptAnswersAKindItCan() async throws {
        let ask = try await Self.typed()
        let words = "how much at greenleaf this month"
        let kind = try #require(QuestionKind.named("spendOn"))
        let reading = await ask.questions.read(words, for: kind, fill: nil)
        let expected = try #require(await ask.questions.answer(kind, reading))
        guard case .answer(let r, let a) = await ask.attempt(kind, words, normalized: words, fill: false) else {
            Issue.record("not an answer")
            return
        }
        #expect(r == reading)
        #expect(a.text == expected.text)
    }

    @Test func attemptDeclinesWhatItCantKnow() async throws {
        let ask = try await Self.typed()
        // "Why" about spending is answered with where the money went; the same word about an invoice can't be.
        let words = "why did my invoice client not pay me"
        let kind = try #require(QuestionKind.named("spendOn"))
        guard case .declined(let lead) = await ask.attempt(kind, words, normalized: words, fill: false) else {
            Issue.record("not declined")
            return
        }
        #expect(!lead.isEmpty)
    }

    @Test func attemptOnMonthRankAsksBack() async throws {
        let ask = try await Self.typed()
        let words = "was december my most expensive month"
        let kind = try #require(QuestionKind.named("monthRank"))
        guard case .askBack(let back, _, _) = await ask.attempt(kind, words, normalized: words, fill: false) else {
            Issue.record("no ask-back")
            return
        }
        #expect(back.choices.count == 2)
    }

    @Test func attemptKeepsADetailItCantReadAsMissing() async throws {
        let ask = try await Self.typed()
        let words = "how much did i spend there"
        let kind = try #require(QuestionKind.named("spendOn"))
        guard case .missing = await ask.attempt(kind, words, normalized: words, fill: false) else {
            Issue.record("not missing")
            return
        }
    }

    @Test func rankedIsTheClassifiersListAndEmptyWithoutOne() async throws {
        struct Fixed: KindClassifier {
            func kinds(of question: String) async -> [KindGuess] { [KindGuess(id: "spendOn", confidence: 0.9)] }
        }
        let qs = try await QuestionReadingTests.questions()
        let with = TypedAsk(questions: qs, model: FakeModel(kind: nil), classifier: Fixed(), mode: .classifier)
        #expect(await with.ranked("anything") == [KindGuess(id: "spendOn", confidence: 0.9)])
        #expect(await TypedAsk(questions: qs, model: FakeModel(kind: nil)).ranked("anything").isEmpty)
    }
}
