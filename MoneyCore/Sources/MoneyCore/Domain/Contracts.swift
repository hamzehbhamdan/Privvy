import Foundation

/// What SyncEngine needs from storage. StoreActor (SwiftData) implements it; tests use an in-memory fake.
/// Every method is one atomic write. Values only: never SwiftData objects.
public protocol SyncStore: Sendable {
    func loadItems() async throws -> [Item]
    func upsertItem(_ item: Item) async throws
    func deleteItem(id: String) async throws

    /// Insert or update accounts for one item. Keeps user-owned fields (includeInNetWorth, isHidden,
    /// currentIncludesPending, historyStatus, historyReliableFrom) on existing accounts.
    func upsertAccounts(_ accounts: [Account]) async throws

    /// Apply one full `/transactions/sync` loop atomically, then save the cursor on the item.
    /// Pending → posted carry-over (category, note) happens here using `pendingTransactionID`.
    func applyTransactionSync(itemID: String, added: [Transaction], modified: [Transaction],
                              removedIDs: [String], nextCursor: String) async throws

    func replaceRecurring(itemID: String, streams: [RecurringStream]) async throws
    func upsertLiabilities(_ liabilities: [Liability]) async throws
    /// Replace all holdings for the given accounts.
    func replaceHoldings(accountIDs: [String], holdings: [Holding], securities: [Security]) async throws
    func upsertInvestmentTxns(_ txns: [InvestmentTxn]) async throws
    /// Upsert by (accountID, day).
    func upsertSnapshots(_ snapshots: [BalanceSnapshot]) async throws
}

/// Reads and user edits the UI performs. StoreActor implements both protocols.
public protocol LedgerStore: Sendable {
    func loadLedger() async throws -> Ledger

    func setTransactionCategory(id: String, categoryID: CategoryID?, note: String?) async throws
    /// Bulk-apply pipeline results (categoryID + source) for transactions without a user category.
    func applyCategorization(_ results: [String: (CategoryID, CategorySource)]) async throws
    func setTransferPairs(_ pairs: [String: String]) async throws
    func setPossibleDuplicates(_ ids: Set<String>) async throws

    func upsertRule(_ rule: Rule) async throws
    func deleteRule(id: UUID) async throws
    func upsertMerchantMappings(_ mappings: [MerchantMapping]) async throws

    func updateAccountSettings(id: String, includeInNetWorth: Bool?, isHidden: Bool?) async throws
    func updateAccountHistory(id: String, pending: PendingInclusion, status: HistoryStatus, reliableFrom: DayKey?) async throws
    func saveHistoryChecks(_ checks: [HistoryCheckResult]) async throws

    func upsertManualAsset(_ asset: ManualAsset, day: DayKey) async throws
    func deleteManualAsset(id: UUID) async throws

    func saveBudget(_ plan: BudgetPlan) async throws
    func replaceNetWorthDays(_ days: [NetWorthDay]) async throws
    func loadNetWorthDays() async throws -> [NetWorthDay]

    /// Delete every row. Keychain is cleared separately.
    func deleteAll() async throws
}
