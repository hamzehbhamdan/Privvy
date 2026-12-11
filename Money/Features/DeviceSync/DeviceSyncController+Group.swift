import Foundation
import MoneyCore
import Network
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// The group: the keyring, where this device stands, the epochs the main makes (each saved before it's sent), Remove,
/// Leave and Off's group step. The keyring as last read or written, and the group a device that may lead starts, are
/// `core`'s (`DeviceSyncCoordinator+Group.swift`).
extension DeviceSyncController {
    // MARK: The keyring

    /// Reads the keyring and the old pairing again, and works out where this device stands. A keyring that can't be read
    /// now (an iPhone not unlocked since it started) is `.unavailable`, never "no group".
    func reloadGroup() {
        core.reloadKeyring()
        hasLegacyPairing = legacyPairings.load() != nil
        refreshGroup()
        restartListener()
    }

    /// Reads the keyring and nothing else, when it hasn't been read or the last read failed (an iPhone before its first
    /// unlock): no transport, listener or cycle starts, and nothing is written. Works with sync off, so the restore row
    /// can tell "no group" from "can't read yet". A failure stays a failure and is read again on unlock.
    func readKeyringIfNeeded() {
        if case .success? = keyringRead { return }
        guard let app, !app.isDemo else { return }
        core.reloadKeyring()
        refreshGroup()
    }

    /// The keyring as last read or written; read now if it wasn't, or couldn't be
    /// (`DeviceSyncCoordinator.currentKeyring`).
    func currentKeyring() throws -> SyncKeyring? { try core.currentKeyring() }

    func keyringMakingIdentity() throws -> SyncKeyring { try core.keyringMakingIdentity() }

    /// Saves the keyring (`DeviceSyncCoordinator.saveKeyring`); the listener moves to the group's keys of now.
    func saveKeyring(_ k: SyncKeyring) throws { try core.saveKeyring(k) }

    var keyringIsRead: Bool { core.keyringIsRead }

    var keyring: SyncKeyring? { core.keyring }

    func mayLead(_ k: SyncKeyring?) -> Bool { core.mayLead(k) }

    // MARK: Where this device stands

    /// `groupStatus`, `members`, `isMain` and the group's line, from the keyring as last read, the old pairing and the
    /// state's notice. The upgrade check (`DeviceSyncUpgrade.isLegacy`) takes the real `hasGroup`: a main left alone in
    /// a group of one isn't on today's pairing.
    func refreshGroup() {
        let read: Result<SyncKeyring?, Error> = keyringRead ?? .success(nil)
        let k = keyring
        let group = k?.group
        let saved = state ?? (isOn ? nil : savedStateWhileOff())
        let legacy = DeviceSyncUpgrade.isLegacy(state: saved, hasLegacyPairing: hasLegacyPairing, hasGroup: group != nil)
        let status = SyncGroupRules.status(mode: mode, keyring: read, legacy: legacy, notice: saved?.groupNotice,
                                           mayLead: mayLead(k))
        if groupStatus != status { groupStatus = status }
        let listed = (group?.members ?? []).sorted { a, b in
            a.deviceID == group?.mainID || (b.deviceID != group?.mainID && a.joinedAt < b.joinedAt)
        }
        if members != listed { members = listed }
        let main = group != nil && group?.mainID == k?.identity.deviceID && k?.signer != nil
        if isMain != main { isMain = main }
        let sealsSaved = !main || group.map { saved?.recoverySealsSaved == Self.sealsMarker($0) } ?? true
        if recoverySaved != sealsSaved { recoverySaved = sealsSaved }
        let line = groupLine(status, group: group)
        if groupLine != line { groupLine = line }
    }

    /// What the group says on the problem line: the device that closed it (the main's kind: after a restore that's
    /// the new iPhone, not the other device), that this one was removed, that one new scan is needed, or that the Mac
    /// still runs the old version (a `"Finances-"` service seen while joined or needing the new scan).
    private func groupLine(_ status: SyncGroupStatus, group: SyncGroup?) -> String? {
        switch status {
        case .closed:
            let closer = group.flatMap { $0.member($0.mainID) }.map { $0.role == .phone ? "iPhone" : "Mac" }
            return DeviceSyncWording.Keys.turnedOff(on: closer ?? otherDevice)
        case .removed:
            return DeviceSyncWording.Keys.needsAddingAgain(this: Device.model)
        case .needsNewScan:
            return oldMacSeen ? DeviceSyncWording.Keys.update(device: "Mac") : DeviceSyncWording.Keys.needsNewScan
        case .joined:
            return oldMacSeen ? DeviceSyncWording.Keys.update(device: "Mac") : nil
        case .waitingToJoin:
            // Only the main adds devices: a member waiting (after an iCloud account switch too) is told where.
            return DeviceSyncWording.Keys.addOrRemoveOnMain(device: mainDevice)
        case .off, .unavailable, .alone:
            return nil
        }
    }

