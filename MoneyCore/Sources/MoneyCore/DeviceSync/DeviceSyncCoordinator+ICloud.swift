import Foundation
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// What one iCloud transport did since it started (`DeviceSyncCoordinator.iCloudRun`), each as
/// `DeviceSyncCoordinator.epochName` names a group and epoch.
public struct ICloudRun: Sendable {
    /// It finished a fetch: until then nothing is put back or sent (a group deleted meanwhile is seen first).
    public var fetched = false
    /// The group and epoch this device's bundle last went up in: a new epoch uploads it again under the new key.
    public var uploadedIn: String?
    /// The group and epoch whose epoch record this device put in iCloud.
    public var epochPublishedIn: String?
    /// The group and epoch whose recovery seals went up.
    public var sealsPublishedIn: String?

    public init() {}
}

/// iCloud, version 2 (design §6), over `DeviceSyncICloud`, which carries only sealed copies: the coordinator seals,
/// opens and decides; the transport never sees a key.
extension DeviceSyncCoordinator {
    /// One iCloud cycle, in a group this device may upload in: with an exchange asked for, the changes are fetched and
    /// their epoch records applied first; then, once this transport has fetched, the main's republish, this device's
    /// bundle up, and the members' bundles opened and queued for the merge. Only with the keyring read: an unreadable
    /// keyring is never "no group", and nothing is opened, marked or consumed then. True if every step ran.
    @discardableResult
    public func sendThroughICloud(_ t: any DeviceSyncICloud, _ work: DeviceSyncWork) async -> Bool {
        guard keyringIsRead, keyring?.group != nil else { return false }
        if work.anyExchange {
            do {
                try await t.fetchNow()
                iCloudRun.fetched = true
                // The account deletes are owed in, from the first fetch on.
                if state?.iCloudOwed.lastAccount == nil { await learnICloudAccount() }
                screen?.iCloudFetched(nil, userStarted: work.userStarted)
            } catch {
                // Stopped by a background deadline: not a failure.
                if Task.isCancelled { return false }
                screen?.failed(error, in: .fetch)
                screen?.iCloudFetched(error, userStarted: work.userStarted)
                return false
            }
            guard applyICloudEpochs(t) else { return false }
        }
        guard iCloudRun.fetched, !Task.isCancelled else { return false }
        await republishIfNeeded(t)
        await uploadThroughICloud(t)
        await takeICloudBundles(t)
        noteICloudVersions(t)
        return true
    }

    /// A group and epoch as the state's `recoverySealsSaved` and `iCloudRun` name them: `"<group hex>-<epoch>"`.
    public nonisolated static func epochName(_ g: SyncGroup) -> String { "\(ICloudRecords2.hex(g.groupID))-\(g.epoch)" }

    /// **After a fetch, the epoch records first.** The group's epoch record confirmed gone although this device saw it
    /// (deleted with the group: "Delete old copy" after a restore elsewhere, or a deleted zone): sync stops as closed,
    /// before anything is republished. There, it's remembered as seen. Not known yet (the transport hasn't finished a
    /// fetch since it started, signed out or was reset), nothing is decided: unknown is never gone. Then every piece not
    /// of the group goes, and the epoch record goes through `SyncGroup.accept`. False when sync stopped.
    public func applyICloudEpochs(_ t: any DeviceSyncICloud) -> Bool {
        guard let g = keyring?.group, let state else { return false }
        let hex = ICloudRecords2.hex(g.groupID)
        switch SyncGroupRules.epochPresence(t.epochRecordPresence(groupID: g.groupID), seenIn: state.epochSeenIn,
                                            groupHex: hex) {
        case .deleted:
            log.notice("icloud epoch record gone: the group was deleted")
            saveNotice(.closed)
            return false
        case .present:
            if state.epochSeenIn != hex { changeOutside { $0.epochSeenIn = hex } }
        case .neverSeen, .unknown:
            break
        }
        t.prune(keeping: g.groupID, members: Set(g.members.map(\.deviceID)))
        for case .epoch(let payload) in t.ready(group: g.groupID) {
            switch applyEpoch(payload) {
            case .advanced(let next):
                // A member's own bundle goes up again under the new key: the upload step sees the epoch moved.
                t.prune(keeping: next.groupID, members: Set(next.members.map(\.deviceID)))
            case .closed, .removed:
                return false
            case .forged, .ignored:
                break
            }
        }
        return true
    }

