import Foundation
import Testing
@testable import MoneyCore

struct InjectedFailure: Error {}

@Suite("StoreActor")
struct StoreActorTests {
    @Test func bootstrapSeedsOnce() async throws {
        let s = try StoreFx.makeStore()
        try await s.bootstrap()
        try await s.bootstrap()
        let l = try await s.loadLedger()
        #expect(l.categories == Category.seed.sorted { ($0.sortOrder, $0.id.rawValue) < ($1.sortOrder, $1.id.rawValue) })
    }

    @Test func upsertAccountsKeepsUserFields() async throws {
        let s = try await StoreFx.seeded()
        try await s.updateAccountSettings(id: "acc1", includeInNetWorth: false, isHidden: true)
        try await s.updateAccountHistory(id: "acc1", pending: .yes, status: .drift, reliableFrom: DayKey(2025, 6, 1))
        var fresh = StoreFx.account
        fresh.currentCents = 999
        fresh.includeInNetWorth = true; fresh.isHidden = false
        fresh.currentIncludesPending = .unknown; fresh.historyStatus = .unchecked; fresh.historyReliableFrom = nil
        try await s.upsertAccounts([fresh])
        let a = try #require(try await s.loadLedger().accounts.first)
        #expect(a.currentCents == 999)
        #expect(a.includeInNetWorth == false && a.isHidden == true)
        #expect(a.currentIncludesPending == .yes && a.historyStatus == .drift && a.historyReliableFrom == DayKey(2025, 6, 1))
    }

    /// One claim per item: a second is refused with the holder's mode, other items aren't held, and an ended claim frees
    /// the item.
    @Test func itemSyncClaimNamesTheSyncHoldingIt() async throws {
        let s = try StoreFx.makeStore()
        #expect(await s.beginItemSync("a", mode: .light) == nil)
        #expect(await s.beginItemSync("a", mode: .full) == .light)
        #expect(await s.beginItemSync("a", mode: .rebuild) == .light)
        #expect(await s.beginItemSync("b", mode: .full) == nil)
        await s.endItemSync("a")
        #expect(await s.beginItemSync("a", mode: .full) == nil)
        #expect(await s.beginItemSync("a", mode: .light) == .full)
    }

    @Test func syncAppliesRowsAndCursorTogether() async throws {
        let s = try await StoreFx.seeded()
        try await s.applyTransactionSync(itemID: "item1", added: [StoreFx.txn("a"), StoreFx.txn("b")], modified: [], removedIDs: [], nextCursor: "c1")
        var l = try await s.loadLedger()
        #expect(l.transactions.count == 2)
        #expect(l.items[0].transactionsCursor == "c1")
        try await s.applyTransactionSync(itemID: "item1", added: [], modified: [], removedIDs: ["a"], nextCursor: "c2")
        l = try await s.loadLedger()
        #expect(l.transactions.map(\.id) == ["b"])
        #expect(l.items[0].transactionsCursor == "c2")
    }

