import Foundation
import Testing
@testable import MoneyCore

/// The demo is a session of its own: built and used the way the app does, it leaves the person's data alone.
@Suite("Ledger session")
@MainActor
struct LedgerSessionTests {
    nonisolated static let today = EndToEndTests.today
    nonisolated static let noon = EndToEndTests.noon

    /// A Keychain stand-in that remembers every write.
    final class RecordingVault: SecretVault, @unchecked Sendable {
        private let base = InMemoryVault()
        private let lock = NSLock()
        private var log: [String] = []
        var writes: [String] { lock.withLock { log } }
        private func wrote(_ what: String) { lock.withLock { log.append(what) } }

        func plaidCredentials(for environment: PlaidEnvironment) throws -> PlaidCredentials? {
            try base.plaidCredentials(for: environment)
        }
        func setPlaidCredentials(_ credentials: PlaidCredentials) throws {
            wrote("keys"); try base.setPlaidCredentials(credentials)
        }
        func accessToken(itemID: String) throws -> String? { try base.accessToken(itemID: itemID) }
        func setAccessToken(_ token: String, itemID: String) throws {
            wrote("token \(itemID)"); try base.setAccessToken(token, itemID: itemID)
        }
        func removeAccessToken(itemID: String) throws {
            wrote("remove \(itemID)"); try base.removeAccessToken(itemID: itemID)
        }
        func clientUserID() throws -> String { try base.clientUserID() }
        func removeAll() throws { wrote("remove all"); try base.removeAll() }
    }

    static func pipeline(_ store: StoreActor, defaults: UserDefaults? = nil,
                         received: @escaping @MainActor () async -> Set<String> = { [] }) -> LedgerPipeline {
        LedgerPipeline(store: store, defaults: defaults, received: received, today: { Self.today }, now: { Self.noon },
                       publish: { _ in })
    }

    static func demo() async throws -> LedgerSession {
        let demo = try LedgerSession(demoWith: { Self.pipeline($0) })
        try await demo.fillDemo(today: Self.today, sp500: [], now: { Self.noon })
        return demo
    }

    /// The person's store, Keychain and settings, and what sync reads (the store's saves and the items it holds as the
    /// other device's), stay as they were through everything the app does to a demo: building it, its numbers, every
    /// edit, a statement import, removing a bank, a restored backup and Delete all data. The demo is handed none of
    /// them, so this holds by construction; the test pins it.
    @Test func demoNeverTouchesThePersonsStoreKeychainOrSyncState() async throws {
        let keychain = RecordingVault()
        let settings = LedgerPipelineTests.Defaults()
        var receivedAsked = 0
        let realStore = StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
        try await realStore.bootstrap()
        let bank = try PlaidClientFactory.make(mode: .demo, store: realStore, vault: keychain, now: { Self.noon },
                                               demoToday: Self.today)
        try await PlaidClientFactory.linkDemoInstitutions(engine: bank)
        _ = await bank.syncAll(mode: .full)
        let real = LedgerSession(store: realStore) {
            Self.pipeline($0, defaults: settings.store, received: { receivedAsked += 1; return [] })
        }
        await real.pipeline.recompute()
        let keychainWrites = keychain.writes
        let settingsBefore = settings.store.persistentDomain(forName: settings.name) ?? [:]
        let (payloadBefore, markBefore) = try await realStore.exportForSync(now: Self.noon)
        receivedAsked = 0

        let demo = try await Self.demo()
        #expect(demo.isDemo && !real.isDemo && demo.store !== real.store)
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

        #expect(keychain.writes == keychainWrites)
        #expect((settings.store.persistentDomain(forName: settings.name) ?? [:]).keys.sorted() == settingsBefore.keys.sorted())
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
