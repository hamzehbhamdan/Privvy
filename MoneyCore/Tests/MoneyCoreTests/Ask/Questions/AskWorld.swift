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
}
