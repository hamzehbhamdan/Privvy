import Foundation
import MoneyCore
import os

private let log = Logger(subsystem: AppIdentity.main.baseID, category: "devicesync")

/// What the coordinator's cycle runs on here: the app's readiness and the real reads and writes.
extension DeviceSyncController: DeviceSyncCycleHost {
    var appMayRunCycle: Bool {
        guard let app, app.phase == .ready, !paused else { return false }
        return !(mode == .iCloud && core.iCloudSignedOut)
    }
}

/// Merging what arrived, and the deliveries that queue it.
extension DeviceSyncController {
    /// After the coordinator's `mergeArrived` (merged, the app reloaded if the merge changed something, then the
    /// bundles taken let go, or held for the unlock if the phone was locked), what the screen shows: the problem line
    /// clears. A merge that fails (the store couldn't be written, or something kept being saved here meanwhile) is
    /// asked for again on the queue's merge backoff, and from the second failure in a row the person is told.
    func mergeEnded(_ outcome: DeviceSyncCoordinator.MergeOutcome) async {
        switch outcome {
        case .nothing:
            return
        case .failed(let error):
            failed(error, in: .merge)
            mergeFailed(error)
            // Cut short after the store may have been written (its journal is left): the screen shows what it holds.
            if journalFileExists() { try? await app?.reload() }
        case .putOff:
            log.notice("merge put off: edits kept landing")
            mergeFailed(nil)
        case .merged(let merged, _, _):
            cycles.mergeWentThrough()
            if merged.lockedFolders.isEmpty { filesReadThisCycle = true }
            clearProblem()
            // The merge's state is on disk (`commitNow`).
            await letGoOfUnreadableFolders(after: merged.state)
            if merged.isFirstSync {
                setFirstSyncMessage(DeviceSyncSummary.firstSync(merged.report, before: merged.before, after: merged.after,
                                                                otherDevice: otherDevice, thisDevice: Device.model))
            }
            let changedCount = merged.changed ? 1 : 0
            log.info("merged, changed count \(changedCount, privacy: .public)")
        }
    }

    /// A merge failed (`error`), or was put off because edits kept landing (nil). Counted and asked for again on the
    /// queue's merge backoff, and said from the second in a row. Not for what only an unlock fixes (files that can't be
    /// read yet: the unlock asks for the merge) or a damaged journal (sync has stopped).
    private func mergeFailed(_ error: Error?) {
        if error as? DeviceSyncError == .filesUnavailable || error is DeviceSyncJournal.Damaged { return }
        let attempt = cycles.mergeFailed()
        log.notice("merge failed, attempt \(attempt)")
        if let sentence = DeviceSyncWording.mergeProblem(afterFailures: attempt, otherDevice: otherDevice), !strayDeviceSeen {
            setProblem(sentence)
        }
    }

    /// The real reads and writes, for `DeviceSyncApply`. Writes of the state go through the save chain, with any change
    /// made outside the cycle since `seq` put back on top.
    func io(since seq: Int) -> DeviceSyncIO {
        let store = app?.syncedStore
        let files = self.files
        return DeviceSyncIO(
            exportStore: {
                guard let store else { throw ControllerError.notReady }
                return try await store.exportForSync(now: Date())
            },
            writeStore: { payload, mark in
                guard let store else { throw ControllerError.notReady }
                return try await store.applySyncedPayload(payload, ifUnchangedSince: mark)
            },
            readExtras: { @MainActor [weak self] in
                guard let self, let app = self.app else { throw ControllerError.notReady }
                let extras = try await DeviceSyncExtras.collect(app: app)
                self.noteReadable(extras)
                return extras
            },
            writeExtras: { @MainActor [weak self] extras in
                guard let self, let app = self.app else { throw ControllerError.notReady }
                try await self.writeExtras(extras, app: app)
            },
            saveState: { @MainActor [weak self] s in
                guard let self else { throw ControllerError.notReady }
                try await self.core.commitNow(s, since: seq)
            },
            undoExists: {
                guard let files else { return false }
                return FileManager.default.fileExists(atPath: files.undo.path)
            },
            loadUndo: {
                guard let files else { return nil }
                return DeviceSyncUndo.load(from: files.undo)
            },
            saveUndo: { copy in
                guard let files else { throw ControllerError.notReady }
                try DeviceSyncUndo.save(copy, to: files.undo)
            },
            deleteUndo: {
                if let files { DeviceSyncUndo.delete(at: files.undo) }
            },
            readJournal: {
                guard let files else { return nil }
                return try DeviceSyncJournal.read(from: files.journal)
            },
            saveJournal: { [weak self] journal in
                guard let files else { throw ControllerError.notReady }
                await self?.countAsReceived(journal.after.receivedItemIDs)
                try journal.save(to: files.journal)
            },
            deleteJournal: {
                if let files { try DeviceSyncJournal.delete(at: files.journal) }
            })
    }

