import Foundation
import Testing
@testable import MoneyCore

/// A Mac that shows a new pairing code (sync stopped working, or it moved from iCloud to Nearby) and the iPhone that
/// scans it, through the real prepare and merge on two in-memory devices. The same iPhone carries on where they were,
/// with nothing waiting lost; a different one gets a fresh first sync. Never a silent rebind, and never a lopsided
/// start-over.
@Suite struct DeviceSyncRebindTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ seconds: TimeInterval) -> Date { Self.t0.addingTimeInterval(seconds) }

    // MARK: Fixtures

    func statement(_ id: String, rows: [String]) -> BackupPayload {
        let item = Item(id: "import:\(id)", institutionName: "Test Import \(id)")
        let account = Account(id: "imported:\(id)", itemID: item.id, name: "Imported \(id)", kind: .depository)
        let txns = rows.map { Transaction(id: $0, accountID: account.id, day: DayKey(2026, 12, 1), amountCents: 1_250, name: "Test Grocer") }
        return BackupPayload(exportedAt: Self.t0, items: [item], accounts: [account], transactions: txns)
    }

    func bank(_ id: String, account: String, rows: [String]) -> BackupPayload {
        let item = Item(id: id, institutionName: "Test Bank")
        let acct = Account(id: account, itemID: id, name: "Test Checking", kind: .depository)
        let txns = rows.map { Transaction(id: $0, accountID: account, day: DayKey(2026, 12, 2), amountCents: 450, name: "Test Coffee") }
        return BackupPayload(exportedAt: Self.t0, items: [item], accounts: [acct], transactions: txns)
    }

    func joined(_ a: BackupPayload, _ b: BackupPayload) -> BackupPayload {
        var p = a
        p.items += b.items
        p.accounts += b.accounts
        p.transactions += b.transactions
        return p
    }

    /// A store as the app keeps one: with the built-in categories it seeds.
    func seeded(_ p: BackupPayload) -> BackupPayload {
        var p = p
        p.categories = Category.seed
        return p
    }

    func iPhone(_ id: String = "phone-1", bankID: String = "plaid-a", statementID: String = "phone-1") -> FakeDevice {
        FakeDevice(store: seeded(joined(bank(bankID, account: "acct-\(bankID)", rows: ["\(bankID)-t1", "\(bankID)-t2"]),
                                        statement(statementID, rows: ["\(statementID)-r1"]))),
                   extras: [:], state: DeviceSyncState(deviceID: id, role: .phone))
    }

    func mac() -> FakeDevice {
        FakeDevice(store: seeded(statement("mac-1", rows: ["mac-1-r1", "mac-1-r2"])), extras: [:],
                   state: DeviceSyncState(deviceID: "mac-1", role: .mac))
    }

    struct NotMerged: Error {}

    /// One way, as a cycle runs it: `from` makes its bundle and saves its state, `to` merges it.
    @discardableResult
    func send(_ from: FakeDevice, to: FakeDevice, now: Date) async throws -> DeviceSyncMerged {
        let prepared = try await DeviceSyncApply.prepare(await from.savedState, io: from.io, now: now)
        try await from.io.saveState(prepared.state)
        guard case .merged(let merged) = try await DeviceSyncApply.mergeAndApply(prepared.bundle, state: await to.savedState,
                                                                                io: to.io, now: now) else {
            throw NotMerged()
        }
        return merged
    }

    /// A statement deleted on `device`, as the app records it (the removal waits in its state until it's delivered).
    func remove(_ itemID: String, on device: FakeDevice, now: Date) async throws {
        var p = await device.store
        let accounts = Set(p.accounts.filter { $0.itemID == itemID }.map(\.id))
        p.items.removeAll { $0.id == itemID }
        p.accounts.removeAll { accounts.contains($0.id) }
        p.transactions.removeAll { accounts.contains($0.accountID) }
        await device.setStore(p)
        var s = await device.savedState
        s.recordRemoval(itemID: itemID, now: now)
        try await device.io.saveState(s)
    }

    /// The Mac shows a new pairing code.
    func newCode(on device: FakeDevice) async throws {
        var s = await device.savedState
        s.letPeerGo()
        try await device.io.saveState(s)
    }

    /// The same with sync off, as the app records it then: only a removal of what the device owns is kept.
    func removeWhileOff(_ itemID: String, on device: FakeDevice, now: Date) async throws {
        var p = await device.store
        let accounts = Set(p.accounts.filter { $0.itemID == itemID }.map(\.id))
        p.items.removeAll { $0.id == itemID }
        p.accounts.removeAll { accounts.contains($0.id) }
        p.transactions.removeAll { accounts.contains($0.accountID) }
        await device.setStore(p)
        var s = await device.savedState
        s.recordRemovalWhileOff(itemID: itemID, now: now)
        try await device.io.saveState(s)
    }

    /// One Nearby exchange in the order the app runs it: the iPhone makes its bundle; the Mac lets its hello in
    /// (`admit`, which decides the binding and any start-over) and makes its reply; only then does each merge the
    /// other's. Returns both merges and the Mac's reply.
    @discardableResult
    func exchange(_ phone: FakeDevice, _ mac: FakeDevice,
                  now: Date) async throws -> (mac: DeviceSyncMerged, phone: DeviceSyncMerged, reply: DeviceSyncBundle) {
        let fromPhone = try await DeviceSyncApply.prepare(await phone.savedState, io: phone.io, now: now)
        try await phone.io.saveState(fromPhone.state)
        let admitted = try await DeviceSyncApply.admit(fromPhone.bundle.deviceID, state: await mac.savedState, io: mac.io)
        let reply = try await DeviceSyncApply.prepare(admitted, io: mac.io, now: now)
        try await mac.io.saveState(reply.state)
        guard case .merged(let atPhone) = try await DeviceSyncApply.mergeAndApply(reply.bundle, state: await phone.savedState,
                                                                                 io: phone.io, now: now),
              case .merged(let atMac) = try await DeviceSyncApply.mergeAndApply(fromPhone.bundle, state: await mac.savedState,
                                                                               io: mac.io, now: now) else {
            throw NotMerged()
        }
        return (atMac, atPhone, reply.bundle)
    }

    func itemIDs(_ device: FakeDevice) async -> [String] { await device.store.items.map(\.id).sorted() }

    /// The same data as a synced write writes it, in any order.
    func sameData(_ a: FakeDevice, _ b: FakeDevice) async -> Bool {
        let x = DeviceSyncMerge.digest(await a.store), y = DeviceSyncMerge.digest(await b.store)
        return x != nil && x == y
    }

    /// Sync turned off (or unpaired, or the first sync undone), as the app does it (`resetState`): the records start
    /// over, keeping this device's own removals of what it owns, and the undo copy goes; the data stays.
    func turnOff(_ device: FakeDevice) async throws {
        let s = await device.savedState
        await device.io.deleteUndo()
        try await device.io.saveState(s.startingOver())
    }

    /// Pairing again after a start-over: the Mac shows a code, the same iPhone scans it, then three rounds with either
    /// device's bundle first. Returns how many merges on each side were a first sync.
    func pairAgain(_ phone: FakeDevice, _ mac: FakeDevice, iPhoneFirst: Bool,
                   from start: TimeInterval = 40) async throws -> (mac: Int, phone: Int) {
        try await newCode(on: mac)
        var atMac = 0, atPhone = 0
        for round in 0..<3 {
            let base = start + 20 * Double(round)
            if iPhoneFirst {
                if try await send(phone, to: mac, now: at(base)).isFirstSync { atMac += 1 }
                if try await send(mac, to: phone, now: at(base + 10)).isFirstSync { atPhone += 1 }
            } else {
                if try await send(mac, to: phone, now: at(base)).isFirstSync { atPhone += 1 }
                if try await send(phone, to: mac, now: at(base + 10)).isFirstSync { atMac += 1 }
            }
        }
        return (atMac, atPhone)
    }

    /// The first sync both ways.
    func pairForTheFirstTime(_ phone: FakeDevice, _ mac: FakeDevice) async throws {
        #expect(try await send(phone, to: mac, now: at(10)).isFirstSync)
        #expect(try await send(mac, to: phone, now: at(20)).isFirstSync)
        #expect(await itemIDs(phone) == ["import:mac-1", "import:phone-1", "plaid-a"])
        #expect(await itemIDs(mac) == ["import:mac-1", "import:phone-1", "plaid-a"])
    }

    // MARK: The same iPhone

    @Test func sameIPhoneRescanningKeepsPendingRemovals() async throws {
        let phone = iPhone(), mac = mac()
        try await pairForTheFirstTime(phone, mac)
        let macCopies = await mac.undoSaves, phoneCopies = await phone.undoSaves
        let firstSync = await mac.savedState.firstSyncAt

        // Each device deletes a statement, and neither deletion has reached the other yet.
        try await remove("import:mac-1", on: mac, now: at(30))
        try await remove("import:phone-1", on: phone, now: at(31))

        // The Mac shows a new code and the same iPhone scans it (its own pairing carries on: same Mac).
        try await newCode(on: mac)
        let atMac = try await send(phone, to: mac, now: at(40))
        let atPhone = try await send(mac, to: phone, now: at(50))

        // Carried on: no first sync, no new undo copy, the same history, the iPhone bound again.
        #expect(!atMac.isFirstSync && !atPhone.isFirstSync)
        #expect(await mac.undoSaves == macCopies)
        #expect(await phone.undoSaves == phoneCopies)
        #expect(await mac.savedState.firstSyncAt == firstSync)
        #expect(await mac.savedState.peerDeviceID == "phone-1")

        // Both deletions reached the other device, and neither statement came back.
        #expect(await itemIDs(mac) == ["plaid-a"])
        #expect(await itemIDs(phone) == ["plaid-a"])
        let macRows = await mac.store.transactions.map(\.id).sorted()
        let phoneRows = await phone.store.transactions.map(\.id).sorted()
        #expect(macRows == phoneRows)

        // Another round changes nothing.
        try await send(phone, to: mac, now: at(60))
        try await send(mac, to: phone, now: at(70))
        #expect(await itemIDs(mac) == ["plaid-a"])
        #expect(await itemIDs(phone) == ["plaid-a"])
    }

    // MARK: A different iPhone

    @Test func differentIPhoneStartsAFreshFirstSync() async throws {
        let phone = iPhone(), mac = mac()
        try await pairForTheFirstTime(phone, mac)
        let macBefore = await mac.store

        // A new code, scanned by another iPhone with a bank of its own.
        try await newCode(on: mac)
        let other = iPhone("phone-2", bankID: "plaid-b", statementID: "phone-2")
        let atMac = try await send(other, to: mac, now: at(40))

        // A first sync: bound to the new iPhone, with an undo copy of the Mac as it was just before.
        #expect(atMac.isFirstSync)
        #expect(atMac.state.peerDeviceID == "phone-2")
        #expect(atMac.state.lastPeerDeviceID == nil)
        #expect(atMac.state.firstSyncAt == at(40))
        let undo = try #require(await mac.undo)
        #expect(undo.savedAt == at(40))
        #expect(undo.state.firstSyncAt == nil)
        #expect(undo.payload.items.map(\.id).sorted() == macBefore.items.map(\.id).sorted())
        #expect(await itemIDs(mac).contains("plaid-b"))

        // And on the new iPhone too.
        let atOther = try await send(mac, to: other, now: at(50))
        #expect(atOther.isFirstSync)
        #expect(await itemIDs(other).contains("import:mac-1"))
    }

    /// The same over Nearby, in the order the app runs an exchange: the Mac's reply is made before it merges the
    /// iPhone's bundle. The Mac decides as it lets the new iPhone's hello in, so even its first reply carries its new
    /// session. Over three exchanges each side has one first sync (one message) and keeps the undo copy from just
    /// before it, and the new iPhone never takes the Mac's statements as its own.
    @Test func differentIPhoneOverNearbyStartsOverOnceOnEachSide() async throws {
        let phone = iPhone(), mac = mac()
        try await pairForTheFirstTime(phone, mac)
        let oldSession = try #require(await mac.savedState.sessionID)
        let macCopies = await mac.undoSaves
        let macBefore = await itemIDs(mac)
        try await newCode(on: mac)
        let other = iPhone("phone-2", bankID: "plaid-b", statementID: "phone-2")
        let otherBefore = await itemIDs(other)

        var firstsAtMac = 0, firstsAtOther = 0
        var replies: [DeviceSyncBundle] = []
        for round in 0..<3 {
            let r = try await exchange(other, mac, now: at(40 + 20 * Double(round)))
            if r.mac.isFirstSync { firstsAtMac += 1 }
            if r.phone.isFirstSync { firstsAtOther += 1 }
            replies.append(r.reply)
        }

        // One first sync, so one message, on each side.
        #expect(firstsAtMac == 1)
        #expect(firstsAtOther == 1)
        // The Mac's first reply already carried its new session, and it stayed.
        let newSession = try #require(await mac.savedState.sessionID)
        #expect(newSession != oldSession)
        #expect(replies.map(\.sessionID) == [newSession, newSession, newSession])
        #expect(await other.savedState.peerSessionID == newSession)
        // Each keeps the undo copy from just before its first sync.
        #expect(await mac.undoSaves == macCopies + 1)
        #expect(await other.undoSaves == 1)
        let macCopy = try #require(await mac.undo), otherCopy = try #require(await other.undo)
        #expect(macCopy.savedAt == at(40))
        #expect(otherCopy.savedAt == at(40))
        #expect(macCopy.payload.items.map(\.id).sorted() == macBefore)
        #expect(otherCopy.payload.items.map(\.id).sorted() == otherBefore)
        // Bound to each other. The Mac's statement stays the Mac's: the new iPhone only holds a copy.
        #expect(await mac.savedState.peerDeviceID == "phone-2")
        #expect(await other.savedState.peerDeviceID == "mac-1")
        #expect(await mac.savedState.ownedImports["import:mac-1"] != nil)
        #expect(await other.savedState.ownedImports.keys.sorted() == ["import:phone-2"])
        #expect(await other.savedState.receivedItemIDs.contains("import:mac-1"))
        // Each keeps what it has: the old iPhone's statement is the Mac's now and reaches the new one; its bank stays
        // on the Mac only (only an iPhone owns banks).
        #expect(await itemIDs(mac) == ["import:mac-1", "import:phone-1", "import:phone-2", "plaid-a", "plaid-b"])
        #expect(await itemIDs(other) == ["import:mac-1", "import:phone-1", "import:phone-2", "plaid-b"])
    }

    // MARK: One side starts over

    enum Side: String, Sendable, CaseIterable { case mac, iPhone }

    /// One device turns sync off and on (unpairs, or undoes the first sync) while a statement its owner deleted on one
    /// of them hasn't reached the other, then they pair again. The other device starts over with it: each has a first
    /// sync, with its message and an undo copy, and both end with the same data. The owner's removal survives the
    /// start-over on either side, so the statement stays deleted on both. No start-over ping-pong: the device that
    /// followed keeps its own session.
    @Test(arguments: Side.allCases, Side.allCases)
    func turningOffOnOneSideThenRepairingConverges(turnedOff: Side, deletedOn: Side) async throws {
        let phone = iPhone(), mac = mac()
        func device(_ side: Side) -> FakeDevice { side == .mac ? mac : phone }
        let other = device(turnedOff == .mac ? .iPhone : .mac)
        try await pairForTheFirstTime(phone, mac)

        // Each device deletes its own statement.
        let deleted = deletedOn == .mac ? "import:mac-1" : "import:phone-1"
        try await remove(deleted, on: device(deletedOn), now: at(30))
        let before = try #require(await device(turnedOff).savedState.sessionID)
        let followerSession = try #require(await other.savedState.sessionID)
        try await turnOff(device(turnedOff))
        let started = try #require(await device(turnedOff).savedState.sessionID)
        #expect(started != before)

        let firsts = try await pairAgain(phone, mac, iPhoneFirst: true)

        // One first sync on each side, so each shows the first-sync message once.
        #expect(firsts.mac == 1)
        #expect(firsts.phone == 1)
        // The same data on both, the deleted statement gone on both, its removal still held by its owner.
        let kept = ["import:mac-1", "import:phone-1", "plaid-a"].filter { $0 != deleted }
        #expect(await sameData(mac, phone))
        #expect(await itemIDs(mac) == kept)
        #expect(await itemIDs(phone) == kept)
        #expect(await device(deletedOn).savedState.removals[deleted]?.byOwner == true)
        // An undo copy on each side from this first sync, the earlier one replaced.
        let macCopy = try #require(await mac.undo), phoneCopy = try #require(await phone.undo)
        #expect(macCopy.savedAt >= at(40))
        #expect(phoneCopy.savedAt >= at(40))
        // Bound to each other on the sessions they have now: the follower kept its own.
        #expect(await device(turnedOff).savedState.sessionID == started)
        #expect(await other.savedState.sessionID == followerSession)
        #expect(await other.savedState.peerSessionID == started)
        #expect(await device(turnedOff).savedState.peerSessionID == followerSession)
        #expect(await mac.savedState.peerDeviceID == "phone-1")
        #expect(await phone.savedState.peerDeviceID == "mac-1")
    }

    // MARK: An owner's removal survives every start-over

    static let startOvers: [(Side, Bool)] = [(.mac, true), (.mac, false), (.iPhone, true), (.iPhone, false)]

    /// The iPhone removes a bank and the removal hasn't reached the Mac. Then either device turns sync off and on and
    /// they pair again, with either device's bundle arriving first. The iPhone owns its banks, so its removal survives
    /// the start-over on either side and the bank ends up gone on both: the Mac, which owns no banks, could never
    /// correct a stale copy.
    @Test(arguments: startOvers)
    func ownersBankRemovalSurvivesAStartOverOnEitherSide(turnedOff: Side, iPhoneFirst: Bool) async throws {
        let phone = iPhone(), mac = mac()
        try await pairForTheFirstTime(phone, mac)
        try await remove("plaid-a", on: phone, now: at(30))
        try await turnOff(turnedOff == .mac ? mac : phone)
        #expect(await phone.savedState.removals["plaid-a"]?.byOwner == true)

        let firsts = try await pairAgain(phone, mac, iPhoneFirst: iPhoneFirst)

        #expect(firsts.mac == 1)
        #expect(firsts.phone == 1)
        #expect(await itemIDs(mac) == ["import:mac-1", "import:phone-1"])
        #expect(await itemIDs(phone) == ["import:mac-1", "import:phone-1"])
        #expect(await mac.store.accounts.allSatisfy { $0.itemID != "plaid-a" })
        #expect(await mac.store.transactions.allSatisfy { !$0.id.hasPrefix("plaid-a") })
        #expect(await sameData(mac, phone))
        #expect(await phone.savedState.removals["plaid-a"] != nil)
    }

    /// The same for a statement the Mac imported and removed: the Mac owns it, so its removal survives either side
    /// starting over, and the iPhone's copy (claimed as its own when it starts over) goes too.
    @Test(arguments: startOvers)
    func ownersStatementRemovalSurvivesAStartOverOnEitherSide(turnedOff: Side, iPhoneFirst: Bool) async throws {
        let phone = iPhone(), mac = mac()
        try await pairForTheFirstTime(phone, mac)
        try await remove("import:mac-1", on: mac, now: at(30))
        try await turnOff(turnedOff == .mac ? mac : phone)
        #expect(await mac.savedState.removals["import:mac-1"]?.byOwner == true)

        let firsts = try await pairAgain(phone, mac, iPhoneFirst: iPhoneFirst)

        #expect(firsts.mac == 1)
        #expect(firsts.phone == 1)
        #expect(await itemIDs(mac) == ["import:phone-1", "plaid-a"])
        #expect(await itemIDs(phone) == ["import:phone-1", "plaid-a"])
        #expect(await sameData(mac, phone))
        #expect(await phone.savedState.ownedImports["import:mac-1"] == nil)
    }

    static let otherDevicesData: [(Side, Side, Bool)] = Side.allCases.flatMap { off in
        Side.allCases.flatMap { on in [true, false].map { (off, on, $0) } }
    }

    /// A removal of the other device's data (the Mac deleting its copy of the iPhone's statement, or the other way
    /// round) is dropped by a start-over on either side: only the owner can say an item is gone. The statement comes
    /// back, in either order of arrival, and both end with the same data.
    @Test(arguments: otherDevicesData)
    func removalOfTheOtherDevicesDataIsDroppedByAStartOver(turnedOff: Side, deletedOn: Side, iPhoneFirst: Bool) async throws {
        let phone = iPhone(), mac = mac()
        try await pairForTheFirstTime(phone, mac)
        let deleted = deletedOn == .mac ? "import:phone-1" : "import:mac-1"
        try await remove(deleted, on: deletedOn == .mac ? mac : phone, now: at(30))
        #expect(await (deletedOn == .mac ? mac : phone).savedState.removals[deleted]?.byOwner == false)
        try await turnOff(turnedOff == .mac ? mac : phone)

        let firsts = try await pairAgain(phone, mac, iPhoneFirst: iPhoneFirst)

        #expect(firsts.mac == 1)
        #expect(firsts.phone == 1)
        #expect(await itemIDs(mac) == ["import:mac-1", "import:phone-1", "plaid-a"])
        #expect(await itemIDs(phone) == ["import:mac-1", "import:phone-1", "plaid-a"])
        #expect(await sameData(mac, phone))
    }

    /// Ordinary bundles from the bound device, on the session last merged or with none (an older bundle): merged as
    /// usual. No start-over, no undo copy, and a deletion waiting on either side is delivered.
    @Test func sameSessionKeepsMergingNormally() async throws {
        let phone = iPhone(), mac = mac()
        try await pairForTheFirstTime(phone, mac)
        let macCopies = await mac.undoSaves, phoneCopies = await phone.undoSaves
        let macSession = try #require(await mac.savedState.sessionID)
        let phoneSession = try #require(await phone.savedState.sessionID)
        #expect(macSession != phoneSession)
        #expect(await mac.savedState.peerSessionID == phoneSession)
        #expect(await phone.savedState.peerSessionID == macSession)

        try await remove("import:mac-1", on: mac, now: at(30))
        try await remove("import:phone-1", on: phone, now: at(31))
        let atPhone = try await send(mac, to: phone, now: at(40))
        let atMac = try await send(phone, to: mac, now: at(50))
        #expect(!atPhone.isFirstSync)
        #expect(!atMac.isFirstSync)
        #expect(await itemIDs(mac) == ["plaid-a"])
        #expect(await itemIDs(phone) == ["plaid-a"])
        #expect(await mac.undoSaves == macCopies)
        #expect(await phone.undoSaves == phoneCopies)
        #expect(await mac.savedState.firstSyncAt == at(10))
        #expect(await phone.savedState.firstSyncAt == at(20))
        #expect(await mac.savedState.sessionID == macSession)
        #expect(await phone.savedState.sessionID == phoneSession)

        // An older bundle, without a session: merged as usual, and the session last merged stays.
        var older = try await DeviceSyncApply.prepare(await phone.savedState, io: phone.io, now: at(60)).bundle
        older.sessionID = nil
        older = try DeviceSyncCodec.decode(try DeviceSyncCodec.encode(older))
        guard case .merged(let merged) = try await DeviceSyncApply.mergeAndApply(older, state: await mac.savedState,
                                                                                io: mac.io, now: at(60)) else {
            Issue.record("expected a merge")
            return
        }
        #expect(!merged.isFirstSync)
        #expect(await mac.savedState.peerSessionID == phoneSession)
        #expect(await mac.undoSaves == macCopies)
        #expect(await mac.savedState.firstSyncAt == at(10))
    }

    /// A state saved before sessions were kept has none, so its bundles carry none (merged as usual). Its next merge
    /// gives it one and saves it before any bundle carries it, so the other device never sees two sessions for
    /// records that didn't start over. From then on, one side turning off is followed as above.
    @Test func olderStateGetsItsSessionFromItsNextMerge() async throws {
        let phone = iPhone(), mac = mac()
        try await pairForTheFirstTime(phone, mac)
        for device in [phone, mac] {
            var s = await device.savedState
            s.sessionID = nil
            s.peerSessionID = nil
            try await device.io.saveState(s)
        }

        let prepared = try await DeviceSyncApply.prepare(await phone.savedState, io: phone.io, now: at(30))
        #expect(prepared.state.sessionID == nil)
        #expect(prepared.bundle.sessionID == nil)
        let atMac = try await send(phone, to: mac, now: at(30))
        #expect(!atMac.isFirstSync)
        let macSession = try #require(await mac.savedState.sessionID)
        #expect(await mac.savedState.peerSessionID == nil)
        let atPhone = try await send(mac, to: phone, now: at(40))
        #expect(!atPhone.isFirstSync)
        let phoneSession = try #require(await phone.savedState.sessionID)
        #expect(await phone.savedState.peerSessionID == macSession)
        try await send(phone, to: mac, now: at(50))
        #expect(await mac.savedState.peerSessionID == phoneSession)
        #expect(await mac.savedState.sessionID == macSession)

        // The iPhone turns sync off and on: the Mac follows.
        try await turnOff(phone)
        try await newCode(on: mac)
        #expect(try await send(phone, to: mac, now: at(60)).isFirstSync)
        #expect(try await send(mac, to: phone, now: at(70)).isFirstSync)
        #expect(await sameData(mac, phone))
    }

    // MARK: A rebind that isn't saved

    /// While another device is bound (a path the app's gates already block): a merge that's refused or fails leaves
    /// the old binding and its undo copy as they were, and one cut short after the store write settles to the new
    /// binding without replacing the true "before" copy.
    @Test func rebindThatIsNotSavedKeepsTheOldBindingAndUndoCopy() async throws {
        let phone = iPhone(), mac = mac()
        try await pairForTheFirstTime(phone, mac)
        let oldCopy = try #require(await mac.undo)
        let other = iPhone("phone-2", bankID: "plaid-b", statementID: "phone-2")
        let prepared = try await DeviceSyncApply.prepare(await other.savedState, io: other.io, now: at(40))

        // Refused (something was saved meanwhile): retried later, nothing changed.
        await mac.saveLandsBeforeTheNextWrite()
        let refused = try await DeviceSyncApply.mergeAndApply(prepared.bundle, state: await mac.savedState, io: mac.io, now: at(41))
        guard case .retry = refused else {
            Issue.record("a refused write must ask for a retry")
            return
        }
        #expect(await mac.savedState.peerDeviceID == "phone-1")
        #expect(await mac.undo?.savedAt == oldCopy.savedAt)
        #expect(await mac.journal == nil)

        // The write fails: rolled back the same way.
        await mac.writeFailsNextTime()
        await #expect(throws: FakeDevice.WriteFailed.self) {
            _ = try await DeviceSyncApply.mergeAndApply(prepared.bundle, state: await mac.savedState, io: mac.io, now: at(42))
        }
        #expect(await mac.savedState.peerDeviceID == "phone-1")
        #expect(await mac.undo?.savedAt == oldCopy.savedAt)
        #expect(await mac.journal == nil)

        // Cut short after the store write: the next launch settles to the new binding.
        await mac.stop(at: .saveState)
        await #expect(throws: FakeDevice.Crash.self) {
            _ = try await DeviceSyncApply.mergeAndApply(prepared.bundle, state: await mac.savedState, io: mac.io, now: at(43))
        }
        await mac.relaunch()
        let copies = await mac.undoSaves
        let recovered = try await DeviceSyncApply.recover(await mac.savedState, io: mac.io)
        #expect(recovered.peerDeviceID == "phone-2")
        #expect(recovered.firstSyncAt == at(43))
        let newCopy = try #require(await mac.undo)
        #expect(newCopy.savedAt == at(43))

        // The next merge with the new iPhone carries on: the true "before" copy stays.
        let next = try await DeviceSyncApply.mergeAndApply(prepared.bundle, state: recovered, io: mac.io, now: at(44))
        guard case .merged(let merged) = next else {
            Issue.record("expected a merge")
            return
        }
        #expect(!merged.isFirstSync)
        #expect(await mac.undo?.savedAt == at(43))
        #expect(await mac.undoSaves == copies)
    }

    // MARK: Who owns what

    /// The iPhone removes a bank and the removal reaches the Mac. Then a backup that has the bank is restored on the
    /// iPhone (or the sync test profile seeds its bank again). The owner holds it again, so its removal is over: the
    /// bank syncs to the Mac again, in either order, and Undo First Sync on the iPhone keeps it.
    @Test(arguments: [true, false])
    func ownersBankRestoredAfterItsRemovalSyncsAgain(iPhoneFirst: Bool) async throws {
        let phone = iPhone(), mac = mac()
        try await pairForTheFirstTime(phone, mac)
        let backup = await phone.store
        try await remove("plaid-a", on: phone, now: at(30))
        try await send(phone, to: mac, now: at(40))
        try await send(mac, to: phone, now: at(50))
        #expect(await itemIDs(mac) == ["import:mac-1", "import:phone-1"])
        #expect(await mac.savedState.removals["plaid-a"]?.byOwner == true)

        await phone.setStore(backup)
        // The iPhone's next bundle no longer says the bank is gone, and holds it again.
        let rebuilt = try await DeviceSyncApply.prepare(await phone.savedState, io: phone.io, now: at(55)).bundle
        #expect(!rebuilt.removals.contains { $0.itemID == "plaid-a" })
        #expect(rebuilt.owned["plaid-a"] != nil)
        for round in 0..<2 {
            let base = 60 + 20 * Double(round)
            if iPhoneFirst {
                try await send(phone, to: mac, now: at(base))
                try await send(mac, to: phone, now: at(base + 10))
            } else {
                try await send(mac, to: phone, now: at(base))
                try await send(phone, to: mac, now: at(base + 10))
            }
        }

        let all = ["import:mac-1", "import:phone-1", "plaid-a"]
        #expect(await itemIDs(mac) == all)
        #expect(await itemIDs(phone) == all)
        #expect(await mac.store.transactions.contains { $0.id == "plaid-a-t1" })
        #expect(await sameData(mac, phone))
        #expect(await phone.savedState.removals["plaid-a"] == nil)
        #expect(await mac.savedState.removals["plaid-a"] == nil)

        // Undo First Sync on the iPhone keeps the bank and its rows.
        let copy = try #require(await phone.undo)
        let restored = DeviceSyncUndo.restoredPayload(copy, current: await phone.store, state: await phone.savedState)
        #expect(restored.items.contains { $0.id == "plaid-a" })
        #expect(restored.transactions.contains { $0.id == "plaid-a-t1" })
    }

    /// Either device starts over and the other follows. Ownership doesn't move with it: the Mac's statement stays the
    /// Mac's (its claim survives a start-over on either side; the iPhone only ever holds a copy), so the Mac can still
    /// import into it, and the iPhone's stays the iPhone's. A later deletion of it on the Mac is the owner's, and
    /// survives the other side starting over.
    @Test(arguments: startOvers)
    func statementsStayTheirOwnersThroughAStartOver(turnedOff: Side, iPhoneFirst: Bool) async throws {
        let phone = iPhone(), mac = mac()
        try await pairForTheFirstTime(phone, mac)
        try await turnOff(turnedOff == .mac ? mac : phone)
        #expect(await mac.savedState.ownedImports["import:mac-1"] != nil)
        #expect(await phone.savedState.receivedItemIDs.contains("import:mac-1"))

        let firsts = try await pairAgain(phone, mac, iPhoneFirst: iPhoneFirst)

        #expect(firsts.mac == 1)
        #expect(firsts.phone == 1)
        #expect(await mac.savedState.ownedImports["import:mac-1"] != nil)
        #expect(await !mac.savedState.receivedItemIDs.contains("import:mac-1"))
        #expect(await phone.savedState.ownedImports["import:mac-1"] == nil)
        #expect(await phone.savedState.receivedItemIDs.contains("import:mac-1"))
        #expect(await phone.savedState.ownedImports["import:phone-1"] != nil)
        #expect(await mac.savedState.receivedItemIDs.contains("import:phone-1"))
        #expect(await sameData(mac, phone))

        // The Mac deletes its statement: the owner's removal, which survives the other side starting over.
        try await remove("import:mac-1", on: mac, now: at(200))
        #expect(await mac.savedState.removals["import:mac-1"]?.byOwner == true)
        try await turnOff(turnedOff == .mac ? phone : mac)
        _ = try await pairAgain(phone, mac, iPhoneFirst: iPhoneFirst, from: 210)
        #expect(await itemIDs(mac) == ["import:phone-1", "plaid-a"])
        #expect(await itemIDs(phone) == ["import:phone-1", "plaid-a"])
        #expect(await sameData(mac, phone))
    }

    /// With sync off, a device still records its removals of what it owns (the iPhone unlinking a bank, the Mac
    /// deleting a statement it imported), and they're delivered once sync is on again. Its removals of the other
    /// device's data aren't recorded while off: each keeps what it has, so that copy comes back.
    @Test(arguments: startOvers)
    func removalWhileSyncIsOffIsDeliveredOnceItIsOn(side: Side, iPhoneFirst: Bool) async throws {
        let phone = iPhone(), mac = mac()
        try await pairForTheFirstTime(phone, mac)
        let device = side == .mac ? mac : phone
        try await turnOff(device)
        let own = side == .mac ? "import:mac-1" : "plaid-a"
        let others = side == .mac ? "import:phone-1" : "import:mac-1"
        try await removeWhileOff(own, on: device, now: at(30))
        try await removeWhileOff(others, on: device, now: at(31))
        #expect(await device.savedState.removals[own]?.byOwner == true)
        #expect(await device.savedState.removals[others] == nil)

        _ = try await pairAgain(phone, mac, iPhoneFirst: iPhoneFirst)

        let kept = ["import:mac-1", "import:phone-1", "plaid-a"].filter { $0 != own }
        #expect(await itemIDs(mac) == kept)
        #expect(await itemIDs(phone) == kept)
        #expect(await sameData(mac, phone))
    }

    /// Both devices removed the Mac's statement, the iPhone its copy and later. The owner's removal is the one both
    /// keep, whichever bundle arrives first, so it survives a start-over on either side.
    @Test(arguments: startOvers)
    func ownersRemovalWinsOverTheOtherDevicesLaterOne(turnedOff: Side, iPhoneFirst: Bool) async throws {
        let phone = iPhone(), mac = mac()
        try await pairForTheFirstTime(phone, mac)
        try await remove("import:mac-1", on: mac, now: at(30))
        try await remove("import:mac-1", on: phone, now: at(35))
        #expect(await phone.savedState.removals["import:mac-1"]?.byOwner == false)
        if iPhoneFirst {
            try await send(phone, to: mac, now: at(36))
            try await send(mac, to: phone, now: at(37))
        } else {
            try await send(mac, to: phone, now: at(36))
            try await send(phone, to: mac, now: at(37))
        }
        for device in [mac, phone] {
            let kept = await device.savedState.removals["import:mac-1"]
            #expect(kept?.deviceID == "mac-1")
            #expect(kept?.byOwner == true)
            #expect(kept?.removedAt == at(30))
        }

        try await turnOff(turnedOff == .mac ? mac : phone)
        _ = try await pairAgain(phone, mac, iPhoneFirst: iPhoneFirst, from: 50)
        #expect(await itemIDs(mac) == ["import:phone-1", "plaid-a"])
        #expect(await itemIDs(phone) == ["import:phone-1", "plaid-a"])
        #expect(await mac.savedState.removals["import:mac-1"]?.deviceID == "mac-1")
    }

    /// The same when the iPhone's merge is cut short after its store write: settling it keeps the owner's removal
    /// over the iPhone's own later one.
    @Test func ownersRemovalWinsWhenACutShortMergeIsSettled() async throws {
        let phone = iPhone(), mac = mac()
        try await pairForTheFirstTime(phone, mac)
        try await remove("import:mac-1", on: mac, now: at(30))
        try await remove("import:mac-1", on: phone, now: at(35))
        // Something new on the Mac, so the merge writes the iPhone's store.
        await mac.setStore(joined(await mac.store, statement("mac-2", rows: ["mac-2-r1"])))
        let fromMac = try await DeviceSyncApply.prepare(await mac.savedState, io: mac.io, now: at(36))
        try await mac.io.saveState(fromMac.state)

        await phone.stop(at: .saveState)
        await #expect(throws: FakeDevice.Crash.self) {
            _ = try await DeviceSyncApply.mergeAndApply(fromMac.bundle, state: await phone.savedState, io: phone.io, now: at(36))
        }
        await phone.relaunch()
        let recovered = try await DeviceSyncApply.recover(await phone.savedState, io: phone.io)
        #expect(await itemIDs(phone).contains("import:mac-2"))
        #expect(recovered.removals["import:mac-1"]?.deviceID == "mac-1")
        #expect(await phone.savedState.removals["import:mac-1"]?.deviceID == "mac-1")
    }
}
