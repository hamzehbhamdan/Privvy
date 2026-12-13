import Foundation
import Testing
@testable import MoneyCore

/// Ask's tools over the CLI fixture: what each one tells a model (`detail`) and the answer it writes straight from the
/// numbers (`sentence`). Moving the tools, or changing how a model's call reaches them, can't change an answer unnoticed.
@Suite("Ask tools")
struct AskToolsTests {
    struct Call: Sendable {
        var name: String
        var args: [String: JSONValue]
        var detail: String
        var sentence: String

        init(_ name: String, _ args: [String: JSONValue], detail: String, sentence: String) {
            self.name = name; self.args = args; self.detail = detail; self.sentence = sentence
        }
    }

    static func data(matcher: (any MerchantMatching)? = nil) -> AskData {
        AskData(insights: CLIQueriesTests.insights(), matcher: matcher)
    }

    /// One call per tool, as a model would make it, for a question whose own words name nothing.
    static let calls: [Call] = [
        Call("spending", ["what": "", "period": "thisMonth", "per": "total"],
             detail: "Spending this month (2026-12-01 to 2026-12-06): $80.00 across 3 purchases. By category: Groceries $55.00; Drinks & dining $25.00. Answer: You spent $80.00 this month, across 3 purchases.",
             sentence: "You spent $80.00 this month, across 3 purchases."),
        Call("spending", ["what": "groceries", "period": "lastMonth", "per": "total"],
             detail: "Spending on groceries in November (2026-11-01 to 2026-11-30): $60.00 across 1 purchase. Answer: You spent $60.00 on groceries in November, in one purchase.",
             sentence: "You spent $60.00 on groceries in November, in one purchase."),
        Call("spending", ["what": "Blue Bottle", "period": "thisYear", "per": "total"],
             detail: "Spending on Blue Bottle this year (2026-01-01 to 2026-12-06): $55.00 across 2 purchases. Places: Blue Bottle $55.00. Answer: I can't be sure I found every Blue Bottle purchase. Here's what you spent this year at the place I matched to Blue Bottle:\n- Blue Bottle: $55.00\nReview the list to make it exact.",
             sentence: "I can't be sure I found every Blue Bottle purchase. Here's what you spent this year at the place I matched to Blue Bottle:\n- Blue Bottle: $55.00\nReview the list to make it exact."),
        Call("income", ["period": "lastMonth", "per": "total"],
             detail: "Income in November (2026-11-01 to 2026-11-30): $3,000.00 across 1 deposit; spending $100.00; left over +$2,900.00. By type: Salary $3,000.00. Answer: You took in $3,000.00 in November, in one deposit, and $2,900.00 was left after spending $100.00.",
             sentence: "You took in $3,000.00 in November, in one deposit, and $2,900.00 was left after spending $100.00."),
        Call("categoryBreakdown", ["period": "lastMonth"],
             detail: "Spending by category in November (2026-11-01 to 2026-11-30): Groceries $60.00 (60%); Drinks & dining $30.00 (30%); Household $10.00 (10%). Total $100.00. Answer: You spent $100.00 in November. The biggest category was Groceries at $60.00, 60% of it.",
             sentence: "Where your spending went in November, $100.00 in all:\n- Groceries $60.00 (60%)\n- Drinks & dining $30.00 (30%)\n- Household $10.00 (10%)"),
        Call("monthlyTotals", ["what": "", "months": 3],
             detail: "Spending by month, over the last 3 months (2026-10-01 to 2026-12-06): October 2026 $20.00; November 2026 $100.00; December 2026 (so far) $80.00. Average of the 2 complete months: $60.00. Highest: November 2026 $100.00. Lowest: October 2026 $20.00. Answer: Spending averaged $60.00 a month over the 2 complete months, highest in November 2026 ($100.00) and lowest in October 2026 ($20.00).",
             sentence: "Your spending by month, over the last 3 months:\n- October 2026: $20.00\n- November 2026: $100.00\n- December 2026 (so far): $80.00\nAverage of the 2 complete months: $60.00. Highest: November 2026 $100.00. Lowest: October 2026 $20.00."),
        Call("topMerchants", ["period": "thisYear", "limit": 3],
             detail: "Top merchants this year (2026-01-01 to 2026-12-06): Whole Foods $120.00 (3 purchases); Blue Bottle $55.00 (2 purchases); Trader Joe's $15.00 (1 purchase).",
             sentence: "Where your money went this year:\n- Whole Foods $120.00\n- Blue Bottle $55.00\n- Trader Joe's $15.00"),
        Call("merchantProfile", ["name": "Whole Foods"],
             detail: "Whole Foods (category Groceries), all time: $120.00 spent across 3 purchases; average purchase $40.00; first purchase October 2026; most recent purchase December 2026; this month so far $40.00 (1 purchase); last month $60.00 (1 purchase). Answer: You've spent $120.00 at Whole Foods in all, across 3 purchases, $40.00 on average; $40.00 this month so far and $60.00 last month.",
             sentence: "You've spent $120.00 at Whole Foods in all, across 3 purchases, $40.00 on average. This month so far it's $40.00, and last month $60.00. Your purchases there are first in October 2026, most recent in December 2026. It's filed under Groceries."),
        Call("findTransactions", ["words": "whole foods", "category": "", "period": "allTime", "amount": 29.99, "compare": "over"],
             detail: "2 transactions match whole foods over $30.00 in all your history (all dates), $100.00 in all. Answer: I found 2 transactions for whole foods over $30.00 in all your history, $100.00 in all.",
             sentence: "I found 2 transactions for whole foods over $30.00 in all your history, $100.00 in all. The most recent:\n- Dec 2 Whole Foods $40.00\n- Nov 10 Whole Foods $60.00"),
        Call("budgetStatus", ["month": "thisMonth"],
             detail: "Budget for December 2026. Plan $700.00, spent $80.00, projected $1,196.28, over pace, free to spend -$395.99.\nDrinks & dining: target $200.00, spent $25.00, projected $54.92, on track\nGroceries: target $500.00, spent $55.00, projected $125.37, on track",
             sentence: "For December 2026 you've spent $80.00 of your $700.00 plan, with $395.99 more than is free to spend, and are over pace. Over pace: Household, Entertainment."),
        Call("cashFlow", ["months": 3],
             detail: "Cash flow over the last 3 months (2026-10-01 to 2026-12-06): October 2026: in $3,000.00, spent $20.00, $2,980.00 left; November 2026: in $3,000.00, spent $100.00, $2,900.00 left; December 2026 (so far): in $3,000.00, spent $80.00, $2,920.00 left. Total in $9,000.00, spent $200.00, left over $8,800.00; per month on average left over $2,933.33. Answer: Over the last 3 months you took in $9,000.00 and spent $200.00, leaving $8,800.00. That's $2,933.33 a month left over on average.",
             sentence: "Money in and out over the last 3 months:\n- October 2026: in $3,000.00, spent $20.00, $2,980.00 left\n- November 2026: in $3,000.00, spent $100.00, $2,900.00 left\n- December 2026 (so far): in $3,000.00, spent $80.00, $2,920.00 left\nOver the last 3 months you took in $9,000.00 and spent $200.00, leaving $8,800.00. That's $2,933.33 a month left over on average."),
        Call("recurring", ["window": "next30Days"],
             detail: "Upcoming through 2027-01-04: Dec 9 Streamly $15.99 (bill); Dec 20 Landlord $1,000.00 (bill); Jan 1, 2027 Paycheck $3,000.00 (expected income). Payments total $1,015.99.",
             sentence: "In the next 30 days (through Jan 4, 2027), 2 payments are due, totaling $1,015.99:\n- Streamly $15.99 on Dec 9\n- Landlord $1,000.00 on Dec 20"),
        Call("subscriptions", [:],
             detail: "Recurring charges, per month: subscriptions $15.99 (1 subscription), other bills $1,000.00 (1 bill), together $1,015.99. Subscriptions: Streamly $15.99 monthly. Bills: Landlord $1,000.00 monthly. Answer: Your 1 subscription come to about $15.99 a month, and your 1 other bill about $1,000.00, $1,015.99 in all.",
             sentence: "Your subscriptions come to about $15.99 a month:\n- Streamly $15.99 monthly\nOther recurring bills come to about $1,000.00 a month:\n- Landlord $1,000.00 monthly\nIn all that's about $1,015.99 a month."),
        Call("accounts", [:],
             detail: "Assets $45,777.00: checking $5,777.00, savings $10,000.00, investments $30,000.00. Owed $200.00: credit cards $200.00. Net worth $45,577.00. Accounts: Checking (depository) $5,000.00; Savings (depository) $10,000.00; Rewards Card (credit) $200.00; Brokerage (investment) $30,000.00; Not Counted (depository) $111.00.",
             sentence: "Your net worth is $45,577.00: checking $5,777.00, savings $10,000.00 and investments $30,000.00, with $200.00 owed on credit cards."),
        Call("netWorth", ["range": "1Y"],
             detail: "Net worth over the past year (2025-12-06 to 2026-12-06): start $40,000.00, end $45,577.00, change +$5,577.00, lowest $40,000.00, highest $45,577.00.",
             sentence: "Over the past year your net worth went from $40,000.00 to $45,577.00, up $5,577.00. The low was $40,000.00 and the high $45,577.00."),
        Call("investments", [:],
             detail: "Investments: $30,000.00 across 1 account, 2 holdings. Since Nov 20 the value is up $500.00; that includes money you added or withdrew, not only market moves. Allocation of the holdings by type: Stocks 60%, ETFs 40%. Top holdings: Apple Inc. (AAPL) $4,005.00 (60%); Total Market Fund (VTI) $2,625.00 (40%). Answer: Your 1 account hold $30,000.00. It's up $500.00 since Nov 20, which includes any money you added or withdrew. Your biggest holding is Apple Inc. (AAPL) at $4,005.00.",
             sentence: "Your 1 account hold $30,000.00. It's up $500.00 since Nov 20, which includes any money you added or withdrew.\nBy type: Stocks 60%, ETFs 40%.\nBiggest holdings:\n- Apple Inc. (AAPL) $4,005.00\n- Total Market Fund (VTI) $2,625.00"),
        Call("showChart", ["subject": "spending", "by": "month", "period": "3 months", "category": "", "merchant": "", "title": ""],
             detail: "Chart shown to the user: Spending, Oct 1–Dec 6. Total $200.00. Largest: Nov $100.00. Smallest: Oct $20.00. The last bar (Dec) runs only to today. Reply with one short sentence giving the main takeaway (for example the largest or the trend). Don't say that a chart is shown and don't list its values.",
             sentence: "$200.00 in total. The largest was Nov at $100.00."),
        Call("exportData", ["what": "transactions", "format": "csv", "words": "", "category": "groceries", "account": "", "investment": "",
                         "from": "", "to": ""],
             detail: "Made a CSV file: 12 transactions. They come to $387.00 out and $9,000.00 in. The person saves or shares it from the answer. Answer: Here's a CSV file of 12 transactions from all your history. They come to $387.00 out and $9,000.00 in. Download it below.",
             sentence: "Here's a CSV file of 12 transactions from all your history. They come to $387.00 out and $9,000.00 in. Download it below."),
        Call("calculate", ["expression": "40 + 25"],
             detail: "40 + 25 = 65 (as money, $65.00)",
             sentence: "40 + 25 = 65 (as money, $65.00)"),
    ]

