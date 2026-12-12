import Foundation

/// Delete all data, in the order that keeps the other device right. `AppModel.deleteAllData` and the two-device
/// simulation both run this, so they can't drift apart.
///
/// What the store holds is read before anything goes. Removing a bank (`removeBank`: at its provider, which deletes it
/// from the store too) would otherwise leave the iPhone's banks out of what it held, and the other device would keep
/// its copies for good. If a bank can't be removed, nothing else is deleted, and the banks removed before it still get
/// their owner's removal.
public struct DeviceSyncDeleteAll: Sendable {
    /// Everything the store held before anything was removed.
    public let held: [Item]
    /// The banks removed.
    public let removed: [String]
    /// The banks that couldn't be removed. When any couldn't, nothing else was deleted.
    public let failed: [Item]
    /// Those of `failed` refused because a sync of the bank was under way (`SyncError.alreadySyncing`): they only need
    /// it to finish.
    public let syncing: Set<String>
    /// Why the store couldn't delete the rest (after every bank was removed), or nil.
    public let storeError: String?

    /// Every bank removed and the store emptied.
    public var deletedEverything: Bool { failed.isEmpty && storeError == nil }

    /// The banks Delete all data removes at their provider first: those linked on this device (`linkedHere`: it holds
    /// their sign-in). Any other bank is a copy from the other device (a Mac whose sync was turned off or undone): it's
    /// deleted from the store with the rest, so no provider call, and no provider keys, are needed for it. Imported
    /// statements never are.
    public static func banksToDisconnect(_ items: [Item], linkedHere: (String) -> Bool) -> [Item] {
        items.filter { !$0.isImported && linkedHere($0.id) }
    }

    /// Reads what the store holds, removes `banks` one by one, then (if all went) deletes everything in the store.
    /// Throws only when the store can't be read, before anything was removed.
    public static func run(store: StoreActor, banks: [Item],
                           removeBank: @Sendable (String) async throws -> Void) async throws -> DeviceSyncDeleteAll {
        let held = try await store.loadItems()
        var removed: [String] = [], failed: [Item] = [], syncing: Set<String> = []
        for bank in banks {
            do {
                try await removeBank(bank.id)
                removed.append(bank.id)
            } catch {
                failed.append(bank)
                if case .alreadySyncing = error as? SyncError { syncing.insert(bank.id) }
            }
        }
        var storeError: String?
        if failed.isEmpty {
            do { try await store.deleteAll() } catch { storeError = error.localizedDescription }
        }
        return DeviceSyncDeleteAll(held: held, removed: removed, failed: failed, syncing: syncing, storeError: storeError)
    }

    /// Sync's records afterwards (sync is off by then). Everything deleted: only this device's ID and an owner's
    /// removal of each item it owned (`afterDeletingAllData`). Stopped part way: an owner's removal of each bank
    /// removed, and the rest as it was.
    public func syncState(from state: DeviceSyncState, now: Date) -> DeviceSyncState {
        guard deletedEverything else {
            var s = state
            for id in removed { s.recordRemovalWhileOff(itemID: id, now: now) }
            return s
        }
        return state.afterDeletingAllData(items: held, now: now)
    }
}
