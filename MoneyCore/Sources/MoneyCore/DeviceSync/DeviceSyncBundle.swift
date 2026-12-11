import Foundation

/// The bank data one device owns and sends to the other. Holds no tokens, keys or sync cursors.
public struct BankData: Codable, Sendable, Equatable {
    public var items: [Item]
    public var accounts: [Account]
    public var transactions: [Transaction]
    public var snapshots: [BalanceSnapshot]
    public var holdings: [Holding]
    public var securities: [Security]
    public var investmentTxns: [InvestmentTxn]
    public var recurring: [BackupRecurring]
    public var liabilities: [Liability]

    public init(items: [Item] = [], accounts: [Account] = [], transactions: [Transaction] = [],
                snapshots: [BalanceSnapshot] = [], holdings: [Holding] = [], securities: [Security] = [],
                investmentTxns: [InvestmentTxn] = [], recurring: [BackupRecurring] = [], liabilities: [Liability] = []) {
        self.items = items
        self.accounts = accounts
        self.transactions = transactions
        self.snapshots = snapshots
        self.holdings = holdings
        self.securities = securities
        self.investmentTxns = investmentTxns
        self.recurring = recurring
        self.liabilities = liabilities
    }
}

/// What one device sends the other: its own bank data plus its stamped edits.
public struct DeviceSyncBundle: Codable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var deviceID: String
    public var role: DeviceRole
    public var createdAt: Date
    /// Item ID to when this device claimed it.
    public var owned: [String: Date]
    public var bank: BankData
    public var edits: [EditRecord]
    public var removals: [ItemRemoval]
    /// The sender's sync session (`DeviceSyncState.sessionID`). Nil in a bundle from before sessions were kept.
    public var sessionID: String?

    public init(version: Int = DeviceSyncBundle.currentVersion, deviceID: String, role: DeviceRole, createdAt: Date,
                owned: [String: Date], bank: BankData, edits: [EditRecord], removals: [ItemRemoval],
                sessionID: String? = nil) {
        self.version = version
        self.deviceID = deviceID
        self.role = role
        self.createdAt = createdAt
        self.owned = owned
        self.bank = bank
        self.edits = edits
        self.removals = removals
        self.sessionID = sessionID
    }

    /// The items this device owns. The phone owns every non-imported item; both devices own the imports they made.
    public static func owned(items: [Item], state: DeviceSyncState) -> [String: Date] {
        let existing = Set(items.map(\.id))
        var out = state.ownedImports.filter { existing.contains($0.key) }
        if state.role == .phone {
            for item in items where !item.isImported { out[item.id] = SyncStamp.baselineDate }
        }
        return out
    }

    public static func make(payload: BackupPayload, state: DeviceSyncState, extras: [String: Data], now: Date) -> DeviceSyncBundle {
        let owned = owned(items: payload.items, state: state)
        let ownedIDs = Set(owned.keys)

        let items = payload.items.filter { ownedIDs.contains($0.id) }.map(copyWithoutSyncCursor)
        let accounts = payload.accounts.filter { ownedIDs.contains($0.itemID) }
        let accountIDs = Set(accounts.map(\.id))
        let importedAccountIDs = Set(accounts.filter { account in items.contains { $0.id == account.itemID && $0.isImported } }.map(\.id))

        let transactions = payload.transactions.filter { accountIDs.contains($0.accountID) }
        let holdings = payload.holdings.filter { accountIDs.contains($0.accountID) }
        let investmentTxns = payload.investmentTxns.filter { accountIDs.contains($0.accountID) }
        let liabilities = payload.liabilities.filter { accountIDs.contains($0.accountID) }
        let snapshots = payload.snapshots.filter { s in
            guard accountIDs.contains(s.accountID) else { return false }
            return !EditKeys.isEditSnapshot(s, importedAccountIDs: importedAccountIDs)
        }
        let recurring = payload.recurring.filter { ownedIDs.contains($0.itemID) }

        var securityIDs = Set(holdings.map(\.securityID))
        for t in investmentTxns { if let id = t.securityID { securityIDs.insert(id) } }
        let securities = payload.securities.filter { securityIDs.contains($0.id) }

        var current = EditKeys.extract(payload)
        // The three shared settings go as the extras codec reads them: only with a value of the right type, written as the
        // codec writes it (`encode(decode(e)) == e` for the app's own), whatever the caller hands over. The folders'
        // values are the codec's own encodings from the app's `collect`; they pass as given.
        let settingKeys: Set = [DeviceSyncExtrasCodec.backfillPricesKey, DeviceSyncExtrasCodec.compareSP500Key,
                                DeviceSyncExtrasCodec.monthsBackKey]
        for (key, value) in extras where EditKeys.isAllowedExtra(key) && !settingKeys.contains(key) {
            current[key] = value
        }
        let settings = DeviceSyncExtrasCodec.encode(DeviceSyncExtrasCodec.Values(settings: DeviceSyncExtrasCodec.decode(extras).settings))
        for (key, value) in settings { current[key] = value }
        var edits: [EditRecord] = []
        for (key, stamp) in state.stamps.stamps.sorted(by: { $0.key < $1.key }) where EditKeys.isSyncable(key) {
            if stamp.deleted {
                edits.append(EditRecord(key: key, value: nil, stamp: stamp))
            } else if let value = current[key] {
                edits.append(EditRecord(key: key, value: value, stamp: stamp))
            }
        }

        let bank = BankData(items: items, accounts: accounts, transactions: transactions, snapshots: snapshots,
                            holdings: holdings, securities: securities, investmentTxns: investmentTxns,
                            recurring: recurring, liabilities: liabilities)
        let removals = state.removals.values.sorted { $0.itemID < $1.itemID }
        // Unsettled (not bound, but it synced before: a Mac a new code let go), this device starts over if a device
        // other than its old one binds it, on any transport. Its session isn't sent until then, so a different device
        // merging this bundle (over iCloud, before this one has merged that device's) doesn't count it as this one's
        // session and start over a second time when the real one arrives (`DeviceSyncPolicy.peerStartedOver`).
        let settled = state.peerDeviceID != nil || !DeviceSyncPolicy.hasPeerHistory(state)
        return DeviceSyncBundle(deviceID: state.deviceID, role: state.role, createdAt: now, owned: owned,
                                bank: bank, edits: edits, removals: removals, sessionID: settled ? state.sessionID : nil)
    }

    /// An item without anything private to this device, rebuilt from named fields.
    static func copyWithoutSyncCursor(_ item: Item) -> Item {
        copyBankFields(from: item, onto: Item(id: item.id, institutionName: item.institutionName))
    }

    /// The one list of an item's bank-side fields. Anything else on `base` stays as it is, so nothing outside
    /// this list can travel with an item or be overwritten by one.
    static func copyBankFields(from source: Item, onto base: Item) -> Item {
        var item = base
        item.institutionID = source.institutionID
        item.institutionName = source.institutionName
        item.status = source.status
        item.lastSyncAt = source.lastSyncAt
        item.historyComplete = source.historyComplete
        item.investmentsHistoryComplete = source.investmentsHistoryComplete
        item.lastErrorCode = source.lastErrorCode
        item.liabilitiesFetchedAt = source.liabilitiesFetchedAt
        item.investmentsSyncedThrough = source.investmentsSyncedThrough
        return item
    }
}