    static func run(_ call: Call, data: AskData = data(), known: [Cents] = [4_000, 2_500]) async -> AskResult {
        await AskTool.run(call.name, arguments: .object(call.args), data: data, context: AskContext(), known: known)
    }

    @Test func everyToolAnswersFromTheNumbers() async {
        for call in Self.calls {
            let r = await Self.run(call)
            #expect(r.tool == call.name)
            #expect(r.detail == call.detail, "\(call.name)")
            #expect(r.sentence == call.sentence, "\(call.name)")
        }
    }

    @Test func anUnknownToolIsRefused() async {
        let r = await Self.run(Call("nope", [:], detail: "", sentence: ""))
        #expect(r.detail == "Error: there's no tool called nope")
        #expect(r.source == nil)
    }

    // MARK: Numbers a model writes

    /// Values nothing can be counted with: too big for any whole number or whole cents, of either sign, or not a
    /// number at all (a model may write "nan" or "inf" as text, which reads as a number).
    static let uncountable: [JSONValue] = [.number(1e300), .number(-1e300), "nan", "inf", "-infinity"]

    /// Every number argument, with the tool it belongs to.
    static func numberArguments(dollars: Bool) -> [(tool: String, key: String)] {
        AskTool.all.flatMap { tool in
            tool.parameters.filter { p in
                if case .integer = p.kind { return !dollars }
                return dollars && p.kind == .number
            }.map { (tool.name, $0.name) }
        }
    }

    /// Dollars nothing can count (one cent past what whole cents hold, too) make a bad request, never a crash.
    @Test(arguments: uncountable + [.number(92_233_720_368_547_758.08)])
    func dollarsTooBigToCountAreRefused(_ dollars: JSONValue) async {
        #expect(Self.numberArguments(dollars: true).map(\.key) == ["amount"])
        for (tool, key) in Self.numberArguments(dollars: true) {
            let r = await AskTool.run(tool, arguments: [key: dollars], data: Self.data(), context: AskContext())
            #expect(r.detail == "Error: \(key) is out of range", "\(tool) \(dollars)")
            #expect(r.source == nil)
        }
    }

    /// A whole number nothing can count (one past the largest, too) makes a bad request, never a crash.
    @Test(arguments: uncountable + [.number(9_223_372_036_854_775_808.0)])
    func wholeNumbersTooBigToCountAreRefused(_ n: JSONValue) async {
        #expect(Self.numberArguments(dollars: false).count == 3)
        for (tool, key) in Self.numberArguments(dollars: false) {
            let r = await AskTool.run(tool, arguments: [key: n], data: Self.data(), context: AskContext())
            #expect(r.detail == "Error: \(key) is out of range", "\(tool) \(n)")
        }
    }

