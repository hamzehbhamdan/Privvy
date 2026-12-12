import Foundation
import Synchronization
import Testing
@testable import MoneyCore

/// The coordinator's steps one at a time, each from a known state to the next, on the simulation's devices (their
/// files, keyrings and clocks in memory).
@MainActor
struct DeviceSyncCoordinatorTests {
    /// A device that may lead and has no group starts one: its state is made with its engine ID, it gets an identity,
    /// and it's the only member and the main of epoch 1, with a signer and no recovery key, all in one keyring save.
    /// Run again, nothing changes. A device that can't hold the bank links makes its state and waits to be added.
    @Test func createGroupIfLeadingMakesTheLeaderTheMainOfANewGroup() throws {
        let time = SimTime()
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: time)
        #expect(phone.saved == nil)

        try phone.core.createGroupIfLeading()
        #expect(phone.saved?.deviceID == "sim-iphone-a")
        let k = try #require(try phone.keyring.load())
        let g = try #require(k.group)
        #expect(g.epoch == 1)
        #expect(g.mainID == k.identity.deviceID)
        #expect(g.members.map(\.deviceID) == [k.identity.deviceID])
        let me = try #require(g.members.first)
        #expect(me.engineID == "sim-iphone-a" && me.name == "iPhone A" && me.role == .phone)
        #expect(me.joinedAt == time.clock)
        #expect(g.recoveryKey == nil)
        #expect(k.signer != nil && k.recoveryMAC == nil && k.lastRecord != nil)
        #expect(phone.core.keyring?.group?.groupID == g.groupID)
        #expect(phone.identities == 1 && phone.signers == 1)

        try phone.core.createGroupIfLeading()
        #expect(try phone.keyring.load()?.group?.groupID == g.groupID)
        #expect(phone.identities == 1 && phone.signers == 1)

