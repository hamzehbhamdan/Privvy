import Foundation

public enum DeviceRole: String, Codable, Sendable { case phone, mac }

public enum DeviceSyncMode: String, Codable, Sendable, CaseIterable {
    case off, iCloud, nearby

    /// The name Settings shows.
    public var title: String {
        switch self {
        case .off: "Off"
        case .iCloud: "iCloud"
        case .nearby: "Nearby"
        }
    }

    /// The code `finances --json` uses ("off", "icloud", "nearby").
    public var cliCode: String {
        switch self {
        case .off: "off"
        case .iCloud: "icloud"
        case .nearby: "nearby"
        }
    }
}

/// When and where one synced field was last edited. `valueHash` is the SHA-256 (hex) of the field's value, so a
/// device can tell its own edit from a value it merely received.
public struct SyncStamp: Hashable, Codable, Sendable {
    public var editedAt: Date
    public var deviceID: String
    public var deleted: Bool
    public var valueHash: String

    public static let baselineDate = Date(timeIntervalSince1970: 0)
    public var isBaseline: Bool { editedAt == SyncStamp.baselineDate }
    /// Dated before the baseline: only ever a return stamp (`DeviceSyncApply.returnDate`), an Ask value stamped as Ask
    /// came back to sync on its device.
    var isReturn: Bool { editedAt < SyncStamp.baselineDate }

    public init(editedAt: Date, deviceID: String, deleted: Bool = false, valueHash: String) {
        self.editedAt = editedAt
        self.deviceID = deviceID
        self.deleted = deleted
        self.valueHash = valueHash
    }
}

/// One synced field: its key, its canonical value (nil exactly when deleted), and its stamp.
public struct EditRecord: Hashable, Codable, Sendable {
    public var key: String
    public var value: Data?
    public var stamp: SyncStamp

    public init(key: String, value: Data?, stamp: SyncStamp) {
        self.key = key
        self.value = value
        self.stamp = stamp
    }
}

public struct ItemRemoval: Hashable, Codable, Sendable {
    public var itemID: String
    public var removedAt: Date
    public var deviceID: String
    /// The device that removed the item owned it (the iPhone its banks, either device the statements it imported).
    /// Only the owner can say an item is gone: its removal survives every start-over, and stands only while the owner
    /// doesn't hold the item (a backup restored there brings it back). Nil in a removal from before this was kept:
    /// see `isByOwner`.
    public var byOwner: Bool?

    public init(itemID: String, removedAt: Date, deviceID: String, byOwner: Bool? = nil) {
        self.itemID = itemID
        self.removedAt = removedAt
        self.deviceID = deviceID
        self.byOwner = byOwner
    }

    /// `byOwner`, or for an older removal: a bank's is its owner's (only the iPhone removes banks), an import's isn't
    /// known and counts as not, as before.
    public var isByOwner: Bool { byOwner ?? !Item.isImported(itemID) }

    /// Of two removals of the same item, the one kept: the owner's over the other device's, whichever is later;
    /// otherwise the later.
    public func supersedes(_ other: ItemRemoval) -> Bool {
        isByOwner == other.isByOwner ? removedAt > other.removedAt : isByOwner
    }
}

public enum DeviceSyncError: Error, Equatable, Sendable {
    case malformed
    case unsupportedVersion(Int)
    case connectionFailed
    case timedOut
    /// This device's sync files are there but can't be read yet: an iPhone not unlocked since it started. Nothing was
    /// started; trying again later (after an unlock) works.
    case filesUnavailable
    /// Nearby: the paired Mac was there (its service was seen, or it answered the handshake) but no session finished:
    /// the handshake failed or stalled, as with a pairing code the Mac has since replaced. `.connectionFailed` and
    /// `.timedOut` mean it wasn't found at all.
    /// After the others, so the codes the log carries for them stay as they were.
    case noAnswer

    // Sync encryption (format 2). Appended in this order, after `noAnswer`, so every earlier log code stays as it was.
    /// Didn't authenticate: a bad MAC, tag or signature, or a sender that isn't who it says. Dropped, never retried as
    /// if it might work.
    case forged
    /// Older than what this device already has from that sender: skipped.
    case stale
    /// The join code was already spent by another connection.
    case codeUsed
    /// The join code ran out (judged only by the device that showed it).
    case codeExpired
    /// This device isn't in the group's current epoch: it has to be added again.
    case notInGroup
    /// The group was closed: sync was turned off on the other device.
    case groupClosed
    /// Sync on this device has to be set up again: turned off and on (`SyncGroupStatus.setUpAgain`).
    case setUpAgain
    /// The main device didn't add this one (Cancel).
    case cancelled
    /// Not an iPhone and a Mac: two iPhones or two Macs can't pair.
    case wrongPair
}

