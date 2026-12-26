import Foundation
import Testing
@testable import MoneyCore

private func plaidTxn(_ id: String, account: String = "acc_checking", day: DayKey = TestWorld.today) -> PlaidTransaction {
    PlaidTransaction(transactionId: id, accountId: account, amount: 12, date: day.iso, authorizedDate: nil, name: "Coffee \(id)",
                     merchantName: "Cafe", pending: false, pendingTransactionId: nil, personalFinanceCategory: nil,
                     isoCurrencyCode: "USD")
}

private func plaidTrade(_ id: String, day: DayKey, account: String = "acc_401k") -> PlaidInvestmentTransaction {
    PlaidInvestmentTransaction(investmentTransactionId: id, accountId: account, securityId: nil, date: day.iso, name: "Buy",
                               quantity: 1, amount: 100, price: 100, fees: nil, type: "buy", subtype: "buy", isoCurrencyCode: "USD")
}

private func domainTrade(_ id: String, day: DayKey, account: String = "acc_401k") -> InvestmentTxn {
    InvestmentTxn(id: id, accountID: account, day: day, type: "buy", quantity: 1, price: 100, amountCents: 10_000)
}

private func investmentWindows(_ rig: TestWorld.Rig) async -> [String] {
    await rig.mock.calls(to: .investmentTransactions).compactMap { $0.detail }.filter { $0.hasSuffix("@0") }
}

@Suite("Sync: incremental windows, mid-day, rebuild")
struct IncrementalSyncTests {
    // MARK: Investment window

    @Test func secondInvestmentFetchStartsFourteenDaysBeforeTheLastFetchDay() async throws {
        let rig = TestWorld.rig()
        let item = try await TestWorld.link(rig, "ins_summit")
        _ = await rig.engine.syncAll(mode: .full)
        #expect(await rig.store.item(item.id)?.investmentsSyncedThrough == TestWorld.today)

        rig.clock.advance(5 * 86_400)
        await rig.mock.clearCalls()
        _ = await rig.engine.syncAll(mode: .full)
        let today = TestWorld.today.adding(days: 5)
        #expect(await investmentWindows(rig) == ["\(TestWorld.today.adding(days: -14).iso)...\(today.iso)@0"])
        #expect(await rig.store.item(item.id)?.investmentsSyncedThrough == today)
    }

