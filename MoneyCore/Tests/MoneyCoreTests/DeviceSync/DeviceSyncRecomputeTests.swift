import Foundation
import Testing
@testable import MoneyCore

@Suite struct DeviceSyncRecomputeTests {
    let today = DayKey(2026, 12, 4)
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Two accounts with the same merchant: one received from the other device (its owner already categorized the
    /// row), one this device owns (not categorized yet). A rule here would put that merchant somewhere else.
    func payload() -> BackupPayload {
        BackupPayload(
            exportedAt: now,
            items: [Item(id: "import:mac-1", institutionName: "Test Import"), Item(id: "plaid-a", institutionName: "Test Bank")],
            accounts: [Account(id: "imported:mac-1", itemID: "import:mac-1", name: "Imported Checking", kind: .depository, currentCents: 10_000),
                       Account(id: "acct-a", itemID: "plaid-a", name: "Checking", kind: .depository, currentCents: 20_000)],
            transactions: [
                Transaction(id: "t-received", accountID: "imported:mac-1", day: DayKey(2026, 12, 1), amountCents: 450,
                            name: "Coffee Shop", categoryID: "shopping", categorySource: .rule),
                Transaction(id: "t-mine", accountID: "acct-a", day: DayKey(2026, 12, 2), amountCents: 450, name: "Coffee Shop"),
            ],
            categories: Category.seed,
            rules: [Rule(id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!, matchKind: .merchantEquals,
                         matchValue: "coffee shop", categoryID: "dining")])
    }

    @Test func recomputeKeepsCategoriesOfReceivedItems() async throws {
        let store = StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
        // The received item gained an account the caller never saw: it was written just now, by the merge.
        var p = payload()
        p.accounts.append(Account(id: "imported:mac-2", itemID: "import:mac-1", name: "Imported Savings", kind: .depository,
                                  currentCents: 5_000))
        p.transactions.append(Transaction(id: "t-received-2", accountID: "imported:mac-2", day: DayKey(2026, 12, 3),
                                          amountCents: 450, name: "Coffee Shop", categoryID: "shopping", categorySource: .rule))
        try await store.applySyncedPayload(p)

        let (ledger, summary) = try await Recompute.run(store: store, today: today, now: now,
                                                        keepCategoriesForItems: ["import:mac-1"])

        // The received rows keep the category their owner gave them; this device's own row is categorized here.
        for id in ["t-received", "t-received-2"] {
            let received = try #require(ledger.transactions.first { $0.id == id })
            #expect(received.categoryID == "shopping" && received.categorySource == .rule)
        }
        let mine = try #require(ledger.transactions.first { $0.id == "t-mine" })
        #expect(mine.categoryID == "dining" && mine.categorySource == .rule)
        #expect(summary.categorized == 1)

        // Net worth is still worked out here, over every account.
        let days = try await store.loadNetWorthDays()
        #expect(!days.isEmpty)
        #expect(days.last?.cashCents == 35_000)

        // Without the set (sync off) every row is categorized as before.
        let (all, _) = try await Recompute.run(store: store, today: today, now: now)
        #expect(all.transactions.first { $0.id == "t-received" }?.categoryID == "dining")
    }
}
