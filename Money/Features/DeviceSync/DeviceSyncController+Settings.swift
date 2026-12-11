import Foundation
import MoneyCore
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// What Settings › Sync (and Delete all data, and removing a bank) call.
extension DeviceSyncController {
    /// Turns sync on (iCloud or Nearby) or off. Choosing iCloud checks the account first and stays as it was if
    /// there isn't one. Leaving one way for the other keeps what sync remembers, the group included (it's the same on
    /// either transport, so switching needs no new join). Turning on from off, a device that may lead and has no group
    /// creates one; any other waits to be added.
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
        let turningOn = mode == .off
        if mode == .iCloud {
            // Leaving iCloud turns the recovery key off first, with its rekey: its seals are iCloud's only (§8). If the
            // key can't be turned off, iCloud isn't left (its seals would stay with the key on).
            if isRecoveryOn, !(await turnOffRecoveryHoldingGate()) {
                gate.leave()
                return
            }
            await leaveICloud()
        }
        stopListener()
        guard loadState() != nil else {
            setProblem(stateDamaged ? lastProblem : ControllerError.notReady.errorDescription)
            gate.leave()
            return
        }
        if turningOn {
            // A copy from before this turn-on (an undo that didn't finish) belongs to a sync that's over: this one
            // makes its own.
            if let files { DeviceSyncUndo.delete(at: files.undo) }
            AppProfile.defaults.removeObject(forKey: Self.undoStartedKey)
        }
        saveMode(newMode)
        setProblem(nil)
        strayDeviceSeen = false
        listsUnreadable = false
        layoutsUnreadable = false
        peerView = DeviceSyncPeerView()
        reloadGroup()
        if turningOn {
            do { try createGroupIfLeading() } catch { failed(error, in: .group) }
        }
        registerForPushIfNeeded()
        gate.leave()
        request { $0.exchange = true }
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

    /// Every way to Off goes through here: Off and Leave, Delete all data, Undo first sync and an iCloud account switch
    /// (which doesn't publish the main's close: CloudKit would put it in the new account).
    func turnOffHoldingGate(removeSyncedBanks: Bool, keepUndo: Bool, publishClose: Bool = true) async {
        guard let app else { return }
        let received = state?.receivedItemIDs ?? []
        debounce?.cancel()
        cycles.cancelRetry()
        coalesce?.cancel()
        // The group first, while the mode still says how to reach the other device and the iCloud transport is still
        // there to publish the main's close (carry 24). Then this device's iCloud bundles come down.
        await leaveGroup(publishClose: publishClose)
        if mode == .iCloud { await leaveICloud() }
        oldCopyPrompt = nil
        offerNewRecoveryKey = false
        pendingRecoveryKey = nil
        saveMode(.off)
        stopListener()
        endJoin()
        stopSpentJoins()
        joinProblem = nil
        peerGate.reset()
        dropInbox()
        peerView = DeviceSyncPeerView()
        cycles.resetRetries()
        cycles.mergeWentThrough()
        listenerPolicy.resetFailures()
        iCloudSignedOut = false
        strayDeviceSeen = false
        if removeSyncedBanks {
            // No removal stamp: the other device keeps them.
            for id in received { try? await app.syncedStore.deleteItem(id: id) }
        }
        resetState()
        if !keepUndo {
            if let files { DeviceSyncUndo.delete(at: files.undo) }
            AppProfile.defaults.removeObject(forKey: Self.undoStartedKey)
            AppProfile.defaults.removeObject(forKey: Self.undoClockKey)
        }
        setFirstSyncMessage(nil)
        setProblem(nil)
        listsUnreadable = false
        layoutsUnreadable = false
        refreshGroup()
        publish()
        if removeSyncedBanks && !received.isEmpty {
            try? await app.reload()
            await app.recompute()
        }
    }

