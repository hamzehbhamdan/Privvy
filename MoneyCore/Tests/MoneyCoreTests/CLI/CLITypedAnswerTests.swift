// What Siri says and `finances ask` prints for a typed question, and the response older `finances` tools read for it.
import Foundation
import Testing
@testable import MoneyCore

@Suite("CLI typed answer")
struct CLITypedAnswerTests {
    static let lastMonth = "How much did I spend last month?"
    /// spendTotal last month on the synthetic bank: the measured answer (`round3.json`, `tap.json`).
    static let spent = "You spent $4,095.37 in November, across 64 purchases. Most went to Household ($2,039.74), "
        + "Groceries ($919.68), Drinks & dining ($613.86)."

    /// A typed question asked as the app asks it, with Apple's part faked.
    static func ask(_ q: String, _ model: FakeModel) async throws -> (Questions, TypedOutcome) {
        let qs = try await QuestionReadingTests.questions()
        return (qs, await TypedAsk(questions: qs, model: model).ask(q, normalized: q))
    }

    /// spendTotal last month, let through by the check: the question it answered, as the app shows it, then the answer.
    @Test func answeredSaysWhichQuestionItAnswered() async throws {
        let (qs, outcome) = try await Self.ask(Self.lastMonth, FakeModel(kind: "spendTotal"))
        guard case .answered(_, _, let answer) = outcome else { Issue.record("\(outcome)"); return }
        #expect(answer.text == Self.spent)
        #expect(outcome.printed(qs) == "Answering: How much did I spend in November?\n" + Self.spent)
        #expect(outcome.spoken(qs) == "Answering: How much did I spend in November? " + Self.spent)
    }

    /// The check said no: no figure, only the sentence it would have answered.
    @Test func didYouMeanOffersTheClosestQuestion() async throws {
        let (qs, outcome) = try await Self.ask(Self.lastMonth, FakeModel(kind: "spendTotal", verdict: "no"))
        guard case .didYouMean = outcome else { Issue.record("\(outcome)"); return }
        let words = "I can't answer that yet. The closest question is: How much did I spend in November?"
        #expect(outcome.printed(qs) == words)
        #expect(outcome.spoken(qs) == words)
        #expect(!outcome.printed(qs).contains("$"))
    }

    /// A sentence with no question mark ends with a full stop before the answer.
    @Test func aSentenceThatIsNoQuestionEndsWithAFullStop() async throws {
        let (qs, outcome) = try await Self.ask("show all my account balances", FakeModel(kind: "allBalances"))
        guard case .answered = outcome else { Issue.record("\(outcome)"); return }
        #expect(outcome.printed(qs).hasPrefix("Answering: Show all my account balances.\nYour accounts: "))
        #expect(outcome.spoken(qs).hasPrefix("Answering: Show all my account balances. Your accounts: "))
    }

    /// Replies and can't-answers are their own text; Siri says a list as one sentence, as it did.
    @Test func repliesAndCantAnswersAreTheirText() async throws {
        let qs = try await QuestionReadingTests.questions()
        let (_, cant) = try await Self.ask(Self.lastMonth, FakeModel(kind: "none"))
        guard case .cantAnswer(let text, _, _) = cant else { Issue.record("\(cant)"); return }
        #expect(cant.printed(qs) == text)
        #expect(cant.spoken(qs) == text)
        let thanks = TypedOutcome.reply(SmallTalk.thanks.reply)
        #expect(thanks.printed(qs) == SmallTalk.thanks.reply && thanks.spoken(qs) == SmallTalk.thanks.reply)
        let list = TypedOutcome.reply("2 payments are due:\n- Rent $1,850.00 on Dec 10\n- Netflix $15.49 on Dec 12\nThat's all.")
        #expect(list.spoken(qs) == "2 payments are due: Rent $1,850.00 on Dec 10; Netflix $15.49 on Dec 12. That's all.")
    }