    /// Before anything goes into the group in iCloud (an epoch record, the recovery seals, a bundle): its epoch record
    /// must still be there. CKSyncEngine refetches the zone from the start on its own when its change token expires,
    /// and that fetch reports no deletions, so a group deleted meanwhile ("Delete old copy" after a restore elsewhere)
    /// would only go unreported. A record this device knows of, or one it put there or saw while the transport doesn't
    /// know yet, that no fetch, save or look-up reported since the last fetch began or its last upload is looked up by
    /// ID: gone closes the group, with nothing written; any other error writes nothing this time. Only a confirmed
    /// absence closes (a tombstone, a finished full fetch, the look-up). A record never put there nor seen has nothing
    /// to have been deleted.
    public func groupStillInICloud(_ t: any DeviceSyncICloud) async -> Bool {
        guard let g = keyring?.group, let state, state.groupNotice == nil else { return false }
        switch SyncGroupRules.beforeWriting(heard: t.epochRecordHeard(groupID: g.groupID),
                                            record: t.epochRecordPresence(groupID: g.groupID),
                                            seenIn: state.epochSeenIn, groupHex: ICloudRecords2.hex(g.groupID)) {
        case .write:
            return true
        case .closed:
            log.notice("icloud epoch record gone: the group was deleted")
        case .lookUp:
            do {
                guard try await t.lookUpEpochRecord(groupID: g.groupID) else {
                    log.notice("icloud epoch record gone on look-up: the group was deleted")
                    break
                }
                return true
            } catch {
                let code = (error as NSError).code
                log.error("icloud epoch look-up failed, code \(code, privacy: .public)")
                return false
            }
        }
        // Still this group (the keyring didn't move on meanwhile): sync stops as closed.
        if keyring?.group?.groupID == g.groupID { saveNotice(.closed) }
        return false
    }

    /// The main only, after the fetch: its newest epoch record goes up again if iCloud's is older (it saved an epoch,
    /// then stopped before publishing it), or missing and this device never put it there nor saw it (it made the group,
    /// then stopped, or made it on Nearby). One it put there that's gone was deleted with the group:
    /// `applyICloudEpochs` stopped sync, and it never comes back. With the recovery key on, the seals of this epoch go
    /// up once per run too; with it off, any seal of the group still in iCloud is owed for deletion.
    public func republishIfNeeded(_ t: any DeviceSyncICloud) async {
        guard let k = keyring, let g = k.group, k.signer != nil, g.mainID == k.identity.deviceID,
              state?.groupNotice == nil else { return }
        let current = Self.epochName(g)
        let pieces = t.ready(group: g.groupID)
        let presence = SyncGroupRules.epochPresence(t.epochRecordPresence(groupID: g.groupID),
                                                    seenIn: state?.epochSeenIn, groupHex: ICloudRecords2.hex(g.groupID))
        let held = pieces.lazy.compactMap { item -> EpochRecord? in
            if case .epoch(let payload) = item { return try? EpochRecord(decoding: payload) }
            return nil
        }.first
        if SyncGroupRules.mainRepublishes(presence, heldEpoch: held?.epoch, groupEpoch: g.epoch,
                                          publishedThisRun: iCloudRun.epochPublishedIn == current) {
            await publishEpoch(t)
            return
        }
        guard presence == .present else { return }
        if g.recoveryKey != nil, iCloudRun.sealsPublishedIn != current { await publishRecoverySeals(t) }
        let sealsThere = pieces.contains {
            switch $0 {
            case .recovery, .recoveryBanks: true
            case .epoch, .bundle: false
            }
        }
        if g.recoveryKey == nil, sealsThere { await oweRecoverySeals(of: g.groupID) }
    }