    /// Big numbers that can be counted work as before: dollars just inside what cents hold find nothing above them, and a
    /// whole number past the tool's range is brought into it.
    @Test func bigNumbersThatCanBeCountedStillWork() async {
        let find = await AskTool.run("findTransactions", arguments: ["words": "", "amount": 9e16, "compare": "over"], data: Self.data(),
                                     context: AskContext())
        #expect(!find.detail.hasPrefix("Error"))
        let many = await AskTool.run("monthlyTotals", arguments: ["months": 1e18], data: Self.data(), context: AskContext())
        let most = await AskTool.run("monthlyTotals", arguments: ["months": 24], data: Self.data(), context: AskContext())
        #expect(many.detail == most.detail)
    }

    /// Ask finds transactions with the list's search (`TransactionFilter`): rows in a hidden account or one left out of
    /// net worth aren't found, as they aren't in the list or the totals beside it.
    @Test func findTransactionsSearchesCountedAccountsOnly() async {
        let marts = await AskTool.run("findTransactions", arguments: ["words": "mart"], data: Self.data(), context: AskContext())
        #expect(marts.sentence == "I found no mart transactions in all your history.")
        let groceries = await AskTool.run("findTransactions", arguments: ["category": "groceries"], data: Self.data(),
                                          context: AskContext())
        let list = TransactionFilter(query: TransactionQuery(categoryIDs: [.groceries])).run(CLIQueriesTests.insights())
        #expect(list.count == 4 && list.spendingCents == 13_500)
        #expect(groceries.sentence.hasPrefix("I found 4 transactions for groceries in all your history, $135.00 in all."))
    }

    // MARK: One list of tools

    /// Every tool a model can call is answered by name, and pinned above.
    @Test func everyToolIsRunByName() async {
        #expect(Set(AskTool.all.map(\.name)) == Set(Self.calls.map(\.name)))
        for tool in AskTool.all {
            let r = await AskTool.run(tool.name, arguments: [:], data: Self.data(), context: AskContext())
            #expect(r.tool == tool.name)
            #expect(!r.detail.contains("there's no tool called"), "\(tool.name)")
        }
    }

    /// Each tool reads exactly the arguments it tells a model about, so a misspelled name can't go unnoticed.
    @Test func everyToolReadsTheArgumentsItDeclares() async {
        for tool in AskTool.all {
            let arguments = AskTool.Arguments(json: [:])
            _ = await tool.run(arguments, Self.data(), AskContext(), [])
            #expect(arguments.read.withLock { $0 } == Set(tool.parameters.map(\.name)), "\(tool.name)")
        }
    }

