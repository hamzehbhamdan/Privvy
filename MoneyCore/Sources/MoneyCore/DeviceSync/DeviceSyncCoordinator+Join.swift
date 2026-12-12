import Foundation

/// Joining, in either sync mode: what each side does before, during and after the join itself (`JoinDriver`). Which
/// device shows the code, the person's "Add?" and what the screen says stay with the app.
extension DeviceSyncCoordinator {
    /// Why a join can't start here.
    public enum JoinBlock: Error, Equatable {
        case demo, syncOff, notReady
    }

    /// Before a join: not the demo, sync on, the state loaded, and on a device that may lead its group (made now if it
    /// has none); then the keyring, with this device's identity (made the first time). Throws `JoinBlock`, or what a
    /// step threw.
    public func prepareJoin() throws -> SyncKeyring {
        guard let host, !host.isDemo else { throw JoinBlock.demo }
        guard isOn else { throw JoinBlock.syncOff }
        guard loadState() != nil else { throw JoinBlock.notReady }
        try createGroupIfLeading()
        return try keyringMakingIdentity()
    }

    /// What the main does with a device asking to join, before asking the person.
    public enum AddCheck: Equatable, Sendable {
        /// Asked: the person says Add or Cancel.
        case ask
        /// No group as last read: no without asking, and with no reason of its own.
        case noGroup
        /// No without asking (`SyncGroupRules.addRefusal`): what to do first.
        case refused(SyncGroupRules.AddRefusal)
    }

    /// The main, asked to add `m`, from the group as last read. Refused without asking: a member's device ID with
    /// another key, the same device under another entry, and a full group. The same device scanning again, with its
    /// own key, is asked.
    public func checkAdd(_ m: SyncMember) -> AddCheck {
        guard let g = keyring?.group else { return .noGroup }
        if let refusal = SyncGroupRules.addRefusal(m, to: g) { return .refused(refusal) }
        return .ask
    }

    /// This device's part in a join, from `k` (`prepareJoin`): who it is, whether it leads, and on the main the
    /// person's "Add?" (`confirm`) and the welcome.
    public func joinSide(_ k: SyncKeyring, confirm: @escaping @Sendable (SyncMember) async -> Bool) -> JoinSide {
        let me = member(k, engineID: state?.deviceID ?? "", joinedAt: SyncStamp.baselineDate)
        return JoinSide(identity: k.identity, me: me, mayLead: mayLead(k), confirm: confirm,
                        welcome: { [weak self] m in
                            guard let self else { throw CancellationError() }
                            return try await self.welcome(m)
                        })
    }

    /// On the main, after Add: the group with the member in it, joined now, saved **before** the welcome goes, so no
    /// device ever holds a group the main doesn't. The refusals are checked again first, on the group as it is now: it
    /// may have changed while "Add?" was up. Refused, the screen hears why and the join ends with `.cancelled`.
    public func welcome(_ m: SyncMember) throws -> JoinWelcome {
        guard var k = try currentKeyring(), let g = k.group, let signer = k.signer else { throw DeviceSyncError.notInGroup }
        if let refusal = SyncGroupRules.addRefusal(m, to: g) {
            screen?.addWasRefused(refusal, joining: m)
            throw DeviceSyncError.cancelled
        }
        let joined = SyncMember(deviceID: m.deviceID, engineID: m.engineID, name: m.name, role: m.role,
                                publicKey: m.publicKey, joinedAt: environment.now())
        let (next, record) = try g.adding(joined, signer: signer, now: environment.now())
        k.group = next
        k.lastRecord = record.encoded()
        try saveKeyring(k)
        return JoinWelcome(mainKey: signer.publicKey, record: record)
    }

    /// After a join went through, on either side, the group first, whatever runs next: the main already holds it with
    /// this device in it. A device that joined keeps the group it got and no signer, recovery MAC or record of its
    /// own. Throws if the keyring can't be read or saved.
    public func keepJoinedGroup(_ result: JoinResult) throws -> SyncKeyring {
        guard var joined = try currentKeyring() else { throw DeviceSyncError.notInGroup }
        if case .joined(let g) = result {
            joined.group = g
            joined.signer = nil
            joined.recoveryMAC = nil
            joined.lastRecord = nil
        }
        try saveKeyring(joined)
        return joined
    }

    /// Then, with the gate held: the group's notice goes, the Nearby gate and the peer view are forgotten, a bundle
    /// still queued from a device outside the group joined goes, and `SyncGroupRules.afterJoin` with the device on the
    /// other end (`otherID`): the shower lets go of a binding to another device; the scanner starts its records over
    /// (keeping the group) if the shower is another device than the one it synced with, and makes what came from any
    /// other device its own.
    ///
    /// A queued bundle from outside the group would be merged next and bind this device back to the one it came from
    /// (a merge that failed before the old group closed leaves one). The new group's first sync brings everything
    /// again, so nothing is lost; a member's bundle that arrived meanwhile stays.
    public func settleJoin(_ k: SyncKeyring, other otherID: SyncDeviceID?, showed: Bool) async {
        if state?.groupNotice != nil { changeOutside { $0.groupNotice = nil } }
        peerGate.reset()
        peerView = DeviceSyncPeerView()
        cycleHost?.dropInbox(except: Set(k.group?.members.map(\.engineID) ?? []))
        guard let g = k.group, let otherID, let other = g.member(otherID), let s = loadState() else { return }
        if showed {
            if SyncGroupRules.afterJoin(state: s, other: other, showed: true) == .letPeerGo {
                changeOutside { $0.letPeerGo() }
            }
        } else {
            if SyncGroupRules.afterJoin(state: s, other: other, showed: false) == .startOver {
                await startOverRecords()
            }
            // What came from another device is this one's own before its first bundle to this one.
            if let current = loadState(), DeviceSyncPolicy.releasesCopies(current, binding: other.engineID) {
                changeOutside { _ = $0.releaseCopies(notFrom: other.engineID) }
            }
        }
    }

    /// The scanner's start-over before anything is exchanged with another device than the one it synced with: Off and
    /// On again, for the records only. The group, the keyring and the mode stay.
    func startOverRecords() async {
        if mode == .iCloud { await transports?.leaveICloud() }
        peerGate.reset()
        cycleHost?.dropInbox(except: [])
        peerView = DeviceSyncPeerView()
        screen?.strayDeviceIsForgotten()
        resetState()
        storage?.deleteUndoCopy(clockToo: true)
    }
}
