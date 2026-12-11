import Foundation

/// What state sync is in, as the screens and the controller read it (design §9, §11).
public enum SyncGroupStatus: Equatable, Sendable {
    /// Sync is off.
    case off
    /// The keyring can't be read right now (an iPhone not unlocked since it started). Never "no group".
    case unavailable
    /// Paired the old way: one new scan sets up the new encryption.
    case needsNewScan
    /// No group yet, and this device can't start one: it waits to be added by the main device.
    case waitingToJoin
    /// This device is the only member, or can start the group: nothing to sync with yet.
    case alone
    /// In a group with another device.
    case joined
    /// The main device removed this one: it has to be added again.
    case removed
    /// Sync was turned off on the other device, which closed the group.
    case closed
}

/// What the other device last said about the group, kept in `DeviceSyncState.groupNotice` until the person acts on it.
public enum GroupNotice: String, Codable, Sendable {
    case removed, closed
}

/// Whether a device is still on today's pairing, from before the update.
public enum DeviceSyncUpgrade {
    /// A pre-update pairing is still held (§9: each device keeps it until it has joined), or the state names a peer
    /// (bound, or let go by a new code) and there is no keyring group: it synced the old way and needs one new scan.
    /// With a group, the peer in the state is only the engine ID carried over, so only the pairing counts.
    public static func isLegacy(state: DeviceSyncState?, hasLegacyPairing: Bool, hasGroup: Bool) -> Bool {
        if hasLegacyPairing { return true }
        guard let state, !hasGroup else { return false }
        return state.peerDeviceID != nil || state.lastPeerDeviceID != nil
    }
}

/// Whether the zone holds a group's epoch record, as the iCloud transport knows it: unknown until a fetch finished
/// since it started (or since a sign-out or a reset forgot what it knew).
public enum EpochRecordPresence: Equatable, Sendable {
    case there, absent, unknown
}

/// The rules around the group, pure so they're tested here and the controller only calls them. Main is a role
/// (`mayLead`), never a platform.
public enum SyncGroupRules {
    public enum JoinAftermath: Equatable, Sendable {
        /// Carry on as before: the same device.
        case keep
        /// The scanner: another device than the one it synced with, so sync starts over before the pairing is saved.
        case startOver
        /// The shower: the device bound is another one, so the binding is let go (`DeviceSyncState.letPeerGo`).
        case letPeerGo
    }

    /// In this order: off; an unreadable keyring (never read as "no group", so never `.waitingToJoin` or
    /// `.needsNewScan`); a notice; a group of two or more; a legacy pairing; then the group of one or none, where a
    /// device that `mayLead` is `.alone` (it can create the group, so iCloud upload works alone, §9) and any other
    /// waits to join.
    ///
    /// A group of two or more is `.joined` even if the old pairing is still listed: the new scan is done, and the old
    /// pairing is only waiting to be cleaned up.
    public static func status(mode: DeviceSyncMode, keyring: Result<SyncKeyring?, Error>, legacy: Bool,
                              notice: GroupNotice?, mayLead: Bool) -> SyncGroupStatus {
        guard mode != .off else { return .off }
        let loaded: SyncKeyring?
        switch keyring {
        case .failure: return .unavailable
        case .success(let k): loaded = k
        }
        switch notice {
        case .removed: return .removed
        case .closed: return .closed
        case nil: break
        }
        let members = loaded?.group?.members.count ?? 0
        if members >= 2 { return .joined }
        if legacy { return .needsNewScan }
        if members == 1 { return .alone }
        return mayLead ? .alone : .waitingToJoin
    }

    /// Nothing is exchanged with another device before it's joined.
    public static func mayExchange(_ s: SyncGroupStatus) -> Bool { s == .joined }

    /// iCloud keeps a copy even alone (the group exists and can seal it); Nearby needs the other device.
    public static func mayUpload(_ s: SyncGroupStatus, mode: DeviceSyncMode) -> Bool {
        switch s {
        case .joined: true
        case .alone: mode == .iCloud
        default: false
        }
    }

    /// A keyring whose last record is its own group's close: Off closed the group, then couldn't delete the keyring.
    /// The group is over and never resumed, so nothing can republish a close for a live group (Task 16, carry 20).
    public static func endsInItsClose(_ k: SyncKeyring) -> Bool {
        guard let g = k.group, let last = k.lastRecord, let record = try? EpochRecord(decoding: last) else { return false }
        return record.kind == .closed && record.groupID == g.groupID
    }

    /// Where the group's epoch record stands after an iCloud fetch, for a device that remembers the group whose record
    /// it put there or saw (`DeviceSyncState.epochSeenIn`, as hex). Only a confirmed absence counts as gone: unknown
    /// (the transport hasn't finished a fetch since it started, signed out, or the zone was reset) is never "deleted".
    public enum EpochPresence: Equatable, Sendable {
        /// There: it's remembered as seen.
        case present
        /// Confirmed gone though this device put it there or saw it: deleted with the group ("Delete old copy" after a
        /// restore, a deleted zone, a tombstone). Sync stops as closed, and nothing is republished.
        case deleted
        /// Confirmed not there, and never there as far as this device knows: the main publishes it (it made the group,
        /// then stopped, or made it on Nearby); a member waits.
        case neverSeen
        /// Not known yet: wait, and look it up by ID before writing into the group.
        case unknown
    }

