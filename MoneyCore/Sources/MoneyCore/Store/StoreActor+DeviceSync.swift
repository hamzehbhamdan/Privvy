import Foundation
import os
import SwiftData

/// Where a save came from. Sync sends what's saved here, but never back what a merge wrote: that came from the other
/// device.
public enum StoreSaveOrigin: Sendable, Equatable {
    /// The person, or a bank refresh: anything but the two below.
    case user
    /// Sync's writes of what came from another device: what it merged (`applySyncedPayload`), or a restore from the
    /// recovery copy.
    case merge
    /// `Recompute`'s own writes: categories, transfers, history, net worth days.
    case recompute

    /// Whether the save is a change made here, for the other device to get.
    public var startsASend: Bool { self != .merge }
}

/// Counts saves that changed something, per store file, across every `StoreActor` on it in this process (the app's
/// and the background refresh's). An in-memory store counts on its own.
enum StoreSaveCounter {
    private static let counts = OSAllocatedUnfairLock<[String: UInt64]>(initialState: [:])

    static func bump(_ key: String) { counts.withLock { $0[key, default: 0] &+= 1 } }
    static func value(_ key: String) -> UInt64 { counts.withLock { $0[key] ?? 0 } }
}

extension StoreActor {
    /// Which counter this store's saves go to.
    nonisolated var saveCounterKey: String {
        let configs = modelContainer.configurations
        if configs.isEmpty || configs.contains(where: \.isStoredInMemoryOnly) {
            return "memory:\(ObjectIdentifier(modelContainer).hashValue)"
        }
        return configs.map { $0.url.standardizedFileURL.path }.sorted().joined(separator: "|")
    }

    func noteSaved(_ origin: StoreSaveOrigin) {
        StoreSaveCounter.bump(saveCounterKey)
        onSave?(origin)
    }

    /// Hears every save from now on, with its origin: on this actor, right after the save. Nil stops it.
    public func setOnSave(_ handler: (@Sendable (StoreSaveOrigin) -> Void)?) {
        onSave = handler
    }

    /// The payload to sync, with a mark of the saves it includes. Pass the mark to `applySyncedPayload(_:ifUnchangedSince:)`.
    public func exportForSync(now: Date = Date()) throws -> (BackupPayload, UInt64) {
        // Taken first: a save that lands during the export moves the count, so the apply is refused and redone.
        let mark = StoreSaveCounter.value(saveCounterKey)
        return (try exportPayload(now: now), mark)
    }

    /// Applies a merged payload only if nothing was saved since the export it was merged from, so an edit made
    /// while the merge was worked out is never overwritten. False means nothing was written: export and merge again.
    public func applySyncedPayload(_ p: BackupPayload, ifUnchangedSince mark: UInt64) throws -> Bool {
        guard StoreSaveCounter.value(saveCounterKey) == mark else { return false }
        try applySyncedPayload(p)
        return true
    }

