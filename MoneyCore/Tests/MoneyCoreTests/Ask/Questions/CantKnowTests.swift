import Testing
import Foundation
@testable import MoneyCore

/// Guard A: what the app's data can't know is declined, each with its own one-line reason. The phrasings are the
/// tests' own; near-misses (spending in a gifts category, a paycheck coming in, months inside the data) still answer.
@Suite struct CantKnowTests {
    static let bought = "I can't see what you bought; I only see what you spent and where."
    static let gifts = "I can't tell what your gifts were or who they were for; I can only show what you spent on them."
    static let payment = "I can't see whether a payment went through or was received; I can only see what left your accounts."
    static let odd = "I can't tell which charges are unusual, duplicated or fraudulent; I can only show what was charged."
    static let advice = "I can't give advice on that; I can only show the figures."
    static let list = "I can't list every transaction here; I can show totals, your biggest purchases or how many there were."

    static func reason(_ q: String, skill: String = "spending") async throws -> String? {
        try await AskHonestyTests.questions().k.unknowable(q, skill: skill)
    }

    @Test func whatWasBoughtIsDeclined() async throws {
        for q in ["What did I buy at the hardware store last week?", "which items did I purchase from the pharmacy",
                  "what did i pick up at the grocery store on friday", "tell me what I ordered online in november",
                  "what was in my last Amazon order", "what did I get at the mall"] {
            #expect(try await Self.reason(q) == Self.bought, "\(q)")
        }
        for q in ["how much did I spend at the hardware store", "what did I get paid in november",
                  "how many purchases did I make last week", "what did I get from my side job in october",
                  "what did I get in refunds last month", "what did I get in interest this year"] {
            #expect(try await Self.reason(q) == nil, "\(q)")
        }
    }

    @Test func giftsAsItemsOrPeopleAreDeclined() async throws {
        for q in ["What gifts did I buy this year?", "who did I buy gifts for in december", "which gifts did I get my mom",
                  "who were my christmas presents for", "what presents did I give last month"] {
            #expect(try await Self.reason(q) == Self.gifts, "\(q)")
        }
        for q in ["how much did I spend on gifts in december", "what's my gifts spending this year",
                  "did I spend more on gifts or dining in november"] {
            #expect(try await Self.reason(q) == nil, "\(q)")
        }
    }

    @Test func whetherAPaymentClearedIsDeclined() async throws {
        for q in ["Did my rent payment go through?", "has the transfer to savings cleared yet", "was my payment to the landlord received",
                  "did the check I wrote clear", "did my venmo payment go through yesterday", "has my card payment posted",
                  "tell me if my rent payment went through", "show me whether the transfer cleared",
                  "can you tell me if the check cleared", "tell me whether the wire has arrived"] {
            #expect(try await Self.reason(q, skill: "bills") == Self.payment, "\(q)")
        }
        for q in ["did my paycheck come in", "did my paycheck clear this week", "when is my rent payment due",
                  "how much was my last card payment", "how much was the last payment I received from my sister",
                  "what transfers were received in november", "how much was the last transfer that came in"] {
            #expect(try await Self.reason(q, skill: "irregularIncome") == nil, "\(q)")
        }
    }

    @Test func unusualOrDuplicateChargesAreDeclined() async throws {
        for q in ["Are there any suspicious charges on my card?", "did I get charged twice this month", "any duplicate transactions in november",
                  "show me fraudulent purchases", "were there unusual charges last week", "any charges I don't recognize",
                  "find unauthorized payments on my account"] {
            #expect(try await Self.reason(q) == Self.odd, "\(q)")
        }
        #expect(try await Self.reason("how many charges did I have this month") == nil)
    }

    @Test func adviceIsDeclined() async throws {
        for q in ["is it smart to buy a car right now", "would it be wise to cut my subscriptions",
                  "what do you recommend I do with my savings", "is it a good idea to move money to savings", "any advice on my budget"] {
            #expect(try await Self.reason(q, skill: "afford") == Self.advice, "\(q)")
        }
        for q in ["how much should I budget for groceries", "how much is in savings", "what is my balance, should I worry"] {
            #expect(try await Self.reason(q, skill: "afford") != Self.advice, "\(q)")
        }
    }