    /// The person's own model gets every tool; Apple Intelligence the ten that fit its window.
    @Test func everyToolIsInBothLists() {
        #expect(OllamaAsk.tools.map(\.name) == AskTool.all.map(\.name))
        #expect(OllamaAsk.toolNames.count == AskTool.all.count)
        #expect(AskTool.onDeviceTools.map(\.name) == [
            "spending", "income", "topMerchants", "findTransactions", "budgetStatus", "recurring", "accounts", "netWorth",
            "showChart", "exportData",
        ])
    }

    /// The Ollama schema names each argument, and requires all but the ones that may be left out.
    @Test func ollamaSchemasFollowTheParameters() throws {
        for tool in AskTool.all {
            let schema = tool.ollama.parameters
            guard case .object(let properties)? = schema["properties"] else { Issue.record("\(tool.name)"); continue }
            #expect(Set(properties.keys) == Set(tool.parameters.map(\.name)), "\(tool.name)")
            #expect(schema["required"] == .array(tool.parameters.filter { !$0.optional }.map(\.name).sorted().map { .string($0) }))
        }
        let find = try #require(AskTool.named["findTransactions"]).ollama.parameters
        #expect(find["required"] == ["category", "figure", "period", "words"])
        #expect(find["properties"]?["amount"] == ["type": "number", "description": "An amount in dollars; omit for none"])
        #expect(find["properties"]?["compare"]?["enum"] == ["over", "under", "about", "exactly"])
        #expect(find["properties"]?["minDollars"] == nil && find["properties"]?["maxDollars"] == nil)
        let netWorth = try #require(AskTool.named["netWorth"]).ollama.parameters
        #expect(netWorth["properties"]?["range"]
            == ["type": "string", "enum": ["1W", "1M", "3M", "6M", "1Y", "all"], "description": "Range: 1W, 1M, 3M, 6M, 1Y or all"])
    }

    /// Apple Intelligence is told every on-device tool: each one's arguments can be described to it, in order, with
    /// the ones that may be left out marked so, and each one's choices or range.
    @Test func everyOnDeviceToolCanBeDescribedToAppleIntelligence() throws {
        func schema(_ tool: AskTool) throws -> JSONValue? {
            JSONValue.parse(String(decoding: try JSONEncoder().encode(tool.generationSchema()), as: UTF8.self))
        }
        for tool in AskTool.onDeviceTools {
            let s = try #require(try schema(tool), "\(tool.name)")
            #expect(s["x-order"] == .array(tool.parameters.map { .string($0.name) }), "\(tool.name)")
            #expect(s["required"] == .array(tool.parameters.filter { !$0.optional }.map { .string($0.name) }), "\(tool.name)")
        }
        #expect(try schema(#require(AskTool.named["topMerchants"]))?["properties"]?["limit"]
            == ["type": "integer", "minimum": 1, "maximum": 10, "description": "How many merchants, 1 to 10"])
        #expect(try schema(#require(AskTool.named["netWorth"]))?["properties"]?["range"]
            == ["type": "string", "enum": ["1W", "1M", "3M", "6M", "1Y", "all"], "description": "Range: 1W, 1M, 3M, 6M, 1Y or all"])
    }

    // MARK: Balances

    /// Balances are grouped as Home groups them (`NetWorthParts`): an account of another kind and a manual asset are
    /// other assets, and cards and loans are owed separately.
    @Test func balancesAreGroupedAsHomeGroupsThem() {
        var ledger = CLIQueriesTests.insights().ledger
        ledger.accounts += [Account(id: "loan", itemID: "i1", name: "Car Loan", kind: .loan, currentCents: 500_000),
                            Account(id: "hsa", itemID: "i1", name: "Health Savings", kind: .other, currentCents: 40_000)]
        ledger.manualAssets = [ManualAsset(name: "Cash at home", valueCents: 30_000, updatedAt: Date(timeIntervalSince1970: 0))]
        let insights = Insights(ledger: ledger, netWorthDays: [], today: DayKey(2026, 12, 6))
        let r = AskData(insights: insights).accounts()
        #expect(insights.netWorthCents == 4_127_700)
        #expect(r.sentence == "Your net worth is $41,277.00: checking $5,777.00, savings $10,000.00, investments $30,000.00 "
            + "and other assets $700.00, with $200.00 owed on credit cards and $5,000.00 on loans.")
        #expect(r.detail.hasPrefix("Assets $46,477.00: checking $5,777.00, savings $10,000.00, investments $30,000.00, "
            + "other assets $700.00. Owed $5,200.00: credit cards $200.00, loans $5,000.00. Net worth $41,277.00. Accounts: "))
        #expect(r.source?.value == "$41,277.00")
        for amount in AnswerCheck.amounts(in: r.sentence) {
            #expect(r.source?.figures.contains(amount) == true, "\(amount)")
        }
    }

    /// A deposit is listed as the transaction list shows it, with a plus, never in the bank's sign.
    @Test func aDepositIsListedAsMoneyIn() async {
        let r = await AskTool.run("findTransactions", arguments: ["words": "acme payroll"], data: Self.data(), context: AskContext())
        let sentence = r.sentence
        #expect(sentence.contains("- Dec 1 Acme Payroll +$3,000.00"), "\(sentence)")
        #expect(!sentence.contains("-$3,000.00"))
    }

    // MARK: Without a model

    static let keywordAnswers: [(question: String, tool: String, text: String)] = [
        ("What's my net worth?", "netWorth", "Over the past year your net worth went from $40,000.00 to $45,577.00, up $5,577.00. The low was $40,000.00 and the high $45,577.00."),
        ("What's due this week?", "recurring", "In the next 7 days (through Dec 12), 1 payment is due, totaling $15.99:\n- Streamly $15.99 on Dec 9"),
        ("Am I on track with my budget?", "budgetStatus", "For December 2026 you've spent $80.00 of your $700.00 plan, with $395.99 more than is free to spend, and are over pace. Over pace: Household, Entertainment."),
        ("Show transactions at whole foods", "findTransactions", "I found 3 transactions for whole foods in all your history, $120.00 in all. The most recent:\n- Dec 2 Whole Foods $40.00\n- Nov 10 Whole Foods $60.00\n- Oct 12 Whole Foods $20.00"),
        ("Where do I spend the most?", "topMerchants", "Where your money went this month:\n- Whole Foods $40.00\n- Blue Bottle $25.00\n- Trader Joe's $15.00"),
        ("What are my balances?", "accounts", "Your net worth is $45,577.00: checking $5,777.00, savings $10,000.00 and investments $30,000.00, with $200.00 owed on credit cards."),
        ("How much did I earn last month?", "income", "You took in $3,000.00 in November, in one deposit, and $2,900.00 was left after spending $100.00."),
        ("How much did I spend last month?", "spending", "You spent $100.00 in November, across 3 purchases."),
        ("Chart my spending by month", "showChart", "$200.00 in total. The largest was Nov at $100.00."),
    ]

    @Test func keywordAnswersPickTheTool() async {
        for (question, tool, text) in Self.keywordAnswers {
            let r = await AskFallback.answer(question, data: Self.data())
            #expect(r?.results.map(\.tool) == [tool], "\(question)")
            #expect(r?.text == text, "\(question)")
        }
        #expect(await AskFallback.answer("Tell me a joke", data: Self.data()) == nil)
        // A request for a file is never answered with words: the export reading makes the file.
        #expect(await AskFallback.answer("export my groceries as csv", data: Self.data()) == nil)
    }

    @Test func exportReadsTheQuestion() async {
        let r = await Self.data().export(what: "", format: "", words: "", category: "", account: "", investment: "", from: "",
                                         to: "", context: AskContext(question: "export my groceries as csv"))
        #expect(r.sentence == "Here's a CSV file of 6 transactions in Groceries from all your history. They come to $322.00. Download it below.")
        #expect(r.detail == "Made a CSV file: 6 transactions. They come to $322.00. The person saves or shares it from the answer. Answer: Here's a CSV file of 6 transactions in Groceries from all your history. They come to $322.00. Download it below.")
        #expect(r.export?.request.format == .csv)
        #expect(r.export?.request.categoryIDs == [.groceries])
    }

    // MARK: Which places count

    /// Stands in for the app's merchant matcher: the person reviewed "coffee" and it holds Blue Bottle.
    struct ReviewedCoffee: MerchantMatching {
        func merchants(for phrase: String, capitalized: Bool, among candidates: [MerchantCandidate],
                       history: [MerchantCandidate], engine: AIEngine) async -> PhraseMatch {
            PhraseMatch(counted: Set(candidates.filter { $0.name == "Blue Bottle" }.map(\.key)), reviewed: true)
        }
    }

    @Test func aReviewedListIsStatedPlainly() async {
        let r = await Self.data(matcher: ReviewedCoffee()).spending(what: "coffee", period: "thisYear")
        #expect(r.sentence == "You spent $55.00 on coffee this year, across 2 purchases. That's about $5.00 a month over 11 months.")
        #expect(r.guess == nil)
        #expect(r.verbatim)
        #expect(r.source?.note == "Your coffee list")
        #expect(r.source?.review?.reviewed == true)
    }

    // MARK: Choices, not typed dates

    /// A question that names its own dates wins over the period the model picked.
    @Test func questionDatesBeatPeriod() async {
        let october = DayRange(DayKey(2026, 10, 1), DayKey(2026, 10, 31))
        let r = await Self.data().spending(what: "", period: "lastMonth",
                                           context: AskContext(question: "How much did I spend in October?", range: october))
        #expect(r.sentence == "You spent $20.00 in October, in one purchase.")
        #expect(r.range == october)
    }

    // MARK: Amounts

    /// The question's own amount and direction win over what the model wrote.
    @Test func questionAmountBeatsModel() async {
        let r = await AskTool.run("findTransactions", arguments: ["words": "", "category": "", "period": "allTime", "amount": 50, "compare": "under"],
                                  data: Self.data(), context: AskContext(question: "purchases over $100 last month"))
        #expect(r.source?.detail.contains("over $100.01") == true, "\(r.source?.detail ?? "")")
        #expect(r.sentence.contains("over $100.01") && !r.sentence.contains("under"), "\(r.sentence)")
    }

    /// "About" is within 10%: $40.00 matches $36.00 and $44.00, not $35.99.
    @Test func aboutMeansTenPercent() async {
        let txns = [CLIQueriesTests.txn("a", DayKey(2026, 12, 2), 3_600, merchant: "Shop", category: .groceries),
                    CLIQueriesTests.txn("b", DayKey(2026, 12, 3), 4_400, merchant: "Shop", category: .groceries),
                    CLIQueriesTests.txn("c", DayKey(2026, 12, 4), 3_599, merchant: "Shop", category: .groceries),
                    CLIQueriesTests.txn("d", DayKey(2026, 12, 5), 4_401, merchant: "Shop", category: .groceries)]
        let data = AskData(insights: CLIQueriesTests.insights(transactions: txns))
        let r = await AskTool.run("findTransactions", arguments: ["words": "", "category": "", "period": "allTime", "amount": 40, "compare": "about"],
                                  data: data, context: AskContext())
        #expect(r.sentence.hasPrefix("I found 2 transactions"), "\(r.sentence)")
        #expect(r.source?.figures == [8_000])
        #expect(r.sentence.contains("within 10% of $40.00"), "\(r.sentence)")
    }

    /// An amount with no `compare` means exactly that amount.
    @Test func noCompareMeansExactly() async {
        let r = await AskTool.run("findTransactions", arguments: ["words": "", "category": "", "period": "allTime", "amount": 40],
                                  data: Self.data(), context: AskContext())
        #expect(r.sentence.hasPrefix("I found 1 transaction"), "\(r.sentence)")
        #expect(r.source?.figures == [4_000])
        for compare in ["over", "under"] {
            let o = await AskTool.run("findTransactions", arguments: ["words": "", "category": "", "period": "allTime", "amount": 40, "compare": .string(compare)],
                                      data: Self.data(), context: AskContext())
            #expect(o.source?.figures != [4_000], Comment(rawValue: compare))
        }
    }

    /// With no period named, the model is told to search all history, whatever the shared dates instruction says.
    @Test func findTransactionsPeriodDescriptionSaysAllTime() throws {
        let period = try #require(AskTool.named["findTransactions"]?.parameters.first { $0.name == "period" })
        #expect(period.description.contains("use allTime unless the person named a period"))
        #expect(!period.description.contains("use thisMonth"))
    }

    /// "About" and "over" at the top of what cents hold don't overflow: every comparison stays inside Int64.
    @Test func amountsAtTheTopOfCentsDoNotCrash() async {
        for compare in ["over", "under", "about", "exactly"] {
            let r = AskData.amountRange(Cents.max, compare)
            #expect([r.min, r.max].compactMap { $0 }.allSatisfy { $0 >= 0 }, Comment(rawValue: compare))
            let found = await AskTool.run("findTransactions", arguments: ["words": "", "amount": 9e16, "compare": .string(compare)],
                                          data: Self.data(), context: AskContext())
            #expect(!found.detail.hasPrefix("Error"), Comment(rawValue: compare))
        }
        #expect(AskData.amountRange(Cents.max, "over").min == Cents.max)
        #expect(AskData.amountRange(Cents.max, "about").max == Cents.max)
    }

    static let shopTxns = [CLIQueriesTests.txn("a", DayKey(2026, 12, 2), 3_600, merchant: "Shop", category: .groceries),
                           CLIQueriesTests.txn("b", DayKey(2026, 12, 3), 4_400, merchant: "Shop", category: .groceries),
                           CLIQueriesTests.txn("c", DayKey(2026, 12, 4), 3_599, merchant: "Shop", category: .groceries),
                           CLIQueriesTests.txn("e", DayKey(2026, 12, 4), 4_000, merchant: "Shop", category: .groceries),
                           CLIQueriesTests.txn("d", DayKey(2026, 12, 5), 4_401, merchant: "Shop", category: .groceries)]

    /// A bare "$40" in the question is the amount; the model's `about` or `exactly` says how to read it.
    @Test func bareQuestionAmountTakesTheModelsComparison() async {
        let data = AskData(insights: CLIQueriesTests.insights(transactions: Self.shopTxns))
        let about = await AskTool.run("findTransactions", arguments: ["words": "", "amount": 40, "compare": "about"],
                                      data: data, context: AskContext(question: "purchases around $40"))
        #expect(about.sentence.hasPrefix("I found 3 transactions"), "\(about.sentence)")
        #expect(about.sentence.contains("within 10% of $40.00"), "\(about.sentence)")
        let exactly = await AskTool.run("findTransactions", arguments: ["words": "", "amount": 40, "compare": "exactly"],
                                        data: data, context: AskContext(question: "purchases of exactly $40"))
        #expect(exactly.source?.figures == [4_000], "\(exactly.sentence)")
    }

    /// The "within 10%" note goes when the question set its own amounts.
    @Test func withinNoteIsDroppedWhenTheQuestionChangedTheAmounts() async {
        let r = await AskTool.run("findTransactions", arguments: ["words": "", "amount": 40, "compare": "about"],
                                  data: AskData(insights: CLIQueriesTests.insights(transactions: Self.shopTxns)),
                                  context: AskContext(question: "purchases over $30"))
        #expect(r.sentence.contains("over $30.01") && !r.sentence.contains("within"), "\(r.sentence)")
    }

    /// The question's leftover words are not a purchase: only the model's words are searched.
    @Test func questionLeftoverWordsAreNotSearched() async {
        let r = await AskTool.run("findTransactions", arguments: ["words": "", "amount": 20, "compare": "over"],
                                  data: Self.data(), context: AskContext(question: "show me whatever junk over $20"))
        #expect(r.sentence.hasPrefix("I found") && !r.sentence.contains("junk"), "\(r.sentence)")
    }

    /// The model's words stand even when the question never typed them.
    @Test func modelWordsStandWhenNotTyped() async {
        let data = Self.data(matcher: ReviewedCoffee())
        let latte = await AskTool.run("findTransactions", arguments: ["words": "coffee", "period": "allTime"],
                                      data: data, context: AskContext(question: "how much on lattes"))
        #expect(latte.source?.title == "Coffee" && latte.source?.figures == [5_500], "\(latte.sentence)")
        let follow = await AskTool.run("findTransactions", arguments: ["words": "coffee", "amount": 26, "compare": "over", "period": "allTime"],
                                       data: data, context: AskContext(question: "and over $26?"))
        #expect(follow.source?.title == "Coffee" && follow.source?.figures == [3_000], "\(follow.sentence)")
        #expect(follow.sentence.contains("over $26.01"), "\(follow.sentence)")
    }

    /// "Each month" averages the full months that have data: the fixture starts in September, so the six months asked
    /// about are the three since, and their $6,000.00 of income is $2,000.00 a month.
    @Test func incomePerMonthAveragesFullMonths() {
        let r = Self.data().income(period: "last6Months", per: "month")
        #expect(r.sentence.contains(MoneyFormat.string(600_000 / 3)), "\(r.sentence)")
        #expect(r.sentence.contains("3 months") && !r.sentence.contains("6 months"), "\(r.sentence)")
        #expect(r.range == DayRange(DayKey(2026, 9, 1), DayKey(2026, 11, 30)))
        for amount in AnswerCheck.amounts(in: r.sentence) {
            #expect(r.source?.figures.contains(amount) == true, "\(amount)")
        }
    }

    /// With no full month in the period, the last full month is used, and the answer says so.
    @Test func perMonthThisMonthFallsBack() async {
        let r = await Self.data().spending(what: "", period: "thisMonth", per: "month")
        #expect(r.sentence.hasPrefix("December isn't over, so this is November."), "\(r.sentence)")
        #expect(r.sentence.contains("$100.00") && r.sentence.contains("November 2026"), "\(r.sentence)")
        #expect(r.range == DayRange(DayKey(2026, 11, 1), DayKey(2026, 11, 30)))
        for amount in AnswerCheck.amounts(in: r.sentence) {
            #expect(r.source?.figures.contains(amount) == true, "\(amount)")
        }
    }

    @Test func recurringReadsDaysFromQuestion() {
        let r = Self.data().recurring(window: "next60Days", context: AskContext(question: "what's due in the next 14 days"))
        #expect(r.sentence.hasPrefix("In the next 14 days (through Dec 19)"), "\(r.sentence)")
    }

    @Test func recurringWindowDefaultsToThirtyDays() async {
        let none = await AskTool.run("recurring", arguments: [:], data: Self.data(), context: AskContext())
        let odd = await AskTool.run("recurring", arguments: ["window": "soon"], data: Self.data(), context: AskContext())
        let sixty = await AskTool.run("recurring", arguments: ["window": " Next60Days "], data: Self.data(), context: AskContext())
        #expect(none.sentence.hasPrefix("In the next 30 days"))
        #expect(odd.sentence == none.sentence)
        #expect(sixty.sentence.hasPrefix("In the next 60 days"))
    }

    @Test func budgetLastMonthChoice() {
        let r = Self.data().budgetStatus(month: "lastMonth")
        #expect(r.sentence.hasPrefix("For November 2026"), "\(r.sentence)")
        #expect(Self.data().budgetStatus(month: "2026-11").sentence == r.sentence)
        #expect(Self.data().budgetStatus(month: "").sentence.hasPrefix("For December 2026"))
    }

    /// A value off the list reads as left out: this month, never a refusal.
    @Test func valuesOffTheListMeanTheDefault() async {
        let standard = await AskTool.run("spending", arguments: ["what": "", "period": "thisMonth", "per": "total"],
                                         data: Self.data(), context: AskContext())
        for period in ["free to spend", "October 2026", " thisMonth ", "THISMONTH"] {
            let r = await AskTool.run("spending", arguments: ["what": "", "period": .string(period), "per": "whenever"],
                                      data: Self.data(), context: AskContext())
            #expect(r.sentence == standard.sentence, "\(period)")
        }
        let last = await AskTool.run("spending", arguments: ["what": "", "period": " Last Month "], data: Self.data(), context: AskContext())
        #expect(last.sentence == "You spent $100.00 in November, across 3 purchases.")
    }

    /// No tool takes typed dates but the file one; every choice's description names every value, but the period's (the list is the enum).
    @Test func toolsTakeChoicesNotDates() {
        for tool in AskTool.all where tool.name != "exportData" {
            #expect(!tool.parameters.contains { $0.name == "from" || $0.name == "to" }, "\(tool.name)")
        }
        for tool in AskTool.all {
            for p in tool.parameters {
                guard case .choice(let values) = p.kind else { continue }
                for v in values where p.name != "period" { #expect(p.description.contains(v), "\(tool.name).\(p.name) names \(v)") }
            }
        }
        for name in ["spending", "income", "categoryBreakdown", "topMerchants", "findTransactions"] {
            let p = AskTool.named[name]?.parameters.first { $0.name == "period" }
            #expect(p?.kind == .choice(AskChoices.periods.map(\.name)), "\(name)")
            #expect(p?.optional == false, "\(name)")
        }
        for name in ["spending", "income"] {
            #expect(AskTool.named[name]?.parameters.first { $0.name == "per" }?.kind == .choice(["total", "month"]))
        }
    }

    /// Every period name is answered by the tools that take one.
    @Test func everyPeriodRuns() async {
        for period in AskChoices.periods.map(\.name) {
            for tool in ["spending", "income", "categoryBreakdown", "topMerchants", "findTransactions"] {
                let r = await AskTool.run(tool, arguments: ["period": .string(period)], data: Self.data(), context: AskContext())
                #expect(!r.isError, "\(tool) \(period)")
            }
        }
    }

    // MARK: The headline figure

    @Test func budgetFreeLeadsSentence() {
        let d = Self.data()
        let r = d.budgetStatus(month: "thisMonth", figure: "free")
        #expect(r.headline?.value == .money(-39_599), "\(String(describing: r.headline))")
        #expect(r.sentence.hasPrefix("$395.99 more than is free to spend. "), "\(r.sentence)")
        #expect(r.detail.hasPrefix("Headline: $395.99 more than is free to spend.\n"), "\(r.detail)")
        #expect(r.source?.figures.contains(-39_599) == true)
        #expect(!r.sentence.hasPrefix("-"))
    }

    /// A figure off the list means no headline and today's sentence, never a refusal.
    @Test func unknownFigureMeansNoHeadline() async {
        let plain = Self.data().budgetStatus(month: "thisMonth")
        for figure in ["free to spend", ""] {
            let r = Self.data().budgetStatus(month: "thisMonth", figure: figure)
            #expect(r.headline == nil && r.sentence == plain.sentence && r.detail == plain.detail, "\(figure)")
        }
        let spend = await AskTool.run("spending", arguments: ["what": "", "period": "thisMonth", "per": "total", "figure": "how much"],
                                      data: Self.data(), context: AskContext())
        #expect(spend.headline == nil && spend.sentence == "You spent $80.00 this month, across 3 purchases.")
        let spaced = await AskTool.run("spending", arguments: ["what": "", "period": "thisMonth", "figure": " TOTAL "],
                                       data: Self.data(), context: AskContext())
        #expect(spaced.headline == .money(8_000, "spent"))
    }

    @Test func spendingCountIsACount() async {
        let r = await Self.data().spending(what: "", period: "thisMonth", figure: "count")
        #expect(r.headline == .count(3, "purchases"))
        #expect(r.sentence.hasPrefix("3 purchases."), "\(r.sentence)")
        #expect(r.detail.hasPrefix("Headline: purchases 3."), "\(r.detail)")
        let avg = await Self.data().spending(what: "", period: "thisMonth", figure: "average")
        #expect(avg.headline?.value == .money(8_000 / 3))
        #expect(avg.source?.figures.contains(8_000 / 3) == true)
    }

    @Test func zeroSpendingIsStillAHeadline() async {
        let r = await Self.data().spending(what: "", period: "thisYear", figure: "total")
        let none = await Self.data().spending(what: "groceries", period: "october", figure: "count")
        #expect(r.headline != nil)
        #expect(none.headline != nil)
    }

    @Test func perMonthHeadlineIsTheMonthlyAverage() async {
        let r = await Self.data().spending(what: "", period: "last6Months", per: "month", figure: "total")
        #expect(r.headline == .money(12_000 / 3, "a month spent"), "\(String(describing: r.headline)) \(r.sentence)")
        #expect(r.sentence.hasPrefix(MoneyFormat.string(12_000 / 3) + " a month spent."), "\(r.sentence)")
        let i = Self.data().income(period: "last6Months", per: "month", figure: "in")
        #expect(i.headline == .money(600_000 / 3, "came in a month"), "\(String(describing: i.headline))")
    }

    @Test func everyMultiFigureToolHasFigure() {
        let expected: [String: [String]] = [
            "budgetStatus": ["free", "spent", "plan", "overUnder", "overCategories"], "income": ["in", "left", "spent"],
            "spending": ["total", "count", "average"], "findTransactions": ["total", "count"],
            "accounts": ["netWorth", "cash", "owed", "invested", "account"], "netWorth": ["now", "change"],
            "recurring": ["total", "next"], "subscriptions": ["perMonth", "perYear", "billsPerMonth", "allPerMonth", "service"],
            "merchantProfile": ["total", "thisMonth", "lastMonth", "average"],
            "monthlyTotals": ["average", "latest", "highest", "lowest"],
            "cashFlow": ["leftAverage", "inAverage", "spentAverage"], "investments": ["total", "change"],
        ]
        for tool in AskTool.all {
            let p = tool.parameters.first { $0.name == "figure" }
            if let want = expected[tool.name] {
                #expect(p?.kind == .choice(want) && p?.optional == false, "\(tool.name)")
                #expect(p?.description.hasPrefix("The figure that answers: ") == true, "\(tool.name)")
            } else {
                #expect(p == nil, "\(tool.name)")
            }
        }
    }

    /// A percent isn't dollars, so `calculate` has no headline; its figure stays known for the answer to use.
    @Test func calculateHasNoHeadline() {
        let r = AskTool.calculate("2+2", known: [])
        #expect(r.headline == nil)
        #expect(r.detail == "2+2 = 4 (as money, $4.00)")
        #expect(!r.isError)
    }

    /// Every figure of every tool, against what the fixture holds. The numbers are the ones its own sentences state
    /// (see `calls`): plan $700.00, spent $80.00, projected $1,196.28; accounts and net worth as listed; Streamly
    /// $15.99 and Landlord $1,000.00; Whole Foods $120.00 over 3 purchases; months of $20.00, $100.00 and $80.00.
    @Test func everyFigureIsTheFixturesOwnNumber() async {
        typealias H = AskHeadline
        let table: [(tool: String, args: [String: JSONValue], figure: String, want: H)] = [
            ("budgetStatus", ["month": "thisMonth"], "free", .money(-39_599, "free to spend")),
            ("budgetStatus", ["month": "thisMonth"], "spent", .money(8_000, "spent so far")),
            ("budgetStatus", ["month": "thisMonth"], "plan", .money(70_000, "planned for the month")),
            ("budgetStatus", ["month": "thisMonth"], "overUnder", .money(119_628 - 70_000, "projected over plan")),
            ("income", ["period": "thisMonth"], "in", .money(300_000, "came in")),
            ("income", ["period": "thisMonth"], "left", .money(292_000, "left after spending")),
            ("income", ["period": "thisMonth"], "spent", .money(8_000, "spent")),
            ("spending", ["period": "thisMonth"], "total", .money(8_000, "spent")),
            ("spending", ["period": "thisMonth"], "count", .count(3, "purchases")),
            ("spending", ["period": "thisMonth"], "average", .money(2_666, "average purchase")),
            ("findTransactions", ["period": "allTime"], "total", .money(20_000, "total")),
            ("findTransactions", ["period": "allTime"], "count", .count(10, "transactions")),
            ("accounts", [:], "netWorth", .money(4_557_700, "net worth")),
            ("accounts", [:], "cash", .money(500_000 + 77_700 + 1_000_000, "in checking and savings")),
            ("accounts", [:], "owed", .money(20_000, "owed on cards and loans")),
            ("accounts", [:], "invested", .money(3_000_000, "invested")),
            ("netWorth", ["range": "1Y"], "now", .money(4_557_700, "net worth now")),
            ("netWorth", ["range": "1Y"], "change", .money(4_557_700 - 4_000_000, "change in net worth")),
            ("recurring", ["window": "next30Days"], "total", .money(1_599 + 100_000, "due")),
            ("recurring", ["window": "next30Days"], "next", .money(1_599, "due next, Streamly on Dec 9")),
            ("subscriptions", [:], "perMonth", .money(1_599, "a month in subscriptions")),
            ("subscriptions", [:], "perYear", .money(1_599 * 12, "a year in subscriptions")),
            ("subscriptions", [:], "billsPerMonth", .money(100_000, "a month in other bills")),
            ("subscriptions", [:], "allPerMonth", .money(101_599, "a month in subscriptions and bills")),
            ("merchantProfile", ["name": "Whole Foods"], "total", .money(12_000, "spent in all")),
            ("merchantProfile", ["name": "Whole Foods"], "thisMonth", .money(4_000, "spent this month so far")),
            ("merchantProfile", ["name": "Whole Foods"], "lastMonth", .money(6_000, "spent last month")),
            ("merchantProfile", ["name": "Whole Foods"], "average", .money(4_000, "average purchase")),
            ("monthlyTotals", ["months": 3], "average", .money((2_000 + 10_000) / 2, "a month on average")),
            ("monthlyTotals", ["months": 3], "latest", .money(8_000, "spent this month so far")),
            ("monthlyTotals", ["months": 3], "highest", .money(10_000, "in the highest month")),
            ("monthlyTotals", ["months": 3], "lowest", .money(2_000, "in the lowest month")),
            ("cashFlow", ["months": 3], "leftAverage", .money(880_000 / 3, "a month left over on average")),
            ("cashFlow", ["months": 3], "inAverage", .money(300_000, "a month came in on average")),
            ("cashFlow", ["months": 3], "spentAverage", .money(20_000 / 3, "a month spent on average")),
            ("investments", [:], "total", .money(3_000_000, "invested in all")),
            ("investments", [:], "change", .money(50_000, "change in the last 30 days")),
        ]
        for row in table {
            var args = row.args
            args["figure"] = .string(row.figure)
            let r = await AskTool.run(row.tool, arguments: .object(args), data: Self.data(), context: AskContext())
            let name = "\(row.tool) \(row.figure)"
            #expect(r.headline?.value == row.want.value && r.headline?.label == row.want.label, "\(name): \(String(describing: r.headline))")
            if case .money(let c) = row.want.value {
                #expect(r.source?.figures.contains(c) == true, Comment(rawValue: name))
                // A fall or a shortfall reads with a word instead of a minus sign (`negativeHeadlinesShowTheAmountWithAWord`).
                if c < 0 { continue }
            }
            #expect(r.sentence.hasPrefix(row.want.text + " " + row.want.label + "."), "\(name): \(r.sentence)")
            #expect(r.detail.hasPrefix("Headline: \(row.want.label) \(row.want.text).\n"), Comment(rawValue: name))
        }
    }

    /// A month in progress is over or under by what's projected, a finished one by what was spent; the headline
    /// never disagrees with the sentence's own verdict.
    @Test func overUnderFollowsTheMonthsVerdict() {
        let now = Self.data().budgetStatus(month: "thisMonth", figure: "overUnder")
        #expect(now.headline == .money(119_628 - 70_000, "projected over plan"))
        #expect(now.sentence.contains("over pace"))
        #expect(now.source?.figures.contains(49_628) == true)
        let last = Self.data().budgetStatus(month: "lastMonth", figure: "overUnder")
        let plan = Self.data().insights.budget(month: MonthKey(year: 2026, month: 11)).summary
        #expect(last.headline == .money(abs(plan.spentCents - plan.planTotalCents),
                                        plan.spentCents > plan.planTotalCents ? "over plan" : "under plan"))
        #expect(last.headline?.label == "under plan" && last.headline?.value == .money(10_000), "\(String(describing: last.headline))")
        #expect(last.sentence.contains("on track") && !last.sentence.contains("over pace"), "\(last.sentence)")
        #expect(last.source?.figures.contains(10_000) == true)
    }

    /// When investments are tracked only part of the range, the change is of cash and debts, and says so.
    @Test func cashOnlyChangeSaysCashAndDebts() {
        let base = CLIQueriesTests.insights()
        var days = base.netWorthDays
        days[0].investmentsSource = .none
        days[0].investmentsCents = nil
        let d = AskData(insights: Insights(ledger: base.ledger, netWorthDays: days, today: base.today))
        let r = d.netWorth(range: "1Y", figure: "change")
        // Cash at the end, less cash at the start: (4,557,700 - 3,000,000) - (4,000,000 - 2,500,000).
        #expect(r.headline == .money(57_700, "change in cash and debts"), "\(String(describing: r.headline))")
        #expect(r.sentence.contains("your cash and debts went up"), "\(r.sentence)")
    }

    // MARK: A guess keeps its caveat

    private static func guessed(_ r: AskResult, _ label: String) {
        #expect(r.guess != nil, "\(label)")
        #expect(r.verbatim, "\(label)")
    }

    /// A guess about which places count opens with how unsure it is, whichever figure the model chose: the figure
    /// is kept for the eval, never put in front of the caveat.
    @Test func aGuessedSentenceStartsWithItsCaveat() async {
        let r = await Self.data().spending(what: "Blue Bottle", period: "thisYear", figure: "total")
        Self.guessed(r, "spending")
        #expect(r.sentence.hasPrefix("I can't be sure I found every Blue Bottle purchase."), "\(r.sentence)")
        #expect(r.detail.hasPrefix("Spending on Blue Bottle"), "\(r.detail)")
        #expect(!r.detail.contains("Headline:"))
        #expect(r.headline == .money(5_500, "spent"), "\(String(describing: r.headline))")
        // The same guess without a figure reads exactly the same.
        let plain = await Self.data().spending(what: "Blue Bottle", period: "thisYear")
        #expect(r.sentence == plain.sentence && r.detail == plain.detail)

        let months = await Self.data().monthlyTotals(what: "Blue Bottle", months: 3, figure: "average")
        Self.guessed(months, "monthlyTotals")
        #expect(months.sentence.hasPrefix("I can't be sure I found every Blue Bottle purchase."), "\(months.sentence)")
        #expect(!months.detail.contains("Headline:"))
        #expect(months.headline != nil)
    }

    /// Nothing found for a guess is not "$0 spent": no figure is chosen, and the sentence says it may have missed some.
    @Test func aGuessThatFoundNothingHasNoHeadline() async {
        let r = await Self.data().spending(what: "tea", period: "thisYear", figure: "total")
        Self.guessed(r, "spending")
        #expect(r.sentence.hasPrefix("I didn't find any tea purchases"), "\(r.sentence)")
        #expect(r.headline == nil)
        let months = await Self.data().monthlyTotals(what: "tea", months: 3, figure: "average")
        Self.guessed(months, "monthlyTotals")
        #expect(months.sentence.hasPrefix("I didn't find any tea purchases"), "\(months.sentence)")
        #expect(months.headline == nil)
        let count = await Self.data().spending(what: "tea", period: "thisYear", figure: "count")
        #expect(count.headline == nil && count.sentence.hasPrefix("I didn't find"))
    }

    /// A guess averaged per month says the monthly figure inside its hedge, and that figure is one the source stands behind.
    @Test func aGuessedPerMonthAnswerStatesTheMonthlyFigure() async {
        // Blue Bottle was $30.00 in November and nothing in September or October. Data begins in September: 3 months.
        let r = await Self.data().spending(what: "Blue Bottle", period: "last3Months", per: "month", figure: "total")
        Self.guessed(r, "spending")
        #expect(r.sentence.hasPrefix("I can't be sure I found every Blue Bottle purchase."), "\(r.sentence)")
        #expect(r.sentence.contains("about $10.00 a month"), "\(r.sentence)")
        #expect(r.sentence.contains("3 months"), "\(r.sentence)")
        #expect(r.source?.figures.contains(1_000) == true)
        for amount in AnswerCheck.amounts(in: r.sentence) { #expect(r.source?.figures.contains(amount) == true, "\(amount)") }
        #expect(r.headline == .money(1_000, "a month spent"))
        #expect(r.sentence.hasSuffix(AskResult.reviewToMakeExact))
    }

    // MARK: Per month starts where the data does

    /// Data starting four months back gives an average over those four months, not over the twelve asked about.
    @Test func perMonthAveragesOnlyMonthsWithData() async {
        let early = CLIQueriesTests.txn("a1", DayKey(2026, 8, 10), 4_000, merchant: "Whole Foods", category: .groceries)
        let d = AskData(insights: CLIQueriesTests.insights(transactions: [early] + CLIQueriesTests.transactions))
        let r = await d.spending(what: "", period: "last12Months", per: "month", figure: "total")
        // August 40.00, September nothing counted, October 20.00, November 100.00.
        #expect(r.sentence.contains("$40.00 a month"), "\(r.sentence)")
        #expect(r.sentence.contains("4 months") && !r.sentence.contains("12 months"), "\(r.sentence)")
        #expect(r.sentence.contains("August to November 2026"), "\(r.sentence)")
        #expect(r.range == DayRange(DayKey(2026, 8, 1), DayKey(2026, 11, 30)))
        #expect(r.headline == .money(4_000, "a month spent"), "\(String(describing: r.headline))")
        let i = d.income(period: "last12Months", per: "month")
        #expect(i.sentence.contains("4 months") && !i.sentence.contains("12 months"), "\(i.sentence)")
        #expect(i.range == DayRange(DayKey(2026, 8, 1), DayKey(2026, 11, 30)))
    }

    /// The fixture's data starts in September: a year asked about is the three full months since.
    @Test func perMonthOverAYearStopsAtTheFirstMonthWithData() async {
        let r = await Self.data().spending(what: "", period: "last12Months", per: "month")
        #expect(r.sentence.contains("$40.00 a month") && r.sentence.contains("3 months"), "\(r.sentence)")
        #expect(r.sentence.contains("September to November 2026"), "\(r.sentence)")
    }

    // MARK: Negative headlines

    /// A shortfall or a fall reads with a word, never a minus sign; the stored value keeps its sign.
    @Test func negativeHeadlinesShowTheAmountWithAWord() async {
        let noIncome = CLIQueriesTests.transactions.filter { !$0.id.hasPrefix("inc-") }
        let d = AskData(insights: CLIQueriesTests.insights(transactions: noIncome))
        let left = d.income(period: "thisMonth", figure: "left")
        #expect(left.headline?.value == .money(-8_000), "\(String(describing: left.headline))")
        #expect(left.sentence.hasPrefix("$80.00 more went out than came in. "), "\(left.sentence)")
        #expect(left.detail.hasPrefix("Headline: $80.00 more went out than came in.\n"), "\(left.detail)")
        let flow = d.cashFlow(months: 3, figure: "leftAverage")
        #expect(flow.headline?.value == .money(-6_667), "\(String(describing: flow.headline))")
        #expect(flow.sentence.hasPrefix("$66.67 a month more went out than came in on average. "), "\(flow.sentence)")
        let hand = AskResult(tool: "t", source: AskSource(icon: "x", title: "T", detail: "d"), detail: "d", sentence: "s")
            .leading(with: .money(-4_000, "change in net worth", negative: "down in net worth"))
        #expect(hand.sentence == "$40.00 down in net worth. s", "\(hand.sentence)")
        #expect(hand.detail == "Headline: $40.00 down in net worth.\nd")
        #expect(hand.source?.figures == [-4_000])
        // Whatever the sign, the figure still counts as stated by its amount.
        #expect(AnswerCheck.mentions("Down $40.00.", hand.headline!))
        // No sentence of any tool starts with a minus sign.
        for tool in AskTool.all {
            guard tool.parameters.contains(where: { $0.name == "figure" }) else { continue }
            let r = await AskTool.run(tool.name, arguments: [:], data: d, context: AskContext())
            #expect(!r.sentence.hasPrefix("-"), "\(tool.name)")
        }
    }
}
