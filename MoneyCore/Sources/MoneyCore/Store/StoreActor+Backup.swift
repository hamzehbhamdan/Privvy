import Foundation
import SwiftData

extension StoreActor {
    public static let relinkErrorCode = "RELINK_AFTER_IMPORT"

    public func exportPayload(now: Date = Date()) throws -> BackupPayload {
        let l = try loadLedger()
        let streams = try modelContext.fetch(FetchDescriptor<RecurringStreamModel>(sortBy: [SortDescriptor(\.id)]))
            .map { BackupRecurring(itemID: $0.itemID, stream: $0.domain) }
        return BackupPayload(exportedAt: now, items: l.items, accounts: l.accounts, transactions: l.transactions,
                             categories: l.categories, rules: l.rules, merchantMap: l.merchantMap, recurring: streams,
                             liabilities: l.liabilities, securities: l.securities, holdings: l.holdings,
                             investmentTxns: l.investmentTxns, snapshots: l.snapshots, manualAssets: l.manualAssets,
                             budgets: l.budgets, historyChecks: l.historyChecks, netWorthDays: try loadNetWorthDays())
    }

    /// Replaces everything with the payload. Backups hold no tokens, so every Plaid item is marked `.loginRequired`
    /// with `lastErrorCode == "RELINK_AFTER_IMPORT"` and its sync cursor is cleared (a relink starts a fresh sync).
    public func importPayload(_ p: BackupPayload) throws {
        try importPayload(p, keepingLinked: [:])
    }

    /// Replaces everything with the payload, as `importPayload(_:)` does, except for the Plaid items whose IDs are keys
    /// of `cursors`: their tokens are already in the vault (a restore with the recovery key), so each keeps the status
    /// and error code the payload gives it, gets no `RELINK_AFTER_IMPORT`, and takes its cursor from `cursors`. A nil
    /// cursor starts a fresh fetch. Every other Plaid item is marked to relink, as from a backup; an imported (statement)
    /// item is never kept linked, since it never syncs. One save: if it fails, the store is left as it was.
    public func importPayload(_ p: BackupPayload, keepingLinked cursors: [String: String?]) throws {
        try write {
            try deleteEveryRowInContext()
            for var i in p.items {
                if !i.isImported, let kept = cursors[i.id] {
                    i.transactionsCursor = kept
                } else {
                    // Imported (statement) items never sync, so they have nothing to relink.
                    if !i.isImported {
                        i.status = .loginRequired
                        i.lastErrorCode = Self.relinkErrorCode
                    }
                    i.transactionsCursor = nil
                }
                modelContext.insert(ItemModel(from: i))
            }
            for a in p.accounts { modelContext.insert(AccountModel(from: a)) }
            for t in p.transactions { modelContext.insert(TxnModel(from: t)) }
            for c in (p.categories.isEmpty ? Category.seed : p.categories) { modelContext.insert(CategoryModel(from: c)) }
            for r in p.rules { modelContext.insert(RuleModel(from: r)) }
            for m in p.merchantMap { modelContext.insert(MerchantMapModel(from: m)) }
            for r in p.recurring { modelContext.insert(RecurringStreamModel(from: r.stream, itemID: r.itemID)) }
            for l in p.liabilities { modelContext.insert(LiabilityModel(from: l)) }
            for s in p.securities { modelContext.insert(SecurityModel(from: s)) }
            var holdingKeys = Set<String>()
            for h in p.holdings where holdingKeys.insert(HoldingModel.key(h.accountID, h.securityID)).inserted {
                modelContext.insert(HoldingModel(from: h))
            }
            for t in p.investmentTxns { modelContext.insert(InvTxnModel(from: t)) }
            var snapKeys = Set<String>()
            for s in p.snapshots where snapKeys.insert(BalanceSnapshotModel.key(s.accountID, s.day.raw)).inserted {
                modelContext.insert(BalanceSnapshotModel(from: s))
            }
            for m in p.manualAssets { modelContext.insert(ManualAssetModel(from: m)) }
            for b in p.budgets { modelContext.insert(BudgetMonthModel(from: b)) }
            var checkKeys = Set<String>()
            for c in p.historyChecks where checkKeys.insert(HistoryCheckModel.key(c.accountID, c.day.raw)).inserted {
                modelContext.insert(HistoryCheckModel(from: c))
            }
            var nwDays = Set<Int>()
            for d in p.netWorthDays where nwDays.insert(d.day.raw).inserted { modelContext.insert(NetWorthDayModel(from: d)) }
        }
    }

    /// Every row of every table deleted one at a time, so the deletions are part of the save and a failed save rolls
    /// them back with the rest (`write`). `deleteAllInContext` deletes in batches, which reach the store at once and
    /// can't be rolled back: an import that failed after them would leave the store empty.
    private func deleteEveryRowInContext() throws {
        for model in MoneySchemaV1.models { try deleteRows(of: model) }
    }

    private func deleteRows<T: PersistentModel>(of _: T.Type) throws {
        for row in try modelContext.fetch(FetchDescriptor<T>()) { modelContext.delete(row) }
    }
}
