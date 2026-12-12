import CloudKit
import Foundation
import MoneyCore
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// The recovery key and the restore (design §8), as Task 13's simulation runs them (`turnOnRecovery`,
/// `bankLoginsChanged`, `turnOffRecovery`, `restoreOnNewPhone`, `deleteOldCopy`). Only the main turns the key on or off,
/// only in iCloud mode; every change is a full rekey, its MAC key written in the same keyring write as its public key
/// (`rekey(recovery:)`), and every epoch's two seals go up together (`publishRecoverySeals`).
extension DeviceSyncController {
    /// This device's group has a recovery key.
    var isRecoveryOn: Bool { keyring?.group?.recoveryKey != nil }

    /// Why a restore stopped, where `DeviceSyncError` has no case that says it (final review, minor 10).
    enum RestoreFailure: Error, Equatable {
        /// No iCloud account is signed in.
        case signedOut
        /// No copy of the old main's data opened.
        case noMainCopy
        /// The seals and the epoch record are of different epochs: one of the two isn't saved yet (final review, I4).
        case partlySaved

        var sentence: String {
            switch self {
            case .signedOut: DeviceSyncWording.Keys.restoreSignIn
            case .noMainCopy: DeviceSyncWording.Keys.restoreNoMainCopy(device: Device.model)
            case .partlySaved: DeviceSyncWording.Keys.restorePartlySaved(device: Device.model)
            }
        }
    }

    /// "Restore with recovery key" is offered: on a device that can hold the bank links, with no group (a keyring that
    /// can't be read now is never "no group") and no bank linked here (the import replaces the store, and would leave a
    /// linked bank's token behind), with sync off or in iCloud mode. A device that may lead makes its group as soon as
    /// iCloud is on (carry 23), so in practice it runs from Off, as Task 13's simulation does, and turns iCloud on.
    /// Never in the sync test profile, which is barred from iCloud.
    var canRestore: Bool {
        guard canHoldBankLinks, mode != .nearby, !AppProfile.isSyncTest, let app, !app.isDemo,
              !app.hasBanksLinkedHere else { return false }
        if case .failure? = keyringRead { return false }
        return keyring?.group == nil
    }

    // MARK: Turning it on, a new one, off

    /// A new recovery key, to show once. The group doesn't change until the person types its last group of four
    /// (`confirmRecovery(lastGroup:)`). Only the main, in iCloud mode.
    func turnOnRecovery() async throws -> RecoveryKey {
        guard let app, !app.isDemo, mode == .iCloud, isMain else { throw DeviceSyncError.notInGroup }
        let key = try RecoveryKey.make()
        pendingRecoveryKey = key
        return key
    }

    /// A new key in place of the one on: made and shown the same way, and it replaces the old one only once confirmed,
    /// with a rekey (so the old key opens nothing new, and its seals are replaced).
    func newRecoveryKey() async throws -> RecoveryKey {
        try await turnOnRecovery()
    }

    /// The person typed the shown key's last group of four. If it matches, the group is rekeyed with the key's public
    /// half (its MAC key in the same keyring write), the new epoch goes up with both seals, and this device's bundle
    /// goes up again under the new key. False, and nothing changes, if it doesn't match.
    @discardableResult
    func confirmRecovery(lastGroup typed: String) async throws -> Bool {
        guard let key = pendingRecoveryKey else { throw DeviceSyncError.notInGroup }
        guard key.confirms(typed) else { return false }
        guard await gate.enter() else { throw DeviceSyncError.cancelled }
        defer { gate.leave() }
        guard mode == .iCloud, isMain else { throw DeviceSyncError.notInGroup }
        try rekey(recovery: .on(key))
        pendingRecoveryKey = nil
        offerNewRecoveryKey = false
        await publishNewEpoch()
        return true
    }

    /// Off: a rekey without it (its MAC key goes in the same write), and both seals are deleted from iCloud.
    func turnOffRecovery() async {
        guard await gate.enter() else { return }
        await turnOffRecoveryHoldingGate()
        gate.leave()
    }

