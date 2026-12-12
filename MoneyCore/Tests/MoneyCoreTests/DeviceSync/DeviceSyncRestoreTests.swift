import Foundation
import os
import Testing
@testable import MoneyCore

/// Restoring with the recovery key after the main device is lost (design §8 "Using it" and "Bank logins stay linked",
/// §10). The person types the key on a new iPhone with no group: it opens the sync key and the sealed bank logins, puts
/// the old main's bundle on itself as a backup restore does but with the banks kept linked, and merges any other
/// member's bundle as a normal first sync. Old groups are only reported, never deleted. Every token here is made up.
@Suite struct DeviceSyncRestoreTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    var t1: Date { t0 + 60 }
    var t2: Date { t0 + 600 }
    var t3: Date { t0 + 1_200 }

    // MARK: The old group

    struct Device {
        let identity: DeviceIdentity
        let member: SyncMember
        var id: SyncDeviceID { identity.deviceID }
    }

    func device(_ name: String, _ role: DeviceRole) throws -> Device {
        let identity = try DeviceIdentity.make()
        let member = SyncMember(deviceID: identity.deviceID, engineID: UUID().uuidString, name: name, role: role,
                                publicKey: identity.publicKey, joinedAt: t0)
        return Device(identity: identity, member: member)
    }

    /// The old group: the iPhone main and the Mac, at epoch 3 with the recovery key on.
    struct OldGroup {
        let phone: Device, mac: Device
        let signer: MainSigner
        let group: SyncGroup
        let record: EpochRecord
        let key: RecoveryKey
    }

    func oldGroup() throws -> OldGroup {
        let phone = try device("Jordan's iPhone", .phone), mac = try device("Jordan's MacBook Pro", .mac)
        let signer = try MainSigner.make()
        let key = try RecoveryKey.make()
        let (g1, _) = try SyncGroup.create(me: phone.member, signer: signer, now: t0)
        let (g2, _) = try g1.adding(mac.member, signer: signer, now: t0 + 10)
        let (g3, record) = try g2.rekeyed(recoveryKey: try key.publicKey(), signer: signer, now: t0 + 20)
        return OldGroup(phone: phone, mac: mac, signer: signer, group: g3, record: record, key: key)
    }

    // MARK: The old iPhone's data

    static let loginA = BankLogin(itemID: "plaid-a", accessToken: "access-sandbox-test-token-restore-a",
                                  cursor: "cursor-sealed-a")
    /// Sealed before its first fetch: no cursor.
    static let loginB = BankLogin(itemID: "plaid-b", accessToken: "access-sandbox-test-token-restore-b", cursor: nil)
    static let ruleID = UUID(uuidString: "00000000-0000-4000-8000-000000000901")!

    func txn(_ id: String, _ account: String, cents: Cents = 450, note: String? = nil,
             user: CategoryID? = nil) -> Transaction {
        Transaction(id: id, accountID: account, day: DayKey(2026, 12, 1), amountCents: cents, name: "Coffee Shop",
                    userCategoryID: user, note: note)
    }

    /// What the old iPhone held: banks a and b (b's login about to expire), c only when `withC` (linked after the last
    /// seal of the logins), a statement it imported, and a rule. Its cursors are its own, newer than the sealed ones.
    func oldPhonePayload(withC: Bool = false) -> BackupPayload {
        var p = BackupPayload(
            exportedAt: t0,
            items: [Item(id: "plaid-a", institutionName: "Test Bank A", transactionsCursor: "cursor-phone-a"),
                    Item(id: "plaid-b", institutionName: "Test Bank B", status: .pendingExpiration,
                         transactionsCursor: "cursor-phone-b"),
                    Item(id: "import:phone-1", institutionName: "Test Statement")],
            accounts: [Account(id: "acct-a", itemID: "plaid-a", name: "Checking", kind: .depository),
                       Account(id: "acct-b", itemID: "plaid-b", name: "Card", kind: .credit),
                       Account(id: "imported:phone-1", itemID: "import:phone-1", name: "Statement", kind: .depository)],
            transactions: [txn("t1", "acct-a"), txn("t2", "acct-a"), txn("t3", "acct-a", user: .groceries),
                           txn("t4", "acct-a"), txn("t5", "acct-a"), txn("t6", "acct-b"),
                           txn("t-import", "imported:phone-1")],
            categories: Category.seed,
            rules: [Rule(id: Self.ruleID, matchKind: .merchantEquals, matchValue: "coffee shop", categoryID: .dining)])
        if withC {
            p.items.append(Item(id: "plaid-c", institutionName: "Test Bank C", transactionsCursor: "cursor-phone-c"))
            p.accounts.append(Account(id: "acct-c", itemID: "plaid-c", name: "Savings", kind: .depository))
            p.transactions.append(txn("t7", "acct-c"))
        }
        return p
    }

    /// The old iPhone's last bundle: its data as of t0, then a note on t1 it wrote at t1.
    func oldPhoneBundle(_ payload: BackupPayload) -> DeviceSyncBundle {
        var state = DeviceSyncState(deviceID: "phone-old", role: .phone)
        DeviceSyncApply.observe(&state, payload: payload, extras: [:], now: t0)
        var edited = payload
        edited.transactions[0].note = "rent split"
        DeviceSyncApply.observe(&state, payload: edited, extras: [:], now: t1)
        return DeviceSyncBundle.make(payload: edited, state: state, extras: [:], now: t1)
    }

    // MARK: Restoring

    /// What the old main left in iCloud: its sealed bundle, the sync key's recovery seal and the logins' seal.
    struct Uploaded {
        let manifest: Data
        let chunks: [UInt32: Data]
        let recovery: Data
        let banks: Data?
    }

    func uploaded(_ w: OldGroup, bundle: DeviceSyncBundle, logins: [BankLogin]?) throws -> Uploaded {
        let sealed = try BundleSeal.seal(try DeviceSyncCodec.encode(bundle), group: w.group, me: w.phone.id,
                                         role: .phone, generation: 1)
        let banks = try logins.map {
            try RecoveryBankLogins.seal($0, groupID: w.group.groupID, epoch: w.group.epoch, to: try w.key.publicKey(),
                                        macKey: w.key.macKey())
        }
        return Uploaded(manifest: sealed.manifest,
                        chunks: Dictionary(uniqueKeysWithValues: sealed.chunks.enumerated().map { (UInt32($0.offset), $0.element) }),
                        recovery: try SyncRecoverySeal.seal(w.group, macKey: w.key.macKey()), banks: banks)
    }

    /// The restore on the new iPhone, as the person types the key: open the sync key, read the roster the old main
    /// signed, open the old main's bundle with them, then put it on this device with its banks kept linked.
    func restore(_ w: OldGroup, _ up: Uploaded, vault: any SecretVault,
                 store: StoreActor) async throws -> (plan: RestorePlan, bundle: DeviceSyncBundle) {
        let key = try RecoveryKey(typed: w.key.displayText)
        let recovered = try SyncRecoverySeal.open(up.recovery, key: key)
        let members = try DeviceSyncRestore.roster(epochPayload: w.record.encoded(), recovered: recovered)
        // The one public builder the app opens the old group's bundles with (Task 16).
        let readable = DeviceSyncRestore.group(recovered: recovered, members: members)
        #expect(readable.recoveryKey == nil && readable.epoch == recovered.epoch && readable.mainID == w.phone.id)
        let opened = try BundleSeal.open(manifest: up.manifest, chunks: up.chunks, group: readable, after: nil)
        let bundle = try DeviceSyncCodec.decode(opened.plaintext)
        let now = t2
        let plan = try await RecoveryRestore.apply(banksPayload: up.banks, groupID: recovered.groupID, key: key,
                                                   vault: vault, store: store) { linked in
            DeviceSyncRestore.plan(mainBundle: bundle, linkedItemIDs: linked, now: now)
        }
        return (plan, bundle)
    }

    func makeStore() throws -> StoreActor {
        StoreActor(modelContainer: try MoneyContainer.make(inMemory: true))
    }

    func item(_ items: [Item], _ id: String) throws -> Item {
        try #require(items.first { $0.id == id })
    }

    /// Equal data, `exportedAt` aside.
    func same(_ a: BackupPayload, _ b: BackupPayload) -> Bool {
        let x = DeviceSyncMerge.fingerprint(a)
        return x != nil && x == DeviceSyncMerge.fingerprint(b)
    }

    // MARK: Banks after a restore

    @Test func recoveryRestoreKeepsBanksLinked() async throws {
        let w = try oldGroup()
        let up = try uploaded(w, bundle: oldPhoneBundle(oldPhonePayload()), logins: [Self.loginA, Self.loginB])
        let store = try makeStore()
        let vault = InMemoryVault()

        let (plan, _) = try await restore(w, up, vault: vault, store: store)
        #expect(plan.keepLinked == ["plaid-a", "plaid-b"])
        #expect(plan.relink == [])

        let restored = try await store.exportPayload()
        let a = try item(restored.items, "plaid-a"), b = try item(restored.items, "plaid-b")
        #expect(a.status == .ok && a.lastErrorCode == nil && a.transactionsCursor == "cursor-sealed-a")
        // Each keeps its own status; a nil sealed cursor starts a fresh fetch.
        #expect(b.status == .pendingExpiration && b.lastErrorCode == nil && b.transactionsCursor == nil)
        #expect(try vault.accessToken(itemID: "plaid-a") == Self.loginA.accessToken)
        #expect(try vault.accessToken(itemID: "plaid-b") == Self.loginB.accessToken)

        // The banks are this device's, and the statement is too.
        let owned = DeviceSyncBundle.owned(items: restored.items, state: DeviceSyncState(deviceID: "phone-new", role: .phone))
        #expect(Set(owned.keys).isSuperset(of: ["plaid-a", "plaid-b"]))
        let statement = try item(restored.items, "import:phone-1")
        #expect(statement.status == .ok && statement.lastErrorCode == nil && statement.transactionsCursor == nil)

        // The old main's data, with its edits applied as stamped.
        #expect(restored.transactions.count == 7)
        #expect(restored.transactions.first { $0.id == "t1" }?.note == "rent split")
        #expect(restored.transactions.first { $0.id == "t3" }?.userCategoryID == .groceries)
        #expect(restored.rules.map(\.id) == [Self.ruleID])
        #expect(Set(restored.categories.map(\.id)) == Set(Category.seed.map(\.id)))
    }

    /// A keychain that can't be written stops the restore before the import, and its error comes through. An import
    /// that fails leaves the tokens in the vault, written before it tried to save, and the store as it was. The next
    /// try writes the same tokens again. No linked item is ever left without its token.
    @Test func restoreWritesTokensBeforeImport() async throws {
        struct ImportFailed: Error {}
        let w = try oldGroup()
        let up = try uploaded(w, bundle: oldPhoneBundle(oldPhonePayload()), logins: [Self.loginA, Self.loginB])
        let store = try makeStore()
        // What the new iPhone held before the restore.
        try await store.applySyncedPayload(BackupPayload(
            exportedAt: t0, items: [Item(id: "plaid-local", institutionName: "Test Local Bank")],
            accounts: [Account(id: "acct-local", itemID: "plaid-local", name: "Local", kind: .depository)],
            transactions: [txn("t-local", "acct-local")], categories: Category.seed))
        let before = try await store.exportPayload()

        await #expect(throws: DeviceSyncRecoveryTests.LockedVault.locked) {
            _ = try await restore(w, up, vault: DeviceSyncRecoveryTests.LockedVault(), store: store)
        }
        #expect(same(try await store.exportPayload(), before))

        let vault = InMemoryVault()
        let heldAtSave = OSAllocatedUnfairLock<[String: String]>(initialState: [:])
        await store.setBeforeSaveHook {
            var held: [String: String] = [:]
            for id in ["plaid-a", "plaid-b"] { held[id] = try vault.accessToken(itemID: id) }
            let seen = held
            heldAtSave.withLock { $0 = seen }
            throw ImportFailed()
        }
        await #expect(throws: ImportFailed.self) { _ = try await restore(w, up, vault: vault, store: store) }
        #expect(heldAtSave.withLock { $0 } == ["plaid-a": Self.loginA.accessToken, "plaid-b": Self.loginB.accessToken])
        #expect(try vault.accessToken(itemID: "plaid-a") == Self.loginA.accessToken)
        #expect(try vault.accessToken(itemID: "plaid-b") == Self.loginB.accessToken)
        #expect(same(try await store.exportPayload(), before))

        await store.setBeforeSaveHook(nil)
        let (plan, _) = try await restore(w, up, vault: vault, store: store)
        #expect(plan.keepLinked == ["plaid-a", "plaid-b"])
        let items = try await store.loadItems()
        #expect(!items.contains { $0.id == "plaid-local" })
        for item in items where !item.isImported && item.lastErrorCode != StoreActor.relinkErrorCode {
            #expect(try vault.accessToken(itemID: item.id) != nil)
        }
    }

    /// A bank linked after the last seal of the logins has no login to restore: it's marked to relink. A login for an
    /// item the bundle doesn't hold (unlinked since) writes nothing.
    @Test func recoveryRestoreRelinksBankWithoutSealedLogin() async throws {
        let w = try oldGroup()
        let gone = BankLogin(itemID: "plaid-gone", accessToken: "access-sandbox-test-token-restore-gone", cursor: "cursor-gone")
        let up = try uploaded(w, bundle: oldPhoneBundle(oldPhonePayload(withC: true)),
                              logins: [Self.loginA, Self.loginB, gone])
        let store = try makeStore()
        let vault = InMemoryVault()

        let (plan, _) = try await restore(w, up, vault: vault, store: store)
        #expect(plan.relink == ["plaid-c"])
        #expect(plan.keepLinked == ["plaid-a", "plaid-b"])

        let items = try await store.loadItems()
        let c = try item(items, "plaid-c")
        #expect(c.status == .loginRequired && c.lastErrorCode == StoreActor.relinkErrorCode && c.transactionsCursor == nil)
        #expect(try item(items, "plaid-a").lastErrorCode == nil)
        #expect(try item(items, "plaid-b").lastErrorCode == nil)
        #expect(try item(items, "import:phone-1").lastErrorCode == nil)
        #expect(try vault.accessToken(itemID: "plaid-c") == nil)
        #expect(try vault.accessToken(itemID: "plaid-gone") == nil)
        #expect(!items.contains { $0.id == "plaid-gone" })

        // No sealed logins at all: every bank is marked to relink, as a backup restore does.
        let bare = try uploaded(w, bundle: oldPhoneBundle(oldPhonePayload(withC: true)), logins: nil)
        let other = try makeStore()
        let (none, _) = try await restore(w, bare, vault: InMemoryVault(), store: other)
        #expect(none.keepLinked.isEmpty && none.relink == ["plaid-a", "plaid-b", "plaid-c"])
        #expect(try await other.loadItems().filter { !$0.isImported }
            .allSatisfy { $0.status == .loginRequired && $0.lastErrorCode == StoreActor.relinkErrorCode })
    }

    /// Review Focus 5: the sealed cursor is older than the restored data, so the first refresh replays transactions
    /// the restore already holds. They update in place, with no duplicates, and keep the person's own fields.
    @Test func replayAfterRestoreAddsNoDuplicates() async throws {
        let w = try oldGroup()
        let up = try uploaded(w, bundle: oldPhoneBundle(oldPhonePayload()), logins: [Self.loginA, Self.loginB])
        let store = try makeStore()
        _ = try await restore(w, up, vault: InMemoryVault(), store: store)
        let before = try await store.exportPayload()
        #expect(try item(before.items, "plaid-a").transactionsCursor == "cursor-sealed-a")

        let replayed = ["t1", "t2", "t3", "t4", "t5"].map { txn($0, "acct-a", cents: 999) }
        try await store.applyTransactionSync(itemID: "plaid-a", added: replayed, modified: [], removedIDs: [],
                                             nextCursor: "cursor-after-replay")

        let after = try await store.exportPayload()
        #expect(after.transactions.count == before.transactions.count)
        #expect(Set(after.transactions.map(\.id)) == Set(before.transactions.map(\.id)))
        for id in ["t1", "t2", "t3", "t4", "t5"] {
            #expect(after.transactions.first { $0.id == id }?.amountCents == 999)
        }
        #expect(after.transactions.first { $0.id == "t1" }?.note == "rent split")
        #expect(after.transactions.first { $0.id == "t3" }?.userCategoryID == .groceries)
        #expect(try item(after.items, "plaid-a").transactionsCursor == "cursor-after-replay")
    }

    // MARK: Other bundles, the roster, and old groups

    /// The new iPhone's sync files around its store, for `DeviceSyncApply`.
    actor Files {
        let store: StoreActor
        var extras: [String: Data] = [:]
        var state: DeviceSyncState?
        var undo: UndoCopy?
        var journal: DeviceSyncJournal?

        init(store: StoreActor) { self.store = store }

        func setState(_ s: DeviceSyncState) { state = s }
        func setUndo(_ u: UndoCopy?) { undo = u }
        func setJournal(_ j: DeviceSyncJournal?) { journal = j }
        func setExtras(_ e: SyncExtras) { extras = e.values }

        nonisolated var io: DeviceSyncIO {
            DeviceSyncIO(
                exportStore: { try await self.store.exportForSync() },
                writeStore: { try await self.store.applySyncedPayload($0, ifUnchangedSince: $1) },
                readExtras: { SyncExtras(await self.extras) },
                writeExtras: { await self.setExtras($0) },
                saveState: { await self.setState($0) },
                undoExists: { await self.undo != nil },
                loadUndo: { await self.undo },
                saveUndo: { await self.setUndo($0) },
                deleteUndo: { await self.setUndo(nil) },
                readJournal: { await self.journal },
                saveJournal: { await self.setJournal($0) },
                deleteJournal: { await self.setJournal(nil) })
        }
    }

    func setCategory(_ p: inout BackupPayload, _ id: String, _ category: CategoryID?) throws {
        let i = try #require(p.transactions.firstIndex { $0.id == id })
        p.transactions[i].userCategoryID = category
    }

    /// The Mac's bundle from the old group: holding a statement of its own, it merged `phoneBundle` at `syncedAt`, then
    /// made `edit` and uploaded at `editedAt`.
    func macBundle(after phoneBundle: DeviceSyncBundle, syncedAt: Date, editedAt: Date,
                   edit: (inout BackupPayload) throws -> Void = { _ in }) throws -> DeviceSyncBundle {
        let macOwn = BackupPayload(exportedAt: t0, items: [Item(id: "import:mac-1", institutionName: "Test Mac Statement")],
                                   accounts: [Account(id: "imported:mac-1", itemID: "import:mac-1", name: "Mac Statement",
                                                      kind: .depository)],
                                   transactions: [txn("t-mac", "imported:mac-1")], categories: Category.seed)
        var macState = DeviceSyncState(deviceID: "mac-1", role: .mac)
        DeviceSyncApply.observe(&macState, payload: macOwn, extras: [:], now: t0)
        let synced = DeviceSyncMerge.merge(local: SyncSide(payload: macOwn, state: macState, extras: [:]),
                                           remote: phoneBundle, now: syncedAt)
        var macPayload = synced.payload
        macState = synced.state
        try edit(&macPayload)
        DeviceSyncApply.observe(&macState, payload: macPayload, extras: synced.extras, now: editedAt)
        return DeviceSyncBundle.make(payload: macPayload, state: macState, extras: synced.extras, now: editedAt)
    }

    struct NotMerged: Error {}

    /// Merges the Mac's bundle into the restored iPhone, from `state`, as `DeviceSyncApply` does every merge.
    func mergeMac(_ macBundle: DeviceSyncBundle, into store: StoreActor,
                  state: DeviceSyncState) async throws -> (merged: DeviceSyncMerged, files: Files) {
        let files = Files(store: store)
        guard case .merged(let merged) = try await DeviceSyncApply.mergeAndApply(macBundle, state: state, io: files.io,
                                                                                now: t3)
        else { throw NotMerged() }
        return (merged, files)
    }

    /// The restored iPhone's first look at its store records no edit of its own: its stamps already match it.
    func expectFirstLookRecordsNothing(_ state: DeviceSyncState, store: StoreActor) async throws {
        var looked = state
        DeviceSyncApply.observe(&looked, payload: try await store.exportPayload(), extras: [:], now: t3)
        #expect(looked.stamps.stamps == state.stamps.stamps)
    }

    func category(_ p: BackupPayload, _ id: String) -> CategoryID? {
        p.transactions.first { $0.id == id }?.userCategoryID
    }

    /// The Mac's bundle from the old group, with a category it set after the old iPhone's last upload, merges into the
    /// restored iPhone as a normal first sync, from the state the restore starts it with. The banks stay linked
    /// through it.
    @Test func recoveryRestoreMergesMacBundleAsFirstSync() async throws {
        let w = try oldGroup()
        let phoneBundle = oldPhoneBundle(oldPhonePayload())
        // The Mac synced with the old iPhone, then recategorized t2 at t0 + 300.
        let mac = try macBundle(after: phoneBundle, syncedAt: t0 + 90, editedAt: t0 + 300) {
            try setCategory(&$0, "t2", .travel)
        }

        let store = try makeStore()
        let (_, bundle) = try await restore(w, try uploaded(w, bundle: phoneBundle, logins: [Self.loginA, Self.loginB]),
                                            vault: InMemoryVault(), store: store)
        let state = DeviceSyncRestore.initialState(fromMainBundle: bundle, now: t2)
        #expect(state.role == .phone && state.firstSyncAt == nil && state.peerDeviceID == nil)
        try await expectFirstLookRecordsNothing(state, store: store)

        let (merged, files) = try await mergeMac(mac, into: store, state: state)
        #expect(merged.isFirstSync)
        #expect(await files.undo != nil)

        let after = try await store.exportPayload()
        #expect(category(after, "t2") == .travel)
        #expect(after.transactions.first { $0.id == "t1" }?.note == "rent split")
        #expect(after.items.contains { $0.id == "import:mac-1" })
        let a = try item(after.items, "plaid-a")
        #expect(a.status == .ok && a.lastErrorCode == nil && a.transactionsCursor == "cursor-sealed-a")
        #expect(try item(after.items, "plaid-b").lastErrorCode == nil)
        // The iPhone still owns its banks; the Mac's statement stays the Mac's.
        let owned = DeviceSyncBundle.owned(items: after.items, state: merged.state)
        #expect(Set(owned.keys).isSuperset(of: ["plaid-a", "plaid-b"]))
        #expect(owned["import:mac-1"] == nil)
    }

    /// The main's newest edit and deletion, made after the Mac's last bundle, keep their stamps through the restore: the
    /// Mac's older copy, merged next as a first sync, brings back neither the old category nor the deleted rule.
    @Test func recoveryRestoreKeepsMainsNewerEditsAgainstOlderMacBundle() async throws {
        let w = try oldGroup()
        let p0 = oldPhonePayload()
        var phone = DeviceSyncState(deviceID: "phone-old", role: .phone)
        DeviceSyncApply.observe(&phone, payload: p0, extras: [:], now: t0)
        // The iPhone sets t2 to dining at t0 + 30 and uploads; the Mac merges that at t0 + 40 and uploads its own.
        var p1 = p0
        try setCategory(&p1, "t2", .dining)
        DeviceSyncApply.observe(&phone, payload: p1, extras: [:], now: t0 + 30)
        let first = DeviceSyncBundle.make(payload: p1, state: phone, extras: [:], now: t0 + 30)
        let mac = try macBundle(after: first, syncedAt: t0 + 40, editedAt: t0 + 40)
        // At t0 + 50 the iPhone moves t2 to travel and deletes the rule, uploads its last bundle, and is lost.
        var p2 = p1
        try setCategory(&p2, "t2", .travel)
        p2.rules = []
        DeviceSyncApply.observe(&phone, payload: p2, extras: [:], now: t0 + 50)
        let last = DeviceSyncBundle.make(payload: p2, state: phone, extras: [:], now: t0 + 50)

        let store = try makeStore()
        let (_, bundle) = try await restore(w, try uploaded(w, bundle: last, logins: [Self.loginA, Self.loginB]),
                                            vault: InMemoryVault(), store: store)
        let restored = try await store.exportPayload()
        #expect(category(restored, "t2") == .travel && restored.rules.isEmpty)

        let state = DeviceSyncRestore.initialState(fromMainBundle: bundle, now: t2)
        #expect(state.stamps.stamps[EditKeys.txnCategory("t2")]?.editedAt == t0 + 50)
        #expect(state.stamps.stamps[EditKeys.rule(Self.ruleID)]?.deleted == true)
        try await expectFirstLookRecordsNothing(state, store: store)

        let (merged, _) = try await mergeMac(mac, into: store, state: state)
        #expect(merged.isFirstSync)
        let after = try await store.exportPayload()
        #expect(category(after, "t2") == .travel)
        #expect(after.rules.isEmpty)
        #expect(after.items.contains { $0.id == "import:mac-1" })
    }

    /// A value the restored store holds without a stamp from the main (t4's category: the bank row carries it, but the
    /// bundle lost its edit) starts at the baseline, never "now", so the Mac's later edit of it still wins.
    @Test func recoveryRestoreValueWithoutAStampLosesToNewerMacEdit() async throws {
        let w = try oldGroup()
        var p = oldPhonePayload()
        try setCategory(&p, "t4", .shopping)
        var phoneBundle = oldPhoneBundle(p)
        phoneBundle.edits.removeAll { $0.key == EditKeys.txnCategory("t4") }
        let mac = try macBundle(after: phoneBundle, syncedAt: t0 + 90, editedAt: t0 + 300) {
            try setCategory(&$0, "t4", .fitness)
        }

        let store = try makeStore()
        let (_, bundle) = try await restore(w, try uploaded(w, bundle: phoneBundle, logins: [Self.loginA, Self.loginB]),
                                            vault: InMemoryVault(), store: store)
        #expect(category(try await store.exportPayload(), "t4") == .shopping)

        let state = DeviceSyncRestore.initialState(fromMainBundle: bundle, now: t2)
        let stamp = try #require(state.stamps.stamps[EditKeys.txnCategory("t4")])
        #expect(stamp.isBaseline && !stamp.deleted)
        try await expectFirstLookRecordsNothing(state, store: store)

        _ = try await mergeMac(mac, into: store, state: state)
        #expect(category(try await store.exportPayload(), "t4") == .fitness)
    }

    /// The roster is read only with the old main's signature: a record re-signed by anyone else is `.forged`, even
    /// though its roster opens with the recovered key. A record of another epoch than the seals' (one of the two not
    /// saved yet) is `.stale`, its own sentence (final review, I4), never "That key doesn't match".
    @Test func rosterNeedsTheOldMainsSignature() throws {
        let w = try oldGroup()
        let recovered = try SyncRecoverySeal.open(try SyncRecoverySeal.seal(w.group, macKey: w.key.macKey()), key: w.key)
        let members = try DeviceSyncRestore.roster(epochPayload: w.record.encoded(), recovered: recovered)
        #expect(members == w.group.members)

        let r = w.record
        let forger = try MainSigner.make()
        let forged = try EpochRecord(kind: .members, groupID: r.groupID, epoch: r.epoch, mainID: r.mainID,
                                     createdAt: r.createdAt, roster: r.roster, seals: r.seals, signer: forger)
        #expect(try forged.roster(syncKey: recovered.syncKey).members == w.group.members)
        #expect(throws: DeviceSyncError.forged) {
            try DeviceSyncRestore.roster(epochPayload: forged.encoded(), recovered: recovered)
        }

        // Signed by the old main, but a later epoch than the seals (their new copy not saved yet): `.stale`.
        let (laterGroup, later) = try w.group.rekeyed(recoveryKey: try w.key.publicKey(), signer: w.signer, now: t1)
        #expect(throws: DeviceSyncError.stale) {
            try DeviceSyncRestore.roster(epochPayload: later.encoded(), recovered: recovered)
        }
        // And the other way: seals of a later epoch than the record (its new copy not saved yet): `.stale` too.
        let recoveredLater = try SyncRecoverySeal.open(try SyncRecoverySeal.seal(laterGroup, macKey: w.key.macKey()),
                                                       key: w.key)
        #expect(throws: DeviceSyncError.stale) {
            try DeviceSyncRestore.roster(epochPayload: w.record.encoded(), recovered: recoveredLater)
        }
        #expect(try DeviceSyncRestore.roster(epochPayload: later.encoded(), recovered: recoveredLater)
            == laterGroup.members)
        // A close has no roster.
        let closed = try w.group.closing(signer: w.signer, now: t1)
        #expect(throws: DeviceSyncError.groupClosed) {
            try DeviceSyncRestore.roster(epochPayload: closed.encoded(), recovered: recovered)
        }
    }

    /// Final review, I4: what iCloud confirmed of the recovery seals (the row's "On" rather than "not saved to iCloud
    /// yet") is kept in the state file, through a start-over (the group outlives it), and an older file without it loads
    /// as nothing confirmed.
    @Test func confirmedSealsAreKeptInTheState() throws {
        var state = DeviceSyncState(deviceID: String(repeating: "e", count: 32), role: .phone)
        #expect(state.recoverySealsSaved == nil)
        state.recoverySealsSaved = Self.groupA + "-3"
        let read = try JSONDecoder().decode(DeviceSyncState.self, from: try JSONEncoder().encode(state))
        #expect(read.recoverySealsSaved == Self.groupA + "-3")
        #expect(state.startingOver().recoverySealsSaved == Self.groupA + "-3")

        var json = try #require(try JSONSerialization.jsonObject(with: try JSONEncoder().encode(state)) as? [String: Any])
        json["recoverySealsSaved"] = nil
        let older = try JSONDecoder().decode(DeviceSyncState.self, from: try JSONSerialization.data(withJSONObject: json))
        #expect(older.recoverySealsSaved == nil && older.deviceID == state.deviceID)
    }

    static let groupA = String(repeating: "a", count: 32)
    static let groupB = String(repeating: "b", count: 32)
    static let groupC = String(repeating: "c", count: 32)
    static let deviceOne = String(repeating: "1", count: 32)

    @Test func unreadableOldGroupIsOfferedForDeletion() {
        let a = Self.groupA, b = Self.groupB, c = Self.groupC, d = Self.deviceOne
        let pieces: [ICloudPiece2] = [
            .manifest(group: a, device: d, payload: Data([1])), .chunk(group: a, device: d, index: 0, payload: Data([2])),
            .epoch(group: a, payload: Data([3])), .recovery(group: a, payload: Data([4])),
            .recoveryBanks(group: a, payload: Data([5])),
            .manifest(group: b, device: d, payload: Data([6])), .chunk(group: b, device: d, index: 0, payload: Data([7])),
            .chunk(group: b, device: d, index: 1, payload: Data([8])),
            .epoch(group: c, payload: Data([9])),
            .legacy(recordName: "SyncManifest-old"),
        ]
        let current = Data(repeating: 0xAA, count: 16)
        let names = pieces.map(\.recordName)
        #expect(DeviceSyncRestore.unreadableGroups(among: names, current: current) == [b])
        #expect(DeviceSyncRestore.unreadableGroups(among: names, current: nil) == [a, b])
        #expect(DeviceSyncRestore.unreadableGroups(among: [String](), current: current) == [])
    }

    @Test func recoveryRestoreDeletesOnlyByGroupID() {
        let a = Self.groupA, b = Self.groupB, d = Self.deviceOne
        let ofB = [ICloudRecords2.manifestName(group: b, device: d), ICloudRecords2.chunkName(group: b, device: d, index: 0),
                   ICloudRecords2.chunkName(group: b, device: d, index: 1), "e2-" + b, "r2-" + b, "rb2-" + b]
        let ofA = [ICloudRecords2.manifestName(group: a, device: d), ICloudRecords2.chunkName(group: a, device: d, index: 0),
                   "e2-" + a, "r2-" + a, "rb2-" + a,
                   // A's records from a device whose ID reads like B's group: never matched by containing it.
                   ICloudRecords2.manifestName(group: a, device: b), ICloudRecords2.chunkName(group: a, device: b, index: 0)]
        let others = ["m2-" + b, "SyncManifest-" + b, "e2-" + b + "0"]
        let names = (ofA + ofB + others).shuffled()
        #expect(Set(ICloudRecords2.recordNames(ofGroup: b, among: names)) == Set(ofB))
        #expect(ICloudRecords2.recordNames(ofGroup: b, among: names).count == ofB.count)
    }

    // MARK: Task 16

    /// With no other member to merge, the old main's shared settings and extras folders still come back: they're read
    /// from its bundle, and once written they keep the main's stamps, so the first look records no edit of its own.
    @Test func mainsSettingsAndFoldersComeBackWhenAlone() throws {
        let payload = oldPhonePayload()
        let extras: [String: Data] = ["setting/compare.monthsBack": Data("6".utf8), "dismissed/rule-1": Data([1]),
                                      "placelist/coffee": Data([2, 3]), "importformat/template/t": Data([4]),
                                      "setting/compare.monthsBackX": Data([9])]
        var state = DeviceSyncState(deviceID: "phone-old", role: .phone)
        DeviceSyncApply.observe(&state, payload: payload, extras: extras, now: t0)
        let bundle = DeviceSyncBundle.make(payload: payload, state: state, extras: extras, now: t1)

        let back = DeviceSyncRestore.extras(fromMainBundle: bundle, now: t2)
        var travelling = extras
        travelling["setting/compare.monthsBackX"] = nil
        #expect(back == travelling)

        let restored = DeviceSyncRestore.initialState(fromMainBundle: bundle, now: t2, extras: back)
        var imported = DeviceSyncRestore.payload(fromMainBundle: bundle, now: t2)
        if imported.categories.isEmpty { imported.categories = Category.seed }
        var looked = restored
        DeviceSyncApply.observe(&looked, payload: imported, extras: back, now: t3)
        #expect(looked.stamps.stamps == restored.stamps.stamps)
        for key in back.keys { #expect(restored.stamps.stamps[key]?.editedAt == state.stamps.stamps[key]?.editedAt) }

        // Not written: no stamp for them, as before.
        let without = DeviceSyncRestore.initialState(fromMainBundle: bundle, now: t2)
        for key in back.keys { #expect(without.stamps.stamps[key] == nil) }
    }

    /// The import reports how far it got: from 0, never backwards, short of 1 until the save went through, then 1.
    @Test func restoreImportReportsProgress() async throws {
        var payload = oldPhonePayload()
        payload.transactions += (0..<5_000).map { txn("bulk-\($0)", "acct-a") }
        let store = try makeStore()
        let seen = OSAllocatedUnfairLock(initialState: [Double]())
        try await store.importPayload(payload, keepingLinked: [:]) { p in seen.withLock { $0.append(p) } }
        let values = seen.withLock { $0 }
        #expect(values.first == 0 && values.last == 1)
        #expect(values.count >= 4)
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(values.dropLast().allSatisfy { $0 <= 0.95 })
        #expect(try await store.exportPayload().transactions.count == payload.transactions.count)
    }

    /// The "epoch record seen" memory is read leniently (older state files have none), survives a save, and goes with
    /// a start-over.
    @Test func epochMemoryIsLenientAndGoesWithAStartOver() throws {
        var state = DeviceSyncState(deviceID: "phone-1", role: .phone)
        #expect(state.epochSeenIn == nil)
        let old = try JSONEncoder().encode(state)
        #expect(try JSONDecoder().decode(DeviceSyncState.self, from: old).epochSeenIn == nil)
        state.epochSeenIn = String(repeating: "c", count: 32)
        let saved = try JSONDecoder().decode(DeviceSyncState.self, from: try JSONEncoder().encode(state))
        #expect(saved.epochSeenIn == state.epochSeenIn)
        #expect(state.startingOver().epochSeenIn == nil)
    }
}
