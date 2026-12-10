import Foundation

/// The rules the app's sync controller follows: when sync may run, what the Mac may do with Plaid, and whose bundle
/// is merged. Pure, so it's tested here; the controller only calls it.
public enum DeviceSyncPolicy {
    /// Whether anything may be sent or merged. Never in a demo (its data isn't the person's), never with sync off.
    public static func mayExchange(isDemo: Bool, mode: DeviceSyncMode) -> Bool {
        !isDemo && mode != .off
    }

    /// With sync on, the iPhone owns the banks: the Mac never links, refreshes or removes them through Plaid.
    public static func macMayUsePlaid(mode: DeviceSyncMode) -> Bool {
        mode == .off
    }

    /// The one bundle to merge from what arrived, or nil to merge nothing.
    ///
    /// Only bundles from a device of the other kind count, never this device's own. Once bound, only the bound
    /// device's newest bundle; everything else (an old install, another phone) is ignored. Before binding, the newest
    /// (iCloud, where every device's bundle waits in the zone) or the first to arrive (Nearby, where the first phone
    /// that got through is the one being paired). The caller binds the returned bundle's device once the merge is saved.
    public static func pickBundle(_ bundles: [DeviceSyncBundle], state: DeviceSyncState,
                                  newestWhenUnbound: Bool) -> DeviceSyncBundle? {
        let others = bundles.filter { $0.role != state.role && $0.deviceID != state.deviceID && !isStale($0, state: state) }
        if let peer = state.peerDeviceID {
            return others.filter { $0.deviceID == peer }.max { $0.createdAt < $1.createdAt }
        }
        return newestWhenUnbound ? others.max { $0.createdAt < $1.createdAt } : others.first
    }

    /// A bundle from the device this one syncs with, in the session last merged, made before the newest one merged
    /// from it: it arrived late, and merging it would take that device's data back in time (its bank's rows replaced
    /// by older ones, and with a row gone, an edit made here on it since). Never merged.
    public static func isStale(_ bundle: DeviceSyncBundle, state: DeviceSyncState) -> Bool {
        guard let newest = state.peerBundleAt, let session = bundle.sessionID, session == state.peerSessionID,
              bundle.deviceID == (state.peerDeviceID ?? state.lastPeerDeviceID) else { return false }
        return bundle.createdAt < newest
    }

    /// An item this device holds as a copy of the other device's (`receivedItemIDs`), with sync on or off: only its
    /// owner adds statements or statement balances to it. Added here, they'd be gone without a word at the owner's
    /// next bundle, which replaces the copy. Copies let go as another device bound (`releaseCopies`) are this
    /// device's own. `state` is the one saved; nil (sync never set up) holds no copies.
    public static func isPeersCopy(_ itemID: String, state: DeviceSyncState?) -> Bool {
        state?.receivedItemIDs.contains(itemID) ?? false
    }

    /// A bundle from a device of the other kind that this one isn't bound to (another iPhone syncing through the same
    /// iCloud). Never merged and never rebound to on its own; the app tells the person instead.
    public static func isFromAnotherDevice(_ bundle: DeviceSyncBundle, state: DeviceSyncState) -> Bool {
        guard bundle.role != state.role, bundle.deviceID != state.deviceID, let peer = state.peerDeviceID else { return false }
        return bundle.deviceID != peer
    }

    // MARK: Never a silent rebind

    /// This device is bound to a peer, remembers one a new code let go, or has synced (an older state that doesn't name
    /// its peer). The Mac warns before a new code then: a different iPhone would start sync over.
    public static func hasPeerHistory(_ state: DeviceSyncState) -> Bool {
        state.peerDeviceID != nil || state.lastPeerDeviceID != nil || state.firstSyncAt != nil
    }

    /// Binding `peer` would switch this device from the one it synced with (bound, or let go by a new code) to another,
    /// or to one it can't tell apart from another (history without a named peer), on any transport. Such a binding is
    /// a fresh first sync (undo copy, duplicate-category collapse, first-sync message), never a silent rebind; the
    /// same device carries on with everything (stamps, removals waiting to be delivered, the first sync's time).
    public static func bindsAfresh(_ state: DeviceSyncState, peer: String) -> Bool {
        hasPeerHistory(state) && (state.peerDeviceID ?? state.lastPeerDeviceID) != peer
    }

    /// iPhone: whether sync starts over (off, then on again) before the pairing read from a Mac's code is saved. It
    /// knows the Mac from the code: the same Mac carries on, another starts over. (The Mac never starts over before a
    /// new code: it can't know which iPhone will scan it, so it decides as that iPhone binds, `bindsAfresh`.)
    public static func startsOverBeforePairing(_ state: DeviceSyncState, with macDeviceID: String) -> Bool {
        bindsAfresh(state, peer: macDeviceID)
    }

    /// Mac, over Nearby: whether letting `peer`'s hello in changes the records before the reply is made
    /// (`DeviceSyncApply.admit`): it's a different iPhone than the one this Mac synced with, or than the one its copies
    /// came from (or they came from a device not known). Otherwise there's nothing to decide.
    public static func admitChangesRecords(_ state: DeviceSyncState, peer: String) -> Bool {
        bindsAfresh(state, peer: peer) || releasesCopies(state, binding: peer)
    }

