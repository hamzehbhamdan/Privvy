import Foundation
@testable import MoneyCore

/// The synthetic bank the Ask tests use: the same world the narrow Ask eval runs on (`tools/ask-eval`).
/// Made-up institutions and merchants only; no store on disk, no Keychain, no network.
/// Built once and shared by every suite.
enum AskWorld {
    /// The fixed "today": every expected figure is worked out as of this day.
    static let today = DayKey(2026, 12, 10)
    static let noon = Date(timeIntervalSince1970: TimeInterval(today.daysSinceEpoch) * 86_400 + 12 * 3600)

    private static let shared = Task<Insights, Error> {
        let store = StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
        try await store.bootstrap()
        let engine = try PlaidClientFactory.make(mode: .demo, store: store, vault: InMemoryVault(),
                                                 now: { noon }, demoToday: today)
        try await PlaidClientFactory.linkDemoInstitutions(engine: engine)
        _ = await engine.syncAll(mode: .full)
        let (ledger, _) = try await Recompute.run(store: store, today: today, now: noon)
        return Insights(ledger: ledger, netWorthDays: try await store.loadNetWorthDays(), today: today)
    }

    static func insights() async throws -> Insights {
        try await shared.value
    }

    // MARK: The mixed world

    /// The first day of the mixed world's data.
    static let mixedStart = DayKey(2026, 10, 1)
    /// The day the mixed world's investments start to be tracked.
    static let mixedInvestmentsFrom = DayKey(2026, 11, 20)

    private static let mixedShared = Task<Insights, Error> {
        try await buildMixed(start: mixedStart, investmentsFrom: mixedInvestmentsFrom)
    }

    /// The demo world as an ordinary person's data can be, which the demo is not: a $200,000 loan, a $400,000 manual
    /// asset, a yearly subscription, a $250 refund, data that starts on `mixedStart` (so two full months), and
    /// investments tracked only from `mixedInvestmentsFrom`. Built once and shared.
    static func mixed() async throws -> Insights {
        try await mixedShared.value
    }

    /// The mixed world with its own first day and investment start: `investmentsFrom` nil keeps the investments
    /// tracked from the first day.
    static func mixed(start: DayKey, investmentsFrom: DayKey?) async throws -> Insights {
        try await buildMixed(start: start, investmentsFrom: investmentsFrom)
    }

    private static func buildMixed(start: DayKey, investmentsFrom: DayKey?) async throws -> Insights {
        let base = try await insights()
        var ledger = base.ledger
        ledger.transactions = ledger.transactions.filter { $0.day >= start }
        // A $250 refund on the Granite Card, more than the month's Entertainment spending: that category nets below zero.
        ledger.transactions.append(Transaction(id: "tx_refund_theater", accountID: "acc_granite", day: DayKey(2026, 12, 4),
                                               amountCents: -25_000, name: "Lakeside Theater Refund", merchantName: "Lakeside Theater",
                                               pfcPrimary: "ENTERTAINMENT", categoryID: "entertainment", categorySource: .rule))
        ledger.accounts.append(Account(id: "acc_mortgage", itemID: "item_lakeshore", name: "Hillside Mortgage", mask: "4410",
                                       kind: .loan, subtype: "mortgage", currentCents: 20_000_000))
        ledger.manualAssets.append(ManualAsset(name: "Lake House", valueCents: 40_000_000, updatedAt: noon))
        ledger.recurring.append(RecurringStream(id: "strm_vault", accountID: "acc_granite", merchant: "Stonebridge Cloud", cadence: .yearly,
                                                typicalCents: 12_000, lastDay: DayKey(2026, 6, 20), nextDay: DayKey(2027, 6, 20),
                                                categoryID: "software", isSubscription: true, source: .plaid))
        // Net worth: the house and the loan are in every day, and before `investmentsFrom` there is no investment reading.
        let offset: Cents = 40_000_000 - 20_000_000
        let days = base.netWorthDays.filter { $0.day >= start }.map { d -> NetWorthDay in
            var d = d
            d.cashCents += offset
            d.totalCents += offset
            if let from = investmentsFrom, d.day < from {
                d.investmentsCents = nil
                d.investmentsSource = .none
                d.totalCents = d.cashCents
            }
            return d
        }
        return Insights(ledger: ledger, netWorthDays: days, today: today)
    }
}
