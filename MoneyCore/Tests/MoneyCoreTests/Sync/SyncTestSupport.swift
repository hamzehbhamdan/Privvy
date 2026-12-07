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
    private(set) var recurring: [String: [RecurringStream]] = [:]
    private(set) var liabilities: [String: Liability] = [:]
    private(set) var liabilityUpserts = 0
    private(set) var holdings: [Holding] = []
    private(set) var securities: [Security] = []
    private(set) var investmentTxns: [String: InvestmentTxn] = [:]
    private(set) var snapshots: [String: BalanceSnapshot] = [:]
    private(set) var snapshotWrites = 0

    func seed(_ item: Item) { items[item.id] = item }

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

    func replaceRecurring(itemID: String, streams: [RecurringStream]) async throws { recurring[itemID] = streams }

    func upsertLiabilities(_ list: [Liability]) async throws {
        liabilityUpserts += 1
        for l in list { liabilities[l.accountID] = l }
    }

    func replaceHoldings(accountIDs: [String], holdings newHoldings: [Holding], securities newSecurities: [Security]) async throws {
        holdings.removeAll { accountIDs.contains($0.accountID) }
        holdings += newHoldings
        securities = newSecurities
    }

    func upsertInvestmentTxns(_ list: [InvestmentTxn]) async throws {
        for t in list { investmentTxns[t.id] = t }
    }

    func upsertSnapshots(_ list: [BalanceSnapshot]) async throws {
        snapshotWrites += 1
        for s in list { snapshots["\(s.accountID)|\(s.day.raw)"] = s }
    }

    var loadItemsCount: Int { items.count }
    func cursor(_ itemID: String) -> String? { items[itemID]?.transactionsCursor }
    func item(_ id: String) -> Item? { items[id] }
}

/// In-memory `SecretVault`.
final class InMemoryVault: SecretVault {
    private struct State {
        var credentials: [PlaidEnvironment: PlaidCredentials] = [:]
        var tokens: [String: String] = [:]
        var userID = "11111111-2222-3333-4444-555555555555"
    }

    private let state = Mutex(State())

    func plaidCredentials(for environment: PlaidEnvironment) throws -> PlaidCredentials? { state.withLock { $0.credentials[environment] } }
    func setPlaidCredentials(_ credentials: PlaidCredentials) throws { state.withLock { $0.credentials[credentials.environment] = credentials } }
    func accessToken(itemID: String) throws -> String? { state.withLock { $0.tokens[itemID] } }
    func setAccessToken(_ token: String, itemID: String) throws { state.withLock { $0.tokens[itemID] = token } }
    func removeAccessToken(itemID: String) throws { state.withLock { $0.tokens[itemID] = nil } }
    func clientUserID() throws -> String { state.withLock { $0.userID } }
    func alphaVantageKey() throws -> String? { nil }
    func setAlphaVantageKey(_ key: String?) throws {}
    func removeAll() throws { state.withLock { $0.tokens = [:]; $0.credentials = [:] } }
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
