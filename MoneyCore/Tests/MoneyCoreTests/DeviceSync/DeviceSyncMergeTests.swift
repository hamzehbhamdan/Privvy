import Foundation
import Testing
@testable import MoneyCore

@Suite struct DeviceSyncMergeTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    var t1: Date { t0.addingTimeInterval(1_000) }
    var t2: Date { t0.addingTimeInterval(2_000) }
    var t3: Date { t0.addingTimeInterval(3_000) }

    // MARK: Fixtures

    func txn(_ id: String, _ account: String, cents: Int = 100, category: CategoryID? = nil,
             source: CategorySource = .none) -> Transaction {
        Transaction(id: id, accountID: account, day: DayKey(2026, 12, 1), amountCents: Cents(cents), name: "Coffee Shop",
                    categoryID: category, categorySource: source)
    }

    /// One bank: an item, an account, three transactions, a live snapshot, a holding and a statement snapshot.
    func bank(_ itemID: String, account: String, txns: [String]) -> BackupPayload {
        let imported = itemID.hasPrefix(Item.importPrefix)
        return BackupPayload(
            exportedAt: t0,
            items: [Item(id: itemID, institutionName: "Test Bank")],
            accounts: [Account(id: account, itemID: itemID, name: "Checking", kind: .depository)],
            transactions: txns.map { txn($0, account) },
            securities: [Security(id: "sec-\(account)", ticker: "TEST", name: "Test Fund")],
            holdings: [Holding(accountID: account, securityID: "sec-\(account)", quantity: 1, price: 10, valueCents: 1000)],
            snapshots: [BalanceSnapshot(accountID: account, day: DayKey(2026, 12, 1), balanceCents: 5000, source: imported ? .statement : .live)])
    }

    func merged(_ a: BackupPayload, _ b: BackupPayload) -> BackupPayload {
        var out = a
        out.items += b.items; out.accounts += b.accounts; out.transactions += b.transactions
        out.securities += b.securities; out.holdings += b.holdings; out.snapshots += b.snapshots
        return out
    }

    func side(_ payload: BackupPayload, role: DeviceRole, owns: [String: Date] = [:], received: Set<String> = []) -> SyncSide {
        var state = DeviceSyncState(deviceID: role == .phone ? "phone-1" : "mac-1", role: role)
        state.ownedImports = owns
        state.receivedItemIDs = received
        return SyncSide(payload: payload, state: state, extras: [:])
    }

    func bundle(of s: SyncSide, now: Date? = nil) -> DeviceSyncBundle {
        DeviceSyncBundle.make(payload: s.payload, state: s.state, extras: s.extras, now: now ?? t0)
    }

    func emptyBundle(role: DeviceRole = .phone, owned: [String: Date] = [:], bank: BankData = BankData(),
                     removals: [ItemRemoval] = []) -> DeviceSyncBundle {
        DeviceSyncBundle(deviceID: role == .phone ? "phone-1" : "mac-1", role: role, createdAt: t0, owned: owned,
                         bank: bank, edits: [], removals: removals)
    }

    func sameData(_ a: BackupPayload, _ b: BackupPayload) -> Bool {
        DeviceSyncMerge.fingerprint(a) == DeviceSyncMerge.fingerprint(b)
    }

    func uuid(_ suffix: String) -> UUID { UUID(uuidString: "00000000-0000-4000-8000-0000000000\(suffix)")! }

    func txn(_ s: SyncSide, _ id: String) -> Transaction? { s.payload.transactions.first { $0.id == id } }

    func edit(_ s: inout SyncSide, txn id: String, _ change: (inout Transaction) -> Void) {
        if let i = s.payload.transactions.firstIndex(where: { $0.id == id }) { change(&s.payload.transactions[i]) }
    }

    // MARK: The sync cycle, as the app runs it

    /// The synced fields a device holds: its store's fields plus the extras that may travel.
    func current(_ s: SyncSide) -> [String: Data] {
        var out = EditKeys.extract(s.payload)
        for (key, value) in s.extras where EditKeys.isSyncable(key) { out[key] = value }
        return out
    }

    /// Records this device's edits; everything counts as baseline before its first sync.
    func observe(_ s: inout SyncSide, now: Date) {
        let baseline = s.state.firstSyncAt == nil && s.state.stamps.stamps.isEmpty
        s.state.stamps.observe(current(s), parents: EditKeys.parents(s.payload), deviceID: s.state.deviceID,
                               now: now, baseline: baseline)
    }

    /// Observes, builds the bundle and passes it through the codec, as the app does before sending.
    func send(_ s: inout SyncSide, now: Date) throws -> DeviceSyncBundle {
        observe(&s, now: now)
        let b = DeviceSyncBundle.make(payload: s.payload, state: s.state, extras: s.extras, now: now)
        return try DeviceSyncCodec.decode(try DeviceSyncCodec.encode(b))
    }

    @discardableResult
    func receive(_ s: inout SyncSide, _ b: DeviceSyncBundle, now: Date) -> MergeOutcome {
        let out = DeviceSyncMerge.merge(local: s, remote: b, now: now)
        s = SyncSide(payload: out.payload, state: out.state, extras: out.extras)
        return out
    }

    /// Both devices send, then both merge what they got (one Nearby exchange).
    func exchange(_ phone: inout SyncSide, _ mac: inout SyncSide, now: Date) throws {
        let toMac = try send(&phone, now: now), toPhone = try send(&mac, now: now)
        receive(&mac, toMac, now: now)
        receive(&phone, toPhone, now: now)
    }

    /// Every reference to a category the device doesn't hold, built-in ones aside.
    func danglingCategoryReferences(_ s: SyncSide) -> [String] {
        let p = s.payload
        let known = Set(p.categories.map(\.id) + Category.seed.map(\.id))
        var refs: [(holder: String, category: CategoryID)] = []
        for t in p.transactions {
            for c in [t.categoryID, t.userCategoryID].compactMap({ $0 }) { refs.append(("txn \(t.id)", c)) }
        }
        refs += p.rules.map { ("rule \($0.id)", $0.categoryID) }
        refs += p.merchantMap.map { ("merchant \($0.normalizedMerchant)", $0.categoryID) }
        for b in p.budgets { refs += b.lines.keys.map { ("budget \(b.month)", $0) } }
        return refs.filter { !known.contains($0.category) }.map { "\($0.holder): \($0.category.rawValue)" }.sorted()
    }

    /// The keys whose stamps would change if the device observed its data now. Empty once a merge has settled.
    func unsettledKeys(_ s: SyncSide, now: Date) -> [String] {
        var book = s.state.stamps
        book.observe(current(s), parents: EditKeys.parents(s.payload), deviceID: s.state.deviceID, now: now, baseline: false)
        return book.stamps.filter { s.state.stamps.stamps[$0.key] != $0.value }.keys.sorted()
    }

    // MARK: Tests

    @Test func missingOrEmptyBundleRemovesNothing() {
        let local = side(bank("plaid-x", account: "ax", txns: ["t1", "t2", "t3"]), role: .mac, received: ["plaid-x"])

        let none = DeviceSyncMerge.merge(local: local, remote: emptyBundle(), now: t1)
        #expect(sameData(none.payload, local.payload))
        #expect(!none.changed)
        #expect(none.report.removedBanks.isEmpty)

        let empty = emptyBundle(owned: ["plaid-x": SyncStamp.baselineDate],
                                bank: BankData(items: [Item(id: "plaid-x", institutionName: "Test Bank")]))
        let out = DeviceSyncMerge.merge(local: local, remote: empty, now: t1)
        #expect(out.payload.transactions.count == 3)
        #expect(out.payload.accounts.count == 1)
        #expect(out.report.skippedEmptyBanks == ["plaid-x"])
        #expect(!out.changed)
    }

    @Test func bankRemovedOnlyByRemovalStamp() {
        var local = side(bank("plaid-x", account: "ax", txns: ["t1", "t2"]), role: .mac, received: ["plaid-x"])
        let other = bank("plaid-y", account: "ay", txns: ["u1"])
        local.payload = merged(local.payload, other)
        local.state.stamps.stamps["txn/t1/category"] = SyncStamp(editedAt: t0, deviceID: "mac-1", valueHash: "h")
        local.state.stamps.stamps["account/ax/hidden"] = SyncStamp(editedAt: t0, deviceID: "mac-1", valueHash: "h")
        local.state.stamps.stamps["txn/u1/category"] = SyncStamp(editedAt: t0, deviceID: "mac-1", valueHash: "h")

        // Not listing the bank removes nothing.
        let silent = DeviceSyncMerge.merge(local: local, remote: emptyBundle(owned: ["plaid-y": SyncStamp.baselineDate],
                                                                          bank: BankData(items: other.items, accounts: other.accounts,
                                                                                         transactions: other.transactions)), now: t1)
        #expect(silent.payload.items.map(\.id).contains("plaid-x"))
        #expect(silent.payload.transactions.count == 3)

        // A removal stamp removes the bank and everything keyed by it.
        let removal = ItemRemoval(itemID: "plaid-x", removedAt: t1, deviceID: "phone-1")
        let out = DeviceSyncMerge.merge(local: local, remote: emptyBundle(removals: [removal]), now: t2)
        #expect(out.payload.items.map(\.id) == ["plaid-y"])
        #expect(out.payload.accounts.map(\.id) == ["ay"])
        #expect(out.payload.transactions.map(\.id) == ["u1"])
        #expect(out.payload.snapshots.map(\.accountID) == ["ay"])
        #expect(out.payload.holdings.map(\.accountID) == ["ay"])
        #expect(out.report.removedBanks == ["plaid-x"])
        #expect(out.state.removals["plaid-x"]?.removedAt == t1)
        #expect(out.state.stamps.stamps.keys.sorted() == ["txn/u1/category"])
        // Still marked as the iPhone's: a copy that comes back here (a backup restored) isn't the Mac's.
        #expect(out.state.receivedItemIDs == ["plaid-x"])
        #expect(out.changed)
    }

    @Test func remoteBankReplacesLocalRows() {
        var localPayload = bank("plaid-x", account: "ax", txns: ["t1", "t2", "t3"])
        localPayload.transactions[0].categoryID = "dining"
        localPayload.transactions[0].categorySource = .plaid
        let local = side(localPayload, role: .mac, received: ["plaid-x"])

        var remotePayload = bank("plaid-x", account: "ax", txns: ["t1", "t4"])
        remotePayload.transactions[0].categoryID = "groceries"
        remotePayload.transactions[0].categorySource = .user
        remotePayload.transactions[1].categoryID = "travel"
        remotePayload.transactions[1].categorySource = .plaid
        let phone = side(remotePayload, role: .phone)

        let out = DeviceSyncMerge.merge(local: local, remote: bundle(of: phone), now: t1)
        #expect(Set(out.payload.transactions.map(\.id)) == ["t1", "t4"])
        let t1Row = out.payload.transactions.first { $0.id == "t1" }
        #expect(t1Row?.categoryID == "groceries")
        #expect(t1Row?.categorySource == .user)
        let t4Row = out.payload.transactions.first { $0.id == "t4" }
        #expect(t4Row?.categoryID == "travel")
        #expect(t4Row?.categorySource == .plaid)
        #expect(out.payload.accounts.count == 1)
        #expect(out.payload.holdings.count == 1)
        #expect(out.state.receivedItemIDs.contains("plaid-x"))
        #expect(out.report.addedBanks.isEmpty)
        #expect(out.changed)

        // Merging the same bundle again changes nothing.
        let again = DeviceSyncMerge.merge(local: SyncSide(payload: out.payload, state: out.state, extras: out.extras),
                                          remote: bundle(of: phone), now: t2)
        #expect(!again.changed)
        #expect(sameData(again.payload, out.payload))
    }

    @Test func newRemoteBankIsAdded() {
        let local = side(BackupPayload(exportedAt: t0), role: .mac)
        let phone = side(bank("plaid-x", account: "ax", txns: ["t1"]), role: .phone)
        let out = DeviceSyncMerge.merge(local: local, remote: bundle(of: phone), now: t1)
        #expect(out.report.addedBanks == ["plaid-x"])
        #expect(out.payload.transactions.map(\.id) == ["t1"])
        #expect(out.state.receivedItemIDs == ["plaid-x"])
        #expect(out.payload.securities.map(\.id) == ["sec-ax"])
    }

    @Test func mergeNeverMovesBankOwnership() {
        let plaid = bank("plaid-x", account: "ax", txns: ["t1", "t2"])
        let abc = bank("import:abc", account: "abc-a", txns: ["m1"])
        var phone = side(plaid, role: .phone)
        var mac = side(abc, role: .mac, owns: ["import:abc": t0])
        mac.payload.items[0].institutionName = "Test Import"

        for round in 0..<5 {
            let now = t0.addingTimeInterval(Double(round) * 100)
            let toMac = bundle(of: phone, now: now)
            #expect(toMac.owned["plaid-x"] != nil)
            let m = DeviceSyncMerge.merge(local: mac, remote: toMac, now: now)
            mac = SyncSide(payload: m.payload, state: m.state, extras: m.extras)

            let toPhone = bundle(of: mac, now: now)
            #expect(toPhone.owned["plaid-x"] == nil)
            #expect(toPhone.owned["import:abc"] != nil)
            let p = DeviceSyncMerge.merge(local: phone, remote: toPhone, now: now)
            phone = SyncSide(payload: p.payload, state: p.state, extras: p.extras)
        }
        let owned = DeviceSyncBundle.owned(items: phone.payload.items, state: phone.state)
        #expect(owned.keys.contains("plaid-x"))
        #expect(!owned.keys.contains("import:abc"))
        #expect(phone.state.receivedItemIDs == ["import:abc"])
        #expect(mac.state.receivedItemIDs == ["plaid-x"])
        #expect(mac.state.ownedImports.keys.contains("import:abc"))
        #expect(Set(phone.payload.items.map(\.id)) == ["plaid-x", "import:abc"])
        #expect(Set(mac.payload.items.map(\.id)) == ["plaid-x", "import:abc"])
    }

    @Test func macCannotRemoveAPhoneBank() {
        let phone = side(bank("plaid-x", account: "ax", txns: ["t1"]), role: .phone)
        let removal = ItemRemoval(itemID: "plaid-x", removedAt: t1, deviceID: "mac-1")
        let out = DeviceSyncMerge.merge(local: phone, remote: emptyBundle(role: .mac, removals: [removal]), now: t2)
        #expect(out.payload.items.map(\.id) == ["plaid-x"])
        #expect(out.payload.transactions.count == 1)
        #expect(out.state.removals.isEmpty)
        #expect(out.report.removedBanks.isEmpty)

        // The Mac's own state can't carry one either, and can't record one.
        var mac = side(bank("plaid-x", account: "ax", txns: ["t1"]), role: .mac, received: ["plaid-x"])
        mac.state.recordRemoval(itemID: "plaid-x", now: t1)
        #expect(mac.state.removals.isEmpty)
        #expect(mac.state.receivedItemIDs == ["plaid-x"])
        mac.state.removals["plaid-x"] = removal
        let kept = DeviceSyncMerge.merge(local: mac, remote: emptyBundle(), now: t2)
        #expect(kept.payload.items.map(\.id) == ["plaid-x"])
        #expect(kept.state.removals.isEmpty)

        // A removal the Mac made earlier, held by the phone's state, is ignored too.
        var phoneWithOld = side(bank("plaid-x", account: "ax", txns: ["t1"]), role: .phone)
        phoneWithOld.state.removals["plaid-x"] = removal
        let old = DeviceSyncMerge.merge(local: phoneWithOld, remote: emptyBundle(role: .mac), now: t2)
        #expect(old.payload.items.map(\.id) == ["plaid-x"])
        #expect(old.state.removals.isEmpty)
    }

    @Test func reimportAfterRemovalSurvives() {
        let abc = bank("import:abc", account: "abc-a", txns: ["m1", "m2"])
        var mac = side(abc, role: .mac, owns: ["import:abc": t0])
        var phone = side(abc, role: .phone, received: ["import:abc"])

        // The Mac removes the statement import.
        mac.payload = BackupPayload(exportedAt: t1)
        mac.state.recordRemoval(itemID: "import:abc", now: t1)
        let p1 = DeviceSyncMerge.merge(local: phone, remote: bundle(of: mac, now: t1), now: t1)
        #expect(p1.payload.items.isEmpty)
        #expect(p1.report.removedBanks == ["import:abc"])
        phone = SyncSide(payload: p1.payload, state: p1.state, extras: p1.extras)

        // Later the Mac imports it again.
        mac.payload = abc
        mac.state.claimNewImports(mac.payload.items, now: t2)
        #expect(mac.state.ownedImports["import:abc"] == t2)

        let toPhone = DeviceSyncMerge.merge(local: phone, remote: bundle(of: mac, now: t3), now: t3)
        #expect(toPhone.payload.items.map(\.id) == ["import:abc"])
        #expect(toPhone.payload.transactions.count == 2)
        #expect(toPhone.state.removals.isEmpty)
        phone = SyncSide(payload: toPhone.payload, state: toPhone.state, extras: toPhone.extras)

        let toMac = DeviceSyncMerge.merge(local: mac, remote: bundle(of: phone, now: t3), now: t3)
        #expect(toMac.payload.items.map(\.id) == ["import:abc"])
        #expect(toMac.payload.transactions.count == 2)
        #expect(toMac.state.removals.isEmpty)
    }

    /// Only the owner can say an item is gone, so only the owner can take its removal back (a statement imported
    /// again). The other device claiming its copy later (as it does once sync starts over there) doesn't void it. A
    /// removal by the device that didn't own the item is voided by either device's later claim, as before.
    @Test func ownersRemovalIsVoidedOnlyByTheOwnersOwnClaim() {
        let abc = bank("import:abc", account: "abc-a", txns: ["m1", "m2"])

        // The Mac removed its statement; the iPhone, starting over, claimed its copy afterwards.
        var mac = side(BackupPayload(exportedAt: t0), role: .mac, owns: ["import:abc": t0])
        mac.state.recordRemoval(itemID: "import:abc", now: t1)
        #expect(mac.state.removals["import:abc"]?.byOwner == true)
        let phone = side(abc, role: .phone, owns: ["import:abc": t2])
        let onPhone = DeviceSyncMerge.merge(local: phone, remote: bundle(of: mac, now: t2), now: t3)
        #expect(onPhone.payload.items.isEmpty)
        #expect(onPhone.state.removals["import:abc"] != nil)
        #expect(onPhone.state.ownedImports["import:abc"] == nil)
        let onMac = DeviceSyncMerge.merge(local: mac, remote: bundle(of: phone, now: t2), now: t3)
        #expect(onMac.payload.items.isEmpty)
        #expect(onMac.report.addedBanks.isEmpty)
        #expect(onMac.state.removals["import:abc"] != nil)

        // The iPhone removed its copy of the Mac's statement; the Mac claiming it later voids that, on either side.
        var holder = side(BackupPayload(exportedAt: t0), role: .phone, received: ["import:abc"])
        holder.state.recordRemoval(itemID: "import:abc", now: t1)
        #expect(holder.state.removals["import:abc"]?.byOwner == false)
        let owner = side(abc, role: .mac, owns: ["import:abc": t2])
        let kept = DeviceSyncMerge.merge(local: owner, remote: bundle(of: holder, now: t2), now: t3)
        #expect(kept.payload.items.map(\.id) == ["import:abc"])
        #expect(kept.state.removals.isEmpty)
        let back = DeviceSyncMerge.merge(local: holder, remote: bundle(of: owner, now: t2), now: t3)
        #expect(back.payload.items.map(\.id) == ["import:abc"])
        #expect(back.state.removals.isEmpty)

        // A removal from before the mark was kept: of an import, the other device's later claim voids it, as before.
        let older = ItemRemoval(itemID: "import:abc", removedAt: t1, deviceID: "mac-1")
        let olderOut = DeviceSyncMerge.merge(local: phone, remote: emptyBundle(role: .mac, removals: [older]), now: t3)
        #expect(olderOut.payload.items.map(\.id) == ["import:abc"])
    }

    @Test func sameImportOnBothDevicesPhoneWins() {
        let macRows = bank("import:abc", account: "abc-a", txns: ["m1", "m2", "m3"])
        let phoneRows = bank("import:abc", account: "abc-a", txns: ["m1", "p9"])
        let mac = side(macRows, role: .mac, owns: ["import:abc": t0])
        let phone = side(phoneRows, role: .phone, owns: ["import:abc": t1])

        let onMac = DeviceSyncMerge.merge(local: mac, remote: bundle(of: phone, now: t2), now: t2)
        #expect(Set(onMac.payload.transactions.map(\.id)) == ["m1", "p9"])
        #expect(onMac.report.replacedLocalRows > 0)
        #expect(onMac.state.ownedImports["import:abc"] == nil)
        #expect(onMac.state.receivedItemIDs.contains("import:abc"))

        let onPhone = DeviceSyncMerge.merge(local: phone, remote: bundle(of: mac, now: t2), now: t2)
        #expect(Set(onPhone.payload.transactions.map(\.id)) == ["m1", "p9"])
        #expect(onPhone.report.replacedLocalRows == 0)
        #expect(!onPhone.changed)
        #expect(onPhone.state.ownedImports["import:abc"] == t1)
    }

    @Test func localEditSnapshotsSurviveABankReplace() {
        var local = side(bank("plaid-x", account: "ax", txns: ["t1"]), role: .mac, received: ["plaid-x"])
        // The phone's live reading is on 2026-12-01; the person typed a statement balance for the same day.
        let edit = BalanceSnapshot(accountID: "ax", day: DayKey(2026, 12, 1), balanceCents: 777, source: .statement)
        let otherDay = BalanceSnapshot(accountID: "ax", day: DayKey(2026, 11, 30), balanceCents: 555, source: .statement)
        local.payload.snapshots = [edit, otherDay]
        let phone = side(bank("plaid-x", account: "ax", txns: ["t1"]), role: .phone)
        let out = DeviceSyncMerge.merge(local: local, remote: bundle(of: phone), now: t1)
        let sameDay = out.payload.snapshots.filter { $0.accountID == "ax" && $0.day == DayKey(2026, 12, 1) }
        #expect(sameDay == [edit])
        #expect(out.payload.snapshots.contains(otherDay))
        #expect(out.payload.snapshots.count == 2)
    }

    @Test func macOwnershipClaimOnPhoneBankIsIgnored() {
        let phone = side(bank("plaid-x", account: "ax", txns: ["t1"]), role: .phone)
        let macRows = bank("plaid-x", account: "ax", txns: ["bad"])
        let claim = bundle(of: side(macRows, role: .mac, owns: ["plaid-x": t2]))
        #expect(claim.owned["plaid-x"] == t2)
        let out = DeviceSyncMerge.merge(local: phone, remote: claim, now: t3)
        #expect(out.payload.transactions.map(\.id) == ["t1"])
        #expect(!out.changed)

        // A Mac that never had the bank doesn't gain it by claiming it.
        let none = DeviceSyncMerge.merge(local: side(BackupPayload(exportedAt: t0), role: .phone), remote: claim, now: t3)
        #expect(none.payload.items.isEmpty)
        #expect(none.report.addedBanks.isEmpty)
        #expect(none.state.receivedItemIDs.isEmpty)

        // And a removal by the phone isn't voided by the Mac's claim.
        var mac = side(macRows, role: .mac, received: ["plaid-x"])
        let phoneRemoval = ItemRemoval(itemID: "plaid-x", removedAt: t1, deviceID: "phone-1")
        mac.state.removals["plaid-x"] = phoneRemoval
        let gone = DeviceSyncMerge.merge(local: mac, remote: emptyBundle(removals: [phoneRemoval]), now: t3)
        #expect(gone.payload.items.isEmpty)
    }

    @Test func removalUnionKeepsTheLaterRemovedAt() {
        var local = side(BackupPayload(exportedAt: t0), role: .mac)
        local.state.removals["plaid-x"] = ItemRemoval(itemID: "plaid-x", removedAt: t3, deviceID: "phone-1")
        local.state.removals["plaid-y"] = ItemRemoval(itemID: "plaid-y", removedAt: t1, deviceID: "phone-1")
        let remote = emptyBundle(removals: [ItemRemoval(itemID: "plaid-x", removedAt: t1, deviceID: "phone-1"),
                                            ItemRemoval(itemID: "plaid-y", removedAt: t2, deviceID: "phone-1")])
        let out = DeviceSyncMerge.merge(local: local, remote: remote, now: t3)
        #expect(out.state.removals["plaid-x"]?.removedAt == t3)
        #expect(out.state.removals["plaid-y"]?.removedAt == t2)
    }

    @Test func bothOwnCaseStaysSettledOverASecondRound() {
        let macRows = bank("import:abc", account: "abc-a", txns: ["m1", "m2"])
        let phoneRows = bank("import:abc", account: "abc-a", txns: ["m1", "p9"])
        var mac = side(macRows, role: .mac, owns: ["import:abc": t0])
        var phone = side(phoneRows, role: .phone, owns: ["import:abc": t1])
        for round in 0..<3 {
            let now = t2.addingTimeInterval(Double(round))
            let m = DeviceSyncMerge.merge(local: mac, remote: bundle(of: phone, now: now), now: now)
            if round > 0 { #expect(!m.changed); #expect(m.report.replacedLocalRows == 0) }
            mac = SyncSide(payload: m.payload, state: m.state, extras: m.extras)
            let p = DeviceSyncMerge.merge(local: phone, remote: bundle(of: mac, now: now), now: now)
            #expect(!p.changed)
            phone = SyncSide(payload: p.payload, state: p.state, extras: p.extras)
        }
        #expect(mac.state.ownedImports.isEmpty)
        #expect(mac.state.receivedItemIDs == ["import:abc"])
        #expect(phone.state.ownedImports["import:abc"] == t1)
        #expect(sameData(mac.payload, phone.payload))
    }

    @Test func identicalRowsAreNotCountedAsReplaced() {
        let rows = bank("import:abc", account: "abc-a", txns: ["m1", "m2"])
        let mac = side(rows, role: .mac, owns: ["import:abc": t0])
        let phone = side(rows, role: .phone, owns: ["import:abc": t1])
        let out = DeviceSyncMerge.merge(local: mac, remote: bundle(of: phone, now: t2), now: t2)
        #expect(out.report.replacedLocalRows == 0)

        var changedRows = rows
        changedRows.transactions[0].name = "Other Shop"
        let diff = DeviceSyncMerge.merge(local: mac, remote: bundle(of: side(changedRows, role: .phone, owns: ["import:abc": t1]), now: t2), now: t2)
        #expect(diff.report.replacedLocalRows == 1)
    }

    @Test func fingerprintCoversEveryPayloadField() {
        let p = BackupPayload(exportedAt: t0)
        let fields = Mirror(reflecting: p).children.count - 1   // exportedAt is left out on purpose
        #expect(DeviceSyncMerge.fingerprint(p)?.count == fields)
    }

    @Test func fingerprintHandlesNonFiniteNumbers() {
        var p = BackupPayload(exportedAt: t0)
        p.netWorthDays = [NetWorthDay(day: DayKey(2026, 12, 1), totalCents: 1, cashCents: 1, investmentsCents: nil,
                                      investmentsSource: .none, approximate: false, investmentsGrowth: .nan)]
        #expect(DeviceSyncMerge.fingerprint(p) != nil)
    }

    // MARK: Edits

    @Test func editsFromBothDevicesSurvive() throws {
        var phone = side(bank("plaid-x", account: "ax", txns: ["t1", "t2"]), role: .phone)
        var mac = side(BackupPayload(exportedAt: t0), role: .mac)
        try exchange(&phone, &mac, now: t0)
        #expect(txn(mac, "t1") != nil)

        // The Mac files t1 under groceries; a little later, before they sync, the phone adds a note to it.
        edit(&mac, txn: "t1") { $0.setUserCategory(.groceries) }
        let toPhone = try send(&mac, now: t1)
        edit(&phone, txn: "t1") { $0.note = "Weekly shop" }
        let toMac = try send(&phone, now: t2)
        receive(&phone, toPhone, now: t2)
        receive(&mac, toMac, now: t2)

        for s in [phone, mac] {
            let t = try #require(txn(s, "t1"))
            #expect(t.userCategoryID == .groceries)
            #expect(t.categoryID == .groceries)
            #expect(t.categorySource == .user)
            #expect(t.note == "Weekly shop")
        }
        #expect(sameData(phone.payload, mac.payload))
    }

    @Test func deletionsStayDeleted() throws {
        let rule = Rule(id: uuid("A1"), matchKind: .merchantEquals, matchValue: "coffee shop", categoryID: .dining)
        let budget = BudgetPlan(month: MonthKey(year: 2026, month: 12), lines: [.dining: 20_000], notes: [.dining: "Less takeout"],
                                createdBy: .user)
        let asset = ManualAsset(id: uuid("A2"), name: "Test Car", valueCents: 1_500_000, updatedAt: t0)
        let books = Category(id: "custom-books", name: "Books", colorHex: "#336699", kind: .spending, sortOrder: 40)
        var phonePayload = bank("plaid-x", account: "ax", txns: ["t1"])
        phonePayload.rules = [rule]
        phonePayload.budgets = [budget]
        phonePayload.manualAssets = [asset]
        phonePayload.categories = [books]
        var phone = side(phonePayload, role: .phone)
        var mac = side(BackupPayload(exportedAt: t0), role: .mac)
        try exchange(&phone, &mac, now: t0)
        #expect(mac.payload.rules == [rule])
        #expect(mac.payload.budgets == [budget])
        #expect(mac.payload.manualAssets == [asset])
        #expect(mac.payload.categories == [books])
        let staleFromPhone = try send(&phone, now: t1)

        // The Mac deletes all four. The phone still holds its older stamps for them.
        mac.payload.rules = []
        mac.payload.budgets = []
        mac.payload.manualAssets = []
        mac.payload.categories = []
        for round in 0..<2 { try exchange(&phone, &mac, now: t2.addingTimeInterval(Double(round))) }
        receive(&mac, staleFromPhone, now: t3)   // a stale copy arriving late brings nothing back

        for s in [phone, mac] {
            #expect(s.payload.rules.isEmpty)
            #expect(s.payload.budgets.isEmpty)
            #expect(s.payload.manualAssets.isEmpty)
            #expect(s.payload.categories.isEmpty)
            for key in [EditKeys.rule(rule.id), EditKeys.budget("2026-12"), EditKeys.asset(asset.id), EditKeys.category("custom-books")] {
                #expect(s.state.stamps.stamps[key]?.deleted == true, "\(key)")
            }
        }
    }

    @Test func baselineConflictPhoneWinsAndIsCounted() throws {
        // Before sync existed, each device gave t1 its own note, and the Mac alone noted t2.
        var phonePayload = bank("plaid-x", account: "ax", txns: ["t1", "t2"])
        phonePayload.transactions[0].note = "From the phone"
        var macPayload = phonePayload
        macPayload.transactions[0].note = "From the Mac"
        macPayload.transactions[1].note = "Only on the Mac"

        // The phone wins for being the phone, whichever way the device IDs happen to sort.
        for (phoneID, macID) in [("phone-1", "mac-1"), ("0-phone", "z-mac")] {
            var phone = side(phonePayload, role: .phone)
            var mac = side(macPayload, role: .mac)
            phone.state.deviceID = phoneID
            mac.state.deviceID = macID

            let toMac = try send(&phone, now: t1), toPhone = try send(&mac, now: t1)
            #expect(toMac.edits.allSatisfy { $0.stamp.isBaseline })
            let onMac = receive(&mac, toMac, now: t1)
            let onPhone = receive(&phone, toPhone, now: t1)
            #expect(onMac.report.replacedLocalEdits == 1)
            #expect(onPhone.report.replacedLocalEdits == 0)
            for s in [phone, mac] {
                #expect(txn(s, "t1")?.note == "From the phone", "\(phoneID)")
                #expect(txn(s, "t2")?.note == "Only on the Mac")
            }
        }
    }

    @Test func baselineValueBeatsDefault() throws {
        var macPayload = bank("plaid-x", account: "ax", txns: ["t1"])
        macPayload.transactions[0].note = "Mac note"
        var phone = side(bank("plaid-x", account: "ax", txns: ["t1"]), role: .phone)
        var mac = side(macPayload, role: .mac)
        try exchange(&phone, &mac, now: t1)
        #expect(txn(phone, "t1")?.note == "Mac note")
        #expect(txn(mac, "t1")?.note == "Mac note")

        // Also when the phone's default arrives as a baseline stamp of its own: the tie goes to the present value,
        // whichever device holds it.
        let phoneDefault = SyncStamp(editedAt: SyncStamp.baselineDate, deviceID: "phone-1", deleted: true, valueHash: "")
        var bare = side(macPayload, role: .mac)
        observe(&bare, now: t1)
        var fromPhone = emptyBundle()
        fromPhone.edits = [EditRecord(key: EditKeys.txnNote("t1"), value: nil, stamp: phoneDefault)]
        let kept = DeviceSyncMerge.merge(local: bare, remote: fromPhone, now: t2)
        #expect(kept.payload.transactions.first?.note == "Mac note")
        #expect(kept.report.replacedLocalEdits == 0)

        var phoneWithDefault = side(bank("plaid-x", account: "ax", txns: ["t1"]), role: .phone)
        phoneWithDefault.state.stamps.adopt(EditKeys.txnNote("t1"), phoneDefault)
        let filled = DeviceSyncMerge.merge(local: phoneWithDefault, remote: bundle(of: bare, now: t2), now: t2)
        #expect(filled.payload.transactions.first?.note == "Mac note")
    }

    @Test func firstSyncCollapsesSameNamedCategories() throws {
        let ruleOnPhone = Rule(id: uuid("B1"), matchKind: .merchantEquals, matchValue: "bean co", categoryID: "phone-coffee")
        let ruleOnMac = Rule(id: uuid("B2"), matchKind: .merchantEquals, matchValue: "Bean Co", categoryID: "mac-coffee")
        var phonePayload = bank("plaid-x", account: "ax", txns: ["t1"])
        phonePayload.categories = [Category(id: "phone-coffee", name: "Coffee", colorHex: "#6F4E37", kind: .spending, sortOrder: 40)]
        phonePayload.rules = [ruleOnPhone]
        phonePayload.transactions[0].setUserCategory("phone-coffee")

        var macPayload = bank("import:abc", account: "abc-a", txns: ["m1"])
        macPayload.items[0].institutionName = "Test Import"
        macPayload.categories = [Category(id: "mac-coffee", name: " coffee ", colorHex: "#4B3621", kind: .spending, sortOrder: 41),
                                 Category(id: "mac-books", name: "Books", colorHex: "#336699", kind: .spending, sortOrder: 42)]
        macPayload.rules = [ruleOnMac]
        macPayload.transactions[0].setUserCategory("mac-coffee")
        macPayload.merchantMap = [MerchantMapping(normalizedMerchant: "bean co", categoryID: "mac-coffee", source: .user, updatedAt: t0)]
        macPayload.budgets = [BudgetPlan(month: MonthKey(year: 2026, month: 12), lines: ["mac-coffee": 5_000],
                                         notes: ["mac-coffee": "Beans"], createdBy: .user)]

        // Either device may merge first; both end the same.
        var results: [[String: [String]]] = []
        for phoneFirst in [true, false] {
            var phone = side(phonePayload, role: .phone)
            var mac = side(macPayload, role: .mac, owns: ["import:abc": t0])
            let toMac = try send(&phone, now: t1), toPhone = try send(&mac, now: t1)
            // The device that collapses stamps what it changed, so nothing is left for its next observe.
            if phoneFirst {
                receive(&phone, toPhone, now: t1)
                #expect(unsettledKeys(phone, now: t1.addingTimeInterval(0.5)) == [])
                #expect(phone.state.stamps.stamps[EditKeys.category("mac-coffee")]?.deviceID == "phone-1")
                receive(&mac, try send(&phone, now: t2), now: t2)
            } else {
                receive(&mac, toMac, now: t1)
                #expect(unsettledKeys(mac, now: t1.addingTimeInterval(0.5)) == [])
                #expect(mac.state.stamps.stamps[EditKeys.category("mac-coffee")]?.deviceID == "mac-1")
                receive(&phone, try send(&mac, now: t2), now: t2)
            }
            try exchange(&phone, &mac, now: t3)

            for s in [phone, mac] {
                #expect(s.state.firstSyncAt != nil)
                #expect(Set(s.payload.categories.map(\.id)) == ["phone-coffee", "mac-books"])
                #expect(s.payload.rules == [ruleOnPhone])
                #expect(txn(s, "m1")?.userCategoryID == "phone-coffee")
                #expect(txn(s, "m1")?.categoryID == "phone-coffee")
                #expect(txn(s, "t1")?.userCategoryID == "phone-coffee")
                #expect(s.payload.merchantMap.map(\.categoryID) == ["phone-coffee"])
                #expect(s.payload.budgets.first?.lines == ["phone-coffee": 5_000])
                #expect(s.payload.budgets.first?.notes == ["phone-coffee": "Beans"])
                #expect(s.state.stamps.stamps[EditKeys.category("mac-coffee")]?.deleted == true)
                #expect(s.state.stamps.stamps[EditKeys.rule(ruleOnMac.id)]?.deleted == true)
                #expect(unsettledKeys(s, now: t3.addingTimeInterval(1)).isEmpty)
            }
            #expect(sameData(phone.payload, mac.payload))
            results.append(try #require(DeviceSyncMerge.fingerprint(phone.payload)))

            // Only the first sync collapses: a same-named category made later stays its own.
            mac.payload.categories.append(Category(id: "mac-coffee-2", name: "COFFEE", colorHex: "#000000", kind: .spending, sortOrder: 43))
            try exchange(&phone, &mac, now: t3.addingTimeInterval(10))
            for s in [phone, mac] {
                #expect(Set(s.payload.categories.map(\.id)) == ["phone-coffee", "mac-books", "mac-coffee-2"])
            }
        }
        #expect(results.count == 2 && results[0] == results[1])
    }

    @Test func firstSyncCollapseIsTheSameInEitherOrder() throws {
        // The Mac's category is referenced only where no edit travels: the automatic category on a row the Mac owns,
        // and merchant matches its model and the bank made.
        var phonePayload = bank("plaid-x", account: "ax", txns: ["t1"])
        phonePayload.categories = [Category(id: "phone-coffee", name: "Coffee", colorHex: "#6F4E37", kind: .spending, sortOrder: 40)]
        var macPayload = bank("import:abc", account: "abc-a", txns: ["m1"])
        macPayload.items[0].institutionName = "Test Import"
        macPayload.categories = [Category(id: "mac-coffee", name: "Coffee", colorHex: "#4B3621", kind: .spending, sortOrder: 41)]
        macPayload.transactions[0].categoryID = "mac-coffee"
        macPayload.transactions[0].categorySource = .rule
        macPayload.merchantMap = [MerchantMapping(normalizedMerchant: "bean co", categoryID: "mac-coffee", source: .model, updatedAt: t0),
                                  MerchantMapping(normalizedMerchant: "test cafe", categoryID: "mac-coffee", source: .plaid, updatedAt: t0)]

        // As iCloud delivers: one device merges the other's bundle, then the other merges the first one's merged data.
        var ends: [(phone: [String: [String]], mac: [String: [String]])] = []
        for phoneFirst in [true, false] {
            var phone = side(phonePayload, role: .phone)
            var mac = side(macPayload, role: .mac, owns: ["import:abc": t0])
            let toMac = try send(&phone, now: t1), toPhone = try send(&mac, now: t1)
            if phoneFirst {
                receive(&phone, toPhone, now: t1)
                receive(&mac, try send(&phone, now: t2), now: t2)
            } else {
                receive(&mac, toMac, now: t1)
                receive(&phone, try send(&mac, now: t2), now: t2)
            }
            try exchange(&phone, &mac, now: t3)

            for s in [phone, mac] {
                #expect(s.payload.categories.map(\.id) == ["phone-coffee"], "phoneFirst \(phoneFirst)")
                #expect(txn(s, "m1")?.categoryID == "phone-coffee", "phoneFirst \(phoneFirst)")
                #expect(txn(s, "m1")?.categorySource == .rule)
                #expect(danglingCategoryReferences(s).isEmpty, "phoneFirst \(phoneFirst): \(danglingCategoryReferences(s))")
                #expect(unsettledKeys(s, now: t3.addingTimeInterval(1)).isEmpty)
            }
            #expect(mac.payload.merchantMap.map(\.categoryID) == ["phone-coffee", "phone-coffee"], "phoneFirst \(phoneFirst)")
            // The Mac's own merchant matches don't travel; everything else is the same on both.
            var phoneView = phone, macView = mac
            phoneView.payload.merchantMap = []
            macView.payload.merchantMap = []
            #expect(comparable(phoneView) == comparable(macView))
            ends.append((try #require(comparable(phone)), try #require(comparable(mac))))
        }
        #expect(ends[0].phone == ends[1].phone)
        #expect(ends[0].mac == ends[1].mac)
    }

    @Test func firstSyncNeverKeepsADeletedCategory() {
        // The phone merged first, kept mac-a and deleted mac-b; then the person deleted mac-a on the phone and recolored
        // mac-b on the Mac, later than the phone's deletion of it.
        var macPayload = bank("import:abc", account: "abc-a", txns: ["m1"])
        macPayload.items[0].institutionName = "Test Import"
        macPayload.categories = [Category(id: "mac-a", name: "Coffee", colorHex: "#4B3621", kind: .spending, sortOrder: 41),
                                 Category(id: "mac-b", name: "coffee", colorHex: "#4B3621", kind: .spending, sortOrder: 42)]
        macPayload.transactions[0].categoryID = "mac-a"
        macPayload.transactions[0].categorySource = .rule
        var mac = side(macPayload, role: .mac, owns: ["import:abc": t0])
        observe(&mac, now: t0)
        mac.payload.categories[1].colorHex = "#000000"
        observe(&mac, now: t2)

        var b = emptyBundle()
        b.edits = [EditRecord(key: EditKeys.category("mac-b"), value: nil, stamp: SyncStamp(editedAt: t1, deviceID: "phone-1", deleted: true, valueHash: "")),
                   EditRecord(key: EditKeys.category("mac-a"), value: nil, stamp: SyncStamp(editedAt: t3, deviceID: "phone-1", deleted: true, valueHash: ""))]
        receive(&mac, b, now: t3)
        #expect(mac.payload.categories.map(\.id) == ["mac-b"])
        #expect(txn(mac, "m1")?.categoryID == "mac-b")
        #expect(unsettledKeys(mac, now: t3.addingTimeInterval(1)).isEmpty)
    }

    @Test func emptyBundleLeavesTheFirstSyncForLater() throws {
        var mac = side(BackupPayload(exportedAt: t0), role: .mac)
        mac.payload.categories = [Category(id: "mac-coffee", name: "Coffee", colorHex: "#4B3621", kind: .spending, sortOrder: 41)]
        observe(&mac, now: t0)

        // A phone with nothing yet sends a bundle with no banks and no edits: merging it isn't the first sync.
        let early = receive(&mac, emptyBundle(), now: t1)
        #expect(early.state.firstSyncAt == nil)
        #expect(!early.changed)

        // The phone's first real bundle is, so the same-named categories still collapse.
        var phonePayload = bank("plaid-x", account: "ax", txns: ["t1"])
        phonePayload.categories = [Category(id: "phone-coffee", name: "Coffee", colorHex: "#6F4E37", kind: .spending, sortOrder: 40)]
        var phone = side(phonePayload, role: .phone)
        let first = receive(&mac, try send(&phone, now: t2), now: t2)
        #expect(first.state.firstSyncAt == t2)
        #expect(mac.payload.categories.map(\.id) == ["phone-coffee"])
    }

    @Test func merchantDeletionRemovesOnlyThePersonsMapping() {
        var payload = bank("plaid-x", account: "ax", txns: ["t1"])
        payload.merchantMap = [MerchantMapping(normalizedMerchant: "coffee shop", categoryID: .dining, source: .user, updatedAt: t0),
                               MerchantMapping(normalizedMerchant: "test grocer", categoryID: .groceries, source: .model, updatedAt: t0),
                               MerchantMapping(normalizedMerchant: "fuel stop", categoryID: .transport, source: .plaid, updatedAt: t0)]
        var mac = side(payload, role: .mac, received: ["plaid-x"])
        observe(&mac, now: t0)

        // The phone deleted its own mapping for each merchant; on the Mac only the person's mapping was an edit.
        var b = emptyBundle()
        b.edits = ["coffee shop", "test grocer", "fuel stop"].map {
            EditRecord(key: EditKeys.merchant($0), value: nil, stamp: SyncStamp(editedAt: t1, deviceID: "phone-1", deleted: true, valueHash: ""))
        }
        var out = mac
        receive(&out, b, now: t1)
        #expect(out.payload.merchantMap == Array(payload.merchantMap.dropFirst()))
        for name in ["coffee shop", "test grocer", "fuel stop"] {
            #expect(out.state.stamps.stamps[EditKeys.merchant(name)]?.deleted == true, "\(name)")
        }
        #expect(unsettledKeys(out, now: t2).isEmpty)
    }

    @Test func editForMissingTransactionAppliesWhenItArrives() throws {
        var phonePayload = bank("plaid-x", account: "ax", txns: ["t1", "t9"])
        phonePayload.transactions[1].note = "Refund expected"
        var phone = side(phonePayload, role: .phone)
        var mac = side(bank("plaid-x", account: "ax", txns: ["t1"]), role: .mac, received: ["plaid-x"])
        observe(&mac, now: t1)
        let full = try send(&phone, now: t1)
        let noteStamp = try #require(full.edits.first { $0.key == EditKeys.txnNote("t9") }?.stamp)

        // The edit arrives before its row: nothing to apply yet, but the stamp is kept.
        var early = full
        early.bank.transactions.removeAll { $0.id == "t9" }
        let first = receive(&mac, early, now: t1)
        #expect(txn(mac, "t9") == nil)
        #expect(first.state.stamps.stamps[EditKeys.txnNote("t9")] == noteStamp)

        // However the row arrives later, the edit fills it in.
        var later = full
        if let i = later.bank.transactions.firstIndex(where: { $0.id == "t9" }) { later.bank.transactions[i].note = nil }
        receive(&mac, later, now: t2)
        #expect(txn(mac, "t9")?.note == "Refund expected")
        #expect(unsettledKeys(mac, now: t3).isEmpty)
    }

    @Test func editOnTransactionTheBankRemovedDoesNothing() throws {
        var phone = side(bank("plaid-x", account: "ax", txns: ["t1", "t2"]), role: .phone)
        var mac = side(BackupPayload(exportedAt: t0), role: .mac)
        try exchange(&phone, &mac, now: t0)

        // The Mac notes t2 while the bank drops t2 on the phone; they cross.
        edit(&mac, txn: "t2") { $0.note = "Split with roommate" }
        edit(&phone, txn: "t1") { $0.note = "Still here" }
        phone.payload.transactions.removeAll { $0.id == "t2" }
        try exchange(&phone, &mac, now: t1)

        for s in [phone, mac] {
            #expect(txn(s, "t2") == nil)
            #expect(txn(s, "t1")?.note == "Still here")
        }
        // The stamp is harmless: neither device sends it again, and observing forgets it.
        let fromMac = try send(&mac, now: t2), fromPhone = try send(&phone, now: t2)
        #expect(!fromMac.edits.contains { $0.key.hasPrefix("txn/t2/") })
        #expect(!fromPhone.edits.contains { $0.key.hasPrefix("txn/t2/") })
        #expect(mac.state.stamps.stamps[EditKeys.txnNote("t2")] == nil)
        #expect(phone.state.stamps.stamps[EditKeys.txnNote("t2")] == nil)
        receive(&phone, fromMac, now: t2)
        receive(&mac, fromPhone, now: t2)
        #expect(txn(phone, "t2") == nil)
        #expect(sameData(phone.payload, mac.payload))
    }

    @Test func applyThenObserveMakesNoNewStamps() throws {
        // Edits of every kind on both devices, on rows the merge replaces and rows it keeps, with values that conflict.
        var phonePayload = bank("plaid-x", account: "ax", txns: ["t1", "t2"])
        phonePayload.transactions[0].note = "Phone note"
        phonePayload.transactions[1].setUserCategory(.travel)
        phonePayload.accounts[0].isHidden = true
        phonePayload.snapshots.append(BalanceSnapshot(accountID: "ax", day: DayKey(2026, 12, 2), balanceCents: 4_200, source: .statement))
        let car = ManualAsset(id: uuid("C1"), name: "Test Car", valueCents: 900_000,
                              updatedAt: Date(timeIntervalSince1970: 1_800_000_123.456789))
        phonePayload.manualAssets = [car]
        phonePayload.snapshots.append(BalanceSnapshot(accountID: car.snapshotAccountID, day: DayKey(2026, 12, 1), balanceCents: 900_000, source: .assets))
        phonePayload.rules = [Rule(id: uuid("C2"), matchKind: .merchantContains, matchValue: "grocer", categoryID: .groceries)]
        phonePayload.categories = [Category(id: "custom-pets", name: "Pets", colorHex: "#884400", kind: .spending, sortOrder: 40)]
        phonePayload.budgets = [BudgetPlan(month: MonthKey(year: 2026, month: 12), lines: [.dining: 30_000], createdBy: .builder)]
        phonePayload.merchantMap = [MerchantMapping(normalizedMerchant: "coffee shop", categoryID: .dining, source: .user,
                                                    updatedAt: Date(timeIntervalSince1970: 1_800_000_000.25))]
        var phone = side(phonePayload, role: .phone)
        phone.extras = ["setting/compare.monthsBack": Data("12".utf8), "dismissed/rule-7": Data("true".utf8)]

        var macPayload = merged(bank("plaid-x", account: "ax", txns: ["t1", "t2"]), bank("import:abc", account: "abc-a", txns: ["m1"]))
        macPayload.transactions[0].note = "Mac note"
        macPayload.transactions[1].note = "Mac only"
        macPayload.transactions[2].setUserCategory(.shopping)
        macPayload.accounts[0].includeInNetWorth = false
        macPayload.budgets = [BudgetPlan(month: MonthKey(year: 2027, month: 1), lines: [.groceries: 40_000], createdBy: .user)]
        macPayload.manualAssets = [ManualAsset(id: uuid("C3"), name: "Test Bike", valueCents: 50_000, updatedAt: t0)]
        var mac = side(macPayload, role: .mac, owns: ["import:abc": t0])
        mac.extras = ["setting/compare.monthsBack": Data("6".utf8), "placelist/coffee": Data("[\"Bean Co\"]".utf8)]

        let toMac = try send(&phone, now: t1), toPhone = try send(&mac, now: t1)
        let onMac = receive(&mac, toMac, now: t1)
        let onPhone = receive(&phone, toPhone, now: t1)
        #expect(onMac.changed && onPhone.changed)
        #expect(unsettledKeys(mac, now: t2) == [])
        #expect(unsettledKeys(phone, now: t2) == [])
        #expect(mac.payload.manualAssets.contains(car))
        #expect(mac.extras["setting/compare.monthsBack"] == Data("12".utf8))
        #expect(phone.extras["placelist/coffee"] != nil)

        // And after later edits on both, crossing.
        edit(&mac, txn: "t1") { $0.note = "Mac again" }
        mac.payload.rules = []
        phone.payload.accounts[0].isHidden = false
        phone.extras["setting/compare.monthsBack"] = Data("3".utf8)
        let laterToMac = try send(&phone, now: t3), laterToPhone = try send(&mac, now: t3)
        receive(&mac, laterToMac, now: t3)
        receive(&phone, laterToPhone, now: t3)
        #expect(unsettledKeys(mac, now: t3.addingTimeInterval(1)) == [])
        #expect(unsettledKeys(phone, now: t3.addingTimeInterval(1)) == [])
        #expect(sameData(phone.payload, mac.payload))
        #expect(phone.extras == mac.extras)
    }

    @Test func deletionWinnersResetFields() throws {
        var phonePayload = bank("plaid-x", account: "ax", txns: ["t1"])
        phonePayload.transactions[0].setUserCategory(.dining)
        phonePayload.transactions[0].note = "Team lunch"
        phonePayload.accounts[0].includeInNetWorth = false
        phonePayload.accounts[0].isHidden = true
        phonePayload.snapshots.append(BalanceSnapshot(accountID: "ax", day: DayKey(2026, 12, 2), balanceCents: 4_200, source: .statement))
        var phone = side(phonePayload, role: .phone)
        phone.extras = ["placelist/coffee": Data("[]".utf8)]
        var mac = side(BackupPayload(exportedAt: t0), role: .mac)
        try exchange(&phone, &mac, now: t0)
        #expect(txn(mac, "t1")?.note == "Team lunch")
        #expect(mac.extras["placelist/coffee"] != nil)

        // The Mac clears all of it; the phone must clear its own rows to match.
        edit(&mac, txn: "t1") { $0.setUserCategory(nil); $0.note = nil }
        mac.payload.accounts[0].includeInNetWorth = true
        mac.payload.accounts[0].isHidden = false
        mac.payload.snapshots.removeAll { $0.source == .statement }
        mac.extras = [:]
        try exchange(&phone, &mac, now: t1)

        for s in [phone, mac] {
            let t = try #require(txn(s, "t1"))
            #expect(t.userCategoryID == nil)
            #expect(t.categoryID == nil)
            #expect(t.categorySource == CategorySource.none)
            #expect(t.note == nil)
            let a = try #require(s.payload.accounts.first)
            #expect(a.includeInNetWorth)
            #expect(!a.isHidden)
            #expect(s.payload.snapshots.map(\.source) == [.live])
            #expect(s.extras.isEmpty)
        }
        #expect(sameData(phone.payload, mac.payload))
    }

    @Test func statementBalanceReplacesTheReadingForItsDay() throws {
        var phone = side(bank("plaid-x", account: "ax", txns: ["t1"]), role: .phone)   // a live reading on 2026-12-01
        var mac = side(BackupPayload(exportedAt: t0), role: .mac)
        try exchange(&phone, &mac, now: t0)

        // On the Mac the person types the statement balance for the day the bank read; the store keeps one per day.
        let statement = BalanceSnapshot(accountID: "ax", day: DayKey(2026, 12, 1), balanceCents: 4_321, source: .statement)
        mac.payload.snapshots.removeAll { $0.accountID == "ax" && $0.day == statement.day }
        mac.payload.snapshots.append(statement)
        try exchange(&phone, &mac, now: t1)
        for s in [phone, mac] { #expect(s.payload.snapshots.filter { $0.accountID == "ax" } == [statement]) }

        // The phone deletes it, then a refresh reads that day again: the reading takes the day back on the Mac too.
        let reading = BalanceSnapshot(accountID: "ax", day: DayKey(2026, 12, 1), balanceCents: 5_100, source: .live)
        phone.payload.snapshots.removeAll { $0 == statement }
        observe(&phone, now: t2)
        phone.payload.snapshots.append(reading)
        try exchange(&phone, &mac, now: t2)
        for s in [phone, mac] { #expect(s.payload.snapshots.filter { $0.accountID == "ax" } == [reading]) }

        // A deletion for a day that holds only a bank reading leaves the reading alone.
        var tombstone = emptyBundle(role: .mac)
        tombstone.edits = [EditRecord(key: EditKeys.snapshot(accountID: "ax", dayRaw: reading.day.raw), value: nil,
                                      stamp: SyncStamp(editedAt: t3, deviceID: "mac-1", deleted: true, valueHash: ""))]
        let out = DeviceSyncMerge.merge(local: phone, remote: tombstone, now: t3)
        #expect(out.payload.snapshots.filter { $0.accountID == "ax" } == [reading])
    }

    @Test func remoteEditsOutsideTheKeySpaceAreDropped() {
        var mac = side(bank("plaid-x", account: "ax", txns: ["t1"]), role: .mac, received: ["plaid-x"])
        mac.extras = ["setting/compare.monthsBackX": Data("7".utf8)]
        func record(_ key: String, _ text: String, at: Date? = nil) -> EditRecord {
            let value = Data(text.utf8)
            return EditRecord(key: key, value: value, stamp: SyncStamp(editedAt: at ?? t1, deviceID: "phone-1", valueHash: EditKeys.hash(value)))
        }
        var b = emptyBundle()
        b.edits = [
            record("setting/compare.monthsBackX", "9"), record("setting/lock.enabled", "true"), record("ask.history", "[]"),
            record("txn/t1/amount", "1"), record("rule/not-a-uuid", "{}"), record("txn/t1/note", "42"),
            record("category/books", ##"{"colorHex":"#123456","countsInBudget":true,"id":"other","isFixed":false,"kind":"spending","name":"Books","sortOrder":1}"##),
            // Right key and value, but not the exact bytes the sender's store would give: applying it would make
            // this device stamp it again on its next observe.
            record("category/pets", ##"{"name":"Pets","id":"pets","colorHex":"#123456","countsInBudget":true,"isFixed":false,"kind":"spending","sortOrder":1}"##),
            record("txn/t1/note", #" "Lunch" "#),
            // A value with no deletion, or a deletion with a value.
            EditRecord(key: "txn/t1/note", value: nil, stamp: SyncStamp(editedAt: t1, deviceID: "phone-1", valueHash: "h")),
            EditRecord(key: "txn/t1/note", value: Data(#""Lunch""#.utf8), stamp: SyncStamp(editedAt: t1, deviceID: "phone-1", deleted: true, valueHash: "")),
            record("setting/compare.monthsBack", "6"),
            // An older copy of a key is superseded, not lost.
            record("setting/compare.monthsBack", "5", at: t0),
        ]
        let out = DeviceSyncMerge.merge(local: mac, remote: b, now: t2)
        #expect(out.report.droppedEdits == 11)
        #expect(out.extras == ["setting/compare.monthsBackX": Data("7".utf8), "setting/compare.monthsBack": Data("6".utf8)])
        #expect(out.payload.categories.isEmpty)
        #expect(out.payload.transactions.first?.note == nil)
        #expect(Set(out.state.stamps.stamps.keys) == ["setting/compare.monthsBack"])
    }
}

extension Transaction {
    /// Sets or clears the person's category the way the store does.
    mutating func setUserCategory(_ c: CategoryID?) {
        userCategoryID = c
        categoryID = c
        categorySource = c == nil ? .none : .user
    }
}
