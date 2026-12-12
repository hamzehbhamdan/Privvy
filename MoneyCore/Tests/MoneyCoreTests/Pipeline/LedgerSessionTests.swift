import Foundation
import Testing
@testable import MoneyCore

/// The demo is a session of its own: built and used the way the app does, it leaves the person's data alone.
@Suite("Ledger session")
@MainActor
struct LedgerSessionTests {
    nonisolated static let today = EndToEndTests.today
    nonisolated static let noon = EndToEndTests.noon

    /// What sessions asked their pipelines to be built with, in order.
    final class Asked {
        var defaults: [UserDefaults?] = []
        var received: [@MainActor () async -> Set<String>] = []
        var tickers: [Bool] = []
    }

    /// Builds each pipeline from exactly what the session hands over, as the app's `makePipeline` does, and notes it.
    static func makePipeline(_ asked: Asked) -> LedgerSession.MakePipeline {
        { store, defaults, received, tickers in
            asked.defaults.append(defaults)
            asked.received.append(received)
            asked.tickers.append(tickers)
            return LedgerPipeline(store: store, defaults: defaults, received: received, today: { Self.today },
                                  now: { Self.noon }, publish: { _ in })
        }
    }

    /// A demo built and filled as the app builds one.
    static func demo(_ asked: Asked = Asked()) async throws -> LedgerSession {
        let demo = try LedgerSession(demoWith: makePipeline(asked))
        try await demo.fillDemo(today: Self.today, sp500: [], now: { Self.noon })
        return demo
    }

    /// The person's store, Keychain and settings, and what sync reads (the store's saves and the items it holds as the
    /// other device's), stay as they were through a demo's building, its numbers and every kind of write to its store,
    /// even ones the app refuses in a demo (an import, a restored backup, Delete all data). Its pipeline is built with
    /// no settings, nothing from sync and no ticker prices: a demo given the person's settings would record its own
    /// recompute as theirs, so a stale real ledger would skip its recompute at launch.
    @Test func demoNeverTouchesThePersonsStoreKeychainOrSyncState() async throws {
        let keychain = InMemoryVault()
        try keychain.setPlaidCredentials(PlaidCredentials(clientID: "client", secret: "secret", environment: .production))
        let settings = LedgerPipelineTests.Defaults()
        var receivedAsked = 0
        let asked = Asked()
        let realStore = StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
        try await realStore.bootstrap()
        let bank = try PlaidClientFactory.make(mode: .demo, store: realStore, vault: keychain, now: { Self.noon },
                                               demoToday: Self.today)
        try await PlaidClientFactory.linkDemoInstitutions(engine: bank)
        _ = await bank.syncAll(mode: .full)
        let real = LedgerSession(store: realStore, defaults: settings.store, received: { receivedAsked += 1; return [] },
                                 pipeline: Self.makePipeline(asked))
        await real.pipeline.recompute()
        #expect(asked.defaults == [settings.store] && asked.tickers == [true] && receivedAsked > 0)
        // The person's numbers are out of date: a demo that recorded its recompute here would hide that.
        settings.store.set("2000-01-01", forKey: LedgerPipeline.dayKey)
        let items = try await realStore.loadItems()
        func keychainHolds() throws -> [String?] {
            try [keychain.plaidCredentials(for: .production)?.secret, keychain.plaidCredentials(for: .sandbox)?.secret,
                 keychain.clientUserID()] + items.map { try keychain.accessToken(itemID: $0.id) }
        }
        let keychainBefore = try keychainHolds()
        // The production keys, this device's Plaid user, and a sign-in for each bank.
        #expect(!items.isEmpty && keychainBefore.compactMap { $0 }.count == items.count + 2)
        let settingsBefore = try #require(settings.store.persistentDomain(forName: settings.name))
        let (payloadBefore, markBefore) = try await realStore.exportForSync(now: Self.noon)
        receivedAsked = 0

        let demo = try await Self.demo(asked)
        #expect(demo.isDemo && !real.isDemo && demo.store !== real.store)
        #expect(asked.defaults.count == 2 && asked.defaults[1] == nil && asked.tickers[1] == false)
        #expect(await asked.received[1]().isEmpty)
        try await demo.pipeline.load()
        await demo.pipeline.recompute()
        let ledger = try await demo.store.loadLedger()
        let txn = try #require(ledger.transactions.first)
        let account = try #require(ledger.accounts.first)
        let item = try #require(ledger.items.first)
        let s = demo.store
        try await s.setTransactionCategory(id: txn.id, categoryID: .gifts, note: "demo")
        try await s.setTransactionNote(id: txn.id, note: "")
        try await s.upsertRule(Categorizer.ruleForAlways(txn, category: .dining))
        try await s.upsertMerchantMappings([MerchantMapping(normalizedMerchant: "demo cafe", categoryID: .dining, source: .user,
                                                            confidence: .high, updatedAt: Self.noon)])
        try await s.updateAccountSettings(id: account.id, includeInNetWorth: false, isHidden: true)
        try await s.upsertSnapshots([BalanceSnapshot(accountID: account.id, day: Self.today, balanceCents: 1, source: .statement)])
        try await s.deleteStatementSnapshot(accountID: account.id, day: Self.today)
        let asset = ManualAsset(name: "Car", valueCents: 900_000, updatedAt: Self.noon)
        try await s.upsertManualAsset(asset, day: Self.today)
        try await s.setManualAssetValue(id: asset.id, day: Self.today.adding(days: -1), valueCents: 950_000, replacing: nil)
        try await s.saveBudget(BudgetPlan(month: Self.today.monthKey, lines: [.dining: 10_000], createdBy: .user))
        let imported = Item(id: Item.importPrefix + "demo", institutionID: nil, institutionName: "Statement", status: .ok,
                            lastSyncAt: nil, transactionsCursor: nil, historyComplete: true,
                            investmentsHistoryComplete: false, lastErrorCode: nil, liabilitiesFetchedAt: nil)
        try await s.upsertItem(imported)
        try await s.deleteItem(id: item.id)
        await demo.pipeline.recompute()
        try await s.importPayload(try await s.exportPayload(now: Self.noon))
        try await s.deleteAll()
        try await s.bootstrap()
        await demo.pipeline.recompute()

        #expect(try keychainHolds() == keychainBefore)
        let settingsAfter = settings.store.persistentDomain(forName: settings.name) ?? [:]
        #expect(NSDictionary(dictionary: settingsAfter).isEqual(to: settingsBefore))
        #expect(receivedAsked == 0)
        let (payloadAfter, markAfter) = try await realStore.exportForSync(now: Self.noon)
        #expect(markAfter == markBefore)
        let before = DeviceSyncMerge.fingerprint(payloadBefore)
        #expect(before != nil && DeviceSyncMerge.fingerprint(payloadAfter) == before)
    }