    /// Makes the store hold exactly the synced payload, in one save. New rows are inserted, changed rows are updated
    /// with the payload's own values (nothing is re-stamped), and rows the payload no longer has are deleted.
    /// Net worth days are left alone, and so are history checks, except those of an account that's gone. Items keep the
    /// values they are given.
    public func applySyncedPayload(_ p: BackupPayload) throws {
        try write(.merge) {
            try reconcile(p.items, key: \.id, existing: ModelContext.fetch(ItemModel.self, in: modelContext), existingKey: \.id,
                          domain: \.domain, make: { ItemModel(from: $0) }, update: { $0.update(from: $1) })
            try reconcile(p.accounts, key: \.id, existing: ModelContext.fetch(AccountModel.self, in: modelContext), existingKey: \.id,
                          domain: \.domain, make: { AccountModel(from: $0) },
                          update: { $0.update(from: $1); $0.applyUserFields(from: $1) })
            try reconcile(p.transactions, key: \.id, existing: ModelContext.fetch(TxnModel.self, in: modelContext), existingKey: \.id,
                          domain: \.domain, make: { TxnModel(from: $0) }, update: { $0.update(from: $1) })
            try reconcile(p.categories, key: { $0.id.rawValue }, existing: ModelContext.fetch(CategoryModel.self, in: modelContext),
                          existingKey: \.id, domain: \.domain, make: { CategoryModel(from: $0) }, update: { $0.update(from: $1) })
            try reconcile(p.rules, key: { $0.id.uuidString }, existing: ModelContext.fetch(RuleModel.self, in: modelContext),
                          existingKey: { $0.id.uuidString }, domain: \.domain, make: { RuleModel(from: $0) },
                          update: { $0.update(from: $1) })
            try reconcile(p.merchantMap, key: \.normalizedMerchant, existing: ModelContext.fetch(MerchantMapModel.self, in: modelContext),
                          existingKey: \.normalizedMerchant, domain: \.domain, make: { MerchantMapModel(from: $0) },
                          update: { $0.update(from: $1) })
            try reconcile(p.recurring, key: { $0.stream.id },
                          existing: ModelContext.fetch(RecurringStreamModel.self, in: modelContext), existingKey: \.id,
                          domain: { BackupRecurring(itemID: $0.itemID, stream: $0.domain) },
                          make: { RecurringStreamModel(from: $0.stream, itemID: $0.itemID) },
                          update: { $0.itemID = $1.itemID; $0.update(from: $1.stream) })
            try reconcile(p.liabilities, key: \.accountID, existing: ModelContext.fetch(LiabilityModel.self, in: modelContext),
                          existingKey: \.accountID, domain: \.domain, make: { LiabilityModel(from: $0) },
                          update: { $0.update(from: $1) })
            try reconcile(p.securities, key: \.id, existing: ModelContext.fetch(SecurityModel.self, in: modelContext), existingKey: \.id,
                          domain: \.domain, make: { SecurityModel(from: $0) }, update: { $0.update(from: $1) })
            try reconcile(p.holdings, key: { HoldingModel.key($0.accountID, $0.securityID) },
                          existing: ModelContext.fetch(HoldingModel.self, in: modelContext), existingKey: \.key,
                          domain: \.domain, make: { HoldingModel(from: $0) }, update: { $0.update(from: $1) })
            try reconcile(p.investmentTxns, key: \.id, existing: ModelContext.fetch(InvTxnModel.self, in: modelContext),
                          existingKey: \.id, domain: \.domain, make: { InvTxnModel(from: $0) }, update: { $0.update(from: $1) })
            try reconcile(p.snapshots, key: { BalanceSnapshotModel.key($0.accountID, $0.day.raw) },
                          existing: ModelContext.fetch(BalanceSnapshotModel.self, in: modelContext), existingKey: \.key,
                          domain: \.domain, make: { BalanceSnapshotModel(from: $0) }, update: { $0.update(from: $1) })
            try reconcile(p.manualAssets, key: { $0.id.uuidString }, existing: ModelContext.fetch(ManualAssetModel.self, in: modelContext),
                          existingKey: { $0.id.uuidString }, domain: \.domain, make: { ManualAssetModel(from: $0) },
                          update: { $0.update(from: $1) })
            try reconcile(p.budgets, key: { $0.month.string }, existing: ModelContext.fetch(BudgetMonthModel.self, in: modelContext),
                          existingKey: \.month, domain: \.domain, make: { BudgetMonthModel(from: $0) },
                          update: { $0.update(from: $1) })
            let accounts = Set(p.accounts.map(\.id))
            for check in try ModelContext.fetch(HistoryCheckModel.self, in: modelContext) where !accounts.contains(check.accountID) {
                modelContext.delete(check)
            }
        }
    }

    /// Diffs one kind of row against the payload by unique key. A repeated key in the payload keeps its first row.
    private func reconcile<M: PersistentModel, D: Equatable>(
        _ wanted: [D], key: (D) -> String, existing: [M], existingKey: (M) -> String,
        domain: (M) -> D, make: (D) -> M, update: (M, D) -> Void
    ) {
        var byKey: [String: M] = [:]
        for m in existing {
            if byKey[existingKey(m)] == nil { byKey[existingKey(m)] = m } else { modelContext.delete(m) }
        }
        var seen = Set<String>()
        for d in wanted {
            let k = key(d)
            guard seen.insert(k).inserted else { continue }
            if let m = byKey[k] {
                if domain(m) != d { update(m, d) }
            } else {
                modelContext.insert(make(d))
            }
        }
        for (k, m) in byKey where !seen.contains(k) { modelContext.delete(m) }
    }
}

private extension ModelContext {
    static func fetch<M: PersistentModel>(_ type: M.Type, in context: ModelContext) throws -> [M] {
        try context.fetch(FetchDescriptor<M>())
    }
}
