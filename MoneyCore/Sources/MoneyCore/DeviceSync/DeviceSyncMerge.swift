import CryptoKit
import Foundation
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// One device's side of a merge: its data, what sync remembers, and the non-store fields (settings and the like).
public struct SyncSide: Sendable {
    public var payload: BackupPayload
    public var state: DeviceSyncState
    public var extras: [String: Data]
    /// Extras folders this device can't read just now: the merge leaves them alone.
    public var unknownFolders: Set<String>

    public init(payload: BackupPayload, state: DeviceSyncState, extras: [String: Data], unknownFolders: Set<String> = []) {
        self.payload = payload
        self.state = state
        self.extras = extras
        self.unknownFolders = unknownFolders
    }
}

/// What a merge did, for the "what changed" summary.
public struct MergeReport: Codable, Equatable, Sendable {
    public var replacedLocalEdits = 0
    public var replacedLocalRows = 0
    /// The other device's edits this one couldn't take: outside the synced keys, malformed, or not in the exact form
    /// they're stored in. Counted so none is lost silently.
    public var droppedEdits = 0
    public var removedBanks: [String] = []
    public var skippedEmptyBanks: [String] = []
    public var addedBanks: [String] = []

    public init() {}
}

public struct MergeOutcome: Sendable {
    public var payload: BackupPayload
    public var extras: [String: Data]
    public var state: DeviceSyncState
    public var report: MergeReport
    public var changed: Bool
    /// `digest` of the local payload and of the merged one, from the fingerprints the merge already took.
    public var storeBefore: String?
    public var storeAfter: String?
}

/// Folds the other device's bundle into this device's data. A pure function: no store, no files; it logs only counts.
/// In order: removals, the owners' bank rows, the edits (newest stamp wins), and on the first sync the collapse of
/// duplicates both devices made before syncing. A bundle with no banks and no edits (a device with nothing yet) isn't
/// the first sync: that waits for one that has data.
public enum DeviceSyncMerge {
    public static func merge(local: SyncSide, remote: DeviceSyncBundle, now: Date) -> MergeOutcome {
        var payload = local.payload
        var state = local.state
        var extras = local.extras
        var report = MergeReport()

        // Only the iPhone owns banks: a Mac's claim on a non-imported item means nothing.
        var remote = remote
        if remote.role == .mac { remote.owned = remote.owned.filter { $0.key.hasPrefix(Item.importPrefix) } }

        let localOwned = DeviceSyncBundle.owned(items: local.payload.items, state: local.state)
        let removed = applyRemovals(remote: remote, localOwned: localOwned, payload: &payload, state: &state, report: &report)
        let replaced = applyRemoteBanks(remote: remote, localOwned: localOwned, removed: removed, payload: &payload,
                                        state: &state, report: &report)
        applyEdits(local: local, remote: remote, replacedItems: replaced, payload: &payload, extras: &extras,
                   state: &state, report: &report)
        if local.state.firstSyncAt == nil && (!remote.owned.isEmpty || !remote.edits.isEmpty) {
            collapseFirstSyncDuplicates(local: local, remote: remote, payload: &payload, state: &state, now: now)
            state.firstSyncAt = now
        }
        if report.droppedEdits > 0 {
            let droppedCount = report.droppedEdits
            log.notice("Merge dropped \(droppedCount, privacy: .public) edits it couldn't read")
        }

        // If the payloads can't be compared, count the merge as changed rather than drop it.
        let after = fingerprint(payload), before = fingerprint(local.payload)
        let changed = after == nil || before == nil || after != before || extras != local.extras
        if changed { payload.exportedAt = now } else { payload = local.payload }
        return MergeOutcome(payload: payload, extras: extras, state: state, report: report, changed: changed,
                            storeBefore: before.map(digest), storeAfter: (changed ? after : before).map(digest))
    }

    // MARK: Rule 1: removals

