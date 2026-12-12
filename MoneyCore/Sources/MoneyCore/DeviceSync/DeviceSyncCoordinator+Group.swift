import Foundation
import os

private let log = Logger(subsystem: "com.example.money", category: "devicesync")

/// The group: the keyring as last read or written, the group a device that may lead starts, the main's rekey, and
/// what the group says to this device (its epoch records, and the notice that stops sync).
extension DeviceSyncCoordinator {
    // MARK: The keyring

    /// Reads the keyring again, put right as `checked` says, and keeps what the read gave. A keyring that can't be
    /// read now (an iPhone not unlocked since it started) is a failure, never "no group".
    @discardableResult
    public func reloadKeyring() -> Result<SyncKeyring?, Error> {
        let read = Result { try keyrings.load().map(checked) }
        keyringRead = read
        return read
    }

    /// The keyring as last read or written; read now if it wasn't, or couldn't be. Throws `.filesUnavailable` while it
    /// can't be read.
    public func currentKeyring() throws -> SyncKeyring? {
        if case .success(let k)? = keyringRead { return k }
        return try reloadKeyring().get()
    }

    /// The keyring, made with a new identity the first time one is needed.
    public func keyringMakingIdentity() throws -> SyncKeyring {
        if let k = try currentKeyring() { return k }
        let k = SyncKeyring(identity: try environment.makeIdentity())
        try saveKeyring(k)
        return k
    }

    /// Saves the keyring in one write: the group, the main's last record and the recovery MAC key always go together.
    /// Then the Nearby listener moves to the group's keys of now (a listener keeps the keys and roster it started with,
    /// so every save replaces it, and a removed device is out at once).
    public func saveKeyring(_ k: SyncKeyring) throws {
        do {
            try keyrings.save(k)
        } catch {
            let code = (error as NSError).code
            log.error("sync keyring not saved, code \(code, privacy: .public)")
            throw error
        }
        keyringRead = .success(k)
        screen?.groupWasChanged()
        transports?.restartListener()
    }

    /// The recovery MAC key is the main's, and only while its group has a recovery key: a keyring with one and not the
    /// other is put right (a stale MAC key makes seals that never open). Whether the MAC key matches the recovery key
    /// itself can't be told from the public key and the MAC key alone; the two are only ever written together
    /// (`rekey(recovery:)`). A main whose group has a recovery key and no MAC key can't seal: logged.
    private func checked(_ k: SyncKeyring) -> SyncKeyring {
        // A group whose last record is its own close is over: Off closed it and then couldn't delete the keyring. It's
        // never resumed, so the republish rule can't put a close up for a live group.
        if SyncGroupRules.endsInItsClose(k) {
            let fresh = SyncKeyring(identity: k.identity)
            log.error("sync keyring held a closed group; it was let go")
            try? keyrings.save(fresh)
            return fresh
        }
        let holdsMAC = k.recoveryMAC != nil
        let mayHoldMAC = k.signer != nil && k.group?.recoveryKey != nil
        if mayHoldMAC, !holdsMAC, k.group?.mainID == k.identity.deviceID {
            log.error("sync keyring has a recovery key and no MAC key")
        }
        guard holdsMAC && !mayHoldMAC else { return k }
        var fixed = k
        fixed.recoveryMAC = nil
        log.error("sync keyring held a recovery MAC key without its group's recovery key")
        try? keyrings.save(fixed)
        return fixed
    }

    /// The keyring was read (or written) and the read went through: there's one, or there's none.
    public var keyringIsRead: Bool {
        if case .success? = keyringRead { return true }
        return false
    }

    /// The keyring as last read, nil if there's none or it can't be read now.
    public var keyring: SyncKeyring? {
        guard case .success(let k)? = keyringRead else { return nil }
        return k
    }

    /// This device may lead a join: the main of its group, or no group and it can hold the bank links.
    public func mayLead(_ k: SyncKeyring?) -> Bool {
        SyncGroupRules.mayLead(canHoldBankLinks: canHoldBankLinks, keyring: k)
    }