    /// This device's bundle, sealed for the group's current epoch with the next generation, if the other device lacks
    /// something in it or the epoch moved since the last upload (so a rekey uploads it again under the new key).
    public func uploadThroughICloud(_ t: any DeviceSyncICloud) async {
        guard SyncGroupRules.mayUpload(groupStatus(), mode: .iCloud), let k = keyring, let g = k.group else { return }
        guard let built = await buildBundle(), let state else { return }
        let epoch = Self.epochName(g)
        guard peerView.needsSend(built.bundle) || iCloudRun.uploadedIn != epoch else { return }
        guard await groupStillInICloud(t), let generation = t.nextGeneration() else { return }
        let me = k.identity.deviceID
        if state.iCloudOwed.ownBundleDevices.contains(me.hex) {
            // This device's bundle left behind when it stopped using iCloud is owed: this upload replaces it under the
            // same names, so it's no longer to go in this account (owed in another, it still goes there).
            guard let account = await environment.iCloudAccount() else { return }
            changeOutside { $0.iCloudOwed.withdraw(bundlesOf: me.hex, in: account) }
        }
        let (role, data, chunkBytes) = (role, built.data, t.chunkBytes(for: built.data.count))
        do {
            let sealed = try await Task.detached(priority: .utility) {
                try BundleSeal.seal(data, group: g, me: me, role: role, generation: generation, chunkBytes: chunkBytes)
            }.value
            await t.upload(sealed)
            peerView.sent(built.bundle)
            iCloudRun.uploadedIn = epoch
        } catch {
            screen?.failed(error, in: .upload)
        }
    }

    /// Each whole bundle of the group in the transport's inbox: this device's own skipped; one of a newer epoch than
    /// this device's waits for its epoch record (never counted, never consumed, no mark moved); one already queued for
    /// the merge skipped. The rest open with `BundleSeal.open` after the mark held for the device its header names,
    /// with only chunks 0 up to the header's count. Opened, its engine ID and role must be its member's, and the
    /// coordinator must take it (`takesICloudBundle`): then it's queued, to be accepted and consumed after the merge.
    /// One refused is consumed now, and never retried as if it might work.
    public func takeICloudBundles(_ t: any DeviceSyncICloud) async {
        guard keyringIsRead, let k = keyring, let g = k.group, SyncGroupRules.mayExchange(groupStatus()),
              let cycleHost else { return }
        for case .bundle(let manifest, let chunks) in t.ready(group: g.groupID) {
            guard let header = try? BundleSeal.header(ofManifest: manifest) else { continue }
            if header.deviceID == k.identity.deviceID || header.epoch > g.epoch || cycleHost.holdsICloudBundle(header) {
                continue
            }
            let opened: (plaintext: Data, header: BundleHeader)
            do {
                opened = try BundleSeal.open(manifest: manifest, chunks: chunks.filter { $0.key < header.chunkCount },
                                             group: g, after: t.mark(for: header))
            } catch DeviceSyncError.unsupportedVersion {
                // An updated app reads it: left in the inbox (`noteICloudVersions` says to update).
                continue
            } catch {
                let code = (error as NSError).code
                log.error("icloud bundle refused, code \(code, privacy: .public)")
                t.consume(header)
                continue
            }
            if newerFormatSeen {
                newerFormatSeen = false
                screen?.newerFormatGone()
            }
            switch await decode(opened.plaintext) {
            case .bundle(let b):
                guard let member = g.member(opened.header.deviceID), b.deviceID == member.engineID,
                      b.role == member.role else {
                    log.error("icloud bundle refused: not its member's")
                    t.consume(header)
                    continue
                }
                if takesICloudBundle(b) {
                    cycleHost.queueBundle(b, header: opened.header)
                } else {
                    t.consume(header)
                }
            case .malformed:
                t.consume(header)
            case .newerVersion:
                // An updated app reads it: left in the inbox.
                break
            }
        }
    }

    /// A manifest of the group in a newer format says to update (the neutral sentence: which device is older isn't
    /// known from it), until a bundle opens again.
    public func noteICloudVersions(_ t: any DeviceSyncICloud) {
        guard let g = keyring?.group, let v = t.newerFormat(group: g.groupID) else { return }
        newerFormatSeen = true
        screen?.bundleNeedsNewerVersion(DeviceSyncError.unsupportedVersion(v))
    }

