import Foundation
import MoneyCore
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// What Settings › Sync (and Delete all data, and removing a bank) call.
extension DeviceSyncController {
    /// Turns sync on (iCloud or Nearby) or off. Choosing iCloud checks the account first and stays as it was if
    /// there isn't one. Leaving one way for the other keeps what sync remembers.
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
        if mode == .iCloud { await leaveICloud() }
        stopListener()
        guard loadState() != nil else {
            setProblem(stateDamaged ? problem : ControllerError.notReady.errorDescription)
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
        setPaired(newMode == .nearby && pairings.load() != nil)
        peerView = DeviceSyncPeerView()
        registerForPushIfNeeded()
        gate.leave()
        request { $0.exchange = true }
    }

    /// Stops syncing. In iCloud mode this device's records are removed first (if iCloud can't be reached, its local
    /// files are deleted so a later turn-on starts clean). The pairing is forgotten and the state starts over, so
    /// turning on again is a fresh first sync. `removeSyncedBanks` deletes, here only, what came from the other device.
    func turnOff(removeSyncedBanks: Bool) async {
        guard let app, !app.isDemo else { return }
        guard await gate.enter() else { return }
        await turnOffHoldingGate(removeSyncedBanks: removeSyncedBanks, keepUndo: false)
        gate.leave()
    }

    func turnOffHoldingGate(removeSyncedBanks: Bool, keepUndo: Bool) async {
        guard let app else { return }
        let received = state?.receivedItemIDs ?? []
        debounce?.cancel()
        cycles.cancelRetry()
        coalesce?.cancel()
        // While the mode still says iCloud, so the transport can be made to remove the records.
        if mode == .iCloud { await leaveICloud() }
        saveMode(.off)
        stopListener()
        pairings.delete()
        setPaired(false)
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

    /// Forgets the Nearby pairing. Like turning sync off ("each device keeps what it has"): pairing again is a fresh
    /// first sync. On the Mac, `removeSyncedBanks` also deletes, here only, what came from the iPhone.
    func unpair(removeSyncedBanks: Bool = false) async {
        await turnOff(removeSyncedBanks: removeSyncedBanks)
    }

    /// Saves the pairing in the Keychain. A failure logs the OSStatus code only, never the pairing, key or IDs.
    private func savePairing(_ pairing: NearbyPairing) throws {
        do {
            try pairings.save(pairing)
        } catch {
            if case VaultError.keychain(let status) = error {
                log.error("Pairing save failed: \(Int(status), privacy: .public)")
            }
            throw error
        }
    }

    /// Mac: a new pairing for the QR code. Only when the person asks for one. It changes nothing else: the iPhone
    /// bound before (by iCloud or Nearby) is let go but remembered (`letPeerGo`), so that iPhone scanning the code
    /// carries on where they were, and a different one gets a fresh first sync as it binds (`DeviceSyncApply`).
    func makePairing() async throws -> NearbyPairing {
        guard let app, !app.isDemo else { throw ControllerError.demo }
        guard role == .mac else { throw ControllerError.wrongDevice }
        guard let state = loadState() else { throw ControllerError.notReady }
        let pairing = NearbyPairing.generate(macDeviceID: state.deviceID)
        try savePairing(pairing)
        setPaired(true)
        peerGate.reset()
        changeOutside { $0.letPeerGo() }
        publish()
        if mode == .nearby { request { $0.exchange = true } }
        return pairing
    }

    /// iPhone: saves the pairing read from the Mac's QR code. A code from a different Mac than the one this iPhone
    /// synced with (by iCloud or Nearby) starts sync over first (`startOverForNewPeer`): a fresh first sync, never a
    /// quiet switch. The same Mac's code carries on where they were.
    func pair(qrString: String) async throws {
        guard let app, !app.isDemo else { throw ControllerError.demo }
        guard role == .phone else { throw ControllerError.wrongDevice }
        let pairing = try NearbyPairing(qrString: qrString)
        guard let state = loadState() else { throw ControllerError.notReady }
        if DeviceSyncPolicy.startsOverBeforePairing(state, with: pairing.macDeviceID) {
            try await startOverForNewPeer()
            guard loadState() != nil else { throw ControllerError.notReady }
        }
        // What came from another Mac is this iPhone's own before its first bundle to this one, so that bundle carries it.
        if let current = loadState(), DeviceSyncPolicy.releasesCopies(current, binding: pairing.macDeviceID) {
            changeOutside { $0.releaseCopies(notFrom: pairing.macDeviceID) }
        }
        try savePairing(pairing)
        setPaired(true)
        peerView = DeviceSyncPeerView()
        cycles.resetRetries()
        publish()
        if mode == .nearby { request { $0.exchange = true; $0.userStarted = true } }
    }

    /// iPhone, pairing with a different Mac than the one it synced with: sync goes off (each device keeps what it has,
    /// the old pairing and records are forgotten; what came from the old Mac becomes this iPhone's own as it binds the
    /// new one), then Nearby comes back on, so the new pairing's first sync is a fresh one, with its undo copy and the
    /// duplicate-category collapse. (`DeviceSyncApply` makes the same check as it
    /// binds, so no path rebinds silently.)
    private func startOverForNewPeer() async throws {
        await turnOff(removeSyncedBanks: false)
        // Sync was busy and nothing changed: it's as it was.
        guard mode == .off else { throw ControllerError.busy }
        await setMode(.nearby)
        // Off, with the old pairing gone: say so.
        guard mode == .nearby else { throw ControllerError.turnedOff }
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
