import Foundation
import MoneyCore
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// What Settings › Sync (and Delete all data, and removing a bank) call.
extension DeviceSyncController {
    /// Turns sync on (iCloud or Nearby) or off. Choosing iCloud checks the account first and stays as it was if
    /// there isn't one. Then `DeviceSyncCoordinator.turnOn`: leaving one way for the other keeps what sync remembers,
    /// the group included (it's the same on either transport, so switching needs no new join); turning on from off, a
    /// device that may lead and has no group creates one, and any other waits to be added. Once on, a cycle runs.
    func setMode(_ newMode: DeviceSyncMode) async {
        guard let app, !app.isDemo, newMode != mode else { return }
        guard newMode != .off else {
            await turnOff(removeSyncedBanks: false)
            return
        }
        guard await gate.enter() else { return }
        if newMode == .iCloud {
            await checkICloud()
            guard iCloudAvailable == true else {
                #if DEBUG
                if AppProfile.isSyncTest {
                    setProblem("The sync test profile syncs only Nearby.")
                    gate.leave()
                    return
                }
                #endif
                setProblem("Sign in to iCloud on this \(Device.model) to sync through iCloud.")
                gate.leave()
                return
            }
        }
        switch await core.turnOn(newMode) {
        case .stayed:
            break
        case .notReady:
            setProblem(stateDamaged ? lastProblem : ControllerError.notReady.errorDescription)
        case .on(let groupError):
            if let groupError { failed(groupError, in: .group) }
            registerForPushIfNeeded()
            gate.leave()
            request { $0.exchange = true }
            return
        }
        gate.leave()
    }

    /// Stops syncing. In iCloud mode this device's records are removed first (if iCloud can't be reached, its local
    /// files are deleted so a later turn-on starts clean). Then the group: on the main it closes, on a member it's Leave,
    /// and the keys go (`leaveGroup`). The state starts over, so turning on again is a fresh first sync.
    /// `removeSyncedBanks` deletes, here only, what came from the other device.
    func turnOff(removeSyncedBanks: Bool) async {
        guard let app, !app.isDemo else { return }
        guard await gate.enter() else { return }
        await turnOffHoldingGate(removeSyncedBanks: removeSyncedBanks, keepUndo: false)
        gate.leave()
    }

    /// Off and Leave, Delete all data and an iCloud account switch (which doesn't publish the main's close: CloudKit
    /// would put it in the new account) go through here; Undo first sync calls the same step from its own
    /// (`DeviceSyncCoordinator.turnOff`).
    func turnOffHoldingGate(removeSyncedBanks: Bool, keepUndo: Bool, publishClose: Bool = true) async {
        await core.turnOff(removeSyncedBanks: removeSyncedBanks, keepUndo: keepUndo, publishClose: publishClose)
    }

    /// Puts back what this device had before the first sync, and turns sync off, while Settings offers it
    /// (`DeviceSyncCoordinator.undoFirstSync`). This device's own banks and statements stay as they are now, with
    /// every row, rows a refresh saves while it runs included. If it doesn't finish, it can be tried again with sync
    /// off, from the same starting point, for as long as the copy is kept.
    func undoFirstSync() async {
        guard canUndoFirstSync, let app, !app.isDemo, files != nil else { return }
        guard await gate.enter() else { return }
        defer { gate.leave() }
        await core.undoFirstSync()
    }

    /// A bank or imported statement was removed here: the other device removes it too; with sync off only what this
    /// device owns (`DeviceSyncCoordinator.recordRemoval`). Nothing is recorded where sync was never on.
    func recordRemoval(itemID: String) { core.recordRemoval(itemID: itemID) }

    /// Delete all data ran (sync was turned off first): the records keep what the other device needs to let its copies
    /// go (`DeviceSyncCoordinator.deletedAllData`). Nothing is recorded where sync was never on.
    func deletedAllData(_ outcome: DeviceSyncDeleteAll) { core.deletedAllData(outcome) }

    /// A backup replaced the store's items: each item this device owned that's gone gets an owner's removal, on or off
    /// (`DeviceSyncCoordinator.restoredBackup`). Nothing is recorded where sync was never on.
    func restoredBackup(before: [Item], after: [Item]) { core.restoredBackup(before: before, after: after) }

    /// An account the other device added, with sync on or off (`DeviceSyncPolicy.isPeersCopy`): its statements are
    /// imported there.
    func isPeersCopy(_ itemID: String) -> Bool {
        guard let app, !app.isDemo else { return false }
        if isOn && receivedItemIDs.contains(itemID) { return true }
        return DeviceSyncPolicy.isPeersCopy(itemID, state: state ?? savedStateWhileOff())
    }

    /// Unpair: Off (on the main the group closes, on a member it's Leave). Turning on again is a fresh first sync. On
    /// the Mac, `removeSyncedBanks` also deletes, here only, what came from the iPhone.
    func unpair(removeSyncedBanks: Bool = false) async {
        await turnOff(removeSyncedBanks: removeSyncedBanks)
    }

    func dismissFirstSyncMessage() { setFirstSyncMessage(nil) }

    /// Words for an error one of these actions threw, for Settings.
    static func sentence(for error: Error, during moment: DeviceSyncWording.Moment) -> String {
        if let e = error as? ControllerError, let text = e.errorDescription { return text }
        return DeviceSyncWording.problem(for: error, during: moment, thisDevice: Device.model,
                                         otherDevice: Device.isMac ? "iPhone" : "Mac")
    }

    /// The other device's items, for the background refresh's recompute, which runs without the controller: read
    /// from the saved state.
    nonisolated static func receivedItemsInBackground() -> Set<String> {
        guard savedMode() != .off, let files = try? AppProfile.deviceSyncFiles(),
              let s = DeviceSyncState.read(from: files.state).state else { return [] }
        // A merge the app stopped in the middle of counts too: its items may be in the store already.
        let cutShort = (try? DeviceSyncJournal.read(from: files.journal))?.after.receivedItemIDs ?? []
        return s.receivedItemIDs.union(cutShort)
    }
}