    @Test func syncFailureRollsBackRowsAndCursor() async throws {
        let s = try await StoreFx.seeded()
        try await s.applyTransactionSync(itemID: "item1", added: [StoreFx.txn("keep")], modified: [], removedIDs: [], nextCursor: "c1")
        await s.setBeforeSaveHook { throw InjectedFailure() }
        await #expect(throws: InjectedFailure.self) {
            try await s.applyTransactionSync(itemID: "item1", added: [StoreFx.txn("new")], modified: [],
                                             removedIDs: ["keep"], nextCursor: "c9")
        }
        await s.setBeforeSaveHook(nil)
        let l = try await s.loadLedger()
        #expect(l.transactions.map(\.id) == ["keep"])
        #expect(l.items[0].transactionsCursor == "c1")
    }

    @Test func syncUnknownItemThrowsAndSavesNothing() async throws {
        let s = try await StoreFx.seeded()
        await #expect(throws: StoreError.self) {
            try await s.applyTransactionSync(itemID: "nope", added: [StoreFx.txn("x")], modified: [], removedIDs: [], nextCursor: "c")
        }
        #expect(try await s.loadLedger().transactions.isEmpty)
    }

    @Test func pendingToPostedCarriesUserData() async throws {
        let s = try await StoreFx.seeded()
        try await s.applyTransactionSync(itemID: "item1", added: [StoreFx.txn("pend", pending: true)], modified: [], removedIDs: [], nextCursor: "c1")
        try await s.setTransactionCategory(id: "pend", categoryID: .groceries, note: "weekly shop")
        // Posted row arrives; Plaid also removes the pending row in the same batch.
        try await s.applyTransactionSync(itemID: "item1", added: [StoreFx.txn("post", pendingID: "pend")], modified: [],
                                         removedIDs: ["pend"], nextCursor: "c2")
        let t = try #require(try await s.loadLedger().transactions.first)
        #expect(try await s.loadLedger().transactions.count == 1)
        #expect(t.id == "post" && t.categoryID == .groceries && t.userCategoryID == .groceries)
        #expect(t.categorySource == .user && t.note == "weekly shop")
    }

    @Test func pendingRowDeletedWhenPlaidDidNotRemoveIt() async throws {
        let s = try await StoreFx.seeded()
        try await s.applyTransactionSync(itemID: "item1", added: [StoreFx.txn("pend", pending: true)], modified: [], removedIDs: [], nextCursor: "c1")
        try await s.applyTransactionSync(itemID: "item1", added: [StoreFx.txn("post", pendingID: "pend")], modified: [], removedIDs: [], nextCursor: "c2")
        #expect(try await s.loadLedger().transactions.map(\.id) == ["post"])
    }

    @Test func modifiedKeepsUserOwnedFields() async throws {
        let s = try await StoreFx.seeded()
        try await s.applyTransactionSync(itemID: "item1", added: [StoreFx.txn("t")], modified: [], removedIDs: [], nextCursor: "c1")
        try await s.setTransactionCategory(id: "t", categoryID: .gifts, note: "for mom")
        var m = StoreFx.txn("t", cents: 2000)
        m.name = "Renamed"
        try await s.applyTransactionSync(itemID: "item1", added: [], modified: [m], removedIDs: [], nextCursor: "c2")
        let t = try #require(try await s.loadLedger().transactions.first)
        #expect(t.amountCents == 2000 && t.name == "Renamed")
        #expect(t.userCategoryID == .gifts && t.categoryID == .gifts && t.categorySource == .user && t.note == "for mom")
    }

    @Test func categorizationWritesWhatItIsGiven() async throws {
        let s = try await StoreFx.seeded()
        try await s.applyTransactionSync(itemID: "item1", added: [StoreFx.txn("p")], modified: [], removedIDs: [], nextCursor: "c")
        try await s.applyCategorization(["p": (.dining, .rule), "gone": (.dining, .rule)], ifHandSetIs: nil)
        let t = try #require(try await s.loadLedger().transactions.first)
        #expect(t.categoryID == .dining && t.categorySource == .rule && t.userCategoryID == nil)
    }

    /// A row whose hand-set category changed after the results were worked out keeps the edit; the others are written,
    /// a hand-set one included when it's still the one read.
    @Test func categorizationSkipsRowsEditedSinceTheRead() async throws {
        let s = try await StoreFx.seeded()
        let rows = ["new", "set", "cleared", "same"].map { StoreFx.txn($0) }
        try await s.applyTransactionSync(itemID: "item1", added: rows, modified: [], removedIDs: [], nextCursor: "c")
        for id in ["cleared", "same"] { try await s.setTransactionCategory(id: id, categoryID: .gifts, note: nil) }
        let read = ["cleared": CategoryID.gifts, "same": .gifts]   // what a recompute read, before the edits below
        try await s.setTransactionCategory(id: "set", categoryID: .groceries, note: nil)
        try await s.setTransactionCategory(id: "cleared", categoryID: nil, note: nil)
        try await s.applyCategorization(["new": (.dining, .rule), "set": (.dining, .rule), "cleared": (.gifts, .user),
                                         "same": (.travel, .rule)], ifHandSetIs: read)
        let byID = Dictionary(uniqueKeysWithValues: try await s.loadLedger().transactions.map { ($0.id, $0) })
        #expect(byID["new"]?.categoryID == .dining && byID["new"]?.categorySource == .rule)
        #expect(byID["set"]?.categoryID == .groceries && byID["set"]?.categorySource == .user)
        #expect(byID["cleared"]?.categoryID == nil && byID["cleared"]?.userCategoryID == nil)
        #expect(byID["same"]?.categoryID == .travel && byID["same"]?.userCategoryID == .gifts)
    }

    /// `Recompute` hands the store the hand-set categories it read, so edits that land between its read and its write
    /// are kept: one set by hand, one cleared.
    @Test func recomputeKeepsEditsMadeAfterItRead() async throws {
        let s = try await StoreFx.seeded()
        try await s.applyTransactionSync(itemID: "item1", added: ["set", "cleared"].map { StoreFx.txn($0) }, modified: [],
                                         removedIDs: [], nextCursor: "c")
        try await s.setTransactionCategory(id: "cleared", categoryID: .gifts, note: nil)
        try await s.applyCategorization(["cleared": (.travel, .rule)], ifHandSetIs: nil)   // shown apart from its hand-set one
        let store = EditedBeforeCategorizing(base: s) { s in
            try await s.setTransactionCategory(id: "set", categoryID: .groceries, note: nil)
            try await s.setTransactionCategory(id: "cleared", categoryID: nil, note: nil)
        }
        let (_, summary) = try await Recompute.run(store: store, today: DayKey(2026, 3, 15), now: Date(timeIntervalSince1970: 0))
        #expect(summary.categorized == 2)
        let byID = Dictionary(uniqueKeysWithValues: try await s.loadLedger().transactions.map { ($0.id, $0) })
        #expect(byID["set"]?.categoryID == .groceries && byID["set"]?.categorySource == .user)
        #expect(byID["cleared"]?.categoryID == nil && byID["cleared"]?.categorySource == CategorySource.none)
    }

    @Test func noteEditKeepsCategoryAndCanClear() async throws {
        let s = try await StoreFx.seeded()
        try await s.applyTransactionSync(itemID: "item1", added: [StoreFx.txn("n")], modified: [], removedIDs: [], nextCursor: "c")
        try await s.applyCategorization(["n": (.dining, .rule)], ifHandSetIs: nil)
        try await s.setTransactionNote(id: "n", note: "with Sam")
        var t = try #require(try await s.loadLedger().transactions.first)
        #expect(t.note == "with Sam" && t.categoryID == .dining && t.categorySource == .rule && t.userCategoryID == nil)
        try await s.setTransactionNote(id: "n", note: "")
        t = try #require(try await s.loadLedger().transactions.first)
        #expect(t.note == nil && t.categorySource == .rule)
    }

    @Test func transferPairsAndDuplicatesReplace() async throws {
        let s = try await StoreFx.seeded()
        try await s.applyTransactionSync(itemID: "item1", added: [StoreFx.txn("a"), StoreFx.txn("b"), StoreFx.txn("c")], modified: [], removedIDs: [], nextCursor: "c")
        try await s.setTransferPairs(["a": "b", "b": "a"])
        try await s.setPossibleDuplicates(["c"])
        try await s.setTransferPairs(["a": "c", "c": "a"])
        let by = Dictionary(uniqueKeysWithValues: try await s.loadLedger().transactions.map { ($0.id, $0) })
        #expect(by["a"]?.transferPairID == "c" && by["b"]?.transferPairID == nil && by["c"]?.possibleDuplicate == true)
    }

    @Test func snapshotsUniquePerAccountDay() async throws {
        let s = try await StoreFx.seeded()
        let d = DayKey(2026, 3, 1)
        try await s.upsertSnapshots([BalanceSnapshot(accountID: "acc1", day: d, balanceCents: 1, source: .live)])
        try await s.upsertSnapshots([BalanceSnapshot(accountID: "acc1", day: d, balanceCents: 2, source: .rebuilt),
                                     BalanceSnapshot(accountID: "acc1", day: d.adding(days: 1), balanceCents: 3, source: .live)])
        let snaps = try await s.loadLedger().snapshots
        #expect(snaps.count == 2)
        #expect(snaps.first { $0.day == d }?.balanceCents == 2)
    }

    @Test func manualAssetCreatesSnapshotAndDeleteRemovesIt() async throws {
        let s = try await StoreFx.seeded()
        var asset = ManualAsset(name: "Car", valueCents: 500_000, updatedAt: Date(timeIntervalSince1970: 1))
        let d = DayKey(2026, 3, 1)
        try await s.upsertManualAsset(asset, day: d)
        asset.valueCents = 450_000
        try await s.upsertManualAsset(asset, day: d)
        var l = try await s.loadLedger()
        #expect(l.manualAssets == [asset])
        #expect(l.snapshots == [BalanceSnapshot(accountID: asset.snapshotAccountID, day: d, balanceCents: 450_000, source: .live)])
        try await s.deleteManualAsset(id: asset.id)
        l = try await s.loadLedger()
        #expect(l.manualAssets.isEmpty && l.snapshots.isEmpty)
    }

    @Test func datedManualValuesAddMoveDelete() async throws {
        let s = try await StoreFx.seeded()
        let asset = ManualAsset(name: "Cash", valueCents: 200_000, updatedAt: Date(timeIntervalSince1970: 1))
        let jan = DayKey(2026, 1, 10), mar = DayKey(2026, 3, 4), feb = DayKey(2026, 2, 1)
        try await s.upsertManualAsset(asset, day: jan)
        try await s.setManualAssetValue(id: asset.id, day: mar, valueCents: 300_000, replacing: nil)
        var l = try await s.loadLedger()
        var a = try #require(l.manualAssets.first)
        #expect(a.valueCents == 300_000 && a.updatedAt > Date(timeIntervalSince1970: 1_000))
        #expect(l.manualValues(a).map(\.day) == [jan, mar])

        // Moving the latest value before the other makes the other current.
        try await s.setManualAssetValue(id: asset.id, day: feb, valueCents: 300_000, replacing: mar)
        l = try await s.loadLedger()
        a = try #require(l.manualAssets.first)
        #expect(l.manualValues(a).map(\.day) == [jan, feb])
        #expect(a.valueCents == 300_000)
        // Moving the latest value earlier and changing its amount in one edit.
        try await s.setManualAssetValue(id: asset.id, day: mar, valueCents: 300_000, replacing: feb)
        try await s.setManualAssetValue(id: asset.id, day: feb, valueCents: 350_000, replacing: mar)
        l = try await s.loadLedger()
        #expect(l.manualAssets.first?.valueCents == 350_000)
        #expect(l.manualValues(try #require(l.manualAssets.first)).map(\.day) == [jan, feb])
        try await s.setManualAssetValue(id: asset.id, day: feb, valueCents: 300_000, replacing: nil)
        try await s.setManualAssetValue(id: asset.id, day: jan, valueCents: 250_000, replacing: jan)
        l = try await s.loadLedger()
        #expect(l.manualValues(try #require(l.manualAssets.first)).map(\.balanceCents) == [250_000, 300_000])

        // Deleting the latest value falls back to the one before; the last one can't go.
        try await s.deleteManualAssetValue(id: asset.id, day: feb)
        l = try await s.loadLedger()
        #expect(l.manualAssets.first?.valueCents == 250_000)
        await #expect(throws: StoreError.lastValue) { try await s.deleteManualAssetValue(id: asset.id, day: jan) }
        #expect(try await s.loadLedger().manualValues(asset).count == 1)
    }

    @Test func renamingManualAssetWritesNoValue() async throws {
        let s = try await StoreFx.seeded()
        let asset = ManualAsset(name: "Cash", valueCents: 100, updatedAt: Date(timeIntervalSince1970: 1))
        try await s.upsertManualAsset(asset, day: DayKey(2026, 1, 10))
        try await s.updateManualAsset(id: asset.id, name: "Wallet", includeInNetWorth: false)
        let l = try await s.loadLedger()
        #expect(l.manualAssets.first?.name == "Wallet" && l.manualAssets.first?.includeInNetWorth == false)
        #expect(l.manualValues(asset).count == 1)
        await #expect(throws: StoreError.self) { try await s.updateManualAsset(id: UUID(), name: "x", includeInNetWorth: nil) }
    }

    @Test func holdingsReplaceAndLiabilitiesUpsert() async throws {
        let s = try await StoreFx.seeded()
        let sec = Security(id: "sec1", ticker: "VTI", name: "VTI")
        let h1 = Holding(accountID: "acc1", securityID: "sec1", quantity: 1, price: 2, valueCents: 200)
        try await s.replaceHoldings(accountIDs: ["acc1"], holdings: [h1], securities: [sec])
        let h2 = Holding(accountID: "acc1", securityID: "sec1", quantity: 3, price: 2, valueCents: 600)
        try await s.replaceHoldings(accountIDs: ["acc1"], holdings: [h2], securities: [sec])
        try await s.upsertLiabilities([Liability(accountID: "acc1", minPaymentCents: 1)])
        try await s.upsertLiabilities([Liability(accountID: "acc1", minPaymentCents: 2)])
        let l = try await s.loadLedger()
        #expect(l.holdings == [h2] && l.securities == [sec])
        #expect(l.liabilities.map(\.minPaymentCents) == [2])
    }

    @Test func recurringReplaceAndRulesAndBudget() async throws {
        let s = try await StoreFx.seeded()
        let r1 = RecurringStream(id: "r1", merchant: "A", cadence: .monthly, typicalCents: 1, lastDay: DayKey(2026, 1, 1), source: .local)
        let r2 = RecurringStream(id: "r2", merchant: "B", cadence: .weekly, typicalCents: 2, lastDay: DayKey(2026, 1, 2), source: .plaid)
        try await s.replaceRecurring(itemID: "item1", streams: [r1])
        try await s.replaceRecurring(itemID: "item1", streams: [r2])
        let rule = Rule(matchKind: .merchantEquals, matchValue: "cafe", categoryID: .dining)
        try await s.upsertRule(rule)
        try await s.upsertRule(rule)
        let plan = BudgetPlan(month: MonthKey(year: 2026, month: 3), lines: [.dining: 100], createdBy: .user)
        try await s.saveBudget(plan)
        try await s.saveBudget(plan)
        var l = try await s.loadLedger()
        #expect(l.recurring == [r2] && l.rules == [rule] && l.budgets == [plan])
        try await s.deleteRule(id: rule.id)
        l = try await s.loadLedger()
        #expect(l.rules.isEmpty)
    }

    @Test func netWorthDaysReplaceAndHistoryChecks() async throws {
        let s = try await StoreFx.seeded()
        let d1 = NetWorthDay(day: DayKey(2026, 1, 1), totalCents: 1, cashCents: 1, investmentsCents: nil, investmentsSource: .none)
        let d2 = NetWorthDay(day: DayKey(2026, 1, 2), totalCents: 2, cashCents: 2, investmentsCents: nil, investmentsSource: .none)
        try await s.replaceNetWorthDays([d1])
        try await s.replaceNetWorthDays([d2, d1])
        #expect(try await s.loadNetWorthDays() == [d1, d2])
        let c = HistoryCheckResult(accountID: "acc1", day: DayKey(2026, 1, 1), knownCents: 1, rebuiltCents: 2, anchorSource: .live, checkedAt: .init(timeIntervalSince1970: 1))
        try await s.saveHistoryChecks([c])
        try await s.saveHistoryChecks([c])
        #expect(try await s.loadLedger().historyChecks == [c])
    }

    @Test func ledgerLoadAndCategoryEdit() async throws {
        let s = try await StoreFx.seeded()
        let ts = [StoreFx.txn("a", day: DayKey(2026, 3, 1)), StoreFx.txn("b", day: DayKey(2026, 3, 15)), StoreFx.txn("c", day: DayKey(2026, 4, 1))]
        try await s.applyTransactionSync(itemID: "item1", added: ts, modified: [], removedIDs: [], nextCursor: "c")
        let r = try await s.loadLedger().transactions.filter { $0.day <= DayKey(2026, 3, 31) }
        #expect(Set(r.map(\.id)) == ["a", "b"])
        let cats = Array(Category.seed.prefix(3))
        try await s.setCategories(cats)
        #expect(try await s.loadLedger().categories == cats)
    }

    @Test func deleteItemCascadesAndDeleteAllEmpties() async throws {
        let s = try await StoreFx.seeded()
        try await s.applyTransactionSync(itemID: "item1", added: [StoreFx.txn("a")], modified: [], removedIDs: [], nextCursor: "c")
        try await s.upsertSnapshots([BalanceSnapshot(accountID: "acc1", day: DayKey(2026, 1, 1), balanceCents: 1, source: .live)])
        try await s.deleteItem(id: "item1")
        var l = try await s.loadLedger()
        #expect(l.items.isEmpty && l.accounts.isEmpty && l.transactions.isEmpty && l.snapshots.isEmpty)
        try await s.upsertItem(StoreFx.item)
        try await s.upsertManualAsset(ManualAsset(name: "x", valueCents: 1, updatedAt: .now), day: DayKey(2026, 1, 1))
        try await s.deleteAll()
        l = try await s.loadLedger()
        #expect(l.items.isEmpty && l.categories.isEmpty && l.manualAssets.isEmpty && l.snapshots.isEmpty)
    }

    @Test func tenThousandTransactionsLoadQuickly() async throws {
        let s = try await StoreFx.seeded()
        let rows = (0..<10_000).map { i in StoreFx.txn("t\(i)", day: DayKey(2024, 1, 1).adding(days: i % 700), cents: Int64(i)) }
        for chunk in stride(from: 0, to: rows.count, by: 2_000) {
            try await s.applyTransactionSync(itemID: "item1", added: Array(rows[chunk..<chunk + 2_000]), modified: [], removedIDs: [], nextCursor: "c\(chunk)")
        }
        // Timed alone: the seeded sync simulations wait while it holds every slot, as in the DeviceSync budget test.
        await SimSlots.shared.enterAll()
        // Released even if the load throws: the simulations have no time limit and would wait for the slots forever.
        defer { Task { await SimSlots.shared.leaveAll() } }
        let start = ContinuousClock.now
        let l = try await s.loadLedger()
        let elapsed = ContinuousClock.now - start
        #expect(l.transactions.count == 10_000)
        #expect(l.transactions.first!.day >= l.transactions.last!.day)
        #expect(elapsed < .seconds(1), "load took \(elapsed)")
    }
}

