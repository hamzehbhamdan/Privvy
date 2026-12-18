import Foundation

/// Which side's value a synced key keeps.
enum EditWinner: Equatable, Sendable { case local, remote, same }

extension DeviceSyncMerge {
    // MARK: Rule 5: edits

    /// For every synced key either side has a stamp for, the winning value goes into the merged payload and the winning
    /// stamp into the stamp book. That includes local winners on rows the bank step just replaced with the owner's,
    /// so this device's newer edits on those rows come back.
    static func applyEdits(local: SyncSide, remote: DeviceSyncBundle, replacedItems: Set<String>,
                           payload: inout BackupPayload, extras: inout [String: Data],
                           state: inout DeviceSyncState, report: inout MergeReport) {
        var localValues = EditKeys.extract(local.payload)
        for (key, value) in local.extras where EditKeys.isAllowedExtra(key) { localValues[key] = value }

        var targets = EditTargets(payload, ownerReadings: ownerReadings(in: remote, replacedItems: replacedItems))
        let incoming = acceptedEdits(remote.edits, targets: targets, dropped: &report.droppedEdits)
        let phoneDeviceID: String? = state.role == .phone ? state.deviceID : (remote.role == .phone ? remote.deviceID : nil)

        // A folder this device can't read just now is left alone: nothing of it is taken or stamped.
        let keys = Set(state.stamps.stamps.keys.filter(EditKeys.isSyncable)).union(incoming.keys)
            .filter { !DeviceSyncApply.isIn(local.unknownFolders, $0) }
        for key in keys.sorted() {
            guard let field = EditField(key: key) else { continue }
            let mine = state.stamps.stamps[key], theirs = incoming[key], localValue = localValues[key]
            // A local stamp without a local value is one adopted while its target was missing: only its hash is known.
            let localHash = localValue.map(EditKeys.hash) ?? (mine?.deleted == false ? mine?.valueHash : nil)
            // Two return stamps: whether each side holds an Ask conversation's tombstone (read only then).
            let twoReturns = mine?.isReturn == true && theirs?.stamp.isReturn == true
            let localTombstone = twoReturns ? DeviceSyncExtrasCodec.askConversationDeleted(key, localValue) : nil
            let remoteTombstone = twoReturns ? DeviceSyncExtrasCodec.askConversationDeleted(key, theirs?.value) : nil

            switch winner(local: mine, localHash: localHash, localTombstone: localTombstone,
                          remote: theirs?.stamp, remoteHash: theirs?.value.map(EditKeys.hash), remoteTombstone: remoteTombstone,
                          phoneDeviceID: phoneDeviceID) {
            case .local:
                guard let mine else { continue }
                if mine.deleted {
                    targets.apply(field, nil, extras: &extras)
                } else if let localValue {
                    targets.apply(field, localValue, extras: &extras)
                }
            case .remote:
                guard let theirs else { continue }
                if let localValue, localValue != theirs.value { report.replacedLocalEdits += 1 }
                targets.apply(field, theirs.value, extras: &extras)
                state.stamps.adopt(key, theirs.stamp)
            case .same:
                // Equal values: the stamps stay, but a value that only now has its target gets applied.
                targets.apply(field, theirs?.value, extras: &extras)
            }
        }
        payload = targets.finished()
    }

    /// Which value a key keeps. Both devices give the same answer for the same pair of stamps and values.
    /// - A return stamp (dated before the baseline, `DeviceSyncApply.returnDate`: a folder coming back to sync on the
    ///   other device) never takes the place of a value held here without a stamp (one this device keeps back, Ask's
    ///   older conversations): each device keeps its own, as with ageing, through a start-over too
    ///   (`DeviceSyncState.returnStamps`), until this device sends a stamp for the key. It still fills a key never seen
    ///   here.
    /// - Two return stamps (the key came back on each device without a real stamp since, the two times away
    ///   overlapping or not): an Ask conversation kept beats its tombstone (`localTombstone`, `remoteTombstone`: for a
    ///   conversation's own key, whether its value is the tombstone; nil for every other key). So a delete made while
    ///   one device's folder was away never takes a conversation the other device kept, or picked up while its own
    ///   was away. Otherwise the dates decide, as below: a later return is dated earlier, so the device back first wins.
    /// - The newer stamp wins. (So a return stamp loses to every real or baseline stamp.)
    /// - A tie with equal values changes nothing.
    /// - A tie of two baseline stamps where one side has nothing (default or deleted): the value present wins.
    /// - Any other tie goes to the phone's stamp.
    static func winner(local: SyncStamp?, localHash: String?, localTombstone: Bool?,
                       remote: SyncStamp?, remoteHash: String?, remoteTombstone: Bool?,
                       phoneDeviceID: String?) -> EditWinner {
        guard let remote else { return .local }
        guard let local else { return remote.isReturn && localHash != nil ? .local : .remote }
        if local.isReturn, remote.isReturn, let here = localTombstone, let there = remoteTombstone, here != there {
            return here ? .remote : .local
        }
        if remote.editedAt != local.editedAt { return remote.editedAt > local.editedAt ? .remote : .local }
        if localHash == remoteHash { return .same }
        if local.isBaseline && remote.isBaseline && (localHash == nil) != (remoteHash == nil) {
            return remoteHash != nil ? .remote : .local
        }
        let localIsPhone = local.deviceID == phoneDeviceID, remoteIsPhone = remote.deviceID == phoneDeviceID
        if localIsPhone != remoteIsPhone { return remoteIsPhone ? .remote : .local }
        // Both or neither from the phone: any fixed order will do, as long as both devices use the same one.
        if local.deviceID != remote.deviceID { return remote.deviceID > local.deviceID ? .remote : .local }
        return (remoteHash ?? "") > (localHash ?? "") ? .remote : .local
    }

