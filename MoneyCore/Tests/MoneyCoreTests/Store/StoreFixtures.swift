import Foundation
@testable import MoneyCore

enum StoreFx {
    static func makeStore() throws -> StoreActor {
        StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
    }

    static let item = Item(id: "item1", institutionID: "ins_1", institutionName: "Test Bank", status: .ok,
                           lastSyncAt: Date(timeIntervalSince1970: 1_700_000_000), transactionsCursor: "c0",
                           historyComplete: true, investmentsHistoryComplete: false, lastErrorCode: nil,
                           liabilitiesFetchedAt: Date(timeIntervalSince1970: 1_700_000_100))

    static let account = Account(id: "acc1", itemID: "item1", name: "Checking", officialName: "Total Checking", mask: "1234",
                                 kind: .depository, subtype: "checking", currentCents: 123_456, availableCents: 120_000,
                                 limitCents: nil, currency: "USD", balanceAsOf: Date(timeIntervalSince1970: 1_700_000_000),
                                 includeInNetWorth: true, isHidden: false, currentIncludesPending: .no,
                                 historyStatus: .verified, historyReliableFrom: DayKey(2025, 1, 1))

    static func txn(_ id: String, day: DayKey = DayKey(2026, 3, 10), cents: Int64 = 1250, account: String = "acc1",
                    pending: Bool = false, pendingID: String? = nil) -> Transaction {
        Transaction(id: id, accountID: account, day: day, authorizedDay: day.adding(days: -1), amountCents: cents,
                    name: "Coffee \(id)", merchantName: "Cafe", pfcPrimary: "FOOD_AND_DRINK", pfcDetailed: "FOOD_AND_DRINK_COFFEE",
                    pending: pending, pendingTransactionID: pendingID)
    }

    static func seeded() async throws -> StoreActor {
        let s = try makeStore()
        try await s.bootstrap()
        try await s.upsertItem(item)
        try await s.upsertAccounts([account])
        return s
    }
}
