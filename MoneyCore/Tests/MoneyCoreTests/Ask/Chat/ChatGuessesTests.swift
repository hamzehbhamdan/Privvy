import Testing
import Foundation
@testable import MoneyCore

/// A classifier that returns one fixed ranked list.
struct FakeRanked: KindClassifier {
    var list: [KindGuess]
    func kinds(of question: String) async -> [KindGuess] { list }
}

/// `TypedAsk.guesses`: up to three kinds to offer when typed Ask isn't sure.
@Suite struct ChatGuessesTests {
    static func typed(_ list: [KindGuess]) async throws -> TypedAsk {
        TypedAsk(questions: try await QuestionReadingTests.questions(), model: FakeModel(kind: nil),
                 classifier: FakeRanked(list: list), mode: .classifier)
    }

    @Test func threeGuessesInOrder() async throws {
        let words = "greenleaf lately"
        let ask = try await Self.typed([KindGuess(id: "spendOn", confidence: 0.4), KindGuess(id: "spendTotal", confidence: 0.3),
                                        KindGuess(id: "topStores", confidence: 0.2)])
        let got = await ask.guesses(words, normalized: words, floor: 0.1)
        #expect(got.map(\.kind.id) == ["spendOn", "spendTotal", "topStores"])
        #expect(got.map(\.confidence) == [0.4, 0.3, 0.2])
    }

    @Test func noneIsSkipped() async throws {
        let words = "greenleaf lately"
        let ask = try await Self.typed([KindGuess(id: "none", confidence: 0.5), KindGuess(id: "spendOn", confidence: 0.3)])
        let got = await ask.guesses(words, normalized: words, floor: 0.1)
        #expect(got.first?.kind.id == "spendOn")
        #expect(!got.contains { $0.kind.id == "none" })
    }

    @Test func belowFloorGivesNothing() async throws {
        let words = "greenleaf lately"
        let ask = try await Self.typed([KindGuess(id: "spendOn", confidence: 0.05)])
        #expect(await ask.guesses(words, normalized: words, floor: 0.1).isEmpty)
    }

    @Test func unanswerableKindIsSkipped() async throws {
        // "afford" needs an amount; none is in these words.
        let words = "can i afford this"
        let ask = try await Self.typed([KindGuess(id: "afford", confidence: 0.5), KindGuess(id: "spendTotal", confidence: 0.3)])
        let got = await ask.guesses(words, normalized: words, floor: 0.1)
        #expect(!got.contains { $0.kind.id == "afford" })
        #expect(got.first?.kind.id == "spendTotal")
    }

    @Test func unknownKindsAndRepeatsAreSkippedAndLimitHolds() async throws {
        let words = "greenleaf lately"
        let ask = try await Self.typed([KindGuess(id: "noSuchKind", confidence: 0.5), KindGuess(id: "spendOn", confidence: 0.4),
                                        KindGuess(id: "spendOn", confidence: 0.3), KindGuess(id: "spendTotal", confidence: 0.2),
                                        KindGuess(id: "topStores", confidence: 0.1)])
        let got = await ask.guesses(words, normalized: words, floor: 0.1, limit: 2)
        #expect(got.map(\.kind.id) == ["spendOn", "spendTotal"])
    }

    @Test func sentenceIsTheRestatement() async throws {
        let words = "how much at greenleaf this month"
        let ask = try await Self.typed([KindGuess(id: "spendOn", confidence: 0.4)])
        let got = try #require(await ask.guesses(words, normalized: words, floor: 0.1).first)
        #expect(got.sentence == SentencePart.plain(ask.questions.sentence(got.kind, got.reading)))
        #expect(!got.sentence.isEmpty)
    }

    @Test func withoutAClassifierTheOfferedKindIsTriedAtConfidenceZero() async throws {
        let words = "how much at greenleaf this month"
        let ask = TypedAsk(questions: try await QuestionReadingTests.questions(), model: FakeModel(kind: nil), mode: .classifier)
        let offered = try #require(QuestionKind.named("spendOn"))
        let got = await ask.guesses(words, normalized: words, floor: 0.9, offered: offered)
        #expect(got.map(\.kind.id) == ["spendOn"])
        #expect(got.first?.confidence == 0)
        #expect(await ask.guesses(words, normalized: words, floor: 0.9).isEmpty)
    }
}