/// Everything this device remembers between syncs. Holds no secrets.
public struct DeviceSyncState: Codable, Sendable {
    public var deviceID: String
    public var role: DeviceRole
    public var stamps: StampBook
    public var ownedImports: [String: Date]
    public var receivedItemIDs: Set<String>
    public var removals: [String: ItemRemoval]
    public var lastSyncAt: Date?
    public var firstSyncAt: Date?
    /// The device this one is bound to: only its bundles are merged.
    public var peerDeviceID: String?
    /// The device this one was bound to before a new pairing code let it go (`letPeerGo`), so that device scanning the
    /// new code carries on where they were and any other starts a fresh first sync. Nil once a device is bound.
    public var lastPeerDeviceID: String?
    /// This device's sync session: a random ID, not secret and not derived from any device ID or key, that every fresh
    /// start of its records gets (the very first sync, turning sync off, unpairing, an undo, binding another device).
    /// Every bundle carries it, so the other device can tell that this one started over. Nil in a state saved before
    /// sessions were kept, until its next merge gives it one.
    public var sessionID: String?
    /// The other device's session as of the last merge with it. A bundle from that device with another session means
    /// it started over, so this one starts over with it.
    public var peerSessionID: String?
    /// The device the copies in `receivedItemIDs` came from. They stay its through every start-over with it; only
    /// binding another device makes them this one's own (`releaseCopies`). Nil when nothing was received, or in a
    /// state saved before this was kept, until its next merge.
    public var receivedFrom: String?
    /// When the newest bundle merged from the other device in its current session was made (by its clock, which
    /// `DeviceSyncApply.prepare` keeps rising within a session). One from that session made before it arrives late
    /// (a slow merge, a late delivery): it's stale and never merged (`DeviceSyncPolicy.isStale`). Nil until a merge, and
    /// after every start-over.
    public var peerBundleAt: Date?
    /// The undo copy the last merge that saved one wrote (`UndoCopy.id`). A copy that holds the one it replaced belongs
    /// to a saved merge only if this names it (`DeviceSyncApply.settleUndo`).
    public var undoCopyID: String?
    /// Stored as text, so a value from a newer version (or none) reads as no notice instead of failing the whole file.
    private var groupNoticeRaw: String?
    /// The group (32 lowercase hex characters) whose epoch record this device put in iCloud, or saw there (design §6).
    /// If a later fetch finds that record gone, the group was deleted with it: sync stops, and the main never puts it
    /// back. Kept when leaving iCloud, so coming back checks it; it goes with the group. Optional, so older state files
    /// still load.
    public var epochSeenIn: String?
    /// Stored optional and read leniently (`ICloudOwedDeletes.init(from:)`), so older state files still load.
    private var iCloudOwedStored: ICloudOwedDeletes?
    /// The main's group and epoch ("hex-epoch") whose recovery seals iCloud confirmed (final review, I4): until it names
    /// the current one, the recovery row says the key isn't saved to iCloud yet. Cleared before every reseal. Kept
    /// through a start-over, as the group is. Optional, so older state files still load.
    public var recoverySealsSaved: String?
    /// The extras folders that were unknown at the last look (`DeviceSyncApply.observe`), so one that reads again can be
    /// told from one read all along (`EditKeys.yieldOnReturn`). Nil when none, and in a state saved before it was
    /// kept. Its `yieldOnReturn` folders are kept through a start-over (`startingOver`).
    public var unknownAtLastLook: Set<String>?
    /// The stamps dated as returns (`SyncStamp.isReturn`) in the `yieldOnReturn` folders when sync started over, kept
    /// for the next look, which dates a value still as it was as a return again (`DeviceSyncApply.observe`). Nil when
    /// none, once that look is made, and in a state saved before they were kept.
    public var returnStamps: [String: SyncStamp]?

    /// The iCloud deletes this device still owes (recovery seals, its own bundles), until the server confirms each.
    /// Kept through a start-over (Off is when most are owed) and a mode switch.
    public var iCloudOwed: ICloudOwedDeletes {
        get { iCloudOwedStored ?? ICloudOwedDeletes() }
        set { iCloudOwedStored = newValue == ICloudOwedDeletes() ? nil : newValue }
    }

    /// What the group said last that the person hasn't acted on: this device was removed, or sync was closed on the
    /// other. Nil until then. Read leniently (`groupNoticeRaw`), so older state files still load.
    public var groupNotice: GroupNotice? {
        get { groupNoticeRaw.flatMap(GroupNotice.init(rawValue:)) }
        set { groupNoticeRaw = newValue?.rawValue }
    }

    public init(deviceID: String, role: DeviceRole) {
        self.deviceID = deviceID
        self.role = role
        self.stamps = StampBook()
        self.ownedImports = [:]
        self.receivedItemIDs = []
        self.removals = [:]
        self.lastSyncAt = nil
        self.firstSyncAt = nil
        self.peerDeviceID = nil
        self.lastPeerDeviceID = nil
        self.sessionID = UUID().uuidString
        self.peerSessionID = nil
        self.receivedFrom = nil
        self.peerBundleAt = nil
        self.undoCopyID = nil
        self.groupNoticeRaw = nil
        self.epochSeenIn = nil
        self.iCloudOwedStored = nil
        self.recoverySealsSaved = nil
    }

