import Foundation
import SwiftData

extension StoreActor: LedgerStore {
    // MARK: Reads

    public func loadLedger() throws -> Ledger {
        let ctx = modelContext
        let txns = try ctx.fetch(FetchDescriptor<TxnModel>(sortBy: [SortDescriptor(\.dayRaw, order: .reverse), SortDescriptor(\.id)]))
        return Ledger(
            items: try ctx.fetch(FetchDescriptor<ItemModel>(sortBy: [SortDescriptor(\.institutionName), SortDescriptor(\.id)])).map(\.domain),
            accounts: try ctx.fetch(FetchDescriptor<AccountModel>(sortBy: [SortDescriptor(\.itemID), SortDescriptor(\.name), SortDescriptor(\.id)])).map(\.domain),
            transactions: txns.map(\.domain),
            categories: try ctx.fetch(FetchDescriptor<CategoryModel>(sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.id)])).map(\.domain),
            rules: try ctx.fetch(FetchDescriptor<RuleModel>(sortBy: [SortDescriptor(\.priority)])).map(\.domain),
            merchantMap: try ctx.fetch(FetchDescriptor<MerchantMapModel>(sortBy: [SortDescriptor(\.normalizedMerchant)])).map(\.domain),
            recurring: try ctx.fetch(FetchDescriptor<RecurringStreamModel>(sortBy: [SortDescriptor(\.id)])).map(\.domain),
            liabilities: try ctx.fetch(FetchDescriptor<LiabilityModel>(sortBy: [SortDescriptor(\.accountID)])).map(\.domain),
            securities: try ctx.fetch(FetchDescriptor<SecurityModel>(sortBy: [SortDescriptor(\.id)])).map(\.domain),
            holdings: try ctx.fetch(FetchDescriptor<HoldingModel>(sortBy: [SortDescriptor(\.key)])).map(\.domain),
            investmentTxns: try ctx.fetch(FetchDescriptor<InvTxnModel>(sortBy: [SortDescriptor(\.dayRaw, order: .reverse), SortDescriptor(\.id)])).map(\.domain),
            snapshots: try ctx.fetch(FetchDescriptor<BalanceSnapshotModel>(sortBy: [SortDescriptor(\.accountID), SortDescriptor(\.dayRaw)])).map(\.domain),
            manualAssets: try ctx.fetch(FetchDescriptor<ManualAssetModel>(sortBy: [SortDescriptor(\.name), SortDescriptor(\.id)])).map(\.domain),
            budgets: try ctx.fetch(FetchDescriptor<BudgetMonthModel>(sortBy: [SortDescriptor(\.month)])).map(\.domain),
            historyChecks: try ctx.fetch(FetchDescriptor<HistoryCheckModel>(sortBy: [SortDescriptor(\.key)])).map(\.domain)
        )
    }

    public func loadNetWorthDays() throws -> [NetWorthDay] {
        try modelContext.fetch(FetchDescriptor<NetWorthDayModel>(sortBy: [SortDescriptor(\.dayRaw)])).map(\.domain)
    }

    // MARK: Transaction edits

    /// `categoryID` non-nil sets a user category; nil clears it. `note` nil leaves the note unchanged, "" clears it.
    public func setTransactionCategory(id: String, categoryID: CategoryID?, note: String?) throws {
        try write {
            guard let row = try txnsByID([id])[id] else { throw StoreError.notFound("transaction") }
            if let categoryID {
                row.userCategoryID = categoryID.rawValue
                row.categoryID = categoryID.rawValue
                row.categorySourceRaw = CategorySource.user.rawValue
            } else {
                row.userCategoryID = nil
                row.categoryID = nil
                row.categorySourceRaw = CategorySource.none.rawValue
            }
            if let note { row.note = note.isEmpty ? nil : note }
        }
    }

    /// Sets or clears (empty text) the note only. The category and its source stay as they are.
    public func setTransactionNote(id: String, note: String) throws {
        try write {
            guard let row = try txnsByID([id])[id] else { throw StoreError.notFound("transaction") }
            row.note = note.isEmpty ? nil : note
        }
    }

    /// `Categorizer` decides which rows keep a hand-set category; this only refuses stale writes (`LedgerStore`).
    public func applyCategorization(_ results: [String: (CategoryID, CategorySource)],
                                    ifHandSetIs handSet: [String: CategoryID]?) throws {
        try write(.recompute) {
            let rows = try txnsByID(Array(results.keys))
            for (id, value) in results {
                guard let row = rows[id] else { continue }
                if let handSet, row.userCategoryID != handSet[id]?.rawValue { continue }
                row.categoryID = value.0.rawValue
                row.categorySourceRaw = value.1.rawValue
            }
        }
    }

    /// Replaces all transfer pairs: listed transactions get their partner id, all others are cleared.
    public func setTransferPairs(_ pairs: [String: String]) throws {
        try write(.recompute) {
            let paired = try modelContext.fetch(FetchDescriptor<TxnModel>(predicate: #Predicate { $0.transferPairID != nil }))
            for row in paired where pairs[row.id] == nil { row.transferPairID = nil }
            let rows = try txnsByID(Array(pairs.keys))
            for (id, partner) in pairs { rows[id]?.transferPairID = partner }
        }
    }

    /// Replaces the duplicate flags: listed transactions are flagged, all others are cleared.
    public func setPossibleDuplicates(_ ids: Set<String>) throws {
        try write(.recompute) {
            let flagged = try modelContext.fetch(FetchDescriptor<TxnModel>(predicate: #Predicate { $0.possibleDuplicate }))
            for row in flagged where !ids.contains(row.id) { row.possibleDuplicate = false }
            for row in try txnsByID(Array(ids)).values { row.possibleDuplicate = true }
        }
    }

    // MARK: Rules, merchants, categories

    public func upsertRule(_ rule: Rule) throws {
        try write {
            let id = rule.id
            if let row = try modelContext.fetch(FetchDescriptor<RuleModel>(predicate: #Predicate { $0.id == id })).first {
                row.update(from: rule)
            } else {
                modelContext.insert(RuleModel(from: rule))
            }
        }
    }

    public func deleteRule(id: UUID) throws {
        try write { try modelContext.delete(model: RuleModel.self, where: #Predicate { $0.id == id }) }
    }

    public func upsertMerchantMappings(_ mappings: [MerchantMapping]) throws {
        try write {
            var existing = Dictionary(uniqueKeysWithValues: try modelContext.fetch(FetchDescriptor<MerchantMapModel>()).map { ($0.normalizedMerchant, $0) })
            for m in mappings {
                if let row = existing[m.normalizedMerchant] {
                    row.update(from: m)
                } else {
                    let row = MerchantMapModel(from: m)
                    modelContext.insert(row)
                    existing[m.normalizedMerchant] = row
                }
            }
        }
    }

    /// Replaces the category list: upserts the given categories and deletes the rest.
    public func setCategories(_ categories: [Category]) throws {
        try write {
            var existing = Dictionary(uniqueKeysWithValues: try modelContext.fetch(FetchDescriptor<CategoryModel>()).map { ($0.id, $0) })
            let keep = Set(categories.map(\.id.rawValue))
            for (id, row) in existing where !keep.contains(id) {
                modelContext.delete(row)
                existing[id] = nil
            }
            for c in categories {
                if let row = existing[c.id.rawValue] {
                    row.update(from: c)
                } else {
                    let row = CategoryModel(from: c)
                    modelContext.insert(row)
                    existing[c.id.rawValue] = row
                }
            }
        }
    }

    // MARK: Accounts and history

    /// nil leaves a field unchanged.
    public func updateAccountSettings(id: String, includeInNetWorth: Bool?, isHidden: Bool?) throws {
        try write {
            guard let row = try account(id) else { throw StoreError.notFound("account") }
            if let includeInNetWorth { row.includeInNetWorth = includeInNetWorth }
            if let isHidden { row.isHidden = isHidden }
        }
    }

    public func updateAccountHistory(id: String, pending: PendingInclusion, status: HistoryStatus, reliableFrom: DayKey?) throws {
        try write(.recompute) {
            guard let row = try account(id) else { throw StoreError.notFound("account") }
            row.pendingRaw = pending.rawValue
            row.historyStatusRaw = status.rawValue
            row.historyReliableFromRaw = reliableFrom?.raw
        }
    }

    public func saveHistoryChecks(_ checks: [HistoryCheckResult]) throws {
        try write {
            var existing = Dictionary(uniqueKeysWithValues: try modelContext.fetch(FetchDescriptor<HistoryCheckModel>()).map { ($0.key, $0) })
            for c in checks {
                let key = HistoryCheckModel.key(c.accountID, c.day.raw)
                if let row = existing[key] {
                    row.update(from: c)
                } else {
                    let row = HistoryCheckModel(from: c)
                    modelContext.insert(row)
                    existing[key] = row
                }
            }
        }
    }

    // MARK: Manual assets, budgets, net worth

    /// Upserts the asset and a `.live` snapshot for `day`, so history comes from edits.
    public func upsertManualAsset(_ asset: ManualAsset, day: DayKey) throws {
        try write {
            let id = asset.id
            if let row = try modelContext.fetch(FetchDescriptor<ManualAssetModel>(predicate: #Predicate { $0.id == id })).first {
                row.update(from: asset)
            } else {
                modelContext.insert(ManualAssetModel(from: asset))
            }
            try upsertSnapshotsInContext([BalanceSnapshot(accountID: asset.snapshotAccountID, day: day,
                                                          balanceCents: asset.valueCents, source: .live)])
        }
    }

    /// Replaces the stored check results for `accountIDs` with `checks`, so a removed anchor leaves no stale result.
    public func replaceHistoryChecks(_ checks: [HistoryCheckResult], forAccounts accountIDs: Set<String>) throws {
        try write(.recompute) {
            let keep = Set(checks.map { HistoryCheckModel.key($0.accountID, $0.day.raw) })
            for row in try modelContext.fetch(FetchDescriptor<HistoryCheckModel>())
            where accountIDs.contains(row.accountID) && !keep.contains(row.key) {
                modelContext.delete(row)
            }
        }
        if !checks.isEmpty { try saveHistoryChecks(checks) }
    }

    /// Removes a statement balance the user entered (spec 7.6c). Live and other snapshots are left alone.
    public func deleteStatementSnapshot(accountID: String, day: DayKey) throws {
        try write {
            let key = BalanceSnapshotModel.key(accountID, day.raw)
            let statement = SnapshotSource.statement.rawValue
            try modelContext.delete(model: BalanceSnapshotModel.self,
                                    where: #Predicate { $0.key == key && $0.sourceRaw == statement })
        }
    }

    /// Dated values: sets the value on `day` (moving it from `replacing` when editing a row's date).
    public func setManualAssetValue(id: UUID, day: DayKey, valueCents: Cents, replacing oldDay: DayKey? = nil) throws {
        try write {
            guard let row = try manualAssetRow(id) else { throw StoreError.notFound("manual asset") }
            let accountID = ManualAsset.snapshotAccountID(id)
            if let oldDay, oldDay != day {
                let oldKey = BalanceSnapshotModel.key(accountID, oldDay.raw)
                try modelContext.delete(model: BalanceSnapshotModel.self, where: #Predicate { $0.key == oldKey })
            }
            try upsertSnapshotsInContext([BalanceSnapshot(accountID: accountID, day: day, balanceCents: valueCents, source: .live)])
            // The fetch may still see the moved row or miss the new one, so both are applied by hand.
            try refreshManualAsset(row, accountID: accountID, excludingDay: oldDay, setting: (day, valueCents))
        }
    }

    /// Removes the value on `day`. Refuses to remove the last one.
    public func deleteManualAssetValue(id: UUID, day: DayKey) throws {
        try write {
            guard let row = try manualAssetRow(id) else { throw StoreError.notFound("manual asset") }
            let accountID = ManualAsset.snapshotAccountID(id)
            let all = try modelContext.fetch(FetchDescriptor<BalanceSnapshotModel>(predicate: #Predicate { $0.accountID == accountID }))
            guard let target = all.first(where: { $0.dayRaw == day.raw }) else { throw StoreError.notFound("value") }
            if all.count <= 1 { throw StoreError.lastValue }
            modelContext.delete(target)
            try refreshManualAsset(row, accountID: accountID, excludingDay: day)
        }
    }

    /// Renames or changes include-in-net-worth without writing a value.
    public func updateManualAsset(id: UUID, name: String?, includeInNetWorth: Bool?) throws {
        try write {
            guard let row = try manualAssetRow(id) else { throw StoreError.notFound("manual asset") }
            if let name { row.name = name }
            if let includeInNetWorth { row.includeInNetWorth = includeInNetWorth }
        }
    }

    private func manualAssetRow(_ id: UUID) throws -> ManualAssetModel? {
        try modelContext.fetch(FetchDescriptor<ManualAssetModel>(predicate: #Predicate { $0.id == id })).first
    }

    /// Sets the asset's current value to its latest-dated value: what's stored, without `excludingDay` (just removed
    /// or moved) and with `setting` (just written).
    private func refreshManualAsset(_ row: ManualAssetModel, accountID: String, excludingDay: DayKey? = nil,
                                    setting: (day: DayKey, cents: Cents)? = nil) throws {
        let all = try modelContext.fetch(FetchDescriptor<BalanceSnapshotModel>(predicate: #Predicate { $0.accountID == accountID }))
        var values = Dictionary(all.map { ($0.dayRaw, $0.balanceCents) }, uniquingKeysWith: { _, b in b })
        if let excludingDay { values[excludingDay.raw] = nil }
        if let setting { values[setting.day.raw] = setting.cents }
        if let latest = values.max(by: { $0.key < $1.key }) { row.valueCents = latest.value }
        row.updatedAt = Date()
    }

    /// Deletes the asset and its snapshots.
    public func deleteManualAsset(id: UUID) throws {
        try write {
            try modelContext.delete(model: ManualAssetModel.self, where: #Predicate { $0.id == id })
            let accountID = ManualAsset.snapshotAccountID(id)
            try modelContext.delete(model: BalanceSnapshotModel.self, where: #Predicate { $0.accountID == accountID })
        }
    }

    public func saveBudget(_ plan: BudgetPlan) throws {
        try write {
            let m = plan.month.string
            if let row = try modelContext.fetch(FetchDescriptor<BudgetMonthModel>(predicate: #Predicate { $0.month == m })).first {
                row.update(from: plan)
            } else {
                modelContext.insert(BudgetMonthModel(from: plan))
            }
        }
    }

    /// Replaces the whole net worth series.
    public func replaceNetWorthDays(_ days: [NetWorthDay]) throws {
        try write(.recompute) {
            try modelContext.delete(model: NetWorthDayModel.self)
            var seen = Set<Int>()
            for d in days where seen.insert(d.day.raw).inserted { modelContext.insert(NetWorthDayModel(from: d)) }
        }
    }

    // MARK: Delete all

    /// Deletes every row. The Keychain is cleared separately.
    public func deleteAll() throws {
        try write { try deleteAllInContext() }
    }

    func deleteAllInContext() throws {
        let c = modelContext
        try c.delete(model: ItemModel.self)
        try c.delete(model: AccountModel.self)
        try c.delete(model: TxnModel.self)
        try c.delete(model: CategoryModel.self)
        try c.delete(model: MerchantMapModel.self)
        try c.delete(model: RuleModel.self)
        try c.delete(model: RecurringStreamModel.self)
        try c.delete(model: LiabilityModel.self)
        try c.delete(model: SecurityModel.self)
        try c.delete(model: HoldingModel.self)
        try c.delete(model: InvTxnModel.self)
        try c.delete(model: BalanceSnapshotModel.self)
        try c.delete(model: NetWorthDayModel.self)
        try c.delete(model: ManualAssetModel.self)
        try c.delete(model: BudgetMonthModel.self)
        try c.delete(model: HistoryCheckModel.self)
    }
}
