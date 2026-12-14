import Foundation
import Testing
@testable import MoneyCore

/// A question that names one account, one service or one category gets that item's figure, never a total labelled as
/// the item. Over the synthetic bank, as of December 10, 2026.
@Suite("Ask item headlines")
struct AskItemHeadlineTests {
    static let today = DayKey(2026, 12, 10)
    static let noon = Date(timeIntervalSince1970: TimeInterval(today.daysSinceEpoch) * 86_400 + 12 * 3600)

    static func data() async throws -> AskData {
        let store = StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
        try await store.bootstrap()
        let engine = try PlaidClientFactory.make(mode: .demo, store: store, vault: InMemoryVault(),
                                                 now: { noon }, demoToday: today)
        try await PlaidClientFactory.linkDemoInstitutions(engine: engine)
        _ = await engine.syncAll(mode: .full)
        let (ledger, _) = try await Recompute.run(store: store, today: today, now: noon)
        return AskData(insights: Insights(ledger: ledger, netWorthDays: try await store.loadNetWorthDays(), today: today))
    }

    // MARK: Accounts

    @Test func checkingQuestionGetsCheckingNotCash() async throws {
        let d = try await Self.data()
        let r = d.accounts(figure: "cash", context: AskContext(question: "How much is in my checking account?"))
        #expect(r.headline == .money(14_148_96, "in Everyday Checking"), "\(String(describing: r.headline))")
        #expect(r.sentence.hasPrefix("$14,148.96 in Everyday Checking. "), "\(r.sentence)")
        #expect(r.detail.hasPrefix("Headline: in Everyday Checking $14,148.96.\n"), "\(r.detail)")
        #expect(r.source?.figures.contains(14_148_96) == true)
    }

    @Test func retirementAndSavingsQuestionsGetTheirAccount() async throws {
        let d = try await Self.data()
        let k = d.accounts(figure: "invested", context: AskContext(question: "How much is in my 401k?"))
        #expect(k.headline == .money(51_008_37, "in Summit 401(k)"), "\(String(describing: k.headline))")
        let s = d.accounts(figure: "cash", context: AskContext(question: "how much is in my rainy day savings"))
        #expect(s.headline == .money(29_583_34, "in Rainy Day Savings"), "\(String(describing: s.headline))")
    }

    @Test func accountArgumentBeatsTheQuestionAndFigureBeatsNothing() async throws {
        let d = try await Self.data()
        let r = d.accounts(account: "savings", figure: "cash", context: AskContext(question: "How much is in my checking account?"))
        #expect(r.headline == .money(29_583_34, "in Rainy Day Savings"))
        let figureOnly = d.accounts(account: "savings", figure: "account", context: AskContext())
        #expect(figureOnly.headline == .money(29_583_34, "in Rainy Day Savings"))
    }

    @Test func severalAccountsAreSummedAndNamed() async throws {
        let d = try await Self.data()
        let r = d.accounts(account: "checking and savings", figure: "cash")
        #expect(r.headline == .money(14_148_96 + 29_583_34, "in Everyday Checking and Rainy Day Savings"), "\(String(describing: r.headline))")
    }

    @Test func aCardReadsAsOwed() async throws {
        let d = try await Self.data()
        let r = d.accounts(account: "Granite Card", figure: "owed")
        guard case .money(let c)? = r.headline?.value else { Issue.record("no headline: \(r.sentence)"); return }
        #expect(r.headline?.label == "owed on Granite Card", "\(String(describing: r.headline))")
        #expect(c == d.insights.ledger.accounts.first { $0.name == "Granite Card" }.map { abs($0.currentCents ?? 0) })
    }

    @Test func questionsThatNameNoAccountKeepTheModelsFigure() async throws {
        let d = try await Self.data()
        let nw = d.insights.netWorthCents
        for q in ["What's my net worth?", "what are my balances?", "How much do I have in all my accounts?"] {
            let r = d.accounts(figure: "netWorth", context: AskContext(question: q))
            #expect(r.headline == .money(nw, "net worth", negative: "below zero in net worth"), "\(q): \(String(describing: r.headline))")
        }
        let r = d.accounts(figure: "cash", context: AskContext(question: "Do I have enough in checking to cover my bills this month?"))
        #expect(r.headline == .money(14_148_96, "in Everyday Checking"), "\(String(describing: r.headline))")
    }