    /// The main's kind, for "Add or remove devices on your …".
    var mainDevice: String {
        guard let g = keyring?.group, let main = g.member(g.mainID) else { return Device.isMac ? "iPhone" : Device.model }
        return main.role == .phone ? "iPhone" : "Mac"
    }

    // MARK: Epochs the main makes

    /// **Turning on, and joining:** a device that may lead and has no group creates one
    /// (`DeviceSyncCoordinator.createGroupIfLeading`).
    func createGroupIfLeading() throws { try core.createGroupIfLeading() }

    func member(_ k: SyncKeyring, engineID: String, joinedAt: Date) -> SyncMember {
        core.member(k, engineID: engineID, joinedAt: joinedAt)
    }

    /// What a rekey does with the recovery key (Task 16 calls `rekey(recovery:)`).
    enum RecoveryChange {
        case keep
        /// A new recovery key: its public key goes in the group and its MAC key in the keyring, in the same write.
        case on(RecoveryKey)
        case off
    }

    /// A full rekey on the main (same members), saved before anything is published. The recovery MAC key is only ever
    /// the derivation's (`RecoveryKey.macKey()`), written with its public key, and goes with it.
    @discardableResult
    func rekey(recovery: RecoveryChange) throws -> EpochRecord {
        guard var k = try currentKeyring(), let g = k.group, let signer = k.signer, g.mainID == k.identity.deviceID
        else { throw DeviceSyncError.notInGroup }
        let next: (SyncGroup, EpochRecord)
        switch recovery {
        case .keep:
            next = try g.rekeyed(recoveryKey: g.recoveryKey, signer: signer, now: Date())
        case .on(let r):
            next = try g.rekeyed(recoveryKey: try r.publicKey(), signer: signer, now: Date())
            k.recoveryMAC = r.macKey()
        case .off:
            next = try g.rekeyed(recoveryKey: nil, signer: signer, now: Date())
            k.recoveryMAC = nil
        }
        k.group = next.0
        k.lastRecord = next.1.encoded()
        try saveKeyring(k)
        return next.1
    }

    /// One epoch record from the main, through `SyncGroup.accept`: a newer epoch is saved; a close or a removal is saved
    /// as the notice and sync stops (the listener goes; the keyring stays, to name who closed it); a forgery is dropped.
    @discardableResult
    func applyEpoch(_ payload: Data) -> EpochOutcome {
        guard var k = try? currentKeyring(), let current = k.group, let record = try? EpochRecord(decoding: payload)
        else { return .ignored }
        let outcome = SyncGroup.accept(record, current: current, identity: k.identity)
        switch outcome {
        case .advanced(let g):
            k.group = g
            do { try saveKeyring(k) } catch { return .ignored }
        case .closed:
            saveNotice(.closed)
        case .removed:
            saveNotice(.removed)
        case .forged:
            log.error("sync epoch record dropped: forged")
        case .ignored:
            break
        }
        return outcome
    }

    /// The notice is saved in the state, and sync stops: the listener goes.
    func saveNotice(_ notice: GroupNotice) {
        changeOutside { $0.groupNotice = notice }
        refreshGroup()
        restartListener()
    }

    // MARK: Remove and Leave

    /// The main removes a device (one that stopped syncing included): a new epoch without it, saved first. In iCloud it
    /// goes out as the epoch record, and this device's bundle goes up again under the new key; on Nearby it reaches no
    /// one, and the listener's new keys keep it out.
    func removeDevice(_ id: SyncDeviceID) async {
        guard let app, !app.isDemo, isOn else { return }
        guard await gate.enter() else { return }
        defer { gate.leave() }
        do {
            guard var k = try currentKeyring(), let g = k.group, let signer = k.signer, g.mainID == k.identity.deviceID
            else {
                setProblem(DeviceSyncWording.Keys.addOrRemoveOnMain(device: mainDevice))
                return
            }
            guard id != g.mainID, g.member(id) != nil else { return }
            let (next, record) = try g.removing(id, signer: signer, now: Date())
            k.group = next
            k.lastRecord = record.encoded()
            try saveKeyring(k)
            setProblem(nil)
        } catch {
            failed(error, in: .group)
            setProblem(Self.sentence(for: error, during: .syncing))
        }
        await publishNewEpoch()
        publish()
    }

