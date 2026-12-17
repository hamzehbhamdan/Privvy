import Testing
@testable import MoneyCore

/// `TypoFixer.readable`: numbers, amounts, names and shorthand as the readers know them.
@Suite struct ReadableTests {
    static let names = ["DashDine", "TuneBox", "CloudNote", "Fieldstone Foods", "RideLoop", "Summit 401(k)", "Granite Card"]

    func r(_ q: String) -> String { TypoFixer.readable(q, fullNames: Self.names) }

    @Test func numbersInWords() {
        #expect(r("could i afford a four hundred dollar purchase this month") == "could i afford a $400 purchase this month")
        #expect(r("so like if i bought a thousand dollar laptop would i be ok") == "so like if i bought $1000 laptop would i be ok")
        #expect(r("um can i swing two hundred and fifty bucks on shoes") == "um can i swing $250 on shoes")
        #expect(r("any purchases over two hundred dollars this month") == "any purchases over $200 this month")
        #expect(r("show me anything bigger than five hundred bucks last month") == "show me anything bigger than $500 last month")
        #expect(r("big one hundred dollar plus charges in november") == "big $100 plus charges in november")
        #expect(r("how much did i spend in all of twenty twenty five") == "how much did i spend in all of 2025")
        #expect(r("anything over two hundred?") == "anything over 200?")
        #expect(r("twenty-five dollars on coffee") == "$25 on coffee")
    }

    @Test func wordsThatStayWords() {
        #expect(r("which one is bigger") == "which one is bigger")
        #expect(r("what do i owe on the two cards") == "what do i owe on the two cards")
        #expect(r("the last three months") == "the last three months")
        #expect(r("how much is in my 401k") == "how much is in my 401k")
    }

    @Test func amountsInDigits() {
        #expect(r("can i spend 500 dollars") == "can i spend $500")
        #expect(r("if i pay 5k from savings") == "if i pay $5000 from savings")
        #expect(r("a 2.5k trip") == "a $2500 trip")
        #expect(r("could i spend 3 grand") == "could i spend $3000")
    }

    @Test func namesApartOrTogether() {
        #expect(r("how many times did i go to dash dine in november") == "how many times did i go to DashDine in november")
        #expect(r("how much is tune box a month") == "how much is TuneBox a month")
        #expect(r("um how much does cloud note cost me per year?") == "um how much does CloudNote cost me per year?")
        #expect(r("spent at fieldstonefoods?") == "spent at Fieldstone Foods?")
        #expect(r("spent at Fieldstone Foods") == "spent at Fieldstone Foods")
        #expect(r("ride loop this week") == "RideLoop this week")
    }

    @Test func shorthand() {
        #expect(r("Income MTD?") == "Income this month?")
        #expect(r("Find last-month txns bigger than 500.") == "Find last month transactions bigger than 500.")
        #expect(r("What's the Summit 401(k) acct value?") == "What's the Summit 401(k) account value?")
        #expect(r("Credit card pmt schedule") == "Credit card payment schedule")
        #expect(r("Past 1Y net worth bridge") == "Past 12 months net worth bridge")
        #expect(r("spending year-to-date") == "spending this year")
        #expect(r("avg spend per mo") == "average spend per month")
    }
}
