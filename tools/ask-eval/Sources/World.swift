import Foundation
@testable import MoneyCore

/// The synthetic bank the tests use (`SyntheticBank`, `SyntheticBankAssembly`), run through the app's own link, sync
/// and recompute path in memory, as `InsightsTests.demoInsights` does. Made-up institutions and merchants only; no
/// store on disk, no Keychain (an `InMemoryVault`), no network (the mock Plaid API).
enum World {
    /// The eval's fixed "today": every expected figure is worked out as of this day.
    static let today = DayKey(2026, 12, 10)
    static let noon = Date(timeIntervalSince1970: TimeInterval(today.daysSinceEpoch) * 86_400 + 12 * 3600)

    static func insights() async throws -> Insights {
        let store = StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
        try await store.bootstrap()
        let engine = try PlaidClientFactory.make(mode: .demo, store: store, vault: InMemoryVault(),
                                                 now: { noon }, demoToday: today)
        try await PlaidClientFactory.linkDemoInstitutions(engine: engine)
        _ = await engine.syncAll(mode: .full)
        let (ledger, _) = try await Recompute.run(store: store, today: today, now: noon)
        return Insights(ledger: ledger, netWorthDays: try await store.loadNetWorthDays(), today: today)
    }
}