    /// The demo the app shows: every made-up bank, cash on hand, and a year of daily readings for each investment
    /// account, up to the balance its bank reports today.
    @Test func demoHasEveryMadeUpBankCashAndAYearOfInvestments() async throws {
        let demo = try await Self.demo()
        let ledger = try await demo.store.loadLedger()
        #expect(Set(ledger.items.compactMap(\.institutionID)) == Set(SyntheticBank.allInstitutions.map(\.id)))
        let cash = try #require(ledger.manualAssets.first)
        #expect(ledger.manualAssets.count == 1 && cash.name == "Cash on hand")
        let investments = ledger.accounts.filter { $0.kind == .investment && ($0.currentCents ?? 0) > 0 }
        #expect(!investments.isEmpty)
        for account in investments {
            let days = ledger.snapshots.filter { $0.accountID == account.id && $0.source == .live }.map(\.day)
            #expect(Set(days) == Set((0..<365).map { Self.today.adding(days: -$0) }))
        }
    }

    /// The made-up history is the same each time for the same day and closes, and follows the S&P 500 when its closes
    /// are there: a flat index leaves a year-old value near today's, short of the money paid in since.
    @Test func investmentHistoryIsRepeatableAndFollowsTheIndex() async throws {
        let ledger = try await Self.demo().store.loadLedger()
        let flat = (0..<400).map { IndexClose(day: Self.today.adding(days: -$0), close: 5000) }
        let a = LedgerSession.investmentHistory(ledger, today: Self.today, sp500: flat)
        #expect(a == LedgerSession.investmentHistory(ledger, today: Self.today, sp500: flat))
        #expect(a != LedgerSession.investmentHistory(ledger, today: Self.today, sp500: []))
        for account in ledger.accounts where account.kind == .investment {
            guard let now = account.currentCents, now > 0,
                  let yearAgo = a.first(where: { $0.accountID == account.id && $0.day == Self.today.adding(days: -364) })
            else { continue }
            let paidIn = InvestmentReturns.flows(account: account, txns: ledger.investmentTxns, securities: ledger.securities,
                                                 from: Self.today.adding(days: -363), today: Self.today).values.reduce(0, +)
            #expect(abs(Double(yearAgo.balanceCents + paidIn - now)) <= Double(now) * 0.03)
        }
    }
}