    /// The main's last epoch record to iCloud (only in iCloud mode, never once sync stopped, never a close: Off
    /// publishes its close itself), remembered once the server has it; then, with the recovery key on, the seals.
    public func publishEpoch(_ t: any DeviceSyncICloud) async {
        guard mode == .iCloud, state?.groupNotice == nil, let k = keyring, let g = k.group, k.signer != nil,
              g.mainID == k.identity.deviceID, let last = k.lastRecord,
              let record = try? EpochRecord(decoding: last), record.kind == .members, record.groupID == g.groupID
        else { return }
        guard await groupStillInICloud(t) else { return }
        do {
            try await t.publish(epoch: last, groupID: g.groupID)
            iCloudRun.epochPublishedIn = Self.epochName(g)
            let hex = ICloudRecords2.hex(g.groupID)
            if state?.epochSeenIn != hex { changeOutside { $0.epochSeenIn = hex } }
        } catch {
            screen?.failed(error, in: .group)
            return
        }
        await publishRecoverySeals(t)
    }

    /// With the recovery key on, the main seals this epoch's sync key and the bank logins to it, both with the MAC key it
    /// keeps, and puts both up together: never one without the other. Once iCloud confirms them, the state says so
    /// (`recoverySealsSaved`, the recovery row's "On"), and the retries start over.
    public func publishRecoverySeals(_ t: any DeviceSyncICloud) async {
        guard mode == .iCloud, state?.groupNotice == nil, let host, let k = keyring, let g = k.group, k.signer != nil,
              g.mainID == k.identity.deviceID, let mac = k.recoveryMAC, let key = g.recoveryKey else { return }
        guard await groupStillInICloud(t) else {
            sealsTriedAgainLater()
            return
        }
        // The key is on again: a delete still owed for this group's seals in this account (from when it was off) would
        // take the new ones. The new seals replace the old records; until they go up, every way out (key off, leaving
        // iCloud, Off) owes the delete again. One owed in another account still goes. If the account signed in can't
        // be told now, nothing goes up this time.
        let hex = ICloudRecords2.hex(g.groupID)
        if state?.iCloudOwed.recoverySeals.contains(hex) == true {
            guard let account = await environment.iCloudAccount() else {
                sealsTriedAgainLater()
                return
            }
            changeOutside { $0.iCloudOwed.withdraw(sealsOf: hex, in: account) }
        }
        do {
            let recovery = try SyncRecoverySeal.seal(g, macKey: mac)
            let banks = try await host.sealedBankLogins(groupID: g.groupID, epoch: g.epoch, recoveryPublicKey: key,
                                                        macKey: mac)
            try await t.publish(recovery: recovery, banks: banks, groupID: g.groupID)
            let name = Self.epochName(g)
            iCloudRun.sealsPublishedIn = name
            if state?.recoverySealsSaved != name { changeOutside { $0.recoverySealsSaved = name } }
            cycles?.resetRetries()
        } catch {
            screen?.failed(error, in: .group)
            sealsTriedAgainLater()
        }
    }

    /// The recovery seals didn't go up: tried again after the cycles' backoff, never in a hot loop.
    private func sealsTriedAgainLater() {
        _ = cycles?.exchangeFailed()
        log.notice("icloud recovery seals not saved yet: tried again later")
    }

    /// A bank linked or unlinked on the main with the recovery key on, in iCloud, with the gate held: what iCloud holds
    /// is out of date, so the recovery row says the key isn't saved until the seals go up again (with this epoch's
    /// sync key seal, as the two always go together), now (with a transport) or in the next cycle's republish.
    public func bankLoginsChanged() async {
        // Checked before waiting for the gate too, so a bank linked with the key off never waits on a cycle.
        let sealed = { self.mode == .iCloud && self.isMain && self.keyring?.group?.recoveryKey != nil }
        guard sealed(), await gate.enter() else { return }
        defer { gate.leave() }
        guard sealed() else { return }
        iCloudRun.sealsPublishedIn = nil
        if state?.recoverySealsSaved != nil { changeOutside { $0.recoverySealsSaved = nil } }
        if let t = transports?.iCloud(evenIfOff: false) { await publishRecoverySeals(t) }
    }