    /// After the main made an epoch: in iCloud it goes up (with the recovery seals when on), and this device's bundle
    /// goes up again under the new key on the next cycle.
    func publishNewEpoch() async {
        guard mode == .iCloud, let t = ensureTransport() else { return }
        await publishEpoch(t)
        request { $0.send = true }
    }

    /// A member leaves its group: sync goes off on it and its keys go (Off on a member is Leave). The main removes it
    /// later, as a device that stopped syncing.
    func leave() async {
        guard !isMain else { return }
        await turnOff(removeSyncedBanks: false)
    }

    // MARK: Off

    /// **Off's group step.** On the main the group closes: its recovery seals (if the key is on) are owed for deletion
    /// first, in their own step, so nothing about the close can skip them (`oweRecoverySeals`: kept until iCloud
    /// confirms, after leaving iCloud too, and in the old account after a switch). `closing()` is saved as its last
    /// record (as every epoch it makes), then goes out: in iCloud as the group's epoch record, through the transport
    /// still running (unless the account was switched: CloudKit would write it into the new account), and on Nearby to
    /// the other device if it can be reached now. On a member it's Leave. Either way the keyring goes, and the old
    /// pairing with it. If the keyring can't be deleted, it's saved without the group, its signer, last record and
    /// recovery MAC key, so nothing can resume the closed group (carry 20).
    func leaveGroup(publishClose: Bool = true) async {
        if var k = try? currentKeyring(), let g = k.group, let signer = k.signer, g.mainID == k.identity.deviceID {
            // A closed group can't be restored (`DeviceSyncRestore.roster`): its recovery seals go.
            if g.recoveryKey != nil { await oweRecoverySeals(of: g.groupID) }
            do {
                let record = try g.closing(signer: signer, now: Date())
                k.lastRecord = record.encoded()
                try keyrings.save(k)
                // Never into a group already stopped, nor one deleted from iCloud (it would put its record back).
                if publishClose, mode == .iCloud, let t = transport ?? ensureTransport(), await groupStillInICloud(t) {
                    do {
                        try await t.publish(epoch: record.encoded(), groupID: g.groupID)
                    } catch {
                        failed(error, in: .group)
                    }
                }
                if mode == .nearby, role == .phone, groupStatus == .joined, let state {
                    deliverClosing(record, group: g, me: k.identity.deviceID, engineID: state.deviceID)
                }
            } catch {
                failed(error, in: .group)
            }
        }
        let identity = (try? currentKeyring())?.identity
        do {
            try keyrings.delete()
            keyringRead = .success(nil)
        } catch {
            failed(error, in: .group)
            if let identity, (try? keyrings.save(SyncKeyring(identity: identity))) != nil {
                keyringRead = .success(SyncKeyring(identity: identity))
            } else {
                keyringRead = nil
            }
        }
        if state?.epochSeenIn != nil { changeOutside { $0.epochSeenIn = nil } }
        legacyPairings.delete()
        hasLegacyPairing = false
        oldMacSeen = false
        refreshGroup()
        restartListener()
    }

    /// The close on Nearby, best-effort and in the background so Off never waits on a Mac that isn't there: on the
    /// keys of the epoch it closes, signed before the keyring goes. The Mac checks it (`SyncGroup.accept`) and shows
    /// "Sync was turned off on your iPhone."
    private func deliverClosing(_ record: EpochRecord, group: SyncGroup, me: SyncDeviceID, engineID: String) {
        let keys = NearbySessionKeys(group: group)
        let hello = NearbySessionHello(deviceID: me, engineID: engineID, role: role)
        let payload = record.encoded()
        Task.detached(priority: .utility) {
            do {
                try await NearbyClient.deliver(record: payload, keys: keys, endpoint: NearbyTLS.endpoint(keys), hello: hello,
                                               timeout: .seconds(10))
            } catch {
                let code = Self.code(error)
                log.notice("nearby close not delivered, code \(code, privacy: .public)")
            }
        }
    }
}