    /// False if the main's key is still on (the rekey couldn't be saved): leaving iCloud then stops, so its seals are
    /// never left behind with the key still on. A member has nothing to turn off (the seals are the main's).
    @discardableResult
    func turnOffRecoveryHoldingGate() async -> Bool {
        pendingRecoveryKey = nil
        guard isMain, isRecoveryOn, let g = keyring?.group else { return true }
        do {
            try rekey(recovery: .off)
        } catch {
            failed(error, in: .group)
            return false
        }
        // The seals go whatever the new epoch did: owed until iCloud confirms, after leaving iCloud too.
        await oweRecoverySeals(of: g.groupID)
        await publishNewEpoch()
        return true
    }

    /// A bank linked or unlinked on the main, with the recovery key on: the bank logins are sealed again (with this
    /// epoch's sync key seal, as the two always go together).
    func bankLoginsChanged() async {
        guard mode == .iCloud, isMain, isRecoveryOn, await gate.enter() else { return }
        defer { gate.leave() }
        // What iCloud holds is out of date now: a reseal that fails here is tried again by the next cycle's
        // `republishIfNeeded`, and the row says the key isn't saved until one goes through (ledger 312).
        sealsPublished = nil
        if state?.recoverySealsSaved != nil { changeOutside { $0.recoverySealsSaved = nil } }
        guard let t = ensureTransport() else { return }
        await publishRecoverySeals(t)
    }

    // MARK: Restore

    /// A restore with the recovery key on a new device (design §8; carries 9-14):
    /// 1. everything in iCloud is fetched, and the recovery seal the key opens is opened (each is checked with the
    ///    key's MAC key first, so a seal for another key is refused before HPKE is touched), then the old group's roster
    ///    from its epoch record;
    /// 2. the old main's bundle is opened, and any other member's;
    /// 3. `AppModel.applyRestore` writes the old main's bank logins to this device's vault and its data to the store,
    ///    with the import's progress shown; its shared settings and extras folders are written too;
    /// 4. sync's records carry on the old main's engine ID and session, with the stamps the restore made, so the other
    ///    members are no new peer;
    /// 5. a new group starts, with this device as its main, and any other member's bundle merges as a normal first
    ///    sync;
    /// 6. the old group stays in iCloud until the person deletes it (`oldCopyPrompt`), and a new recovery key is offered.
    func restore(withRecoveryKey typed: String) async throws {
        guard let app, canRestore else { throw DeviceSyncError.notInGroup }
        let key = try RecoveryKey(typed: typed)
        guard await gate.enter() else { throw DeviceSyncError.cancelled }
        let wasOff = mode == .off
        defer {
            restoreProgress = nil
            applying = false
            if wasOff, mode == .off { transport = nil }
            gate.leave()
        }
        // Read now: a keyring that can't be read, or one with a group, is never restored over.
        guard try currentKeyring()?.group == nil, canRestore else { throw DeviceSyncError.notInGroup }
        if wasOff {
            await checkICloud()
            if iCloudAvailable != true {
                // Signed out says so; iCloud unavailable for any other reason is iCloud not reached.
                if await ICloudTransport.accountStatus() == .noAccount { throw RestoreFailure.signedOut }
                throw DeviceSyncError.connectionFailed
            }
        }
        guard let t = ensureTransport(outsideICloudMode: true) else { throw DeviceSyncError.connectionFailed }
        try await t.fetchNow()

        // 1. The seal and the roster. Each seal's MAC is checked with the key's MAC key before HPKE is touched, so one
        // for another key (an older group's) is refused without opening it.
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
            // The seals and the epoch record are of different epochs: its own sentence, never "doesn't match".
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
        let now = Date()
        restoreProgress = 0
        applying = true
        let plan = try await app.applyRestore(banksPayload: banks, groupID: recovered.groupID, key: key,
                                              progress: { [weak self] share in
                                                  Task { @MainActor in
                                                      if self?.restoreProgress != nil { self?.restoreProgress = share }
                                                  }
                                              }) { linked in
            DeviceSyncRestore.plan(mainBundle: mainBundle, linkedItemIDs: linked, now: now)
        }
        let extras = DeviceSyncRestore.extras(fromMainBundle: mainBundle, now: now)
        var written: [String: Data] = [:]
        do {
            try await DeviceSyncExtras.apply(SyncExtras(extras), app: app)
            written = extras
        } catch {
            failed(error, in: .merge)
        }

        // 4. Sync's records, carrying on the old main's engine and session, and this device's iCloud deletes still
        // owed (an Off before the restore may have left some).
        guard let (current, seq) = core.takeSnapshot() else { throw ControllerError.notReady }
        var restored = Self.continuing(DeviceSyncRestore.initialState(fromMainBundle: mainBundle, now: now,
                                                                      extras: written, owed: current.iCloudOwed),
                                       from: mainBundle)
        restored.stamps.maxSeen = max(restored.stamps.maxSeen, mainBundle.createdAt)
        try await commitNow(restored, since: seq)
        try? await app.reload()
        applying = false
        let relinkCount = plan.relink.count
        log.notice("restored with the recovery key, relink count \(relinkCount, privacy: .public)")

        // 5. iCloud on, the other members' bundles merged as a first sync, then a new group with this device as main.
        if wasOff {
            if let files { DeviceSyncUndo.delete(at: files.undo) }
            AppProfile.defaults.removeObject(forKey: Self.undoStartedKey)
            saveMode(.iCloud)
            setProblem(nil)
            strayDeviceSeen = false
            listsUnreadable = false
            layoutsUnreadable = false
            peerView = DeviceSyncPeerView()
            registerForPushIfNeeded()
        }
        iCloudFetched = true
        for bundle in others where bundle.role != role { inbox.append(Inbound(bundle: bundle, waiter: nil)) }
        if !inbox.isEmpty { await mergeArrived() }
        reloadGroup()
        do { try createGroupIfLeading() } catch { failed(error, in: .group) }
        refreshGroup()
        await publishEpoch(t)

        // 6. The old copy, and a new key.
        oldCopyPrompt = .afterRestore(Self.hex(recovered.groupID))
        offerNewRecoveryKey = true
        await app.recompute()
        publish()
        request { $0.exchange = true }
    }

