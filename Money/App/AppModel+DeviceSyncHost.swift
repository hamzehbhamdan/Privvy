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
}
