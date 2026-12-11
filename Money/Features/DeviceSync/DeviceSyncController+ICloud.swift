import Foundation
import MoneyCore
import os
#if os(iOS)
import UIKit
#else
import AppKit
#endif

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// iCloud, version 2 (design §6): CloudKit's private database through `ICloudTransport`, which carries only sealed
/// copies. The controller seals, opens and decides; the transport never sees a key. One cycle, as Task 13's simulation
/// runs it (`TwoDeviceGroups.swift`): fetch, then the epoch records first, then the main's republish rule, then this
/// device's bundle up, then the members' bundles opened and queued for the merge.
extension DeviceSyncController {
    /// One iCloud cycle. Only in a group this device may upload in (alone or joined), with its keyring read: an
    /// unreadable keyring is never "no group" (`SyncGroupRules.status`), and nothing is opened, marked or consumed then.
    func sendThroughICloud(_ work: DeviceSyncWork) async {
        guard let transport = ensureTransport(), keyringIsRead, keyring?.group != nil else { return }
        if work.anyExchange {
            do {
                try await transport.fetchNow()
                iCloudFetched = true
                if state?.iCloudOwed.lastAccount == nil { await learnICloudAccount() }
                if work.userStarted { clearProblem() }
            } catch {
                // Stopped by a background deadline: not a failure.
                if Task.isCancelled { return }
                failed(error, in: .fetch)
                if work.userStarted { setProblem("iCloud couldn't be reached. Try again later.") }
                return
            }
            guard applyICloudEpochs(transport) else { return }
        }
        // Nothing is put back before this transport fetched once: a group deleted meanwhile is seen first.
        guard iCloudFetched, !Task.isCancelled else { return }
        await republishIfNeeded(transport)
        await uploadThroughICloud(transport)
        await takeICloudBundles(transport)
        noteICloudVersions(transport)
        if work.anyExchange { noteOldCopies(transport) }
    }

    // MARK: Epochs

