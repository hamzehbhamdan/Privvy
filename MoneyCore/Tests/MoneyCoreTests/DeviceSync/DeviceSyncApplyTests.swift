import Foundation
import Testing
@testable import MoneyCore

/// The merge-and-apply sequence with its reads and writes faked, so it can be cut short at any step, as if the app was
/// killed there, and then run again as it would be on the next launch.
@Suite struct DeviceSyncApplyTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let t1 = DeviceSyncApplyTests.t0.addingTimeInterval(1_000)
    let t2 = DeviceSyncApplyTests.t0.addingTimeInterval(2_000)
    let t3 = DeviceSyncApplyTests.t0.addingTimeInterval(3_000)
    let t4 = DeviceSyncApplyTests.t0.addingTimeInterval(4_000)

    static let monthsBack = "setting/compare.monthsBack"

    // MARK: Fixtures

    func txn(_ id: String, _ account: String, note: String? = nil) -> Transaction {
        Transaction(id: id, accountID: account, day: DayKey(2026, 12, 1), amountCents: 450, name: "Coffee Shop", note: note)
    }

    /// The iPhone's bank, as the iPhone holds it.
    func phonePayload(note: String) -> BackupPayload {
        BackupPayload(exportedAt: Self.t0, items: [Item(id: "plaid-a", institutionName: "Test Bank")],
                      accounts: [Account(id: "acct-a", itemID: "plaid-a", name: "Checking", kind: .depository)],
                      transactions: [txn("t1", "acct-a", note: note), txn("t2", "acct-a")])
    }

    /// The Mac before its first sync: the same bank restored from a backup, with its own note on t1, and a statement
    /// it imported.
    func macPayload() -> BackupPayload {
        BackupPayload(exportedAt: Self.t0,
                      items: [Item(id: "plaid-a", institutionName: "Test Bank"), Item(id: "import:mac-1", institutionName: "Test Import")],
                      accounts: [Account(id: "acct-a", itemID: "plaid-a", name: "Checking", kind: .depository),
                                 Account(id: "imported:mac-1", itemID: "import:mac-1", name: "Imported Checking", kind: .depository)],
                      transactions: [txn("t1", "acct-a", note: "mac note"), txn("t2", "acct-a"), txn("t-mac", "imported:mac-1")])
    }

    func phoneBundle(_ payload: BackupPayload, state: inout DeviceSyncState, extras: [String: Data], now: Date) -> DeviceSyncBundle {
        DeviceSyncApply.observe(&state, payload: payload, extras: extras, now: now)
        return DeviceSyncBundle.make(payload: payload, state: state, extras: extras, now: now)
    }

    func note(_ p: BackupPayload, _ id: String) -> String? { p.transactions.first { $0.id == id }?.note }

    /// Stamps the Mac made for edits of its own after the baseline. The Mac edits nothing in these tests, so any such
    /// stamp is a merged value mistaken for a local edit.
    func macEditStamps(_ s: DeviceSyncState) -> [String] {
        s.stamps.stamps.filter { $0.value.deviceID == "mac-1" && !$0.value.isBaseline }.map(\.key).sorted()
    }

    // MARK: Interrupted at each step

    enum Stop: String, CaseIterable, Sendable {
        case never, saveUndo, saveJournal, writeStore, saveState, writeExtrasHalfway, writeExtras, deleteJournal
    }

    @Test(arguments: Stop.allCases)
    func interruptedApplyKeepsTheUndoCopyAndHonestStamps(_ stop: Stop) async throws {
        // The Mac has sent its own bundle already, so its state holds stamps for what it had.
        let macExtras = ["dismissed/rule-x": Data("true".utf8)]
        var macState = DeviceSyncState(deviceID: "mac-1", role: .mac)
        DeviceSyncApply.observe(&macState, payload: macPayload(), extras: macExtras, now: Self.t0)
        let mac = FakeDevice(store: macPayload(), extras: macExtras, state: macState)
        var phoneState = DeviceSyncState(deviceID: "phone-1", role: .phone)
        // Two values change, so a write cut short halfway lands one of them.
        let phoneExtras = [Self.monthsBack: Data("6".utf8), "dismissed/rule-y": Data("true".utf8)]
        let first = phoneBundle(phonePayload(note: "phone note"), state: &phoneState, extras: phoneExtras, now: Self.t0)

        // The Mac's first merge, cut short at `stop`.
        await mac.stop(at: stop)
        let firstRun: DeviceSyncApplyResult?
        do {
            firstRun = try await DeviceSyncApply.mergeAndApply(first, state: await mac.savedState, io: mac.io, now: t1)
        } catch is FakeDevice.Crash {
            firstRun = nil
        }
        #expect((firstRun == nil) == (stop != .never))

        // Next launch: the iPhone has edited t1 since, after the Mac's first try but before its next one.
        await mac.relaunch()
        let second = phoneBundle(phonePayload(note: "phone newer"), state: &phoneState, extras: phoneExtras, now: t2)
        let result = try await DeviceSyncApply.mergeAndApply(second, state: await mac.savedState, io: mac.io, now: t3)
        guard case .merged(let merged) = result else {
            Issue.record("the second merge didn't apply")
            return
        }

        // The undo copy is the Mac's data from before any merge.
        let undo = try #require(await mac.undo)
        #expect(note(undo.payload, "t1") == "mac note")
        #expect(undo.payload.items.map(\.id).sorted() == ["import:mac-1", "plaid-a"])
        #expect(undo.state.firstSyncAt == nil)

        // The iPhone's newer edit wins: no merged value was stamped as a Mac edit.
        let store = await mac.store
        #expect(note(store, "t1") == "phone newer")
        #expect(macEditStamps(merged.state) == [])
        #expect(macEditStamps(await mac.savedState) == [])
        #expect(await mac.extras[Self.monthsBack] == Data("6".utf8))
        #expect(await mac.extras["dismissed/rule-x"] == Data("true".utf8))
        #expect(await mac.extras["dismissed/rule-y"] == Data("true".utf8))
        #expect(store.items.contains { $0.id == "import:mac-1" })

        // Everything is saved and settled: nothing left to recover, and looking again finds no edits.
        #expect(await mac.journal == nil)
        let saved = await mac.savedState
        #expect(saved.firstSyncAt != nil)
        #expect(saved.receivedItemIDs.contains("plaid-a"))
        #expect(saved.peerDeviceID == "phone-1")
        var again = saved
        DeviceSyncApply.observe(&again, payload: store, extras: await mac.extras, now: t4)
        #expect(again.stamps.stamps == saved.stamps.stamps)
    }

    /// Recovery is safe to run twice: a launch cut short during recovery itself changes nothing the next one does.
    @Test func recoveryIsSafeToRepeat() async throws {
        let mac = FakeDevice(store: macPayload(), extras: [:], state: DeviceSyncState(deviceID: "mac-1", role: .mac))
        var phoneState = DeviceSyncState(deviceID: "phone-1", role: .phone)
        let bundle = phoneBundle(phonePayload(note: "phone note"), state: &phoneState,
                                 extras: [Self.monthsBack: Data("6".utf8)], now: Self.t0)
        await mac.stop(at: .saveState)
        _ = try? await DeviceSyncApply.mergeAndApply(bundle, state: await mac.savedState, io: mac.io, now: t1)
        await mac.relaunch()

        let once = try await DeviceSyncApply.recover(await mac.savedState, io: mac.io)
        let twice = try await DeviceSyncApply.recover(once, io: mac.io)
        #expect(twice.stamps.stamps == once.stamps.stamps)
        #expect(once.firstSyncAt != nil)
        #expect(macEditStamps(once) == [])
        #expect(await mac.journal == nil)
    }

    // MARK: Deciding whether the store was written

    /// The Mac after a finished first sync with the iPhone, and the iPhone's next bundle, which carries only a new bank
    /// row: no item comes or goes and no stamped value changes, so only the store's contents can tell the two sides of
    /// the journal apart.
    func syncedPair() async throws -> (mac: FakeDevice, next: DeviceSyncBundle) {
        let mac = FakeDevice(store: macPayload(), extras: [:], state: DeviceSyncState(deviceID: "mac-1", role: .mac))
        var phoneState = DeviceSyncState(deviceID: "phone-1", role: .phone)
        let first = phoneBundle(phonePayload(note: "phone note"), state: &phoneState, extras: [:], now: Self.t0)
        _ = try await DeviceSyncApply.mergeAndApply(first, state: await mac.savedState, io: mac.io, now: t1)
        var more = phonePayload(note: "phone note")
        more.transactions.append(txn("t3", "acct-a"))
        return (mac, phoneBundle(more, state: &phoneState, extras: [:], now: t2))
    }

    /// A journal is settled by what the store holds: the merged data means written, the data from before means not.
    @Test(arguments: [Stop.writeStore, Stop.saveState])
    func recoveryReadsTheStoreWhenItMatchesEitherSide(_ stop: Stop) async throws {
        let (mac, next) = try await syncedPair()
        await mac.stop(at: stop)
        _ = try? await DeviceSyncApply.mergeAndApply(next, state: await mac.savedState, io: mac.io, now: t3)
        await mac.relaunch()

        let written = stop == .saveState
        #expect(await mac.store.transactions.contains { $0.id == "t3" } == written)
        let recovered = try await DeviceSyncApply.recover(await mac.savedState, io: mac.io)
        #expect(recovered.lastSyncAt == (written ? t3 : t1))
        #expect(await mac.journal == nil)
    }

    /// When the store matches neither side (an edit landed since) and nothing else tells them apart, the merge counts
    /// as not written: the next cycle simply merges again.
    @Test func recoveryCountsATieAsNotWritten() async throws {
        let (mac, next) = try await syncedPair()
        await mac.stop(at: .saveState)
        _ = try? await DeviceSyncApply.mergeAndApply(next, state: await mac.savedState, io: mac.io, now: t3)
        await mac.relaunch()
        let journal = try #require(await mac.journal)

        var edited = await mac.store
        edited.transactions[edited.transactions.firstIndex { $0.id == "t-mac" }!].note = "edited since"
        #expect(!DeviceSyncApply.storeWasWritten(journal, payload: edited))
        // Matching either side exactly decides it, whatever the vote would say.
        #expect(DeviceSyncApply.storeWasWritten(journal, payload: await mac.store))
        await mac.setStore(edited)
        let recovered = try await DeviceSyncApply.recover(await mac.savedState, io: mac.io)
        #expect(recovered.lastSyncAt == t1)

        // Merged again, the row arrives and the time moves.
        let again = try await DeviceSyncApply.mergeAndApply(next, state: recovered, io: mac.io, now: t4)
        guard case .merged = again else {
            Issue.record("the merge didn't run again")
            return
        }
        #expect(await mac.store.transactions.contains { $0.id == "t3" })
        #expect(await mac.savedState.lastSyncAt == t4)
    }

    // MARK: A folder this device can't read

    /// A damaged place-list file makes its folder unknown: nothing in it is stamped as deleted (its stamps are
    /// forgotten), nothing of it is sent, and nothing of the other device's is taken. Everything else still syncs. Once
    /// it can be read again, the other device's lists come back.
    @Test func unknownFolderIsNeitherDeletedNorAdded() {
        let coffee = "placelist/coffee", tea = "placelist/tea"
        var mac = DeviceSyncState(deviceID: "mac-1", role: .mac)
        DeviceSyncApply.observe(&mac, payload: macPayload(), extras: [coffee: Data("1".utf8), Self.monthsBack: Data("6".utf8)],
                                now: Self.t0)
        #expect(mac.stamps.stamps[coffee] != nil)

        // The file is damaged: its lists are unknown, and a setting changes.
        let now = [Self.monthsBack: Data("12".utf8)]
        DeviceSyncApply.observe(&mac, payload: macPayload(), extras: now, unknownFolders: ["placelist/"], now: t1)
        #expect(!mac.stamps.stamps.contains { $0.key.hasPrefix("placelist/") })
        #expect(!mac.stamps.stamps.values.contains { $0.deleted })
        #expect(mac.stamps.stamps[Self.monthsBack]?.editedAt == t1)
        let sent = DeviceSyncBundle.make(payload: macPayload(), state: mac, extras: now, now: t1)
        #expect(!sent.edits.contains { $0.key.hasPrefix("placelist/") })
        #expect(sent.edits.contains { $0.key == Self.monthsBack })

        // Nothing comes in while it's unknown.
        var phone = DeviceSyncState(deviceID: "phone-1", role: .phone)
        let remote = phoneBundle(phonePayload(note: "phone note"), state: &phone,
                                 extras: [coffee: Data("1".utf8), tea: Data("2".utf8)], now: t2)
        let closed = DeviceSyncMerge.merge(local: SyncSide(payload: macPayload(), state: mac, extras: now,
                                                           unknownFolders: ["placelist/"]), remote: remote, now: t3)
        #expect(!closed.extras.keys.contains { $0.hasPrefix("placelist/") })
        #expect(!closed.state.stamps.stamps.keys.contains { $0.hasPrefix("placelist/") })

        // Readable again (the person reviewed a list): theirs come back, and nothing here was deleted.
        var mine = now
        mine["placelist/mine"] = Data("3".utf8)
        DeviceSyncApply.observe(&mac, payload: macPayload(), extras: mine, now: t3)
        let open = DeviceSyncMerge.merge(local: SyncSide(payload: macPayload(), state: mac, extras: mine), remote: remote, now: t4)
        #expect(open.extras[coffee] == Data("1".utf8) && open.extras[tea] == Data("2".utf8))
        #expect(open.extras["placelist/mine"] == Data("3".utf8))
    }

    /// The apply passes the unknown folder through: the cycle goes on, the other extras sync, and the folder's keys
    /// are neither stamped as deleted nor written.
    @Test func applyWithAnUnknownFolderSyncsTheRest() async throws {
        var macState = DeviceSyncState(deviceID: "mac-1", role: .mac)
        let lists = ["placelist/coffee": Data("1".utf8)]
        DeviceSyncApply.observe(&macState, payload: macPayload(), extras: lists, now: Self.t0)
        let mac = FakeDevice(store: macPayload(), extras: [:], state: macState)
        await mac.setUnknownFolders(["placelist/"])
        var phone = DeviceSyncState(deviceID: "phone-1", role: .phone)
        let bundle = phoneBundle(phonePayload(note: "phone note"), state: &phone,
                                 extras: [Self.monthsBack: Data("6".utf8), "placelist/tea": Data("2".utf8)], now: t1)

        let result = try await DeviceSyncApply.mergeAndApply(bundle, state: await mac.savedState, io: mac.io, now: t2)
        guard case .merged = result else {
            Issue.record("expected a merge")
            return
        }
        #expect(await mac.extras == [Self.monthsBack: Data("6".utf8)])
        let saved = await mac.savedState
        #expect(!saved.stamps.stamps.keys.contains { $0.hasPrefix("placelist/") })
        let out = DeviceSyncBundle.make(payload: await mac.store, state: saved, extras: await mac.extras, now: t3)
        #expect(!out.edits.contains { $0.key.hasPrefix("placelist/") })
    }

    // MARK: The undo copy

    /// Before the first sync finishes, a copy from this session that's already there is kept: it's the only one from
    /// before any merge. (One from before a start-over, another session, is replaced: see
    /// `DeviceSyncRebindTests.differentIPhoneOverNearbyStartsOverOnceOnEachSide`.)
    @Test func undoCopyIsNeverOverwrittenBeforeTheFirstSync() async throws {
        let macState = DeviceSyncState(deviceID: "mac-1", role: .mac)
        let earlier = UndoCopy(payload: macPayload(), extras: [:], state: macState, savedAt: Self.t0)
        var edited = macPayload()
        edited.transactions[0].note = "edited since"
        let mac = FakeDevice(store: edited, extras: [:], state: macState)
        await mac.setUndo(earlier)
        var phoneState = DeviceSyncState(deviceID: "phone-1", role: .phone)
        let bundle = phoneBundle(phonePayload(note: "phone note"), state: &phoneState, extras: [:], now: Self.t0)

        _ = try await DeviceSyncApply.mergeAndApply(bundle, state: await mac.savedState, io: mac.io, now: t1)
        let undo = try #require(await mac.undo)
        #expect(undo.savedAt == Self.t0)
        #expect(note(undo.payload, "t1") == "mac note")
        #expect(await mac.undoSaves == 0)
    }

    /// A merge whose write is refused (something was saved meanwhile) leaves nothing behind: no journal and no undo copy
    /// of its own, so the retry copies the data as it is then.
    @Test func refusedWriteLeavesNothingBehind() async throws {
        let mac = FakeDevice(store: macPayload(), extras: [:], state: DeviceSyncState(deviceID: "mac-1", role: .mac))
        await mac.saveLandsBeforeTheNextWrite()
        var phoneState = DeviceSyncState(deviceID: "phone-1", role: .phone)
        let bundle = phoneBundle(phonePayload(note: "phone note"), state: &phoneState, extras: [:], now: Self.t0)

        let result = try await DeviceSyncApply.mergeAndApply(bundle, state: await mac.savedState, io: mac.io, now: t1)
        guard case .retry = result else {
            Issue.record("a refused write must ask for a retry")
            return
        }
        #expect(await mac.journal == nil)
        #expect(await mac.undo == nil)
        #expect(await mac.savedState.firstSyncAt == nil)
    }

    /// A Mac that synced with one iPhone meets another, whether its state doesn't name the first (an older state) or
    /// still binds it (a path the app's gates block): never a silent rebind. Its records start over, so it's a first
    /// sync with an undo copy of the Mac's data as it is now, and the new iPhone is bound. (A new code that remembers
    /// the iPhone it let go: `DeviceSyncRebindTests`.)
    @Test func bindingADifferentPeerStartsAFreshFirstSync() async throws {
        let mac = FakeDevice(store: macPayload(), extras: [:], state: DeviceSyncState(deviceID: "mac-1", role: .mac))
        var phoneA = DeviceSyncState(deviceID: "phone-1", role: .phone)
        let fromA = phoneBundle(phonePayload(note: "phone note"), state: &phoneA, extras: [:], now: Self.t0)
        guard case .merged(let first) = try await DeviceSyncApply.mergeAndApply(fromA, state: await mac.savedState,
                                                                               io: mac.io, now: t1) else {
            Issue.record("expected the first merge")
            return
        }
        #expect(first.isFirstSync)

        // The same iPhone again: the relationship carries on.
        var bound = await mac.savedState
        guard case .merged(let again) = try await DeviceSyncApply.mergeAndApply(fromA, state: bound, io: mac.io, now: t2) else {
            Issue.record("expected a merge")
            return
        }
        #expect(!again.isFirstSync)
        #expect(await mac.undoSaves == 1)

        // Another iPhone, while the Mac still holds what it synced: whether the binding was let go or not.
        for peer in [nil, "phone-1"] as [String?] {
            bound = await mac.savedState
            bound.peerDeviceID = peer
            let before = await mac.store
            var phoneB = DeviceSyncState(deviceID: "phone-2", role: .phone)
            let fromB = phoneBundle(phonePayload(note: "other phone \(peer ?? "let go")"), state: &phoneB, extras: [:],
                                    now: t3)
            guard case .merged(let rebind) = try await DeviceSyncApply.mergeAndApply(fromB, state: bound, io: mac.io,
                                                                                    now: t4) else {
                Issue.record("expected a merge")
                return
            }
            #expect(rebind.isFirstSync)
            #expect(rebind.state.peerDeviceID == "phone-2")
            #expect(rebind.state.firstSyncAt == t4)
            // Its undo copy is the Mac as it was just before, not the one from before phone-1.
            let undo = try #require(await mac.undo)
            #expect(undo.savedAt == t4)
            #expect(undo.state.firstSyncAt == nil)
            #expect(note(undo.payload, "t1") == note(before, "t1"))
            #expect(note(await mac.store, "t1") == "other phone \(peer ?? "let go")")
        }
        #expect(await mac.undoSaves == 3)
    }

    /// The copy is made just before the first merge even when that merge changes nothing here (the spec's "just before
    /// its first merge"): what the other device sends after it is part of the first sync too, and Undo takes it back.
    @Test func firstSyncThatChangesNothingHereStillKeepsACopy() async throws {
        let same = phonePayload(note: "phone note")
        let mac = FakeDevice(store: same, extras: [:], state: DeviceSyncState(deviceID: "mac-1", role: .mac))
        var phoneState = DeviceSyncState(deviceID: "phone-1", role: .phone)
        let bundle = phoneBundle(same, state: &phoneState, extras: [:], now: Self.t0)

        guard case .merged(let merged) = try await DeviceSyncApply.mergeAndApply(bundle, state: await mac.savedState,
                                                                                io: mac.io, now: t1) else {
            Issue.record("expected a merge")
            return
        }
        #expect(merged.isFirstSync)
        #expect(!merged.changed)
        #expect(await mac.storeWrites == 0)
        let undo = try #require(await mac.undo)
        #expect(undo.savedAt == t1)
        #expect(undo.state.firstSyncAt == nil)
        #expect(await mac.savedState.firstSyncAt == t1)

        // The next merge isn't a first sync: the copy stays as it was.
        _ = try await DeviceSyncApply.mergeAndApply(bundle, state: await mac.savedState, io: mac.io, now: t2)
        #expect(await mac.undoSaves == 1)
        #expect(await mac.undo?.savedAt == t1)
    }

    /// An unchanged merge saves the state (binding and time) and touches nothing else.
    @Test func unchangedMergeOnlySavesTheState() async throws {
        let mac = FakeDevice(store: phonePayload(note: "phone note"), extras: [:],
                             state: DeviceSyncState(deviceID: "mac-1", role: .mac))
        let empty = DeviceSyncBundle(deviceID: "phone-1", role: .phone, createdAt: Self.t0, owned: [:], bank: BankData(),
                                     edits: [], removals: [])
        let result = try await DeviceSyncApply.mergeAndApply(empty, state: await mac.savedState, io: mac.io, now: t1)
        guard case .merged(let merged) = result else {
            Issue.record("expected a merge")
            return
        }
        #expect(!merged.changed)
        #expect(await mac.storeWrites == 0)
        #expect(await mac.undo == nil)
        #expect(await mac.savedState.peerDeviceID == "phone-1")
        #expect(await mac.savedState.lastSyncAt == t1)
    }
}

