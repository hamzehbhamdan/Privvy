import Foundation
import SwiftData

public enum StoreError: Error, Equatable, Sendable {
    case notFound(String)
    case lastValue
}

/// The single writer for SwiftData. `@Model` objects never leave this actor; only domain values do.
/// Every public method is one atomic write: mutate, then one `save()`; on any error the context rolls back.
@ModelActor
public actor StoreActor: SyncStore {
    /// Test hook: runs after mutations and before `save()`. Throwing proves rollback.
    var beforeSaveHook: (@Sendable () throws -> Void)?
    /// Hears every save, with where it came from (`setOnSave`).
    var onSave: (@Sendable (StoreSaveOrigin) -> Void)?

    public func setBeforeSaveHook(_ hook: (@Sendable () throws -> Void)?) {
        beforeSaveHook = hook
    }

    // MARK: Plumbing

    func write<T>(_ origin: StoreSaveOrigin = .user, _ body: () throws -> T) throws -> T {
        modelContext.autosaveEnabled = false
        do {
            let result = try body()
            try beforeSaveHook?()
            if modelContext.hasChanges { try modelContext.save() }
            // Counted even with nothing left to save: a batch delete (`delete(model:where:)`) has already removed its
            // rows and leaves no changes behind, and a merge worked out before it must not write over it.
            noteSaved(origin)
            return result
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    static func chunks<T>(_ values: [T], size: Int = 400) -> [[T]] {
        stride(from: 0, to: values.count, by: size).map { Array(values[$0..<min($0 + size, values.count)]) }
    }

    func txnsByID(_ ids: [String]) throws -> [String: TxnModel] {
        var out: [String: TxnModel] = [:]
        for chunk in Self.chunks(Array(Set(ids))) {
            let rows = try modelContext.fetch(FetchDescriptor<TxnModel>(predicate: #Predicate { chunk.contains($0.id) }))
            for r in rows { out[r.id] = r }
        }
        return out
    }

    func item(_ id: String) throws -> ItemModel? {
        try modelContext.fetch(FetchDescriptor<ItemModel>(predicate: #Predicate { $0.id == id })).first
    }

    func account(_ id: String) throws -> AccountModel? {
        try modelContext.fetch(FetchDescriptor<AccountModel>(predicate: #Predicate { $0.id == id })).first
    }

    // MARK: Bootstrap

    /// Seeds categories on first launch. Safe to call every launch.
    public func bootstrap() throws {
        try write {
            let count = try modelContext.fetchCount(FetchDescriptor<CategoryModel>())
            guard count == 0 else { return }
            for c in Category.seed { modelContext.insert(CategoryModel(from: c)) }
        }
    }

    // MARK: SyncStore

    /// Items a Plaid sync is under way for, and its mode (`beginItemSync`).
    private var syncingItems: [String: SyncMode] = [:]
    public func beginItemSync(_ itemID: String, mode: SyncMode) -> SyncMode? {
        if let holder = syncingItems[itemID] { return holder }
        syncingItems[itemID] = mode
        return nil
    }
    public func endItemSync(_ itemID: String) { syncingItems[itemID] = nil }

    public func loadItems() throws -> [Item] {
        try modelContext.fetch(FetchDescriptor<ItemModel>(sortBy: [SortDescriptor(\.institutionName), SortDescriptor(\.id)])).map(\.domain)
    }

    public func upsertItem(_ item: Item) throws {
        try write {
            if let existing = try self.item(item.id) {
                existing.update(from: item)
            } else {
                modelContext.insert(ItemModel(from: item))
            }
        }
    }

    /// Removes the item and everything that hangs off it (accounts and their rows).
    public func deleteItem(id: String) throws {
        try write {
            let accounts = try modelContext.fetch(FetchDescriptor<AccountModel>(predicate: #Predicate { $0.itemID == id }))
            for a in accounts {
                let aid = a.id
                try modelContext.delete(model: TxnModel.self, where: #Predicate { $0.accountID == aid })
                try modelContext.delete(model: HoldingModel.self, where: #Predicate { $0.accountID == aid })
                try modelContext.delete(model: InvTxnModel.self, where: #Predicate { $0.accountID == aid })
                try modelContext.delete(model: BalanceSnapshotModel.self, where: #Predicate { $0.accountID == aid })
                try modelContext.delete(model: HistoryCheckModel.self, where: #Predicate { $0.accountID == aid })
                try modelContext.delete(model: LiabilityModel.self, where: #Predicate { $0.accountID == aid })
                modelContext.delete(a)
            }
            try modelContext.delete(model: RecurringStreamModel.self, where: #Predicate { $0.itemID == id })
            if let it = try item(id) { modelContext.delete(it) }
        }
    }

    public func upsertAccounts(_ accounts: [Account]) throws {
        try write {
            for a in accounts {
                if let existing = try account(a.id) {
                    existing.update(from: a) // user-owned fields stay
                } else {
                    modelContext.insert(AccountModel(from: a))
                }
            }
        }
    }

    public func applyTransactionSync(itemID: String, added: [Transaction], modified: [Transaction],
                                     removedIDs: [String], nextCursor: String) throws {
        try write {
            try applyTransactionSyncInContext(itemID: itemID, added: added, modified: modified,
                                              removedIDs: removedIDs, nextCursor: nextCursor)
        }
    }

    /// Full-history rebuild: upsert every returned row exactly like a normal sync (user fields and pending → posted
    /// carry preserved), then delete this item's stored rows that were not returned. One atomic write.
    public func replaceTransactionHistory(itemID: String, added: [Transaction], modified: [Transaction],
                                          removedIDs: [String], nextCursor: String, onlyAccounts: Set<String>? = nil) throws {
        try write {
            try applyTransactionSyncInContext(itemID: itemID, added: added, modified: modified,
                                              removedIDs: removedIDs, nextCursor: nextCursor)
            let accountIDs = try modelContext.fetch(FetchDescriptor<AccountModel>(predicate: #Predicate { $0.itemID == itemID }))
                .map(\.id).filter { onlyAccounts?.contains($0) ?? true }
            let keep = Set((added + modified).map(\.id)).subtracting(removedIDs)
            for chunk in Self.chunks(accountIDs) {
                for row in try modelContext.fetch(FetchDescriptor<TxnModel>(predicate: #Predicate { chunk.contains($0.accountID) }))
                where !keep.contains(row.id) {
                    modelContext.delete(row)
                }
            }
        }
    }

    private func applyTransactionSyncInContext(itemID: String, added: [Transaction], modified: [Transaction],
                                               removedIDs: [String], nextCursor: String) throws {
        do {
            guard let itemRow = try item(itemID) else { throw StoreError.notFound("item") }

            let pendingRefs = added.compactMap { $0.pending ? nil : $0.pendingTransactionID }
            let existing = try txnsByID((added + modified).map(\.id) + removedIDs + pendingRefs)

            // Capture pending-row user data before any deletes.
            struct Carry { var categoryID: String?; var source: String; var userCategoryID: String?; var note: String? }
            var carries: [String: Carry] = [:]
            for t in added where !t.pending {
                guard let pid = t.pendingTransactionID, let p = existing[pid] else { continue }
                carries[t.id] = Carry(categoryID: p.categoryID, source: p.categorySourceRaw,
                                      userCategoryID: p.userCategoryID, note: p.note)
            }

            var live = existing
            for id in removedIDs {
                if let row = live[id] { modelContext.delete(row); live[id] = nil }
            }

            for t in added + modified {
                if let row = live[t.id] {
                    let keep = (cat: row.categoryID, src: row.categorySourceRaw, user: row.userCategoryID,
                                note: row.note, pair: row.transferPairID, dup: row.possibleDuplicate)
                    row.update(from: t)
                    // Pipeline- and user-owned fields survive a Plaid update.
                    row.userCategoryID = t.userCategoryID?.rawValue ?? keep.user
                    row.note = t.note ?? keep.note
                    if t.categoryID == nil || keep.src == CategorySource.user.rawValue {
                        row.categoryID = keep.cat
                        row.categorySourceRaw = keep.src
                    }
                    row.transferPairID = t.transferPairID ?? keep.pair
                    row.possibleDuplicate = t.possibleDuplicate || keep.dup
                } else {
                    let row = TxnModel(from: t)
                    if let c = carries[t.id] {
                        if let v = c.categoryID { row.categoryID = v }
                        if c.source != CategorySource.none.rawValue { row.categorySourceRaw = c.source }
                        if let v = c.userCategoryID { row.userCategoryID = v }
                        if let v = c.note { row.note = v }
                    }
                    modelContext.insert(row)
                    live[t.id] = row
                }
            }

            // Pending rows superseded by a posted row go away (if Plaid has not removed them already).
            for t in added where !t.pending {
                if let pid = t.pendingTransactionID, pid != t.id, let p = live[pid], p.pending {
                    modelContext.delete(p)
                    live[pid] = nil
                }
            }

            itemRow.transactionsCursor = nextCursor
        }
    }

    public func replaceRecurring(itemID: String, streams: [RecurringStream]) throws {
        try write {
            try modelContext.delete(model: RecurringStreamModel.self, where: #Predicate { $0.itemID == itemID })
            // A stream id may exist under another item (re-linked); drop it so ids stay unique.
            let ids = streams.map(\.id)
            for chunk in Self.chunks(ids) {
                try modelContext.delete(model: RecurringStreamModel.self, where: #Predicate { chunk.contains($0.id) })
            }
            for s in streams { modelContext.insert(RecurringStreamModel(from: s, itemID: itemID)) }
        }
    }

    public func upsertLiabilities(_ liabilities: [Liability]) throws {
        try write {
            let existing = Dictionary(uniqueKeysWithValues: try modelContext.fetch(FetchDescriptor<LiabilityModel>()).map { ($0.accountID, $0) })
            var seen = existing
            for l in liabilities {
                if let row = seen[l.accountID] {
                    row.update(from: l)
                } else {
                    let row = LiabilityModel(from: l)
                    modelContext.insert(row)
                    seen[l.accountID] = row
                }
            }
        }
    }

    public func replaceHoldings(accountIDs: [String], holdings: [Holding], securities: [Security]) throws {
        try write {
            for chunk in Self.chunks(accountIDs) {
                try modelContext.delete(model: HoldingModel.self, where: #Predicate { chunk.contains($0.accountID) })
            }
            try upsertSecuritiesInContext(securities)
            var inserted = Set<String>()
            for h in holdings {
                let key = HoldingModel.key(h.accountID, h.securityID)
                guard inserted.insert(key).inserted else { continue }
                modelContext.insert(HoldingModel(from: h))
            }
        }
    }

    private func upsertSecuritiesInContext(_ securities: [Security]) throws {
        var stored = Dictionary(uniqueKeysWithValues: try modelContext.fetch(FetchDescriptor<SecurityModel>()).map { ($0.id, $0) })
        for s in securities {
            if let row = stored[s.id] {
                row.update(from: s)
            } else {
                let row = SecurityModel(from: s)
                modelContext.insert(row)
                stored[s.id] = row
            }
        }
    }

    public func hasTradesWithoutSecurity(accountIDs: [String], since: DayKey) throws -> Bool {
        let stored = Set(try modelContext.fetch(FetchDescriptor<SecurityModel>()).map(\.id))
        let first = since.raw
        for chunk in Self.chunks(accountIDs) {
            let rows = try modelContext.fetch(FetchDescriptor<InvTxnModel>(predicate: #Predicate {
                chunk.contains($0.accountID) && $0.dayRaw >= first && $0.securityID != nil
            }))
            if rows.contains(where: { $0.securityID.map { !stored.contains($0) } ?? false }) { return true }
        }
        return false
    }

    /// Upsert the fetched rows and the funds they name, then delete stored rows for these accounts dated inside [from, through] that were not returned.
    public func replaceInvestmentTxns(accountIDs: [String], from: DayKey, through: DayKey, txns: [InvestmentTxn],
                                      securities: [Security]) throws {
        try write {
            try upsertSecuritiesInContext(securities)
            var existing: [String: InvTxnModel] = [:]
            for chunk in Self.chunks(txns.map(\.id)) {
                for r in try modelContext.fetch(FetchDescriptor<InvTxnModel>(predicate: #Predicate { chunk.contains($0.id) })) {
                    existing[r.id] = r
                }
            }
            for t in txns {
                if let row = existing[t.id] {
                    row.update(from: t)
                } else {
                    modelContext.insert(InvTxnModel(from: t))
                }
            }
            let keep = Set(txns.map(\.id))
            let low = from.raw, high = through.raw
            for chunk in Self.chunks(accountIDs) {
                let rows = try modelContext.fetch(FetchDescriptor<InvTxnModel>(predicate: #Predicate {
                    chunk.contains($0.accountID) && $0.dayRaw >= low && $0.dayRaw <= high
                }))
                for row in rows where !keep.contains(row.id) { modelContext.delete(row) }
            }
        }
    }

    public func upsertSnapshots(_ snapshots: [BalanceSnapshot]) throws {
        try write { try upsertSnapshotsInContext(snapshots) }
    }

    func upsertSnapshotsInContext(_ snapshots: [BalanceSnapshot]) throws {
        let keys = snapshots.map { BalanceSnapshotModel.key($0.accountID, $0.day.raw) }
        var existing: [String: BalanceSnapshotModel] = [:]
        for chunk in Self.chunks(keys) {
            for r in try modelContext.fetch(FetchDescriptor<BalanceSnapshotModel>(predicate: #Predicate { chunk.contains($0.key) })) {
                existing[r.key] = r
            }
        }
        for s in snapshots {
            let key = BalanceSnapshotModel.key(s.accountID, s.day.raw)
            if let row = existing[key] {
                row.update(from: s)
            } else {
                let row = BalanceSnapshotModel(from: s)
                modelContext.insert(row)
                existing[key] = row
            }
        }
    }
}