    // MARK: Deletes owed in iCloud

    /// The iCloud deletes owed, from the state as loaded; with sync off, as saved (a device never set up makes none).
    public func owedICloudDeletes() -> ICloudOwedDeletes? {
        (isOn ? loadState() : savedStateWhileOff())?.iCloudOwed
    }

    /// The recovery seals of `groupID` must go: owed (saved) first, then tried now. If sync's records can't be read,
    /// so it can't be kept owed, it's tried once now instead.
    func oweRecoverySeals(of groupID: Data) async {
        if await owe(.recoverySeals, ICloudRecords2.hex(groupID)) {
            await settleICloudDeletes()
        } else if let t = transports?.iCloud(evenIfOff: false) {
            do {
                try await t.publish(recovery: nil, banks: nil, groupID: groupID)
            } catch {
                let code = (error as NSError).code
                log.error("icloud recovery seals not deleted, and not kept owed, code \(code, privacy: .public)")
            }
        }
    }

    /// This device's own bundles that leaving iCloud couldn't delete: owed (saved), and tried on the next launch,
    /// activation or cycle, with a transport made for them (the one that failed is gone, its files deleted).
    public func oweOwnBundles(of devices: Set<String>) async {
        for device in devices.sorted() { _ = await owe(.ownBundles, device) }
    }

    /// Saves a delete as owed, without trying it yet; false if sync's records can't be read. It's owed in the account
    /// it's in: the one switched from during an account switch, the one signed out of while signed out, else the one
    /// this device last synced in (`ICloudOwedDeletes.lastAccount`), else the one signed in now. The account synced in
    /// comes before the one signed in: after a switch not yet reported, the one signed in is the new one, which never
    /// held the records. If none is known, it's owed in no known account (and only found records confirm it).
    private func owe(_ kind: ICloudOwedDeletes.Item.Kind, _ id: String) async -> Bool {
        guard let s = loadState() else {
            log.error("icloud delete couldn't be saved as owed: sync's records can't be read")
            return false
        }
        var account = switchedFromAccount ?? (iCloudSignedOut ? signedOutFrom : nil) ?? s.iCloudOwed.lastAccount
        if account == nil { account = await environment.iCloudAccount() }
        guard state != nil else { return false }
        changeOutside { $0.iCloudOwed.owe(kind, id, in: account) }
        return true
    }

    /// The account this device syncs in, as the transport reports it (a sign-in, a switch once its Off is done), or
    /// as first learned with iCloud on. Kept opaque in the state file; never logged.
    public func usedICloudAccount(_ account: String) {
        guard loadState() != nil, state?.iCloudOwed.lastAccount != account else { return }
        changeOutside { $0.iCloudOwed.usedAccount(account) }
    }

    /// With iCloud on and no account learned yet (a device updated from before this was kept): the one signed in.
    /// An account already learned changes only through the transport's sign-in or switch, never here, so a switch not
    /// yet reported can't move it.
    public func learnICloudAccount() async {
        guard mode == .iCloud, !iCloudSignedOut, loadState()?.iCloudOwed.lastAccount == nil,
              let account = await environment.iCloudAccount(), mode == .iCloud, !iCloudSignedOut,
              state?.iCloudOwed.lastAccount == nil else { return }
        usedICloudAccount(account)
    }

    /// At most this often on an activation or a cycle, in seconds.
    static let settleInterval: TimeInterval = 60

    /// Tries every delete still owed: `now` at once (just owed, a launch, a sign-in), otherwise (an activation, a
    /// cycle) at most once a minute. One asked for while a try runs follows it, so a delete owed meanwhile (Off during
    /// a launch's try) is tried too. Without an iCloud account, or in another account than the one they're owed in,
    /// nothing is tried and they wait. Logs op names and counts or codes only, never a group or engine ID.
    public func settleICloudDeletes(now: Bool = true) async {
        guard let host, !host.isDemo, owedICloudDeletes()?.isEmpty == false else { return }
        guard !settlingDeletes else {
            settleAgain = true
            return
        }
        if !now, let tried = settleTriedAt, environment.now().timeIntervalSince(tried) < Self.settleInterval { return }
        settlingDeletes = true
        defer { settlingDeletes = false }
        repeat {
            settleAgain = false
            settleTriedAt = environment.now()
            await tryOwedDeletes()
        } while settleAgain
    }