/// The store, with `edit` run just before the pipeline's categories are written: a person's edit landing after
/// `Recompute` read the ledger.
private struct EditedBeforeCategorizing: LedgerStore, SyncStore {
    let base: StoreActor
    let edit: @Sendable (StoreActor) async throws -> Void

    func applyCategorization(_ results: [String: (CategoryID, CategorySource)], ifHandSetIs handSet: [String: CategoryID]?) async throws {
        try await edit(base)
        try await base.applyCategorization(results, ifHandSetIs: handSet)
    }

    func loadLedger() async throws -> Ledger { try await base.loadLedger() }
    func setTransactionCategory(id: String, categoryID: CategoryID?, note: String?) async throws {
        try await base.setTransactionCategory(id: id, categoryID: categoryID, note: note)
    }
    func setTransactionNote(id: String, note: String) async throws { try await base.setTransactionNote(id: id, note: note) }
    func setTransferPairs(_ pairs: [String: String]) async throws { try await base.setTransferPairs(pairs) }
    func setPossibleDuplicates(_ ids: Set<String>) async throws { try await base.setPossibleDuplicates(ids) }
    func upsertRule(_ rule: Rule) async throws { try await base.upsertRule(rule) }
    func deleteRule(id: UUID) async throws { try await base.deleteRule(id: id) }
    func upsertMerchantMappings(_ mappings: [MerchantMapping]) async throws { try await base.upsertMerchantMappings(mappings) }
    func updateAccountSettings(id: String, includeInNetWorth: Bool?, isHidden: Bool?) async throws {
        try await base.updateAccountSettings(id: id, includeInNetWorth: includeInNetWorth, isHidden: isHidden)
    }
    func updateAccountHistory(id: String, pending: PendingInclusion, status: HistoryStatus, reliableFrom: DayKey?) async throws {
        try await base.updateAccountHistory(id: id, pending: pending, status: status, reliableFrom: reliableFrom)
    }
    func saveHistoryChecks(_ checks: [HistoryCheckResult]) async throws { try await base.saveHistoryChecks(checks) }
    func replaceHistoryChecks(_ checks: [HistoryCheckResult], forAccounts accountIDs: Set<String>) async throws {
        try await base.replaceHistoryChecks(checks, forAccounts: accountIDs)
    }
    func deleteStatementSnapshot(accountID: String, day: DayKey) async throws {
        try await base.deleteStatementSnapshot(accountID: accountID, day: day)
    }
    func upsertManualAsset(_ asset: ManualAsset, day: DayKey) async throws { try await base.upsertManualAsset(asset, day: day) }
    func deleteManualAsset(id: UUID) async throws { try await base.deleteManualAsset(id: id) }
    func setManualAssetValue(id: UUID, day: DayKey, valueCents: Cents, replacing oldDay: DayKey?) async throws {
        try await base.setManualAssetValue(id: id, day: day, valueCents: valueCents, replacing: oldDay)
    }
    func deleteManualAssetValue(id: UUID, day: DayKey) async throws { try await base.deleteManualAssetValue(id: id, day: day) }
    func updateManualAsset(id: UUID, name: String?, includeInNetWorth: Bool?) async throws {
        try await base.updateManualAsset(id: id, name: name, includeInNetWorth: includeInNetWorth)
    }
    func saveBudget(_ plan: BudgetPlan) async throws { try await base.saveBudget(plan) }
    func replaceNetWorthDays(_ days: [NetWorthDay]) async throws { try await base.replaceNetWorthDays(days) }
    func loadNetWorthDays() async throws -> [NetWorthDay] { try await base.loadNetWorthDays() }
    func deleteAll() async throws { try await base.deleteAll() }