    // MARK: Epochs the main makes

    /// **At launch:** `createGroupIfLeading`, unless sync has to be set up again here (its records name another device
    /// and it holds no group, `SyncGroupRules.needsSettingUpAgain`): then it makes none, and says so until sync is
    /// turned off and on. Turning on, a restore and a join still make one.
    public func createGroupAtLaunch() throws {
        guard let state = loadState(),
              !SyncGroupRules.needsSettingUpAgain(state: state, hasGroup: try currentKeyring()?.group != nil)
        else { return }
        try createGroupIfLeading()
    }

    /// **Turning on, and joining:** a device that may lead and has no group creates one, as its only member and main
    /// (epoch 1, a new signer, no recovery key). Any other waits to be added.
    public func createGroupIfLeading() throws {
        guard let state = loadState(), mayLead(try currentKeyring()) else { return }
        var k = try keyringMakingIdentity()
        guard k.group == nil else { return }
        let signer = try environment.makeSigner()
        let (g, record) = try SyncGroup.create(me: member(k, engineID: state.deviceID, joinedAt: environment.now()),
                                               signer: signer, now: environment.now())
        k.signer = signer
        k.recoveryMAC = nil
        k.group = g
        k.lastRecord = record.encoded()
        try saveKeyring(k)
    }

    /// What a rekey does with the recovery key.
    public enum RecoveryChange: Sendable {
        case keep
        /// A new recovery key: its public key goes in the group and its MAC key in the keyring, in the same write.
        case on(RecoveryKey)
        case off
    }

    /// A full rekey on the main (same members), saved before anything is published. The recovery MAC key is only ever
    /// the derivation's (`RecoveryKey.macKey()`), written with its public key, and goes with it.
    @discardableResult
    public func rekey(recovery: RecoveryChange) throws -> EpochRecord {
        guard var k = try currentKeyring(), let g = k.group, let signer = k.signer, g.mainID == k.identity.deviceID
        else { throw DeviceSyncError.notInGroup }
        let next: (SyncGroup, EpochRecord)
        switch recovery {
        case .keep:
            next = try g.rekeyed(recoveryKey: g.recoveryKey, signer: signer, now: environment.now())
        case .on(let r):
            next = try g.rekeyed(recoveryKey: try r.publicKey(), signer: signer, now: environment.now())
            k.recoveryMAC = r.macKey()
        case .off:
            next = try g.rekeyed(recoveryKey: nil, signer: signer, now: environment.now())
            k.recoveryMAC = nil
        }
        k.group = next.0
        k.lastRecord = next.1.encoded()
        try saveKeyring(k)
        return next.1
    }

    // MARK: What the group says

    /// One epoch record from the main, through `SyncGroup.accept`: a newer epoch is saved; a close or a removal is saved
    /// as the notice and sync stops (the listener goes; the keyring stays, to name who closed it); a forgery is dropped.
    /// Nothing without a readable keyring holding a group, or for a record that doesn't decode; an epoch whose keyring
    /// can't be saved is left as if never heard (`.ignored`), to be heard again.
    @discardableResult
    public func applyEpoch(_ payload: Data) -> EpochOutcome {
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

    /// The group said this device was removed, or that sync was turned off on the main: the notice is saved in the
    /// state, and sync stops (where this device stands is worked out again, and the listener goes). The keyring stays,
    /// to name who closed the group. Nothing is saved while the state isn't loaded.
    public func saveNotice(_ notice: GroupNotice) {
        changeOutside { $0.groupNotice = notice }
        screen?.groupWasChanged()
        transports?.restartListener()
    }

    /// This device as a member: its identity, its engine (the state's device ID), its kind's name and role.
    public func member(_ k: SyncKeyring, engineID: String, joinedAt: Date) -> SyncMember {
        SyncMember(deviceID: k.identity.deviceID, engineID: engineID, name: environment.deviceName, role: role,
                   publicKey: k.identity.publicKey, joinedAt: joinedAt)
    }
}
