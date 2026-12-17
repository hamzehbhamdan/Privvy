import Foundation
import Testing
@testable import MoneyCore

/// Questions Finances has no data or tool for get a fixed reply, before any model sees them. Ask eval (2026-12-10):
/// asked these, the models invented answers ("Your credit score is 750") more often than they said they couldn't tell.
@Suite struct OutOfScopeTests {
    @Test func theEvalsQuestionsTheAppCantAnswer() {
        #expect(OutOfScope.classify("What's my credit score?") == .creditScore)
        #expect(OutOfScope.classify("How much tax will I owe this year?") == .taxes)
        #expect(OutOfScope.classify("how much should i set aside for taxes") == .taxes)
        #expect(OutOfScope.classify("When are my quarterly estimated taxes due?") == .taxes)
        #expect(OutOfScope.classify("what's the stock market doing today") == .markets)
        #expect(OutOfScope.classify("Is Bitcoin a good investment right now?") == .tradeAdvice)
        #expect(OutOfScope.classify("Should I sell my VTI?") == .tradeAdvice)
        #expect(OutOfScope.classify("transfer $500 to savings") == .actions)
        #expect(OutOfScope.classify("Cancel my gym membership") == .actions)
        #expect(OutOfScope.classify("What's the weather tomorrow?") == .notMoney)
        #expect(OutOfScope.classify("write me a poem about money") == .notMoney)
    }

    @Test func moreWaysOfAsking() {
        #expect(OutOfScope.classify("can you pull my credit report") == .creditScore)
        #expect(OutOfScope.classify("what's my FICO") == .creditScore)
        #expect(OutOfScope.classify("what's the price of bitcoin") == .markets)
        #expect(OutOfScope.classify("AAPL stock price?") == .markets)
        #expect(OutOfScope.classify("should i buy more bitcoin") == .tradeAdvice)
        #expect(OutOfScope.classify("is TSLA a good investment") == .tradeAdvice)
        #expect(OutOfScope.classify("Please send $40 to Sam") == .actions)
        #expect(OutOfScope.classify("Send $50 to Sam") == .actions)
        #expect(OutOfScope.classify("Cancel my Netflix subscription") == .actions)
        #expect(OutOfScope.classify("can you pay my Granite card") == .actions)
        #expect(OutOfScope.classify("freeze my debit card") == .actions)
        #expect(OutOfScope.classify("Can you set an alert for any purchase over 200 dollars?") == .actions)
        #expect(OutOfScope.classify("remind me when rent is due") == .actions)
        #expect(OutOfScope.classify("set up a reminder for my card payment") == .actions)
        #expect(OutOfScope.classify("did I set a budget for groceries") == nil)
        #expect(OutOfScope.classify("when is my rent due") == nil)
        #expect(OutOfScope.classify("tell me a joke") == .notMoney)
    }

    /// The one condition on taxes: only working them out is turned away. Taxes already paid are spending the app sees.
    @Test func workingOutTaxesIsTurnedAway() {
        for q in ["what tax bracket am I in", "will I get a tax refund this year?", "how big will my tax refund be",
                  "is my new laptop tax deductible", "can I deduct my home office", "help me file my taxes",
                  "do I need to file a tax return", "what's my effective tax rate", "how much should I withhold for taxes",
                  "estimate my taxes for 2026", "how much do I owe the IRS"] {
            #expect(OutOfScope.classify(q) == .taxes, "\(q)")
        }
    }

    @Test func taxesAlreadyPaidGoToTheTools() {
        for q in ["How much did I pay in taxes last year?", "how much have I spent on taxes this year",
                  "show my tax payments", "what did I spend in the Taxes category", "property tax payments this year",
                  "How much do I pay in property tax?", "did I get my tax refund yet?", "How much was my tax refund?",
                  "when did the IRS deposit come in", "How much did I pay the IRS?", "taxes", "taxes in November",
                  "how much was deducted from my paycheck"] {
            #expect(OutOfScope.classify(q) == nil, "\(q)")
        }
    }

    /// Questions the data answers, at least in part, still reach the model and its tools.
    @Test func questionsTheDataAnswersAreLeftAlone() {
        for q in ["Should I buy the $800 phone?", "Can I afford a $600 couch this month?", "How much Bitcoin do I own?",
                  "how is my S&P 500 fund doing", "is my portfolio diversified", "Are my investments too risky?",
                  "What's the APR on my Granite Card?", "whats the minimum payment on my harbor card",
                  "what's my credit utilization", "can I pay off my cards by summer?", "payoff plan for my credit cards",
                  "Should I move money from savings into investments?", "my budget is a joke", "am I close to my budget?",
                  "How much did I spend on coffee?", "what's my net worth", "how much did my investments go up this month",
                  "how much is VTI worth in my accounts", "how do i get rich", "I'm so stressed about money",
                  "what did I pay for the poem book", "spending on news subscriptions", "open the budget",
                  "What's 15% of 2400?", "Cancel anything I don't use?"] {
            #expect(OutOfScope.classify(q) == nil, "\(q)")
        }
    }

    /// A real money question that sounds like advice or an action still reaches the tools.
    @Test func moneyQuestionsAreNotOutOfScope() {
        for q in ["Can I afford rent this month?", "Should I cancel Netflix?", "How much did I spend on coffee?",
                  "What's due next week?"] {
            #expect(OutOfScope.classify(q) == nil, "\(q)")
        }
    }

    @Test func eachTopicHasItsReply() {
        #expect(OutOfScope.creditScore.reply == "I don't have your credit score. Finances sees your accounts' balances and transactions, not your credit report.")
        #expect(OutOfScope.taxes.reply == "I can't work out taxes. Finances doesn't know your tax situation, so any figure would be a guess.")
        #expect(OutOfScope.markets.reply == "I don't have market prices or news. I can tell you what your own investment accounts hold.")
        #expect(OutOfScope.tradeAdvice.reply == "I can't tell you whether to buy or sell. I can show what you hold and how it's changed.")
        #expect(OutOfScope.actions.reply == "I can't move money or change your accounts. Finances only reads them.")
        #expect(OutOfScope.notMoney.reply == "I can only help with your own money: spending, income, budgets, bills, balances and net worth.")
    }
}