    /// Fresh records, as when sync is turned off, unpaired or undone: a new session and no stamps, binding or first
    /// sync. Who owns what doesn't change: ownership is the item's, not the session's. So this device's own imports
    /// stay its own (claimed again, as of its next look at the store, as a first claim would be), what it received
    /// stays the other device's copies, never claimed here, and its own removals of what it owned stay, so they're
    /// still delivered: only the owner can say an item is gone, and the other device could never correct a stale
    /// copy. Its removals of the other device's data and the other device's removals go.
    public func startingOver() -> DeviceSyncState {
        var fresh = DeviceSyncState(deviceID: deviceID, role: role)
        fresh.removals = removals.filter { $0.value.deviceID == deviceID && $0.value.isByOwner }
        fresh.ownedImports = ownedImports.mapValues { _ in Self.claimToRenew }
        fresh.receivedItemIDs = receivedItemIDs
        // A state from before `receivedFrom` was kept: the copies came from the device it synced with.
        fresh.receivedFrom = receivedItemIDs.isEmpty ? nil : (receivedFrom ?? peerDeviceID ?? lastPeerDeviceID)
        // Deletes still owed in iCloud outlive the session: Off is when most of them are owed.
        fresh.iCloudOwed = iCloudOwed
        // So does what iCloud confirmed of the group's recovery seals: the group outlives a start-over.
        fresh.recoverySealsSaved = recoverySealsSaved
        // A folder away for its switch (Ask's) is still away: the first look that reads it, a first sync now, is still
        // its return, so what was deleted there meanwhile yields (`EditKeys.yieldOnReturn`).
        let away = (unknownAtLastLook ?? []).intersection(EditKeys.yieldOnReturn)
        fresh.unknownAtLastLook = away.isEmpty ? nil : away
        // So is what such a folder held when it came back: a value dated as a return still yields after the start-over,
        // until a real stamp takes its place (an edit or delete on either device, or a real stamp taken from the other
        // one). Otherwise the next look would stamp it as a baseline, and a delete made here while the folder was away
        // would then take the place of the copy the other device keeps back (an Ask conversation older than 90 days).
        var returned = returnStamps ?? [:]
        for (key, s) in stamps.stamps where s.isReturn && !s.deleted && DeviceSyncApply.isIn(EditKeys.yieldOnReturn, key) {
            returned[key] = s
        }
        fresh.returnStamps = returned.isEmpty ? nil : returned
        return fresh
    }

    /// The date a claim kept through a start-over waits with until `claimNewImports` dates it.
    static let claimToRenew = SyncStamp.baselineDate

    /// Fresh records because this device binds another one than it synced with: as `startingOver`, and what it
    /// received from the old one is its own from now on ("each device keeps what it has").
    func startingOverForAnotherDevice() -> DeviceSyncState {
        var fresh = startingOver()
        fresh.releaseCopies()
        return fresh
    }

    /// Binding `peer`: copies received from another device are this one's own from now on; copies from `peer` stay
    /// that device's. Copies from a device not known (`copiesFrom`) are released on any bind. True if any were let go.
    /// (The iPhone calls this as it pairs with a Mac's code, before its first bundle to that Mac.)
    @discardableResult
    public mutating func releaseCopies(notFrom peer: String) -> Bool {
        guard let from = copiesFrom, from != peer else { return false }
        releaseCopies()
        return true
    }

    /// The device the copies in `receivedItemIDs` came from: `receivedFrom`, or in a state saved before that was kept,
    /// the device this one synced with (bound, or let go by a new code). When neither is named, `unknownDevice`: no
    /// device is that one, so binding any releases them. Nil when nothing was received.
    var copiesFrom: String? {
        guard !receivedItemIDs.isEmpty else { return nil }
        return receivedFrom ?? peerDeviceID ?? lastPeerDeviceID ?? Self.unknownDevice
    }

    /// Never a device ID.
    static let unknownDevice = ""

    private mutating func releaseCopies() {
        receivedItemIDs = []
        receivedFrom = nil
    }

    /// Fresh records because the other device started over: as `startingOver`, except that this device's session
    /// stays, so the other one doesn't take this for a start-over of its own and start over again.
    func startingOverWithPeer() -> DeviceSyncState {
        var fresh = startingOver()
        fresh.sessionID = sessionID
        // The session goes on, so its bundles must keep growing (`DeviceSyncPolicy.isStale`): the next is dated after
        // the last one sent, which may be ahead of this device's clock (Task 10a, fix round 1).
        fresh.stamps.maxSeen = stamps.maxSeen
        return fresh
    }

    /// A new pairing code (the Mac): any device with it may bind, so the binding is let go, but the device it was is
    /// remembered and nothing else changes (stamps, removals waiting to be delivered, the first sync's time).
    public mutating func letPeerGo() {
        if let peerDeviceID { lastPeerDeviceID = peerDeviceID }
        peerDeviceID = nil
    }

    public static func load(from url: URL) -> DeviceSyncState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder().decode(DeviceSyncState.self, from: data)
    }

    public func save(to url: URL) throws {
        let data = try Self.encoder().encode(self)
        // The store's protection class, so a cycle that runs in the background (a push, a refresh) can read it.
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try target.setResourceValues(values)
    }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys]
        return e
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }
}