    /// On the Mac it names Finances' own Settings, so it isn't taken for System Settings.
    @Test func typingOffSaysWhereToTurnItOn() async throws {
        #expect(TypedOutcome.typingOff(onMac: false)
            == .reply("Typed questions are off. Turn on Type a question in Finances' Settings."))
        #expect(TypedOutcome.typingOff(onMac: true)
            == .reply("Typed questions are off. Turn on Type a question in Finances' Settings › Intelligence."))
        // Said with no questions built: the reply's own words are what `printed` and `spoken` give.
        let qs = try await QuestionReadingTests.questions()
        for off in [TypedOutcome.typingOff(onMac: true), .typingOff(onMac: false), .needsAppleIntelligence(nil)] {
            let words = try #require(off.words)
            #expect(off.printed(qs) == words && off.spoken(qs) == words)
        }
    }

    /// Typing is on but Apple Intelligence can't read the question: no telling them to turn on what's on.
    @Test func typingOnWithoutAppleIntelligenceSaysWhy() {
        let off = "Apple Intelligence is turned off. You can enable it in Settings to use the on-device assistant."
        #expect(TypedOutcome.needsAppleIntelligence(off) == .reply("Typed questions need Apple Intelligence. " + off))
        #expect(TypedOutcome.needsAppleIntelligence(nil) == .reply("Typed questions need Apple Intelligence."))
    }

    // MARK: What `finances ask` gets

    static func answer(_ text: String, by: String, demo: Bool = false) -> CLIAnswer {
        CLIAnswer(demo: demo, question: lastMonth, answer: text, answeredBy: by, sources: [], followUps: [],
                  exports: [], files: [], note: nil)
    }

    /// Every outcome in the shape every `finances` tool reads: the printed words and nothing else. Code's answer is
    /// "computed" (Apple Intelligence only picked the question); a closest question or a reply answers nothing, so it's
    /// "help". A can't-answer is a failure with its whole text, as "couldn't answer" was.
    @Test func eachOutcomeMapsToTheOldAnswerShape() async throws {
        let (qs, answered) = try await Self.ask(Self.lastMonth, FakeModel(kind: "spendTotal"))
        let ok = CLIResponse.typed(answered, question: Self.lastMonth, in: qs, demo: false)
        #expect(ok == CLIResponse(v: CLICodec.version, op: .ask,
                                  data: .answer(Self.answer("Answering: How much did I spend in November?\n" + Self.spent,
                                                            by: "computed")),
                                  error: nil))

        let (_, didYouMean) = try await Self.ask(Self.lastMonth, FakeModel(kind: "spendTotal", verdict: "no"))
        #expect(CLIResponse.typed(didYouMean, question: Self.lastMonth, in: qs, demo: true)
            == CLIResponse(v: CLICodec.version, op: .ask,
                           data: .answer(Self.answer("I can't answer that yet. The closest question is: How much did I spend in November?",
                                                     by: "help", demo: true)),
                           error: nil))

        let thanks = TypedOutcome.reply(SmallTalk.thanks.reply)
        #expect(CLIResponse.typed(thanks, question: Self.lastMonth, in: qs, demo: false)
            == CLIResponse(v: CLICodec.version, op: .ask, data: .answer(Self.answer(SmallTalk.thanks.reply, by: "help")),
                           error: nil))

        let (_, cant) = try await Self.ask(Self.lastMonth, FakeModel(kind: "none"))
        #expect(CLIResponse.typed(cant, question: Self.lastMonth, in: qs, demo: false)
            == CLIResponse(v: CLICodec.version, op: .ask, data: nil, error: CLIError(kind: .other, message: qs.decline(nil))))
        #expect(qs.decline(nil).hasPrefix("I can't answer that yet. You can ask things like “"))

        // Not asked (typing off, or Apple Intelligence unavailable): the reply as help, built with no questions, the
        // same as `typed` gives the reply.
        let offWords = "Typed questions are off. Turn on Type a question in Finances' Settings › Intelligence."
        let notAsked = CLIResponse.notAsked(offWords, question: Self.lastMonth, demo: false)
        #expect(notAsked == CLIResponse(v: CLICodec.version, op: .ask, data: .answer(Self.answer(offWords, by: "help")),
                                        error: nil))
        #expect(notAsked == CLIResponse.typed(.typingOff(onMac: true), question: Self.lastMonth, in: qs, demo: false))
        let noAI = "Typed questions need Apple Intelligence. The on-device model isn't available right now."
        #expect(CLIResponse.notAsked(noAI, question: Self.lastMonth, demo: true)
            == CLIResponse(v: CLICodec.version, op: .ask, data: .answer(Self.answer(noAI, by: "help", demo: true)), error: nil))
    }

    /// What every `finances` tool prints under each: computed for code's answer, help text for the rest.
    @Test func answeredByLinesAreTrue() async throws {
        let (qs, answered) = try await Self.ask(Self.lastMonth, FakeModel(kind: "spendTotal"))
        let (_, didYouMean) = try await Self.ask(Self.lastMonth, FakeModel(kind: "spendTotal", verdict: "no"))
        func printed(_ r: CLIResponse) throws -> String {
            CLIFormat.render(try #require(r.data), as: .table, locale: CLIFormatTests.en)
        }
        let answer = try printed(.typed(answered, question: Self.lastMonth, in: qs, demo: false))
        #expect(answer.hasSuffix("\nAnswered by computing from your data.\n"))
        #expect(!answer.contains("Apple Intelligence"))
        for r in [CLIResponse.typed(didYouMean, question: Self.lastMonth, in: qs, demo: false),
                  .notAsked("Typed questions are off.", question: Self.lastMonth, demo: false)] {
            #expect(try printed(r).hasSuffix("\nThis is Finances' help text; the question wasn't answered.\n"))
        }
    }

    /// The typed answer on the wire, byte for byte.
    @Test func typedAnswerGolden() async throws {
        let (qs, outcome) = try await Self.ask(Self.lastMonth, FakeModel(kind: "spendTotal"))
        let payload = try #require(CLIResponse.typed(outcome, question: Self.lastMonth, in: qs, demo: false).data)
        #expect(CLIFormat.render(payload, as: .json, locale: CLIFormatTests.en) == (try CLIFormatTests.golden("typed-answer")))
    }
}