    /// **Step 1:** the group's epoch record, after a fetch. Confirmed gone although this device put it there or saw it
    /// (deleted with the group: "Delete old copy" after a restore elsewhere, or a deleted zone), sync stops as closed,
    /// before anything is republished. There, it's remembered as seen. Not known yet (the transport hasn't finished a
    /// fetch since it started, signed out or was reset), nothing is decided: unknown is never gone. Then every piece not
    /// of the group goes, and the epoch record goes through `SyncGroup.accept`. False when sync stopped.
    func applyICloudEpochs(_ t: ICloudTransport) -> Bool {
        guard let k = keyring, let g = k.group, let state else { return false }
        let hex = Self.hex(g.groupID)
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

    /// **Step 2, the main only:** its newest epoch record goes up again if iCloud's is older (it saved an epoch, then
    /// stopped before publishing it), or missing and this device never put it there nor saw it (it made the group, then
    /// stopped, or made it on Nearby). One it put there that's gone was deleted with the group: `applyICloudEpochs`
    /// stopped sync, and it never comes back. With the recovery key on, the seals of this epoch go up once per run too;
    /// with it off, any seal of the group still in iCloud is deleted.
    func republishIfNeeded(_ t: ICloudTransport) async {
        guard let k = keyring, let g = k.group, k.signer != nil, g.mainID == k.identity.deviceID,
              state?.groupNotice == nil else { return }
        let hex = Self.hex(g.groupID)
        let current = Self.sealsMarker(g)
        let pieces = t.ready(group: g.groupID)
        let presence = SyncGroupRules.epochPresence(t.epochRecordPresence(groupID: g.groupID),
                                                    seenIn: state?.epochSeenIn, groupHex: hex)
        let held = pieces.lazy.compactMap { item -> EpochRecord? in
            if case .epoch(let payload) = item { return try? EpochRecord(decoding: payload) }
            return nil
        }.first
        if SyncGroupRules.mainRepublishes(presence, heldEpoch: held?.epoch, groupEpoch: g.epoch,
                                          publishedThisRun: epochPublished == current) {
            await publishEpoch(t)
            return
        }
        guard presence == .present else { return }
        if g.recoveryKey != nil, sealsPublished != current { await publishRecoverySeals(t) }
        if g.recoveryKey == nil, pieces.contains(where: Self.isRecoverySeal) { await oweRecoverySeals(of: g.groupID) }
    }

    nonisolated static func isRecoverySeal(_ item: ICloudReady) -> Bool {
        switch item {
        case .recovery, .recoveryBanks: return true
        case .epoch, .bundle: return false
        }
    }

    /// The main's last epoch record to iCloud (only in iCloud mode, never once sync stopped, never a close: Off
    /// publishes its close itself), remembered once the server has it; then, with the recovery key on, the seals.
    func publishEpoch(_ t: ICloudTransport) async {
        guard mode == .iCloud, state?.groupNotice == nil, let k = keyring, let g = k.group, k.signer != nil,
              g.mainID == k.identity.deviceID, let last = k.lastRecord,
              let record = try? EpochRecord(decoding: last), record.kind == .members, record.groupID == g.groupID
        else { return }
        guard await groupStillInICloud(t) else { return }
        do {
            try await t.publish(epoch: last, groupID: g.groupID)
            let hex = Self.hex(g.groupID)
            epochPublished = "\(hex)-\(g.epoch)"
            if state?.epochSeenIn != hex { changeOutside { $0.epochSeenIn = hex } }
        } catch {
            failed(error, in: .group)
            return
        }
        await publishRecoverySeals(t)
    }

    /// With the recovery key on, the main seals this epoch's sync key and the bank logins to it, both with the MAC key it
    /// keeps, and puts both up together: never one without the other. The logins are sealed in `AppModel`
    /// (`sealedBankLogins`): the controller only ever holds the sealed bytes. Once iCloud confirms them, the state says
    /// so (`recoverySealsSaved`, the recovery row's "On"); a try that fails is tried again with the cycle's backoff
    /// (final review, I4).
    func publishRecoverySeals(_ t: ICloudTransport) async {
        guard mode == .iCloud, state?.groupNotice == nil, let app, let k = keyring, let g = k.group, k.signer != nil,
              g.mainID == k.identity.deviceID, let mac = k.recoveryMAC, let key = g.recoveryKey else { return }
        guard await groupStillInICloud(t) else {
            sealsNotSaved()
            return
        }
        // The key is on again: a delete still owed for this group's seals in this account (from when it was off) would
        // take the new ones. The new seals replace the old records; until they go up, every way out (key off, leaving
        // iCloud, Off) owes the delete again. One owed in another account still goes. If the account signed in can't
        // be told now, nothing goes up this time.
        let hex = Self.hex(g.groupID)
        if state?.iCloudOwed.recoverySeals.contains(hex) == true {
            guard let account = await ICloudTransport.accountName() else {
                sealsNotSaved()
                return
            }
            changeOutside { $0.iCloudOwed.withdraw(sealsOf: hex, in: account) }
        }
        do {
            let recovery = try SyncRecoverySeal.seal(g, macKey: mac)
            let banks = try await app.sealedBankLogins(groupID: g.groupID, epoch: g.epoch, recoveryPublicKey: key,
                                                       macKey: mac)
            try await t.publish(recovery: recovery, banks: banks, groupID: g.groupID)
            let marker = Self.sealsMarker(g)
            sealsPublished = marker
            if state?.recoverySealsSaved != marker { changeOutside { $0.recoverySealsSaved = marker } }
            cycles.resetRetries()
        } catch {
            failed(error, in: .group)
            sealsNotSaved()
        }
    }

    /// The seals didn't go up: tried again after the cycle's backoff (the next cycle's `republishIfNeeded`), never in a
    /// hot loop, and never only on the next launch.
    private func sealsNotSaved() {
        _ = cycles.exchangeFailed()
        log.notice("icloud recovery seals not saved yet: tried again later")
    }

    /// The group and epoch a recovery seal is of, as `sealsPublished` and `recoverySealsSaved` name them.
    nonisolated static func sealsMarker(_ g: SyncGroup) -> String { "\(hex(g.groupID))-\(g.epoch)" }

    // MARK: Bundles

    /// **Step 3:** this device's bundle, sealed for the group's current epoch with the next generation, if the other
    /// device lacks something in it or the epoch moved since the last upload (so a rekey re-uploads it under the new
    /// key). The first upload of a run takes this engine's records from before the update away.
    func uploadThroughICloud(_ t: ICloudTransport) async {
        guard SyncGroupRules.mayUpload(groupStatus, mode: .iCloud), let k = keyring, let g = k.group,
              let (snapshot, seq) = takeSnapshot() else { return }
        guard let built = await build(snapshot, seq: seq), let state else { return }
        let epoch = "\(Self.hex(g.groupID))-\(g.epoch)"
        guard peerView.needsSend(built.bundle) || uploadedEpoch != epoch else { return }
        guard await groupStillInICloud(t), let generation = t.nextGeneration() else { return }
        let me = k.identity.deviceID
        if state.iCloudOwed.ownBundleDevices.contains(me.hex) {
            // This device's bundle left behind when it stopped using iCloud is owed: this upload replaces it under the
            // same names, so it's no longer to go in this account (owed in another, it still goes there).
            guard let account = await ICloudTransport.accountName() else { return }
            changeOutside { $0.iCloudOwed.withdraw(bundlesOf: me.hex, in: account) }
        }
        let role = role
        let data = built.data
        do {
            let sealed = try await Task.detached(priority: .utility) {
                try BundleSeal.seal(data, group: g, me: me, role: role, generation: generation)
            }.value
            await t.upload(sealed)
            peerView.sent(built.bundle)
            uploadedEpoch = epoch
        } catch {
            failed(error, in: .upload)
            return
        }
        if !legacyRemoved {
            legacyRemoved = true
            await oweLegacyRecords(of: state.deviceID)
        }
    }

    /// Before anything goes into the group in iCloud (an epoch record, the recovery seals, a bundle): its epoch record
    /// must still be there. CKSyncEngine refetches the zone from the start on its own when its change token expires,
    /// and that fetch reports no deletions, so a group deleted meanwhile ("Delete old copy" after a restore elsewhere)
    /// would only go unreported. A record this device knows of, or one it put there or saw while the transport doesn't
    /// know yet, that no fetch, save or look-up reported since the last fetch began or its last upload is looked up by
    /// ID: gone closes the group, with nothing written; any other error writes nothing this time. Only a confirmed
    /// absence closes (a tombstone, a finished full fetch, the look-up). A record never put there nor seen has nothing
    /// to have been deleted.
    func groupStillInICloud(_ t: ICloudTransport) async -> Bool {
        guard let g = keyring?.group, let state, state.groupNotice == nil else { return false }
        switch SyncGroupRules.beforeWriting(heard: t.epochRecordHeard(groupID: g.groupID),
                                            record: t.epochRecordPresence(groupID: g.groupID),
                                            seenIn: state.epochSeenIn, groupHex: Self.hex(g.groupID)) {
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
                let code = Self.code(error)
                log.error("icloud epoch look-up failed, code \(code, privacy: .public)")
                return false
            }
        }
        // Still this group (the keyring didn't move on meanwhile): sync stops as closed.
        if keyring?.group?.groupID == g.groupID { saveNotice(.closed) }
        return false
    }

