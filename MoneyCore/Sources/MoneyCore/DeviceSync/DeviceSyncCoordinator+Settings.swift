import Foundation

/// What Settings › Sync turns: sync on, and the transport it runs over.
extension DeviceSyncCoordinator {
    /// What turning sync on, or moving it to another transport, came to.
    public enum TurnOnOutcome: Sendable {
        /// On, over the new transport. `groupError`: the group a device that may lead starts couldn't be made (it's
        /// tried again at the next launch, join or turn-on).
        case on(groupError: Error?)
        /// iCloud's recovery key couldn't be turned off, so iCloud wasn't left: the mode is as it was.
        case stayed
        /// The state couldn't be loaded (damaged, another role's, or locked until an unlock): the mode is as it was.
        case notReady
    }

    /// Sync on, or moved to another transport, with the gate held and the new transport checked (iCloud: signed in).
    /// Leaving iCloud turns its recovery key off first, then this device's bundles come down. The listener stops, and
    /// the state is loaded (made if there's none). Turning on from off, an undo copy left from before (an undo that
    /// didn't finish) belongs to a sync that's over and goes. Then the mode is saved, the screen's notes go, the peer
    /// view is forgotten and the keyring read again; turning on from off, a device that may lead and has no group makes
    /// one. Leaving one transport for the other keeps the records and the group: switching needs no new join.
    public func turnOn(_ newMode: DeviceSyncMode) async -> TurnOnOutcome {
        let turningOn = mode == .off
        if mode == .iCloud {
            guard await turnRecoveryOffHoldingGate() else { return .stayed }
            await transports?.leaveICloud()
        }
        transports?.stopListener()
        guard loadState() != nil else { return .notReady }
        if turningOn { storage?.deleteUndoCopy(clockToo: false) }
        saveMode(newMode)
        screen?.syncWasTurnedOn()
        peerView = DeviceSyncPeerView()
        reloadKeyring()
        screen?.groupWasChanged()
        transports?.restartListener()
        guard turningOn else { return .on(groupError: nil) }
        do {
            try createGroupIfLeading()
        } catch {
            return .on(groupError: error)
        }
        return .on(groupError: nil)
    }

    /// Off, with the gate held: every way to Off goes through here (Off and Leave, Delete all data, Undo first sync,
    /// an iCloud account switch, which doesn't publish the main's close). No cycle is asked for any more. The group
    /// goes first (`leaveGroup`), while the mode still says how to reach the other device and the iCloud transport is
    /// still there to publish the main's close; then this device's iCloud bundles come down. The
    /// mode is saved as off, the listener and the join codes stop, the Nearby gate, the inbox, the peer view and what
    /// the cycles learned are forgotten. `removeSyncedBanks` deletes, here only, what came from the other device (no
    /// removal stamp: it keeps them). The state starts over, so turning on again is a fresh first sync; the undo copy
    /// goes unless `keepUndo`.
    public func turnOff(removeSyncedBanks: Bool, keepUndo: Bool, publishClose: Bool) async {
        guard let host else { return }
        let received = state?.receivedItemIDs ?? []
        cycles?.cancelRetry()
        await leaveGroup(publishClose: publishClose)
        if mode == .iCloud { await transports?.leaveICloud() }
        pendingRecoveryKey = nil
        screen?.syncIsTurningOff()
        saveMode(.off)
        transports?.stopListener()
        transports?.stopJoins()
        peerGate.reset()
        dropInbox(except: [])
        peerView = DeviceSyncPeerView()
        cycles?.resetRetries()
        cycles?.mergeWentThrough()
        iCloudSignedOut = false
        if removeSyncedBanks {
            for id in received { try? await host.deleteReceivedItem(id: id) }
        }
        resetState()
        if !keepUndo { storage?.deleteUndoCopy(clockToo: true) }
        screen?.syncWasTurnedOff()
        if removeSyncedBanks && !received.isEmpty { await host.reloadAfterSync() }
    }

    /// Whether Settings offers Undo first sync: for 7 days after the first sync while the copy is kept, and with sync
    /// off while an undo that didn't finish can be tried again. The 7 days are counted by `undoClock`, not the clock's
    /// date. Past them the copy goes, with its note and its clock; before the first sync finished, a copy waiting for
    /// it is kept.
    public func undoOffered() -> Bool {
        guard let storage else { return false }
        let exists = storage.undoCopyExists()
        let started = storage.undoStarted()
        let since = started ?? (isOn ? state?.firstSyncAt : nil)
        let clock = exists ? since.map(storage.undoClock) : nil
        if let clock, !clock.isExpired { return true }
        guard exists, let goneSince = started ?? state?.firstSyncAt else { return false }
        if (clock?.since == goneSince ? clock : storage.undoClock(since: goneSince))?.isExpired == true {
            storage.deleteUndoCopy(clockToo: true)
        }
        return false
    }

    /// Undo first sync, with the gate held, once Settings offered it: puts back what this device had before the
    /// first sync, and turns sync off. The copy is read again and its 7 days checked again; gone, nothing changes. The
    /// first try saves the copy with the state it starts from, and notes the first sync it counts from, before sync
    /// turns off (which starts the state over), so a try again starts from the same point; if that save fails,
    /// nothing changes. Then Off (`turnOff`, the copy kept), then the copy written with the store's checked write,
    /// worked out again from a fresh read when a save landed (`DeviceSyncUndo.restore`): this device's own banks and
    /// statements stay as they are now, with every row. Written, the side data goes back too and the copy goes, with
    /// its note and its clock. Not written (saves kept landing, or a step failed), the copy and its note are kept, to
    /// try again with sync off. Either way the app reads the store again.
    public func undoFirstSync() async {
        guard let host, !host.isDemo, let storage else { return }
        let started = storage.undoStarted()
        guard var copy = await storage.loadUndoCopy(),
              !storage.undoClock(since: started ?? state?.firstSyncAt ?? copy.savedAt).isExpired else {
            screen?.undoCopyIsGone()
            storage.keepUndoStarted(nil)
            screen?.undoWasChanged()
            return
        }
        let before = copy.stateBeforeUndo ?? state ?? copy.state
        if copy.stateBeforeUndo == nil {
            copy.stateBeforeUndo = before
            do {
                try await storage.saveUndoCopy(copy)
            } catch {
                screen?.failed(error, in: .undo)
                screen?.undoDidNotFinish(savesKeptLanding: false)
                return
            }
            storage.keepUndoStarted(before.firstSyncAt ?? copy.savedAt)
        }
        await turnOff(removeSyncedBanks: false, keepUndo: true, publishClose: true)
        do {
            let io = host.storeIO
            let written = try await DeviceSyncUndo.restore(copy, state: before, export: io.export, write: io.write)
            if written {
                try await storage.putBackExtras(SyncExtras(copy.extras))
                storage.deleteUndoCopy(clockToo: true)
            } else {
                screen?.undoDidNotFinish(savesKeptLanding: true)
            }
        } catch {
            screen?.failed(error, in: .undo)
            screen?.undoDidNotFinish(savesKeptLanding: false)
        }
        screen?.undoWasChanged()
        await host.reloadAfterSync()
    }
}
