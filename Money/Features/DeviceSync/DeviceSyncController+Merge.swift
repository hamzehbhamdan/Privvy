import Foundation
import MoneyCore
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// Merging what arrived, and the deliveries that queue it.
extension DeviceSyncController {
    /// Merges the one bundle that counts (the bound device's newest; before binding, the newest or first) and applies
    /// it, through `DeviceSyncApply` (undo copy, journal, store, state, extras, in that order). Retried from a fresh
    /// export if an edit was saved while the merge was worked out, so it's never overwritten. A merge that fails (the
    /// store couldn't be written, or edits kept landing) is asked for again on the queue's merge backoff, and from the
    /// second failure in a row the person is told. One made while the phone was locked is held for the unlock.
    func mergeArrived() async {
        guard let app else { return }
        defer { applying = false }
        for _ in 1...5 {
            guard canRun, !Task.isCancelled, let (snapshot, seq) = takeSnapshot() else { return }
            let taken = inbox.count
            guard let remote = DeviceSyncPolicy.pickBundle(inbox.map(\.bundle), state: snapshot,
                                                          newestWhenUnbound: mode == .iCloud) else {
                finishInbox(upTo: taken)
                return
            }
            let result: DeviceSyncApplyResult
            do {
                result = try await DeviceSyncApply.mergeAndApply(remote, state: snapshot, io: io(since: seq), now: Date())
            } catch {
                // The bundle stays queued (its delivery waits) and is tried again on the next cycle. If the store was
                // written, the journal brings everything else in line first.
                failed(error, in: .merge)
                mergeFailed(error)
                if applying { try? await app.reload() }
                return
            }
            guard case .merged(let merged) = result else {
                applying = false
                continue
            }
            if merged.changed {
                try? await app.reload()
                await app.recompute()
            }
            applying = false
            peerView.received(remote)
            cycles.mergeWentThrough()
            if merged.lockedFolders.isEmpty {
                filesReadThisCycle = true
                finishInbox(upTo: taken)
            } else {
                holdForUnlock(upTo: taken)
            }
            clearProblem()
            // The merge's state is on disk (`commitNow`).
            endLayoutsSetAside(after: merged.state)
            await endListsDamage(after: merged.state)
            if merged.isFirstSync {
                setFirstSyncMessage(DeviceSyncSummary.firstSync(merged.report, before: merged.before, after: merged.after,
                                                                otherDevice: otherDevice, thisDevice: Device.model))
            }
            let changedCount = merged.changed ? 1 : 0
            log.info("merged, changed count \(changedCount, privacy: .public)")
            return
        }
        log.notice("merge put off: edits kept landing")
        mergeFailed(nil)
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

    /// Merged while the phone was locked: the place lists and statement formats in it couldn't be taken. The bundles
    /// taken stay unacknowledged, held for a merge again once the phone is unlocked (`cycle` puts them back), so a newer
    /// edit of the other device's waiting in them isn't missed; their deliveries don't wait meanwhile. If the app stops
    /// first, iCloud delivers them again at the next launch.
    func holdForUnlock(upTo count: Int) {
        let taken = inbox.prefix(count)
        inbox.removeFirst(min(count, inbox.count))
        for var item in taken {
            item.waiter?.resume()
            item.waiter = nil
            heldForUnlock.append(item)
        }
        let heldCount = heldForUnlock.count
        log.info("merged while locked, held count \(heldCount)")
    }

    /// Settles an apply that was cut short, if there's one. False if sync can't go on (it couldn't be read).
    func settle() async -> Bool {
        guard let (snapshot, seq) = takeSnapshot() else { return false }
        do {
            _ = try await DeviceSyncApply.recover(snapshot, io: io(since: seq))
            return true
        } catch {
            failed(error, in: .merge)
            return false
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
            writeStore: { [weak self] payload, mark in
                guard let store, let self else { throw ControllerError.notReady }
                await self.willWriteStore()
                return try await store.applySyncedPayload(payload, ifUnchangedSince: mark)
            },
            readExtras: { @MainActor [weak self] in
                guard let self, let app = self.app else { throw ControllerError.notReady }
                let extras = try await DeviceSyncExtras.collect(app: app)
                // Locked (an iPhone) says nothing about whether a folder can be read once it's unlocked.
                func readable(_ folder: String) -> Bool? {
                    extras.lockedFolders.contains(folder) ? nil : !extras.unknownFolders.contains(folder)
                }
                self.noteReadable(lists: readable(DeviceSyncExtras.placeLists),
                                  layouts: readable(DeviceSyncExtras.importFormats))
                return extras
            },
            writeExtras: { @MainActor [weak self] extras in
                guard let self, let app = self.app else { throw ControllerError.notReady }
                // Its own writes aren't changes made here. Back to how it was after, so a write by a recovery (outside
                // a merge, which clears it itself) doesn't leave changes ignored.
                let was = self.applying
                self.applying = true
                defer { self.applying = was }
                try await DeviceSyncExtras.apply(extras, app: app)
                self.settingsSeen = DeviceSyncExtras.sharedSettingsSnapshot()
            },
            saveState: { @MainActor [weak self] s in
                guard let self else { throw ControllerError.notReady }
                try await self.commitNow(s, since: seq)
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

    /// The store write starts: the reload it leads to mustn't send anything back.
    private func willWriteStore() {
        applying = true
    }

    /// The bundles taken are done with (merged, or replaced by the one merged): iCloud counts them delivered from now
    /// on (`ICloudTransport.acknowledge`), and their deliveries stop waiting.
    func finishInbox(upTo count: Int) {
        let done = inbox.prefix(count)
        inbox.removeFirst(min(count, inbox.count))
        for item in done { finish(item) }
    }

    /// Everything queued or held is let go (sync off, another iCloud account).
    func dropInbox() {
        let all = inbox + heldForUnlock
        inbox = []
        heldForUnlock = []
        for item in all { finish(item) }
    }

    private func finish(_ item: Inbound) {
        if let handover = item.handover { transport?.acknowledge(handover) }
        item.waiter?.resume()
    }

    // MARK: Deliveries

    enum Decoded {
        case bundle(DeviceSyncBundle)
        /// Not a bundle: dropped.
        case malformed
        /// Made by a newer version of Finances: this one can't read it until it's updated.
        case newerVersion
    }

    /// Validated before anything is written: a bundle that doesn't decode is dropped, the state untouched. One from a
    /// newer version of Finances says so (m8): updating is the only fix.
    func decode(_ data: Data) async -> Decoded {
        do {
            return .bundle(try await Task.detached(priority: .utility) { try DeviceSyncCodec.decode(data) }.value)
        } catch {
            let code = Self.code(error)
            log.error("bundle dropped, code \(code, privacy: .public)")
            guard case DeviceSyncError.unsupportedVersion = error else { return .malformed }
            setProblem(Self.sentence(for: error, during: .syncing))
            return .newerVersion
        }
    }

    /// A bundle iCloud handed over. Acknowledged once merged (or replaced, or turned away); until then a relaunch hands
    /// it over again. One from a newer version isn't: once this device is updated, the next launch merges it.
    func receiveFromICloud(_ data: Data, handover: ICloudTransport.Handover) async {
        guard isOn, mode == .iCloud else { transport?.acknowledge(handover); return }
        let bundle: DeviceSyncBundle
        switch await decode(data) {
        case .bundle(let b): bundle = b
        case .malformed: transport?.acknowledge(handover); return
        case .newerVersion: return
        }
        if let state, DeviceSyncPolicy.isFromAnotherDevice(bundle, state: state) {
            // Never merged, and never rebound on its own: the person chooses, by turning sync off and on.
            strayDeviceSeen = true
            setProblem(strayMessage)
            log.notice("bundle from a device this one isn't bound to was ignored")
            transport?.acknowledge(handover)
            return
        }
        // Before binding, more bundles may follow (old installs): the newest is merged after a short quiet spell.
        let unbound = state != nil && state?.peerDeviceID == nil
        await deliver(bundle, waits: !unbound, handover: handover)
    }

    var strayMessage: String {
        "Another \(otherDevice) is syncing through iCloud. To sync with it instead, turn sync off and on again."
    }

    /// Clears the problem after a sync went through, except the note about another device, which stays until sync is
    /// turned off, and the ones about unreadable place lists or saved layouts, which stay until they can be read.
    func clearProblem() {
        setProblem(strayDeviceSeen ? strayMessage : unreadableMessage)
    }

    var listsMessage: String {
        "Your place lists couldn't be read on this \(Device.model), so they aren't syncing."
    }

    var layoutsMessage: String {
        "Your saved statement layouts couldn't be read on this \(Device.model), so they aren't syncing."
    }

    /// The note while the place lists or the saved layouts can't be read here (the lists first), or nil.
    var unreadableMessage: String? {
        listsUnreadable ? listsMessage : (layoutsUnreadable ? layoutsMessage : nil)
    }

    /// The extras were read: say so while the place lists or the saved layouts can't be, and stop saying so once they
    /// can. Nil: not known this time (the iPhone is locked). Any other problem showing stays.
    func noteReadable(lists: Bool?, layouts: Bool?) {
        let notes = [nil, listsMessage, layoutsMessage]
        if let lists { listsUnreadable = !lists }
        if let layouts { layoutsUnreadable = !layouts }
        if notes.contains(problem) { setProblem(unreadableMessage) }
    }

    /// A set-aside statement-format library (`ImportLibraryFile`) is unknown to sync until the state on disk (`saved`)
    /// holds no stamp of a saved layout. Then none is left to mark deleted: the set-aside ends, the layouts are read
    /// again and sent, and the other device's come back.
    func endLayoutsSetAside(after saved: DeviceSyncState) {
        guard let file = ImportLibrary.file, file.isSetAside, ImportLibraryFile.setAsideMayEnd(after: saved) else { return }
        file.endSetAside()
        log.notice("saved layouts set aside: sync let go of them")
        request { $0.send = true }
    }

    /// Damaged place lists (`MerchantMatchFile`) are unknown to sync until the state on disk (`saved`) holds no stamp of
    /// a list. Then none is left to mark deleted: the damage ends, the lists here (any the person saved meanwhile) are
    /// read again and sent, and the other device's come back. A list the person saves doesn't end it.
    func endListsDamage(after saved: DeviceSyncState) async {
        guard listsUnreadable, MerchantMatchFile.damageMayEnd(after: saved), let app,
              await app.syncedMerchantMatcher.endDamage() else { return }
        log.notice("place lists damaged: sync let go of them")
        request { $0.send = true }
    }

    func receiveFromPhone(_ hello: NearbyHello, _ data: Data) async {
        guard case .bundle(let bundle) = await decode(data), bundle.deviceID == hello.deviceID, bundle.role == .phone
        else { return }
        await deliver(bundle, waits: true)
    }

    /// Queues a bundle for the merge. Only the other kind of device, and once bound only that device (carry 21). One
    /// turned away is done with: its iCloud handover is acknowledged.
    func deliver(_ bundle: DeviceSyncBundle, waits: Bool, handover: ICloudTransport.Handover? = nil) async {
        let bound = state?.peerDeviceID
        guard isOn, bundle.role != role, bundle.deviceID != state?.deviceID, bound == nil || bundle.deviceID == bound else {
            if let handover { transport?.acknowledge(handover) }
            return
        }
        guard waits else {
            inbox.append(Inbound(bundle: bundle, waiter: nil, handover: handover))
            coalesce?.cancel()
            coalesce = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                self?.request { $0.merge = true }
            }
            return
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            inbox.append(Inbound(bundle: bundle, waiter: c, handover: handover))
            request { $0.merge = true }
        }
    }
}