    /// This device's own bundle (its group device ID): skipped, never opened, marked or consumed.
    func isOwnBundle(_ h: BundleHeader, identity: DeviceIdentity) -> Bool { h.deviceID == identity.deviceID }

    /// **Step 4:** each whole bundle of the group in the inbox: this device's own skipped; one of a newer epoch than
    /// this device's waits for its epoch record (never counted, never consumed, no mark moved); one already queued for
    /// the merge skipped. The rest open with `BundleSeal.open` after the mark held for the device its header names,
    /// with only chunks 0 up to the header's count. Opened, its engine ID and role must be its member's. A bundle that
    /// merges is accepted (the mark rises) and consumed after the merge (`finish`); one refused is consumed now, and
    /// never retried as if it might work.
    func takeICloudBundles(_ t: ICloudTransport) async {
        guard keyringIsRead, let k = keyring, let g = k.group, SyncGroupRules.mayExchange(groupStatus) else { return }
        for case .bundle(let manifest, let chunks) in t.ready(group: g.groupID) {
            guard let header = try? BundleSeal.header(ofManifest: manifest) else { continue }
            if isOwnBundle(header, identity: k.identity) || header.epoch > g.epoch { continue }
            if (inbox + heldForUnlock).contains(where: { $0.header == header }) { continue }
            let pieces = chunks.filter { $0.key < header.chunkCount }
            let opened: (plaintext: Data, header: BundleHeader)
            do {
                opened = try BundleSeal.open(manifest: manifest, chunks: pieces, group: g, after: t.mark(for: header))
            } catch DeviceSyncError.unsupportedVersion {
                // An updated app reads it: left in the inbox (`noteICloudVersions` says to update).
                continue
            } catch {
                let code = Self.code(error)
                log.error("icloud bundle refused, code \(code, privacy: .public)")
                t.consume(header)
                continue
            }
            if newerFormatSeen { newerFormatSeen = false; clearProblem() }
            let bundle: DeviceSyncBundle
            switch await decode(opened.plaintext) {
            case .bundle(let b): bundle = b
            case .malformed: t.consume(header); continue
            // An updated app reads it: left in the inbox.
            case .newerVersion: continue
            }
            guard let member = g.member(opened.header.deviceID), bundle.deviceID == member.engineID,
                  bundle.role == member.role else {
                log.error("icloud bundle refused: not its member's")
                t.consume(header)
                continue
            }
            queueFromICloud(bundle, header: opened.header, transport: t)
        }
    }

