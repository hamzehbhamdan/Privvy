import Foundation
import MoneyCore
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// Merging what arrived, and the deliveries that queue it.
extension DeviceSyncController {
    /// Merges the one bundle that counts (the bound device's newest; before binding, the newest or first) and applies
    /// it, through `DeviceSyncApply` (undo copy, journal, store, state, extras, in that order). Retried from a fresh
    /// export if an edit was saved while the merge was worked out, so it's never overwritten.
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
            filesReadThisCycle = true
            peerView.received(remote)
            finishInbox(upTo: taken)
            clearProblem()
            if merged.isFirstSync {
                setFirstSyncMessage(DeviceSyncSummary.firstSync(merged.report, before: merged.before, after: merged.after,
                                                                otherDevice: otherDevice, thisDevice: Device.model))
            }
            let changedCount = merged.changed ? 1 : 0
            log.info("merged, changed count \(changedCount, privacy: .public)")
            return
        }
        log.notice("merge put off: edits kept landing")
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
                self.noteListsReadable(!extras.unknownFolders.contains(DeviceSyncExtras.placeLists))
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

    func finishInbox(upTo count: Int) {
        let done = inbox.prefix(count)
        inbox.removeFirst(min(count, inbox.count))
        for item in done { item.waiter?.resume() }
    }

    func dropInbox() {
        let all = inbox
        inbox = []
        for item in all { item.waiter?.resume() }
    }

    // MARK: Deliveries

    static func decode(_ data: Data) async -> DeviceSyncBundle? {
        do {
            return try await Task.detached(priority: .utility) { try DeviceSyncCodec.decode(data) }.value
        } catch {
            // Validated before anything is written: a bundle that doesn't decode is dropped, the state untouched.
            let code = Self.code(error)
            log.error("bundle dropped, code \(code, privacy: .public)")
            return nil
        }
    }

    func receiveFromICloud(_ data: Data) async {
        guard isOn, mode == .iCloud, let bundle = await Self.decode(data) else { return }
        if let state, DeviceSyncPolicy.isFromAnotherDevice(bundle, state: state) {
            // Never merged, and never rebound on its own: the person chooses, by turning sync off and on.
            strayDeviceSeen = true
            setProblem(strayMessage)
            log.notice("bundle from a device this one isn't bound to was ignored")
            return
        }
        // Before binding, more bundles may follow (old installs): the newest is merged after a short quiet spell.
        let unbound = state != nil && state?.peerDeviceID == nil
        await deliver(bundle, waits: !unbound)
    }

    var strayMessage: String {
        "Another \(otherDevice) is syncing through iCloud. To sync with it instead, turn sync off and on again."
    }

    /// Clears the problem after a sync went through, except the note about another device, which stays until sync is
    /// turned off, and the one about unreadable place lists, which stays until they can be read.
    func clearProblem() {
        setProblem(strayDeviceSeen ? strayMessage : (listsUnreadable ? listsMessage : nil))
    }

    var listsMessage: String {
        "Your place lists couldn't be read on this \(Device.model). Review one to start syncing them again."
    }

    /// The extras were read: say so while the place lists can't be, and stop saying so once they can.
    func noteListsReadable(_ readable: Bool) {
        listsUnreadable = !readable
        if !readable, problem == nil { setProblem(listsMessage) }
        if readable, problem == listsMessage { setProblem(nil) }
    }

    func receiveFromPhone(_ hello: NearbyHello, _ data: Data) async {
        guard let bundle = await Self.decode(data), bundle.deviceID == hello.deviceID, bundle.role == .phone else { return }
        await deliver(bundle, waits: true)
    }

    /// Queues a bundle for the merge. Only the other kind of device, and once bound only that device (carry 21).
    func deliver(_ bundle: DeviceSyncBundle, waits: Bool) async {
        guard isOn, bundle.role != role, bundle.deviceID != state?.deviceID else { return }
        if let peer = state?.peerDeviceID, bundle.deviceID != peer { return }
        guard waits else {
            inbox.append(Inbound(bundle: bundle, waiter: nil))
            coalesce?.cancel()
            coalesce = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                self?.request { $0.merge = true }
            }
            return
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            inbox.append(Inbound(bundle: bundle, waiter: c))
            request { $0.merge = true }
        }
    }
}
