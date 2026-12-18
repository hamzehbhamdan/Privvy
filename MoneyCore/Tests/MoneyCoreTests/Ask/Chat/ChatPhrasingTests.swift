import Testing
import Foundation
@testable import MoneyCore

private struct FixedPhrasing: ChatPhrasing {
    let text: String?
    func line(turn: String, message: String, words: String) async -> String? { text }
}

/// Ignores cancellation: resumes from a dispatch timer 3 seconds later.
private struct SlowPhrasing: ChatPhrasing {
    func line(turn: String, message: String, words: String) async -> String? {
        await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { c.resume(returning: "Sure thing.") }
        }
    }
}

@Suite struct ChatPhrasingTests {
    let message = "You spent $12.50 at Joe's Coffee this month."
    let words = "how much did I spend at Joe's Coffee"

    @Test func keepsAShortPlainLine() {
        #expect(ChatLine.keep("Sure, here is what I found.", message: message, words: words))
        #expect(ChatLine.keep("Happy to check Joe's Coffee for you.", message: message, words: words))
    }

    @Test func dropsADigit() {
        #expect(!ChatLine.keep("You spent 12 dollars.", message: message, words: words))
        #expect(!ChatLine.keep("That is about $twelve.", message: message, words: words))
    }

    @Test func dropsANewName() {
        #expect(!ChatLine.keep("Looks like you like Greenleaf.", message: message, words: words))
        #expect(ChatLine.keep("Looks like you like Joe's Coffee.", message: message, words: words))
    }

    @Test func capitalizedWordRules() {
        #expect(!ChatLine.keep("Here you go. Happy to help.", message: message, words: words))
        #expect(ChatLine.keep("Okay, I'm on it and I'll check.", message: message, words: words))
        #expect(!ChatLine.keep("Okay, Monday looks quiet.", message: message, words: words))
        #expect(!ChatLine.keep("Okay, joe's coffee. Fine, COFFEE.", message: message, words: words))
    }

    @Test func joinedNameIsCaught() {
        #expect(!ChatLine.keep("Looks great—Greenleaf is busy.", message: message, words: words))
        #expect(!ChatLine.keep("Checking shops/Greenleaf now.", message: message, words: words))
        #expect(ChatLine.keep("Checking shops/Joe's today.", message: message, words: words))
    }

    @Test func laterSentenceNameIsCaught() {
        #expect(!ChatLine.keep("Sure. Greenleaf is great.", message: message, words: words))
        #expect(!ChatLine.keep("Ask Co. Greenleaf.", message: message, words: words))
    }

    @Test func knownNameAnywhereIsCaught() {
        let names: Set<String> = ["Greenleaf Market"]
        #expect(!ChatLine.keep("greenleaf market looks busy", message: message, words: words, names: names))
        #expect(!ChatLine.keep("Greenleaf Market is busy", message: message, words: words, names: names))
        #expect(ChatLine.keep("Greenleaf Market is busy", message: "You spent less at Greenleaf Market.", words: words, names: names))
        #expect(ChatLine.keep("Sure, let me look.", message: message, words: words, names: names))
    }

    @Test func numberAndMoneyWordsAreDropped() {
        #expect(!ChatLine.keep("That is about twelve dollars.", message: message, words: words))
        #expect(!ChatLine.keep("Only a few bucks.", message: message, words: words))
        #expect(!ChatLine.keep("About Half of it.", message: message, words: words))
    }

    @Test func theWordOneIsFine() {
        #expect(ChatLine.keep("Here is one of these.", message: message, words: words))
    }

    @Test func dropsOver25Words() {
        let ok = Array(repeating: "word", count: 25).joined(separator: " ")
        let long = Array(repeating: "word", count: 26).joined(separator: " ")
        #expect(ChatLine.keep(ok, message: message, words: words))
        #expect(!ChatLine.keep(long, message: message, words: words))
    }

    @Test func dropsNewlineExclamationAndEmpty() {
        #expect(!ChatLine.keep("Sure.\nHere.", message: message, words: words))
        #expect(!ChatLine.keep("Sure thing!", message: message, words: words))
        #expect(!ChatLine.keep("   ", message: message, words: words))
        #expect(!ChatLine.keep("", message: message, words: words))
    }

    @Test func friendlyTrimsQuotesAndKeeps() async {
        let p = FixedPhrasing(text: "  \"Sure, let me look.\"\n ")
        let r = await ChatLine.friendly(p, turn: "answer", message: message, words: words)
        #expect(r == "Sure, let me look.")
    }

    @Test func friendlyNilModelAndBadLine() async {
        #expect(await ChatLine.friendly(nil, turn: "answer", message: message, words: words) == nil)
        let bad = FixedPhrasing(text: "That was 5 dollars.")
        #expect(await ChatLine.friendly(bad, turn: "answer", message: message, words: words) == nil)
        let none = FixedPhrasing(text: nil)
        #expect(await ChatLine.friendly(none, turn: "answer", message: message, words: words) == nil)
    }

    @Test func timesOutAfterTheDeadline() async {
        let clock = ContinuousClock()
        let start = clock.now
        let r = await ChatLine.friendly(SlowPhrasing(), turn: "answer", message: message, words: words, within: 0.2)
        let took = clock.now - start
        #expect(r == nil)
        // Well under the fake's 3-second wait, with room for a busy machine.
        #expect(took < .seconds(2))
    }

    @Test func dropReasonAgreesWithKeep() {
        let cases: [(String, String?)] = [
            ("Sure, here is what I found.", nil),
            ("\"Sure, here is what I found.\"", nil),
            ("", "empty"),
            ("Sure.\nHere.", "newline"),
            ("Great!", "exclamation"),
            ("About $x.", "dollar"),
            ("You spent 12 here.", "digit"),
            (Array(repeating: "word", count: 26).joined(separator: " "), "tooLong"),
            ("Looks like you like Greenleaf.", "newNameOrFigureWord"),
            ("That is two things.", "newNameOrFigureWord")
        ]
        for (line, reason) in cases {
            #expect(ChatLine.dropReason(line, message: message, words: words) == reason)
            #expect(ChatLine.keep(line, message: message, words: words) == (reason == nil))
        }
        #expect(ChatLine.dropReason("Checking Joe's Coffee now.", message: message, words: words, names: ["Joe's Coffee"]) == nil)
        #expect(ChatLine.dropReason("Checking Greenleaf Market now.", message: "Hi", words: "hi", names: ["Greenleaf Market"]) == "newNameOrFigureWord")
    }

    @Test func defaults() {
        #expect(ChatLine.maxWords == 25)
        #expect(ChatLine.deadline == 2)
    }

    @Test func aDateNotInCodesMessageIsDropped() {
        // As the first word too, which the capital letter rule lets through.
        #expect(!ChatLine.keep("Monday looks quiet.", message: message, words: words))
        #expect(!ChatLine.keep("March was busy.", message: message, words: words))
        #expect(!ChatLine.keep("Okay, tuesday looks quiet.", message: message, words: words))
        #expect(ChatLine.keep("You may want a look.", message: message, words: words))
        let dated = "You spent $12.50 at Joe's Coffee in March."
        #expect(ChatLine.keep("Okay, March it is.", message: dated, words: words))
    }

    @Test func aPossessiveOfAKnownNameIsStillThatName() {
        #expect(!ChatLine.keep("Okay, greenleaf's total is ready.", message: message, words: words, names: ["Greenleaf"]))
        #expect(ChatLine.keep("Okay, joe's coffee is ready.", message: message, words: words, names: ["Joe's Coffee"]))
    }
}
