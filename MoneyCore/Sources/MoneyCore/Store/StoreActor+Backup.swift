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
    ///
    /// `progress`, if given, hears the share of rows put in so far (0 to 1) every few thousand rows, from this actor;
    /// it hears 1 only once the save went through. `origin`: `.merge` for sync's restore, whose data came from another
    /// device.
    public func importPayload(_ p: BackupPayload, keepingLinked cursors: [String: String?],
                              progress: (@Sendable (Double) -> Void)? = nil, origin: StoreSaveOrigin = .user) throws {
        let total = max(1, p.importRowCount)
        var done = 0
        func step(_ n: Int = 1) {
            guard let progress else { return }
            let before = done / Self.progressStride
            done += n
            // Short of 1 until the save: that's the slow part a person would otherwise see stuck at 100%.
            if done / Self.progressStride != before { progress(min(0.95, Double(done) / Double(total))) }
        }
        progress?(0)
        try write(origin) {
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
                modelContext.insert(ItemModel(from: i)); step()
            }
            for a in p.accounts { modelContext.insert(AccountModel(from: a)); step() }
            for t in p.transactions { modelContext.insert(TxnModel(from: t)); step() }
            for c in (p.categories.isEmpty ? Category.seed : p.categories) { modelContext.insert(CategoryModel(from: c)); step() }
            for r in p.rules { modelContext.insert(RuleModel(from: r)); step() }
            for m in p.merchantMap { modelContext.insert(MerchantMapModel(from: m)); step() }
            for r in p.recurring { modelContext.insert(RecurringStreamModel(from: r.stream, itemID: r.itemID)); step() }
            for l in p.liabilities { modelContext.insert(LiabilityModel(from: l)); step() }
            for s in p.securities { modelContext.insert(SecurityModel(from: s)); step() }
            var holdingKeys = Set<String>()
            for h in p.holdings where holdingKeys.insert(HoldingModel.key(h.accountID, h.securityID)).inserted {
                modelContext.insert(HoldingModel(from: h)); step()
            }
            for t in p.investmentTxns { modelContext.insert(InvTxnModel(from: t)); step() }
            var snapKeys = Set<String>()
            for s in p.snapshots where snapKeys.insert(BalanceSnapshotModel.key(s.accountID, s.day.raw)).inserted {
                modelContext.insert(BalanceSnapshotModel(from: s)); step()
            }
            for m in p.manualAssets { modelContext.insert(ManualAssetModel(from: m)); step() }
            for b in p.budgets { modelContext.insert(BudgetMonthModel(from: b)); step() }
            var checkKeys = Set<String>()
            for c in p.historyChecks where checkKeys.insert(HistoryCheckModel.key(c.accountID, c.day.raw)).inserted {
                modelContext.insert(HistoryCheckModel(from: c)); step()
            }
            var nwDays = Set<Int>()
            for d in p.netWorthDays where nwDays.insert(d.day.raw).inserted { modelContext.insert(NetWorthDayModel(from: d)); step() }
        }
        progress?(1)
    }

    /// Rows a progress report waits for.
    static let progressStride = 2000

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

extension BackupPayload {
    /// About how many rows an import puts in, for its progress.
    var importRowCount: Int {
        items.count + accounts.count + transactions.count + max(categories.count, 1) + rules.count + merchantMap.count
            + recurring.count + liabilities.count + securities.count + holdings.count + investmentTxns.count
            + snapshots.count + manualAssets.count + budgets.count + historyChecks.count + netWorthDays.count
    }
}