    /// Puts back what this device had before the first sync, and turns sync off. This device's own banks and
    /// statements stay as they are now, with every row (`DeviceSyncUndo.restoredPayload`), rows a refresh saves while
    /// it runs included: it's written with the store's checked write and worked out again if a save landed
    /// (`DeviceSyncUndo.restore`). If it doesn't finish, it can be tried again with sync off, from the same starting
    /// point, for as long as the copy is kept.
    func undoFirstSync() async {
        guard canUndoFirstSync, let app, !app.isDemo, let files else { return }
        guard await gate.enter() else { return }
        defer { gate.leave() }
        let url = files.undo
        let undoStarted = AppProfile.defaults.object(forKey: Self.undoStartedKey) as? Date
        guard var copy = await Task.detached(priority: .userInitiated, operation: { DeviceSyncUndo.load(from: url) }).value,
              !undoClock(since: undoStarted ?? state?.firstSyncAt ?? copy.savedAt).isExpired else {
            setProblem("The copy from before the first sync is gone.")
            AppProfile.defaults.removeObject(forKey: Self.undoStartedKey)
            refreshUndo()
            return
        }
        // Tried again: the state it started from, since sync's own was reset when it turned sync off.
        let before = copy.stateBeforeUndo ?? state ?? copy.state
        if copy.stateBeforeUndo == nil {
            copy.stateBeforeUndo = before
            let saved = copy
            do {
                try await Task.detached(priority: .userInitiated) { try DeviceSyncUndo.save(saved, to: url) }.value
            } catch {
                failed(error, in: .undo)
                setProblem("Couldn't put back the data from before the first sync. Try again.")
                return
            }
            AppProfile.defaults.set(before.firstSyncAt ?? copy.savedAt, forKey: Self.undoStartedKey)
        }
        await turnOffHoldingGate(removeSyncedBanks: false, keepUndo: true)
        let store = app.syncedStore, started = copy
        do {
            let written = try await DeviceSyncUndo.restore(started, state: before, export: {
                try await store.exportForSync(now: Date())
            }, write: { payload, mark in
                try await store.applySyncedPayload(payload, ifUnchangedSince: mark)
            })
            if written {
                try await DeviceSyncExtras.apply(SyncExtras(copy.extras), app: app)
                settingsSeen = DeviceSyncExtras.sharedSettingsSnapshot()
                DeviceSyncUndo.delete(at: url)
                AppProfile.defaults.removeObject(forKey: Self.undoStartedKey)
                AppProfile.defaults.removeObject(forKey: Self.undoClockKey)
            } else {
                log.notice("undo put off: saves kept landing")
                setProblem("Couldn't put back the data from before the first sync. Try again.")
            }
        } catch {
            failed(error, in: .undo)
            setProblem("Couldn't put back the data from before the first sync. Try again.")
        }
        refreshUndo()
        try? await app.reload()
        await app.recompute()
    }

    /// A bank or imported statement was removed here: the other device removes it too. With sync off, only what this
    /// device owns (its banks on the iPhone, the statements it imported), delivered once sync is on again: only the
    /// owner can say an item is gone. Its removal of the other device's data isn't kept while off: each keeps what it
    /// has. Nothing is recorded where sync was never on.
    func recordRemoval(itemID: String) {
        guard let app, !app.isDemo else { return }
        let now = Date()
        if isOn {
            guard state != nil else { return }
            changeOutside { $0.recordRemoval(itemID: itemID, now: now) }
        } else {
            guard savedStateWhileOff() != nil else { return }
            changeOutside { $0.recordRemovalWhileOff(itemID: itemID, now: now) }
        }
    }

    /// Delete all data ran (sync was turned off first; `DeviceSyncDeleteAll`). Done: the records keep only this
    /// device's ID and an owner's removal of each item it held and owned, so the other device lets its copies go once
    /// they sync again. Stopped by a bank that couldn't be removed: an owner's removal of each bank already removed.
    /// Nothing is recorded where sync was never on.
    func deletedAllData(_ outcome: DeviceSyncDeleteAll) {
        guard let app, !app.isDemo, (isOn ? state : savedStateWhileOff()) != nil else { return }
        let now = Date()
        changeOutside { $0 = outcome.syncState(from: $0, now: now) }
    }

    /// A backup replaced the store's items (`before`, then `after`): each item this device owned that's gone gets an
    /// owner's removal, on or off, so the other device lets its copy go. Nothing is recorded where sync was never on.
    func restoredBackup(before: [Item], after: [Item]) {
        guard let app, !app.isDemo, (isOn ? state : savedStateWhileOff()) != nil else { return }
        let now = Date()
        changeOutside { $0.recordRemovalsOfOwnedItemsGone(before: before, after: after, now: now) }
    }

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
