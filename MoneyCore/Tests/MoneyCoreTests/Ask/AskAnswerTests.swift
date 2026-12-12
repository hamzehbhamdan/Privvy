import Foundation
import Testing
@testable import MoneyCore

/// What Ask shows when a model's answer has nothing from the tools behind it.
@Suite("Ask answer")
@MainActor
struct AskAnswerTests {
    /// The safety net under the out-of-scope replies: with no tool called, any number in an answer is a guess (a credit
    /// score of 750, an APR of 29.99%, a due date), so it isn't shown.
    @Test func aNumberWithNoToolCalledIsntShown() {
        let engine = AskEngine(apple: AskEngineTests.noModel)
        #expect(engine.checked("Your credit score is 750.", results: []) == nil)
        #expect(engine.checked("Your Granite Card's APR is 29.99%.", results: [], ownModel: true) == nil)
        #expect(engine.checked("Your estimated taxes are due on January 15.", results: []) == nil)
        #expect(engine.checked("I can't see that in your data.", results: []) == "I can't see that in your data.")
    }
}
