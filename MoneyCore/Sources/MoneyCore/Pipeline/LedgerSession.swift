import Foundation

/// What the app shows and edits: the person's own data, or a demo's made-up banks. A demo's store and vault are its own,
/// in memory, and it's handed nothing of the person's, so nothing done in it reaches their store, their Keychain or
/// what sync reads (their store's saves).
@MainActor
public struct LedgerSession {
    public let store: StoreActor
    /// Builds and shows this session's numbers.
    public let pipeline: LedgerPipeline
    public let isDemo: Bool

    /// The person's data. `pipeline` builds the store's pipeline.
    public init(store: StoreActor, pipeline: (StoreActor) -> LedgerPipeline) {
        (self.store, self.pipeline, isDemo) = (store, pipeline(store), false)
    }

    /// An empty demo, in a store of its own in memory; `fillDemo` adds its banks.
    public init(demoWith pipeline: (StoreActor) -> LedgerPipeline) throws {
        store = StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
        (self.pipeline, isDemo) = (pipeline(store), true)
    }

    /// Fills an empty demo through the normal link and sync path, with a throwaway vault: every made-up bank, cash on
    /// hand, and a year of investment history that follows `sp500`, the index's cached closes.
    public func fillDemo(today: DayKey, sp500: [IndexClose], now: @escaping @Sendable () -> Date = Date.init) async throws {
        try await store.bootstrap()
        let engine = try PlaidClientFactory.make(mode: .demo, store: store, vault: InMemoryVault(), now: now, demoToday: today)
        try await PlaidClientFactory.linkDemoInstitutions(engine: engine)
        _ = await engine.syncAll(mode: .full)
        let cash = ManualAsset(name: "Cash on hand", valueCents: 120_000, updatedAt: now())
        try await store.upsertManualAsset(cash, day: today.adding(days: -120))
        try await store.setManualAssetValue(id: cash.id, day: today.adding(days: -70), valueCents: 180_000, replacing: nil)
        try await store.setManualAssetValue(id: cash.id, day: today.adding(days: -25), valueCents: 150_000, replacing: nil)
        try await store.upsertSnapshots(Self.investmentHistory(try await store.loadLedger(), today: today, sp500: sp500))
    }

    /// A year of made-up daily readings for the demo's investment accounts, ending at today's balance, so the
    /// investment charts have something to show. Walked back from today: each day undoes that day's market move
    /// and then the money that came in that day (the IRA's contributions, the 401(k)'s paycheck buys), so the
    /// time-weighted return reads like the market and deposits don't. The market is the S&P 500's own closes when
    /// they're cached (the demo holds index funds), with a little tracking noise; otherwise about 10% a year with
    /// wiggles.
    static func investmentHistory(_ ledger: Ledger, today: DayKey, sp500: [IndexClose]) -> [BalanceSnapshot] {
        var snapshots: [BalanceSnapshot] = []
        let start = today.adding(days: -365)
        let closeOn = Dictionary(sp500.map { ($0.day, $0.close) }, uniquingKeysWith: { _, b in b })
        func close(onOrBefore day: DayKey) -> Double? {
            (0..<7).lazy.compactMap { closeOn[day.adding(days: -$0)] }.first
        }
        for (index, account) in ledger.accounts.enumerated() where account.kind == .investment {
            guard let now = account.currentCents, now > 0 else { continue }
            let flows = InvestmentReturns.flows(account: account, txns: ledger.investmentTxns, securities: ledger.securities,
                                                from: start, today: today)
            var seed = UInt64(index + 1) &* 0x9E37_79B9_7F4A_7C15
            var wiggle = 0.0
            var value = Double(now)
            for back in 0..<365 {
                let day = today.adding(days: -back)
                if back > 0 {
                    snapshots.append(BalanceSnapshot(accountID: account.id, day: day, balanceCents: Cents(value.rounded()),
                                                     source: .live))
                }
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let noise = Double(seed >> 33) / Double(1 << 31) - 0.5
                let market: Double
                if let now = close(onOrBefore: day), let before = close(onOrBefore: day.adding(days: -1)), before > 0 {
                    market = now / before - 1 + (closeOn[day] == nil ? 0 : noise * 0.002)
                } else {
                    wiggle = wiggle * 0.6 + noise * 0.014
                    market = 0.10 / 365 + wiggle
                }
                // End of `day` = (end of the day before + money in) × (1 + market), so step back through both.
                value = max(0, value / (1 + market) - Double(flows[day] ?? 0))
            }
        }
        return snapshots
    }
}
