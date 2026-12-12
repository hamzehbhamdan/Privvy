import Foundation
import MoneyCore

/// What sync's steps read from the app, and ask of it (`DeviceSyncCoordinator.host`).
extension AppModel: DeviceSyncHost {
    func deleteReceivedItem(id: String) async throws {
        try await syncedStore.deleteItem(id: id)
    }

    func reloadAfterSync() async {
        try? await reload()
        await recompute()
    }

    var storeIO: DeviceSyncStoreIO {
        let store = syncedStore
        return DeviceSyncStoreIO(export: { try await store.exportForSync(now: Date()) },
                                 write: { try await store.applySyncedPayload($0, ifUnchangedSince: $1) })
    }
}