extension DeviceSyncState {
    /// Imported items that are neither owned nor received from the other device now belong to this one, as of `now`.
    /// So do the ones it kept through a start-over, claimed again as of now. A copy received from the other device is
    /// never claimed: ownership doesn't move.
    public mutating func claimNewImports(_ items: [Item], now: Date) {
        for item in items where item.isImported && !receivedItemIDs.contains(item.id) {
            if let claimed = ownedImports[item.id], claimed > Self.claimToRenew { continue }
            ownedImports[item.id] = now
        }
    }

    /// The owner holds again an item it removed (a backup restored, the sync test profile's bank seeded again, a
    /// relink with the same ID): its removal is over, and the item syncs as usual. Only this device's own removals of
    /// items it holds and didn't receive.
    mutating func dropRemovalsOfWhatItHolds(_ items: [Item]) {
        for item in items where removals[item.id]?.deviceID == deviceID && !receivedItemIDs.contains(item.id) {
            removals[item.id] = nil
        }
    }

    public mutating func recordRemoval(itemID: String, now: Date) {
        // Only the iPhone removes banks; a Mac removes imports alone.
        if role == .mac && !itemID.hasPrefix(Item.importPrefix) { return }
        // Everything this device holds is its own (its banks on the iPhone, the imports it made) except what it
        // received from the other device. A received copy stays marked as one: should it come back here (a backup
        // restored), it's still the other device's, never claimed.
        removals[itemID] = ItemRemoval(itemID: itemID, removedAt: now, deviceID: deviceID,
                                       byOwner: !receivedItemIDs.contains(itemID))
        ownedImports[itemID] = nil
    }

    /// Sync off: a removal of what this device owns is still recorded, and delivered once sync is on again (only the
    /// owner can say an item is gone). One of the other device's data isn't: each keeps what it has.
    public mutating func recordRemovalWhileOff(itemID: String, now: Date) {
        guard !receivedItemIDs.contains(itemID) else { return }
        recordRemoval(itemID: itemID, now: now)
    }

    /// The store's items were replaced (a backup restored): every item this device owned in `before` that isn't in
    /// `after` gets an owner's removal, on or off, so the other device lets its copy go. (An item it owned and removed
    /// that's back stops being removed by itself: `dropRemovalsOfWhatItHolds`.) What it received isn't recorded:
    /// that's the other device's to say.
    public mutating func recordRemovalsOfOwnedItemsGone(before: [Item], after: [Item], now: Date) {
        claimNewImports(before, now: now)
        let kept = Set(after.map(\.id))
        for id in DeviceSyncBundle.owned(items: before, state: self).keys.sorted() where !kept.contains(id) {
            recordRemoval(itemID: id, now: now)
        }
    }

    /// Delete all data, on or off: `items` is everything this device held. Each item it owns (on the iPhone its banks
    /// and the statements it imported, on a Mac its imports) gets an owner's removal, so the other device lets its
    /// copy go once they sync again; what it received from the other device is just deleted here. Then nothing else
    /// is kept, only this device's ID, its owner removals (old and new), and the iCloud deletes it still owes (the
    /// Off before this owed them, and the person asked for everything gone): no stamps, binding, peer, session,
    /// first sync, claims or copies.
    public func afterDeletingAllData(items: [Item], now: Date) -> DeviceSyncState {
        var marked = self
        marked.recordRemovalsOfOwnedItemsGone(before: items, after: [], now: now)
        var fresh = DeviceSyncState(deviceID: deviceID, role: role)
        fresh.removals = marked.removals.filter { $0.value.deviceID == deviceID && $0.value.isByOwner }
        fresh.iCloudOwed = iCloudOwed
        return fresh
    }
}
