import Foundation
import MoneyCore

/// What sync's steps read from the app, and ask of it (`DeviceSyncCoordinator.host`).
extension AppModel: DeviceSyncHost {
    func deleteReceivedItem(id: String) async throws {
        try await syncedStore.deleteItem(id: id)
    }

    /// Sync wrote the real store: it's read and worked out again, shown only while it's the session on screen.
    func reloadAfterSync() async {
        try? await real.pipeline.load()
        await real.pipeline.recompute()
    }

    var filesLocked: Bool { DeviceSyncExtras.filesLocked }

    var storeIO: DeviceSyncStoreIO {
        let store = syncedStore
        return DeviceSyncStoreIO(export: { try await store.exportForSync(now: Date()) },
                                 write: { try await store.applySyncedPayload($0, ifUnchangedSince: $1) })
    }
}
