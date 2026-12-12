import Foundation

/// The restore with the recovery key on a new device (design §8; carries 9-14).
extension DeviceSyncCoordinator {
    /// Why a restore stopped, where `DeviceSyncError` has no case that says it.
    public enum RestoreFailure: Error, Equatable, Sendable {
        /// No iCloud account is signed in.
        case signedOut
        /// No copy of the old main's data opened.
        case noMainCopy
        /// The seals and the epoch record are of different epochs: one of the two isn't saved yet.
        case partlySaved
    }

    /// The restore, with the gate held. Only on a device that may lead, with no group (a keyring that can't be read is
    /// never "no group") and no bank linked here (the import replaces the store, and would leave a linked bank's login
    /// behind), with sync off or in iCloud mode, never in a demo:
    /// 1. everything in iCloud is fetched, and the recovery seal the key opens is opened (each is checked with the
    ///    key's MAC key first, so a seal for another key is refused before HPKE is touched), then the old group's roster
    ///    from its epoch record;
    /// 2. the old main's bundle is opened, and any other member's;
    /// 3. the host's `applyRestore` writes the old main's bank logins to this device's vault and its data to the store,
    ///    with the import's progress in `restoreProgress`; its shared settings and extras folders are written too;
    /// 4. sync's records carry on the old main's engine ID and session, with the stamps the restore made, so the other
    ///    members are no new peer, and this device's iCloud deletes still owed (an Off before may have left some);
    /// 5. iCloud is on, any other member's bundle merges as a normal first sync, a new group starts with this device as
    ///    its main, and the app reads the store again.
    /// Returns what the import kept and left to relink, and the old group, which stays in iCloud until the person
    /// deletes it.
    public func restore(with key: RecoveryKey) async throws -> (plan: RestorePlan, oldGroup: Data) {
        guard await gate.enter() else { throw DeviceSyncError.cancelled }
        defer { gate.leave() }
        // Read now: a keyring that can't be read, or one with a group, is never restored over.
        guard let host, let storage, !host.isDemo, !host.hasBanksLinkedHere, canHoldBankLinks, mode != .nearby,
              try currentKeyring()?.group == nil else { throw DeviceSyncError.notInGroup }
        let wasOff = mode == .off
        guard let t = try await transports?.iCloudForRestore() else { throw DeviceSyncError.connectionFailed }
        // From Off, the transport made for the restore stops unless the restore turned iCloud on.
        defer { if wasOff, mode == .off { transports?.stopICloud(t) } }
        try await t.fetchNow()

        // 1. The seal and the roster.
        var recovered: RecoveredGroup?
        var newer: Int?
        for seal in t.recoverySeals() {
            do {
                recovered = try SyncRecoverySeal.open(seal, key: key)
                break
            } catch DeviceSyncError.unsupportedVersion(let v) {
                newer = v
            } catch {
                continue
            }
        }
        guard let recovered else {
            if let newer { throw DeviceSyncError.unsupportedVersion(newer) }
            throw DeviceSyncError.forged
        }
        let pieces = t.ready(group: recovered.groupID)
        guard let epochPayload = pieces.lazy.compactMap({ item -> Data? in
            if case .epoch(let d) = item { return d }
            return nil
        }).first else { throw DeviceSyncError.groupClosed }
        let members: [SyncMember]
        do {
            members = try DeviceSyncRestore.roster(epochPayload: epochPayload, recovered: recovered)
        } catch DeviceSyncError.stale {
            // Its own sentence, never "doesn't match".
            throw RestoreFailure.partlySaved
        }
        let old = DeviceSyncRestore.group(recovered: recovered, members: members)

        // 2. The old main's bundle, and the others'.
        var mainBundle: DeviceSyncBundle?
        var others: [DeviceSyncBundle] = []
        for case .bundle(let manifest, let chunks) in pieces {
            guard let header = try? BundleSeal.header(ofManifest: manifest),
                  let opened = try? BundleSeal.open(manifest: manifest, chunks: chunks.filter { $0.key < header.chunkCount },
                                                    group: old, after: nil),
                  let member = old.member(opened.header.deviceID),
                  let bundle = try? DeviceSyncCodec.decode(opened.plaintext),
                  bundle.deviceID == member.engineID, bundle.role == member.role else { continue }
            if member.deviceID == recovered.mainID { mainBundle = bundle } else { others.append(bundle) }
        }
        guard let mainBundle, mainBundle.role == role else { throw RestoreFailure.noMainCopy }
        let banks = pieces.lazy.compactMap { item -> Data? in
            if case .recoveryBanks(let d) = item { return d }
            return nil
        }.first

        // 3. The bank logins and the data, with the import's progress; then the shared settings and folders.
        let now = environment.now()
        restoreProgress = 0
        defer { restoreProgress = nil }
        let plan = try await host.applyRestore(banksPayload: banks, groupID: recovered.groupID, key: key,
                                               progress: { [weak self] share in
                                                   // A share that lands after the restore ended is dropped.
                                                   Task { @MainActor in
                                                       if self?.restoreProgress != nil { self?.restoreProgress = share }
                                                   }
                                               }) { linked in
            DeviceSyncRestore.plan(mainBundle: mainBundle, linkedItemIDs: linked, now: now)
        }
        let extras = DeviceSyncRestore.extras(fromMainBundle: mainBundle, now: now)
        var written: [String: Data] = [:]
        do {
            try await storage.putBackExtras(SyncExtras(extras))
            written = extras
        } catch {
            screen?.failed(error, in: .merge)
        }

        // 4. Sync's records.
        guard let (current, seq) = takeSnapshot() else { throw DeviceSyncError.filesUnavailable }
        var restored = DeviceSyncRestore.continuing(
            DeviceSyncRestore.initialState(fromMainBundle: mainBundle, now: now, extras: written, owed: current.iCloudOwed),
            from: mainBundle)
        restored.stamps.maxSeen = max(restored.stamps.maxSeen, mainBundle.createdAt)
        try await commitNow(restored, since: seq)

        // 5. iCloud on, the other members' bundles merged as a first sync, then a new group with this device as main.
        if wasOff {
            storage.deleteUndoCopy(clockToo: false)
            saveMode(.iCloud)
            screen?.syncWasTurnedOn()
            peerView = DeviceSyncPeerView()
        }
        iCloudRun.fetched = true
        for bundle in others where bundle.role != role { queue(bundle) }
        if !inbox.isEmpty { await mergeArrived() }
        reloadKeyring()
        transports?.restartListener()
        do { try createGroupIfLeading() } catch { screen?.failed(error, in: .group) }
        screen?.groupWasChanged()
        await publishEpoch(t)
        // The app reads the store once it's all done: who holds which bank depends on the mode too.
        await host.reloadAfterSync()
        return (plan, recovered.groupID)
    }
}