    /// Queues a member's opened bundle for the merge at the end of this cycle, under the rules `deliver` keeps: the
    /// other kind of device, once bound only that device. One turned away is consumed (the keyring was read: this runs
    /// only then).
    private func queueFromICloud(_ bundle: DeviceSyncBundle, header: BundleHeader, transport t: ICloudTransport) {
        let bound = state?.peerDeviceID
        guard isOn, bundle.role != role, bundle.deviceID != state?.deviceID,
              bound == nil || bundle.deviceID == bound else {
            if let state, DeviceSyncPolicy.isFromAnotherDevice(bundle, state: state) {
                strayDeviceSeen = true
                setProblem(strayMessage)
                log.notice("bundle from a device this one isn't bound to was ignored")
            }
            t.consume(header)
            return
        }
        inbox.append(Inbound(bundle: bundle, waiter: nil, header: header))
    }

    /// A manifest of this group in a newer format says to update (the neutral sentence: which device is older isn't
    /// known from it), until a bundle opens again. v1 records under another engine ID than any member's are a device
    /// that hasn't joined since the update: an older Finances still syncing the old way, or an updated one that hasn't
    /// scanned again (its old records stay until it joins). The app can't tell which, so the line is the neutral
    /// "Sync needs one new scan…" (final review, minor 14).
    func noteICloudVersions(_ t: ICloudTransport) {
        guard let g = keyring?.group, let state else { return }
        if let v = t.newerFormat(group: g.groupID) {
            newerFormatSeen = true
            setProblem(Self.sentence(for: DeviceSyncError.unsupportedVersion(v), during: .syncing))
            return
        }
        let members = Set(g.members.map(\.engineID)).union([state.deviceID])
        let oldOnes = t.legacyEngineIDs().subtracting(members)
        let line = DeviceSyncWording.Keys.needsNewScan
        if !oldOnes.isEmpty {
            setProblem(line)
        } else if lastProblem == line {
            clearProblem()
        }
    }

    // MARK: The transport

    /// The running transport, made if there's none. `outsideICloudMode`: a restore runs from Off too (and turns iCloud
    /// on), and deletes still owed in iCloud are made after this device left it.
    func ensureTransport(outsideICloudMode: Bool = false) -> ICloudTransport? {
        if let transport { return transport }
        // CloudKit only with iCloud chosen (or for a restore or owed deletes), never in a demo or the sync test profile.
        guard mode == .iCloud || outsideICloudMode, !AppProfile.isSyncTest, let app, !app.isDemo,
              let files else { return nil }
        let t = ICloudTransport(stateURL: files.iCloudState,
                                onAccountChange: { [weak self] change in
                                    Task { @MainActor in await self?.accountChanged(change) }
                                },
                                onArrival: { [weak self] in
                                    Task { @MainActor in self?.request { $0.exchange = true } }
                                })
        transport = t
        iCloudFetched = false
        uploadedEpoch = nil
        sealsPublished = nil
        epochPublished = nil
        if mode == .iCloud { Task { await learnICloudAccount() } }
        return t
    }

