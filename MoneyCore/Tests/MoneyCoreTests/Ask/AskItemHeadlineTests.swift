import Foundation
import Testing
@testable import MoneyCore

/// A question that names one account, one service or one category gets that item's figure, never a total labelled as
/// the item. Over the synthetic bank, as of December 12, 2026.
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
