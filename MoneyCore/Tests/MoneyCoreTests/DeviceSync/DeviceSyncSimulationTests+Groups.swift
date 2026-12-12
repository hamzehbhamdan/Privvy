import Foundation
import Testing
@testable import MoneyCore

/// The two-device simulation on groups and sealed copies (Task 13): sync set up by an older version, removing and
/// adding again, Off on the main, the recovery key and a restore with it, a Mac main, and the two iCloud orderings the review
/// asked about. Each in both modes unless it only exists on iCloud.
extension DeviceSyncSimulationTests {
    /// Some of everything on both devices, joined and synced on `mode`. With `macLeads`, the Mac is the main.
    static func groupWorld(_ mode: DeviceSyncMode, seed: UInt64 = 31, macLeads: Bool = false) async throws -> SimWorld {
        let world = try await SimWorld(seed: seed, faults: .none)
        if macLeads { await world.swapLeads() }
        try await world.linkBank()
        try await world.importNew(world.mac)
        try await world.importNew(world.phone)
        try await world.pairBoth(mode)
        for _ in 0..<2 { try await world.roundTrip() }
        return world
    }

    static func counts(_ d: SimDevice) async -> [Int] {
        [await d.firstSyncs, await d.undoSaves, await d.sessionChanges]
    }

    // MARK: Set up by an older version

