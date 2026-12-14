import Foundation
import Testing
@testable import MoneyCore

/// What Siri says for a spending result.
@Suite("Ask speech")
struct AskSpeechTests {
    static let blueBottleSentence = "I can't be sure I found every Blue Bottle purchase. Here's what you spent in the last 67 days "
        + "at the place I matched to Blue Bottle:\n- Blue Bottle: $55.00\nReview the list to make it exact."

    @Test func aListIsSaidAsOneSentence() {
        let said = TypedOutcome.speech("2 payments are due:\n- Rent $1,850.00 on Dec 10\n- Netflix $15.49 on Dec 12\nThat's all.")
        #expect(said == "2 payments are due: Rent $1,850.00 on Dec 10; Netflix $15.49 on Dec 12. That's all.")
    }

    /// Siri shows no list of places under a guess, so it says where the places are chosen instead of pointing at a list.
    @Test func aGuessPointsAtNoList() async {
        let data = AskToolsTests.data()
        let guess = await data.spending(what: "Blue Bottle", context: AskContext(range: DayRange(DayKey(2026, 10, 1), DayKey(2026, 12, 6))))
        #expect(guess.sentence == Self.blueBottleSentence)
        #expect(guess.spoken == "I can't be sure I found every Blue Bottle purchase. Here's what you spent in the "
            + "last 67 days at the place I matched to Blue Bottle: Blue Bottle: $55.00. You can choose the places that count in Finances.")
        // Every answer that guesses which places count says it the same way.
        let guesses = [guess, await data.spending(what: "tea", period: "lastMonth"),
                       await data.monthlyTotals(what: "Blue Bottle", months: 3), await data.monthlyTotals(what: "tea", months: 3)]
        for r in guesses {
            #expect(r.guess != nil)
            #expect(r.spoken.contains(AskResult.choosePlaces) && !AskResult.pointers.contains { r.spoken.contains($0) }, "\(r.spoken)")
        }
    }

    @Test func noWordsSaySo() {
        #expect(AskResult(tool: "spending", source: nil, detail: "", sentence: " ").spoken
            == "I couldn't answer that. Try asking in a different way.")
    }
}