    @Test func aSixtyDayGapIsCoveredByTheNextWindow() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_summit")
        _ = await rig.engine.syncAll(mode: .full)
        rig.clock.advance(60 * 86_400)
        await rig.mock.clearCalls()
        _ = await rig.engine.syncAll(mode: .full)
        let today = TestWorld.today.adding(days: 60)
        #expect(await investmentWindows(rig) == ["\(TestWorld.today.adding(days: -14).iso)...\(today.iso)@0"])   // starts before the gap
    }

    @Test func theWindowNeverReachesPastSevenHundredThirtyDays() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_summit")
        _ = await rig.engine.syncAll(mode: .full)
        rig.clock.advance(800 * 86_400)
        await rig.mock.clearCalls()
        _ = await rig.engine.syncAll(mode: .full)
        let today = TestWorld.today.adding(days: 800)
        #expect(await investmentWindows(rig) == ["\(today.adding(days: -730).iso)...\(today.iso)@0"])
    }

    // MARK: Fields the bank leaves out

    /// One row with nothing in it: it's kept and marked, the rows around it are kept, and the sync is a success.
    @Test func rowsWithMissingFieldsSyncWithTheRest() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_summit")
        var blank = plaidTrade("t_blank", day: TestWorld.today.adding(days: -40))
        (blank.quantity, blank.amount, blank.price, blank.type, blank.subtype) = (nil, nil, nil, nil, nil)
        blank.securityId = "sec_other"
        await rig.mock.appendInvestmentTransactions([blank, plaidTrade("t_after", day: TestWorld.today.adding(days: -39))])
        await rig.mock.appendHoldings([PlaidHolding(accountId: "acc_401k", securityId: "sec_other")])
        let report = await rig.engine.syncAll(mode: .full)
        #expect(report.outcomes.allSatisfy { $0.result == .success })
        #expect(await rig.store.investmentTxns["t_blank"]?.incomplete == true)
        #expect(await rig.store.investmentTxns["t_after"] != nil)
        #expect(await rig.store.investmentTxns.count == rig.mock.bank.investmentTransactions.filter { $0.accountId == "acc_401k" }.count + 2)
        let held = await rig.store.holdings
        #expect(held.first { $0.securityID == "sec_other" }?.incomplete == true)
        #expect(held.count > 1 && held.filter { $0.incomplete == true }.count == 1)
    }

    /// The bank lists a fund again for another contribution source: what's stored is all of it.
    @Test func aFundListedTwiceIsStoredWhole() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_summit")
        _ = await rig.engine.syncAll(mode: .full)
        let listed = try #require(await rig.mock.bank.holdings.first { $0.accountId == "acc_401k" })
        let before = try #require(await rig.store.holdings.first { $0.accountID == "acc_401k" && $0.securityID == listed.securityId })
        await rig.mock.appendHoldings([PlaidHolding(accountId: "acc_401k", securityId: listed.securityId, quantity: 3, institutionPrice: 7,
                                                    institutionValue: 21)])
        _ = await rig.engine.syncAll(mode: .full)
        let stored = await rig.store.holdings.filter { $0.accountID == "acc_401k" && $0.securityID == listed.securityId }
        #expect(stored.count == 1)
        #expect(stored.first?.quantity == before.quantity + 3 && stored.first?.valueCents == before.valueCents + 2_100)
    }

    /// What kind of holding it is, which says whether its price is per share, comes from the same answer.
    @Test func aHoldingsMissingValueIsWorkedOutWithItsKind() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_summit")
        let fund = try #require(await rig.mock.bank.securities.first { ["etf", "mutual fund"].contains($0.type ?? "") })
        let listed = await rig.mock.bank.holdings.filter { $0.accountId == "acc_401k" && $0.securityId == fund.securityId }
            .compactMap { PlaidMoney.cents($0.institutionValue) }.reduce(0, +)
        await rig.mock.appendHoldings([PlaidHolding(accountId: "acc_401k", securityId: fund.securityId, quantity: 3, institutionPrice: 7)])
        _ = await rig.engine.syncAll(mode: .full)
        #expect(await rig.store.holdings.contains {
            $0.accountID == "acc_401k" && $0.securityID == fund.securityId && $0.valueCents == listed + 2_100 && $0.incomplete == nil
        })
    }

    // MARK: Funds sold since

    private static let soldFund = PlaidSecurity(securityId: "sec_sold", name: "Sold Fund", tickerSymbol: "SLD", type: "etf")

    private func soldTrade(_ id: String, day: DayKey) -> PlaidInvestmentTransaction {
        var trade = plaidTrade(id, day: day)
        trade.securityId = Self.soldFund.securityId
        return trade
    }

    /// The holdings answer lists only funds still held; the trades answer names the ones sold since.
    @Test func tradesBringTheTickersOfFundsSoldSince() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_summit")
        await rig.mock.appendInvestmentTransactions([soldTrade("t_sold", day: TestWorld.today.adding(days: -200))], securities: [Self.soldFund])
        _ = await rig.engine.syncAll(mode: .full)
        #expect(await rig.store.securities["sec_sold"]?.ticker == "SLD")
        #expect(await rig.store.securities.count == rig.mock.bank.securities.count + 1)
    }

    /// Trades saved before the app kept those tickers: one fetch of the days before the short window brings them. It
    /// removes no stored trade the bank no longer returns.
    @Test func olderTradesAreReadAgainOnceForTheirTickers() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_summit")
        _ = await rig.engine.syncAll(mode: .full)
        let old = TestWorld.today.adding(days: -200)
        var stored = domainTrade("t_sold", day: old)
        stored.securityID = "sec_sold"
        await rig.store.seed(stored)
        await rig.store.seed(domainTrade("t_gone", day: old))
        await rig.mock.appendInvestmentTransactions([soldTrade("t_sold", day: old)], securities: [Self.soldFund])

        let short = "\(TestWorld.today.adding(days: -14).iso)...\(TestWorld.today.iso)@0"
        let older = "\(TestWorld.today.adding(days: -730).iso)...\(TestWorld.today.adding(days: -15).iso)@0"
        await rig.mock.clearCalls()
        for _ in 0..<2 { _ = await rig.engine.syncAll(mode: .full) }
        #expect(await investmentWindows(rig) == [short, older, short])
        #expect(await rig.store.securities["sec_sold"]?.ticker == "SLD")
        #expect(await rig.store.investmentTxns["t_gone"] != nil)
    }

    /// An answer with nothing recent isn't taken as "the recent trades were canceled", however far back it reaches.
    @Test func readingOlderTradesAgainKeepsRecentOnesTheBankLeftOut() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_summit")
        _ = await rig.engine.syncAll(mode: .full)
        for t in await rig.mock.bank.investmentTransactions where t.date >= TestWorld.today.adding(days: -14).iso {
            await rig.mock.removeInvestmentTransaction(id: t.investmentTransactionId)
        }
        await rig.store.seed(domainTrade("t_recent", day: TestWorld.today.adding(days: -3)))
        var stored = domainTrade("t_sold", day: TestWorld.today.adding(days: -200))
        stored.securityID = "sec_sold"
        await rig.store.seed(stored)
        await rig.mock.appendInvestmentTransactions([soldTrade("t_sold", day: stored.day)], securities: [Self.soldFund])
        _ = await rig.engine.syncAll(mode: .full)
        #expect(await rig.store.securities["sec_sold"] != nil)
        #expect(await rig.store.investmentTxns["t_recent"] != nil)
    }

    /// The older trades are extra: when reading them fails, the recent ones are saved all the same.
    @Test func recentTradesAreSavedWhenReadingOlderOnesFails() async throws {
        let rig = TestWorld.rig()
        let item = try await TestWorld.link(rig, "ins_summit")
        _ = await rig.engine.syncAll(mode: .full)
        var stored = domainTrade("t_sold", day: TestWorld.today.adding(days: -200))
        stored.securityID = "sec_sold"
        await rig.store.seed(stored)
        await rig.mock.appendInvestmentTransactions([plaidTrade("t_recent", day: TestWorld.today.adding(days: -3))], securities: [])
        rig.clock.advance(86_400)
        await rig.mock.clearCalls()
        await rig.mock.enqueueFailure(.other(code: "INTERNAL", message: "no"), on: .investmentTransactions, skippingCalls: 1)
        let report = await rig.engine.syncAll(mode: .full)
        #expect(await investmentWindows(rig).count == 2)   // the recent days, then the older ones, which failed
        #expect(report.outcomes.allSatisfy { $0.result == .success })
        #expect(await rig.store.investmentTxns["t_recent"] != nil)
        #expect(await rig.store.item(item.id)?.investmentsSyncedThrough == TestWorld.today.adding(days: 1))
    }

    /// The bank can't return a trade from before its 730 days, so one that names an unknown fund asks for nothing.
    @Test func aTradeTooOldToReadAgainAsksForNothing() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_summit")
        _ = await rig.engine.syncAll(mode: .full)
        var stored = domainTrade("t_sold", day: TestWorld.today.adding(days: -745))
        stored.securityID = "sec_sold"
        await rig.store.seed(stored)
        await rig.mock.clearCalls()
        _ = await rig.engine.syncAll(mode: .full)
        #expect(await investmentWindows(rig) == ["\(TestWorld.today.adding(days: -14).iso)...\(TestWorld.today.iso)@0"])
    }

    /// A bank that never says what a fund is isn't asked for the whole window on every sync.
    @Test func aFundTheBankNeverNamesIsAskedForOnce() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_summit")
        _ = await rig.engine.syncAll(mode: .full)
        var stored = domainTrade("t_sold", day: TestWorld.today.adding(days: -200))
        stored.securityID = "sec_never"
        await rig.store.seed(stored)
        await rig.mock.clearCalls()
        for _ in 0..<3 { _ = await rig.engine.syncAll(mode: .full) }
        #expect(await investmentWindows(rig).filter { $0.hasPrefix(TestWorld.today.adding(days: -730).iso) }.count == 1)
    }

    // MARK: Reconcile

    @Test func aTradeCanceledAtTheBankDisappearsInsideTheWindowOnly() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_summit")
        _ = await rig.engine.syncAll(mode: .full)

        let recent = TestWorld.today.adding(days: -3)
        let old = TestWorld.today.adding(days: -100)
        await rig.mock.appendInvestmentTransactions([plaidTrade("t_recent", day: recent), plaidTrade("t_old", day: old)])
        _ = await rig.engine.syncAll(mode: .full)
        #expect(await rig.store.investmentTxns["t_recent"] != nil)
        #expect(await rig.store.investmentTxns["t_old"] == nil)   // older than the 14-day window, never fetched again

        await rig.store.seed(domainTrade("t_old", day: old))
        await rig.mock.removeInvestmentTransaction(id: "t_recent")
        await rig.mock.removeInvestmentTransaction(id: "t_old")
        _ = await rig.engine.syncAll(mode: .full)
        #expect(await rig.store.investmentTxns["t_recent"] == nil)  // canceled inside the window: gone
        #expect(await rig.store.investmentTxns["t_old"] != nil)     // outside the window: untouched
    }

    // MARK: Mid-day

    @Test func aBankTransactionAddedLaterTheSameDayIsPickedUp() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_lakeshore")
        _ = await rig.engine.syncAll(mode: .full)
        #expect(await rig.store.transactions["late1"] == nil)

        rig.clock.advance(3 * 3600)
        await rig.mock.appendTransactions([plaidTxn("late1")], institutionID: "ins_lakeshore")
        let report = await rig.engine.syncAll(mode: .full)
        #expect(report.outcomes[0].newTransactions == 1)
        #expect(await rig.store.transactions["late1"] != nil)
    }

    @Test func anInvestmentTradeAddedLaterTheSameDayIsPickedUp() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_summit")
        _ = await rig.engine.syncAll(mode: .full)
        rig.clock.advance(3 * 3600)
        await rig.mock.appendInvestmentTransactions([plaidTrade("late_trade", day: TestWorld.today)])
        _ = await rig.engine.syncAll(mode: .full)
        #expect(await rig.store.investmentTxns["late_trade"] != nil)
    }

    // MARK: Rebuild

    @Test func rebuildStartsFromANilCursorAndRemovesStaleRows() async throws {
        let rig = TestWorld.rig(pageSize: 100)
        let item = try await TestWorld.link(rig, "ins_lakeshore")
        _ = await rig.engine.syncAll(mode: .full)
        let total = await rig.store.transactions.count
        let savedCursor = try #require(await rig.store.cursor(item.id))
        #expect(savedCursor.hasPrefix("c"))

        await rig.store.seed(Transaction(id: "stale", accountID: "acc_checking", day: TestWorld.today, authorizedDay: nil,
                                         amountCents: 500, name: "Gone", merchantName: nil, pfcPrimary: nil, pfcDetailed: nil,
                                         pending: false, pendingTransactionID: nil, categoryID: nil, categorySource: .none,
                                         userCategoryID: nil, transferPairID: nil, possibleDuplicate: false, note: nil))
        await rig.mock.clearCalls()
        let report = await rig.engine.syncAll(mode: .rebuild)
        #expect(report.outcomes[0].result == .success)
        #expect(await rig.mock.calls(to: .transactionsSync).first?.detail == "")   // nil cursor despite the saved one
        #expect(await rig.store.replaceCalls == 1)
        #expect(await rig.store.transactions["stale"] == nil)
        #expect(await rig.store.transactions.count == total)
        #expect(await rig.store.cursor(item.id) == savedCursor)
    }

    @Test func rebuildFetchesLiabilitiesIgnoringTheDailyLimitAndTheFullInvestmentWindow() async throws {
        let rig = TestWorld.rig()
        _ = try await TestWorld.link(rig, "ins_granite")
        _ = try await TestWorld.link(rig, "ins_summit")
        _ = await rig.engine.syncAll(mode: .full)
        await rig.mock.clearCalls()
        _ = await rig.engine.syncAll(mode: .rebuild)
        #expect(await rig.mock.calls(to: .liabilities).count == 1)
        #expect(await investmentWindows(rig) == ["\(TestWorld.today.adding(days: -730).iso)...\(TestWorld.today.iso)@0"])
    }

    @Test func aFailureMidRebuildLeavesRowsAndCursorUntouched() async throws {
        let rig = TestWorld.rig(pageSize: 100)
        let item = try await TestWorld.link(rig, "ins_lakeshore")
        _ = await rig.engine.syncAll(mode: .full)
        let before = await rig.store.transactions
        let cursor = await rig.store.cursor(item.id)
        await rig.store.seed(domainStale())
        let seeded = await rig.store.transactions

        for _ in 0..<4 { await rig.mock.enqueueFailure(.transport("offline"), on: .transactionsSync) }
        let report = await rig.engine.syncAll(mode: .rebuild)
        guard case .failed = report.outcomes[0].result else { Issue.record("expected failure"); return }
        #expect(await rig.store.transactions == seeded)
        #expect(seeded.count == before.count + 1)
        #expect(await rig.store.cursor(item.id) == cursor)
        #expect(await rig.store.replaceCalls == 0)
    }

    @Test func rebuildKeepsTheUserCategoryAndNoteOnSurvivingRows() async throws {
        let mock = MockPlaidAPI(today: TestWorld.today)
        let store = StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
        try await store.bootstrap()
        let clock = TestClock(TestWorld.noon)
        let engine = SyncEngine(api: mock, store: store, vault: InMemoryVault(), now: { clock.now },
                                sleep: { _ in }, timeZone: TimeZone(identifier: "UTC")!)
        let token = try await mock.sandboxCreatePublicToken(institutionID: "ins_lakeshore", products: ["transactions"])
        _ = try await engine.completeLink(publicToken: token, institutionID: "ins_lakeshore", institutionName: "Lakeshore")
        _ = await engine.syncAll(mode: .full)

        let ledger = try await store.loadLedger()
        let target = try #require(ledger.transactions.first)
        try await store.setTransactionCategory(id: target.id, categoryID: .gifts, note: "for mom")

        let report = await engine.syncAll(mode: .rebuild)
        #expect(report.outcomes[0].result == .success)
        let after = try await store.loadLedger()
        let kept = try #require(after.transactions.first { $0.id == target.id })
        #expect(kept.userCategoryID == .gifts && kept.note == "for mom")
        #expect(after.transactions.count == ledger.transactions.count)
    }

    // MARK: Resetting one account

    @Test func resettingOneAccountReplacesOnlyItsRows() async throws {
        let rig = TestWorld.rig(pageSize: 100)
        let item = try await TestWorld.link(rig, "ins_lakeshore")
        _ = await rig.engine.syncAll(mode: .full)
        let total = await rig.store.transactions.count
        var otherStale = domainStale()
        otherStale.id = "stale-savings"
        otherStale.accountID = "acc_savings"
        await rig.store.seed(domainStale())
        await rig.store.seed(otherStale)
        await rig.mock.clearCalls()

        let outcome = try await rig.engine.resetAccount("acc_checking", itemID: item.id)
        #expect(outcome.result == .success)
        #expect(await rig.mock.calls(to: .transactionsSync).first?.detail == "")   // from the start
        #expect(await rig.store.transactions["stale"] == nil)
        #expect(await rig.store.transactions["stale-savings"] != nil)
        #expect(await rig.store.transactions.count == total + 1)
    }

    @Test func resettingAnInvestmentAccountReadsItsFullWindow() async throws {
        let rig = TestWorld.rig()
        let item = try await TestWorld.link(rig, "ins_summit")
        _ = await rig.engine.syncAll(mode: .full)
        await rig.mock.clearCalls()
        _ = try await rig.engine.resetAccount("acc_401k", itemID: item.id)
        #expect(await investmentWindows(rig) == ["\(TestWorld.today.adding(days: -730).iso)...\(TestWorld.today.iso)@0"])
    }

    @Test func resettingABankAccountKeepsTheShortInvestmentWindow() async throws {
        let rig = TestWorld.rig()
        let item = try await TestWorld.link(rig, "ins_summit")
        _ = await rig.engine.syncAll(mode: .full)
        await rig.mock.clearCalls()
        _ = try await rig.engine.resetAccount("acc_other", itemID: item.id)
        #expect(await investmentWindows(rig) == ["\(TestWorld.today.adding(days: -14).iso)...\(TestWorld.today.iso)@0"])
    }

    private func domainStale() -> Transaction {
        Transaction(id: "stale", accountID: "acc_checking", day: TestWorld.today, authorizedDay: nil, amountCents: 500,
                    name: "Gone", merchantName: nil, pfcPrimary: nil, pfcDetailed: nil, pending: false,
                    pendingTransactionID: nil, categoryID: nil, categorySource: .none, userCategoryID: nil,
                    transferPairID: nil, possibleDuplicate: false, note: nil)
    }
}