    /// Sync's own write of the values kept outside the store (`DeviceSyncExtras.apply`), which isn't a change made
    /// here: the shared settings it writes are what `defaultsChanged` compares with from now on, and the place lists'
    /// and Ask's writes don't tell (`notify: false`, `AskChatStore.applySynced`).
    func writeExtras(_ extras: SyncExtras, app: AppModel, puttingBack: Bool = false) async throws {
        settingsSeen = DeviceSyncExtrasCodec.decodeSettings(extras.values)
        try await DeviceSyncExtras.apply(extras, app: app, puttingBack: puttingBack)
    }

    // MARK: Deliveries

    var strayMessage: String {
        "Another \(otherDevice) is syncing through iCloud. To sync with it instead, turn sync off and on again."
    }

    /// Clears the problem after a sync went through, except the note about another device, which stays until sync is
    /// turned off, and the ones about unreadable place lists or saved layouts, which stay until they can be read.
    func clearProblem() {
        setProblem(strayDeviceSeen ? strayMessage : unreadableMessage)
    }

    /// The note while a folder can't be read here, or nil.
    var unreadableMessage: String? { DeviceSyncWording.unreadable(unreadableFolders, device: Device.model) }

    /// The extras were read: say so while a folder can't be, and stop saying so once it can. A locked one (an iPhone)
    /// says nothing either way, and neither does Ask with its switch off here (it isn't meant to sync). Any other
    /// problem showing stays.
    func noteReadable(_ read: SyncExtras) {
        let shown = unreadableMessage
        var unreadable = read.unreadableFolders
        if !AskChatStore.syncSwitch.readsAsk { unreadable.remove(DeviceSyncExtras.ask) }
        unreadableFolders = unreadableFolders.intersection(read.lockedFolders).union(unreadable)
        if lastProblem == shown { setProblem(unreadableMessage) }
    }

    /// Damaged place lists (`MerchantMatchFile`), a set-aside statement-format library (`ImportLibraryFile`) and a
    /// set-aside Ask conversations file (`AskChatStore`) are unknown to sync until the state on disk (`saved`) holds no
    /// stamp in their folder (`SyncExtras.mayLetGo`). Then none is left to mark deleted: the damage or set-aside ends,
    /// what's there now (anything saved meanwhile) is read again and sent, and the other device's come back.
    func letGoOfUnreadableFolders(after saved: DeviceSyncState) async {
        var letGo = false
        let mayLetGo = { (folder: String) in SyncExtras.mayLetGo(folder, after: saved) }
        if let file = ImportLibrary.file, file.isSetAside, mayLetGo(DeviceSyncExtras.importFormats) {
            file.endSetAside()
            log.notice("saved layouts set aside: sync let go of them")
            letGo = true
        }
        if unreadableFolders.contains(DeviceSyncExtras.placeLists), mayLetGo(DeviceSyncExtras.placeLists), let app,
           await app.syncedMerchantMatcher.endDamage() {
            log.notice("place lists damaged: sync let go of them")
            letGo = true
        }
        if unreadableFolders.contains(DeviceSyncExtras.ask), mayLetGo(DeviceSyncExtras.ask), let app,
           app.askChats.letSyncGoOfAside() {
            log.notice("Ask conversations set aside: sync let go of them")
            letGo = true
        }
        // The switch was turned off: that time ends once a look that found Ask unknown is saved (`AskSyncSwitch`).
        if AskChatStore.letSyncGoOfOffTime(after: saved) {
            log.notice("Ask sync was off: sync let go of that time")
            letGo = true
        }
        if letGo { cycles.request { $0.send = true } }
    }

    /// The member's bundle, under the engine ID and role its hello (checked against the roster) gave, if the
    /// coordinator takes it (`DeviceSyncCoordinator.receiveFromPhone`): queued for the merge, and the session waits
    /// until it's merged or let go.
    func receiveFromPhone(_ hello: NearbySessionHello, _ data: Data) async {
        guard let bundle = await core.receiveFromPhone(hello, data) else { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            core.queue(bundle, done: { c.resume() })
            cycles.request { $0.merge = true }
        }
    }
}