    @Test func anAccountArgumentThatMatchesNothingMeansNoHeadline() async throws {
        let d = try await Self.data()
        let r = d.accounts(account: "yacht fund", figure: "netWorth", context: AskContext(question: "How much is in my yacht fund?"))
        #expect(r.headline == nil)
    }

    @Test func accountsInDifferentGroupsDoNotDecideTheHeadline() async throws {
        let d = try await Self.data()
        // From the question: the model's figure decides, as if nothing matched.
        let retire = d.accounts(figure: "invested", context: AskContext(question: "What's my total retirement savings?"))
        #expect(retire.headline == .money(66_486_51, "invested"), "\(String(describing: retire.headline))")
        let cash = d.accounts(figure: "cash", context: AskContext(question: "Can I pay off my credit card from checking?"))
        #expect(cash.headline == .money(14_148_96 + 29_583_34, "in checking and savings"), "\(String(describing: cash.headline))")
        // From the argument: no headline at all.
        let mixed = d.accounts(account: "checking and credit cards", figure: "cash")
        #expect(mixed.headline == nil, "\(String(describing: mixed.headline)) \(mixed.sentence)")
        let names = d.accounts(account: "Rainy Day Savings and Granite Card", figure: "cash")
        #expect(names.headline == nil, "\(String(describing: names.headline)) \(names.sentence)")
        // Bank accounts together still add up.
        let banks = d.accounts(account: "checking and savings", figure: "netWorth")
        #expect(banks.headline == .money(14_148_96 + 29_583_34, "in Everyday Checking and Rainy Day Savings"))
    }

    @Test func anOverdrawnAccountOrACardInCreditReadsInWords() async throws {
        let d = try await Self.data()
        var ledger = d.insights.ledger
        for i in ledger.accounts.indices {
            if ledger.accounts[i].name == "Everyday Checking" { ledger.accounts[i].currentCents = -12_345 }
            if ledger.accounts[i].name == "Granite Card" { ledger.accounts[i].currentCents = -2_500 }
        }
        let low = AskData(insights: Insights(ledger: ledger, netWorthDays: d.insights.netWorthDays, today: Self.today))
        let checking = low.accounts(account: "checking", figure: "cash")
        #expect(checking.headline?.isBelowZero == true, "\(String(describing: checking.headline))")
        #expect(checking.sentence.hasPrefix("$123.45 overdrawn in Everyday Checking. "), "\(checking.sentence)")
        #expect(checking.detail.hasPrefix("Headline: $123.45 overdrawn in Everyday Checking.\n"), "\(checking.detail)")
        let card = low.accounts(account: "Granite Card", figure: "owed")
        #expect(card.sentence.hasPrefix("$25.00 in credit on Granite Card. "), "\(card.sentence)")
        #expect(checking.headline?.text == "$123.45" && card.headline?.text == "$25.00")
    }

    // MARK: Subscriptions

    @Test func subscriptionFiguresAreSeparate() async throws {
        let d = try await Self.data()
        #expect(d.subscriptions(figure: "perMonth").headline == .money(90_47, "a month in subscriptions"))
        #expect(d.subscriptions(figure: "perYear").headline == .money(90_47 * 12, "a year in subscriptions"))
        #expect(d.subscriptions(figure: "billsPerMonth").headline == .money(2_039_43, "a month in other bills"))
        #expect(d.subscriptions(figure: "allPerMonth").headline == .money(2_129_90, "a month in subscriptions and bills"))
    }

    @Test func aNamedServiceGetsItsOwnCharge() async throws {
        let d = try await Self.data()
        let r = d.subscriptions(figure: "perMonth", context: AskContext(question: "how much is streamflix charging me"))
        #expect(r.headline == .money(15_49, "a month for Streamflix"), "\(String(describing: r.headline))")
        #expect(r.sentence.hasPrefix("$15.49 a month for Streamflix. "), "\(r.sentence)")
        let byName = d.subscriptions(name: "Streamflix", figure: "allPerMonth")
        #expect(byName.headline == .money(15_49, "a month for Streamflix"))
        let none = d.subscriptions(figure: "perMonth", context: AskContext(question: "how much are my subscriptions"))
        #expect(none.headline == .money(90_47, "a month in subscriptions"))
        let stream = d.subscriptions(figure: "service", context: AskContext())
        #expect(stream.headline == nil)
    }

