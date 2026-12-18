import Testing
@testable import MoneyCore

struct SmallTalkTests {
    @Test func greetingsAreSmallTalk() {
        for text in ["hi", "Hi!", "hey there", "Hello :)", "good morning", "yo", "hiya 👋", "what's up", "Hey, hey"] {
            #expect(SmallTalk.classify(text) == .greeting, "\(text)")
        }
    }

    @Test func thanksAcknowledgementsAndGoodbyes() {
        #expect(SmallTalk.classify("thanks so much!") == .thanks)
        #expect(SmallTalk.classify("Thank you for the help") == .thanks)
        #expect(SmallTalk.classify("ok cool") == .acknowledgement)
        #expect(SmallTalk.classify("got it 👍") == .acknowledgement)
        #expect(SmallTalk.classify("no thanks") == .acknowledgement)
        #expect(SmallTalk.classify("bye") == .farewell)
        #expect(SmallTalk.classify("that's all") == .farewell)
    }

    @Test func helpAndHowAreYouWinOverGreeting() {
        #expect(SmallTalk.classify("hi, what can you do?") == .help)
        #expect(SmallTalk.classify("help") == .help)
        #expect(SmallTalk.classify("hey how are you doing") == .howAreYou)
        #expect(SmallTalk.classify("???") == .help)
    }

    @Test func questionsAboutMoneyAreNot() {
        for text in ["hi, how much did I spend this week?", "what is this charge", "help me budget",
                     "thanks, and last month?", "ok show my net worth", "good", "how are my investments doing",
                     "what's my net worth", "spending", ""] {
            if text == "good" { #expect(SmallTalk.classify(text) == .acknowledgement); continue }
            #expect(SmallTalk.classify(text) == nil, "\(text)")
        }
    }

    @Test func longMessagesAreNeverSmallTalk() {
        #expect(SmallTalk.classify("hi hi hi hi hi hi hi hi hi hi hi") == nil)
    }

    @Test func greetingAndHelpOfferSuggestions() {
        #expect(SmallTalk.greeting.offersSuggestions)
        #expect(SmallTalk.help.offersSuggestions)
        #expect(!SmallTalk.thanks.offersSuggestions)
    }

    /// The chat's voice has no exclamation marks.
    @Test func repliesHaveNoExclamationMarks() {
        for talk in SmallTalk.allCases { #expect(!talk.reply.contains("!"), "\(talk)") }
    }
}