    /// Unions the removals, drops the void ones, deletes what the rest name. Returns the IDs that stay removed.
    private static func applyRemovals(remote: DeviceSyncBundle, localOwned: [String: Date], payload: inout BackupPayload,
                                      state: inout DeviceSyncState, report: inout MergeReport) -> Set<String> {
        // Only the iPhone removes banks: a removal of a non-imported item made by a Mac counts for nothing,
        // whether it arrives now or is already in this device's state.
        let macDeviceID: String? = state.role == .mac ? state.deviceID : (remote.role == .mac ? remote.deviceID : nil)
        func isMacBankRemoval(_ r: ItemRemoval) -> Bool {
            !r.itemID.hasPrefix(Item.importPrefix) && r.deviceID == macDeviceID
        }
        // Both removed it: the owner's removal wins over the other device's, whichever is later (`supersedes`).
        var all = state.removals.filter { !isMacBankRemoval($0.value) }
        for r in remote.removals {
            if remote.role == .mac && !r.itemID.hasPrefix(Item.importPrefix) { continue }
            if isMacBankRemoval(r) { continue }
            if let existing = all[r.itemID], !r.supersedes(existing) { continue }
            all[r.itemID] = r
        }
        // An owner's removal stands only while the owner doesn't hold the item: here, this device holds it; there, the
        // other device's bundle claims it and was made after the removal (an older bundle says nothing). The other
        // device's claim never takes back what the owner said is gone. Any other removal is void once a claim on the
        // item is later than it (a statement claimed again).
        for (id, r) in all {
            let voided: Bool
            if r.isByOwner {
                if r.deviceID == state.deviceID {
                    voided = localOwned[id] != nil
                } else if r.deviceID == remote.deviceID {
                    voided = remote.owned[id] != nil && remote.createdAt > r.removedAt
                } else {
                    voided = false
                }
            } else {
                let here = localOwned[id] ?? SyncStamp.baselineDate, there = remote.owned[id] ?? SyncStamp.baselineDate
                voided = max(here, there) > r.removedAt
            }
            if voided { all[id] = nil }
        }
        state.removals = all

        let present = Set(payload.items.map(\.id))
        let doomed = Set(all.keys)
        let toDelete = doomed.intersection(present)
        for id in toDelete.sorted() {
            deleteItem(id, from: &payload, stamps: &state.stamps)
            report.removedBanks.append(id)
        }
        // A received copy stays marked as one: should it come back here (a backup restored), it's still the other
        // device's.
        for id in doomed { state.ownedImports[id] = nil }
        return doomed
    }

    private static func deleteItem(_ id: String, from payload: inout BackupPayload, stamps: inout StampBook) {
        let accountIDs = Set(payload.accounts.filter { $0.itemID == id }.map(\.id))
        let txnIDs = Set(payload.transactions.filter { accountIDs.contains($0.accountID) }.map(\.id))
        payload.items.removeAll { $0.id == id }
        payload.accounts.removeAll { accountIDs.contains($0.id) }
        payload.transactions.removeAll { accountIDs.contains($0.accountID) }
        payload.snapshots.removeAll { accountIDs.contains($0.accountID) }
        payload.holdings.removeAll { accountIDs.contains($0.accountID) }
        payload.investmentTxns.removeAll { accountIDs.contains($0.accountID) }
        payload.liabilities.removeAll { accountIDs.contains($0.accountID) }
        payload.recurring.removeAll { $0.itemID == id }
        payload.historyChecks.removeAll { accountIDs.contains($0.accountID) }

        let prefixes = txnIDs.map { "txn/\($0)/" } + accountIDs.flatMap { ["account/\($0)/", "snapshot/\($0)/"] }
        stamps.stamps = stamps.stamps.filter { key, _ in !prefixes.contains { key.hasPrefix($0) } }
    }

    // MARK: Rule 2: remote-owned banks