    func beginItemSync(_ itemID: String, mode: SyncMode) async -> SyncMode? { await base.beginItemSync(itemID, mode: mode) }
    func endItemSync(_ itemID: String) async { await base.endItemSync(itemID) }
    func loadItems() async throws -> [Item] { try await base.loadItems() }
    func upsertItem(_ item: Item) async throws { try await base.upsertItem(item) }
    func deleteItem(id: String) async throws { try await base.deleteItem(id: id) }
    func upsertAccounts(_ accounts: [Account]) async throws { try await base.upsertAccounts(accounts) }
    func applyTransactionSync(itemID: String, added: [Transaction], modified: [Transaction], removedIDs: [String],
                              nextCursor: String) async throws {
        try await base.applyTransactionSync(itemID: itemID, added: added, modified: modified, removedIDs: removedIDs,
                                            nextCursor: nextCursor)
    }
    func replaceTransactionHistory(itemID: String, added: [Transaction], modified: [Transaction], removedIDs: [String],
                                   nextCursor: String, onlyAccounts: Set<String>?) async throws {
        try await base.replaceTransactionHistory(itemID: itemID, added: added, modified: modified, removedIDs: removedIDs,
                                                 nextCursor: nextCursor, onlyAccounts: onlyAccounts)
    }
    func replaceRecurring(itemID: String, streams: [RecurringStream]) async throws {
        try await base.replaceRecurring(itemID: itemID, streams: streams)
    }
    func upsertLiabilities(_ liabilities: [Liability]) async throws { try await base.upsertLiabilities(liabilities) }
    func replaceHoldings(accountIDs: [String], holdings: [Holding], securities: [Security]) async throws {
        try await base.replaceHoldings(accountIDs: accountIDs, holdings: holdings, securities: securities)
    }
    func replaceInvestmentTxns(accountIDs: [String], from: DayKey, through: DayKey, txns: [InvestmentTxn]) async throws {
        try await base.replaceInvestmentTxns(accountIDs: accountIDs, from: from, through: through, txns: txns)
    }
    func upsertSnapshots(_ snapshots: [BalanceSnapshot]) async throws { try await base.upsertSnapshots(snapshots) }
}