    public static func epochPresence(_ record: EpochRecordPresence, seenIn: String?, groupHex: String) -> EpochPresence {
        switch record {
        case .there: .present
        case .absent: seenIn == groupHex ? .deleted : .neverSeen
        case .unknown: .unknown
        }
    }

    /// The main's republish rule (Task 16, carry 7): its newest epoch record goes up again if iCloud's is older or it
    /// was never there; never once it was deleted, and not while it isn't known. `heldEpoch` is the epoch of the record
    /// the last fetch held, if any; `publishedThisRun` that this device's own save of the current epoch was confirmed
    /// (CKSyncEngine doesn't fetch a device's own saves back).
    public static func mainRepublishes(_ presence: EpochPresence, heldEpoch: UInt32?, groupEpoch: UInt32,
                                       publishedThisRun: Bool) -> Bool {
        switch presence {
        case .deleted, .unknown: return false
        case .neverSeen: return true
        case .present: return !publishedThisRun && (heldEpoch ?? 0) < groupEpoch
        }
    }

    /// What to do before anything goes into the group in iCloud (an epoch record, the recovery seals, a bundle).
    public enum BeforeWriting: Equatable, Sendable {
        /// Go ahead.
        case write
        /// Look its epoch record up by ID first: the last fetches didn't report it (CKSyncEngine's own refetch after an
        /// expired change token reports no deletions), or the transport doesn't know yet. Gone means the group was
        /// deleted.
        case lookUp
        /// The record is confirmed gone though this device put it there or saw it: the group was deleted. Nothing goes
        /// in.
        case closed
    }

    /// `heard`: what a fetch, a confirmed save or a look-up said of the record since the last fetch began or the last
    /// upload (true there, false deleted), nil if nothing. Heard there is written to; heard deleted (a tombstone, a
    /// look-up's "not found") closes a group this device put there or saw. Otherwise by presence: confirmed gone closes,
    /// never there nor seen is written to (the main publishes it, a member waits), known there is looked up, and
    /// unknown is looked up if this device put it there or saw it. Unknown never closes.
    public static func beforeWriting(heard: Bool?, record: EpochRecordPresence, seenIn: String?,
                                     groupHex: String) -> BeforeWriting {
        let seen = seenIn == groupHex
        if let heard { return heard || !seen ? .write : .closed }
        switch epochPresence(record, seenIn: seenIn, groupHex: groupHex) {
        case .deleted: return .closed
        case .neverSeen: return .write
        case .present: return .lookUp
        case .unknown: return seen ? .lookUp : .write
        }
    }

    /// This device is the main of its group, or has no group and can hold the bank links.
    public static func mayLead(canHoldBankLinks: Bool, keyring: SyncKeyring?) -> Bool {
        if let group = keyring?.group { return group.mainID == keyring?.identity.deviceID }
        return canHoldBankLinks
    }

    /// Why the main refuses to add a device without asking the person. The raw value is the code its log line carries.
    public enum AddRefusal: Int, Equatable, Sendable, CaseIterable {
        /// No room for another device: the one that stopped syncing is removed first.
        case full = 1
        /// It's already in the group under another entry: another member has its engine ID (after a restore, the old
        /// iPhone shares the new one's), or its own entry has another engine ID or role. That entry is removed first.
        case clash = 2
        /// It claims a member's device ID with another key. A join never swaps a member's key.
        case forged = 3
    }

    /// Whether the main refuses to add `m` to `g` without asking, and why; nil to ask "Add?". The same device
    /// scanning again (its device ID, key, engine ID and role) is asked, even in a full group. Checked when the request
    /// comes and again just before the welcome, since the group may change while "Add?" is up. In this order: a
    /// member's ID with another key; the same device under another entry; then a full group.
    public static func addRefusal(_ m: SyncMember, to g: SyncGroup) -> AddRefusal? {
        let existing = g.member(m.deviceID)
        if let existing {
            guard existing.publicKey == m.publicKey else { return .forged }
            guard existing.engineID == m.engineID, existing.role == m.role else { return .clash }
        }
        if g.members.contains(where: { $0.deviceID != m.deviceID && $0.engineID == m.engineID }) { return .clash }
        if existing == nil, !g.mayAddDevice { return .full }
        return nil
    }

    /// What to do with the sync records after joining `other`. The group is always kept.
    /// The scanner applies `DeviceSyncPolicy.startsOverBeforePairing`. The shower lets go of a binding to another
    /// device, as a new code did before (`letPeerGo`); the same device, or none, is kept.
    public static func afterJoin(state: DeviceSyncState, other: SyncMember, showed: Bool) -> JoinAftermath {
        if showed {
            guard let peer = state.peerDeviceID, peer != other.engineID else { return .keep }
            return .letPeerGo
        }
        return DeviceSyncPolicy.startsOverBeforePairing(state, with: other.engineID) ? .startOver : .keep
    }
}