    /// The remote's edits that may apply here, one per key: in the synced key space, in their key's exact format,
    /// with a value that reads back exactly. Each stamp's hash is taken from its value, so an adopted stamp always
    /// matches what this device then holds. Every other edit is counted in `dropped`; an older copy of a key that
    /// another edit supersedes isn't.
    private static func acceptedEdits(_ edits: [EditRecord], targets: EditTargets, dropped: inout Int) -> [String: EditRecord] {
        var out: [String: EditRecord] = [:]
        for e in edits {
            guard EditKeys.isSyncable(e.key), (e.value == nil) == e.stamp.deleted, let field = EditField(key: e.key) else {
                dropped += 1
                continue
            }
            if let value = e.value, !targets.accepts(value, for: field) {
                dropped += 1
                continue
            }
            if let kept = out[e.key], kept.stamp.editedAt >= e.stamp.editedAt { continue }
            var record = e
            record.stamp.valueHash = e.value.map(EditKeys.hash) ?? ""
            out[e.key] = record
        }
        return out
    }

    /// The owner's readings for the banks just replaced, by "accountID|dayRaw". When a statement balance goes, the
    /// owner's reading for that day takes its place.
    private static func ownerReadings(in remote: DeviceSyncBundle, replacedItems: Set<String>) -> [String: BalanceSnapshot] {
        let accounts = Set(remote.bank.accounts.filter { replacedItems.contains($0.itemID) }.map(\.id))
        var out: [String: BalanceSnapshot] = [:]
        for s in remote.bank.snapshots where accounts.contains(s.accountID) {
            out[EditTargets.snapshotKey(s.accountID, s.day.raw)] = s
        }
        return out
    }
}

/// The merged payload, indexed so edits can be applied by key.
struct EditTargets {
    private var payload: BackupPayload
    private var transactions: [String: Int] = [:]
    private var accounts: [String: Int] = [:]
    private var snapshots: [String: Int] = [:]
    private var droppedSnapshots = Set<Int>()
    private let importedAccountIDs: Set<String>
    private let ownerReadings: [String: BalanceSnapshot]

    init(_ payload: BackupPayload, ownerReadings: [String: BalanceSnapshot]) {
        self.payload = payload
        self.ownerReadings = ownerReadings
        for (i, t) in payload.transactions.enumerated() where transactions[t.id] == nil { transactions[t.id] = i }
        for (i, a) in payload.accounts.enumerated() where accounts[a.id] == nil { accounts[a.id] = i }
        for (i, s) in payload.snapshots.enumerated() { snapshots[Self.snapshotKey(s.accountID, s.day.raw)] = i }
        let importedItems = Set(payload.items.filter(\.isImported).map(\.id))
        importedAccountIDs = Set(payload.accounts.filter { importedItems.contains($0.itemID) }.map(\.id))
    }

    static func snapshotKey(_ accountID: String, _ dayRaw: Int) -> String { "\(accountID)|\(dayRaw)" }

    /// The payload with every edit applied.
    func finished() -> BackupPayload {
        guard !droppedSnapshots.isEmpty else { return payload }
        var p = payload
        p.snapshots = payload.snapshots.enumerated().filter { !droppedSnapshots.contains($0.offset) }.map(\.element)
        return p
    }

    /// True when a value reads back exactly and fits here. A statement balance on an account this device knows as
    /// imported would be bank data, not an edit.
    func accepts(_ value: Data, for field: EditField) -> Bool {
        guard let decoded = EditKeys.decodeValue(value, for: field) else { return false }
        if case .snapshot(let s) = decoded { return EditKeys.isEditSnapshot(s, importedAccountIDs: importedAccountIDs) }
        return true
    }

