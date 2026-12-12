import Foundation

/// What SyncEngine needs from storage. StoreActor (SwiftData) implements it; tests use an in-memory fake.
/// Every method is one atomic write. Values only: never SwiftData objects.
public protocol SyncStore: Sendable {
    /// Claims an item for a Plaid sync in `mode`, for any engine writing this store (the app's and the background
    /// refresh's), so two syncs of a bank never overlap. Nil when the claim is taken; while another sync holds the item,
    /// nothing is claimed and that sync's mode is returned. A claim is ended with `endItemSync`.
    func beginItemSync(_ itemID: String, mode: SyncMode) async -> SyncMode?
    func endItemSync(_ itemID: String) async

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

    /// Same as `applyTransactionSync`, but for a full re-download (nil cursor): after upserting, this item's stored
    /// transactions whose ids were not returned are deleted (only in `onlyAccounts` when given, so resetting one
    /// account leaves the others at the bank alone). User-owned fields on surviving rows are kept.
    func replaceTransactionHistory(itemID: String, added: [Transaction], modified: [Transaction],
                                   removedIDs: [String], nextCursor: String, onlyAccounts: Set<String>?) async throws

    func replaceRecurring(itemID: String, streams: [RecurringStream]) async throws
    func upsertLiabilities(_ liabilities: [Liability]) async throws
    /// Replace all holdings for the given accounts.
    func replaceHoldings(accountIDs: [String], holdings: [Holding], securities: [Security]) async throws
    /// Upsert the fetched rows, then delete stored rows for `accountIDs` dated within [from, through] that were not
    /// returned (canceled or corrected trades). Rows outside the window are untouched.
    func replaceInvestmentTxns(accountIDs: [String], from: DayKey, through: DayKey, txns: [InvestmentTxn]) async throws
    /// Upsert by (accountID, day).
    func upsertSnapshots(_ snapshots: [BalanceSnapshot]) async throws
}

/// Reads and user edits the UI performs. StoreActor implements both protocols.
public protocol LedgerStore: Sendable {
    func loadLedger() async throws -> Ledger

    func setTransactionCategory(id: String, categoryID: CategoryID?, note: String?) async throws
    /// Sets or clears ("") only the note; the category and its source are left as they are.
    func setTransactionNote(id: String, note: String) async throws
    /// Writes pipeline results (category and source), except to a row whose hand-set category isn't the one in
    /// `handSet` (the ones the results were worked out from; absent means none): it was edited meanwhile, and its edit
    /// gets its own recompute. Nil writes every row.
    func applyCategorization(_ results: [String: (CategoryID, CategorySource)], ifHandSetIs handSet: [String: CategoryID]?) async throws
    func setTransferPairs(_ pairs: [String: String]) async throws
    func setPossibleDuplicates(_ ids: Set<String>) async throws

    func upsertRule(_ rule: Rule) async throws
    func deleteRule(id: UUID) async throws
    func upsertMerchantMappings(_ mappings: [MerchantMapping]) async throws

    func updateAccountSettings(id: String, includeInNetWorth: Bool?, isHidden: Bool?) async throws
    func updateAccountHistory(id: String, pending: PendingInclusion, status: HistoryStatus, reliableFrom: DayKey?) async throws
    func saveHistoryChecks(_ checks: [HistoryCheckResult]) async throws
    func replaceHistoryChecks(_ checks: [HistoryCheckResult], forAccounts accountIDs: Set<String>) async throws
    func deleteStatementSnapshot(accountID: String, day: DayKey) async throws

    func upsertManualAsset(_ asset: ManualAsset, day: DayKey) async throws
    func deleteManualAsset(id: UUID) async throws
    /// Dated values: sets the value on `day` (moving it from `replacing` when editing a row's date).
    func setManualAssetValue(id: UUID, day: DayKey, valueCents: Cents, replacing oldDay: DayKey?) async throws
    /// Removes the value on `day`. Refuses to remove the last one.
    func deleteManualAssetValue(id: UUID, day: DayKey) async throws
    /// Renames or changes include-in-net-worth without writing a value.
    func updateManualAsset(id: UUID, name: String?, includeInNetWorth: Bool?) async throws

    func saveBudget(_ plan: BudgetPlan) async throws
    func replaceNetWorthDays(_ days: [NetWorthDay]) async throws
    func loadNetWorthDays() async throws -> [NetWorthDay]

    /// Delete every row. Keychain is cleared separately.
    func deleteAll() async throws
}

public enum PlaidEnvironment: String, Codable, Sendable, CaseIterable {
    case sandbox, production

    public var baseURL: URL {
        switch self {
        case .sandbox: URL(string: "https://sandbox.plaid.com")!
        case .production: URL(string: "https://production.plaid.com")!
        }
    }
}

public struct PlaidCredentials: Hashable, Codable, Sendable {
    public var clientID: String
    public var secret: String
    public var environment: PlaidEnvironment

    public init(clientID: String, secret: String, environment: PlaidEnvironment) {
        self.clientID = clientID
        self.secret = secret
        self.environment = environment
    }
}

/// Secrets storage. KeychainVault (this device only, after first unlock) in the app; an in-memory vault in tests.
/// Never log anything that passes through here.
public protocol SecretVault: Sendable {
    func plaidCredentials(for environment: PlaidEnvironment) throws -> PlaidCredentials?
    func setPlaidCredentials(_ credentials: PlaidCredentials) throws
    func accessToken(itemID: String) throws -> String?
    func setAccessToken(_ token: String, itemID: String) throws
    func removeAccessToken(itemID: String) throws
    /// Stable UUID sent as Plaid `user.client_user_id`. Created on first read.
    func clientUserID() throws -> String
    func removeAll() throws
}
