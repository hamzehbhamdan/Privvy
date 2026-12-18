import Foundation

/// What a restore with the recovery key puts on this device: the old main device's data as this device's own, the
/// Plaid items that stay linked, and the ones to relink. It holds no tokens or cursors: `RecoveryRestore` (outside
/// `DeviceSync`) brings those, and this only names the items.
public struct RestorePlan: Sendable {
    /// The old main device's bundle as a payload (`DeviceSyncRestore.payload(fromMainBundle:now:)`).
    public let payload: BackupPayload
    /// The bundle's Plaid items with a sealed login: they keep their status and carry on from the sealed cursor.
    public let keepLinked: Set<String>
    /// The bundle's other Plaid items (linked after the last seal of the logins), sorted. Each is marked
    /// `RELINK_AFTER_IMPORT`, as after restoring a backup.
    public let relink: [String]

    public init(payload: BackupPayload, keepLinked: Set<String>, relink: [String]) {
        self.payload = payload
        self.keepLinked = keepLinked
        self.relink = relink
    }
}

/// Restoring with the recovery key after the main device is lost (design §8 "Using it", §10), the part that needs no
/// tokens. On a device with no group, the recovery key opens the sync key (`SyncRecoverySeal`); with it this reads the
/// old group's roster, turns the old main device's bundle into this device's data, and finds the old groups' records
/// to offer for deletion. Any other member's bundle then merges as a normal first sync (`DeviceSyncApply.mergeAndApply`
/// from `initialState(fromMainBundle:now:)`, which keeps the main's stamps), and this device becomes the main of a new
/// group. Nothing here deletes anything.
public enum DeviceSyncRestore {
    /// The old group's members, from its epoch record (`epochPayload`, a `SyncEpoch` record's payload), read with what
    /// the recovery key opened. It's parsed strictly first (`EpochRecord(decoding:)`: `.malformed`, or
    /// `.unsupportedVersion`). Then, in order:
    /// - It must be the recovered group's record, name its main, and carry both of that main's signatures
    ///   (`recovered.mainKey`), else `.forged`.
    /// - A close has no roster: `.groupClosed`.
    /// - It must be of the seal's epoch, else `.stale`: the main saved one of the two, but not yet the other (final
    ///   review, I4).
    /// - The roster must open with `recovered.syncKey`. One that doesn't, after the signatures checked, is `.forged`
    ///   too: a sync key that isn't this record's. A roster off its layout is `.malformed`.
    /// - The roster must agree with the record, as `SyncGroup.accept` checks: the same main key, the main among the
    ///   members, and a seal for every member and no one else. Else `.forged`.
    public static func roster(epochPayload: Data, recovered: RecoveredGroup) throws -> [SyncMember] {
        let record = try EpochRecord(decoding: epochPayload)
        guard record.groupID == recovered.groupID, record.mainID == recovered.mainID,
              record.isSigned(by: recovered.mainKey)
        else { throw DeviceSyncError.forged }
        guard record.kind == .members else { throw DeviceSyncError.groupClosed }
        guard record.epoch == recovered.epoch else { throw DeviceSyncError.stale }
        let roster = try record.roster(syncKey: recovered.syncKey)
        guard roster.mainKey == recovered.mainKey,
              roster.members.contains(where: { $0.deviceID == recovered.mainID }),
              Set(roster.members.map(\.deviceID)) == Set(record.seals.keys)
        else { throw DeviceSyncError.forged }
        return roster.members
    }

    /// The old group as the recovery key reads it (`recovered`), with the members its epoch record lists
    /// (`roster(epochPayload:recovered:)`): only to open the old group's bundles during a restore. It's never saved,
    /// joined or published: it has no recovery key and no Nearby service name, and the restored device makes a group of
    /// its own.
    public static func group(recovered: RecoveredGroup, members: [SyncMember]) -> SyncGroup {
        SyncGroup(groupID: recovered.groupID, syncKey: recovered.syncKey, epoch: recovered.epoch, members: members,
                  mainID: recovered.mainID, mainKey: recovered.mainKey, recoveryKey: nil, serviceName: "")
    }

    /// The old main's values kept outside the store, as its bundle carries them: the three shared settings and the
    /// `dismissed/`, `placelist/`, `importformat/` and `ask/` folders (`EditKeys.isSyncable`). With no other member to
    /// merge, they'd be lost otherwise: the app writes them (`DeviceSyncExtras.apply`; Ask's are added to what's here)
    /// and passes what it wrote to `initialState(fromMainBundle:now:extras:)`.
    public static func extras(fromMainBundle b: DeviceSyncBundle, now: Date) -> [String: Data] {
        restored(b, now: now).extras.filter { EditKeys.isSyncable($0.key) }
    }

    /// The old main device's bundle as a payload owned by this device, to import as restoring a backup does: its banks
    /// and imported statements become this device's (a fresh state claims them), and its edits are applied as they
    /// were stamped. Nothing here has a stamp of its own, so every edit the bundle carries wins: the person's notes and
    /// categories, rules, budgets, assets and statement balances. Items carry only their bank-side fields
    /// (`DeviceSyncBundle.copyWithoutSyncCursor`). The bundle's shared settings and extras folders aren't in a payload,
    /// as a backup doesn't hold them either: they're `extras(fromMainBundle:now:)`.
    public static func payload(fromMainBundle b: DeviceSyncBundle, now: Date) -> BackupPayload {
        restored(b, now: now).payload
    }