    /// One try of every iCloud delete owed in the account signed in, and of those owed in no known account, each on its
    /// own: one that fails never skips another. What's owed in another account is left. Without an account that can be
    /// reached, nothing is tried and the try counts. The running transport is used, or one made for them only once
    /// there's something to try, which stops after unless something holding the gate (a restore, a turn on) took it
    /// meanwhile. A delete counts only if that transport still runs and the account read again after it is the same:
    /// a switch while it ran ran it in the new one.
    private func tryOwedDeletes() async {
        guard owedICloudDeletes()?.isEmpty == false else { return }
        guard await environment.iCloudReachable(), let account = await environment.iCloudAccount() else {
            changeOutside { $0.iCloudOwed.tryFailed() }
            log.notice("icloud deletes still owed: no iCloud account can be reached now")
            return
        }
        var items: [ICloudOwedDeletes.Item] = []
        changeOutside { items = $0.iCloudOwed.toTry(in: account) }
        if let left = state?.iCloudOwed.items.count, left > items.count {
            let leftCount = left - items.count
            log.notice("icloud deletes owed in another iCloud account: \(leftCount) left")
        }
        let made = transports?.iCloudRunning == nil
        guard !items.isEmpty, let t = transports?.iCloud(evenIfOff: true) else { return }
        var failures = 0
        for item in items {
            // Withdrawn meanwhile (the key on again, an upload again): its records are new ones now.
            guard state?.iCloudOwed.items.contains(item) == true else { continue }
            // This device's own bundle goes only while it's out of iCloud: in iCloud, its next upload replaces it.
            if item.kind == .ownBundles, mode == .iCloud, item.id == keyring?.identity.deviceID.hex { continue }
            do {
                let found = try await deleteOwed(item, with: t)
                let accountAfter = await environment.iCloudAccount()
                if t === transports?.iCloudRunning,
                   ICloudOwedDeletes.confirms(item, in: account, found: found, accountAfter: accountAfter) {
                    changeOutside { $0.iCloudOwed.confirmed(item, in: account) }
                } else {
                    failures += 1
                    log.notice("icloud delete not confirmed (the account changed, or nothing found for one owed in no known account): still owed")
                }
            } catch {
                failures += 1
                let code = (error as NSError).code
                switch item.kind {
                case .recoverySeals: log.error("icloud recovery seals not deleted yet, code \(code, privacy: .public)")
                case .ownBundles: log.error("icloud old bundles not deleted yet, code \(code, privacy: .public)")
                }
            }
        }
        if failures > 0 {
            changeOutside { $0.iCloudOwed.tryFailed() }
            let leftCount = failures
            log.notice("icloud deletes still owed: \(leftCount) not confirmed")
        }
        if made, mode != .iCloud, !gate.isBusy { transports?.stopICloud(t) }
    }

    /// Deletes `item`'s records in the account signed in. True if records were there: for one owed in no known
    /// account, the seals are looked up first (a delete of a record that isn't there succeeds too), and deleted only if
    /// found. A name that isn't a group ID names no record in any account: nothing to delete anywhere, so it's done.
    private func deleteOwed(_ item: ICloudOwedDeletes.Item, with t: any DeviceSyncICloud) async throws -> Bool {
        switch item.kind {
        case .recoverySeals:
            guard let id = Self.groupID(hex: item.id) else { return true }
            if item.account == nil, !(try await t.recoverySealsFound(groupID: id)) { return false }
            try await t.publish(recovery: nil, banks: nil, groupID: id)
            return true
        case .ownBundles:
            return try await t.removeBundles(device: item.id) > 0
        }
    }

    /// A group ID from its 32 lowercase hex characters, or nil if it isn't one.
    nonisolated static func groupID(hex: String) -> Data? {
        guard hex.count == 32 else { return nil }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }
}