    @Test func shouldIStaysAJudgment() async throws {
        #expect(try await Self.reason("Should I pay off my card early?", skill: "afford") == "I can't judge that for you; I can only show the figures.")
    }

    @Test func aFullListOfTransactionsIsDeclined() async throws {
        for q in ["Show me all my transactions", "list every purchase I made last month", "list everything I bought in november",
                  "give me a full list of my transactions", "export all of my transactions", "can I see each transaction from last week"] {
            #expect(try await Self.reason(q) == Self.list, "\(q)")
        }
        for q in ["what were my biggest purchases last month", "how many transactions did I make in november",
                  "list my top 5 stores", "please list the total of all bills and card payments due this month",
                  "show me how much all my purchases came to", "show me all my recurring charges",
                  "list all the payments due this month", "show me every charge from the streaming service",
                  "list all my subscriptions", "show me every upcoming bill"] {
            #expect(try await Self.reason(q, skill: "bills") == nil, "\(q)")
        }
    }

    // MARK: Near misses found in the final review

    @Test func paycheckWordsAreMoneyInNotWhatWasBought() async throws {
        for q in ["what did I get on my last paycheck", "what did i get on payday", "what did I get from payroll in october",
                  "what did I get in direct deposits last month", "what did I get on my latest paystub"] {
            #expect(try await Self.reason(q) == nil, "\(q)")
        }
        #expect(try await Self.reason("what did I buy at the bakery last friday") == Self.bought)
    }

    @Test func paymentsReceivedInAPeriodAreNotAPaymentStatusQuestion() async throws {
        for q in ["were any payments received in november", "were there transfers received on the first", "were any payments received any time this year"] {
            #expect(try await Self.reason(q, skill: "irregularIncome") == nil, "\(q)")
        }
        #expect(try await Self.reason("was my payment to the landlord received", skill: "bills") == Self.payment)
    }

    @Test func isItBetterThanIsAComparisonNotAdvice() async throws {
        for q in ["is it better than last month", "is it better than october so far"] {
            #expect(try await Self.reason(q) == nil, "\(q)")
        }
        for q in ["is it better to rent or buy", "is it better if I pay it off early"] {
            #expect(try await Self.reason(q) == Self.advice, "\(q)")
        }
    }

    @Test func aChargeTwiceAMonthIsNotAnOddCharge() async throws {
        for q in ["which bill gets billed twice a month", "am I charged twice per week for the gym", "debited twice each month for what"] {
            #expect(try await Self.reason(q, skill: "bills") == nil, "\(q)")
        }
        #expect(try await Self.reason("I was billed twice for the same thing", skill: "bills") == Self.odd)
    }

    // MARK: Comparisons reaching before the data

    @Test func aMonthMostlyBeforeTheDataIsDeclinedInAComparison() async throws {
        // Data starts after Oct 28 (the first transaction is on Oct 30): October has at most 4 of its 31 days.
        let late = try await AskWorld.mixed(start: DayKey(2026, 10, 28), investmentsFrom: nil)
        let out = try await AskHonestyTests.typed("did I spend more in November than October", kind: "monthCompare", over: late)
        let lead = try #require(AskHonestyTests.declined(out), "\(out)")
        #expect(lead.hasPrefix("Your data starts Oct ") && lead.hasSuffix(", 2026, so I only have part of October, too little to compare."), "\(lead)")
        // Data starts Oct 10: October has 22 of 31 days, more than half.
        let half = try await AskWorld.mixed(start: DayKey(2026, 10, 10), investmentsFrom: nil)
        let ok = try await AskHonestyTests.typed("did I spend more in November than October", kind: "monthCompare", over: half)
        guard case .answered = ok else { Issue.record("\(ok)"); return }
    }
}