    /// The state this device starts from after the restore, so the main's edits keep the stamps they were made with: a
    /// member's bundle merged next (a normal first sync) wins only where its edit is newer, and an older copy of it
    /// never brings back what the main changed or deleted. It has a new engine ID (a random UUID, as the app makes
    /// one), the bundle's role, and no peer, session or first sync yet.
    ///
    /// Its stamps match what `payload(fromMainBundle:now:)` puts in the store exactly, so this device's first look
    /// (`DeviceSyncApply.observe`) records no edit of its own:
    /// - A value in the payload keeps the main's stamp when the bundle stamped that very value. Any other value (one the
    ///   bank rows carry with no stamp, or the built-in categories an import seeds when there are none) gets a baseline
    ///   stamp, never "now": any edit a member really made wins over it.
    /// - Every deletion the main stamped is kept while the payload has no value for it, so it stays deleted.
    /// - Anything else the main stamped isn't kept: a value that isn't here would be taken for one deleted now. That
    ///   includes the shared settings and extras folders, which a payload doesn't hold.
    ///
    /// `extras` are the values the app wrote outside the store (`extras(fromMainBundle:now:)`, all of them or none):
    /// they keep the main's stamps as payload values do. Leave it empty if they weren't written. `owed` is the
    /// restoring device's list of iCloud deletes still owed, carried over.
    public static func initialState(fromMainBundle b: DeviceSyncBundle, now: Date, extras: [String: Data] = [:],
                                    owed: ICloudOwedDeletes = ICloudOwedDeletes()) -> DeviceSyncState {
        let (payload, adopted, _) = restored(b, now: now)
        var state = DeviceSyncState(deviceID: UUID().uuidString, role: b.role)
        // The iCloud deletes this device still owes (`owed`, from its state before the restore) outlive it.
        state.iCloudOwed = owed
        // What the store holds once it's imported (`StoreActor.importPayload`), and the extras written.
        var imported = payload
        if imported.categories.isEmpty { imported.categories = Category.seed }
        let current = DeviceSyncApply.current(imported, extras)
        var book = StampBook()
        for (key, value) in current {
            let hash = EditKeys.hash(value)
            if let stamp = adopted.stamps[key], !stamp.deleted, stamp.valueHash == hash {
                book.adopt(key, stamp)
            } else {
                book.stamps[key] = SyncStamp(editedAt: SyncStamp.baselineDate, deviceID: state.deviceID, valueHash: hash)
            }
        }
        for (key, stamp) in adopted.stamps where stamp.deleted && current[key] == nil {
            book.adopt(key, stamp)
        }
        state.stamps = book
        return state
    }

    /// The restore's state, carrying on the old main's engine ID and session: the stamps the restore gave the
    /// fresh engine ID (values the bundle didn't stamp) are this engine's.
    public static func continuing(_ s: DeviceSyncState, from b: DeviceSyncBundle) -> DeviceSyncState {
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

    /// The edit step of a merge against a side with no stamps: the bundle's bank data with every edit it carries applied
    /// as stamped, and the stamps that took (deletions too). Whatever the main's role, nothing filters its banks.
    private static func restored(_ b: DeviceSyncBundle, now: Date)
        -> (payload: BackupPayload, stamps: StampBook, extras: [String: Data]) {
        let bank = b.bank
        var payload = BackupPayload(exportedAt: now, items: bank.items.map(DeviceSyncBundle.copyWithoutSyncCursor),
                                    accounts: bank.accounts, transactions: bank.transactions, recurring: bank.recurring,
                                    liabilities: bank.liabilities, securities: bank.securities, holdings: bank.holdings,
                                    investmentTxns: bank.investmentTxns, snapshots: bank.snapshots)
        var state = DeviceSyncState(deviceID: "", role: b.role)
        var extras: [String: Data] = [:]
        var report = MergeReport()
        DeviceSyncMerge.applyEdits(local: SyncSide(payload: payload, state: state, extras: [:]), remote: b,
                                   replacedItems: Set(bank.items.map(\.id)), payload: &payload, extras: &extras,
                                   state: &state, report: &report)
        payload.exportedAt = now
        return (payload, state.stamps, extras)
    }

    /// The restore of the old main device's bundle: its payload, the Plaid items to keep linked (those also in
    /// `linkedItemIDs`, the items with a sealed login), and the rest to relink, sorted. Imported statements are in
    /// neither: they never link.
    public static func plan(mainBundle: DeviceSyncBundle, linkedItemIDs: Set<String>, now: Date) -> RestorePlan {
        let payload = payload(fromMainBundle: mainBundle, now: now)
        let banks = Set(payload.items.filter { !$0.isImported }.map(\.id))
        let keep = banks.intersection(linkedItemIDs)
        return RestorePlan(payload: payload, keepLinked: keep, relink: banks.subtracting(keep).sorted())
    }

    /// The groups, other than `current` (this device's group ID, if it has one), that hold at least one manifest or
    /// chunk among the zone's record `names`: a synced copy this device can't read (an old group after a restore, or
    /// after a fresh setup without the recovery key). Each is offered for deletion. A group with only an epoch or
    /// recovery records holds no data, and isn't counted; nor are v1 records, which have no group. This only reports:
    /// deleting is a later step the person confirms, and goes by group ID (`ICloudRecords2.recordNames(ofGroup:among:)`).
    public static func unreadableGroups(among names: some Sequence<String>, current: Data?) -> Set<String> {
        let currentGroup = current.map(ICloudRecords2.hex)
        return Set(names.compactMap { name -> String? in
            switch ICloudRecords2.parse(name: name) {
            case .manifest(let g, _)?, .chunk(let g, _, _)?: g == currentGroup ? nil : g
            default: nil
            }
        })
    }
}