    /// Applies one winning value; nil is a deletion. A value whose target (a transaction or account, or for a statement
    /// balance or asset value, its account or asset) isn't here does nothing: its stamp is kept, and the next merge
    /// that brings the target applies it.
    mutating func apply(_ field: EditField, _ data: Data?, extras: inout [String: Data]) {
        let value = data.flatMap { EditKeys.decodeValue($0, for: field) }
        if data != nil && value == nil { return }

        switch field {
        case .txnCategory(let id):
            guard let i = transactions[id] else { return }
            if case .text(let raw)? = value {
                payload.transactions[i].userCategoryID = CategoryID(raw)
                payload.transactions[i].categoryID = CategoryID(raw)
                payload.transactions[i].categorySource = .user
            } else {
                // As the store clears a person's category: the automatic one comes back on the owner's next pass.
                payload.transactions[i].userCategoryID = nil
                if payload.transactions[i].categorySource == .user {
                    payload.transactions[i].categoryID = nil
                    payload.transactions[i].categorySource = .none
                }
            }
        case .txnNote(let id):
            guard let i = transactions[id] else { return }
            if case .text(let note)? = value { payload.transactions[i].note = note } else { payload.transactions[i].note = nil }
        case .accountInNetWorth(let id):
            guard let i = accounts[id] else { return }
            if case .flag(let counted)? = value { payload.accounts[i].includeInNetWorth = counted } else { payload.accounts[i].includeInNetWorth = true }
        case .accountHidden(let id):
            guard let i = accounts[id] else { return }
            if case .flag(let hidden)? = value { payload.accounts[i].isHidden = hidden } else { payload.accounts[i].isHidden = false }
        case .category(let id):
            if case .category(let c)? = value { upsert(c, in: &payload.categories) { $0.id == id } } else { payload.categories.removeAll { $0.id == id } }
        case .rule(let id):
            if case .rule(let r)? = value { upsert(r, in: &payload.rules) { $0.id == id } } else { payload.rules.removeAll { $0.id == id } }
        case .merchant(let name):
            // One mapping per merchant: the person's replaces an automatic one. A deletion removes only the person's.
            if case .merchant(let m)? = value {
                upsert(m, in: &payload.merchantMap) { $0.normalizedMerchant == name }
            } else {
                payload.merchantMap.removeAll { $0.normalizedMerchant == name && $0.source == .user }
            }
        case .budget(let month):
            if case .budget(let b)? = value { upsert(b, in: &payload.budgets) { $0.month == month } } else { payload.budgets.removeAll { $0.month == month } }
        case .asset(let id):
            if case .asset(let a)? = value {
                upsert(a, in: &payload.manualAssets) { $0.id == id }
            } else if let i = payload.manualAssets.firstIndex(where: { $0.id == id }) {
                // As the store deletes an asset: its values go with it.
                dropSnapshots(of: payload.manualAssets[i].snapshotAccountID)
                payload.manualAssets.remove(at: i)
            }
        case .snapshot(let accountID, let dayRaw):
            applySnapshot(accountID, dayRaw, value)
        case .extra(let key):
            if case .raw(let bytes)? = value { extras[key] = bytes } else { extras[key] = nil }
        }
    }

    /// The store keeps one snapshot per account and day, so a statement balance replaces whatever holds its day. A
    /// deletion removes only a statement balance or asset value there, never a bank reading; on a bank just replaced,
    /// the owner's reading for that day comes back.
    private mutating func applySnapshot(_ accountID: String, _ dayRaw: Int, _ value: EditValue?) {
        let key = Self.snapshotKey(accountID, dayRaw)
        if case .snapshot(let s)? = value {
            guard holds(accountID) else { return }
            if let i = snapshots[key] {
                payload.snapshots[i] = s
            } else {
                snapshots[key] = payload.snapshots.count
                payload.snapshots.append(s)
            }
            return
        }
        guard let i = snapshots[key], EditKeys.isEditSnapshot(payload.snapshots[i], importedAccountIDs: importedAccountIDs) else { return }
        if let reading = ownerReadings[key] {
            payload.snapshots[i] = reading
        } else {
            droppedSnapshots.insert(i)
            snapshots[key] = nil
        }
    }

    /// The account a statement balance is on, or the manual asset a value is of (`ManualAsset.snapshotAccountID`).
    /// Assets are applied before their values: "asset/" sorts before "snapshot/".
    private func holds(_ accountID: String) -> Bool {
        accounts[accountID] != nil || payload.manualAssets.contains { $0.snapshotAccountID == accountID }
    }

    private mutating func dropSnapshots(of accountID: String) {
        for (key, i) in snapshots where payload.snapshots[i].accountID == accountID {
            droppedSnapshots.insert(i)
            snapshots[key] = nil
        }
    }

    private func upsert<T>(_ value: T, in list: inout [T], where matches: (T) -> Bool) {
        if let i = list.firstIndex(where: matches) { list[i] = value } else { list.append(value) }
    }
}