    func accountChanged(_ change: ICloudTransport.AccountChange) async {
        // A transport running outside iCloud mode is only there for owed deletes: an account change touches nothing
        // else (the deletes stay owed in their own account), but the account this device would sync in is now the one
        // signed in, so a delete owed later (iCloud on, then off) is owed there, not in the one before (final review, I3).
        guard mode == .iCloud else {
            switch change {
            case .signIn(let current):
                signedOutFrom = nil
                usedICloudAccount(current.recordName)
                await settleICloudDeletes(now: true)
            case .signOut(let previous):
                signedOutFrom = previous.recordName
            case .switchAccounts(_, let current):
                signedOutFrom = nil
                usedICloudAccount(current.recordName)
            @unknown default:
                break
            }
            return
        }
        switch change {
        case .signIn(let current):
            iCloudSignedOut = false
            signedOutFrom = nil
            usedICloudAccount(current.recordName)
            setProblem(nil)
            request { $0.exchange = true }
            await settleICloudDeletes(now: true)
        case .signOut(let previous):
            iCloudSignedOut = true
            signedOutFrom = previous.recordName
            setProblem("Sign in to iCloud to sync.")
        case .switchAccounts:
            // Another Apple ID: its data is never merged into this one. CloudKit already writes to the new account, so
            // the main's close can't reach the old one any more: it isn't published (into the new account, the old
            // members could never see it). Sync goes through Off (the group closes on the main, a member leaves; the
            // records and the undo copy start over), then iCloud comes back on as a fresh first sync: a device that may
            // lead makes a new group, and the other waits to be added with one scan.
            iCloudSignedOut = false
            log.notice("icloud account switched: the close isn't published into the new account")
            guard await gate.enter() else { return }
            // What Off owes in iCloud (the recovery seals, records from before the update) is the old account's.
            if case .switchAccounts(let previous, _) = change { switchedFromAccount = previous.recordName }
            await turnOffHoldingGate(removeSyncedBanks: false, keepUndo: false, publishClose: false)
            switchedFromAccount = nil
            if loadState() != nil {
                // From here on this device syncs in the new account.
                if case .switchAccounts(_, let current) = change { usedICloudAccount(current.recordName) }
                saveMode(.iCloud)
                reloadGroup()
                do { try createGroupIfLeading() } catch { failed(error, in: .group) }
                registerForPushIfNeeded()
                publish()
            }
            gate.leave()
            request { $0.exchange = true }
        @unknown default:
            break
        }
    }

    func registerForPushIfNeeded() {
        guard mode == .iCloud, let app, !app.isDemo else { return }
        #if os(iOS)
        UIApplication.shared.registerForRemoteNotifications()
        #else
        NSApplication.shared.registerForRemoteNotifications()
        #endif
    }

    /// Leaving iCloud: this device's records from before the update and its own bundles come down (never the group's
    /// epoch record or seals, so the "seen" memory stays and coming back checks it), and the transport stops. If iCloud
    /// can't be reached, its local files are deleted instead, so turning iCloud on again starts with a full fetch; the
    /// records from before the update stay owed.
    func leaveICloud() async {
        // This engine's records from before the update go too (fetched first if no fetch ran): owed until confirmed,
        // and tried again after this device left iCloud (`settleICloudDeletes`).
        if let engine = loadState()?.deviceID { await oweLegacyRecords(of: engine) }
        guard let t = transport ?? ensureTransport() else {
            if let files { ICloudTransport.deleteLocalFiles(stateURL: files.iCloudState) }
            return
        }
        transport = nil
        iCloudFetched = false
        let devices = t.ownDevices()
        do {
            try await t.removeMyBundles()
        } catch {
            let code = Self.code(error)
            log.error("icloud bundles not removed, code \(code, privacy: .public)")
            if let files { ICloudTransport.deleteLocalFiles(stateURL: files.iCloudState) }
            // Owed, so they're never left behind: tried on the next launch, activation or cycle (final review, minor 1).
            await oweOwnBundles(of: devices)
        }
    }

    nonisolated static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
}