    /// Returns the items whose rows were replaced by the remote's.
    private static func applyRemoteBanks(remote: DeviceSyncBundle, localOwned: [String: Date], removed: Set<String>,
                                         payload: inout BackupPayload, state: inout DeviceSyncState,
                                         report: inout MergeReport) -> Set<String> {
        let remoteWins = remote.role == .phone && state.role == .mac
        let localItemIDs = Set(payload.items.map(\.id))
        var replaced = Set<String>()

        for id in remote.owned.keys.sorted() where !removed.contains(id) {
            guard let remoteItem = remote.bank.items.first(where: { $0.id == id }) else { continue }
            let remoteAccounts = remote.bank.accounts.filter { $0.itemID == id }
            let remoteAccountIDs = Set(remoteAccounts.map(\.id))
            let remoteIsEmpty = remoteAccounts.isEmpty && !remote.bank.transactions.contains { remoteAccountIDs.contains($0.accountID) }
            let localAccountIDs = Set(payload.accounts.filter { $0.itemID == id }.map(\.id))
            let localHasRows = !localAccountIDs.isEmpty || payload.transactions.contains { localAccountIDs.contains($0.accountID) }

            // A bundle that would empty a bank this device has rows for is almost certainly half loaded.
            if remoteIsEmpty && localHasRows {
                report.skippedEmptyBanks.append(id)
                continue
            }
            if localOwned[id] != nil {
                // Both devices own it. The phone's copy wins.
                guard remoteWins else { continue }
                report.replacedLocalRows += rowsDiffering(itemID: id, local: payload, remote: remote.bank)
                state.ownedImports[id] = nil
            }
            replaceBank(id, with: remoteItem, remote: remote, in: &payload)
            replaced.insert(id)
            state.receivedItemIDs.insert(id)
            if !localItemIDs.contains(id) { report.addedBanks.append(id) }
        }
        return replaced
    }

    /// How many of this device's rows for the item the other copy doesn't hold byte for byte.
    private static func rowsDiffering(itemID: String, local p: BackupPayload, remote r: BankData) -> Int {
        let ids = Set(p.accounts.filter { $0.itemID == itemID }.map(\.id))
        let importedIDs: Set<String> = itemID.hasPrefix(Item.importPrefix) ? ids : []
        let localRows = rowLines(itemID: itemID, accounts: p.accounts, transactions: p.transactions,
                                 snapshots: p.snapshots.filter { !EditKeys.isEditSnapshot($0, importedAccountIDs: importedIDs) },
                                 holdings: p.holdings, investmentTxns: p.investmentTxns, liabilities: p.liabilities,
                                 recurring: p.recurring)
        let remoteRows = rowLines(itemID: itemID, accounts: r.accounts, transactions: r.transactions, snapshots: r.snapshots,
                                  holdings: r.holdings, investmentTxns: r.investmentTxns, liabilities: r.liabilities,
                                  recurring: r.recurring)
        guard let localRows, let remoteRows else { return localRows?.count ?? 0 }
        return localRows.filter { !remoteRows.contains($0) }.count
    }

    private static func rowLines(itemID: String, accounts: [Account], transactions: [Transaction], snapshots: [BalanceSnapshot],
                                 holdings: [Holding], investmentTxns: [InvestmentTxn], liabilities: [Liability],
                                 recurring: [BackupRecurring]) -> [String]? {
        let ids = Set(accounts.filter { $0.itemID == itemID }.map(\.id))
        var out: [String] = []
        do {
            out += try canonicalLines(accounts.filter { ids.contains($0.id) })
            out += try canonicalLines(transactions.filter { ids.contains($0.accountID) })
            out += try canonicalLines(snapshots.filter { ids.contains($0.accountID) })
            out += try canonicalLines(holdings.filter { ids.contains($0.accountID) })
            out += try canonicalLines(investmentTxns.filter { ids.contains($0.accountID) })
            out += try canonicalLines(liabilities.filter { ids.contains($0.accountID) })
            out += try canonicalLines(recurring.filter { $0.itemID == itemID })
        } catch { return nil }
        return out
    }

