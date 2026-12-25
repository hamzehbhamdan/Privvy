import Foundation
import Synchronization
@testable import MoneyCore

/// In-memory `SyncStore` that records what the engine asked it to do.
actor InMemorySyncStore: SyncStore {
    struct ApplyCall: Equatable {
        var itemID: String
        var added: [String]
        var modified: [String]
        var removed: [String]
        var cursor: String
    }

    private(set) var items: [String: Item] = [:]
    private(set) var accounts: [String: Account] = [:]
    private(set) var transactions: [String: Transaction] = [:]
    private(set) var applyCalls: [ApplyCall] = []
    private(set) var replaceCalls = 0
    private(set) var recurring: [String: [RecurringStream]] = [:]
    private(set) var liabilities: [String: Liability] = [:]
    private(set) var liabilityUpserts = 0
    private(set) var holdings: [Holding] = []
    private(set) var securities: [String: Security] = [:]
    private(set) var investmentTxns: [String: InvestmentTxn] = [:]
    private(set) var snapshots: [String: BalanceSnapshot] = [:]
    private(set) var snapshotWrites = 0

    func seed(_ item: Item) { items[item.id] = item }
    func seed(_ txn: Transaction) { transactions[txn.id] = txn }
    func seed(_ txn: InvestmentTxn) { investmentTxns[txn.id] = txn }
    func updateTransaction(_ id: String, _ change: (inout Transaction) -> Void) {
        if var t = transactions[id] { change(&t); transactions[id] = t }
    }

    private var syncingItems: [String: SyncMode] = [:]
    func beginItemSync(_ itemID: String, mode: SyncMode) -> SyncMode? {
        if let holder = syncingItems[itemID] { return holder }
        syncingItems[itemID] = mode
        return nil
    }
    func endItemSync(_ itemID: String) { syncingItems[itemID] = nil }

    func loadItems() async throws -> [Item] { items.values.sorted { $0.id < $1.id } }
    func upsertItem(_ item: Item) async throws { items[item.id] = item }
    func deleteItem(id: String) async throws { items[id] = nil }

    func upsertAccounts(_ list: [Account]) async throws {
        for account in list { accounts[account.id] = account }
    }

    func applyTransactionSync(itemID: String, added: [Transaction], modified: [Transaction],
                              removedIDs: [String], nextCursor: String) async throws {
        applyCalls.append(ApplyCall(itemID: itemID, added: added.map(\.id), modified: modified.map(\.id),
                                    removed: removedIDs, cursor: nextCursor))
        for t in added + modified { transactions[t.id] = t }
        for id in removedIDs { transactions[id] = nil }
        items[itemID]?.transactionsCursor = nextCursor
    }

    func replaceTransactionHistory(itemID: String, added: [Transaction], modified: [Transaction],
                                   removedIDs: [String], nextCursor: String, onlyAccounts: Set<String>?) async throws {
        replaceCalls += 1
        let accountIDs = Set(accounts.values.filter { $0.itemID == itemID && (onlyAccounts?.contains($0.id) ?? true) }.map(\.id))
        try await applyTransactionSync(itemID: itemID, added: added, modified: modified, removedIDs: removedIDs, nextCursor: nextCursor)
        let keep = Set((added + modified).map(\.id)).subtracting(removedIDs)
        for (id, t) in transactions where accountIDs.contains(t.accountID) && !keep.contains(id) { transactions[id] = nil }
    }

    func replaceRecurring(itemID: String, streams: [RecurringStream]) async throws { recurring[itemID] = streams }

    func upsertLiabilities(_ list: [Liability]) async throws {
        liabilityUpserts += 1
        for l in list { liabilities[l.accountID] = l }
    }

    func replaceHoldings(accountIDs: [String], holdings newHoldings: [Holding], securities newSecurities: [Security]) async throws {
        holdings.removeAll { accountIDs.contains($0.accountID) }
        holdings += newHoldings
        save(newSecurities)
    }

    private func save(_ list: [Security]) { for s in list { securities[s.id] = s } }

    func hasTradesWithoutSecurity(accountIDs: [String], since: DayKey) async throws -> Bool {
        investmentTxns.values.contains { t in accountIDs.contains(t.accountID) && t.day >= since && t.securityID.map { securities[$0] == nil } ?? false }
    }

    func replaceInvestmentTxns(accountIDs: [String], from: DayKey, through: DayKey, txns: [InvestmentTxn], securities: [Security]) async throws {
        save(securities)
        let keep = Set(txns.map(\.id))
        for (id, t) in investmentTxns where accountIDs.contains(t.accountID) && t.day >= from && t.day <= through && !keep.contains(id) {
            investmentTxns[id] = nil
        }
        for t in txns { investmentTxns[t.id] = t }
    }

    func upsertSnapshots(_ list: [BalanceSnapshot]) async throws {
        snapshotWrites += 1
        for s in list { snapshots["\(s.accountID)|\(s.day.raw)"] = s }
    }

    var loadItemsCount: Int { items.count }
    func cursor(_ itemID: String) -> String? { items[itemID]?.transactionsCursor }
    func item(_ id: String) -> Item? { items[id] }
}

/// Manually advanced clock.
final class TestClock: Sendable {
    private let current: Mutex<Date>

    init(_ date: Date) { current = Mutex(date) }

    var now: Date { current.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { current.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

final class SleepRecorder: Sendable {
    private let delays = Mutex<[TimeInterval]>([])
    var recorded: [TimeInterval] { delays.withLock { $0 } }
    func record(_ d: TimeInterval) { delays.withLock { $0.append(d) } }
}

enum TestWorld {
    /// 2026-03-14 12:00 UTC. Fixed "today" for every test.
    static let today = DayKey(2026, 3, 14)
    static let noon = Date(timeIntervalSince1970: TimeInterval(today.daysSinceEpoch) * 86_400 + 12 * 3600)

    struct Rig {
        let mock: MockPlaidAPI
        let store: InMemorySyncStore
        let vault: InMemoryVault
        let clock: TestClock
        let sleeps: SleepRecorder
        let engine: SyncEngine
    }

    static func rig(pageSize: Int = 500, bank: SyntheticBank? = nil) -> Rig {
        let mock = bank.map { MockPlaidAPI(bank: $0) } ?? MockPlaidAPI(today: today)
        let store = InMemorySyncStore()
        let vault = InMemoryVault()
        let clock = TestClock(noon)
        let sleeps = SleepRecorder()
        let engine = SyncEngine(api: mock, store: store, vault: vault, now: { clock.now },
                                sleep: { sleeps.record($0) }, timeZone: TimeZone(identifier: "UTC")!, pageSize: pageSize)
        return Rig(mock: mock, store: store, vault: vault, clock: clock, sleeps: sleeps, engine: engine)
    }

    @discardableResult
    static func link(_ rig: Rig, _ institutionID: String, name: String? = nil) async throws -> Item {
        let publicToken = try await rig.mock.sandboxCreatePublicToken(institutionID: institutionID, products: ["transactions"])
        return try await rig.engine.completeLink(publicToken: publicToken, institutionID: institutionID,
                                                 institutionName: name ?? institutionID)
    }
}