// MARK: - A device with fake storage

/// One device's store, extras and sync files in memory. `stop(at:)` makes the next write of that kind "kill the app":
/// it doesn't happen, and nothing after it does either, until `relaunch()`.
actor FakeDevice {
    struct Crash: Error {}
    struct WriteFailed: Error {}

    private(set) var store: BackupPayload
    private(set) var extras: [String: Data]
    private(set) var savedState: DeviceSyncState
    private(set) var undo: UndoCopy?
    private(set) var journal: DeviceSyncJournal?
    private(set) var undoSaves = 0
    private(set) var storeWrites = 0
    private var saves: UInt64 = 0
    private var stopAt: DeviceSyncApplyTests.Stop = .never
    private var dead = false
    private var saveBeforeNextWrite = false
    private var failNextWrite = false
    private var unknownFolders: Set<String> = []
    /// Folders whose files can't be opened just now (a locked iPhone): their values aren't read at all.
    private var lockedFolders: Set<String> = []

    init(store: BackupPayload, extras: [String: Data], state: DeviceSyncState) {
        self.store = store
        self.extras = extras
        self.savedState = state
    }

    func stop(at step: DeviceSyncApplyTests.Stop) { stopAt = step }
    func relaunch() { dead = false; stopAt = .never }
    func setUndo(_ c: UndoCopy) { undo = c }
    func saveLandsBeforeTheNextWrite() { saveBeforeNextWrite = true }
    /// The next store write fails (the app carries on): the merge is rolled back.
    func writeFailsNextTime() { failNextWrite = true }

    private func alive() throws { if dead { throw Crash() } }

    private func step(_ s: DeviceSyncApplyTests.Stop) throws {
        try alive()
        if stopAt == s { dead = true; throw Crash() }
    }

    func exportStore() throws -> (BackupPayload, UInt64) {
        try alive()
        return (store, saves)
    }

    func writeStore(_ p: BackupPayload, _ mark: UInt64) throws -> Bool {
        try step(.writeStore)
        if failNextWrite { failNextWrite = false; throw WriteFailed() }
        if saveBeforeNextWrite { saveBeforeNextWrite = false; saves += 1 }
        guard mark == saves else { return false }
        store = p
        saves += 1
        storeWrites += 1
        return true
    }

    func readExtras() throws -> SyncExtras {
        try alive()
        let readable = extras.filter { !DeviceSyncApply.isIn(lockedFolders, $0.key) }
        return SyncExtras(readable, unknownFolders: unknownFolders, lockedFolders: lockedFolders)
    }

    func setStore(_ p: BackupPayload) { store = p; saves += 1 }
    func setUnknownFolders(_ f: Set<String>) { unknownFolders = f }
    func setLockedFolders(_ f: Set<String>) { lockedFolders = f }

    func writeExtras(_ written: SyncExtras) throws {
        try alive()
        // What's in a folder named unknown stays as it is.
        var e = written.values.filter { !DeviceSyncApply.isIn(written.unknownFolders, $0.key) }
        for (key, value) in extras where DeviceSyncApply.isIn(written.unknownFolders, key) { e[key] = value }
        if stopAt == .writeExtrasHalfway {
            // One value lands, then the app is gone.
            let changed = Set(e.keys).union(extras.keys).filter { e[$0] != extras[$0] }.sorted()
            if let key = changed.first { extras[key] = e[key] }
            dead = true
            throw Crash()
        }
        try step(.writeExtras)
        extras = e
    }

    func saveState(_ s: DeviceSyncState) throws {
        try step(.saveState)
        savedState = s
    }

    func undoExists() -> Bool { undo != nil }

    func loadUndo() -> UndoCopy? { dead ? nil : undo }

    func saveUndo(_ c: UndoCopy) throws {
        try step(.saveUndo)
        undo = c
        undoSaves += 1
    }

    func deleteUndo() {
        guard !dead else { return }
        undo = nil
    }

    func readJournal() throws -> DeviceSyncJournal? {
        try alive()
        return journal
    }

    func saveJournal(_ j: DeviceSyncJournal) throws {
        try step(.saveJournal)
        journal = j
    }

    func deleteJournal() throws {
        try step(.deleteJournal)
        journal = nil
    }

    nonisolated var io: DeviceSyncIO {
        DeviceSyncIO(
            exportStore: { try await self.exportStore() },
            writeStore: { try await self.writeStore($0, $1) },
            readExtras: { try await self.readExtras() },
            writeExtras: { try await self.writeExtras($0) },
            saveState: { try await self.saveState($0) },
            undoExists: { await self.undoExists() },
            loadUndo: { await self.loadUndo() },
            saveUndo: { try await self.saveUndo($0) },
            deleteUndo: { await self.deleteUndo() },
            readJournal: { try await self.readJournal() },
            saveJournal: { try await self.saveJournal($0) },
            deleteJournal: { try await self.deleteJournal() })
    }
}