    /// Swaps every local bank row of the item for the remote's. Local edit snapshots stay for the edit step.
    private static func replaceBank(_ id: String, with remoteItem: Item, remote: DeviceSyncBundle, in p: inout BackupPayload) {
        let oldIDs = Set(p.accounts.filter { $0.itemID == id }.map(\.id))
        let importedIDs: Set<String> = id.hasPrefix(Item.importPrefix) ? oldIDs : []
        let existing = p.items.first { $0.id == id }

        p.items.removeAll { $0.id == id }
        p.accounts.removeAll { oldIDs.contains($0.id) }
        p.transactions.removeAll { oldIDs.contains($0.accountID) }
        p.holdings.removeAll { oldIDs.contains($0.accountID) }
        p.investmentTxns.removeAll { oldIDs.contains($0.accountID) }
        p.liabilities.removeAll { oldIDs.contains($0.accountID) }
        p.snapshots.removeAll { oldIDs.contains($0.accountID) && !EditKeys.isEditSnapshot($0, importedAccountIDs: importedIDs) }
        p.recurring.removeAll { $0.itemID == id }

        let accounts = remote.bank.accounts.filter { $0.itemID == id }
        let newIDs = Set(accounts.map(\.id))
        let holdings = remote.bank.holdings.filter { newIDs.contains($0.accountID) }
        let investmentTxns = remote.bank.investmentTxns.filter { newIDs.contains($0.accountID) }

        p.items.append(DeviceSyncBundle.copyBankFields(from: remoteItem, onto: existing ?? Item(id: id, institutionName: remoteItem.institutionName)))
        p.accounts += accounts
        p.transactions += remote.bank.transactions.filter { newIDs.contains($0.accountID) }
        p.holdings += holdings
        p.investmentTxns += investmentTxns
        p.liabilities += remote.bank.liabilities.filter { newIDs.contains($0.accountID) }
        // A kept local edit snapshot holds its (account, day); the remote reading for the same day is skipped.
        let heldDays = Set(p.snapshots.filter { newIDs.contains($0.accountID) }.map { "\($0.accountID)|\($0.day.raw)" })
        p.snapshots += remote.bank.snapshots.filter { newIDs.contains($0.accountID) && !heldDays.contains("\($0.accountID)|\($0.day.raw)") }
        p.recurring += remote.bank.recurring.filter { $0.itemID == id }

        var wanted = Set(holdings.map(\.securityID))
        for t in investmentTxns { if let s = t.securityID { wanted.insert(s) } }
        for security in remote.bank.securities where wanted.contains(security.id) {
            if let i = p.securities.firstIndex(where: { $0.id == security.id }) {
                p.securities[i] = security
            } else {
                p.securities.append(security)
            }
        }
    }

    // MARK: Comparing payloads

    /// Each list as sorted canonical JSON, with `exportedAt` left out, so equal data compares equal in any order.
    /// Budgets go in their edit form (`EditKeys.BudgetValue`): their lines are keyed by category, which plain JSON
    /// writes in the dictionary's own order. Nil when something can't be encoded; callers then treat the data as
    /// different.
    static func fingerprint(_ p: BackupPayload) -> [String: [String]]? {
        do {
            return [
                "items": try canonicalLines(p.items), "accounts": try canonicalLines(p.accounts),
                "transactions": try canonicalLines(p.transactions), "categories": try canonicalLines(p.categories),
                "rules": try canonicalLines(p.rules), "merchantMap": try canonicalLines(p.merchantMap),
                "recurring": try canonicalLines(p.recurring), "liabilities": try canonicalLines(p.liabilities),
                "securities": try canonicalLines(p.securities), "holdings": try canonicalLines(p.holdings),
                "investmentTxns": try canonicalLines(p.investmentTxns), "snapshots": try canonicalLines(p.snapshots),
                "manualAssets": try canonicalLines(p.manualAssets),
                "budgets": try canonicalLines(p.budgets.map(EditKeys.BudgetValue.init)),
                "historyChecks": try canonicalLines(p.historyChecks), "netWorthDays": try canonicalLines(p.netWorthDays),
                "version": ["\(p.version)"],
            ]
        } catch { return nil }
    }

    /// Tables a synced write doesn't write (`StoreActor.applySyncedPayload`): the store keeps its own.
    static let notWrittenBySync: Set<String> = ["historyChecks", "netWorthDays"]

    /// A digest of what a synced write writes, from `fingerprint`: equal for equal data in any order, `exportedAt` and
    /// `notWrittenBySync` aside, so a store a merge reached matches the merged payload. Nil when it can't be worked out.
    static func digest(_ p: BackupPayload) -> String? {
        fingerprint(p).map(digest)
    }

    static func digest(_ lines: [String: [String]]) -> String {
        var hasher = SHA256()
        // Canonical JSON holds no raw newline or NUL, so these separators can't be confused with the data.
        for table in lines.keys.sorted() where !notWrittenBySync.contains(table) {
            hasher.update(data: Data(table.utf8))
            for line in lines[table] ?? [] {
                hasher.update(data: Data([0x0A]))
                hasher.update(data: Data(line.utf8))
            }
            hasher.update(data: Data([0x00]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func canonicalLines<T: Encodable>(_ values: [T]) throws -> [String] {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try values.map { String(decoding: try e.encode($0), as: UTF8.self) }.sorted()
    }
}