    /// The restore's state, carrying on the old main's engine ID and session (carry 9): the stamps the restore gave the
    /// fresh engine ID (values the bundle didn't stamp) are this engine's.
    static func continuing(_ s: DeviceSyncState, from b: DeviceSyncBundle) -> DeviceSyncState {
        var out = s
        out.deviceID = b.deviceID
        out.sessionID = b.sessionID
        for (key, stamp) in s.stamps.stamps where stamp.deviceID == s.deviceID {
            var moved = stamp
            moved.deviceID = b.deviceID
            out.stamps.stamps[key] = moved
        }
        return out
    }

    // MARK: The old copy

    /// After a fetch on the main: groups other than its own that hold bundles in iCloud are a copy it can't read (a
    /// fresh setup without the recovery key), offered for deletion, unless the person already kept them this run. An
    /// old group after a restore is offered as that instead.
    func noteOldCopies(_ t: ICloudTransport) {
        guard isMain, let g = keyring?.group else { return }
        if case .afterRestore? = oldCopyPrompt { return }
        let unreadable = t.groupsWithBundles().subtracting([Self.hex(g.groupID)]).subtracting(oldCopiesKept)
        let prompt: OldCopyPrompt? = unreadable.isEmpty ? nil : .unreadable(unreadable)
        if oldCopyPrompt != prompt { oldCopyPrompt = prompt }
    }

    /// The person chose to keep the old copy for now: not offered again this run.
    func keepOldCopy() {
        switch oldCopyPrompt {
        case .afterRestore(let g)?: oldCopiesKept.insert(g)
        case .unreadable(let gs)?: oldCopiesKept.formUnion(gs)
        case nil: break
        }
        oldCopyPrompt = nil
    }

    /// "Delete old copy": every record of the old group (or groups), by group ID only, never this device's own group.
    func deleteOldCopy() async {
        guard let prompt = oldCopyPrompt, let t = ensureTransport() else { return }
        let current = keyring?.group.map { Self.hex($0.groupID) }
        let groups: Set<String>
        switch prompt {
        case .afterRestore(let g): groups = [g]
        case .unreadable(let gs): groups = gs
        }
        do {
            for group in groups.sorted() where group != current {
                try await t.removeRecords(groupID: group)
            }
            oldCopyPrompt = nil
        } catch {
            failed(error, in: .group)
            setProblem("iCloud couldn't be reached. Try again later.")
        }
    }
}
