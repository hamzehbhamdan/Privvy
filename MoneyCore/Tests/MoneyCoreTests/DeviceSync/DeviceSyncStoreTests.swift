import Foundation
import os
import Testing
@testable import MoneyCore

@Suite struct DeviceSyncStoreTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000.123)

    func makeStore() throws -> StoreActor {
        StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
    }

    func uuid(_ suffix: String) -> UUID { UUID(uuidString: "00000000-0000-4000-8000-0000000000\(suffix)")! }

    func sameData(_ a: BackupPayload, _ b: BackupPayload) -> Bool {
        var x = a, y = b
        x.netWorthDays = []; y.netWorthDays = []
        x.historyChecks = []; y.historyChecks = []
        return DeviceSyncMerge.fingerprint(x) != nil && DeviceSyncMerge.fingerprint(x) == DeviceSyncMerge.fingerprint(y)
    }

    /// A bank with a bit of everything, using fractional dates and decimals to prove nothing is rounded.
    func fullPayload(_ tag: String = "a", cursor: String? = "cursor-1") -> BackupPayload {
        let acct = "acct-\(tag)"
        return BackupPayload(
            exportedAt: t0,
            items: [Item(id: "plaid-\(tag)", institutionName: "Test Bank", lastSyncAt: t0, transactionsCursor: cursor)],
            accounts: [Account(id: acct, itemID: "plaid-\(tag)", name: "Checking", kind: .depository, currentCents: 5000)],
            transactions: (1...3).map {
                Transaction(id: "t\($0)-\(tag)", accountID: acct, day: DayKey(2026, 12, $0), amountCents: Cents($0 * 100),
                            name: "Coffee Shop", categoryID: "food", categorySource: .rule)
            },
            categories: [Category(id: "food", name: "Food", colorHex: "#112233", kind: .spending, sortOrder: 1)],
            rules: [Rule(id: uuid("01"), matchKind: .merchantEquals, matchValue: "coffee shop", categoryID: "food")],
            merchantMap: [MerchantMapping(normalizedMerchant: "coffee shop", categoryID: "food", source: .user,
                                          confidence: .high, updatedAt: t0)],
            recurring: [BackupRecurring(itemID: "plaid-\(tag)",
                                        stream: RecurringStream(id: "rs-\(tag)", accountID: acct, merchant: "Coffee Shop",
                                                                cadence: .monthly, typicalCents: 500, lastDay: DayKey(2026, 12, 1), source: .local))],
            liabilities: [Liability(accountID: acct, aprPercent: Decimal(string: "19.99"), minPaymentCents: 2500)],
            securities: [Security(id: "sec-\(tag)", ticker: "TEST", name: "Test Fund")],
            holdings: [Holding(accountID: acct, securityID: "sec-\(tag)", quantity: Decimal(string: "1.2345")!, price: 10,
                               valueCents: 1000)],
            investmentTxns: [InvestmentTxn(id: "inv-\(tag)", accountID: acct, securityID: "sec-\(tag)", day: DayKey(2026, 12, 1),
                                           type: "buy", quantity: 1, price: 10, amountCents: 1000)],
            snapshots: [BalanceSnapshot(accountID: acct, day: DayKey(2026, 12, 1), balanceCents: 5000, source: .live)],
            manualAssets: [ManualAsset(id: uuid("02"), name: "Test Car", valueCents: 900_000, updatedAt: t0)],
            budgets: [BudgetPlan(month: MonthKey(year: 2026, month: 12), lines: ["food": 20_000], createdBy: .user)])
    }

    /// Sync starts from saves, and every save says where it came from. The person's edits to everything synced in the
    /// store (transactions, rules, budgets, manual assets, a bank linked or removed) start a send, and so do Recompute's
    /// own writes; what sync wrote from the other device (a merge, a restore from the recovery copy) never does; a plain
    /// read of the store saves nothing.
    @Test func savesSayWhereTheyCameFromAndOnlySyncsOwnStartNoSend() async throws {
        let store = try makeStore()
        let heard = OSAllocatedUnfairLock<[StoreSaveOrigin]>(initialState: [])
        await store.setOnSave { origin in heard.withLock { $0.append(origin) } }
        func take() -> [StoreSaveOrigin] { heard.withLock { h in defer { h = [] }; return h } }

        try await store.applySyncedPayload(fullPayload())
        #expect(take() == [.merge])
        _ = try await store.loadLedger()
        _ = try await store.loadNetWorthDays()
        _ = try await store.exportForSync(now: t0)
        #expect(take().isEmpty)

        try await store.setTransactionNote(id: "t1-a", note: "edited")
        try await store.setTransactionCategory(id: "t2-a", categoryID: "food", note: nil)
        try await store.upsertRule(Rule(id: uuid("03"), matchKind: .merchantContains, matchValue: "bakery", categoryID: "food"))
        try await store.saveBudget(BudgetPlan(month: MonthKey(year: 2026, month: 11), lines: ["food": 1_000], createdBy: .user))
        try await store.upsertManualAsset(ManualAsset(id: uuid("04"), name: "Test Boat", valueCents: 1_000, updatedAt: t0),
                                          day: DayKey(2026, 12, 2))
        try await store.upsertItem(Item(id: "plaid-b", institutionName: "Test Bank Two"))
        try await store.deleteItem(id: "plaid-b")
        #expect(take() == Array(repeating: .user, count: 7))

        _ = try await Recompute.run(store: store, today: DayKey(2026, 12, 3), now: t0)
        let recompute = take()
        #expect(recompute.contains(.recompute) && recompute.allSatisfy(\.startsASend))

        try await store.importPayload(fullPayload("b"), keepingLinked: [:], origin: .merge)
        #expect(take() == [.merge] && !StoreSaveOrigin.merge.startsASend)
        await store.setOnSave(nil)
        try await store.setTransactionNote(id: "t1-b", note: "unheard")
        #expect(take().isEmpty)
    }

    @Test func applyRoundTripsAnExportedPayload() async throws {
        let store = try makeStore()
        try await store.applySyncedPayload(fullPayload())
        var changed = try await store.exportPayload()
        #expect(sameData(changed, fullPayload()))

        changed.items[0].institutionName = "Renamed Bank"
        changed.accounts[0].name = "Everyday"
        changed.accounts[0].isHidden = true
        changed.transactions[0].note = "edited"
        changed.transactions.removeLast()
        changed.transactions.append(Transaction(id: "t-new", accountID: "acct-a", day: DayKey(2026, 12, 9), amountCents: 700, name: "Bakery"))
        changed.categories[0].name = "Eating Out"
        changed.rules[0].priority = 5
        changed.merchantMap[0].updatedAt = t0.addingTimeInterval(60.5)
        changed.manualAssets[0].valueCents = 800_000
        changed.manualAssets[0].updatedAt = t0.addingTimeInterval(61.25)
        changed.budgets[0].lines["food"] = 30_000
        changed.holdings[0].quantity = Decimal(string: "2.5")!
        changed.snapshots.append(BalanceSnapshot(accountID: "acct-a", day: DayKey(2026, 12, 2), balanceCents: 4000, source: .live))
        changed.liabilities = []

        try await store.applySyncedPayload(changed)
        let after = try await store.exportPayload()
        #expect(sameData(after, changed))
        #expect(after.transactions.count == 3)
        #expect(after.liabilities.isEmpty)
    }

    @Test func applyKeepsCursorsItIsGiven() async throws {
        let store = try makeStore()
        try await store.applySyncedPayload(fullPayload(cursor: "cursor-1"))
        var p = fullPayload(cursor: "cursor-2")
        p.items.append(Item(id: "plaid-b", institutionName: "Other Bank", transactionsCursor: "cursor-b"))
        try await store.applySyncedPayload(p)
        let items = try await store.exportPayload().items.sorted { $0.id < $1.id }
        #expect(items.map(\.transactionsCursor) == ["cursor-2", "cursor-b"])

        var cleared = p
        cleared.items[0].transactionsCursor = nil
        try await store.applySyncedPayload(cleared)
        #expect(try await store.exportPayload().items.first { $0.id == "plaid-a" }?.transactionsCursor == nil)
    }

    /// Net worth days are left alone, and so are history checks of accounts that stay. An account that goes takes its
    /// history checks with it.
    @Test func applyLeavesNetWorthDaysAndDropsHistoryChecksOfAccountsThatGo() async throws {
        let store = try makeStore()
        var p = fullPayload()
        p.netWorthDays = [NetWorthDay(day: DayKey(2026, 12, 1), totalCents: 10, cashCents: 10, investmentsCents: nil,
                                      investmentsSource: .none, approximate: false)]
        p.historyChecks = [HistoryCheckResult(accountID: "acct-a", day: DayKey(2026, 12, 1), knownCents: 1, rebuiltCents: 1,
                                              anchorSource: .live, checkedAt: t0)]
        try await store.importPayload(p)
        try await store.applySyncedPayload(fullPayload())
        #expect(try await store.exportPayload().historyChecks.count == 1)

        try await store.applySyncedPayload(fullPayload("b"))
        let after = try await store.exportPayload()
        #expect(after.netWorthDays.count == 1)
        #expect(after.historyChecks.isEmpty)
        #expect(after.accounts.map(\.id) == ["acct-b"])
    }

    /// The journal's digests cover what a synced write writes, so a store a merge reached matches the merged side
    /// exactly, even when the merge took out an item with history checks, and one it didn't reach matches the side
    /// from before. Neither needs the vote.
    @Test func recoveryKnowsTheStoreExactlyAfterAMergeThatRemovedAnItem() async throws {
        let store = try makeStore()
        var mine = fullPayload("a")
        mine.historyChecks = [HistoryCheckResult(accountID: "acct-a", day: DayKey(2026, 12, 1), knownCents: 1, rebuiltCents: 1,
                                                 anchorSource: .live, checkedAt: t0)]
        mine.netWorthDays = [NetWorthDay(day: DayKey(2026, 12, 1), totalCents: 10, cashCents: 10, investmentsCents: nil,
                                         investmentsSource: .none, approximate: false)]
        try await store.importPayload(mine)
        let local = try await store.exportPayload()

        var mac = DeviceSyncState(deviceID: "mac-1", role: .mac)
        mac.receivedItemIDs = ["plaid-a"]
        mac.peerDeviceID = "phone-1"
        mac.firstSyncAt = t0
        var phone = DeviceSyncState(deviceID: "phone-1", role: .phone)
        phone.recordRemoval(itemID: "plaid-a", now: t0.addingTimeInterval(60))
        let bundle = DeviceSyncBundle.make(payload: fullPayload("c"), state: phone, extras: [:], now: t0.addingTimeInterval(60))
        let outcome = DeviceSyncMerge.merge(local: SyncSide(payload: local, state: mac, extras: [:]), remote: bundle,
                                            now: t0.addingTimeInterval(120))
        #expect(outcome.changed)
        #expect(!outcome.payload.items.contains { $0.id == "plaid-a" })
        // The digests the merge worked out are the ones recovery works out from a payload.
        #expect(outcome.storeBefore == DeviceSyncMerge.digest(local))
        #expect(outcome.storeAfter == DeviceSyncMerge.digest(outcome.payload))

        // No item or stamp evidence: only the digests can decide.
        let journal = DeviceSyncJournal(before: mac, after: outcome.state, extrasBefore: [:], extrasAfter: [:],
                                        addedItems: [], removedItems: [],
                                        storeBefore: outcome.storeBefore, storeAfter: outcome.storeAfter)
        #expect(DeviceSyncApply.storeMatches(journal, payload: try await store.exportPayload()) == false)
        try await store.applySyncedPayload(outcome.payload)
        #expect(DeviceSyncApply.storeMatches(journal, payload: try await store.exportPayload()) == true)
    }

    @Test func applyIsOneSave() async throws {
        let store = try makeStore()
        try await store.applySyncedPayload(fullPayload())
        let counter = Counter()
        await store.setBeforeSaveHook { counter.bump() }
        var p = fullPayload("b")
        p.transactions[0].note = "x"
        try await store.applySyncedPayload(p)
        #expect(counter.value == 1)
    }

    @Test func syncedApplyNeverOverwritesALaterEdit() async throws {
        let store = try makeStore()
        try await store.applySyncedPayload(fullPayload())
        let (exported, token) = try await store.exportForSync(now: t0)
        #expect(sameData(exported, fullPayload()))

        // Nothing saved since the export: the merged payload goes in.
        var merged = exported
        merged.transactions[try #require(merged.transactions.firstIndex { $0.id == "t1-a" })].note = "from the other device"
        #expect(try await store.applySyncedPayload(merged, ifUnchangedSince: token))
        #expect(try await store.exportPayload().transactions.first { $0.id == "t1-a" }?.note == "from the other device")

        // An edit saved while a merge was being worked out: the merge is refused and the edit stays.
        let (again, later) = try await store.exportForSync(now: t0)
        try await store.setTransactionNote(id: "t2-a", note: "typed meanwhile")
        var stale = again
        stale.transactions[try #require(stale.transactions.firstIndex { $0.id == "t1-a" })].note = "older merge"
        #expect(try await store.applySyncedPayload(stale, ifUnchangedSince: later) == false)
        let after = try await store.exportPayload()
        #expect(after.transactions.first { $0.id == "t2-a" }?.note == "typed meanwhile")
        #expect(after.transactions.first { $0.id == "t1-a" }?.note == "from the other device")

        // A fresh export picks the edit up, and that merge goes in.
        let (fresh, current) = try await store.exportForSync(now: t0)
        #expect(fresh.transactions.first { $0.id == "t2-a" }?.note == "typed meanwhile")
        #expect(try await store.applySyncedPayload(fresh, ifUnchangedSince: current))
    }

    @Test func storeRoundTripMakesNoNewStamps() async throws {
        func side(_ p: BackupPayload, role: DeviceRole, id: String) -> SyncSide {
            var s = SyncSide(payload: p, state: DeviceSyncState(deviceID: id, role: role), extras: [:])
            s.state.stamps.observe(EditKeys.extract(p), parents: EditKeys.parents(p), deviceID: id, now: t0, baseline: true)
            return s
        }
        let phone = side(fullPayload("a"), role: .phone, id: "phone-1")
        var macPayload = fullPayload("b")
        macPayload.merchantMap = [MerchantMapping(normalizedMerchant: "bakery", categoryID: "food", source: .user,
                                                  updatedAt: t0.addingTimeInterval(5.75))]
        let mac = side(macPayload, role: .mac, id: "mac-1")
        let bundle = DeviceSyncBundle.make(payload: phone.payload, state: phone.state, extras: phone.extras, now: t0)

        let outcome = DeviceSyncMerge.merge(local: mac, remote: bundle, now: t0.addingTimeInterval(100))
        let store = try makeStore()
        try await store.applySyncedPayload(outcome.payload)
        let exported = try await store.exportPayload()
        #expect(sameData(exported, outcome.payload))

        var book = outcome.state.stamps
        let before = book.stamps
        book.observe(EditKeys.extract(exported).merging(outcome.extras) { a, _ in a }, parents: EditKeys.parents(exported),
                     deviceID: "mac-1", now: t0.addingTimeInterval(200), baseline: false)
        #expect(book.stamps == before)
    }

    @Test func firstSyncKeepsAnUndoCopy() async throws {
        let store = try makeStore()
        try await store.applySyncedPayload(fullPayload("a", cursor: "cursor-keep"))
        let original = try await store.exportPayload()
        var state = DeviceSyncState(deviceID: "mac-1", role: .mac)
        state.stamps.observe(EditKeys.extract(original), parents: EditKeys.parents(original), deviceID: "mac-1", now: t0, baseline: true)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("undo-\(UUID().uuidString).copy")
        defer { DeviceSyncUndo.delete(at: url) }
        try DeviceSyncUndo.save(UndoCopy(payload: original, extras: ["settings/x": Data([1, 2])], state: state, savedAt: t0), to: url)
        let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)

        let remote = fullPayload("b")
        let phoneState = DeviceSyncState(deviceID: "phone-1", role: .phone)
        let bundle = DeviceSyncBundle.make(payload: remote, state: phoneState, extras: [:], now: t0)
        let outcome = DeviceSyncMerge.merge(local: SyncSide(payload: original, state: state, extras: [:]), remote: bundle, now: t0)
        try await store.applySyncedPayload(outcome.payload)
        #expect(!sameData(try await store.exportPayload(), original))

        let copy = try #require(DeviceSyncUndo.load(from: url))
        #expect(copy.extras["settings/x"] == Data([1, 2]))
        #expect(copy.state.deviceID == "mac-1")
        try await store.applySyncedPayload(copy.payload)
        let restored = try await store.exportPayload()
        #expect(DeviceSyncMerge.fingerprint(restored) == DeviceSyncMerge.fingerprint(original))
        #expect(restored.items.first { $0.id == "plaid-a" }?.transactionsCursor == "cursor-keep")

        #expect(!DeviceSyncUndo.isExpired(copy, now: t0.addingTimeInterval(6 * 86_400)))
        #expect(DeviceSyncUndo.isExpired(copy, now: t0.addingTimeInterval(8 * 86_400)))
        DeviceSyncUndo.delete(at: url)
        #expect(DeviceSyncUndo.load(from: url) == nil)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}
