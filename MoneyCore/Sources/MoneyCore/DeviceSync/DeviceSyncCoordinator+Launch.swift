import Foundation

/// What runs as the app opens: an apply cut short settled first, then sync started with the state, the keyring and
/// the group.
extension DeviceSyncCoordinator {
    /// At launch, before anything recomputes, with sync on and the journal of an apply cut short left (the app stopped
    /// in the middle of a merge): when a cycle may run, it's settled first (`settle`, with the gate held), so the items
    /// it brought count as received, and keep their categories, from the first recompute on. If it can't be settled
    /// yet (a locked iPhone), the items that merge brought, as its journal says: they count as received for as long as
    /// the journal is there. Nil otherwise.
    public func settleAtLaunch() async -> Set<String>? {
        guard isOn, let host, !host.isDemo, let storage, storage.journalFileExists() else { return nil }
        if canRun, await gate.enter() {
            let settled: Bool
            do {
                settled = try await settle()
            } catch {
                screen?.failed(error, in: .merge)
                settled = false
            }
            gate.leave()
            if settled { return nil }
        }
        return storage.readJournalFile()?.after.receivedItemIDs
    }

    /// Sync on, at launch or once the demo ends: the state is read, the keyring is read again (the screen and the
    /// listener follow), and a device that may lead starts its group (`createGroupAtLaunch`; a failure is logged).
    /// False with sync off or the demo running: nothing is read.
    @discardableResult
    public func activate() -> Bool {
        guard isOn, let host, !host.isDemo else { return false }
        _ = loadState()
        reloadKeyring()
        screen?.groupWasChanged()
        transports?.restartListener()
        do {
            try createGroupAtLaunch()
        } catch {
            screen?.failed(error, in: .group)
        }
        return true
    }
}