    /// Sync set up by an older version of Finances (v1): each device's records name the other, neither holds a group
    /// (v1 kept none), and v1 records may be left in iCloud. Made here by syncing, then taking both keyrings and every
    /// v2 record away, putting v1 records in iCloud, and relaunching both. Both say sync has to be set up again, in one
    /// line, and exchange and upload nothing; the iPhone makes no group at launch. Off and On on each, then one scan:
    /// joined, each with the engine ID it had. So a bank the iPhone unlinked meanwhile is still removed from the Mac:
    /// the Mac's copy is from the same engine, so it isn't kept as its own.
    ///
    /// Off started each device's records over, dropping when each value was changed, so each has one first sync, which
    /// keeps an undo copy of what it had and takes every value as from before. What survives: a change only one device
    /// has, the iPhone's value where both have one and they differ, and the iPhone's bank removals. So a change the
    /// Mac made meanwhile to something the iPhone also has is replaced by the iPhone's, and something the Mac deleted
    /// that the iPhone still has comes back; Undo first sync puts back the Mac's earlier state, which its undo copy
    /// holds. The v1 records go with the first fetch.
    @Test(arguments: modes)
    func upgradeKeepsEngineID(mode: DeviceSyncMode) async throws {
        let world = try await Self.groupWorld(mode, seed: 41)
        let phoneEngine = world.phone.deviceID, macEngine = world.mac.deviceID
        #expect(await world.phone.saved?.peerDeviceID == macEngine)
        #expect(await world.mac.saved?.peerDeviceID == phoneEngine)
        // Rules both hold, one of which the Mac deletes while the message shows.
        let category = try #require(world.categoryIDs(try await world.phone.export()).first)
        let shared = (1...3).map { n in
            Rule(id: UUID(uuidString: "00000000-0000-4000-8000-00000000000\(n)")!, matchKind: .merchantContains,
                 matchValue: "test shared \(n)", categoryID: category)
        }
        for r in shared { try await world.phone.store.upsertRule(r) }
        try await world.roundTrip()
        #expect(Set(try await world.mac.export().rules.map(\.id)).isSuperset(of: shared.map(\.id)))
        try await Self.leaveAsV1(world)
        if mode == .iCloud { world.cloud.v1 = [phoneEngine, macEngine] }

        for d in [world.phone, world.mac] {
            #expect(await d.core.groupStatus() == .setUpAgain)
            let this = d.role == .phone ? "iPhone" : "Mac"
            #expect(await world.problemLine(d) == DeviceSyncWording.Keys.setUpAgain(this: this))
        }
        // The launch's group step made none, though the iPhone may lead.
        #expect(world.group(world.phone) == nil && world.group(world.mac) == nil)
        let phoneBefore = await Self.counts(world.phone), macBefore = await Self.counts(world.mac)
        for _ in 0..<3 {
            world.advance(30)
            try await world.editNote(world.phone)
            try await world.editRule(world.mac)
            try await world.editAccount(world.mac)
            let merges = try await world.roundTrip()
            #expect(merges.isEmpty, "a device to set up again exchanged something")
        }
        #expect(world.cloud.pieces.isEmpty, "a device to set up again uploaded")
        let banksBefore = world.bankIDs(try await world.phone.export())
        try await world.unlinkBank()
        let unlinked = try #require(Set(banksBefore).subtracting(world.bankIDs(try await world.phone.export())).first)
        #expect(world.bankIDs(try await world.mac.export()).contains(unlinked))
        #expect(await Self.counts(world.phone) == phoneBefore)
        #expect(await Self.counts(world.mac) == macBefore)
        // While the message shows, on transactions both hold with no note on either: a note only the Mac makes, one
        // only the iPhone makes, and one both make differently. And the Mac deletes a rule both still hold alike.
        let phoneNow = try await world.phone.export(), macNow = try await world.mac.export()
        let noteless = Set(phoneNow.transactions.filter { $0.note == nil }.map(\.id))
            .intersection(macNow.transactions.filter { $0.note == nil }.map(\.id)).sorted()
        try #require(noteless.count >= 3)
        let macTxn = noteless[0], phoneTxn = noteless[1], bothTxn = noteless[2]
        try await world.mac.store.setTransactionNote(id: macTxn, note: "Edited on the Mac")
        try await world.phone.store.setTransactionNote(id: phoneTxn, note: "Edited on the iPhone")
        try await world.phone.store.setTransactionNote(id: bothTxn, note: "Noted on the iPhone")
        try await world.mac.store.setTransactionNote(id: bothTxn, note: "Noted on the Mac")
        let deleted = try #require(shared.first { r in
            phoneNow.rules.contains { $0 == r } && macNow.rules.contains { $0 == r }
        })
        try await world.mac.store.deleteRule(id: deleted.id)

        await world.markEvent()
        for d in [world.phone, world.mac] {
            try await world.turnOff(d, removeSyncedBanks: false)
            try await world.turnOn(d, mode)
        }
        #expect(await world.phone.core.groupStatus() == .alone)
        #expect(await world.mac.core.groupStatus() == .waitingToJoin)
        #expect(try await world.pairUp())
        try await world.quiesce()
        try await world.checkConverged()
        #expect(await world.phone.saved?.deviceID == phoneEngine)
        #expect(await world.mac.saved?.deviceID == macEngine)
        #expect(world.group(world.phone)?.member(world.identity(world.mac))?.engineID == macEngine)
        #expect(world.group(world.mac)?.member(world.identity(world.phone))?.engineID == phoneEngine)
        #expect(!world.bankIDs(try await world.mac.export()).contains(unlinked), "the iPhone's removal was lost")
        #expect(await Self.counts(world.phone)[0] == phoneBefore[0] + 1)
        #expect(await Self.counts(world.mac)[0] == macBefore[0] + 1)
        #expect(await world.phone.undo != nil)
        #expect(await world.mac.undo != nil)
        for d in [world.phone, world.mac] {
            let p = try await d.export()
            let notes = Dictionary(p.transactions.map { ($0.id, $0.note) }) { a, _ in a }
            #expect(notes[macTxn] == "Edited on the Mac", "\(d.label) lost the Mac's edit")
            #expect(notes[phoneTxn] == "Edited on the iPhone", "\(d.label) lost the iPhone's edit")
            #expect(notes[bothTxn] == "Noted on the iPhone", "\(d.label) didn't take the iPhone's value")
            #expect(p.rules.contains(deleted), "the rule the Mac deleted didn't come back on the \(d.label)")
        }
        // The Mac's undo copy holds what it had: its own note, and the rule deleted.
        let macUndo = try #require(await world.mac.undo)
        #expect(macUndo.payload.transactions.first { $0.id == bothTxn }?.note == "Noted on the Mac")
        #expect(!macUndo.payload.rules.contains { $0.id == deleted.id })
        if mode == .iCloud { #expect(world.cloud.v1.isEmpty) }
    }

    /// What a v1 install leaves on each device once it runs this version: no keyring, records that still name the
    /// other device (no v2 field set), and no v2 record in iCloud. Then both launch (`relaunch`, whose group step,
    /// `createGroupAtLaunch`, makes no group where sync has to be set up again).
    static func leaveAsV1(_ world: SimWorld) async throws {
        for name in world.cloud.names { world.cloud.delete(name) }
        world.cloud.pending = []
        for d in [world.phone, world.mac] {
            try await d.deleteKeyring()
            var s = await d.loadState()
            s.epochSeenIn = nil
            s.recoverySealsSaved = nil
            await d.saveState(s)
            await d.iCloud.forgetAll()
            try await d.relaunch()
        }
    }

    /// v1 records left in iCloud, under any engine ID, are deleted by the next fetch of a device in a group: nothing is
    /// owed for them, and while iCloud refuses deletes they stay, to be deleted by the fetch after.
    @Test func v1RecordsInICloudAreDeletedWhenSeen() async throws {
        let world = try await Self.groupWorld(.iCloud)
        world.cloud.v1 = [world.phone.deviceID, world.mac.deviceID, "another-engine"]
        world.cloud.failingDeletes = true
        try await world.iCloudCycle(world.mac)
        #expect(world.cloud.v1.count == 3)
        world.cloud.failingDeletes = false
        try await world.iCloudCycle(world.mac, fetch: false)
        #expect(world.cloud.v1.count == 3, "deleted without a fetch")
        try await world.iCloudCycle(world.mac)
        #expect(world.cloud.v1.isEmpty)
        #expect(await world.mac.saved?.iCloudOwed.isEmpty == true)
        #expect(await world.phone.saved?.iCloudOwed.isEmpty == true)
        try await world.quiesce()
        try await world.checkConverged()
    }

    // MARK: Members

    /// The iPhone removes the Mac: a new epoch without it. On iCloud the Mac's next fetch says it was removed; on
    /// Nearby it isn't answered (the keys moved on). A new code and scan add it again, with no first sync: the same
    /// engine ID carries on.
    @Test(arguments: modes)
    func removeAndReAdd(mode: DeviceSyncMode) async throws {
        let world = try await Self.groupWorld(mode)
        let before = try #require(world.group(world.phone))
        let firsts = [await world.phone.firstSyncs, await world.mac.firstSyncs]
        let macEngine = world.mac.deviceID

        try await world.removeOther(by: world.phone)
        let after = try #require(world.group(world.phone))
        #expect(after.epoch == before.epoch + 1 && after.members.count == 1)
        if mode == .iCloud {
            try await world.iCloudCycle(world.mac)
            #expect(await world.mac.saved?.groupNotice == .removed)
            #expect(await world.mac.core.groupStatus() == .removed)
            #expect(await world.problemLine(world.mac) == DeviceSyncWording.Keys.needsAddingAgain(this: "Mac"))
        } else {
            #expect(await !world.nearbyReachable(world.phone, world.mac))
            #expect(try await !world.nearbyExchange(world.phone, world.mac))
        }
        try await world.editNote(world.phone)
        let merges = try await world.roundTrip()
        #expect(merges.isEmpty, "a removed Mac still exchanged")

        await world.markEvent()
        await world.newCode(world.mac)
        #expect(try await world.scan(world.phone, world.mac))
        let readded = try #require(world.group(world.phone))
        #expect(readded.epoch == before.epoch + 2 && readded.members.count == 2)
        #expect(world.group(world.mac) == readded)
        #expect(await world.mac.core.groupStatus() == .joined)
        try await world.roundTrip()
        try await world.quiesce()
        try await world.checkConverged()
        #expect([await world.phone.firstSyncs, await world.mac.firstSyncs] == firsts)
        #expect(await world.mac.saved?.deviceID == macEngine)
    }

    /// Off on a member is Leave: its keyring goes and so do its own records in iCloud. The main still lists it (a
    /// member that stopped syncing) and isn't told anything. Turning it on again and scanning a code takes the old
    /// member out and adds it back. Off started its records over, as today, so that's one fresh first sync.
    @Test(arguments: modes)
    func offOnMemberIsLeave(mode: DeviceSyncMode) async throws {
        let world = try await Self.groupWorld(mode)
        let g = try #require(world.group(world.phone))
        let left = world.identity(world.mac)
        let firsts = await Self.counts(world.mac)
        await world.markEvent()
        try await world.turnOff(world.mac, removeSyncedBanks: false)
        #expect(try world.mac.keyring.load() == nil)
        #expect(!world.cloud.bundles(of: g.groupID).contains { $0.header.deviceID == left })
        #expect(world.group(world.phone)?.member(left) != nil)
        #expect(await world.phone.saved?.groupNotice == nil)
        #expect(await world.phone.core.groupStatus() == .joined)

        try await world.turnOn(world.mac, mode)
        #expect(await world.mac.core.groupStatus() == .waitingToJoin)
        #expect(try await world.pairUp())
        let readded = try #require(world.group(world.phone))
        #expect(readded.groupID == g.groupID && readded.members.count == 2 && readded.member(left) == nil)
        try await world.quiesce()
        try await world.checkConverged()
        #expect(await Self.counts(world.mac)[0] == firsts[0] + 1)
    }

    /// Off on the main closes the group: the Mac learns it (iCloud's epoch record, or the open Nearby connection),
    /// says so and stops. Turning on again makes a new group.
    @Test(arguments: modes)
    func offOnMainClosesGroup(mode: DeviceSyncMode) async throws {
        let world = try await Self.groupWorld(mode)
        let old = try #require(world.group(world.phone)).groupID
        await world.markEvent()
        try await world.turnOff(world.phone, removeSyncedBanks: false)
        #expect(world.group(world.phone) == nil, "the keyring outlived Off")
        if mode == .iCloud { try await world.iCloudCycle(world.mac) }
        #expect(await world.mac.saved?.groupNotice == .closed)
        #expect(await world.mac.core.groupStatus() == .closed)
        #expect(await world.problemLine(world.mac) == "Sync was turned off on your iPhone.")
        let merges = try await world.roundTrip()
        #expect(merges.isEmpty)

        try await world.turnOn(world.phone, mode)
        let fresh = try #require(world.group(world.phone)).groupID
        #expect(fresh != old)
        try await world.pairUp()
        try await world.quiesce()
        try await world.checkConverged()
        #expect(world.group(world.mac)?.groupID == fresh)
        #expect(await world.mac.saved?.groupNotice == nil)
    }

    /// A bundle the Mac still held when the iPhone closed the group (its merge failed or was put off) doesn't outlive
    /// the next pairing: merged after it, it would bind the Mac back to the old iPhone, which would then refuse the new
    /// one. The Mac's join lets it go, and the new iPhone syncs.
    @Test func aBundleLeftFromAClosedGroupDoesNotTieTheMacToTheOldIPhone() async throws {
        let world = try await Self.groupWorld(.nearby)
        try await world.editNote(world.phone)
        #expect(await world.deliver(try await world.build(world.phone).bundle, to: world.mac))
        await world.markEvent()
        try await world.turnOff(world.phone, removeSyncedBanks: false)
        #expect(await world.mac.saved?.groupNotice == .closed)
        #expect(await world.mac.inbox.count == 1)

        world.phone = world.phones[1]
        try await world.turnOn(world.phone, .nearby)
        #expect(try await world.pairUp())
        #expect(await world.mac.inbox.isEmpty)
        try await world.quiesce()
        try await world.checkConverged()
        #expect(await world.mac.saved?.peerDeviceID == world.phone.deviceID)
    }

    /// The Mac leads: the iPhone waits to be added, the join goes the other way round, and removing, adding again and
    /// Off behave as with an iPhone main. The iPhone still owns the banks.
    @Test(arguments: modes)
    func macMainGroup(mode: DeviceSyncMode) async throws {
        let world = try await Self.groupWorld(mode, macLeads: true)
        let g = try #require(world.group(world.mac))
        #expect(g.mainID == world.identity(world.mac) && g.members.count == 2)
        #expect(world.group(world.phone) == g)
        let macLeads = await world.mayLead(world.mac), phoneLeads = await world.mayLead(world.phone)
        #expect(macLeads && !phoneLeads)
        try await world.quiesce()
        try await world.checkConverged()
        let firsts = [await world.phone.firstSyncs, await world.mac.firstSyncs]

        try await world.removeOther(by: world.mac)
        #expect(world.group(world.mac)?.members.count == 1)
        if mode == .iCloud {
            try await world.iCloudCycle(world.phone)
            #expect(await world.phone.saved?.groupNotice == .removed)
        } else {
            #expect(await !world.nearbyReachable(world.phone, world.mac))
        }
        await world.markEvent()
        await world.newCode(world.mac)
        #expect(try await world.scan(world.phone, world.mac))
        #expect(world.group(world.phone) == world.group(world.mac))
        try await world.quiesce()
        try await world.checkConverged()
        #expect([await world.phone.firstSyncs, await world.mac.firstSyncs] == firsts)

        let old = try #require(world.group(world.mac)).groupID
        await world.markEvent()
        try await world.turnOff(world.mac, removeSyncedBanks: false)
        if mode == .iCloud { try await world.iCloudCycle(world.phone) }
        #expect(await world.phone.saved?.groupNotice == .closed)
        #expect(await world.problemLine(world.phone) == "Sync was turned off on your Mac.")
        try await world.turnOn(world.mac, mode)
        #expect(try #require(world.group(world.mac)).groupID != old)
        try await world.pairUp()
        try await world.quiesce()
        try await world.checkConverged()
    }

    // MARK: iCloud only

    /// Off on the main without its close put into iCloud (the app's Off for a switched iCloud account, whose close
    /// could never reach the old one): the group's record there stays as it was, so the Mac's next fetch hears of no
    /// close. Published, the same fetch says sync was turned off on the iPhone.
    @Test func offWithoutPublishingTheClose() async throws {
        for publishing in [false, true] {
            let world = try await Self.groupWorld(.iCloud)
            let g = try #require(world.group(world.phone))
            let before = world.cloud.epochRecord(of: g.groupID)
            try await world.turnOff(world.phone, removeSyncedBanks: false, publishClose: publishing)
            #expect((world.cloud.epochRecord(of: g.groupID) == before) == !publishing)
            try await world.iCloudCycle(world.mac)
            #expect(await world.mac.saved?.groupNotice == (publishing ? .closed : nil))
        }
    }

    /// The recovery key: on, its two records are there; a new key is a new epoch, and the old seal opens a key that
    /// no current bundle takes; off, both records go, and that's a new epoch too.
    @Test func recoveryRotationRekeys() async throws {
        let world = try await Self.groupWorld(.iCloud)
        let e0 = try #require(world.group(world.phone)).epoch
        let first = try await world.turnOnRecovery()
        let g1 = try #require(world.group(world.phone))
        #expect(g1.epoch == e0 + 1)
        let oldSeal = try #require(world.cloud.recovery(of: g1.groupID))
        #expect(world.cloud.recoveryBanks(of: g1.groupID) != nil)
        try await world.roundTrip()

        let second = try await world.newRecoveryKey()
        let g2 = try #require(world.group(world.phone))
        #expect(g2.epoch == e0 + 2)
        try await world.roundTrip()
        #expect(world.group(world.mac) == g2)
        let newSeal = try #require(world.cloud.recovery(of: g2.groupID))
        #expect(throws: DeviceSyncError.forged) { try SyncRecoverySeal.open(newSeal, key: first) }
        #expect(try SyncRecoverySeal.open(newSeal, key: second).epoch == g2.epoch)

        // The old seal still opens with the old key, to a key no bundle in iCloud now takes.
        let recovered = try SyncRecoverySeal.open(oldSeal, key: first)
        #expect(recovered.epoch == g1.epoch)
        let bundles = world.cloud.bundles(of: g2.groupID)
        try #require(!bundles.isEmpty)
        for b in bundles {
            for epoch in [recovered.epoch, g2.epoch] {
                let stale = SyncGroup(groupID: recovered.groupID, syncKey: recovered.syncKey, epoch: epoch, members: g2.members,
                                      mainID: g2.mainID, mainKey: g2.mainKey, recoveryKey: nil, serviceName: g2.serviceName)
                #expect(throws: (any Error).self) { try BundleSeal.open(manifest: b.manifest, chunks: b.chunks, group: stale, after: nil) }
            }
        }

        try await world.turnOffRecovery()
        #expect(try #require(world.group(world.phone)).epoch == e0 + 3)
        #expect(world.cloud.recovery(of: g2.groupID) == nil && world.cloud.recoveryBanks(of: g2.groupID) == nil)
        try await world.quiesce()
        try await world.checkConverged()
        #expect(world.group(world.mac)?.epoch == e0 + 3)
    }

    /// Task 16, fix round 1 (I2, I3, Q1): iCloud refuses deletes while the Mac goes to Nearby and the main turns sync off
    /// with the recovery key on. Nothing owed is dropped: the recovery copy stays owed through Off, the person is told
    /// after a few tries, and it goes on the next try that iCloud takes, with sync off.
    @Test func deletesOwedInICloudGoOnALaterTry() async throws {
        let world = try await Self.groupWorld(.iCloud)
        _ = try await world.turnOnRecovery()
        try await world.roundTrip()
        let g = try #require(world.group(world.phone))
        let hex = ICloudRecords2.hex(g.groupID)
        try #require(world.cloud.recovery(of: g.groupID) != nil && world.cloud.recoveryBanks(of: g.groupID) != nil)

        world.cloud.failingDeletes = true
        try await world.turnOn(world.mac, .nearby)
        try await world.turnOff(world.phone, removeSyncedBanks: false)
        #expect(await world.phone.mode == .off)
        #expect(world.cloud.recovery(of: g.groupID) != nil && world.cloud.recoveryBanks(of: g.groupID) != nil)
        #expect(await world.phone.saved?.iCloudOwed.recoverySeals == [hex], "Off dropped the recovery copy's delete")

        for _ in 0..<ICloudOwedDeletes.tellAfter {
            await world.phone.core.settleICloudDeletes()
            await world.mac.core.settleICloudDeletes()
        }
        #expect(await world.phone.saved?.iCloudOwed.line == DeviceSyncWording.oldRecoveryCopyLeftInICloud)

        world.cloud.failingDeletes = false
        await world.phone.core.settleICloudDeletes()
        await world.mac.core.settleICloudDeletes()
        #expect(world.cloud.recovery(of: g.groupID) == nil && world.cloud.recoveryBanks(of: g.groupID) == nil)
        #expect(await world.phone.saved?.iCloudOwed.isEmpty == true)
        #expect(await world.mac.saved?.iCloudOwed.isEmpty == true)
        #expect(await world.phone.saved?.iCloudOwed.line == nil)
        #expect(await world.mac.saved?.iCloudOwed.line == nil)

        // While iCloud refuses deletes, back on iCloud and Off again owes nothing new (the group the iPhone makes on
        // turning on has no recovery key), and no line shows.
        world.cloud.failingDeletes = true
        try await world.turnOn(world.mac, .iCloud)
        try await world.turnOn(world.mac, .nearby)
        try await world.turnOn(world.phone, .iCloud)
        try await world.turnOff(world.phone, removeSyncedBanks: false)
        #expect(await world.mac.saved?.iCloudOwed.isEmpty == true)
        #expect(await world.phone.saved?.iCloudOwed.isEmpty == true)
        #expect(await world.mac.saved?.iCloudOwed.line == nil)
        #expect(await world.phone.saved?.iCloudOwed.line == nil)
    }

    /// The iPhone is lost; a new iPhone restores with the recovery key: the old main's data, its banks still linked
    /// (their tokens in the new iPhone's vault), the Mac's bundle merged as the one first sync. The Mac joins the new
    /// group by its code with no first sync of its own and none again on the iPhone. "Delete old copy" removes the old
    /// group's records and nothing else.
    @Test func restoreFromRecoveryKey() async throws {
        let world = try await Self.groupWorld(.iCloud)
        let key = try await world.turnOnRecovery()
        try await world.linkBank()
        try await world.roundTrip()
        let lost = world.phone
        let oldGroup = try #require(world.group(lost)).groupID
        let banks = world.bankIDs(try await lost.export())
        try #require(banks.count == 2)
        let macFirsts = await world.mac.firstSyncs

        await world.markEvent()
        let plan = try await world.restoreOnNewPhone(typed: key.displayText)
        let phone = world.phone
        #expect(phone !== lost && phone.deviceID == lost.deviceID)
        #expect(plan.keepLinked == Set(banks) && plan.relink == [])
        let restored = try await phone.export()
        let before = try await lost.export()
        for id in banks {
            #expect(try phone.vault.accessToken(itemID: id) == lost.vault.accessToken(itemID: id))
            let item = try #require(restored.items.first { $0.id == id })
            #expect(item.status == .ok && item.lastErrorCode == nil)
            #expect(item.transactionsCursor == before.items.first { $0.id == id }?.transactionsCursor)
        }
        #expect(await phone.firstSyncs == 1, "the Mac's bundle merges as the restore's first sync")
        let newGroup = try #require(world.group(phone)).groupID
        #expect(newGroup != oldGroup)

        #expect(try await world.pairUp())
        try await world.quiesce()
        try await world.checkConverged()
        #expect(await phone.firstSyncs == 1, "a second first sync on the new iPhone")
        #expect(await world.mac.firstSyncs == macFirsts, "a first sync on the Mac")
        #expect(world.group(world.mac)?.groupID == newGroup)

        let oldHex = ICloudRecords2.hex(oldGroup)
        let others = world.cloud.names.filter { ICloudRecords2.recordNames(ofGroup: oldHex, among: [$0]).isEmpty }
        #expect(world.cloud.names.count > others.count)
        world.deleteOldCopy(oldGroup)
        #expect(world.cloud.names == others)
        try await world.quiesce()
        try await world.checkConverged()
    }

    /// After the old copy is deleted, the old iPhone turns up: its next fetch says sync was turned off, and from then
    /// on what it does stays on it (nothing reaches iCloud, the Mac or the new iPhone).
    @Test func oldPhoneTurnsUpAfterRestore() async throws {
        let world = try await Self.groupWorld(.iCloud)
        let key = try await world.turnOnRecovery()
        try await world.roundTrip()
        let lost = world.phone
        let oldGroup = try #require(world.group(lost)).groupID
        await world.markEvent()
        _ = try await world.restoreOnNewPhone(typed: key.displayText)
        #expect(try await world.pairUp())
        try await world.quiesce()
        world.deleteOldCopy(oldGroup)
        try await world.quiesce()
        try await world.checkConverged()

        let names = world.cloud.names
        let macData = DeviceSyncMerge.digest(try await world.mac.export())
        let phoneData = DeviceSyncMerge.digest(try await world.phone.export())
        try await world.iCloudCycle(lost)
        #expect(await lost.saved?.groupNotice == .closed)
        #expect(await lost.core.groupStatus() == .closed)
        try await world.refreshBanks(on: lost)
        try await world.editNote(lost)
        for _ in 0..<2 { try await world.iCloudCycle(lost) }
        #expect(world.cloud.names == names, "the old iPhone wrote to iCloud")
        try await world.roundTrip()
        #expect(DeviceSyncMerge.digest(try await world.mac.export()) == macData)
        #expect(DeviceSyncMerge.digest(try await world.phone.export()) == phoneData)
    }

    /// The same, when the old iPhone's next fetch is a full one (its change token expired, or it went to Nearby and
    /// back): a full fetch shows no deletions, only that its group's epoch record isn't there. It published that record
    /// before, so the group is closed. It puts nothing back: iCloud holds the new group's recovery seal only, and a
    /// later restore finds exactly one.
    /// The same, when CKSyncEngine refetched from the start on its own (the old iPhone's change token expired while it
    /// was away): its fetch reports the zone's records and no deletion, and it can't tell that fetch from any other.
    /// Before it puts anything in its group it looks the epoch record up by ID: gone, so the group is closed, and the
    /// old copy's records never come back. Its keyring and state (and so its memory) are as it left them.
    @Test func oldPhoneTurnsUpAfterRestoreWithAnExpiredChangeToken() async throws {
        let world = try await Self.groupWorld(.iCloud)
        let key = try await world.turnOnRecovery()
        try await world.roundTrip()
        let lost = world.phone
        let oldGroup = try #require(world.group(lost)).groupID
        await world.markEvent()
        _ = try await world.restoreOnNewPhone(typed: key.displayText)
        #expect(try await world.pairUp())
        try await world.quiesce()
        world.deleteOldCopy(oldGroup)
        try await world.quiesce()
        try await world.checkConverged()

        let names = world.cloud.names
        try await lost.relaunch()
        try await world.refetchFromScratchUnnoticed(lost)
        try await world.editNote(lost)
        try await world.iCloudCycle(lost)
        #expect(await lost.saved?.groupNotice == .closed)
        #expect(await lost.core.groupStatus() == .closed)
        #expect(world.cloud.names == names, "the old iPhone put records back")
        try await world.editNote(lost)
        for _ in 0..<2 { try await world.iCloudCycle(lost) }
        #expect(world.cloud.names == names, "the old iPhone wrote to iCloud")
    }

    /// The look-up never closes a group that's still there: after the same unnoticed refetch, a device whose epoch
    /// record is in iCloud finds it, and syncs on.
    @Test func anUnnoticedRefetchWithTheGroupStillThereSyncsOn() async throws {
        let world = try await Self.groupWorld(.iCloud)
        try await world.roundTrip()
        for d in [world.phone, world.mac] {
            try await d.relaunch()
            try await world.refetchFromScratchUnnoticed(d)
        }
        try await world.editNote(world.phone)
        try await world.editNote(world.mac)
        try await world.roundTrip()
        try await world.quiesce()
        #expect(await world.phone.saved?.groupNotice == nil)
        #expect(await world.mac.saved?.groupNotice == nil)
        try await world.checkConverged()
    }

    @Test(arguments: [false, true])
    func oldPhoneTurnsUpAfterRestoreOnAFullFetch(viaNearby: Bool) async throws {
        let world = try await Self.groupWorld(.iCloud)
        let key = try await world.turnOnRecovery()
        try await world.roundTrip()
        let lost = world.phone
        let oldGroup = try #require(world.group(lost)).groupID
        await world.markEvent()
        _ = try await world.restoreOnNewPhone(typed: key.displayText)
        #expect(try await world.pairUp())
        _ = try await world.turnOnRecovery()
        let newGroup = try #require(world.group(world.phone)).groupID
        try await world.quiesce()
        world.deleteOldCopy(oldGroup)
        try await world.quiesce()
        try await world.checkConverged()

        let names = world.cloud.names
        if viaNearby {
            try await world.turnOn(lost, .nearby)
            try await world.turnOn(lost, .iCloud)
        } else {
            await lost.iCloud.forgetAll()
        }
        try await world.iCloudCycle(lost)
        #expect(await lost.saved?.groupNotice == .closed)
        #expect(await lost.core.groupStatus() == .closed)
        #expect(world.cloud.names == names, "the old iPhone put records back")
        let seals = world.cloud.pieces.filter { if case .recovery = $0 { return true } else { return false } }
        #expect(seals.count == 1, "\(seals.count) recovery seals in iCloud")
        #expect(world.cloud.recovery(of: newGroup) != nil && world.cloud.recovery(of: oldGroup) == nil)
        try await world.editNote(lost)
        for _ in 0..<2 { try await world.iCloudCycle(lost) }
        #expect(world.cloud.names == names, "the old iPhone wrote to iCloud")
        try await world.roundTrip()
        try await world.checkConverged()
    }

    /// The main goes Nearby, iCloud, Nearby, iCloud. It made the group on Nearby, so iCloud gets its epoch record in
    /// the cycle that first turning iCloud on asks for. Back on iCloud later, a full fetch finds the record it
    /// published still there: nothing is taken for closed, nothing is put back that's already there, and edits keep
    /// flowing both ways.
    @Test func mainGoesNearbyAndICloudTwiceAndKeepsItsGroup() async throws {
        let world = try await Self.groupWorld(.nearby)
        let g = try #require(world.group(world.phone))
        let firsts = [await Self.counts(world.phone), await Self.counts(world.mac)]
        #expect(world.cloud.epochRecord(of: g.groupID) == nil)
        for round in 0..<2 {
            for d in [world.phone, world.mac] {
                try await world.turnOn(d, .iCloud)
                try await world.iCloudCycle(d)
            }
            #expect(world.cloud.epoch(of: g.groupID) == g.epoch, "round \(round): iCloud's epoch record")
            let e2 = world.cloud.names.filter { $0.hasPrefix(ICloudRecords2.epochPrefix) }
            #expect(e2.count == 1)
            try await world.editNote(world.phone)
            try await world.editRule(world.mac)
            #expect(!(try await world.roundTrip()).isEmpty, "round \(round): nothing merged on iCloud")
            for d in [world.phone, world.mac] {
                #expect(await d.saved?.groupNotice == nil, "round \(round): \(d.label)")
                #expect(await d.core.groupStatus() == .joined, "round \(round): \(d.label)")
            }
            if round == 0 {
                for d in [world.phone, world.mac] { try await world.turnOn(d, .nearby) }
                try await world.editNote(world.mac)
                #expect(!(try await world.roundTrip()).isEmpty, "nothing merged on Nearby")
            }
        }
        #expect(world.group(world.phone) == g && world.group(world.mac) == g)
        try await world.quiesce()
        try await world.checkConverged()
        #expect([await Self.counts(world.phone), await Self.counts(world.mac)] == firsts)
    }

    /// Review focus 3: the main saves epoch n + 1 and stops before publishing it. Its next cycle publishes it, and the
    /// Mac follows.
    @Test func mainRepublishesItsEpochAfterACrash() async throws {
        let world = try await Self.groupWorld(.iCloud)
        let e = try #require(world.group(world.phone)).epoch
        try await world.rekey(world.phone, publish: false)
        try await world.phone.relaunch()
        #expect(world.group(world.phone)?.epoch == e + 1)
        #expect(world.cloud.epoch(of: world.group(world.phone)!.groupID) == e)
        try await world.iCloudCycle(world.mac)
        #expect(world.group(world.mac)?.epoch == e)
        try await world.iCloudCycle(world.phone)
        #expect(world.cloud.epoch(of: world.group(world.phone)!.groupID) == e + 1)
        try await world.iCloudCycle(world.mac)
        #expect(world.group(world.mac)?.epoch == e + 1)
        try await world.quiesce()
        try await world.checkConverged()
    }

    /// Review focus 1: an epoch record and a bundle of that epoch reach the Mac. Landing first, the record is applied
    /// before the bundle in the same fetch. Landing second, the Mac fetches the bundle alone first: it waits in the inbox
    /// (R1) without moving the mark for its sender or being refused, and opens once the record comes. Either way
    /// the Mac merges it in the cycle that has both.
    @Test(arguments: [true, false])
    func iCloudFetchAppliesEpochFirst(epochLandsFirst: Bool) async throws {
        let world = try await Self.groupWorld(.iCloud)
        let g = try #require(world.group(world.phone))
        let e = g.epoch
        try await world.editNote(world.phone)
        try await world.rekey(world.phone, publish: false)
        let refused = world.refused
        if epochLandsFirst {
            await world.phone.core.republishIfNeeded(world.phone.iCloud)
            await world.phone.core.uploadThroughICloud(world.phone.iCloud)
        } else {
            await world.phone.core.uploadThroughICloud(world.phone.iCloud)
            let phoneID = world.identity(world.phone)
            let header = try #require(world.cloud.bundles(of: g.groupID).first { $0.header.deviceID == phoneID }?.header)
            #expect(header.epoch == e + 1)
            let manifest = ICloudRecords2.manifestName(group: ICloudRecords2.hex(g.groupID), device: phoneID.hex)
            let mark = await world.mac.iCloud.mark(for: header)
            world.mergesThisStep = []
            try await world.iCloudCycle(world.mac)
            #expect(world.mergesThisStep.isEmpty, "the Mac merged a bundle of an epoch it doesn't have")
            #expect(await world.mac.iCloud.books.inbox.pieces[manifest] != nil, "the bundle didn't wait in the inbox")
            #expect(await world.mac.iCloud.mark(for: header) == mark, "the mark moved for a bundle that waits")
            #expect(world.refused == refused)
            #expect(world.group(world.mac)?.epoch == e)
            await world.phone.core.republishIfNeeded(world.phone.iCloud)
        }
        #expect(world.cloud.bundles(of: g.groupID).contains { $0.header.epoch == e + 1 })
        world.mergesThisStep = []
        try await world.iCloudCycle(world.mac)
        #expect(!world.mergesThisStep.isEmpty, "the Mac didn't merge the new epoch's bundle")
        #expect(world.group(world.mac)?.epoch == e + 1)
        #expect(world.refused == refused)
        try await world.quiesce()
        try await world.checkConverged()
    }

    /// A bundle of a newer format in the group says to update both devices; it's never refused as broken or forged.
    @Test func newerBundleVersionShowsUpdate() async throws {
        let world = try await Self.groupWorld(.iCloud)
        try await world.editNote(world.phone)
        try await world.iCloudCycle(world.phone, fetch: false)
        let g = try #require(world.group(world.phone))
        world.cloud.bumpVersion(ofManifestFrom: world.identity(world.phone), group: g.groupID, to: 3)
        let refused = world.refused
        try await world.iCloudCycle(world.mac)
        #expect(await world.mac.problem == .unsupportedVersion(3))
        #expect(await world.problemLine(world.mac) == "Update Finances on your iPhone and Mac so they can sync.")
        #expect(world.refused == refused)
    }

    // MARK: The secrets check

    /// Every kind of secret the check looks for, planted where it looks: it's found.
    @Test func checkSecretsFindsEveryKind() async throws {
        for kind in SimWorld.PlantedSecret.allCases {
            let world = try await Self.groupWorld(.iCloud)
            _ = try await world.turnOnRecovery()
            await world.newCode(world.mac)
            try await world.checkSecrets()
            try await world.plant(kind)
            await #expect(throws: SimViolation.self, "\(kind) wasn't found") { try await world.checkSecrets() }
        }
        // Each form, whatever the key: base64 with "/" in it (escaped in JSON) and without, and the rest.
        var book = SimSecretBook()
        let slashes = Data(repeating: 0xFF, count: 32), plain = Data(repeating: 0x00, count: 32)
        book.add(slashes, kind: "a sync key")
        book.add(plain, kind: "a join secret")
        struct Held: Encodable { let value: String }
        for (secret, kind) in [(slashes, "a sync key"), (plain, "a join secret")] {
            let forms = [secret.base64EncodedString(), secret.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_"), secret.map { String(format: "%02x", $0) }.joined()]
            for form in forms {
                #expect(book.find(in: try JSONEncoder().encode(Held(value: form))) == kind, "\(form) in JSON wasn't found")
                #expect(book.find(in: Data("x\(form)y".utf8)) == kind, "\(form) wasn't found")
            }
            #expect(book.find(in: Data(repeating: 1, count: 3) + secret + Data(repeating: 1, count: 3)) == kind)
        }
    }

    // MARK: Found on groups

    /// Found by `macLetGoThenSwitchedToICloudStartsOverOnceWithADifferentIPhone` on groups: an iPhone's first sync is
    /// with a Mac's bundle without a session (a Mac a new code let go), dated by that Mac's last session. The Mac then
    /// starts over as it binds this iPhone, and its new session's bundles are dated by its clock again: earlier. Those
    /// must count from their own session's newest bundle, not the sessionless one's: otherwise the same bundle again
    /// (and every newer one of the session dated before it) is taken for a stale one and never merged.
    @Test func aSessionAfterBundlesWithoutOneCountsItsOwnNewest() async throws {
        let world = try await SimWorld(seed: 11, faults: .none)
        try await world.importNew(world.mac)
        try await world.turnOn(world.phone, .iCloud)
        let made = try await world.build(world.mac).bundle
        let t = made.createdAt
        var unsettled = made
        unsettled.sessionID = nil
        unsettled.createdAt = t.addingTimeInterval(5)
        var first = made
        first.sessionID = "session-new"
        first.createdAt = t.addingTimeInterval(1)
        var next = first
        next.createdAt = t.addingTimeInterval(2)
        for (b, what) in [(unsettled, "the bundle without a session"), (first, "the session's first bundle"),
                          (first, "the same bundle again"), (next, "the session's next bundle")] {
            await world.deliver(b, to: world.phone)
            #expect(try await world.mergeArrived(world.phone) != nil, "\(what) wasn't merged")
        }
        var late = first
        late.createdAt = t.addingTimeInterval(1.5)
        await world.deliver(late, to: world.phone)
        #expect(try await world.mergeArrived(world.phone) == nil, "a late bundle of the session was merged")
    }
}