    /// Binding `peer` makes the copies this device holds its own: they came from another device, or from one not known.
    /// (The iPhone, pairing with a Mac's code, lets them go before its first bundle to it: `releaseCopies(notFrom:)`.)
    public static func releasesCopies(_ state: DeviceSyncState, binding peer: String) -> Bool {
        state.copiesFrom.map { $0 != peer } ?? false
    }

    // MARK: When one side starts over, the other starts over with it

    /// The device this one syncs with (bound, or let go by a new code) sent a bundle from another session than the one
    /// last merged: it started over (sync turned off and on, unpaired, its first sync undone). This device then starts
    /// over too, so this merge is a first sync on both sides and nothing diverges. A bundle without a session (an older
    /// one, or one from a device not settled yet, see `DeviceSyncBundle.make`), or a state that has merged none with a
    /// session yet (never synced, an older state, or one that just started over itself), carries on as usual. Another
    /// device altogether is `bindsAfresh`.
    public static func peerStartedOver(_ state: DeviceSyncState, bundle: DeviceSyncBundle) -> Bool {
        guard let last = state.peerSessionID, let session = bundle.sessionID else { return false }
        return (state.peerDeviceID ?? state.lastPeerDeviceID) == bundle.deviceID && session != last
    }
}

/// Which phones the Mac's listener lets in. Once a phone is bound, only that one. Before that (just after a new QR
/// code), the first phone holds the place while its exchange runs, so a second device that has the code can't fetch
/// the Mac's data meanwhile; if that exchange never finishes, the hold runs out and another phone may try.
public struct NearbyPeerGate: Sendable {
    public static let holdFor: TimeInterval = 90

    private var heldBy: String?
    private var heldUntil: Date = .distantPast

    public init() {}

    public mutating func admit(_ deviceID: String, boundPeer: String?, now: Date) -> Bool {
        if let boundPeer { return deviceID == boundPeer }
        if let heldBy, heldBy != deviceID, heldUntil > now { return false }
        heldBy = deviceID
        heldUntil = now.addingTimeInterval(Self.holdFor)
        return true
    }

    /// A new pairing: whoever held the place before no longer does.
    public mutating func reset() {
        heldBy = nil
        heldUntil = .distantPast
    }

    /// The Mac's whole decision on a phone's hello, from the records as they are: turned away, let in, or let in once
    /// the binding is decided (`DeviceSyncApply.admit`, after waiting its turn behind a running cycle). It's asked
    /// again with the records as they are after that wait: another iPhone may have bound the Mac meanwhile (its hold
    /// on the place ran out while this one waited), and then this one is turned away, never let in to start the Mac
    /// over again.
    public mutating func admission(_ phone: String, state: DeviceSyncState, now: Date) -> NearbyAdmission {
        guard admit(phone, boundPeer: state.peerDeviceID, now: now) else { return .refuse }
        return DeviceSyncPolicy.admitChangesRecords(state, peer: phone) ? .decide : .letIn
    }
}

public enum NearbyAdmission: Equatable, Sendable {
    case refuse
    case letIn
    /// Let in, once `DeviceSyncApply.admit` has decided the binding.
    case decide
}

/// How long to wait before trying again after failed exchanges in a row. After the last step it stops until the app
/// opens again, the data changes, or the person taps Sync now: never a hot loop.
public enum DeviceSyncBackoff {
    public static let schedule: [TimeInterval] = [30, 120, 600, 600, 600]

    public static func delay(afterFailures failures: Int) -> TimeInterval? {
        guard failures >= 1, failures <= schedule.count else { return nil }
        return schedule[failures - 1]
    }

    /// The Mac's Nearby listener: tried again soon after a failed start, then less often, but never given up on (a
    /// wake or a network change also tries at once).
    public static let listenerSchedule: [TimeInterval] = [5, 30, 120, 600]

    public static func listenerDelay(afterFailures failures: Int) -> TimeInterval {
        listenerSchedule[min(max(failures, 1), listenerSchedule.count) - 1]
    }
}

/// What the other device already has from this one: the last bank data sent, and every edit stamp sent or received.
/// A change on this device is only worth a send when the new bundle holds something outside that. Kept in memory, so
/// a relaunch sends everything once.
public struct DeviceSyncPeerView: Sendable {
    private var bank: BankData?
    private var owned: [String: Date]?
    private var removals: Set<ItemRemoval> = []
    private var stamps: [String: SyncStamp] = [:]

    public init() {}

    public func needsSend(_ bundle: DeviceSyncBundle) -> Bool {
        guard let bank, let owned, bank == bundle.bank, owned == bundle.owned else { return true }
        if !Set(bundle.removals).isSubset(of: removals) { return true }
        return bundle.edits.contains { stamps[$0.key] != $0.stamp }
    }

    public mutating func sent(_ bundle: DeviceSyncBundle) {
        bank = bundle.bank
        owned = bundle.owned
        learn(bundle)
    }

    public mutating func received(_ bundle: DeviceSyncBundle) {
        learn(bundle)
    }

    private mutating func learn(_ bundle: DeviceSyncBundle) {
        removals.formUnion(bundle.removals)
        for e in bundle.edits { stamps[e.key] = e.stamp }
    }
}