    @Test func aNameThatMatchesNoServiceMeansNoHeadlineAndWordsFindTheMerchant() async throws {
        let d = try await Self.data()
        let none = d.subscriptions(name: "Zorblax", figure: "perMonth", context: AskContext(question: "how much is zorblax"))
        #expect(none.headline == nil, "\(String(describing: none.headline))")
        // All the argument's words in the merchant's name, whole words, any case.
        let merchant = try #require(d.insights.bills.first { $0.isActive && $0.direction == .outflow && $0.merchant.contains(" ") })
        let word = try #require(merchant.merchant.split(separator: " ").first).lowercased()
        let found = d.subscriptions(name: word, figure: "perMonth")
        #expect(found.headline?.label.contains(merchant.merchant) == true, "\(word): \(String(describing: found.headline))")
        // A part of a word is not a word.
        let part = d.subscriptions(name: "stream", figure: "perMonth")
        #expect(part.headline == nil, "\(String(describing: part.headline))")
    }

    @Test func severalNamedServicesAreSummed() async throws {
        let d = try await Self.data()
        let q = "If I cancel Streamflix and TuneBox how much would I save?"
        let r = d.subscriptions(figure: "perMonth", context: AskContext(question: q))
        #expect(r.headline == .money(26_48, "a month for Streamflix and TuneBox"), "\(String(describing: r.headline))")
        #expect(r.sentence.hasPrefix("$26.48 a month for Streamflix and TuneBox. "), "\(r.sentence)")
        #expect(r.source?.figures.contains(15_49) == true && r.source?.figures.contains(10_99) == true && r.source?.figures.contains(26_48) == true)
        let byName = d.subscriptions(name: "Streamflix and TuneBox", figure: "perYear")
        #expect(byName.headline == .money(26_48, "a month for Streamflix and TuneBox"))
    }

    // MARK: Budget

    @Test func overCategoriesLeadsWithTheWorstOne() async throws {
        let d = try await Self.data()
        let r = d.budgetStatus(figure: "overCategories")
        #expect(r.headline == .money(407_82, "spent on Shopping (plan $225.00)"), "\(String(describing: r.headline))")
        #expect(r.detail.hasPrefix("Headline: spent on Shopping (plan $225.00) $407.82.\n"), "\(r.detail)")
    }

    @Test func noCategoryOverPaceSaysSoWithoutAHeadline() async throws {
        let d = try await Self.data()
        let r = d.budgetStatus(month: "2025-01", figure: "overCategories")
        #expect(r.headline == nil, "\(String(describing: r.headline))")
        #expect(r.sentence.hasSuffix("No category is over pace."), "\(r.sentence)")
    }

    @Test func aBudgetQuestionNamingOneCategoryGetsNoTotal() async throws {
        let d = try await Self.data()
        let q = "how much over budget was I on groceries in November"
        let r = d.budgetStatus(figure: "overUnder", context: AskContext(question: q))
        #expect(r.headline == nil, "\(String(describing: r.headline))")
        let free = d.budgetStatus(figure: "free", context: AskContext(question: "how much do I have left in my budget this month"))
        #expect(free.headline != nil)
        // Two categories named, or the worst-category figure: as before.
        let two = d.budgetStatus(figure: "spent", context: AskContext(question: "what did I spend on groceries and shopping?"))
        #expect(two.headline == .money(two.source?.figures.first ?? 0, "spent so far"))
        let over = d.budgetStatus(figure: "overCategories", context: AskContext(question: "is shopping over budget?"))
        #expect(over.headline != nil)
    }

    // MARK: Tools

    @Test func newParametersAreOptionalText() throws {
        let accounts = try #require(AskTool.named["accounts"])
        let subs = try #require(AskTool.named["subscriptions"])
        #expect(accounts.parameters.first { $0.name == "account" }?.optional == true)
        #expect(subs.parameters.first { $0.name == "name" }?.optional == true)
        #expect(AskTool.accountsFigures.map(\.0).contains("account"))
        #expect(AskTool.subscriptionsFigures.map(\.0).contains("service"))
        #expect(AskTool.budgetFigures.map(\.0).contains("overCategories"))
        for tool in AskTool.all where tool.onDevice { _ = try tool.generationSchema() }
    }
}