        let mac = try SimDevice(label: "Mac A", role: .mac, deviceID: "sim-mac-a", time: time)
        try mac.core.createGroupIfLeading()
        #expect(mac.saved?.deviceID == "sim-mac-a")
        #expect(try mac.keyring.load()?.group == nil)
        #expect(mac.identities == 0 && mac.signers == 0)
    }

    /// At launch a device that may lead starts its group as when turned on, unless sync has to be set up again there:
    /// its records name another device and it holds no group (set up by an older version). Then it makes none, writes
    /// no keyring and says so. Turning on, a restore and a join (`createGroupIfLeading`) still make one, and with a
    /// group the launch step leaves it as it is. Records that name no other device are no reason to stop.
    @Test func createGroupAtLaunchMakesNoneWhereSyncHasToBeSetUpAgain() throws {
        let time = SimTime()
        let fresh = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: time)
        try fresh.core.createGroupAtLaunch()
        #expect(try fresh.keyring.load()?.group?.members.count == 1)

        for named in [(peer: "sim-mac-a", last: nil), (peer: nil, last: "sim-mac-a")] as [(peer: String?, last: String?)] {
            let phone = try SimDevice(label: "iPhone B", role: .phone, deviceID: "sim-iphone-b", time: time)
            var s = DeviceSyncState(deviceID: "sim-iphone-b", role: .phone)
            s.peerDeviceID = named.peer
            s.lastPeerDeviceID = named.last
            phone.saveState(s)
            try phone.core.createGroupAtLaunch()
            #expect(try phone.keyring.load() == nil)
            #expect(phone.identities == 0 && phone.signers == 0)
            #expect(SyncGroupRules.needsSettingUpAgain(state: phone.saved, hasGroup: false))

            try phone.core.createGroupIfLeading()
            let g = try #require(try phone.keyring.load()?.group)
            #expect(g.members.count == 1 && g.members.first?.engineID == "sim-iphone-b")
            try phone.core.createGroupAtLaunch()
            #expect(try phone.keyring.load()?.group?.groupID == g.groupID)
            #expect(phone.saved?.peerDeviceID == named.peer && phone.saved?.lastPeerDeviceID == named.last)
        }
    }

    /// A device never set up has nothing to reset: nothing is written. One with records starts them over: the same
    /// engine ID, another session, no binding or first sync, the copies it received still the other device's; the
    /// journal of an apply cut short and the changes kept for a running cycle go with the old records. A file holding
    /// another role's records keeps only its engine ID and the iCloud deletes still owed.
    @Test func resetStateStartsTheRecordsOverAndDropsTheJournal() async throws {
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: SimTime())
        phone.core.resetState()
        #expect(phone.saved == nil)

        var s = DeviceSyncState(deviceID: "sim-iphone-a", role: .phone)
        s.sessionID = "session-1"
        s.peerDeviceID = "sim-mac-a"
        s.firstSyncAt = Date(timeIntervalSince1970: 1_800_000_000)
        s.receivedItemIDs = ["item-1"]
        phone.saveState(s)
        phone.setJournal(DeviceSyncJournal(before: s, after: s, extrasBefore: [:], extrasAfter: [:], addedItems: [],
                                           removedItems: []))
        phone.core.outside = [(seq: 1, change: { $0.groupNotice = .removed })]
        let journalWrites = phone.version(.journal)
        phone.core.resetState()
        let fresh = try #require(phone.saved)
        #expect(fresh.deviceID == "sim-iphone-a" && fresh.role == .phone)
        #expect(fresh.sessionID != "session-1")
        #expect(fresh.peerDeviceID == nil && fresh.firstSyncAt == nil && fresh.groupNotice == nil)
        #expect(fresh.receivedItemIDs == ["item-1"] && fresh.receivedFrom == "sim-mac-a")
        #expect(phone.journal == nil && phone.version(.journal) == journalWrites + 1)
        #expect(phone.core.state?.sessionID == fresh.sessionID && phone.core.outside.isEmpty)

        var other = DeviceSyncState(deviceID: "sim-mac-a", role: .mac)
        other.sessionID = "session-2"
        other.iCloudOwed.owe(.ownBundles, "sim-mac-a", in: "an account")
        phone.saveState(other)
        try await phone.relaunch()
        phone.core.resetState()
        let mine = try #require(phone.saved)
        #expect(mine.role == .phone && mine.deviceID == "sim-mac-a" && mine.sessionID != "session-2")
        #expect(mine.iCloudOwed.ownBundleDevices == ["sim-mac-a"] && !phone.core.stateDamaged)
    }

    /// The main rekeys: the next epoch, the same members and a new sync key, its record saved as the last one. A new
    /// recovery key goes in with its MAC key, and turning it off takes both out. A device that isn't a main can't.
    @Test func rekeyMovesTheMainToTheNextEpoch() throws {
        let time = SimTime()
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: time)
        try phone.core.createGroupIfLeading()
        let first = try #require(try phone.keyring.load()?.group)

        try phone.core.rekey(recovery: .keep)
        let k = try #require(try phone.keyring.load())
        let g = try #require(k.group)
        #expect(g.groupID == first.groupID && g.epoch == first.epoch + 1)
        #expect(g.members.map(\.deviceID) == first.members.map(\.deviceID))
        #expect(g.syncKey.withUnsafeBytes { Data($0) } != first.syncKey.withUnsafeBytes { Data($0) })
        #expect(try k.lastRecord.map { try EpochRecord(decoding: $0).epoch } == g.epoch)
        #expect(k.recoveryMAC == nil && g.recoveryKey == nil)

        let key = try RecoveryKey.make()
        try phone.core.rekey(recovery: .on(key))
        let on = try #require(try phone.keyring.load())
        #expect(on.group?.recoveryKey == (try key.publicKey()))
        #expect(on.recoveryMAC.map { $0.withUnsafeBytes { Data($0) } } == key.macKey().withUnsafeBytes { Data($0) })

        try phone.core.rekey(recovery: .off)
        let off = try #require(try phone.keyring.load())
        #expect(off.group?.recoveryKey == nil && off.recoveryMAC == nil && off.group?.epoch == first.epoch + 3)

        // A member that holds the group, and even a signer of its own, isn't the main: it can't rekey.
        let mac = try SimDevice(label: "Mac A", role: .mac, deviceID: "sim-mac-a", time: time)
        _ = mac.loadState()
        var mk = try mac.core.keyringMakingIdentity()
        let main = try #require(phone.core.keyring)
        let (withMac, _) = try #require(main.group).adding(mac.core.member(mk, engineID: "sim-mac-a", joinedAt: time.clock),
                                                          signer: try #require(main.signer), now: time.clock)
        mk.group = withMac
        mk.signer = SimKeys.signer("Mac A#not the main")
        try mac.core.saveKeyring(mk)
        #expect(throws: DeviceSyncError.notInGroup) { try mac.core.rekey(recovery: .keep) }
        #expect(mac.core.keyring?.group?.epoch == withMac.epoch)
        #expect(try mac.keyring.load()?.group?.epoch == withMac.epoch)
    }

    /// The state is read once and then kept. Missing: a fresh state with this device's engine ID, saved. Another
    /// role's: nothing is loaded, and sync stops until it's turned off and on.
    @Test func loadStateReadsOnceMakesAMissingOneAndStopsOnAnotherRoles() async throws {
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: SimTime())
        let s = try #require(phone.core.loadState())
        #expect(s.deviceID == "sim-iphone-a" && s.role == .phone && phone.saved?.sessionID == s.sessionID)
        let writes = phone.version(.state)
        #expect(phone.core.loadState()?.sessionID == s.sessionID && phone.version(.state) == writes)

        phone.saveState(DeviceSyncState(deviceID: "sim-mac-a", role: .mac))
        try await phone.relaunch()
        #expect(phone.core.loadState() == nil && phone.core.stateDamaged && phone.core.state == nil)
        #expect(phone.saved?.role == .mac)
    }

    /// The keyring is read once and kept. One that can't be read now (an iPhone not unlocked since it started) is a
    /// failure, never "no group": no group is started and no identity is made over it. A read puts right a keyring
    /// holding a recovery MAC key without its group's recovery key (dropped), or a group that ended in its own close
    /// (let go, keeping the identity).
    @Test func keyringReadsFailWithoutMakingOneAndPutRightWhatTheyRead() async throws {
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: SimTime())
        phone.keyring.failLoads = true
        #expect(throws: DeviceSyncError.filesUnavailable) { try phone.core.createGroupIfLeading() }
        #expect(phone.identities == 0 && !phone.core.keyringIsRead)
        phone.keyring.failLoads = false
        try phone.core.createGroupIfLeading()
        var k = try #require(phone.core.keyring)
        let g = try #require(k.group)

        k.recoveryMAC = try RecoveryKey.make().macKey()
        try phone.keyring.save(k)
        try await phone.relaunch()
        #expect(phone.core.keyring?.recoveryMAC == nil && phone.core.keyring?.group?.groupID == g.groupID)
        #expect(try phone.keyring.load()?.recoveryMAC == nil)

        k.recoveryMAC = nil
        k.lastRecord = try g.closing(signer: try #require(k.signer), now: Date(timeIntervalSince1970: 1_800_000_100)).encoded()
        try phone.keyring.save(k)
        try await phone.relaunch()
        #expect(phone.core.keyring?.group == nil && phone.core.keyring?.identity.deviceID == k.identity.deviceID)
        #expect(try phone.keyring.load()?.group == nil && phone.core.keyring?.lastRecord == nil)
    }

    /// After the first read the steps run on memory, as the app's do. With the keyring unreadable now (an iPhone
    /// locked again) the main still rekeys, twice, each time from the keyring it last saved, and the Keychain ends up
    /// holding what memory holds. A state whose save is still on its way to the file is started over from memory.
    @Test func stepsAfterTheFirstReadRunOnMemory() throws {
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: SimTime())
        try phone.core.createGroupIfLeading()
        let first = try #require(phone.core.keyring?.group)
        phone.keyring.failLoads = true
        try phone.core.rekey(recovery: .keep)
        try phone.core.rekey(recovery: .keep)
        #expect(phone.core.keyring?.group?.epoch == first.epoch + 2)
        phone.keyring.failLoads = false
        #expect(try phone.keyring.load()?.group == phone.core.keyring?.group)

        var ahead = phone.loadState()
        ahead.receivedItemIDs = ["item-2"]
        phone.core.state = ahead
        #expect(phone.saved?.receivedItemIDs.isEmpty == true)
        phone.core.resetState()
        #expect(phone.saved?.receivedItemIDs == ["item-2"] && phone.core.state?.receivedItemIDs == ["item-2"])
        #expect(phone.saved?.sessionID != ahead.sessionID && phone.core.state?.sessionID == phone.saved?.sessionID)
    }

    /// A change made outside a cycle is made on the state in memory and saved at once. While a cycle holds the gate
    /// it's also kept, numbered, to go back on top of what that cycle commits. With no state loaded nothing changes.
    @Test func changeOutsideSavesAtOnceAndKeepsTheChangeWhileACycleRuns() async throws {
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: SimTime())
        phone.core.changeOutside { $0.groupNotice = .removed }
        #expect(phone.saved == nil && phone.core.state == nil && phone.core.outsideSeq == 0)

        _ = phone.loadState()
        let writes = phone.version(.state)
        phone.core.changeOutside { $0.groupNotice = .removed }
        #expect(phone.saved?.groupNotice == .removed && phone.core.state?.groupNotice == .removed)
        #expect(phone.version(.state) == writes + 1)
        #expect(phone.core.outsideSeq == 1 && phone.core.outside.isEmpty)

        #expect(await phone.core.gate.enter())
        phone.core.changeOutside { $0.groupNotice = .closed }
        #expect(phone.saved?.groupNotice == .closed && phone.version(.state) == writes + 2)
        #expect(phone.core.outsideSeq == 2 && phone.core.outside.map(\.seq) == [2])
        var committed = DeviceSyncState(deviceID: "sim-iphone-a", role: .phone)
        for entry in phone.core.outside { entry.change(&committed) }
        #expect(committed.groupNotice == .closed)
        phone.core.gate.leave()
    }

    /// The group's notice is saved in the state, and the listener is restarted (the simulation's stops at a notice);
    /// the keyring stays, to name who closed the group. With no state loaded nothing is saved.
    @Test func saveNoticeSavesItAndStopsTheListener() async throws {
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: SimTime())
        try phone.core.createGroupIfLeading()
        let g = try #require(phone.core.keyring?.group)
        phone.setMode(.nearby)
        phone.restartListener()
        #expect(phone.listenerKeys != nil)

        phone.core.saveNotice(.closed)
        #expect(phone.saved?.groupNotice == .closed && phone.core.state?.groupNotice == .closed)
        #expect(phone.listenerKeys == nil)
        #expect(try phone.keyring.load()?.group?.groupID == g.groupID)

        try await phone.relaunch()
        #expect(phone.listenerKeys == nil)
        phone.core.state = nil
        phone.core.saveNotice(.removed)
        #expect(phone.saved?.groupNotice == .closed && phone.core.state == nil)
    }

    /// An epoch record from the main. With no group, or one that doesn't decode, or not newer: ignored. Newer and the
    /// main's: saved, in memory and in the Keychain. Signed by anyone else: dropped as forged, nothing saved. A removal
    /// or a close: the notice is saved, and the keyring stays.
    @Test func applyEpochFollowsTheMainAndStopsOnARemovalOrAClose() throws {
        let time = SimTime()
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: time)
        try phone.core.createGroupIfLeading()
        let mac = try SimDevice(label: "Mac A", role: .mac, deviceID: "sim-mac-a", time: time)
        _ = mac.loadState()
        var mk = try mac.core.keyringMakingIdentity()
        var pk = try #require(phone.core.keyring)
        let signer = try #require(pk.signer)
        let (withMac, added) = try #require(pk.group).adding(mac.core.member(mk, engineID: "sim-mac-a",
                                                                               joinedAt: time.clock),
                                                               signer: signer, now: time.clock)
        #expect(mac.core.applyEpoch(added.encoded()) == .ignored)
        pk.group = withMac
        try phone.core.saveKeyring(pk)
        mk.group = withMac
        try mac.core.saveKeyring(mk)

        let (next, rekeyed) = try withMac.rekeyed(recoveryKey: nil, signer: signer, now: time.clock)
        #expect(mac.core.applyEpoch(Data([1, 2, 3])) == .ignored)
        #expect(mac.core.applyEpoch(rekeyed.encoded()) == .advanced(next))
        #expect(mac.core.keyring?.group == next)
        #expect(try mac.keyring.load()?.group == next)
        #expect(mac.core.applyEpoch(rekeyed.encoded()) == .ignored)

        let forged = try EpochRecord(kind: .closed, groupID: next.groupID, epoch: next.epoch + 1, mainID: next.mainID,
                                     createdAt: time.clock, roster: nil, seals: [:],
                                     signer: SimKeys.signer("Mac A#not the main"))
        #expect(mac.core.applyEpoch(forged.encoded()) == .forged)
        #expect(mac.saved?.groupNotice == nil && mac.core.keyring?.group == next)

        let (_, removal) = try next.removing(mk.identity.deviceID, signer: signer, now: time.clock)
        #expect(mac.core.applyEpoch(removal.encoded()) == .removed)
        #expect(mac.saved?.groupNotice == .removed && mac.core.keyring?.group == next)

        mac.core.changeOutside { $0.groupNotice = nil }
        let close = try next.closing(signer: signer, now: time.clock)
        #expect(mac.core.applyEpoch(close.encoded()) == .closed)
        #expect(mac.saved?.groupNotice == .closed)
        #expect(try mac.keyring.load()?.group == next)
    }

    /// A removal made here. Sync never on: nothing is recorded, on or off. On: recorded, an item received from the
    /// other device as not the owner's. Off: read from the saved state without making one, and only an item this
    /// device owns; a saved state of another role is left alone.
    @Test func recordRemovalRecordsOnlyWhereSyncWasOn() async throws {
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: SimTime())
        phone.core.recordRemoval(itemID: "item-1")
        phone.setMode(.nearby)
        phone.core.recordRemoval(itemID: "item-1")
        #expect(phone.saved == nil && phone.core.state == nil)

        var s = phone.loadState()
        s.receivedItemIDs = ["item-2", "item-5"]
        phone.saveState(s)
        phone.core.recordRemoval(itemID: "item-1")
        phone.core.recordRemoval(itemID: "item-2")
        #expect(phone.saved?.removals["item-1"]?.byOwner == true && phone.saved?.removals["item-2"]?.byOwner == false)

        phone.setMode(.off)
        try await phone.relaunch()
        #expect(phone.core.state == nil)
        phone.core.recordRemoval(itemID: "item-3")
        phone.core.recordRemoval(itemID: "item-2")
        phone.core.recordRemoval(itemID: "item-5")
        #expect(phone.saved?.removals["item-3"]?.byOwner == true && phone.core.state?.removals["item-3"] != nil)
        #expect(phone.saved?.removals.count == 3 && phone.saved?.removals["item-5"] == nil)

        phone.saveState(DeviceSyncState(deviceID: "sim-mac-a", role: .mac))
        try await phone.relaunch()
        phone.core.recordRemoval(itemID: "item-4")
        #expect(phone.saved?.role == .mac && phone.saved?.removals.isEmpty == true && phone.core.state == nil)
    }

    /// Delete all data, sync off by then. Never on: nothing recorded. Done: only this device's ID and its owner's
    /// removals stay, read from the saved state. Stopped by a bank that couldn't go: the records stay, with an owner's
    /// removal of each bank that went.
    @Test func deletedAllDataKeepsOnlyWhatTheOtherDeviceNeeds() async throws {
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: SimTime())
        let bank = Item(id: "item-1", institutionName: "Test Bank")
        phone.core.deletedAllData(DeviceSyncDeleteAll(held: [bank], removed: ["item-1"], failed: [], syncing: [], storeError: nil))
        #expect(phone.saved == nil && phone.core.state == nil)

        var s = phone.loadState()
        s.peerDeviceID = "sim-mac-a"
        s.sessionID = "session-1"
        phone.saveState(s)
        try await phone.relaunch()
        let stopped = DeviceSyncDeleteAll(held: [bank, Item(id: "item-2", institutionName: "Test Bank")],
                                          removed: ["item-1"], failed: [Item(id: "item-2", institutionName: "Test Bank")],
                                          syncing: [], storeError: nil)
        phone.core.deletedAllData(stopped)
        #expect(phone.saved?.peerDeviceID == "sim-mac-a" && phone.saved?.removals.keys.sorted() == ["item-1"])

        phone.core.deletedAllData(DeviceSyncDeleteAll(held: [bank], removed: ["item-1"], failed: [], syncing: [], storeError: nil))
        let after = try #require(phone.saved)
        #expect(after.deviceID == "sim-iphone-a" && after.peerDeviceID == nil && after.sessionID != "session-1")
        #expect(after.removals["item-1"]?.byOwner == true && phone.core.state?.removals["item-1"] != nil)

        phone.saveState(DeviceSyncState(deviceID: "sim-mac-a", role: .mac))
        try await phone.relaunch()
        phone.core.deletedAllData(DeviceSyncDeleteAll(held: [bank], removed: ["item-1"], failed: [], syncing: [], storeError: nil))
        #expect(phone.saved?.role == .mac && phone.saved?.removals.isEmpty == true && phone.core.state == nil)
    }

    /// A backup replaced the store's items. Never on: nothing recorded. On or off: each item this device owned that the
    /// backup doesn't hold gets an owner's removal; a statement the Mac imported and sent, or one still held, doesn't.
    @Test func restoredBackupRecordsTheOwnedItemsItDropped() async throws {
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: SimTime())
        let mine = Item(id: "item-1", institutionName: "Test Bank"), kept = Item(id: "item-2", institutionName: "Test Bank")
        let theirs = Item(id: "import:3", institutionName: "Test Import")
        phone.core.restoredBackup(before: [mine], after: [])
        #expect(phone.saved == nil && phone.core.state == nil)

        var s = phone.loadState()
        s.receivedItemIDs = ["import:3"]
        phone.saveState(s)
        phone.setMode(.nearby)
        phone.core.restoredBackup(before: [mine, kept, theirs], after: [kept])
        #expect(phone.saved?.removals.keys.sorted() == ["item-1"] && phone.saved?.removals["item-1"]?.byOwner == true)

        phone.setMode(.off)
        try await phone.relaunch()
        let other = Item(id: "item-4", institutionName: "Test Bank")
        phone.core.restoredBackup(before: [kept, other], after: [kept])
        #expect(phone.saved?.removals.keys.sorted() == ["item-1", "item-4"])

        phone.saveState(DeviceSyncState(deviceID: "sim-mac-a", role: .mac))
        try await phone.relaunch()
        phone.core.restoredBackup(before: [kept, other], after: [])
        #expect(phone.saved?.role == .mac && phone.saved?.removals.isEmpty == true && phone.core.state == nil)
    }

    /// The app asks for a removal's record only for its own data, as it decided when the removal began. A demo on
    /// screen by the time the record is made doesn't stop it, on or off: the Mac lets its copy go. With sync off, each
    /// recorder reads the saved state itself, even with a demo on screen before anything was read.
    @Test func removalsAreRecordedEvenOnceADemoShows() async throws {
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: SimTime())
        phone.setMode(.nearby)
        _ = phone.loadState()
        phone.isDemo = true
        phone.core.recordRemoval(itemID: "item-1")
        phone.core.restoredBackup(before: [Item(id: "item-2", institutionName: "Test Bank")], after: [])
        #expect(phone.saved?.removals.keys.sorted() == ["item-1", "item-2"])
        #expect(phone.saved?.removals.values.allSatisfy { $0.byOwner == true } == true)

        phone.setMode(.off)
        let held = { (id: String) in [Item(id: id, institutionName: "Test Bank")] }
        let whileOff: [(String, (DeviceSyncCoordinator) -> Void)] = [
            ("item-3", { $0.recordRemoval(itemID: "item-3") }),
            ("item-4", { $0.restoredBackup(before: held("item-4"), after: []) }),
            ("item-5", { $0.deletedAllData(DeviceSyncDeleteAll(held: held("item-5"), removed: ["item-5"], failed: [],
                                                               syncing: [], storeError: nil)) }),
        ]
        for (id, record) in whileOff {
            try await phone.relaunch()
            #expect(phone.core.state == nil && phone.core.savedStateWhileOff() == nil, "\(id): read in a demo")
            record(phone.core)
            #expect(phone.saved?.removals[id]?.byOwner == true, "\(id)")
        }
    }

    /// A cycle's snapshot starts the changes kept for it over. Its commit puts back on top only the changes made after
    /// the snapshot, and saves; commitNow returns once saved. With another role's records there's no snapshot.
    @Test func aCycleCommitsWithTheChangesMadeOutsideItOnTop() async throws {
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: SimTime())
        _ = phone.loadState()
        #expect(await phone.core.gate.enter())
        phone.core.changeOutside { $0.receivedItemIDs.insert("before") }
        let (snapshot, seq) = try #require(phone.core.takeSnapshot())
        #expect(seq == 1 && phone.core.outside.isEmpty && snapshot.receivedItemIDs == ["before"])
        phone.core.changeOutside { $0.groupNotice = .removed }

        var worked = snapshot
        worked.peerDeviceID = "sim-mac-a"
        phone.core.commit(worked, since: seq)
        #expect(phone.saved?.peerDeviceID == "sim-mac-a" && phone.saved?.groupNotice == .removed)
        #expect(same(phone.core.state, phone.saved))
        #expect(phone.core.state?.receivedItemIDs == ["before"])

        let (again, seq2) = try #require(phone.core.takeSnapshot())
        phone.core.changeOutside { $0.receivedFrom = "sim-mac-a" }
        var worked2 = again
        worked2.peerDeviceID = nil
        try await phone.core.commitNow(worked2, since: seq2)
        #expect(phone.saved?.peerDeviceID == nil && phone.saved?.receivedFrom == "sim-mac-a")
        #expect(same(phone.core.state, phone.saved))
        #expect(phone.saved?.groupNotice == .removed)
        phone.core.gate.leave()

        phone.saveState(DeviceSyncState(deviceID: "sim-mac-a", role: .mac))
        try await phone.relaunch()
        _ = phone.core.loadState()
        #expect(phone.core.takeSnapshot() == nil)
    }

    /// Settling: with no apply cut short, nothing changes. A merge whose store was written but whose state wasn't saved
    /// leaves its journal: settled, the merge is finished (its state saved, memory and file alike) and the journal
    /// goes. With no cycle host, or another role's records, there's nothing to settle from.
    @Test func settleFinishesAnApplyCutShort() async throws {
        let (phone, bundle) = try await Self.bundleFromTheMac()
        let writes = phone.version(.state)
        #expect(try await phone.core.settle())
        #expect(phone.version(.state) == writes && phone.journal == nil)

        phone.core.queue(bundle)
        phone.failNextStateSave = true
        guard case .failed = await phone.core.mergeArrived() else { Issue.record("not failed"); return }
        let journal = try #require(phone.journal)
        #expect(journal.after.peerDeviceID == "sim-mac-a" && phone.saved?.peerDeviceID == nil)
        #expect(try await phone.export().transactions.contains { $0.id == "txn-2" })
        #expect(try await phone.core.settle())
        #expect(phone.journal == nil)
        #expect(phone.saved?.peerDeviceID == "sim-mac-a" && phone.saved?.firstSyncAt != nil)
        #expect(same(phone.core.state, phone.saved))

        phone.core.cycleHost = nil
        #expect(try await !phone.core.settle())
        phone.core.cycleHost = phone
        phone.saveState(DeviceSyncState(deviceID: "sim-mac-a", role: .mac))
        try await phone.relaunch()
        #expect(try await !phone.core.settle())
    }

    /// A cycle's bundle, from its snapshot (the cycle holding the gate): everything in the store goes in, under this
    /// engine and session, and the state it was made with is committed with a change made outside meanwhile on top
    /// (memory and file alike). With no cycle host nothing is made or saved.
    @Test func buildMakesTheBundleAndCommitsItsState() async throws {
        let (phone, _) = try await Self.bundleFromTheMac()
        #expect(await phone.core.gate.enter())
        let (snapshot, seq) = try #require(phone.core.takeSnapshot())
        phone.core.changeOutside { $0.groupNotice = .removed }
        let prepared = try await phone.core.build(snapshot, seq: seq)
        #expect(prepared.bundle.deviceID == "sim-iphone-a" && prepared.bundle.role == .phone)
        #expect(prepared.bundle.sessionID == snapshot.sessionID && prepared.state.sessionID == snapshot.sessionID)
        #expect(prepared.bundle.bank.transactions.map { $0.id } == ["txn-1"])
        #expect(try DeviceSyncCodec.decode(prepared.data).deviceID == "sim-iphone-a")
        #expect(phone.saved?.groupNotice == .removed && same(phone.core.state, phone.saved))
        #expect(phone.saved?.stamps.stamps.isEmpty == false && snapshot.stamps.stamps.isEmpty)

        let writes = phone.version(.state)
        let (again, seq2) = try #require(phone.core.takeSnapshot())
        phone.core.cycleHost = nil
        await #expect(throws: CancellationError.self) { try await phone.core.build(again, seq: seq2) }
        #expect(phone.version(.state) == writes)
        phone.core.gate.leave()
    }

    /// An epoch record is judged against the keyring in memory, not read again; one whose save fails is ignored, and
    /// memory keeps the group it had.
    @Test func applyEpochWorksFromMemoryAndIgnoresARecordItCouldNotSave() throws {
        let time = SimTime()
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: time)
        try phone.core.createGroupIfLeading()
        let mac = try SimDevice(label: "Mac A", role: .mac, deviceID: "sim-mac-a", time: time)
        _ = mac.loadState()
        var mk = try mac.core.keyringMakingIdentity()
        let pk = try #require(phone.core.keyring)
        let signer = try #require(pk.signer)
        let (withMac, _) = try #require(pk.group).adding(mac.core.member(mk, engineID: "sim-mac-a", joinedAt: time.clock),
                                                         signer: signer, now: time.clock)
        mk.group = withMac
        try mac.core.saveKeyring(mk)

        let (next, rekeyed) = try withMac.rekeyed(recoveryKey: nil, signer: signer, now: time.clock)
        mac.keyring.failSaves = true
        #expect(mac.core.applyEpoch(rekeyed.encoded()) == .ignored)
        #expect(mac.core.keyring?.group == withMac)

        mac.keyring.failSaves = false
        mac.keyring.failLoads = true
        #expect(mac.core.applyEpoch(rekeyed.encoded()) == .advanced(next))
        #expect(mac.core.keyring?.group == next)
        mac.keyring.failLoads = false
        #expect(try mac.keyring.load()?.group == next)
    }

    /// Each step tells the screen and the listener what changed, after the save it made: a state made afresh is saved
    /// and then worked out; a change is saved and then shown; commitNow shows before it waits for the save; a notice
    /// is saved, shown, then the group is worked out again and the listener restarted; a keyring save (the first, which
    /// makes the identity) works out the group and restarts the listener; another role's file is called damaged.
    @Test func theScreenAndTheListenerHearOfEachChangeInOrder() async throws {
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: SimTime())
        _ = phone.core.loadState()
        #expect(phone.heard == [.stateSaved, .stateWasLoaded])

        phone.heard = []
        phone.core.changeOutside { $0.receivedItemIDs.insert("item-1") }
        #expect(phone.heard == [.stateSaved, .stateWasChanged])

        phone.heard = []
        let (s, seq) = try #require(phone.core.takeSnapshot())
        phone.core.commit(s, since: seq)
        #expect(phone.heard == [.stateSaved, .stateWasChanged])
        phone.heard = []
        try await phone.core.commitNow(s, since: seq)
        #expect(phone.heard == [.stateWasChanged, .stateSaved])

        phone.heard = []
        _ = try phone.core.keyringMakingIdentity()
        #expect(phone.heard == [.groupWasChanged, .listenerRestarted])

        phone.heard = []
        phone.core.saveNotice(.closed)
        #expect(phone.heard == [.stateSaved, .stateWasChanged, .groupWasChanged, .listenerRestarted])

        phone.saveState(DeviceSyncState(deviceID: "sim-mac-a", role: .mac))
        try await phone.relaunch()
        phone.heard = []
        _ = phone.core.loadState()
        #expect(phone.heard == [.stateFileWasFoundDamaged])
    }

    /// A cycle runs only with sync on, the app letting it, and the state file readable as this device's.
    @Test func aCycleRunsOnlyWithSyncOnAndItsStateReadable() async throws {
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: SimTime())
        #expect(!phone.core.canRun)
        phone.setMode(.nearby)
        #expect(phone.core.canRun)
        phone.appMayRunCycle = false
        #expect(!phone.core.canRun)
        phone.appMayRunCycle = true

        phone.saveState(DeviceSyncState(deviceID: "sim-mac-a", role: .mac))
        try await phone.relaunch()
        #expect(phone.core.stateDamaged && !phone.core.canRun)
    }

    /// A merge of what arrived. Sync off: nothing, and the bundle stays. Bound to another device, so no bundle counts:
    /// nothing, and the bundle is let go. The other device's bundle: merged and applied, the state saved through
    /// commitNow (memory and file alike), and the bundles taken let go. An edit saved while the merge is worked out:
    /// the merge is redone, and the edit kept.
    @Test func mergeArrivedMergesTheBundleThatCountsAndRedoesAfterAnEdit() async throws {
        let time = SimTime()
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: time)
        let mac = try SimDevice(label: "Mac A", role: .mac, deviceID: "sim-mac-a", time: time)
        try await phone.bootstrap()
        try await mac.bootstrap()
        var p = try await phone.export()
        p.items.append(Item(id: "item-1", institutionName: "Test Bank"))
        p.accounts.append(Account(id: "acct-1", itemID: "item-1", name: "Test Checking", kind: .depository))
        p.transactions.append(Transaction(id: "txn-1", accountID: "acct-1", day: DayKey(2026, 1, 1),
                                          amountCents: Cents(100), name: "Test Coffee"))
        try await phone.fillStore(with: p)
        var m = try await mac.export()
        m.items.append(Item(id: "import:1", institutionName: "Test Import"))
        m.accounts.append(Account(id: "acct-2", itemID: "import:1", name: "Test Card", kind: .credit))
        m.transactions.append(Transaction(id: "txn-2", accountID: "acct-2", day: DayKey(2026, 1, 2),
                                          amountCents: Cents(200), name: "Test Grocer"))
        try await mac.fillStore(with: m)
        let prepared = try await DeviceSyncApply.prepare(mac.loadState(), io: mac.io, now: time.clock)
        mac.saveState(prepared.state)

        phone.core.queue(prepared.bundle)
        guard case .nothing = await phone.core.mergeArrived() else { Issue.record("merged with sync off"); return }
        #expect(phone.inbox.count == 1)

        phone.setMode(.nearby)
        _ = phone.loadState()
        phone.core.changeOutside { $0.peerDeviceID = "sim-mac-b" }
        guard case .nothing = await phone.core.mergeArrived() else { Issue.record("merged another device's"); return }
        #expect(phone.inbox.isEmpty && phone.saved?.firstSyncAt == nil)

        phone.core.changeOutside { $0.peerDeviceID = nil }
        phone.core.queue(prepared.bundle)
        phone.landEditBeforeNextWrite { store in try await store.setTransactionNote(id: "txn-1", note: "Test note") }
        phone.heard = []
        guard case .merged(let merged, let remote, let taken) = await phone.core.mergeArrived() else {
            Issue.record("not merged")
            return
        }
        #expect(remote.deviceID == "sim-mac-a" && taken == 1 && merged.isFirstSync && phone.inbox.isEmpty)
        #expect(phone.takeMergeNotes() == ["iPhone A merge redone: an edit landed"])
        #expect(phone.saved?.peerDeviceID == "sim-mac-a" && same(phone.core.state, phone.saved))
        #expect(phone.heard.suffix(2) == [.stateWasChanged, .stateSaved])
        let after = try await phone.export()
        #expect(after.transactions.first { $0.id == "txn-1" }?.note == "Test note")
        #expect(after.transactions.contains { $0.id == "txn-2" })
    }

    /// A merge that throws (here the store write fails): `.failed`, the bundle kept, the store as it was; the next
    /// merge goes through. Something saved here before every one of five tries: `.putOff`, each try redone, the bundle
    /// kept, and every edit kept.
    @Test func mergeArrivedFailsOrIsPutOffAndKeepsTheBundle() async throws {
        let (phone, bundle) = try await Self.bundleFromTheMac()
        phone.core.queue(bundle)
        phone.landEditBeforeNextWrite { _ in throw DeviceSyncError.filesUnavailable }
        guard case .failed = await phone.core.mergeArrived() else { Issue.record("not failed"); return }
        #expect(phone.inbox.count == 1)
        #expect(try await !phone.export().transactions.contains { $0.id == "txn-2" })
        guard case .merged = await phone.core.mergeArrived() else { Issue.record("not merged after a failure"); return }
        #expect(try await phone.export().transactions.contains { $0.id == "txn-2" })

        let (other, next) = try await Self.bundleFromTheMac()
        other.core.queue(next)
        let notes = SimNotes()
        other.setMergeAttempt {
            let text = notes.next()
            await other.landEditBeforeNextWrite { store in try await store.setTransactionNote(id: "txn-1", note: text) }
        }
        guard case .putOff = await other.core.mergeArrived() else { Issue.record("not put off"); return }
        other.setMergeAttempt(nil)
        #expect(other.takeMergeNotes() == Array(repeating: "iPhone A merge redone: an edit landed", count: 5))
        #expect(other.inbox.count == 1 && other.saved?.firstSyncAt == nil)
        let after = try await other.export()
        #expect(after.transactions.first { $0.id == "txn-1" }?.note == "Test note 5")
        #expect(!after.transactions.contains { $0.id == "txn-2" })
    }

    /// No cycle runs in a demo. One the app stops between tries (an edit made the first one redo it) ends with nothing
    /// merged: the bundle kept, the edit kept.
    @Test func aMergeStopsInADemoOrOnceTheAppStopsCycles() async throws {
        let (phone, bundle) = try await Self.bundleFromTheMac()
        phone.core.queue(bundle)
        phone.isDemo = true
        #expect(!phone.core.canRun)
        guard case .nothing = await phone.core.mergeArrived() else { Issue.record("merged in a demo"); return }
        #expect(phone.inbox.count == 1)
        phone.isDemo = false
        #expect(phone.core.canRun)

        phone.setMergeAttempt {
            await phone.landEditBeforeNextWrite { store in try await store.setTransactionNote(id: "txn-1", note: "Test note") }
            await MainActor.run { phone.appMayRunCycle = false }
        }
        guard case .nothing = await phone.core.mergeArrived() else { Issue.record("merged once stopped"); return }
        phone.setMergeAttempt(nil)
        #expect(phone.takeMergeNotes() == ["iPhone A merge redone: an edit landed"])
        #expect(!phone.core.canRun && phone.inbox.count == 1 && phone.saved?.firstSyncAt == nil)
        let after = try await phone.export()
        #expect(after.transactions.first { $0.id == "txn-1" }?.note == "Test note")
        #expect(!after.transactions.contains { $0.id == "txn-2" })
    }

    /// An iPhone with sync on (Nearby) and a bank, and the Mac's first bundle, with an import of its own (`txn-2`).
    static func bundleFromTheMac() async throws -> (SimDevice, DeviceSyncBundle) {
        let time = SimTime()
        let phone = try SimDevice(label: "iPhone A", role: .phone, deviceID: "sim-iphone-a", time: time)
        let mac = try SimDevice(label: "Mac A", role: .mac, deviceID: "sim-mac-a", time: time)
        try await phone.bootstrap()
        try await mac.bootstrap()
        var p = try await phone.export()
        p.items.append(Item(id: "item-1", institutionName: "Test Bank"))
        p.accounts.append(Account(id: "acct-1", itemID: "item-1", name: "Test Checking", kind: .depository))
        p.transactions.append(Transaction(id: "txn-1", accountID: "acct-1", day: DayKey(2026, 1, 1),
                                          amountCents: Cents(100), name: "Test Coffee"))
        try await phone.fillStore(with: p)
        var m = try await mac.export()
        m.items.append(Item(id: "import:1", institutionName: "Test Import"))
        m.accounts.append(Account(id: "acct-2", itemID: "import:1", name: "Test Card", kind: .credit))
        m.transactions.append(Transaction(id: "txn-2", accountID: "acct-2", day: DayKey(2026, 1, 2),
                                          amountCents: Cents(200), name: "Test Grocer"))
        try await mac.fillStore(with: m)
        let prepared = try await DeviceSyncApply.prepare(mac.loadState(), io: mac.io, now: time.clock)
        mac.saveState(prepared.state)
        phone.setMode(.nearby)
        _ = phone.loadState()
        return (phone, prepared.bundle)
    }

    /// The two states encode alike: memory holds what the file holds.
    func same(_ a: DeviceSyncState?, _ b: DeviceSyncState?) -> Bool {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return a != nil && (try? e.encode(a)) == (try? e.encode(b))
    }
}

/// "Test note 1", "Test note 2", …, from any thread.
private final class SimNotes: Sendable {
    private let count = Mutex(0)

    func next() -> String {
        count.withLock { n in
            n += 1
            return "Test note \(n)"
        }
    }
}
